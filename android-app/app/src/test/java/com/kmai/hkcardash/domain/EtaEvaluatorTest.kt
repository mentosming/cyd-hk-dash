package com.kmai.hkcardash.domain

import com.kmai.hkcardash.data.kmb.KmbArrival
import com.kmai.hkcardash.data.kmb.KmbEtaSnapshot
import com.kmai.hkcardash.data.kmb.KmbSelection
import com.kmai.hkcardash.data.kmb.KmbStopRouteEta
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.OffsetDateTime

class EtaEvaluatorTest {

    private val baseSelection = KmbSelection(
        route = "1A",
        bound = "O",
        serviceType = "1",
        stopId = "B3E60EE895DBBF06",
        stopNameTc = "旺角鐵路站",
        destTc = "尖沙咀碼頭",
    )

    private val t0 = OffsetDateTime.parse("2026-07-17T13:00:00+08:00").toInstant().toEpochMilli()

    @Test
    fun roundsUpMinutesMatchingIosTransitServiceAndHandlesArrivingGraceWindow() {
        val snapshot = KmbEtaSnapshot(
            selection = baseSelection,
            fetchedAtEpochMillis = t0,
            arrivals = listOf(
                KmbArrival(etaSeq = 1, arrivalEpochMillis = t0 - 65_000L), // already departed (>60s past)
                KmbArrival(etaSeq = 2, arrivalEpochMillis = t0 - 30_000L), // within 60s grace -> Arriving
                KmbArrival(etaSeq = 3, arrivalEpochMillis = t0 + 210_000L), // 3m30s -> rounds up to 4
                KmbArrival(etaSeq = 4, arrivalEpochMillis = t0 + 720_000L), // 12m00s -> 12
                KmbArrival(etaSeq = 5, arrivalEpochMillis = t0 + 1_200_000L), // 4th valid arrival capped to 3
            ),
            isDemo = false,
        )

        val evaluated = EtaEvaluator.evaluate(snapshot, nowEpochMillis = t0)
        assertEquals(EtaStatus.LIVE, evaluated.status)
        assertEquals(Freshness.FRESH, evaluated.freshness)
        assertEquals(3, evaluated.upcoming.size)

        assertTrue(evaluated.upcoming[0].isArriving)
        assertEquals(0, evaluated.upcoming[0].minutes)
        assertEquals(4, evaluated.upcoming[1].minutes)
        assertEquals(12, evaluated.upcoming[2].minutes)
    }

    @Test
    fun transitionsTruthfullyFromLiveToStaleToExpiredByFetchAge() {
        val snapshot = KmbEtaSnapshot(
            selection = baseSelection,
            fetchedAtEpochMillis = t0,
            arrivals = listOf(
                KmbArrival(etaSeq = 1, arrivalEpochMillis = t0 + 10 * 60_000L),
            ),
            isDemo = false,
        )

        // 89.999s -> still LIVE (minutes updated against real clock: 8m30.001s -> 9)
        val at89s = EtaEvaluator.evaluate(snapshot, nowEpochMillis = t0 + EtaEvaluator.FRESH_WINDOW_MS - 1L)
        assertEquals(EtaStatus.LIVE, at89s.status)
        assertEquals(Freshness.FRESH, at89s.freshness)
        assertEquals(9, at89s.primaryArrival?.minutes)

        // 90s -> STALE (still computes honest remaining minutes: 8m30s -> 9)
        val at90s = EtaEvaluator.evaluate(snapshot, nowEpochMillis = t0 + EtaEvaluator.FRESH_WINDOW_MS)
        assertEquals(EtaStatus.STALE, at90s.status)
        assertEquals(Freshness.STALE, at90s.freshness)
        assertEquals(9, at90s.primaryArrival?.minutes)

        // 299.999s -> still STALE (5m00.001s -> 6)
        val at299s = EtaEvaluator.evaluate(snapshot, nowEpochMillis = t0 + EtaEvaluator.EXPIRY_WINDOW_MS - 1L)
        assertEquals(EtaStatus.STALE, at299s.status)
        assertEquals(Freshness.STALE, at299s.freshness)
        assertEquals(6, at299s.primaryArrival?.minutes)

        // 300s (5 minutes) -> EXPIRED and refuses to expose stale numeric countdowns
        val at300s = EtaEvaluator.evaluate(snapshot, nowEpochMillis = t0 + EtaEvaluator.EXPIRY_WINDOW_MS)
        assertEquals(EtaStatus.EXPIRED, at300s.status)
        assertEquals(Freshness.EXPIRED, at300s.freshness)
        assertTrue(at300s.upcoming.isEmpty())
    }

    @Test
    fun expiresWhenAllCachedTimedArrivalsHaveDepartedEvenWithinFiveMinutes() {
        val snapshot = KmbEtaSnapshot(
            selection = baseSelection,
            fetchedAtEpochMillis = t0,
            arrivals = listOf(
                KmbArrival(etaSeq = 1, arrivalEpochMillis = t0 + 60_000L), // departs at t0 + 1m
            ),
            isDemo = false,
        )

        // At t0 + 2m01s, the bus departed 61s ago -> past grace window -> EXPIRED
        val evaluated = EtaEvaluator.evaluate(snapshot, nowEpochMillis = t0 + 121_000L)
        assertEquals(EtaStatus.EXPIRED, evaluated.status)
        assertEquals(Freshness.EXPIRED, evaluated.freshness)
        assertTrue(evaluated.upcoming.isEmpty())
    }

    @Test
    fun distinguishesTimetableOnlyFromEmptyAndExpiresBothAtFiveMinutes() {
        val timetableSnapshot = KmbEtaSnapshot(
            selection = baseSelection,
            fetchedAtEpochMillis = t0,
            arrivals = listOf(
                KmbArrival(etaSeq = 1, arrivalEpochMillis = null, remarkTc = "原定班次"),
            ),
            isDemo = false,
        )
        val timetableEval = EtaEvaluator.evaluate(timetableSnapshot, nowEpochMillis = t0 + 10_000L)
        assertEquals(EtaStatus.TIMETABLE_ONLY, timetableEval.status)
        assertEquals(Freshness.FRESH, timetableEval.freshness)
        assertEquals("原定班次", timetableEval.scheduledRemarks.single().remarkTc)

        val timetableExpired = EtaEvaluator.evaluate(timetableSnapshot, nowEpochMillis = t0 + EtaEvaluator.EXPIRY_WINDOW_MS)
        assertEquals(EtaStatus.EXPIRED, timetableExpired.status)

        val emptySnapshot = KmbEtaSnapshot(
            selection = baseSelection,
            fetchedAtEpochMillis = t0,
            arrivals = emptyList(),
            isDemo = false,
        )
        val emptyEval = EtaEvaluator.evaluate(emptySnapshot, nowEpochMillis = t0 + 10_000L)
        assertEquals(EtaStatus.EMPTY, emptyEval.status)
        assertEquals(Freshness.FRESH, emptyEval.freshness)

        val emptyExpired = EtaEvaluator.evaluate(emptySnapshot, nowEpochMillis = t0 + EtaEvaluator.EXPIRY_WINDOW_MS)
        assertEquals(EtaStatus.EXPIRED, emptyExpired.status)
    }

    @Test
    fun demoSnapshotIsNeverLabeledLive() {
        val demo = KmbDemoFixtures.buildDemoSnapshot(t0)
        val evaluated = EtaEvaluator.evaluate(demo, nowEpochMillis = t0)
        assertTrue(evaluated.isDemo)
        assertEquals(EtaStatus.DEMO, evaluated.status)
        assertEquals(Freshness.DEMO, evaluated.freshness)
        assertFalse(evaluated.status == EtaStatus.LIVE)
        assertEquals(3, evaluated.upcoming.size)
    }

    @Test
    fun handlesScheduledRemarkIndependentlyOfEtaPresenceAndRejectsDepartedStopRows() {
        val stopRoute = KmbStopRouteEta(
            stopId = "B3E60EE895DBBF06",
            route = "1A",
            bound = "O",
            serviceType = "1",
            destTc = "尖沙咀碼頭",
            arrivals = listOf(
                KmbArrival(etaSeq = 1, arrivalEpochMillis = t0 - 90_000L, remarkTc = ""), // departed -> rejected
                KmbArrival(etaSeq = 2, arrivalEpochMillis = t0 + 180_000L, remarkTc = "原定班次"), // timed + remark
                KmbArrival(etaSeq = 3, arrivalEpochMillis = null, remarkTc = "原定班次"), // null ETA + remark
            ),
        )

        val liveEval = EtaEvaluator.evaluateStopRoute(
            stopRoute = stopRoute,
            stopNameTc = "旺角鐵路站",
            fetchedAtEpochMillis = t0,
            nowEpochMillis = t0,
        )
        assertEquals(EtaStatus.LIVE, liveEval.status)
        assertEquals(1, liveEval.upcoming.size)
        assertEquals(3, liveEval.primaryArrival?.minutes)
        assertTrue(liveEval.primaryArrival?.isScheduledRemark == true)
        assertEquals(1, liveEval.scheduledRemarks.size)
        assertTrue(liveEval.scheduledRemarks.single().isScheduledRemark)

        val expiredEval = EtaEvaluator.evaluateStopRoute(
            stopRoute = stopRoute,
            stopNameTc = "旺角鐵路站",
            fetchedAtEpochMillis = t0,
            nowEpochMillis = t0 + EtaEvaluator.EXPIRY_WINDOW_MS,
        )
        assertEquals(EtaStatus.EXPIRED, expiredEval.status)
        assertTrue(expiredEval.upcoming.isEmpty())
    }
}
