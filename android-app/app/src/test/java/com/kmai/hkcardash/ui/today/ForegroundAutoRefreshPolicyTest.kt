package com.kmai.hkcardash.ui.today

import com.kmai.hkcardash.data.kmb.KmbArrival
import com.kmai.hkcardash.data.kmb.KmbEtaSnapshot
import com.kmai.hkcardash.data.kmb.KmbSelection
import com.kmai.hkcardash.domain.EtaEvaluator
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ForegroundAutoRefreshPolicyTest {

    private val selectionA = KmbSelection(
        route = "1A",
        bound = "O",
        serviceType = "1",
        stopId = "B3E60EE895DBBF06",
        stopNameTc = "旺角鐵路站",
        destTc = "尖沙咀碼頭",
    )

    private val selectionB = KmbSelection(
        route = "6",
        bound = "I",
        serviceType = "1",
        stopId = "OTHER_STOP",
        stopNameTc = "美孚總站",
        destTc = "荔枝角",
    )

    private fun liveSnapshot(
        selection: KmbSelection = selectionA,
        fetchedAt: Long,
        arrivalAt: Long = fetchedAt + 10 * 60_000L,
        isDemo: Boolean = false,
    ): KmbEtaSnapshot = KmbEtaSnapshot(
        selection = selection,
        fetchedAtEpochMillis = fetchedAt,
        arrivals = listOf(KmbArrival(etaSeq = 1, arrivalEpochMillis = arrivalAt)),
        isDemo = isDemo,
    )

    @Test
    fun skipsRefreshWhenUnconfiguredInDemoOrInFlight() {
        val t0 = 1_000_000L

        assertFalse(
            shouldRefreshOnVisible(
                selection = null,
                liveSnapshot = null,
                isDemoMode = false,
                isRefreshInFlight = false,
                nowEpochMillis = t0,
            )
        )
        assertFalse(
            shouldRefreshOnVisible(
                selection = selectionA,
                liveSnapshot = null,
                isDemoMode = true,
                isRefreshInFlight = false,
                nowEpochMillis = t0 + EtaEvaluator.EXPIRY_WINDOW_MS,
            )
        )
        assertFalse(
            shouldRefreshOnVisible(
                selection = selectionA,
                liveSnapshot = null,
                isDemoMode = false,
                isRefreshInFlight = true,
                nowEpochMillis = t0 + EtaEvaluator.EXPIRY_WINDOW_MS,
            )
        )
    }

    @Test
    fun refreshesWhenSnapshotMissingDemoOrMismatched() {
        val t0 = 1_000_000L

        assertTrue(
            shouldRefreshOnVisible(
                selection = selectionA,
                liveSnapshot = null,
                isDemoMode = false,
                isRefreshInFlight = false,
                nowEpochMillis = t0,
            )
        )
        assertTrue(
            shouldRefreshOnVisible(
                selection = selectionA,
                liveSnapshot = liveSnapshot(fetchedAt = t0, isDemo = true),
                isDemoMode = false,
                isRefreshInFlight = false,
                nowEpochMillis = t0,
            )
        )
        assertTrue(
            shouldRefreshOnVisible(
                selection = selectionA,
                liveSnapshot = liveSnapshot(selection = selectionB, fetchedAt = t0),
                isDemoMode = false,
                isRefreshInFlight = false,
                nowEpochMillis = t0,
            )
        )
    }

    @Test
    fun refreshesOnlyWhenSnapshotIsNoLongerFresh() {
        val t0 = 1_000_000L
        val freshSnapshot = liveSnapshot(fetchedAt = t0)

        assertFalse(
            shouldRefreshOnVisible(
                selection = selectionA,
                liveSnapshot = freshSnapshot,
                isDemoMode = false,
                isRefreshInFlight = false,
                nowEpochMillis = t0 + EtaEvaluator.FRESH_WINDOW_MS - 1L,
            )
        )
        assertTrue(
            shouldRefreshOnVisible(
                selection = selectionA,
                liveSnapshot = freshSnapshot,
                isDemoMode = false,
                isRefreshInFlight = false,
                nowEpochMillis = t0 + EtaEvaluator.FRESH_WINDOW_MS,
            )
        )
        assertTrue(
            shouldRefreshOnVisible(
                selection = selectionA,
                liveSnapshot = freshSnapshot,
                isDemoMode = false,
                isRefreshInFlight = false,
                nowEpochMillis = t0 + EtaEvaluator.EXPIRY_WINDOW_MS,
            )
        )

        val departedSnapshot = liveSnapshot(
            fetchedAt = t0,
            arrivalAt = t0 + 10_000L,
        )
        assertTrue(
            shouldRefreshOnVisible(
                selection = selectionA,
                liveSnapshot = departedSnapshot,
                isDemoMode = false,
                isRefreshInFlight = false,
                nowEpochMillis = t0 + 10_000L + EtaEvaluator.DEPARTED_GRACE_MS + 1L,
            )
        )
    }
}
