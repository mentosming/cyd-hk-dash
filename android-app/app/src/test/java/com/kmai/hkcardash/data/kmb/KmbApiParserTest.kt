package com.kmai.hkcardash.data.kmb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.OffsetDateTime

class KmbApiParserTest {

    @Test
    fun parseEtaFiltersByDirectionServiceTypeAndRouteAndSortsBySeq() {
        val raw = """
            {
              "type": "ETA",
              "version": "1.0",
              "generated_timestamp": "2026-07-17T13:00:00+08:00",
              "data": [
                {"co":"KMB","route":"1A","dir":"O","service_type":1,"eta_seq":2,"dest_tc":"尖沙咀碼頭","dest_en":"STAR FERRY","eta":"2026-07-17T13:12:00+08:00","rmk_tc":""},
                {"co":"KMB","route":"1A","dir":"I","service_type":1,"eta_seq":1,"dest_tc":"中秀茂坪","eta":"2026-07-17T13:02:00+08:00"},
                {"co":"KMB","route":"1A","dir":"O","service_type":2,"eta_seq":1,"dest_tc":"尖沙咀碼頭(特別班)","eta":"2026-07-17T13:01:00+08:00"},
                {"co":"KMB","route":"2A","dir":"O","service_type":1,"eta_seq":1,"dest_tc":"樂華","eta":"2026-07-17T13:01:30+08:00"},
                {"co":"KMB","route":"1A","dir":"O","service_type":"1","eta_seq":1,"dest_tc":"尖沙咀碼頭","dest_en":"STAR FERRY","eta":"2026-07-17T13:03:30+08:00","rmk_tc":"原定班次"},
                {"co":"KMB","route":"1A","dir":"O","service_type":1,"eta_seq":3,"dest_tc":"尖沙咀碼頭","eta":null,"rmk_tc":"尾班車已過"}
              ]
            }
        """.trimIndent()

        val parsed = KmbApiParser.parseEtaResponse(
            rawJson = raw,
            expectedRoute = "1A",
            expectedBound = "O",
            expectedServiceType = "1",
        )

        assertEquals(
            OffsetDateTime.parse("2026-07-17T13:00:00+08:00").toInstant().toEpochMilli(),
            parsed.generatedAtEpochMillis,
        )
        assertEquals("尖沙咀碼頭", parsed.destTc)
        assertEquals("STAR FERRY", parsed.destEn)
        assertEquals(3, parsed.arrivals.size)

        // Sorted by eta_seq ascending; inbound, service_type=2, and route 2A excluded.
        assertEquals(1, parsed.arrivals[0].etaSeq)
        assertEquals(
            OffsetDateTime.parse("2026-07-17T13:03:30+08:00").toInstant().toEpochMilli(),
            parsed.arrivals[0].arrivalEpochMillis,
        )
        assertEquals("原定班次", parsed.arrivals[0].remarkTc)

        assertEquals(2, parsed.arrivals[1].etaSeq)
        assertEquals(
            OffsetDateTime.parse("2026-07-17T13:12:00+08:00").toInstant().toEpochMilli(),
            parsed.arrivals[1].arrivalEpochMillis,
        )

        // Null ETA row preserved with remark for timetable/remark-only detection.
        assertEquals(3, parsed.arrivals[2].etaSeq)
        assertNull(parsed.arrivals[2].arrivalEpochMillis)
        assertEquals("尾班車已過", parsed.arrivals[2].remarkTc)
    }

    @Test
    fun parseEtaSkipsMalformedTimestampWithoutDroppingValidRows() {
        val raw = """
            {
              "data": [
                {"route":"1A","dir":"O","service_type":1,"eta_seq":1,"eta":"not-a-timestamp"},
                {"route":"1A","dir":"O","service_type":1,"eta_seq":2,"eta":"2026-07-17T13:05:00+08:00"}
              ]
            }
        """.trimIndent()

        val parsed = KmbApiParser.parseEtaResponse(raw, "1A", "O", "1")
        assertEquals(1, parsed.arrivals.size)
        assertEquals(2, parsed.arrivals[0].etaSeq)
        assertNotNull(parsed.arrivals[0].arrivalEpochMillis)
    }

    @Test(expected = KmbParseException::class)
    fun parseEtaThrowsOnMalformedJson() {
        KmbApiParser.parseEtaResponse("{not valid json", "1A", "O", "1")
    }

    @Test(expected = KmbParseException::class)
    fun parseEtaThrowsWhenDataArrayMissing() {
        KmbApiParser.parseEtaResponse("""{"type":"ETA"}""", "1A", "O", "1")
    }

    @Test
    fun parseRoutesPreservesBoundsServiceTypesAndNaturalSortOrder() {
        val raw = """
            {
              "data": [
                {"route":"10","bound":"O","service_type":"1","orig_tc":"彩雲","dest_tc":"大角咀"},
                {"route":"1A","bound":"I","service_type":"1","orig_tc":"尖沙咀碼頭","dest_tc":"中秀茂坪"},
                {"route":"1A","bound":"O","service_type":"2","orig_tc":"中秀茂坪","dest_tc":"尖沙咀碼頭"},
                {"route":"1A","bound":"O","service_type":"1","orig_tc":"中秀茂坪","dest_tc":"尖沙咀碼頭"},
                {"route":"1A","bound":"O","service_type":"1","orig_tc":"中秀茂坪","dest_tc":"尖沙咀碼頭"},
                {"route":"2","bound":"O","service_type":"1","orig_tc":"長沙灣","dest_tc":"尖沙咀碼頭"},
                {"route":"A31","bound":"O","service_type":"1","orig_tc":"荃灣","dest_tc":"機場"}
              ]
            }
        """.trimIndent()

        val routes = KmbApiParser.parseRoutes(raw)
        assertEquals(
            listOf("1A|O|1", "1A|O|2", "1A|I|1", "2|O|1", "10|O|1", "A31|O|1"),
            routes.map { it.key },
        )
    }

    @Test
    fun parseRouteStopsHandlesIntAndStringSeqAndSortsAscending() {
        val raw = """
            {
              "data": [
                {"stop":"STOP_C","seq":"3"},
                {"stop":"STOP_A","seq":1},
                {"stop":"STOP_B","seq":"2"}
              ]
            }
        """.trimIndent()

        val stops = KmbApiParser.parseRouteStops(raw)
        assertEquals(listOf("STOP_A", "STOP_B", "STOP_C"), stops.map { it.stopId })
        assertEquals(listOf(1, 2, 3), stops.map { it.seq })
    }

    @Test
    fun parseStopInfoFallsBackToStopIdWhenNameMissing() {
        val raw = """{"data":{"stop":"B3E60EE895DBBF06","name_tc":"","name_en":"MONG KOK"}}"""
        val info = KmbApiParser.parseStopInfo(raw, fallbackStopId = "FALLBACK")
        assertEquals("B3E60EE895DBBF06", info.stopId)
        assertEquals("B3E60EE895DBBF06", info.nameTc)
        assertTrue(info.nameEn == "MONG KOK")
    }
}
