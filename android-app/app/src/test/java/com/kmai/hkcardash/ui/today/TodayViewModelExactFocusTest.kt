package com.kmai.hkcardash.ui.today

import com.kmai.hkcardash.data.kmb.KmbRouteOption
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TodayViewModelExactFocusTest {

    private val routes = listOf(
        KmbRouteOption(
            route = "1A",
            bound = "O",
            serviceType = "1",
            origTc = "中秀茂坪",
            destTc = "尖沙咀碼頭",
        ),
        KmbRouteOption(
            route = "1A",
            bound = "I",
            serviceType = "1",
            origTc = "尖沙咀碼頭",
            destTc = "中秀茂坪",
        ),
    )

    @Test
    fun normalRoutePickerFallsBackWhenPreferredMissing() {
        val resolution = resolveRouteDirectionOption(
            allRoutes = routes,
            routeCode = "1A",
            preferredBound = "I",
            preferredServiceType = "2",
            requireExactMatch = false,
        )
        assertNotNull(resolution.option)
        assertEquals("O", resolution.option!!.normalizedBound)
        assertEquals("1", resolution.option!!.serviceType)
        assertNull(resolution.errorMessage)
    }

    @Test
    fun exactFocusNeverOverridesWithWrongBoundOrServiceType() {
        val exactFound = resolveRouteDirectionOption(
            allRoutes = routes,
            routeCode = "1A",
            preferredBound = "I",
            preferredServiceType = "1",
            requireExactMatch = true,
        )
        assertEquals("I", exactFound.option?.normalizedBound)
        assertEquals("1", exactFound.option?.serviceType)
        assertNull(exactFound.errorMessage)

        val exactMissing = resolveRouteDirectionOption(
            allRoutes = routes,
            routeCode = "1A",
            preferredBound = "I",
            preferredServiceType = "2",
            requireExactMatch = true,
        )
        assertNull(exactMissing.option)
        assertNotNull(exactMissing.errorMessage)
        assertTrue(exactMissing.errorMessage!!.contains("1A"))
    }

    @Test
    fun lateDirectoryCompletionRespectsStopRouteAndSearchGenerations() {
        // Matching stop, route, search generations and blank query -> allowed
        assertTrue(
            canApplyLateExactRouteFocus(
                currentSelectedStopId = "B3E60EE895DBBF06",
                targetStopId = "B3E60EE895DBBF06",
                currentStopGeneration = 2L,
                targetStopGeneration = 2L,
                currentRouteGeneration = 3L,
                targetRouteGeneration = 3L,
                currentSearchGeneration = 4L,
                targetSearchGeneration = 4L,
                currentSearchQuery = "",
            )
        )

        // Newer hand-entered search query -> blocked
        assertFalse(
            canApplyLateExactRouteFocus(
                currentSelectedStopId = "B3E60EE895DBBF06",
                targetStopId = "B3E60EE895DBBF06",
                currentStopGeneration = 2L,
                targetStopGeneration = 2L,
                currentRouteGeneration = 3L,
                targetRouteGeneration = 3L,
                currentSearchGeneration = 5L,
                targetSearchGeneration = 4L,
                currentSearchQuery = "968",
            )
        )

        // User changed direction or dismissed route -> blocked
        assertFalse(
            canApplyLateExactRouteFocus(
                currentSelectedStopId = "B3E60EE895DBBF06",
                targetStopId = "B3E60EE895DBBF06",
                currentStopGeneration = 2L,
                targetStopGeneration = 2L,
                currentRouteGeneration = 4L,
                targetRouteGeneration = 3L,
                currentSearchGeneration = 4L,
                targetSearchGeneration = 4L,
                currentSearchQuery = "",
            )
        )

        // Phase A stop generation changed -> blocked
        assertFalse(
            canApplyLateExactRouteFocus(
                currentSelectedStopId = "B3E60EE895DBBF06",
                targetStopId = "B3E60EE895DBBF06",
                currentStopGeneration = 3L,
                targetStopGeneration = 2L,
                currentRouteGeneration = 3L,
                targetRouteGeneration = 3L,
                currentSearchGeneration = 4L,
                targetSearchGeneration = 4L,
                currentSearchQuery = "",
            )
        )
    }
}
