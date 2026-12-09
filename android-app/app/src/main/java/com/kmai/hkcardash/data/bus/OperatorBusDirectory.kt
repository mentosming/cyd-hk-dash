package com.kmai.hkcardash.data.bus

import android.content.Context
import android.net.Uri
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.time.Instant
import java.time.OffsetDateTime
import java.time.format.DateTimeParseException
import java.util.concurrent.atomic.AtomicReference
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * TD routes-and-fares XML (data.gov.hk dataset hk-td-tis_14, resource
 * f55ff629-70fd-4406-aa4e-5e0e0574f50b). COMPANY_CODE is LWB or LWB+CTB.
 * hkbus.app still marks these rows co=kmb; live KMB ETA for A31 returns co=KMB.
 * Exact current route names only — not a prefix guess.
 */
private val LONG_WIN_ROUTES: Set<String> = setOf(
    "A30", "A31", "A32", "A33", "A33X", "A34", "A36", "A37", "A38",
    "A41", "A41P", "A42", "A43", "A43P", "A46", "A47X",
    "E31", "E32", "E32A", "E33", "E33P", "E36", "E36A", "E36C", "E36P", "E36S",
    "E37", "E37C", "E41", "E42", "E42C", "E42P", "E43",
    "N30", "N31", "N42", "N42A", "N64",
    "NA30", "NA31", "NA32", "NA33", "NA36", "NA37", "NA40", "NA41", "NA43", "NA47", "NA52",
    "R33", "R42", "R8",
    "S1", "S64", "S64C", "S64P", "S64X",
)

enum class BusOperator(val code: String, val title: String) {
    KMB("kmb", "九巴"),
    CTB("ctb", "城巴"),
    LWB("lwb", "龍運"),
    NLB("nlb", "嶼巴"),
    MTR_BUS("lrtfeeder", "港鐵巴士"),
    GMB("gmb", "專線小巴");

    companion object {
        fun isLongWinRoute(route: String): Boolean = route in LONG_WIN_ROUTES
    }
}

data class OperatorBusVisit(
    val id: String,
    val route: String,
    val direction: String,
    val serviceType: String,
    val sequence: Int,
    val destination: String,
    val routeId: String?,
)

data class OperatorBusStop(
    val providerId: String,
    val nameZh: String,
    val nameEn: String,
    val latitude: Double,
    val longitude: Double,
    val op: BusOperator,
    val visits: List<OperatorBusVisit>,
) {
    val id: String get() = "${op.code}:$providerId"
}

data class OperatorBusArrival(
    val id: String,
    val route: String,
    val destination: String,
    val eta: List<Long>,
    val remark: String?,
)

class OperatorBusDirectory(private val context: Context) {
    private val json = Json { ignoreUnknownKeys = true }
    private val gate = Mutex()
    private val memory = AtomicReference<Pair<Long, List<OperatorBusStop>>?>(null)

    suspend fun load(force: Boolean = false): List<OperatorBusStop> = withContext(Dispatchers.IO) {
        gate.withLock {
            val now = System.currentTimeMillis()
            val cachedStamp = readStamp()
            if (!force && cachedStamp != null && catalogCacheFresh(now, cachedStamp)) {
                memory.get()?.takeIf { it.first == cachedStamp }?.second?.let { return@withLock it }
                val raw = readCachedRaw()
                if (raw != null) {
                    try {
                        val parsed = parseCatalog(raw)
                        memory.set(cachedStamp to parsed)
                        return@withLock parsed
                    } catch (_: Exception) {
                    }
                }
            }
            try {
                val body = http(CATALOG_URL)
                val parsed = parseCatalog(body)
                val writtenAt = System.currentTimeMillis()
                writeCache(body, writtenAt)
                memory.set(writtenAt to parsed)
                parsed
            } catch (error: Exception) {
                coroutineContext.ensureActive()
                val raw = readCachedRaw() ?: throw error
                val stamp = readStamp() ?: 0L
                val parsed = parseCatalog(raw)
                memory.set(stamp to parsed)
                parsed
            }
        }
    }

    suspend fun fetchArrivals(stop: OperatorBusStop): List<OperatorBusArrival> = withContext(Dispatchers.IO) {
        if (stop.visits.isEmpty()) return@withContext emptyList()
        when (stop.op) {
            BusOperator.KMB, BusOperator.LWB -> kmbArrivals(stop)
            BusOperator.CTB -> batchArrivals(stop, "CTB")
            BusOperator.NLB -> batchArrivals(stop, "NLB")
            BusOperator.GMB -> gmbArrivals(stop)
            BusOperator.MTR_BUS -> mtrArrivals(stop)
        }
    }

    private fun parseCatalog(raw: String): List<OperatorBusStop> {
        val root = json.parseToJsonElement(raw) as? JsonObject
            ?: throw IOException("Bus catalog is not a JSON object")
        val routeList = root["routeList"] as? JsonObject
            ?: throw IOException("Bus catalog is missing routeList")
        val stopList = root["stopList"] as? JsonObject
            ?: throw IOException("Bus catalog is missing stopList")
        val built = LinkedHashMap<String, StopBuilder>()
        for ((routeKey, routeElement) in routeList) {
            val route = routeElement as? JsonObject ?: continue
            val routeName = route["route"].textOrNull() ?: continue
            val serviceType = route["serviceType"].textOrNull() ?: "1"
            val gtfsId = route["gtfsId"].textOrNull()
            val nlbId = route["nlbId"].textOrNull()
            val destination = route["dest"]?.jsonObject?.get("zh").textOrNull().orEmpty()
            val bound = route["bound"] as? JsonObject
            val stopGroups = route["stops"] as? JsonObject ?: continue
            for ((opCode, stopElement) in stopGroups) {
                val op = operatorFor(opCode, routeName) ?: continue
                val providerStops = stopElement as? JsonArray ?: continue
                val direction = bound?.get(opCode).textOrNull() ?: "O"
                val rawRouteId = when (op) {
                    BusOperator.GMB -> gtfsId
                    BusOperator.NLB -> nlbId ?: routeName
                    else -> gtfsId ?: routeName
                }
                val routeId = rawRouteId?.let { "${op.code}:$it" }
                providerStops.forEachIndexed { index, idElement ->
                    val providerId = idElement.textOrNull() ?: return@forEachIndexed
                    val place = stopList[providerId] as? JsonObject ?: return@forEachIndexed
                    val location = place["location"] as? JsonObject ?: return@forEachIndexed
                    val latitude = location["lat"].doubleOrNull() ?: return@forEachIndexed
                    val longitude = location["lng"].doubleOrNull() ?: return@forEachIndexed
                    val name = place["name"] as? JsonObject
                    val stopId = "${op.code}:$providerId"
                    val builder = built.getOrPut(stopId) {
                        StopBuilder(
                            providerId = providerId,
                            nameZh = name?.get("zh").textOrNull().orEmpty(),
                            nameEn = name?.get("en").textOrNull().orEmpty(),
                            latitude = latitude,
                            longitude = longitude,
                            op = op,
                        )
                    }
                    val sequence = index + 1
                    val visitId = uniqueVisitId(stopId, routeKey, direction, sequence, builder.ids)
                    builder.visits += OperatorBusVisit(
                        id = visitId,
                        route = routeName,
                        direction = direction,
                        serviceType = serviceType,
                        sequence = sequence,
                        destination = destination,
                        routeId = routeId,
                    )
                }
            }
        }
        return built.values.map { it.toStop() }
    }

    private fun operatorFor(opCode: String, routeName: String): BusOperator? = when (opCode) {
        "kmb" -> if (BusOperator.isLongWinRoute(routeName)) BusOperator.LWB else BusOperator.KMB
        "ctb" -> BusOperator.CTB
        "nlb" -> BusOperator.NLB
        "gmb" -> BusOperator.GMB
        "lrtfeeder" -> BusOperator.MTR_BUS
        else -> null
    }

    private fun kmbArrivals(stop: OperatorBusStop): List<OperatorBusArrival> {
        val rows = dataArray(http("$KMB_STOP_ETA/${enc(stop.providerId)}"))
        return kmbArrivalCards(stop, rows, System.currentTimeMillis())
    }

    private fun batchArrivals(stop: OperatorBusStop, company: String): List<OperatorBusArrival> {
        val rows = dataArray(http("$BATCH_STOP_ETA/$company/${enc(stop.providerId)}?lang=zh-hant"))
        return dpoArrivalCards(stop, company, rows, System.currentTimeMillis())
    }

    private fun gmbArrivals(stop: OperatorBusStop): List<OperatorBusArrival> {
        val rows = dataArray(http("$GMB_STOP_ETA/${enc(stop.providerId)}"))
        val visitKeys = stop.visits.mapNotNull(::gmbVisitKey).toSet()
        val now = System.currentTimeMillis()
        val acc = HashMap<String, Bucket>()
        for (row in rows) {
            if (row["enabled"] is JsonPrimitive && row["enabled"]?.jsonPrimitive?.content == "false") continue
            val key = "${row["route_id"].textOrNull()}|${row["route_seq"].intOrNull()}|${row["stop_seq"].intOrNull()}"
            if (key !in visitKeys) continue
            val etas = row["eta"] as? JsonArray ?: JsonArray(emptyList())
            val bucket = acc.getOrPut(key) { Bucket() }
            for (item in etas) {
                val eta = item as? JsonObject ?: continue
                bucket.add(parseEtaMillis(eta["timestamp"].textOrNull(), now), eta["remarks_tc"].textOrNull())
            }
        }
        return cards(stop, acc, ::gmbVisitKey)
    }

    private fun gmbVisitKey(visit: OperatorBusVisit): String? {
        val routeNum = visit.routeId?.substringAfter(':') ?: return null
        val routeSeq = gmbRouteSeq(visit.direction) ?: return null
        return "$routeNum|$routeSeq|${visit.sequence}"
    }

    private suspend fun mtrArrivals(stop: OperatorBusStop): List<OperatorBusArrival> {
        val routes = stop.visits.map { it.route }.distinct()
        val fetchedAt = System.currentTimeMillis()
        val payloads = mutableListOf<JsonObject>()
        for (chunk in routes.chunked(MTR_CONCURRENCY)) {
            coroutineContext.ensureActive()
            val part = coroutineScope {
                chunk.map { route ->
                    async(Dispatchers.IO) {
                        val body = """{"language":"zh","routeName":${jsonString(route)}}"""
                        json.parseToJsonElement(http(MTR_SCHEDULE, body)).jsonObject
                    }
                }.awaitAll()
            }
            payloads += part
        }
        return mtrArrivalCards(stop, payloads, fetchedAt)
    }

    private fun dataArray(raw: String): List<JsonObject> {
        val root = json.parseToJsonElement(raw) as? JsonObject
            ?: throw IOException("ETA response is not a JSON object")
        val data = root["data"] as? JsonArray ?: throw IOException("ETA response is missing data")
        return data.mapNotNull { it as? JsonObject }
    }

    private fun http(url: String, body: String? = null): String {
        val connection = (URL(url).openConnection() as HttpURLConnection)
        try {
            connection.requestMethod = if (body == null) "GET" else "POST"
            connection.connectTimeout = TIMEOUT_MS
            connection.readTimeout = TIMEOUT_MS
            connection.instanceFollowRedirects = true
            connection.setRequestProperty("Accept", "application/json")
            connection.setRequestProperty("User-Agent", "HKCarDash")
            if (body != null) {
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
            }
            val code = connection.responseCode
            val stream = if (code in 200..299) connection.inputStream else connection.errorStream
            if (code !in 200..299) throw IOException("HTTP $code for $url")
            return stream.bufferedReader(Charsets.UTF_8).use { it.readText() }
        } finally {
            connection.disconnect()
        }
    }

    private fun readCachedRaw(): String? {
        val file = cacheFile()
        if (!file.isFile) return null
        return try {
            file.readText(Charsets.UTF_8)
        } catch (_: Exception) {
            null
        }
    }

    private fun writeCache(raw: String, fetchedAt: Long) {
        val file = cacheFile()
        val tmp = File(file.parentFile, "${file.name}.tmp")
        tmp.writeText(raw, Charsets.UTF_8)
        if (!tmp.renameTo(file)) {
            file.writeText(raw, Charsets.UTF_8)
            tmp.delete()
        }
        stampFile().writeText(fetchedAt.toString(), Charsets.UTF_8)
    }

    private fun readStamp(): Long? = stampFile().takeIf { it.isFile }?.readText()?.trim()?.toLongOrNull()

    private fun cacheFile(): File {
        val dir = File(context.filesDir, "bus")
        if (!dir.isDirectory) dir.mkdirs()
        return File(dir, "routeFareList.min.json")
    }

    private fun stampFile(): File = File(cacheFile().parentFile, "routeFareList.fetchedAt")

    private class StopBuilder(
        val providerId: String,
        val nameZh: String,
        val nameEn: String,
        val latitude: Double,
        val longitude: Double,
        val op: BusOperator,
    ) {
        val visits = mutableListOf<OperatorBusVisit>()
        val ids = HashSet<String>()
        fun toStop() = OperatorBusStop(providerId, nameZh, nameEn, latitude, longitude, op, visits.toList())
    }

    private class Bucket {
        val eta = mutableListOf<Long>()
        var remark: String? = null
        fun add(millis: Long?, note: String?) {
            if (millis != null) eta += millis
            val text = note?.trim().orEmpty()
            if (text.isEmpty()) return
            val current = remark
            remark = when {
                current.isNullOrEmpty() -> text
                current.split('、').contains(text) -> current
                else -> "$current、$text"
            }
        }
    }

    private data class KmbTimetable(
        val route: String,
        val direction: String,
        val sequence: Int,
        val destination: String,
        val eta: List<Long>,
        val remark: String?,
    )

    companion object {
        private const val CATALOG_URL = "https://data.hkbus.app/routeFareList.min.json"
        private const val KMB_STOP_ETA = "https://data.etabus.gov.hk/v1/transport/kmb/stop-eta"
        private const val BATCH_STOP_ETA = "https://rt.data.gov.hk/v1/transport/batch/stop-eta"
        private const val GMB_STOP_ETA = "https://data.etagmb.gov.hk/eta/stop"
        private const val MTR_SCHEDULE = "https://rt.data.gov.hk/v1/transport/mtr/bus/getSchedule"
        private const val TIMEOUT_MS = 25_000
        private const val CACHE_TTL_MS = 24L * 60L * 60L * 1000L
        private const val MTR_CONCURRENCY = 4
        private const val MTR_UNAVAILABLE_SECONDS = 108_000L

        internal fun catalogCacheFresh(now: Long, stamp: Long?): Boolean =
            stamp != null && stamp <= now && now - stamp < CACHE_TTL_MS

        private fun kmbVisitKey(visit: OperatorBusVisit): String =
            "${visit.route}|${visit.direction}|${visit.serviceType}|${visit.sequence}"

        internal fun kmbArrivalCards(
            stop: OperatorBusStop,
            rows: List<JsonObject>,
            nowMillis: Long,
        ): List<OperatorBusArrival> {
            val visitKeys = stop.visits.map(::kmbVisitKey).toSet()
            val acc = HashMap<String, Bucket>()
            for (row in rows) {
                val route = row["route"].textOrNull() ?: continue
                if (BusOperator.isLongWinRoute(route) != (stop.op == BusOperator.LWB)) continue
                val key = "$route|${row["dir"].textOrNull()}|${row["service_type"].textOrNull()}|${row["seq"].intOrNull()}"
                if (key !in visitKeys) continue
                acc.getOrPut(key) { Bucket() }.add(
                    parseEtaMillis(row["eta"].textOrNull(), nowMillis), row["rmk_tc"].textOrNull(),
                )
            }
            val visitsById = stop.visits.associateBy { it.id }
            val shownTimetables = HashSet<KmbTimetable>()
            return cards(stop, acc, ::kmbVisitKey).filter { card ->
                val visit = visitsById[card.id]
                // Long Win can publish the same trip under multiple service types at one pole.
                card.eta.isEmpty() || visit == null || shownTimetables.add(
                    KmbTimetable(card.route, visit.direction, visit.sequence, card.destination, card.eta, card.remark),
                )
            }
        }

        private fun cards(
            stop: OperatorBusStop,
            acc: Map<String, Bucket>,
            visitKey: (OperatorBusVisit) -> String?,
        ): List<OperatorBusArrival> {
            val shown = HashSet<String>()
            return stop.visits.mapNotNull { visit ->
                val key = visitKey(visit)
                if (key != null && !shown.add(key)) return@mapNotNull null
                val bucket = key?.let(acc::get)
                OperatorBusArrival(
                    id = visit.id,
                    route = visit.route,
                    destination = visit.destination,
                    eta = bucket?.eta?.distinct()?.sorted().orEmpty(),
                    remark = bucket?.remark,
                )
            }
        }

        internal fun uniqueVisitId(
            stopId: String,
            routeKey: String,
            direction: String,
            sequence: Int,
            used: MutableSet<String>,
        ): String {
            val base = "$stopId|$routeKey|$direction|$sequence"
            var id = base
            var n = 2
            while (!used.add(id)) {
                id = "$base#$n"
                n++
            }
            return id
        }

        /** Live DPO groups. Card ids are not catalogue visit ids, so the generic CTA does not deep-link them. */
        internal fun dpoArrivalCards(
            stop: OperatorBusStop,
            company: String,
            rows: List<JsonObject>,
            nowMillis: Long,
        ): List<OperatorBusArrival> {
            val groups = LinkedHashMap<String, Bucket>()
            val destinations = HashMap<String, String>()
            val representedVisits = mutableSetOf<String>()
            val visitsByRouteAndSequence = stop.visits.groupBy { it.route to it.sequence }
            for (row in rows) {
                if (row["co"].textOrNull() != company) continue
                if (row["stop"].textOrNull() != stop.providerId) continue
                if (row["departed"].textOrNull() == "1") continue
                val route = row["route"].textOrNull() ?: continue
                val officialDest = row["dest"].textOrNull().orEmpty()
                val key = if (company == "NLB") {
                    "$route|${normalizeDest(officialDest)}"
                } else {
                    val dir = row["dir"].textOrNull() ?: continue
                    val seq = row["seq"].intOrNull() ?: continue
                    visitsByRouteAndSequence[route to seq].orEmpty()
                        .filter { dir.isNotBlank() && it.direction.contains(dir, ignoreCase = true) }
                        .mapTo(representedVisits) { it.id }
                    "$route|$dir|$seq"
                }
                val bucket = groups.getOrPut(key) { Bucket() }
                val known = destinations[key]
                if (known.isNullOrEmpty()) {
                    val resolved = officialDest.ifEmpty { catalogDestination(stop, route, officialDest) }
                    if (resolved.isNotEmpty()) destinations[key] = resolved
                }
                val note = if (row["noGPS"].textOrNull() == "1") "預定" else row["rmk"].textOrNull()
                bucket.add(parseEtaMillis(row["eta"].textOrNull(), nowMillis), note)
            }
            val cards = ArrayList<OperatorBusArrival>()
            for ((key, bucket) in groups) {
                val route = key.substringBefore('|')
                cards += OperatorBusArrival(
                    id = "dpo:$company:$key",
                    route = route,
                    destination = destinations[key].orEmpty().ifEmpty { catalogDestination(stop, route, "") },
                    eta = bucket.eta.distinct().sorted(),
                    remark = bucket.remark,
                )
            }
            val represented = cards.map { it.route to normalizeDest(it.destination) }.toSet()
            val seen = HashSet<Pair<String, String>>()
            for (visit in stop.visits) {
                val pair = visit.route to normalizeDest(visit.destination)
                if (visit.id in representedVisits || pair in represented || !seen.add(pair)) continue
                cards += OperatorBusArrival(
                    id = "dpo-fallback:${stop.op.code}:$pair",
                    route = visit.route,
                    destination = visit.destination,
                    eta = emptyList(),
                    remark = null,
                )
            }
            return cards
        }

        internal fun mtrArrivalCards(
            stop: OperatorBusStop,
            payloads: List<JsonObject>,
            fetchedAt: Long,
        ): List<OperatorBusArrival> {
            val cards = ArrayList<OperatorBusArrival>()
            for (payload in payloads) {
                if (payload["status"].textOrNull() != "0") continue
                if (payload["isSuspended"].textOrNull() == "1") continue
                val route = payload["routeName"].textOrNull() ?: continue
                val visits = stop.visits.filter { it.route == route }
                if (visits.isEmpty()) continue
                val stops = payload["busStop"] as? JsonArray ?: continue
                val board = stops.firstOrNull { (it as? JsonObject)?.get("busStopId").textOrNull() == stop.providerId } as? JsonObject
                    ?: continue
                if (board["isSuspended"].textOrNull() == "1") continue
                val terminal = visits.any { it.sequence == 1 }
                val destination = visits.firstOrNull { it.sequence == 1 }?.destination ?: visits.first().destination
                val bucket = Bucket()
                val buses = board["bus"] as? JsonArray ?: JsonArray(emptyList())
                for (busElement in buses) {
                    val bus = busElement as? JsonObject ?: continue
                    if (bus["isSuspended"].textOrNull() == "1") continue
                    val arrivalText = bus["arrivalTimeInSecond"].textOrNull()
                    val arrivalSec = arrivalText?.toLongOrNull()
                    val departureSec = bus["departureTimeInSecond"].longOrNull()
                    val explicitSentinel = arrivalText != null && arrivalSec == MTR_UNAVAILABLE_SECONDS
                    val scheduledTerminal = terminal && bus["isScheduled"].textOrNull() == "1" && explicitSentinel
                    val time = when {
                        arrivalSec != null && arrivalSec != MTR_UNAVAILABLE_SECONDS && arrivalSec >= 0 ->
                            fetchedAt + arrivalSec * 1000L
                        scheduledTerminal && departureSec != null && departureSec >= 0 &&
                            departureSec != MTR_UNAVAILABLE_SECONDS ->
                            fetchedAt + departureSec * 1000L
                        else -> null
                    } ?: continue
                    if (time < fetchedAt && arrivalSec != 0L) continue
                    val fromDeparture = explicitSentinel
                    bucket.add(time, if (fromDeparture) "預定開出" else bus["busRemark"].textOrNull())
                }
                cards += OperatorBusArrival(
                    id = "mtr:${stop.providerId}:$route",
                    route = route,
                    destination = destination,
                    eta = bucket.eta.distinct().sorted(),
                    remark = bucket.remark,
                )
            }
            return cards
        }

        private fun catalogDestination(stop: OperatorBusStop, route: String, officialDest: String): String {
            val wanted = normalizeDest(officialDest)
            val matches = stop.visits.filter { visit ->
                visit.route == route && (wanted.isEmpty() || normalizeDest(visit.destination) == wanted)
            }
            val distinct = matches.map { it.destination }.distinct()
            return distinct.singleOrNull().orEmpty()
        }

        private fun enc(value: String): String = Uri.encode(value)

        private fun gmbRouteSeq(direction: String): Int? = when (direction) {
            "O" -> 1
            "I" -> 2
            else -> null
        }

        internal fun normalizeDest(value: String): String =
            java.text.Normalizer.normalize(value, java.text.Normalizer.Form.NFKC)
                .replace("\\s+".toRegex(), "")

        internal fun parseEtaMillis(text: String?, nowMillis: Long = System.currentTimeMillis()): Long? {
            val raw = text?.trim().orEmpty()
            if (raw.isEmpty()) return null
            val instant = try {
                OffsetDateTime.parse(raw).toInstant()
            } catch (_: DateTimeParseException) {
                try {
                    Instant.parse(raw)
                } catch (_: DateTimeParseException) {
                    return null
                }
            }
            val millis = instant.toEpochMilli()
            return millis.takeIf { it >= nowMillis }
        }

        private fun jsonString(value: String): String = buildString {
            append('"')
            for (ch in value) {
                when (ch) {
                    '\\' -> append("\\\\")
                    '"' -> append("\\\"")
                    else -> append(ch)
                }
            }
            append('"')
        }

        private fun JsonElement?.textOrNull(): String? = when (this) {
            null, is JsonNull -> null
            is JsonPrimitive -> content.takeIf { it.isNotEmpty() && it != "null" }
            else -> null
        }

        private fun JsonElement?.intOrNull(): Int? = textOrNull()?.toIntOrNull()

        private fun JsonElement?.longOrNull(): Long? = textOrNull()?.toLongOrNull()

        private fun JsonElement?.doubleOrNull(): Double? = textOrNull()?.toDoubleOrNull()
    }
}
