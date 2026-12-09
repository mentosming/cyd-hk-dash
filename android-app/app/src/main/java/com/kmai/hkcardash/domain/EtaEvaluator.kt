package com.kmai.hkcardash.domain

import com.kmai.hkcardash.data.kmb.KmbEtaSnapshot
import com.kmai.hkcardash.data.kmb.KmbSelection
import com.kmai.hkcardash.data.kmb.KmbStopRouteEta
import kotlin.math.ceil
import kotlin.math.max

enum class Freshness {
    FRESH,
    STALE,
    EXPIRED,
    DEMO,
}

enum class EtaStatus {
    LIVE,
    STALE,
    EXPIRED,
    TIMETABLE_ONLY,
    EMPTY,
    DEMO,
}

data class ComputedArrival(
    val etaSeq: Int,
    val arrivalEpochMillis: Long,
    val minutes: Int,
    val isArriving: Boolean,
    val remarkTc: String,
    val remarkEn: String,
) {
    /**
     * True when KMB marks this departure as a scheduled timetable trip (`原定班次`),
     * independent of whether an ETA timestamp is present.
     */
    val isScheduledRemark: Boolean
        get() = remarkTc.contains("原定班次") || remarkEn.contains("Scheduled", ignoreCase = true)
}

data class ScheduledRemark(
    val etaSeq: Int,
    val remarkTc: String,
    val remarkEn: String,
) {
    val isScheduledRemark: Boolean
        get() = remarkTc.contains("原定班次") || remarkEn.contains("Scheduled", ignoreCase = true)
}

data class EvaluatedEta(
    val selection: KmbSelection,
    val status: EtaStatus,
    val freshness: Freshness,
    val upcoming: List<ComputedArrival>,
    val scheduledRemarks: List<ScheduledRemark>,
    val fetchedAtEpochMillis: Long,
    val generatedAtEpochMillis: Long?,
    val ageMillis: Long,
    val isDemo: Boolean,
) {
    val primaryArrival: ComputedArrival?
        get() = upcoming.firstOrNull()

    val secondaryArrivals: List<ComputedArrival>
        get() = upcoming.drop(1)
}

/**
 * Pure, deterministic evaluator that computes live countdown minutes,
 * freshness, staleness, and expiry from absolute arrival timestamps and
 * the true fetch timestamp.
 */
object EtaEvaluator {
    /** Under 90 seconds since last successful fetch = live / fresh. */
    const val FRESH_WINDOW_MS: Long = 90_000L

    /** 5 minutes or older since last successful fetch = expired. */
    const val EXPIRY_WINDOW_MS: Long = 300_000L

    /** Keep showing "即將到達" up to 60 seconds after the nominal arrival timestamp. */
    const val DEPARTED_GRACE_MS: Long = 60_000L

    /** Cap displayed minutes at 250, matching iOS TransitService. */
    const val MAX_DISPLAY_MINUTES: Int = 250

    /** Maximum number of upcoming departures displayed on the card and widget. */
    const val MAX_UPCOMING_COUNT: Int = 3

    fun evaluate(snapshot: KmbEtaSnapshot, nowEpochMillis: Long): EvaluatedEta {
        val ageMillis = max(0L, nowEpochMillis - snapshot.fetchedAtEpochMillis)

        val upcoming = ArrayList<ComputedArrival>()
        val scheduled = ArrayList<ScheduledRemark>()
        var hadTimedArrivals = false

        for (arrival in snapshot.arrivals.sortedBy { it.etaSeq }) {
            val etaMillis = arrival.arrivalEpochMillis
            if (etaMillis == null) {
                scheduled.add(
                    ScheduledRemark(
                        etaSeq = arrival.etaSeq,
                        remarkTc = arrival.remarkTc,
                        remarkEn = arrival.remarkEn,
                    )
                )
                continue
            }

            hadTimedArrivals = true
            val diffMillis = etaMillis - nowEpochMillis
            if (diffMillis < -DEPARTED_GRACE_MS) {
                // Departure already passed beyond grace window.
                continue
            }

            if (upcoming.size < MAX_UPCOMING_COUNT) {
                val mins = computeRoundedUpMinutes(diffMillis)
                upcoming.add(
                    ComputedArrival(
                        etaSeq = arrival.etaSeq,
                        arrivalEpochMillis = etaMillis,
                        minutes = mins,
                        isArriving = mins == 0,
                        remarkTc = arrival.remarkTc,
                        remarkEn = arrival.remarkEn,
                    )
                )
            }
        }

        if (snapshot.isDemo) {
            return EvaluatedEta(
                selection = snapshot.selection,
                status = EtaStatus.DEMO,
                freshness = Freshness.DEMO,
                upcoming = upcoming,
                scheduledRemarks = scheduled,
                fetchedAtEpochMillis = snapshot.fetchedAtEpochMillis,
                generatedAtEpochMillis = snapshot.generatedAtEpochMillis,
                ageMillis = ageMillis,
                isDemo = true,
            )
        }

        val isTimeExpired = ageMillis >= EXPIRY_WINDOW_MS
        val allTimedDeparted = hadTimedArrivals && upcoming.isEmpty()

        if (isTimeExpired || allTimedDeparted) {
            return EvaluatedEta(
                selection = snapshot.selection,
                status = EtaStatus.EXPIRED,
                freshness = Freshness.EXPIRED,
                upcoming = emptyList(),
                scheduledRemarks = scheduled,
                fetchedAtEpochMillis = snapshot.fetchedAtEpochMillis,
                generatedAtEpochMillis = snapshot.generatedAtEpochMillis,
                ageMillis = ageMillis,
                isDemo = false,
            )
        }

        val freshness = if (ageMillis < FRESH_WINDOW_MS) Freshness.FRESH else Freshness.STALE

        val status = when {
            upcoming.isNotEmpty() -> {
                if (freshness == Freshness.FRESH) EtaStatus.LIVE else EtaStatus.STALE
            }
            scheduled.isNotEmpty() -> EtaStatus.TIMETABLE_ONLY
            else -> EtaStatus.EMPTY
        }

        return EvaluatedEta(
            selection = snapshot.selection,
            status = status,
            freshness = freshness,
            upcoming = upcoming,
            scheduledRemarks = scheduled,
            fetchedAtEpochMillis = snapshot.fetchedAtEpochMillis,
            generatedAtEpochMillis = snapshot.generatedAtEpochMillis,
            ageMillis = ageMillis,
            isDemo = false,
        )
    }

    fun evaluateStopRoute(
        stopRoute: KmbStopRouteEta,
        stopNameTc: String,
        stopNameEn: String = "",
        fetchedAtEpochMillis: Long,
        generatedAtEpochMillis: Long? = null,
        nowEpochMillis: Long,
    ): EvaluatedEta {
        val snapshot = KmbEtaSnapshot(
            selection = stopRoute.toSelection(stopNameTc = stopNameTc, stopNameEn = stopNameEn),
            fetchedAtEpochMillis = fetchedAtEpochMillis,
            generatedAtEpochMillis = generatedAtEpochMillis,
            arrivals = stopRoute.arrivals,
            isDemo = false,
        )
        return evaluate(snapshot, nowEpochMillis)
    }

    /**
     * Rounds positive remaining time UP to the next whole minute (e.g. 3m30s -> 4),
     * matching iOS `TransitService.parseBusETA`, and returns 0 ("即將到達") for <= 0s.
     */
    internal fun computeRoundedUpMinutes(diffMillis: Long): Int {
        if (diffMillis <= 0L) return 0
        val rounded = ceil(diffMillis.toDouble() / 60_000.0).toInt()
        return rounded.coerceIn(1, MAX_DISPLAY_MINUTES)
    }
}
