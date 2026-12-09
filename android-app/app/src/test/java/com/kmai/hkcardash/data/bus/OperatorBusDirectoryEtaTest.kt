package com.kmai.hkcardash.data.bus

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OperatorBusDirectoryEtaTest {
    private val json = Json { ignoreUnknownKeys = true }

    @Test
    fun longWinDuplicateCatalogueAliasesShowOneCardPerVisit() {
        val stop = stop(
            BusOperator.LWB,
            "pole",
            listOf(
                visit("alias-a", "A41", "機場", sequence = 4),
                visit("alias-b", "A41", "機場", sequence = 4),
                visit("variant-3", "A41", "機場", serviceType = "3", sequence = 4),
                visit("variant-4", "A41", "機場", serviceType = "4", sequence = 4),
                visit("return", "A41", "石門", direction = "I", sequence = 4),
            ),
        )
        val payload = """{"co":"KMB","route":"A41","dir":"O","service_type":1,"seq":4,"eta":"2026-12-09T17:30:00+08:00","rmk_tc":"原定班次"}"""
        val event = row(payload)
        val sameSchedule = row(payload.replace("\"service_type\":1", "\"service_type\":3"))
        val laterSchedule = row(payload.replace("\"service_type\":1", "\"service_type\":4").replace("17:30:00", "17:40:00"))
        val cards = OperatorBusDirectory.kmbArrivalCards(stop, listOf(event, event, sameSchedule, laterSchedule), NOW)
        assertEquals(listOf("機場", "機場", "石門"), cards.map { it.destination })
        assertEquals(
            listOf(listOf(eta("2026-12-09T17:30:00+08:00")), listOf(eta("2026-12-09T17:40:00+08:00")), emptyList()),
            cards.map { it.eta },
        )
    }

    @Test
    fun nlbStop1Route1CollapsesCatalogueDuplicatesToOneTaiORow() {
        val visits = (1..6).map { seq ->
            visit(id = "dup$seq", route = "1", destination = "大澳", sequence = seq)
        } + visit(id = "other", route = "11", destination = "東涌", sequence = 1)
        val stop = stop(BusOperator.NLB, "1", visits)
        val rows = listOf(
            row("""{"co":"NLB","route":"1","stop":"1","dest":"大澳","eta":"2026-12-09T17:30:00+08:00","departed":0,"noGPS":1,"rmk":"長備註"}"""),
            row("""{"co":"NLB","route":"1","stop":"1","dest":"大澳","eta":"2026-12-09T18:00:00+08:00","departed":0,"noGPS":1,"routeVariantName":"經: 梅窩舊墟"}"""),
            row("""{"co":"NLB","route":"1","stop":"1","dest":"梅窩","eta":"2026-12-09T17:40:00+08:00","departed":0}"""),
            row("""{"co":"NLB","route":"1","stop":"1","dest":"大澳","eta":"2026-12-09T17:10:00+08:00","departed":1}"""),
            row("""{"co":"CTB","route":"1","stop":"1","dest":"大澳","dir":"I","seq":1,"eta":"2026-12-09T17:12:00+08:00"}"""),
            row("""{"co":"NLB","route":"1","stop":"9","dest":"大澳","eta":"2026-12-09T17:12:00+08:00"}"""),
        )
        val cards = OperatorBusDirectory.dpoArrivalCards(stop, "NLB", rows, NOW)
        val taiO = cards.filter { it.route == "1" && it.destination == "大澳" }
        assertEquals(1, taiO.size)
        assertEquals(listOf(eta("2026-12-09T17:30:00+08:00"), eta("2026-12-09T18:00:00+08:00")), taiO[0].eta)
        assertEquals("預定", taiO[0].remark)
        assertFalse(taiO[0].id.contains("dup"))
        assertEquals("梅窩", cards.single { it.route == "1" && it.destination == "梅窩" }.destination)
        assertEquals(1, cards.count { it.route == "11" && it.destination == "東涌" && it.eta.isEmpty() })
    }

    @Test
    fun ctbGroupsByRouteDirSeqAndDoesNotCopyOntoAnotherDirection() {
        val stop = stop(
            BusOperator.CTB,
            "001027",
            listOf(
                visit("a", "1", "中環(港澳碼頭)", "OI", "1", 18),
                visit("b", "1", "中環", "IO", "2", 18),
                visit("c", "1", "跑馬地", "O", "1", 1),
                visit("d", "5", "摩星嶺", "O", "1", 1),
            ),
        )
        val rows = listOf(
            row("""{"co":"CTB","route":"1","dir":"I","seq":18,"stop":"001027","dest":"中環(港澳碼頭)","eta":"2026-12-09T17:15:10+08:00"}"""),
            row("""{"co":"CTB","route":"1","dir":"I","seq":18,"stop":"001027","dest":"中環(港澳碼頭)","eta":"2026-12-09T17:30:17+08:00"}"""),
            row("""{"co":"CTB","route":"1","dir":"O","seq":1,"stop":"001027","dest":"跑馬地","eta":"2026-12-09T17:20:00+08:00"}"""),
            row("""{"co":"KMB","route":"1","dir":"I","seq":18,"stop":"001027","dest":"中環(港澳碼頭)","eta":"2026-12-09T17:11:00+08:00"}"""),
        )
        val cards = OperatorBusDirectory.dpoArrivalCards(stop, "CTB", rows, NOW)
        val inbound = cards.single { it.route == "1" && it.id.endsWith("|I|18") }
        assertEquals("中環(港澳碼頭)", inbound.destination)
        assertEquals(2, inbound.eta.size)
        val outbound = cards.single { it.route == "1" && it.id.endsWith("|O|1") }
        assertEquals("跑馬地", outbound.destination)
        assertEquals(1, outbound.eta.size)
        assertEquals(1, cards.count { it.route == "5" && it.eta.isEmpty() })
        assertEquals(3, cards.size)
        assertEquals(cards.size, cards.map { it.id }.toSet().size)
        assertTrue(cards.none { it.id == "a" || it.id == "b" })
    }

    @Test
    fun mtrK51AtExactStopUsesScheduledDepartureOnce() {
        val stop = stop(
            BusOperator.MTR_BUS,
            "K51-U010",
            listOf(
                visit("v1", "K51", "屯門站", sequence = 1),
                visit("v2", "K51", "屯門站", sequence = 1),
                visit("v3", "K52", "龍鼓灘", sequence = 3),
            ),
        )
        val payload = row(
            """{"status":"0","routeName":"K51","busStop":[{"busStopId":"K51-U010","bus":[{"arrivalTimeInSecond":"108000","departureTimeInSecond":"500","isScheduled":"1"},{"arrivalTimeInSecond":"108000","departureTimeInSecond":"1160","isScheduled":"1","isSuspended":"1"}]},{"busStopId":"OTHER","bus":[{"arrivalTimeInSecond":"30","departureTimeInSecond":"10","isScheduled":"1"}]}]}""",
        )
        val suppressed = row("""{"status":"1","routeName":"K52","busStop":[{"busStopId":"K51-U010","bus":[{"arrivalTimeInSecond":"40"}]}]}""")
        val cards = OperatorBusDirectory.mtrArrivalCards(stop, listOf(payload, suppressed), NOW)
        assertEquals(1, cards.size)
        assertEquals("K51", cards[0].route)
        assertEquals("屯門站", cards[0].destination)
        assertEquals(listOf(NOW + 500_000L), cards[0].eta)
        assertEquals("預定開出", cards[0].remark)
        assertEquals("mtr:K51-U010:K51", cards[0].id)
    }

    @Test
    fun mtrWithoutTerminalOrExplicitSentinelDoesNotInventDeparture() {
        val stop = stop(BusOperator.MTR_BUS, "K51-U010", listOf(visit("v", "K51", "屯門站", sequence = 2)))
        val payload = row(
            """{"status":"0","routeName":"K51","busStop":[{"busStopId":"K51-U010","bus":[{"arrivalTimeInSecond":"108000","departureTimeInSecond":"500","isScheduled":"1"},{"departureTimeInSecond":"90","isScheduled":"1"}]}]}""",
        )
        val cards = OperatorBusDirectory.mtrArrivalCards(stop, listOf(payload), NOW)
        assertEquals(1, cards.size)
        assertTrue(cards[0].eta.isEmpty())
        assertNull(cards[0].remark)
    }

    @Test
    fun visitIdsUseRouteListKeyAndStayUnique() {
        val used = HashSet<String>()
        val first = OperatorBusDirectory.uniqueVisitId("nlb:1", "route-a", "O", 1, used)
        val second = OperatorBusDirectory.uniqueVisitId("nlb:1", "route-b", "O", 1, used)
        val third = OperatorBusDirectory.uniqueVisitId("nlb:1", "route-a", "O", 1, used)
        assertEquals("nlb:1|route-a|O|1", first)
        assertEquals("nlb:1|route-b|O|1", second)
        assertEquals("nlb:1|route-a|O|1#2", third)
        assertEquals(3, used.size)
    }

    @Test
    fun cacheTtlSkipsFutureStamps() {
        assertFalse(OperatorBusDirectory.catalogCacheFresh(NOW, NOW + 1))
        assertTrue(OperatorBusDirectory.catalogCacheFresh(NOW, NOW - 1_000))
        assertFalse(OperatorBusDirectory.catalogCacheFresh(NOW, NOW - 24L * 60L * 60L * 1000L))
    }

    private fun stop(op: BusOperator, providerId: String, visits: List<OperatorBusVisit>) =
        OperatorBusStop(providerId, "站", "Stop", 22.0, 114.0, op, visits)

    private fun visit(
        id: String,
        route: String,
        destination: String,
        direction: String = "O",
        serviceType: String = "1",
        sequence: Int = 1,
    ) = OperatorBusVisit(id, route, direction, serviceType, sequence, destination, null)

    private fun row(raw: String) = json.parseToJsonElement(raw).jsonObject

    private fun eta(text: String) = OperatorBusDirectory.parseEtaMillis(text, NOW)!!

    private companion object {
        const val NOW = 1_765_272_000_000L
    }
}
