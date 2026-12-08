package com.kmai.hkcardash.data.kmb

import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import java.io.IOException
import java.time.Clock
import java.time.Instant
import java.time.ZoneOffset

class KmbApiClientTest {

    @Test
    fun fetchStopsAndLiveEtaHitExpectedOfficialEndpoints() = runTest {
        val requestedUrls = mutableListOf<String>()
        val fakeTransport = object : KmbHttpTransport {
            override suspend fun get(url: String): String {
                requestedUrls.add(url)
                return when {
                    url.endsWith("/route-stop/1A/inbound/2") ->
                        """{"data":[{"stop":"ST2","seq":"2"},{"stop":"ST1","seq":1}]}"""
                    url.endsWith("/stop/ST1") ->
                        """{"data":{"stop":"ST1","name_tc":"尖沙咀碼頭","name_en":"STAR FERRY"}}"""
                    url.endsWith("/stop/ST2") ->
                        throw IOException("transient stop lookup error")
                    url.endsWith("/eta/ST1/1A/2") ->
                        """{"generated_timestamp":"2026-07-17T13:00:00+08:00","data":[
                            {"route":"1A","dir":"O","service_type":2,"eta_seq":1,"eta":"2026-07-17T13:02:00+08:00"},
                            {"route":"1A","dir":"I","service_type":2,"eta_seq":1,"dest_tc":"中秀茂坪","eta":"2026-07-17T13:05:00+08:00"}
                        ]}"""
                    else -> error("Unexpected URL: $url")
                }
            }
        }
        val fixedNow = Instant.parse("2026-07-17T05:00:00Z")
        val client = KmbApiClient(
            transport = fakeTransport,
            clock = Clock.fixed(fixedNow, ZoneOffset.UTC),
        )

        val stops = client.fetchStopsForRoute(route = "1a", bound = "I", serviceType = "2")
        assertEquals(2, stops.size)
        assertEquals("ST1", stops[0].stopId)
        assertEquals("尖沙咀碼頭", stops[0].nameTc)
        // Failed individual stop metadata falls back to stopId without breaking the route stop list.
        assertEquals("ST2", stops[1].stopId)
        assertEquals("ST2", stops[1].nameTc)

        val selection = KmbSelection(
            route = "1A",
            bound = "I",
            serviceType = "2",
            stopId = "ST1",
            stopNameTc = "尖沙咀碼頭",
            destTc = "",
        )
        val snapshot = client.fetchLiveEta(selection)
        assertFalse(snapshot.isDemo)
        assertEquals(fixedNow.toEpochMilli(), snapshot.fetchedAtEpochMillis)
        assertEquals("中秀茂坪", snapshot.selection.destTc)
        assertEquals(1, snapshot.arrivals.size)
        assertEquals(
            "https://data.etabus.gov.hk/v1/transport/kmb/eta/ST1/1A/2",
            requestedUrls.last(),
        )
    }
}
