package com.kmai.hkcardash.ui.today

import com.kmai.hkcardash.data.kmb.KmbArrival
import com.kmai.hkcardash.data.kmb.KmbStopEtaSnapshot
import com.kmai.hkcardash.data.kmb.KmbStopInfo
import com.kmai.hkcardash.data.kmb.KmbStopRouteEta
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class BusMapStopSelectionStateTest {

    private val stopA = KmbStopInfo(
        stopId = "STOP_A",
        nameTc = "旺角鐵路站",
        nameEn = "MONG KOK RAILWAY STATION",
        lat = 22.3193,
        lng = 114.1694,
    )

    private val stopB = KmbStopInfo(
        stopId = "STOP_B",
        nameTc = "尖沙咀碼頭",
        nameEn = "STAR FERRY",
        lat = 22.2938,
        lng = 114.1687,
    )

    private val routeAtStopA = KmbStopRouteEta(
        stopId = stopA.stopId,
        route = "1A",
        bound = "O",
        serviceType = "1",
        destTc = "尖沙咀碼頭",
        arrivals = listOf(
            KmbArrival(etaSeq = 1, arrivalEpochMillis = 1_700_000_180_000L),
        ),
    )

    private val snapshotA = KmbStopEtaSnapshot(
        stopId = stopA.stopId,
        fetchedAtEpochMillis = 1_700_000_000_000L,
        routes = listOf(routeAtStopA),
    )

    @Test
    fun transitionToDifferentStopClearsOldSnapshotErrorAndLoadingState() {
        val previousState = BusMapUiState(
            searchQuery = "旺角",
            selectedStop = stopA,
            isLoadingStopEta = true,
            stopEtaError = "舊站錯誤",
            stopEtaSnapshot = snapshotA,
            pinnedFeedbackMessage = "已加到今日",
        )
        val camReq = MapCameraRequest(lat = stopB.lat!!, lng = stopB.lng!!, zoom = 16.5, requestId = 2L)

        val transitioned = previousState.transitionSelectedStop(
            stop = stopB,
            moveCamera = true,
            cameraRequest = camReq,
            clearSearchQuery = true,
        )

        assertEquals(stopB, transitioned.selectedStop)
        assertNull(transitioned.stopEtaSnapshot)
        assertNull(transitioned.stopEtaError)
        assertFalse(transitioned.isLoadingStopEta)
        assertNull(transitioned.pinnedFeedbackMessage)
        assertEquals("", transitioned.searchQuery)
        assertEquals(camReq, transitioned.cameraRequest)
    }

    @Test
    fun staleStopEtaResultCannotOverwriteNewSelectionOrClearSpinner() {
        // Different stop ID -> rejected
        assertFalse(
            shouldApplyStopEtaResult(
                currentSelectedStopId = stopB.stopId,
                targetStopId = stopA.stopId,
                currentSelectionGeneration = 2L,
                expectedSelectionGeneration = 1L,
                currentRequestId = 2L,
                requestId = 1L,
            )
        )

        // User switched A -> B -> A: same stopId, but older selection generation & requestId -> rejected
        assertFalse(
            shouldApplyStopEtaResult(
                currentSelectedStopId = stopA.stopId,
                targetStopId = stopA.stopId,
                currentSelectionGeneration = 3L,
                expectedSelectionGeneration = 1L,
                currentRequestId = 3L,
                requestId = 1L,
            )
        )

        // Same stop and generation, but superseded by newer manual refresh -> rejected
        assertFalse(
            shouldApplyStopEtaResult(
                currentSelectedStopId = stopA.stopId,
                targetStopId = stopA.stopId,
                currentSelectionGeneration = 1L,
                expectedSelectionGeneration = 1L,
                currentRequestId = 2L,
                requestId = 1L,
            )
        )

        // Exact current stop, generation, and request -> allowed
        assertTrue(
            shouldApplyStopEtaResult(
                currentSelectedStopId = stopB.stopId,
                targetStopId = stopB.stopId,
                currentSelectionGeneration = 2L,
                expectedSelectionGeneration = 2L,
                currentRequestId = 2L,
                requestId = 2L,
            )
        )
    }

    @Test
    fun lateStopResolutionRequiresMatchingStopIdAndGeneration() {
        assertTrue(
            canApplyLateStopResolution(
                currentSelectedStopId = stopA.stopId,
                targetStopId = stopA.stopId,
                currentGeneration = 5L,
                targetGeneration = 5L,
            )
        )
        // User selected another stop while directory was loading
        assertFalse(
            canApplyLateStopResolution(
                currentSelectedStopId = stopB.stopId,
                targetStopId = stopA.stopId,
                currentGeneration = 6L,
                targetGeneration = 5L,
            )
        )
        // User cleared selected stop while directory was loading
        assertFalse(
            canApplyLateStopResolution(
                currentSelectedStopId = null,
                targetStopId = stopA.stopId,
                currentGeneration = 6L,
                targetGeneration = 5L,
            )
        )
        // User navigated away and back to the same stop (newer generation wins)
        assertFalse(
            canApplyLateStopResolution(
                currentSelectedStopId = stopA.stopId,
                targetStopId = stopA.stopId,
                currentGeneration = 7L,
                targetGeneration = 5L,
            )
        )
    }

    @Test
    fun matchingStopEtaSnapshotRejectsMismatchedStopId() {
        assertSame(snapshotA, matchingStopEtaSnapshot(selectedStop = stopA, snapshot = snapshotA))
        assertNull(matchingStopEtaSnapshot(selectedStop = stopB, snapshot = snapshotA))
        assertNull(matchingStopEtaSnapshot(selectedStop = null, snapshot = snapshotA))
        assertNull(matchingStopEtaSnapshot(selectedStop = stopA, snapshot = null))
    }

    @Test
    fun pinStopRouteToTodayRejectsMismatchedOrStaleSelectionAndAllowsCurrent() {
        // Current selection and matching snapshot -> allowed
        assertTrue(
            canPinStopRouteToToday(
                stopRoute = routeAtStopA,
                stop = stopA,
                currentSelectedStop = stopA,
                currentStopEtaSnapshot = snapshotA,
            )
        )

        // Mismatched stopRoute.stopId vs stop.stopId -> rejected
        assertFalse(
            canPinStopRouteToToday(
                stopRoute = routeAtStopA,
                stop = stopB,
                currentSelectedStop = stopB,
                currentStopEtaSnapshot = snapshotA.copy(stopId = stopB.stopId),
            )
        )

        // Stale selection (user already moved to stopB) -> rejected
        assertFalse(
            canPinStopRouteToToday(
                stopRoute = routeAtStopA,
                stop = stopA,
                currentSelectedStop = stopB,
                currentStopEtaSnapshot = snapshotA,
            )
        )

        // Snapshot cleared or belongs to another stop -> rejected
        assertFalse(
            canPinStopRouteToToday(
                stopRoute = routeAtStopA,
                stop = stopA,
                currentSelectedStop = stopA,
                currentStopEtaSnapshot = null,
            )
        )
    }
}
