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
        assertEquals("1A", parsed!!.route)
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
    fun rejectsForeignSchemeOrHost() {
        assertNull(KmbDeepLink.parse("https://example.com/kmb"))
        assertNull(KmbDeepLink.parse("hkcardash://settings/kmb"))
        assertNull(KmbDeepLink.parse(""))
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
