package com.kmai.hkcardash.domain

import com.kmai.hkcardash.alerts.BusAlertCanonical
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder

/**
 * Pure URI helper for deep-linking from the Glance Home Screen Widget,
 * backend canonical `hkcardash://bus/stop` links, and bus arrival alert
 * notifications into Compose screens without Android framework dependencies.
 */
object KmbDeepLink {
    const val SCHEME = "hkcardash"
    const val HOST = "today"
    const val PATH_KMB = "/kmb"
    const val HOST_BUS = "bus"
    const val PATH_STOP = "/stop"

    enum class Destination {
        TODAY,
        MAP,
    }

    data class Payload(
        val route: String? = null,
        val bound: String? = null,
        val serviceType: String? = null,
        val stopId: String? = null,
        val openPicker: Boolean = false,
        val triggerRefresh: Boolean = true,
        val destination: Destination = Destination.TODAY,
        val stopSequence: Int? = null,
        val alertId: String? = null,
        val expiresAtEpochMillis: Long? = null,
    ) {
        fun isExpiredAlert(nowEpochMillis: Long): Boolean =
            expiresAtEpochMillis != null && expiresAtEpochMillis <= nowEpochMillis
    }

    fun buildUriString(
        route: String? = null,
        bound: String? = null,
        serviceType: String? = null,
        stopId: String? = null,
        openPicker: Boolean = false,
        triggerRefresh: Boolean = true,
    ): String {
        val params = buildList {
            if (!route.isNullOrBlank()) add("route=${encode(route.trim().uppercase())}")
            if (!bound.isNullOrBlank()) add("bound=${encode(bound.trim().uppercase())}")
            if (!serviceType.isNullOrBlank()) add("serviceType=${encode(serviceType.trim())}")
            if (!stopId.isNullOrBlank()) add("stop=${encode(stopId.trim())}")
            if (openPicker) add("picker=1")
            add(if (triggerRefresh) "refresh=1" else "refresh=0")
        }
        val query = if (params.isEmpty()) "" else "?${params.joinToString("&")}"
        return "$SCHEME://$HOST$PATH_KMB$query"
    }

    /**
     * Builds the backend canonical `hkcardash://bus/stop` deep-link URL targeting
     * exact BusMap stop + route + direction + serviceType (+ optional stopSequence).
     */
    fun buildBusStopUriString(
        stopId: String,
        route: String,
        direction: String,
        serviceType: Int,
        stopSequence: Int? = null,
        alertId: String? = null,
        expiresAtEpochMillis: Long? = null,
    ): String {
        val params = buildList {
            add("stopId=${encode(stopId.trim().uppercase())}")
            add("route=${encode(route.trim().uppercase())}")
            add("direction=${encode(direction.trim().uppercase())}")
            add("serviceType=${encode(serviceType.toString())}")
            if (stopSequence != null && stopSequence >= 1) {
                add("stopSequence=$stopSequence")
            }
            if (!alertId.isNullOrBlank()) {
                add("alertId=${encode(alertId.trim().lowercase())}")
            }
            if (expiresAtEpochMillis != null && expiresAtEpochMillis > 0L) {
                add("expiresAt=$expiresAtEpochMillis")
            }
        }
        return "$SCHEME://$HOST_BUS$PATH_STOP?${params.joinToString("&")}"
    }

    /**
     * Builds a trusted KMB deep-link targeting exact BusMap route + stop selection
     * for a delivered one-shot bus arrival alert.
     */
    fun buildMapAlertUriString(
        route: String,
        bound: String,
        serviceType: Int,
        stopId: String,
        stopSequence: Int? = null,
        alertId: String? = null,
        expiresAtEpochMillis: Long? = null,
    ): String {
        val params = buildList {
            add("dest=map")
            add("route=${encode(route.trim().uppercase())}")
            add("bound=${encode(bound.trim().uppercase())}")
            add("serviceType=${encode(serviceType.toString())}")
            add("stop=${encode(stopId.trim().uppercase())}")
            if (stopSequence != null && stopSequence >= 1) {
                add("seq=$stopSequence")
            }
            if (!alertId.isNullOrBlank()) {
                add("alertId=${encode(alertId.trim().lowercase())}")
            }
            if (expiresAtEpochMillis != null && expiresAtEpochMillis > 0L) {
                add("expiresAt=$expiresAtEpochMillis")
            }
            add("refresh=1")
        }
        return "$SCHEME://$HOST$PATH_KMB?${params.joinToString("&")}"
    }

    fun parse(
        uriString: String?,
        nowEpochMillis: Long? = null,
    ): Payload? {
        if (uriString.isNullOrBlank()) return null
        val uri = try {
            URI(uriString)
        } catch (_: Exception) {
            return null
        }
        if (!SCHEME.equals(uri.scheme, ignoreCase = true)) return null

        val host = uri.host?.lowercase() ?: return null
        val path = uri.path.orEmpty()
        val isCanonicalBusStop = host == HOST_BUS && path == PATH_STOP
        val isTodayKmb = host == HOST && (path == PATH_KMB || path == "" || path == "/")
        if (!isCanonicalBusStop && !isTodayKmb) return null

        val queryMap = LinkedHashMap<String, String>()
        val rawQuery = uri.rawQuery.orEmpty()
        if (rawQuery.isNotEmpty()) {
            for (pair in rawQuery.split('&')) {
                if (pair.isEmpty()) continue
                val eq = pair.indexOf('=')
                if (eq <= 0) continue
                val k = decode(pair.substring(0, eq))
                val v = decode(pair.substring(eq + 1))
                queryMap[k] = v
            }
        }

        val destination = if (isCanonicalBusStop || queryMap["dest"].equals("map", ignoreCase = true)) {
            Destination.MAP
        } else {
            Destination.TODAY
        }

        val rawExpires = queryMap["expiresAt"]?.trim()
        val expiresAtEpochMillis = if (!rawExpires.isNullOrEmpty()) {
            parseExpiresAtEpochMillis(rawExpires) ?: return null
        } else {
            null
        }
        if (nowEpochMillis != null && expiresAtEpochMillis != null && expiresAtEpochMillis <= nowEpochMillis) {
            return null
        }

        val rawSeq = queryMap["stopSequence"] ?: queryMap["seq"]
        val (seqValid, stopSequence) = BusAlertCanonical.parseOptionalStopSequence(rawSeq)
        if (!seqValid) return null

        val rawAlertId = queryMap["alertId"]?.trim()
        val alertId = if (!rawAlertId.isNullOrEmpty()) {
            BusAlertCanonical.normalizeUuid(rawAlertId) ?: return null
        } else {
            null
        }

        val rawRoute = queryMap["route"]?.trim()
        val rawBound = (queryMap["direction"] ?: queryMap["bound"])?.trim()
        val rawServiceType = queryMap["serviceType"]?.trim()
        val rawStopId = (queryMap["stopId"] ?: queryMap["stop"])?.trim()

        if (destination == Destination.MAP) {
            val route = BusAlertCanonical.normalizeRoute(rawRoute) ?: return null
            val bound = BusAlertCanonical.normalizeDirection(rawBound) ?: return null
            val serviceType = BusAlertCanonical.normalizeServiceType(rawServiceType) ?: return null
            val stopId = BusAlertCanonical.normalizeStopId(rawStopId) ?: return null

            return Payload(
                route = route,
                bound = bound,
                serviceType = serviceType.toString(),
                stopId = stopId,
                openPicker = false,
                triggerRefresh = queryMap["refresh"] != "0" &&
                    !queryMap["refresh"].equals("false", ignoreCase = true),
                destination = Destination.MAP,
                stopSequence = stopSequence,
                alertId = alertId,
                expiresAtEpochMillis = expiresAtEpochMillis,
            )
        }

        val normalizedRoute = if (!rawRoute.isNullOrEmpty()) {
            BusAlertCanonical.normalizeRoute(rawRoute) ?: return null
        } else {
            null
        }
        val normalizedBound = if (!rawBound.isNullOrEmpty()) {
            BusAlertCanonical.normalizeDirection(rawBound) ?: return null
        } else {
            null
        }
        val normalizedServiceType = if (!rawServiceType.isNullOrEmpty()) {
            BusAlertCanonical.normalizeServiceType(rawServiceType)?.toString() ?: return null
        } else {
            null
        }
        val normalizedStopId = if (!rawStopId.isNullOrEmpty()) {
            BusAlertCanonical.normalizeStopId(rawStopId) ?: return null
        } else {
            null
        }

        return Payload(
            route = normalizedRoute,
            bound = normalizedBound,
            serviceType = normalizedServiceType,
            stopId = normalizedStopId,
            openPicker = queryMap["picker"] == "1" || queryMap["picker"].equals("true", ignoreCase = true),
            triggerRefresh = queryMap["refresh"] != "0" && !queryMap["refresh"].equals("false", ignoreCase = true),
            destination = Destination.TODAY,
            stopSequence = stopSequence,
            alertId = alertId,
            expiresAtEpochMillis = expiresAtEpochMillis,
        )
    }

    private fun parseExpiresAtEpochMillis(raw: String): Long? {
        val numeric = raw.toLongOrNull()
        if (numeric != null) {
            return numeric.takeIf { it > 0L }
        }
        return BusAlertCanonical.parseIsoEpochMillis(raw)
    }

    private fun encode(s: String): String = URLEncoder.encode(s, Charsets.UTF_8.name())
    private fun decode(s: String): String = URLDecoder.decode(s, Charsets.UTF_8.name())
}
