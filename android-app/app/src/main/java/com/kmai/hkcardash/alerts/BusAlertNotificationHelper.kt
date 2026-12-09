package com.kmai.hkcardash.alerts

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.kmai.hkcardash.MainActivity
import com.kmai.hkcardash.R
import com.kmai.hkcardash.domain.HkTimeFormat
import com.kmai.hkcardash.domain.KmbDeepLink
import java.io.File

/**
 * Bounded, private, no-backup persistent store of delivered FCM push `eventId`s.
 * Prevents replayed deliveries from re-alerting after process death even when the
 * user has already dismissed the original notification.
 */
class BusAlertPushEventDedupeStore(
    private val file: File,
    private val maxEntries: Int = DEFAULT_MAX_ENTRIES,
) {
    private val lock = Any()
    private var entries: LinkedHashMap<String, Long>? = null

    /**
     * Records [eventId] if it has not been processed yet and persists the bounded set.
     * Returns `true` for a new event, or `false` if [eventId] was already recorded or blank.
     */
    fun recordIfNew(
        eventId: String,
        expiresAtEpochMillis: Long,
        nowEpochMillis: Long = System.currentTimeMillis(),
    ): Boolean {
        val normalizedId = eventId.trim().lowercase()
        if (normalizedId.isEmpty()) return false

        return synchronized(lock) {
            val map = getOrLoadLocked()
            if (map.containsKey(normalizedId)) {
                return@synchronized false
            }

            // Prune already-expired entries first so stale events do not crowd active IDs.
            val iter = map.entries.iterator()
            while (iter.hasNext()) {
                val entry = iter.next()
                if (entry.value <= nowEpochMillis) {
                    iter.remove()
                }
            }

            map[normalizedId] = expiresAtEpochMillis
            while (map.size > maxEntries) {
                val eldestKey = map.entries.firstOrNull()?.key ?: break
                map.remove(eldestKey)
            }

            persistLocked(map)
            true
        }
    }

    fun contains(eventId: String): Boolean {
        val normalizedId = eventId.trim().lowercase()
        if (normalizedId.isEmpty()) return false
        return synchronized(lock) {
            getOrLoadLocked().containsKey(normalizedId)
        }
    }

    private fun getOrLoadLocked(): LinkedHashMap<String, Long> {
        entries?.let { return it }
        val loaded = LinkedHashMap<String, Long>()
        if (file.isFile) {
            try {
                file.forEachLine(Charsets.UTF_8) { rawLine ->
                    val line = rawLine.trim()
                    if (line.isEmpty()) return@forEachLine
                    val sep = line.indexOf('|')
                    if (sep <= 0 || sep >= line.lastIndex) return@forEachLine
                    val id = line.substring(0, sep).trim().lowercase()
                    val expiresAt = line.substring(sep + 1).trim().toLongOrNull()
                        ?: return@forEachLine
                    if (id.isNotEmpty()) {
                        loaded[id] = expiresAt
                    }
                }
            } catch (_: Exception) {
                // Ignore corrupt/unreadable file and start clean.
            }
        }
        while (loaded.size > maxEntries) {
            val eldestKey = loaded.entries.firstOrNull()?.key ?: break
            loaded.remove(eldestKey)
        }
        entries = loaded
        return loaded
    }

    private fun persistLocked(map: LinkedHashMap<String, Long>) {
        try {
            file.parentFile?.mkdirs()
            val content = buildString {
                for ((id, expiresAt) in map) {
                    append(id)
                    append('|')
                    append(expiresAt)
                    append('\n')
                }
            }
            val tmpFile = File(file.parentFile, "${file.name}.tmp")
            tmpFile.writeText(content, Charsets.UTF_8)
            if (!tmpFile.renameTo(file)) {
                file.writeText(content, Charsets.UTF_8)
                tmpFile.delete()
            }
        } catch (_: Exception) {
            // Best-effort persistence; in-memory set still guards current process.
        }
    }

    companion object {
        const val DEFAULT_MAX_ENTRIES = 256
    }
}

/**
 * Manages the Android notification channel, replay deduplication, and visible bus arrival
 * notifications with immutable, stable-per-alert PendingIntents launching exact BusMap selection.
 */
object BusAlertNotificationHelper {
    const val CHANNEL_ID = "bus_arrival_alerts_v1"
    private const val SEEN_EVENTS_FILE_NAME = "bus_alert_seen_events_v1.txt"

    private val storeLock = Any()

    @Volatile
    private var dedupeStore: BusAlertPushEventDedupeStore? = null

    private fun eventDedupeStore(context: Context): BusAlertPushEventDedupeStore {
        dedupeStore?.let { return it }
        return synchronized(storeLock) {
            dedupeStore ?: BusAlertPushEventDedupeStore(
                file = File(context.applicationContext.noBackupFilesDir, SEEN_EVENTS_FILE_NAME),
            ).also { dedupeStore = it }
        }
    }

    /**
     * Persists [BusAlertPushPayload.eventId] in bounded no-backup app-private storage and
     * returns `true` only on the first delivery of this event.
     */
    fun recordPushEventIfNew(
        context: Context,
        payload: BusAlertPushPayload,
        nowEpochMillis: Long = System.currentTimeMillis(),
    ): Boolean = eventDedupeStore(context).recordIfNew(
        eventId = payload.eventId,
        expiresAtEpochMillis = payload.expiresAtEpochMillis,
        nowEpochMillis = nowEpochMillis,
    )

    fun ensureChannel(context: Context) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            context.getString(R.string.bus_alert_channel_name),
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = context.getString(R.string.bus_alert_channel_description)
            enableVibration(true)
        }
        manager.createNotificationChannel(channel)
    }

    fun hasRuntimeNotificationPermission(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
    }

    fun isAlertChannelEnabled(context: Context): Boolean {
        ensureChannel(context)
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return false
        val channel = manager.getNotificationChannel(CHANNEL_ID) ?: return true
        return channel.importance != NotificationManager.IMPORTANCE_NONE
    }

    /**
     * Returns `true` only when runtime `POST_NOTIFICATIONS` permission (API 33+),
     * app-level notifications, and the bus alert notification channel are all enabled.
     */
    fun canPostNotifications(context: Context): Boolean {
        if (!hasRuntimeNotificationPermission(context)) return false
        if (!NotificationManagerCompat.from(context).areNotificationsEnabled()) return false
        return isAlertChannelEnabled(context)
    }

    fun hasNotificationPermission(context: Context): Boolean = canPostNotifications(context)

    fun stableRequestCode(alertId: String): Int {
        val positive = alertId.hashCode() and 0x7FFFFFFF
        return if (positive == 0) 1 else positive
    }

    fun buildLaunchUriString(payload: BusAlertPushPayload): String =
        KmbDeepLink.buildMapAlertUriString(
            route = payload.route,
            bound = payload.direction,
            serviceType = payload.serviceType,
            stopId = payload.stopId,
            stopSequence = payload.stopSequence,
            alertId = payload.alertId,
            expiresAtEpochMillis = payload.expiresAtEpochMillis,
        )

    fun buildLaunchIntent(context: Context, payload: BusAlertPushPayload): Intent {
        val uriString = buildLaunchUriString(payload)
        return Intent(Intent.ACTION_VIEW, Uri.parse(uriString), context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
    }

    fun formatNotificationTitle(payload: BusAlertPushPayload): String {
        val etaHm = HkTimeFormat.formatClockHm(payload.etaAtEpochMillis)
        return "九巴 ${payload.route} · 預計 $etaHm 到站"
    }

    fun formatNotificationBody(payload: BusAlertPushPayload): String =
        "${payload.stopName}（${payload.directionLabelTc}）· 點按查看巴士地圖"

    fun showNotification(context: Context, payload: BusAlertPushPayload): Boolean {
        if (!canPostNotifications(context)) return false
        ensureChannel(context)

        val requestCode = stableRequestCode(payload.alertId)
        val launchIntent = buildLaunchIntent(context, payload)
        val pendingIntent = PendingIntent.getActivity(
            context,
            requestCode,
            launchIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

        val notification = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_bus_notification)
            .setContentTitle(formatNotificationTitle(payload))
            .setContentText(formatNotificationBody(payload))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setOnlyAlertOnce(true)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .build()

        return try {
            NotificationManagerCompat.from(context).notify(requestCode, notification)
            true
        } catch (_: SecurityException) {
            false
        }
    }
}
