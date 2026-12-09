package com.kmai.hkcardash.data.kmb

import kotlinx.serialization.Serializable

/**
 * A single route + bound + service type entry returned by DATA.GOV.HK KMB `/route/`.
 */
@Serializable
data class KmbRouteOption(
    val route: String,
    val bound: String,
    val serviceType: String,
    val origTc: String,
    val origEn: String = "",
    val destTc: String,
    val destEn: String = "",
) {
    val normalizedBound: String
        get() = if (bound.equals("I", ignoreCase = true)) "I" else "O"

    val directionPathSegment: String
        get() = if (normalizedBound == "I") "inbound" else "outbound"

    val directionLabelTc: String
        get() = if (normalizedBound == "I") "回程" else "去程"

    val key: String
        get() = "${route.uppercase()}|$normalizedBound|$serviceType"
}

/**
 * Stop sequence reference returned by `/route-stop/{route}/{dir}/{service_type}`.
 */
data class KmbRouteStopRef(
    val stopId: String,
    val seq: Int,
)

/**
 * Resolved KMB stop metadata returned by `/stop` or `/stop/{stop_id}`.
 */
@Serializable
data class KmbStopInfo(
    val stopId: String,
    val nameTc: String,
    val nameEn: String = "",
    val lat: Double? = null,
    val lng: Double? = null,
) {
    val hasCoordinates: Boolean
        get() = lat != null && lng != null && lat.isFinite() && lng.isFinite()
}

/**
 * Ordered stop along a specific route + direction + service type.
 */
@Serializable
data class KmbRouteStop(
    val stopId: String,
    val seq: Int,
    val nameTc: String,
    val nameEn: String = "",
    val lat: Double? = null,
    val lng: Double? = null,
) {
    val hasCoordinates: Boolean
        get() = lat != null && lng != null && lat.isFinite() && lng.isFinite()
}

/**
 * Persisted user selection for the Today KMB Bus ETA card and Glance widget.
 */
@Serializable
data class KmbSelection(
    val route: String,
    val bound: String,
    val serviceType: String = "1",
    val stopId: String,
    val stopNameTc: String,
    val stopNameEn: String = "",
    val origTc: String = "",
    val destTc: String,
    val destEn: String = "",
) {
    val normalizedBound: String
        get() = if (bound.equals("I", ignoreCase = true)) "I" else "O"

    val directionPathSegment: String
        get() = if (normalizedBound == "I") "inbound" else "outbound"

    val directionLabelTc: String
        get() = if (normalizedBound == "I") "回程" else "去程"

    val selectionKey: String
        get() = "kmb:${route.uppercase()}:$normalizedBound:$serviceType:$stopId"
}

/**
 * Single ETA row returned by KMB `/eta/{stop}/{route}/{service_type}` after
 * filtering by direction and service type.
 *
 * [arrivalEpochMillis] is the absolute arrival instant when KMB provides a live
 * or scheduled ISO-8601 timestamp, or `null` when KMB returns `eta: null`
 * (e.g. timetable-only / remark-only row without GPS ETA).
 */
@Serializable
data class KmbArrival(
    val etaSeq: Int,
    val arrivalEpochMillis: Long?,
    val destTc: String = "",
    val destEn: String = "",
    val remarkTc: String = "",
    val remarkEn: String = "",
    val dataTimestampEpochMillis: Long? = null,
)

/**
 * Persisted snapshot shared by the Compose Today screen and the Glance widget.
 *
 * Always stores absolute arrival timestamps and the true fetch time so both
 * app and widget can compute honest countdowns, staleness, and expiry without
 * ever freezing stale minutes.
 */
@Serializable
data class KmbEtaSnapshot(
    val selection: KmbSelection,
    val fetchedAtEpochMillis: Long,
    val generatedAtEpochMillis: Long? = null,
    val arrivals: List<KmbArrival>,
    val isDemo: Boolean = false,
)

/**
 * Grouped route + direction + exact numeric service_type arrivals returned by
 * KMB `/stop-eta/{stop_id}` for a single stop.
 */
@Serializable
data class KmbStopRouteEta(
    val stopId: String,
    val route: String,
    val bound: String,
    val serviceType: String = "1",
    val seq: Int? = null,
    val destTc: String = "",
    val destEn: String = "",
    val arrivals: List<KmbArrival>,
) {
    val normalizedBound: String
        get() = if (bound.equals("I", ignoreCase = true)) "I" else "O"

    val directionLabelTc: String
        get() = if (normalizedBound == "I") "回程" else "去程"

    val key: String
        get() = "${route.uppercase()}|$normalizedBound|$serviceType"

    fun toSelection(
        stopNameTc: String,
        stopNameEn: String = "",
        origTc: String = "",
    ): KmbSelection = KmbSelection(
        route = route.uppercase(),
        bound = normalizedBound,
        serviceType = serviceType,
        stopId = stopId,
        stopNameTc = stopNameTc,
        stopNameEn = stopNameEn,
        origTc = origTc,
        destTc = destTc,
        destEn = destEn,
    )
}

/**
 * Complete `/stop-eta/{stop_id}` fetch snapshot with true fetch timestamp.
 */
@Serializable
data class KmbStopEtaSnapshot(
    val stopId: String,
    val fetchedAtEpochMillis: Long,
    val generatedAtEpochMillis: Long? = null,
    val routes: List<KmbStopRouteEta>,
)
