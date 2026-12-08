package com.kmai.hkcardash.domain

import com.kmai.hkcardash.data.kmb.KmbArrival
import com.kmai.hkcardash.data.kmb.KmbEtaSnapshot
import com.kmai.hkcardash.data.kmb.KmbSelection

/**
 * Clearly-labeled offline/UI demo fallback.
 *
 * NEVER written to the live widget cache and NEVER presented as live data.
 */
object KmbDemoFixtures {
    fun buildDemoSnapshot(nowEpochMillis: Long): KmbEtaSnapshot {
        val selection = KmbSelection(
            route = "1A",
            bound = "O",
            serviceType = "1",
            stopId = "DEMO_STOP_1A",
            stopNameTc = "旺角鐵路站（示範車站）",
            stopNameEn = "MONG KOK RAILWAY STATION (DEMO)",
            origTc = "中秀茂坪",
            destTc = "尖沙咀碼頭",
            destEn = "STAR FERRY",
        )
        return KmbEtaSnapshot(
            selection = selection,
            fetchedAtEpochMillis = nowEpochMillis,
            generatedAtEpochMillis = nowEpochMillis,
            arrivals = listOf(
                KmbArrival(
                    etaSeq = 1,
                    arrivalEpochMillis = nowEpochMillis + 3 * 60_000L,
                    destTc = selection.destTc,
                    destEn = selection.destEn,
                    remarkTc = "示範數據 · 非實時",
                    remarkEn = "Demo data · Not live",
                ),
                KmbArrival(
                    etaSeq = 2,
                    arrivalEpochMillis = nowEpochMillis + 11 * 60_000L,
                    destTc = selection.destTc,
                    destEn = selection.destEn,
                    remarkTc = "示範數據 · 非實時",
                    remarkEn = "Demo data · Not live",
                ),
                KmbArrival(
                    etaSeq = 3,
                    arrivalEpochMillis = nowEpochMillis + 23 * 60_000L,
                    destTc = selection.destTc,
                    destEn = selection.destEn,
                    remarkTc = "示範數據 · 非實時",
                    remarkEn = "Demo data · Not live",
                ),
            ),
            isDemo = true,
        )
    }
}
