package com.kmai.hkcardash.ui.today

import com.kmai.hkcardash.data.kmb.KmbArrival
import com.kmai.hkcardash.data.kmb.KmbEtaSnapshot
import com.kmai.hkcardash.data.kmb.KmbSelection
import com.kmai.hkcardash.domain.EtaEvaluator
import com.kmai.hkcardash.domain.EtaStatus
import com.kmai.hkcardash.domain.KmbDemoFixtures
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.OffsetDateTime

class TodayEtaLabelsTest {

    private val route1Selection = KmbSelection(
        route = "1",
        bound = "O",
        serviceType = "1",
        stopId = "E001000000000001",
        stopNameTc = "竹園邨總站",
        destTc = "尖沙咀碼頭",
    )

    private val t0 = OffsetDateTime.parse("2026-07-17T13:00:00+08:00").toInstant().toEpochMilli()

    @Test
    fun allScheduledTimedSnapshotNeverClaimsLiveWhileKeepingClockAndUpdate() {
        val snapshot = KmbEtaSnapshot(
            selection = route1Selection,
            fetchedAtEpochMillis = t0,
            arrivals = listOf(
                KmbArrival(etaSeq = 1, arrivalEpochMillis = t0 + 4 * 60_000L, remarkTc = "原定班次", remarkEn = "Scheduled Bus"),
                KmbArrival(etaSeq = 2, arrivalEpochMillis = t0 + 16 * 60_000L, remarkTc = "原定班次", remarkEn = "Scheduled Bus"),
                KmbArrival(etaSeq = 3, arrivalEpochMillis = t0 + 28 * 60_000L, remarkTc = "原定班次", remarkEn = "Scheduled Bus"),
            ),
            isDemo = false,
        )

        val evaluated = EtaEvaluator.evaluate(snapshot, nowEpochMillis = t0 + 10_000L)
        assertEquals(EtaStatus.LIVE, evaluated.status)
        assertEquals(TimedArrivalMix.ALL_SCHEDULED, classifyTimedArrivals(evaluated))

        val caption = heroStatusCaption(evaluated)
        assertEquals("原定班次 · 最後更新 13:00:00", caption)
        assertFalse(caption.contains("實時"))

        val pill = resolveStatusPill(evaluated, isRefreshing = false)
        assertEquals(StatusPillSpec("原定班次", StatusPillTone.SCHEDULED), pill)
        assertFalse(pill.label.contains("實時"))

        evaluated.upcoming.forEach { arrival ->
            assertEquals("原定班次", arrivalRowBadge(arrival, TimedArrivalMix.ALL_SCHEDULED, isDemo = false))
        }
        evaluated.secondaryArrivals.forEach { arrival ->
            assertEquals("原定", secondaryChipTag(arrival, TimedArrivalMix.ALL_SCHEDULED, isDemo = false))
        }

        assertEquals("原定班次 · 更新 13:00", glanceWidgetFootnote(evaluated))
        assertEquals("原定班次", mapRouteRemarkText(evaluated))
        assertEquals("16分 · 28分", mapSecondaryArrivalsText(evaluated))
    }

    @Test
    fun allScheduledTimedSnapshotPreservesStaleSemantics() {
        val snapshot = KmbEtaSnapshot(
            selection = route1Selection,
            fetchedAtEpochMillis = t0,
            arrivals = listOf(
                KmbArrival(etaSeq = 1, arrivalEpochMillis = t0 + 10 * 60_000L, remarkTc = "原定班次"),
                KmbArrival(etaSeq = 2, arrivalEpochMillis = t0 + 22 * 60_000L, remarkTc = "原定班次"),
            ),
            isDemo = false,
        )

        val staleEval = EtaEvaluator.evaluate(snapshot, nowEpochMillis = t0 + EtaEvaluator.FRESH_WINDOW_MS)
        assertEquals(EtaStatus.STALE, staleEval.status)
        assertEquals(TimedArrivalMix.ALL_SCHEDULED, classifyTimedArrivals(staleEval))

        assertEquals("原定班次 · 資料可能過時 · 更新 13:00:00", heroStatusCaption(staleEval))
        assertEquals(StatusPillSpec("原定 · 可能過時", StatusPillTone.STALE), resolveStatusPill(staleEval, isRefreshing = false))
        assertEquals("原定班次 · 可能過時 · 更新 13:00", glanceWidgetFootnote(staleEval))
    }

    @Test
    fun mixedSnapshotLivePrimaryAndScheduledSecondaryDifferentiatesRowsAndChips() {
        val snapshot = KmbEtaSnapshot(
            selection = route1Selection,
            fetchedAtEpochMillis = t0,
            arrivals = listOf(
                KmbArrival(etaSeq = 1, arrivalEpochMillis = t0 + 3 * 60_000L, remarkTc = ""),
                KmbArrival(etaSeq = 2, arrivalEpochMillis = t0 + 15 * 60_000L, remarkTc = "原定班次"),
                KmbArrival(etaSeq = 3, arrivalEpochMillis = t0 + 27 * 60_000L, remarkTc = "原定班次"),
            ),
            isDemo = false,
        )

        val evaluated = EtaEvaluator.evaluate(snapshot, nowEpochMillis = t0)
        assertEquals(TimedArrivalMix.MIXED, classifyTimedArrivals(evaluated))

        assertEquals("實時／原定 · 最後更新 13:00:00", heroStatusCaption(evaluated))
        assertEquals(StatusPillSpec("實時／原定", StatusPillTone.SCHEDULED), resolveStatusPill(evaluated, isRefreshing = false))

        assertEquals("實時", arrivalRowBadge(evaluated.upcoming[0], TimedArrivalMix.MIXED, isDemo = false))
        assertEquals("原定班次", arrivalRowBadge(evaluated.upcoming[1], TimedArrivalMix.MIXED, isDemo = false))
        assertEquals("原定班次", arrivalRowBadge(evaluated.upcoming[2], TimedArrivalMix.MIXED, isDemo = false))

        assertEquals("原定", secondaryChipTag(evaluated.secondaryArrivals[0], TimedArrivalMix.MIXED, isDemo = false))
        assertEquals("原定", secondaryChipTag(evaluated.secondaryArrivals[1], TimedArrivalMix.MIXED, isDemo = false))

        assertEquals("實時／原定 · 更新 13:00", glanceWidgetFootnote(evaluated))
        assertEquals("15分(原定) · 27分(原定)", mapSecondaryArrivalsText(evaluated))
        assertNull(mapRouteRemarkText(evaluated))
    }

    @Test
    fun mixedSnapshotScheduledPrimaryAndLiveSecondaryAvoidsClaimingScheduledIsLive() {
        val snapshot = KmbEtaSnapshot(
            selection = route1Selection,
            fetchedAtEpochMillis = t0,
            arrivals = listOf(
                KmbArrival(etaSeq = 1, arrivalEpochMillis = t0 + 5 * 60_000L, remarkTc = "", remarkEn = "Scheduled Bus"),
                KmbArrival(etaSeq = 2, arrivalEpochMillis = t0 + 12 * 60_000L, remarkTc = ""),
            ),
            isDemo = false,
        )

        val evaluated = EtaEvaluator.evaluate(snapshot, nowEpochMillis = t0)
        assertEquals(TimedArrivalMix.MIXED, classifyTimedArrivals(evaluated))

        assertEquals("實時／原定 · 最後更新 13:00:00", heroStatusCaption(evaluated))
        assertEquals(StatusPillSpec("實時／原定", StatusPillTone.SCHEDULED), resolveStatusPill(evaluated, isRefreshing = false))

        assertEquals("原定班次", arrivalRowBadge(evaluated.upcoming[0], TimedArrivalMix.MIXED, isDemo = false))
        assertEquals("實時", arrivalRowBadge(evaluated.upcoming[1], TimedArrivalMix.MIXED, isDemo = false))
        assertEquals("實時", secondaryChipTag(evaluated.secondaryArrivals[0], TimedArrivalMix.MIXED, isDemo = false))

        assertEquals("原定班次", mapRouteRemarkText(evaluated))
        assertEquals("12分(實時)", mapSecondaryArrivalsText(evaluated))
    }

    @Test
    fun allLiveSnapshotPreservesGenuineLiveLabelsAndCleanChips() {
        val snapshot = KmbEtaSnapshot(
            selection = route1Selection,
            fetchedAtEpochMillis = t0,
            arrivals = listOf(
                KmbArrival(etaSeq = 1, arrivalEpochMillis = t0 + 3 * 60_000L),
                KmbArrival(etaSeq = 2, arrivalEpochMillis = t0 + 11 * 60_000L),
                KmbArrival(etaSeq = 3, arrivalEpochMillis = t0 + 19 * 60_000L),
            ),
            isDemo = false,
        )

        val evaluated = EtaEvaluator.evaluate(snapshot, nowEpochMillis = t0)
        assertEquals(TimedArrivalMix.ALL_LIVE, classifyTimedArrivals(evaluated))

        assertEquals("實時 · 最後更新 13:00:00", heroStatusCaption(evaluated))
        assertEquals(StatusPillSpec("實時", StatusPillTone.LIVE), resolveStatusPill(evaluated, isRefreshing = false))
        evaluated.upcoming.forEach { arrival ->
            assertNull(arrivalRowBadge(arrival, TimedArrivalMix.ALL_LIVE, isDemo = false))
        }
        evaluated.secondaryArrivals.forEach { arrival ->
            assertNull(secondaryChipTag(arrival, TimedArrivalMix.ALL_LIVE, isDemo = false))
        }
        assertEquals("更新 13:00 · DATA.GOV.HK", glanceWidgetFootnote(evaluated))
        assertEquals("11分 · 19分", mapSecondaryArrivalsText(evaluated))
    }

    @Test
    fun demoExpiredTimetableAndEmptyStatesRemainPreserved() {
        val demoEval = EtaEvaluator.evaluate(KmbDemoFixtures.buildDemoSnapshot(t0), nowEpochMillis = t0)
        assertEquals("示範數據 · 非實時", heroStatusCaption(demoEval))
        assertEquals(StatusPillSpec("示範 · 非實時", StatusPillTone.DEMO), resolveStatusPill(demoEval, isRefreshing = false))
        assertEquals("示範數據 · 非實時", glanceWidgetFootnote(demoEval))
        assertNull(arrivalRowBadge(demoEval.upcoming[0], classifyTimedArrivals(demoEval), isDemo = true))
        assertNull(secondaryChipTag(demoEval.secondaryArrivals[0], classifyTimedArrivals(demoEval), isDemo = true))

        val expiredSnapshot = KmbEtaSnapshot(
            selection = route1Selection,
            fetchedAtEpochMillis = t0,
            arrivals = listOf(KmbArrival(etaSeq = 1, arrivalEpochMillis = t0 + 10 * 60_000L, remarkTc = "原定班次")),
            isDemo = false,
        )
        val expiredEval = EtaEvaluator.evaluate(expiredSnapshot, nowEpochMillis = t0 + EtaEvaluator.EXPIRY_WINDOW_MS)
        assertEquals(StatusPillSpec("已過期", StatusPillTone.EXPIRED), resolveStatusPill(expiredEval, isRefreshing = false))
        assertTrue(glanceWidgetFootnote(expiredEval).contains("請更新"))

        val timetableSnapshot = KmbEtaSnapshot(
            selection = route1Selection,
            fetchedAtEpochMillis = t0,
            arrivals = listOf(KmbArrival(etaSeq = 1, arrivalEpochMillis = null, remarkTc = "原定班次")),
            isDemo = false,
        )
        val timetableEval = EtaEvaluator.evaluate(timetableSnapshot, nowEpochMillis = t0)
        assertEquals(StatusPillSpec("時間表", StatusPillTone.SCHEDULED), resolveStatusPill(timetableEval, isRefreshing = false))
        assertEquals("無實時定位 · 更新 13:00", glanceWidgetFootnote(timetableEval))

        val emptySnapshot = KmbEtaSnapshot(
            selection = route1Selection,
            fetchedAtEpochMillis = t0,
            arrivals = emptyList(),
            isDemo = false,
        )
        val emptyEval = EtaEvaluator.evaluate(emptySnapshot, nowEpochMillis = t0)
        assertEquals(StatusPillSpec("暫無班次", StatusPillTone.NEUTRAL), resolveStatusPill(emptyEval, isRefreshing = false))
        assertEquals(StatusPillSpec("更新中…", StatusPillTone.REFRESHING), resolveStatusPill(emptyEval, isRefreshing = true))
        assertEquals(StatusPillSpec("未知", StatusPillTone.EXPIRED), resolveStatusPill(null, isRefreshing = false))
    }
}
