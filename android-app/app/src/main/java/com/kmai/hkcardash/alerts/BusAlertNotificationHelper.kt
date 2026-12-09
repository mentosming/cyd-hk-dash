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

/**
 * Manages the Android notification channel and visible bus arrival notifications
 * with immutable, stable-per-alert PendingIntents launching exact BusMap selection.
 */
object BusAlertNotificationHelper {
    const val CHANNEL_ID = "bus_arrival_alerts_v1"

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

    fun hasNotificationPermission(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
    }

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
        if (!hasNotificationPermission(context)) return false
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
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(formatNotificationTitle(payload))
            .setContentText(formatNotificationBody(payload))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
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
