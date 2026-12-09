package com.kmai.hkcardash.domain

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class KmbDeepLinkTest {

    @Test
    fun buildsAndParsesConfiguredKmbDeepLink() {
        val uri = KmbDeepLink.buildUriString(
            route = "1a",
            bound = "o",
            serviceType = "1",
            stopId = "B3E60EE895DBBF06",
            openPicker = false,
            triggerRefresh = true,
        )
        val parsed = KmbDeepLink.parse(uri)
        assertNotNull(parsed)
        assertEquals(KmbDeepLink.Destination.TODAY, parsed!!.destination)
        assertEquals("1A", parsed.route)
        assertEquals("O", parsed.bound)
        assertEquals("1", parsed.serviceType)
        assertEquals("B3E60EE895DBBF06", parsed.stopId)
        assertFalse(parsed.openPicker)
        assertTrue(parsed.triggerRefresh)
    }

    @Test
    fun buildsAndParsesUnconfiguredPickerDeepLink() {
        val uri = KmbDeepLink.buildUriString(openPicker = true, triggerRefresh = false)
        assertTrue(uri.contains("refresh=0"))
        val parsed = KmbDeepLink.parse(uri)
        assertNotNull(parsed)
        assertNull(parsed!!.route)
        assertTrue(parsed.openPicker)
        assertFalse(parsed.triggerRefresh)
    }

    @Test
    fun parseDefaultsTriggerRefreshToTrueWhenRefreshParamOmitted() {
        val parsed = KmbDeepLink.parse("hkcardash://today/kmb?route=1A")
        assertNotNull(parsed)
        assertEquals("1A", parsed!!.route)
        assertTrue(parsed.triggerRefresh)
    }

    @Test
    fun rejectsForeignSchemeOrHostOrUnknownPath() {
        assertNull(KmbDeepLink.parse("https://example.com/kmb"))
        assertNull(KmbDeepLink.parse("hkcardash://settings/kmb"))
        assertNull(KmbDeepLink.parse("hkcardash://bus/other?stopId=B3E60EE895DBBF06&route=1A&direction=O&serviceType=1"))
        assertNull(KmbDeepLink.parse(""))
    }

    @Test
    fun buildsAndParsesCanonicalBusStopDeepLinkWithStopSequenceAndExpiry() {
        val alertId = "11111111-2222-4333-8444-555555555555"
        val expiresAt = 1_800_000_000_000L
        val uri = KmbDeepLink.buildBusStopUriString(
            stopId = "b3e60ee895dbbf06",
            route = "1a",
            direction = "i",
            serviceType = 2,
            stopSequence = 9,
            alertId = alertId,
            expiresAtEpochMillis = expiresAt,
        )
        assertTrue(uri.startsWith("hkcardash://bus/stop?"))

        val parsed = KmbDeepLink.parse(uri, nowEpochMillis = expiresAt - 5_000L)
        assertNotNull(parsed)
        assertEquals(KmbDeepLink.Destination.MAP, parsed!!.destination)
        assertEquals("B3E60EE895DBBF06", parsed.stopId)
        assertEquals("1A", parsed.route)
        assertEquals("I", parsed.bound)
        assertEquals("2", parsed.serviceType)
        assertEquals(9, parsed.stopSequence)
        assertEquals(alertId, parsed.alertId)
        assertEquals(expiresAt, parsed.expiresAtEpochMillis)

        // Expiry filtering drops expired deep links
        assertNull(KmbDeepLink.parse(uri, nowEpochMillis = expiresAt))
        assertNull(KmbDeepLink.parse(uri, nowEpochMillis = expiresAt + 1_000L))
    }

    @Test
    fun rejectsInvalidCanonicalBusStopParameters() {
        // Missing required fields
        assertNull(KmbDeepLink.parse("hkcardash://bus/stop?route=1A&direction=O&serviceType=1"))
        // Invalid stopId (not 16 hex)
        assertNull(KmbDeepLink.parse("hkcardash://bus/stop?stopId=INVALID&route=1A&direction=O&serviceType=1"))
        // Invalid direction
        assertNull(KmbDeepLink.parse("hkcardash://bus/stop?stopId=B3E60EE895DBBF06&route=1A&direction=X&serviceType=1"))
        // Invalid serviceType
        assertNull(KmbDeepLink.parse("hkcardash://bus/stop?stopId=B3E60EE895DBBF06&route=1A&direction=O&serviceType=0"))
        // Invalid stopSequence
        assertNull(KmbDeepLink.parse("hkcardash://bus/stop?stopId=B3E60EE895DBBF06&route=1A&direction=O&serviceType=1&stopSequence=0"))
        assertNull(KmbDeepLink.parse("hkcardash://bus/stop?stopId=B3E60EE895DBBF06&route=1A&direction=O&serviceType=1&stopSequence=abc"))
        // Invalid alertId
        assertNull(KmbDeepLink.parse("hkcardash://bus/stop?stopId=B3E60EE895DBBF06&route=1A&direction=O&serviceType=1&alertId=not-a-uuid"))
        // Invalid expiresAt
        assertNull(KmbDeepLink.parse("hkcardash://bus/stop?stopId=B3E60EE895DBBF06&route=1A&direction=O&serviceType=1&expiresAt=not-a-time"))
    }

    @Test
    fun buildsAndParsesMapAlertDeepLinkWithExpiry() {
        val alertId = "11111111-2222-4333-8444-555555555555"
        val expiresAt = 1_800_000_000_000L
        val uri = KmbDeepLink.buildMapAlertUriString(
            route = "1a",
            bound = "i",
            serviceType = 1,
            stopId = "b3e60ee895dbbf06",
            stopSequence = 7,
            alertId = alertId,
            expiresAtEpochMillis = expiresAt,
        )
        val parsed = KmbDeepLink.parse(uri)
        assertNotNull(parsed)
        assertEquals(KmbDeepLink.Destination.MAP, parsed!!.destination)
        assertEquals("1A", parsed.route)
        assertEquals("I", parsed.bound)
        assertEquals("1", parsed.serviceType)
        assertEquals("B3E60EE895DBBF06", parsed.stopId)
        assertEquals(7, parsed.stopSequence)
        assertEquals(alertId, parsed.alertId)
        assertEquals(expiresAt, parsed.expiresAtEpochMillis)
        assertFalse(parsed.isExpiredAlert(expiresAt - 1_000L))
        assertTrue(parsed.isExpiredAlert(expiresAt))
        assertTrue(parsed.isExpiredAlert(expiresAt + 1_000L))
    }
}
