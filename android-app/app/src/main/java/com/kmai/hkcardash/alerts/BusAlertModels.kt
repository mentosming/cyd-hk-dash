package com.kmai.hkcardash.alerts

import com.kmai.hkcardash.BuildConfig
import com.kmai.hkcardash.data.kmb.KmbRouteOption
import com.kmai.hkcardash.data.kmb.KmbRouteStop
import com.kmai.hkcardash.data.kmb.KmbSelection
import com.kmai.hkcardash.data.kmb.KmbStopInfo
import com.kmai.hkcardash.data.kmb.KmbStopRouteEta
import kotlinx.serialization.Serializable
import com.kmai.hkcardash.domain.HkTimeFormat
import java.net.URI
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.OffsetDateTime
import java.time.ZoneOffset
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.util.UUID

/**
 * Per-build configuration supplied via Gradle properties / local.properties.
 * No production domain or Firebase secrets are hardcoded or committed.
 */
data class BusAlertConfig(
    val baseUrlRaw: String,
    val firebaseProjectId: String,
    val firebaseSenderId: String,
    val firebaseAppId: String,
    val firebaseApiKey: String,
) {
    val normalizedBaseUrl: String? = normalizeHttpsBaseUrl(baseUrlRaw)

    val isBaseUrlConfigured: Boolean
        get() = normalizedBaseUrl != null

    val isFirebaseConfigured: Boolean
        get() = firebaseProjectId.isNotBlank() &&
            firebaseSenderId.isNotBlank() &&
            firebaseAppId.isNotBlank() &&
            firebaseApiKey.isNotBlank()

    val isFullyConfigured: Boolean
        get() = isBaseUrlConfigured && isFirebaseConfigured

    val missingConfigMessageTc: String?
        get() = when {
            !isBaseUrlConfigured && !isFirebaseConfigured ->
                "此建置未設定到站提醒伺服器（HTTPS）及 Firebase 推送參數，提醒功能暫時停用。"
            !isBaseUrlConfigured ->
                if (baseUrlRaw.isNotBlank()) {
                    "到站提醒伺服器網址無效（必須為 HTTPS），提醒功能暫時停用。"
                } else {
                    "此建置未設定到站提醒伺服器（BUS_ALERTS_BASE_URL），提醒功能暫時停用。"
                }
            !isFirebaseConfigured ->
                "此建置未設定 Firebase 推送參數，提醒功能暫時停用。"
            else -> null
        }

    companion object {
        fun fromBuildConfig(): BusAlertConfig = BusAlertConfig(
            baseUrlRaw = BuildConfig.BUS_ALERTS_BASE_URL,
            firebaseProjectId = BuildConfig.FIREBASE_PROJECT_ID,
            firebaseSenderId = BuildConfig.FIREBASE_SENDER_ID,
            firebaseAppId = BuildConfig.FIREBASE_APP_ID,
            firebaseApiKey = BuildConfig.FIREBASE_API_KEY,
        )

        fun normalizeHttpsBaseUrl(raw: String?): String? {
            val trimmed = raw?.trim()?.trimEnd('/') ?: return null
            if (trimmed.isEmpty()) return null
            val uri = try {
                URI(trimmed)
            } catch (_: Exception) {
                return null
            }
            if (!"https".equals(uri.scheme, ignoreCase = true)) return null
            if (uri.host.isNullOrBlank()) return null
            if (!uri.userInfo.isNullOrEmpty()) return null
            if (!uri.rawQuery.isNullOrEmpty() || !uri.rawFragment.isNullOrEmpty()) return null
            return trimmed
        }
    }
}

/**
 * Canonical validation and normalization helpers shared by the alert API client,
 * FCM payload parser, and deep-link handler.
 */
object BusAlertCanonical {
    val VALID_LEAD_MINUTES: List<Int> = listOf(3, 5, 10)
    const val DEFAULT_LEAD_MINUTES: Int = 5
    const val STALE_ETA_GRACE_MS: Long = 120_000L

    private val STOP_ID_REGEX = Regex("^[0-9A-F]{16}$")
    private val ROUTE_CODE_REGEX = Regex("^[0-9A-Z]{1,8}$")

    fun normalizeStopId(raw: String?): String? {
        val candidate = raw?.trim()?.uppercase() ?: return null
        return candidate.takeIf { STOP_ID_REGEX.matches(it) }
    }

    fun normalizeRoute(raw: String?): String? {
        val candidate = raw?.trim()?.uppercase() ?: return null
        return candidate.takeIf { ROUTE_CODE_REGEX.matches(it) }
    }

    fun normalizeDirection(raw: String?): String? {
        val candidate = raw?.trim()?.uppercase() ?: return null
        return when (candidate) {
            "O", "I" -> candidate
            else -> null
        }
    }

    fun normalizeServiceType(raw: String?): Int? {
        val trimmed = raw?.trim() ?: return null
        val parsed = trimmed.toIntOrNull() ?: return null
        return parsed.takeIf { it >= 1 }
    }

    fun normalizeServiceType(value: Int?): Int? = value?.takeIf { it >= 1 }

    /**
     * Parses an optional positive integer stop sequence.
     * Returns `(true, null)` when absent/blank, `(true, seq)` when valid positive int,
     * and `(false, null)` when present but malformed or <= 0.
     */
    fun parseOptionalStopSequence(raw: String?): Pair<Boolean, Int?> {
        if (raw == null || raw.isBlank()) return Pair(true, null)
        val parsed = raw.trim().toIntOrNull() ?: return Pair(false, null)
        return if (parsed >= 1) Pair(true, parsed) else Pair(false, null)
    }

    fun normalizeLeadMinutes(value: Int?): Int? =
        value?.takeIf { it in VALID_LEAD_MINUTES }

    fun normalizeUuid(raw: String?): String? {
        val trimmed = raw?.trim() ?: return null
        if (trimmed.isEmpty()) return null
        return try {
            UUID.fromString(trimmed).toString().lowercase()
        } catch (_: Exception) {
            null
        }
    }

    fun parseIsoEpochMillis(raw: String?): Long? {
        val trimmed = raw?.trim() ?: return null
        if (trimmed.isEmpty()) return null
        return try {
            OffsetDateTime.parse(trimmed).toInstant().toEpochMilli()
        } catch (_: Exception) {
            try {
                Instant.parse(trimmed).toEpochMilli()
            } catch (_: Exception) {
                null
            }
        }
    }

    fun canonicalTargetKey(
        route: String,
        direction: String,
        serviceType: Int,
        stopId: String,
    ): String = "kmb:${route.trim().uppercase()}:${direction.trim().uppercase()}:$serviceType:${stopId.trim().uppercase()}"

    fun directionLabelTc(direction: String): String =
        if (direction.equals("I", ignoreCase = true)) "回程" else "去程"

    /**
     * Next Hong Kong half-hour after [nowEpochMillis], then a 30-minute window.
     * An exact :00 or :30 boundary moves forward so the start is still in the future.
     */
    fun nextHalfHourWindow(nowEpochMillis: Long): BusAlertNotifyWindow {
        val now = Instant.ofEpochMilli(nowEpochMillis).atZone(HkTimeFormat.HK_ZONE)
        val truncated = now.truncatedTo(ChronoUnit.MINUTES)
        val remainder = truncated.minute % 30
        val minutesToAdd = if (remainder == 0) 30L else (30 - remainder).toLong()
        val start = truncated.plusMinutes(minutesToAdd)
        val end = start.plusMinutes(30)
        return BusAlertNotifyWindow(
            notifyFromEpochMillis = start.toInstant().toEpochMilli(),
            notifyUntilEpochMillis = end.toInstant().toEpochMilli(),
        )
    }
}

/**
 * Half-open Hong Kong notification window: [notifyFrom] inclusive, [notifyUntil] exclusive.
 * Instants are stored as epoch millis; the wire form is offset-aware ISO-8601 in Asia/Hong_Kong.
 */
data class BusAlertNotifyWindow(
    val notifyFromEpochMillis: Long,
    val notifyUntilEpochMillis: Long,
) {
    fun validationError(nowEpochMillis: Long): String? = when {
        notifyUntilEpochMillis <= notifyFromEpochMillis ->
            "結束時間必須晚於開始時間。跨午夜請把結束日期改為翌日。"
        notifyUntilEpochMillis <= nowEpochMillis ->
            "結束時間必須係未來（香港時間）。"
        notifyUntilEpochMillis - notifyFromEpochMillis > WINDOW_DAY_MILLIS ||
            notifyUntilEpochMillis - nowEpochMillis > 7 * WINDOW_DAY_MILLIS ->
            "提醒時段最多 24 小時，結束時間須在未來 7 日內。"
        else -> null
    }

    fun toWireIso(): Pair<String, String> {
        val from = Instant.ofEpochMilli(notifyFromEpochMillis).atZone(HkTimeFormat.HK_ZONE)
        val until = Instant.ofEpochMilli(notifyUntilEpochMillis).atZone(HkTimeFormat.HK_ZONE)
        return WIRE_OFFSET.format(from) to WIRE_OFFSET.format(until)
    }

    fun summaryTc(): String {
        val from = Instant.ofEpochMilli(notifyFromEpochMillis).atZone(HkTimeFormat.HK_ZONE)
        val until = Instant.ofEpochMilli(notifyUntilEpochMillis).atZone(HkTimeFormat.HK_ZONE)
        val sameDay = from.toLocalDate() == until.toLocalDate()
        return if (sameDay) {
            "${DATE_MD.format(from)} ${CLOCK.format(from)}–${CLOCK.format(until)}"
        } else {
            "${DATE_MD.format(from)} ${CLOCK.format(from)}–${DATE_MD.format(until)} ${CLOCK.format(until)}"
        }
    }

    companion object {
        private const val WINDOW_DAY_MILLIS = 86_400_000L
        private val WIRE_OFFSET: DateTimeFormatter =
            DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ssXXX")
        private val DATE_MD: DateTimeFormatter =
            DateTimeFormatter.ofPattern("M月d日")
        private val CLOCK: DateTimeFormatter =
            DateTimeFormatter.ofPattern("HH:mm")

        fun fromOptionalIso(notifyFromIso: String?, notifyUntilIso: String?): BusAlertNotifyWindow? {
            val from = BusAlertCanonical.parseIsoEpochMillis(notifyFromIso) ?: return null
            val until = BusAlertCanonical.parseIsoEpochMillis(notifyUntilIso) ?: return null
            if (until <= from) return null
            return BusAlertNotifyWindow(from, until)
        }

        fun combineHongKong(date: LocalDate, hour: Int, minute: Int): Long =
            ZonedDateTime.of(date, LocalTime.of(hour, minute), HkTimeFormat.HK_ZONE)
                .toInstant()
                .toEpochMilli()

        fun hongKongDate(epochMillis: Long): LocalDate =
            Instant.ofEpochMilli(epochMillis).atZone(HkTimeFormat.HK_ZONE).toLocalDate()

        fun hongKongTime(epochMillis: Long): LocalTime =
            Instant.ofEpochMilli(epochMillis).atZone(HkTimeFormat.HK_ZONE).toLocalTime()

        /** Material date picker selection is a UTC local-date epoch, independent of the device zone. */
        fun dateToPickerMillis(date: LocalDate): Long =
            date.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()

        fun pickerMillisToDate(millis: Long): LocalDate =
            Instant.ofEpochMilli(millis).atZone(ZoneOffset.UTC).toLocalDate()
    }
}

@Serializable
enum class BusAlertState(val wireValue: String) {
    ARMED("armed"),
    SENDING("sending"),
    SENT("sent"),
    CANCELLED("cancelled"),
    EXPIRED("expired"),
    FAILED("failed");

    val isTerminal: Boolean
        get() = this == SENT || this == CANCELLED || this == EXPIRED || this == FAILED

    val isActiveOnServer: Boolean
        get() = this == ARMED || this == SENDING

    companion object {
        fun fromWire(raw: String?): BusAlertState? {
            val normalized = raw?.trim()?.lowercase() ?: return null
            return entries.firstOrNull { it.wireValue == normalized }
        }
    }
}

/**
 * Exact route/direction/serviceType/stop target shown in the shared alert sheet
 * and submitted to the backend.
 */
data class BusAlertTarget(
    val route: String,
    val direction: String,
    val serviceType: Int,
    val stopId: String,
    val stopSequence: Int? = null,
    val stopNameTc: String,
    val destTc: String = "",
) {
    val normalizedRoute: String = route.trim().uppercase()
    val normalizedDirection: String = if (direction.equals("I", ignoreCase = true)) "I" else "O"
    val normalizedStopId: String = stopId.trim().uppercase()

    val targetKey: String
        get() = BusAlertCanonical.canonicalTargetKey(
            route = normalizedRoute,
            direction = normalizedDirection,
            serviceType = serviceType,
            stopId = normalizedStopId,
        )

    val directionLabelTc: String
        get() = BusAlertCanonical.directionLabelTc(normalizedDirection)

    val isValidForBackend: Boolean
        get() = BusAlertCanonical.normalizeRoute(normalizedRoute) != null &&
            BusAlertCanonical.normalizeDirection(normalizedDirection) != null &&
            BusAlertCanonical.normalizeServiceType(serviceType) != null &&
            BusAlertCanonical.normalizeStopId(normalizedStopId) != null &&
            (stopSequence == null || stopSequence >= 1)

    companion object {
        fun fromSelection(
            selection: KmbSelection,
            stopSequence: Int? = null,
        ): BusAlertTarget = BusAlertTarget(
            route = selection.route.trim().uppercase(),
            direction = selection.normalizedBound,
            serviceType = BusAlertCanonical.normalizeServiceType(selection.serviceType) ?: 1,
            stopId = selection.stopId.trim().uppercase(),
            stopSequence = stopSequence?.takeIf { it >= 1 },
            stopNameTc = selection.stopNameTc,
            destTc = selection.destTc,
        )

        fun fromStopRoute(
            stopRoute: KmbStopRouteEta,
            stop: KmbStopInfo,
        ): BusAlertTarget = BusAlertTarget(
            route = stopRoute.route.trim().uppercase(),
            direction = stopRoute.normalizedBound,
            serviceType = BusAlertCanonical.normalizeServiceType(stopRoute.serviceType) ?: 1,
            stopId = stop.stopId.trim().uppercase(),
            stopSequence = stopRoute.seq?.takeIf { it >= 1 },
            stopNameTc = stop.nameTc,
            destTc = stopRoute.destTc,
        )

        fun fromRouteStop(
            option: KmbRouteOption,
            stop: KmbRouteStop,
        ): BusAlertTarget = BusAlertTarget(
            route = option.route.trim().uppercase(),
            direction = option.normalizedBound,
            serviceType = BusAlertCanonical.normalizeServiceType(option.serviceType) ?: 1,
            stopId = stop.stopId.trim().uppercase(),
            stopSequence = stop.seq.takeIf { it >= 1 },
            stopNameTc = stop.nameTc,
            destTc = option.destTc,
        )
    }
}

/**
 * Server-confirmed alert record persisted locally so reopening the sheet or app
 * preserves confirmed armed, sending, and stale/terminal states accurately.
 */
@Serializable
data class BusAlertRecord(
    val id: String,
    val state: BusAlertState,
    val expiresAtIso: String,
    val expiresAtEpochMillis: Long,
    val stopId: String,
    val route: String,
    val direction: String,
    val serviceType: Int,
    val stopSequence: Int? = null,
    val leadMinutes: Int,
    val notifyFromIso: String? = null,
    val notifyUntilIso: String? = null,
) {
    val notifyWindow: BusAlertNotifyWindow?
        get() = BusAlertNotifyWindow.fromOptionalIso(notifyFromIso, notifyUntilIso)

    val targetKey: String
        get() = BusAlertCanonical.canonicalTargetKey(
            route = route,
            direction = direction,
            serviceType = serviceType,
            stopId = stopId,
        )

    /**
     * Never claims an alert is still armed after its server expiry window has passed.
     */
    fun effectiveState(nowEpochMillis: Long): BusAlertState =
        if (state == BusAlertState.ARMED && expiresAtEpochMillis <= nowEpochMillis) {
            BusAlertState.EXPIRED
        } else {
            state
        }
}

/**
 * Validated FCM data-only push payload for a one-shot bus arrival alert (wire v1).
 */
data class BusAlertPushPayload(
    val type: String,
    val version: Int,
    val eventId: String,
    val alertId: String,
    val route: String,
    val stopId: String,
    val direction: String,
    val serviceType: Int,
    val stopSequence: Int?,
    val etaAtIso: String,
    val etaAtEpochMillis: Long,
    val stopName: String,
    val expiresAtIso: String,
    val expiresAtEpochMillis: Long,
) {
    val directionLabelTc: String
        get() = BusAlertCanonical.directionLabelTc(direction)

    val targetKey: String
        get() = BusAlertCanonical.canonicalTargetKey(
            route = route,
            direction = direction,
            serviceType = serviceType,
            stopId = stopId,
        )

    companion object {
        const val WIRE_TYPE = "bus_arrival_alert"
        const val WIRE_VERSION = 1
        private const val WIRE_VERSION_STR = "1"
        private const val MAX_STOP_NAME_LENGTH = 120

        private val UUID_V4_REGEX = Regex(
            "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-4[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$"
        )
        private val POSITIVE_INT_STRING_REGEX = Regex("^[1-9][0-9]*$")

        private fun normalizeUuidV4(raw: String?): String? {
            val candidate = raw?.trim() ?: return null
            return candidate.lowercase().takeIf { UUID_V4_REGEX.matches(candidate) }
        }

        /**
         * Parses all FCM v1 data fields as strings, validates exact wire v1 contract values
         * (`type=bus_arrival_alert`, `version=1`, UUIDv4 `eventId` and `alertId`, canonical
         * KMB route/direction/stop/serviceType/stopSequence/timestamps), and drops malformed,
         * stale, or expired pushes.
         */
        fun parseAndValidate(
            data: Map<String, String>,
            nowEpochMillis: Long,
        ): BusAlertPushPayload? {
            val type = data["type"]?.trim() ?: return null
            if (type != WIRE_TYPE) return null

            val versionRaw = data["version"]?.trim() ?: return null
            if (versionRaw != WIRE_VERSION_STR) return null

            val eventId = normalizeUuidV4(data["eventId"]) ?: return null
            val alertId = normalizeUuidV4(data["alertId"]) ?: return null
            val route = BusAlertCanonical.normalizeRoute(data["route"]) ?: return null
            val stopId = BusAlertCanonical.normalizeStopId(data["stopId"]) ?: return null
            val direction = BusAlertCanonical.normalizeDirection(data["direction"]) ?: return null

            val serviceTypeRaw = data["serviceType"]?.trim() ?: return null
            if (!POSITIVE_INT_STRING_REGEX.matches(serviceTypeRaw)) return null
            val serviceType = BusAlertCanonical.normalizeServiceType(serviceTypeRaw) ?: return null

            val rawStopSequence = data["stopSequence"]
            val stopSequence = if (rawStopSequence == null || rawStopSequence.isBlank()) {
                null
            } else {
                val trimmedSeq = rawStopSequence.trim()
                if (!POSITIVE_INT_STRING_REGEX.matches(trimmedSeq)) return null
                trimmedSeq.toIntOrNull()?.takeIf { it >= 1 } ?: return null
            }

            val etaAtRaw = data["etaAt"]?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            val etaAtEpochMillis = BusAlertCanonical.parseIsoEpochMillis(etaAtRaw) ?: return null

            val expiresAtRaw = data["expiresAt"]?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            val expiresAtEpochMillis = BusAlertCanonical.parseIsoEpochMillis(expiresAtRaw) ?: return null

            val stopName = data["stopName"]
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?.take(MAX_STOP_NAME_LENGTH)
                ?: return null

            // Drop expired or stale pushes before displaying any notification.
            if (expiresAtEpochMillis <= nowEpochMillis) return null
            if (etaAtEpochMillis < nowEpochMillis - BusAlertCanonical.STALE_ETA_GRACE_MS) return null

            return BusAlertPushPayload(
                type = WIRE_TYPE,
                version = WIRE_VERSION,
                eventId = eventId,
                alertId = alertId,
                route = route,
                stopId = stopId,
                direction = direction,
                serviceType = serviceType,
                stopSequence = stopSequence,
                etaAtIso = etaAtRaw,
                etaAtEpochMillis = etaAtEpochMillis,
                stopName = stopName,
                expiresAtIso = expiresAtRaw,
                expiresAtEpochMillis = expiresAtEpochMillis,
            )
        }
    }
}
