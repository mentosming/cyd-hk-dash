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
        val raw = """{"data":{"stop":"B3E60EE895DBBF06","name_tc":"","name_en":"MONG KOK","lat":"22.319300","long":"114.169400"}}"""
        val info = KmbApiParser.parseStopInfo(raw, fallbackStopId = "FALLBACK")
        assertEquals("B3E60EE895DBBF06", info.stopId)
        assertEquals("B3E60EE895DBBF06", info.nameTc)
        assertTrue(info.nameEn == "MONG KOK")
        assertEquals(22.3193, info.lat!!, 1e-6)
        assertEquals(114.1694, info.lng!!, 1e-6)
    }

    @Test
    fun parseAllStopsPreservesDistinctStopIdsForSameChineseNameAcrossDirections() {
        val raw = """
            {
              "type": "StopList",
              "version": "1.0",
              "data": [
                {"stop":"B3E60EE895DBBF06","name_tc":"旺角鐵路站","name_en":"MONG KOK STATION","lat":"22.319312","long":"114.169421"},
                {"stop":"91E2A7740B0C1122","name_tc":"旺角鐵路站","name_en":"MONG KOK STATION","lat":"22.319510","long":"114.169180"},
                {"stop":"INVALID_COORD","name_tc":"測試站","name_en":"TEST","lat":"not-a-num","long":"114.1"}
              ]
            }
        """.trimIndent()

        val stops = KmbApiParser.parseAllStops(raw)
        assertEquals(3, stops.size)
        // Both same-name stops preserved by exact stopId with their own WGS84 coordinates.
        assertEquals("B3E60EE895DBBF06", stops[0].stopId)
        assertEquals("91E2A7740B0C1122", stops[1].stopId)
        assertEquals(stops[0].nameTc, stops[1].nameTc)
        assertEquals(22.319312, stops[0].lat!!, 1e-6)
        assertEquals(22.319510, stops[1].lat!!, 1e-6)
        // Malformed coordinate falls back to null without dropping the stop.
        assertNull(stops[2].lat)
        assertNull(stops[2].lng)
    }

    @Test
    fun parseStopEtaGroupsByRouteBoundAndExactNumericServiceTypeAndKeepsScheduledRemark() {
        val raw = """
            {
              "type": "StopETA",
              "version": "1.0",
              "generated_timestamp": "2026-07-17T13:00:00+08:00",
              "data": [
                {"co":"KMB","route":"1A","dir":"O","service_type":1,"seq":10,"dest_tc":"尖沙咀碼頭","eta_seq":2,"eta":"2026-07-17T13:12:00+08:00","rmk_tc":""},
                {"co":"KMB","route":"1A","dir":"O","service_type":1,"seq":10,"dest_tc":"尖沙咀碼頭","eta_seq":1,"eta":"2026-07-17T13:04:00+08:00","rmk_tc":"原定班次"},
                {"co":"KMB","route":"1A","dir":"O","service_type":2,"seq":10,"dest_tc":"尖沙咀碼頭(特別班)","eta_seq":1,"eta":null,"rmk_tc":"原定班次"},
                {"co":"KMB","route":"1A","dir":"I","service_type":1,"seq":8,"dest_tc":"中秀茂坪","eta_seq":1,"eta":"bad-ts","rmk_tc":""},
                {"co":"KMB","route":"1A","dir":"I","service_type":1,"seq":8,"dest_tc":"中秀茂坪","eta_seq":2,"eta":"2026-07-17T13:06:00+08:00","rmk_tc":""},
                {"co":"KMB","route":"6","dir":"O","service_type":"1","seq":5,"dest_tc":"尖沙咀碼頭","eta_seq":1,"eta":"2026-07-17T13:03:00+08:00","rmk_tc":""}
              ]
            }
        """.trimIndent()

        val parsed = KmbApiParser.parseStopEtaResponse(raw, stopId = "B3E60EE895DBBF06")
        assertEquals(
            OffsetDateTime.parse("2026-07-17T13:00:00+08:00").toInstant().toEpochMilli(),
            parsed.generatedAtEpochMillis,
        )
        assertEquals(
            listOf("1A|O|1", "1A|O|2", "1A|I|1", "6|O|1"),
            parsed.routes.map { it.key },
        )

        // 1A|O|1 has ETA + 原定班次 remark preserved on eta_seq=1
        val r1aO1 = parsed.routes[0]
        assertEquals("1", r1aO1.serviceType)
        assertEquals(2, r1aO1.arrivals.size)
        assertEquals(
            OffsetDateTime.parse("2026-07-17T13:04:00+08:00").toInstant().toEpochMilli(),
            r1aO1.arrivals[0].arrivalEpochMillis,
        )
        assertEquals("原定班次", r1aO1.arrivals[0].remarkTc)

        // 1A|O|2 preserves exact numeric serviceType="2" and null-ETA 原定班次 remark
        val r1aO2 = parsed.routes[1]
        assertEquals("2", r1aO2.serviceType)
        assertEquals(1, r1aO2.arrivals.size)
        assertNull(r1aO2.arrivals[0].arrivalEpochMillis)
        assertEquals("原定班次", r1aO2.arrivals[0].remarkTc)

        // 1A|I|1 skipped malformed timestamp row and kept valid eta_seq=2
        val r1aI1 = parsed.routes[2]
        assertEquals(1, r1aI1.arrivals.size)
        assertEquals(2, r1aI1.arrivals[0].etaSeq)
        assertNotNull(r1aI1.arrivals[0].arrivalEpochMillis)
    }
}
