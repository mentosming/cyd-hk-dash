package com.kmai.hkcardash.data.kmb

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.time.Instant
import java.time.OffsetDateTime

class KmbParseException(message: String, cause: Throwable? = null) : Exception(message, cause)

data class KmbParsedEta(
    val generatedAtEpochMillis: Long?,
    val arrivals: List<KmbArrival>,
    val destTc: String?,
    val destEn: String?,
)

/**
 * Strict, resilient parser for official DATA.GOV.HK KMB/LWB Open Data API responses:
 * - `/v1/transport/kmb/route/`
 * - `/v1/transport/kmb/route-stop/{route}/{direction}/{service_type}`
 * - `/v1/transport/kmb/stop/{stop_id}`
 * - `/v1/transport/kmb/eta/{stop_id}/{route}/{service_type}`
 */
object KmbApiParser {
    private val json = Json {
        ignoreUnknownKeys = true
        isLenient = true
    }

    fun parseRoutes(rawJson: String): List<KmbRouteOption> {
        val root = parseRootObject(rawJson)
        val data = root["data"] as? JsonArray
            ?: throw KmbParseException("Missing 'data' array in KMB route response")

        val unique = LinkedHashMap<String, KmbRouteOption>()
        for (element in data) {
            val row = element as? JsonObject ?: continue
            val route = row.stringOrNull("route")?.trim().orEmpty()
            val origTc = row.stringOrNull("orig_tc")?.trim().orEmpty()
            val destTc = row.stringOrNull("dest_tc")?.trim().orEmpty()
            if (route.isEmpty() || (origTc.isEmpty() && destTc.isEmpty())) continue

            val rawBound = row.stringOrNull("bound")?.trim()?.uppercase()
            val bound = when (rawBound) {
                "I", "INBOUND" -> "I"
                "O", "OUTBOUND" -> "O"
                else -> continue
            }
            val serviceType = row.scalarAsString("service_type")?.trim().takeUnless { it.isNullOrEmpty() } ?: "1"
            val option = KmbRouteOption(
                route = route,
                bound = bound,
                serviceType = serviceType,
                origTc = origTc,
                origEn = row.stringOrNull("orig_en")?.trim().orEmpty(),
                destTc = destTc,
                destEn = row.stringOrNull("dest_en")?.trim().orEmpty(),
            )
            unique.putIfAbsent(option.key, option)
        }
        return unique.values.sortedWith(RouteOptionComparator)
    }

    fun parseRouteStops(rawJson: String): List<KmbRouteStopRef> {
        val root = parseRootObject(rawJson)
        val data = root["data"] as? JsonArray
            ?: throw KmbParseException("Missing 'data' array in KMB route-stop response")

        val out = ArrayList<KmbRouteStopRef>(data.size)
        for (element in data) {
            val row = element as? JsonObject ?: continue
            val stopId = row.stringOrNull("stop")?.trim().orEmpty()
            if (stopId.isEmpty()) continue
            val seq = row.intOrNull("seq") ?: continue
            out.add(KmbRouteStopRef(stopId = stopId, seq = seq))
        }
        return out.sortedBy { it.seq }
    }

    fun parseStopInfo(rawJson: String, fallbackStopId: String): KmbStopInfo {
        val root = parseRootObject(rawJson)
        val data = root["data"] as? JsonObject
            ?: throw KmbParseException("Missing 'data' object in KMB stop response")
        val stopId = data.stringOrNull("stop")?.trim().takeUnless { it.isNullOrEmpty() } ?: fallbackStopId
        val nameTc = data.stringOrNull("name_tc")?.trim().takeUnless { it.isNullOrEmpty() } ?: stopId
        val nameEn = data.stringOrNull("name_en")?.trim().orEmpty()
        return KmbStopInfo(stopId = stopId, nameTc = nameTc, nameEn = nameEn)
    }

    /**
     * Parses KMB `/eta/{stop}/{route}/{service_type}` and filters rows matching
     * [expectedBound] (`"O"` or `"I"`), [expectedServiceType], and (when present in the row)
     * [expectedRoute]. Preserves `eta: null` rows with remarks so the UI can distinguish
     * timetable/remark-only responses from completely empty departures.
     */
    fun parseEtaResponse(
        rawJson: String,
        expectedRoute: String,
        expectedBound: String,
        expectedServiceType: String,
    ): KmbParsedEta {
        val root = parseRootObject(rawJson)
        val data = root["data"] as? JsonArray
            ?: throw KmbParseException("Missing 'data' array in KMB ETA response")

        val normalizedExpectedBound = normalizeBound(expectedBound)
        val normalizedExpectedRoute = expectedRoute.trim().uppercase()
        val normalizedExpectedServiceType = expectedServiceType.trim().ifEmpty { "1" }

        val generatedAt = root.stringOrNull("generated_timestamp")?.let(::parseIsoEpochMillis)
        val arrivals = ArrayList<KmbArrival>()
        var destTc: String? = null
        var destEn: String? = null

        data.forEachIndexed { index, element ->
            val row = element as? JsonObject ?: return@forEachIndexed

            val rowDir = row.stringOrNull("dir")?.let(::normalizeBound)
            if (rowDir != normalizedExpectedBound) return@forEachIndexed

            val rowServiceType = row.scalarAsString("service_type")?.trim()
            if (rowServiceType != null && rowServiceType != normalizedExpectedServiceType) {
                return@forEachIndexed
            }

            val rowRoute = row.stringOrNull("route")?.trim()?.uppercase()
            if (rowRoute != null && normalizedExpectedRoute.isNotEmpty() && rowRoute != normalizedExpectedRoute) {
                return@forEachIndexed
            }

            val rowDestTc = row.stringOrNull("dest_tc")?.trim().orEmpty()
            val rowDestEn = row.stringOrNull("dest_en")?.trim().orEmpty()
            if (destTc.isNullOrEmpty() && rowDestTc.isNotEmpty()) destTc = rowDestTc
            if (destEn.isNullOrEmpty() && rowDestEn.isNotEmpty()) destEn = rowDestEn

            val etaSeq = row.intOrNull("eta_seq") ?: (index + 1)
            val etaRaw = row.stringOrNull("eta")?.trim()
            val arrivalMillis = if (etaRaw.isNullOrEmpty()) null else parseIsoEpochMillis(etaRaw)
            val dataTs = row.stringOrNull("data_timestamp")?.let(::parseIsoEpochMillis)

            // If KMB sent a non-null, non-blank ETA string that is completely unparseable,
            // skip it rather than turning a corrupt timestamp into a fake scheduled row.
            if (!etaRaw.isNullOrEmpty() && arrivalMillis == null) return@forEachIndexed

            arrivals.add(
                KmbArrival(
                    etaSeq = etaSeq,
                    arrivalEpochMillis = arrivalMillis,
                    destTc = rowDestTc,
                    destEn = rowDestEn,
                    remarkTc = row.stringOrNull("rmk_tc")?.trim().orEmpty(),
                    remarkEn = row.stringOrNull("rmk_en")?.trim().orEmpty(),
                    dataTimestampEpochMillis = dataTs,
                )
            )
        }

        val sorted = arrivals.sortedBy { it.etaSeq }
        return KmbParsedEta(
            generatedAtEpochMillis = generatedAt,
            arrivals = sorted,
            destTc = destTc,
            destEn = destEn,
        )
    }

    internal fun parseIsoEpochMillis(iso: String): Long? {
        return try {
            OffsetDateTime.parse(iso).toInstant().toEpochMilli()
        } catch (_: Exception) {
            try {
                Instant.parse(iso).toEpochMilli()
            } catch (_: Exception) {
                null
            }
        }
    }

    private fun parseRootObject(rawJson: String): JsonObject {
        val element = try {
            json.parseToJsonElement(rawJson)
        } catch (e: Exception) {
            throw KmbParseException("Invalid JSON payload", e)
        }
        return element as? JsonObject
            ?: throw KmbParseException("Expected JSON object at root")
    }

    private fun normalizeBound(raw: String): String = when (raw.trim().uppercase()) {
        "I", "INBOUND" -> "I"
        else -> "O"
    }

    private fun JsonObject.stringOrNull(key: String): String? {
        val element: JsonElement = this[key] ?: return null
        if (element is JsonNull) return null
        val primitive = element as? JsonPrimitive ?: return null
        return if (primitive.isString) primitive.content else null
    }

    private fun JsonObject.scalarAsString(key: String): String? {
        val element: JsonElement = this[key] ?: return null
        if (element is JsonNull) return null
        val primitive = element as? JsonPrimitive ?: return null
        return primitive.content
    }

    private fun JsonObject.intOrNull(key: String): Int? = scalarAsString(key)?.trim()?.toIntOrNull()

    /**
     * Natural route ordering: numeric routes ascending (`1`, `1A`, `2`, `6`, `11`, `270A`),
     * followed by prefix-letter routes (`A31`, `E33`, `N121`), then outbound before inbound,
     * then service type ascending.
     */
    private object RouteOptionComparator : Comparator<KmbRouteOption> {
        private val regex = Regex("^([A-Za-z]*)(\\d+)([A-Za-z]*)$")

        override fun compare(a: KmbRouteOption, b: KmbRouteOption): Int {
            val routeCmp = compareRouteCode(a.route, b.route)
            if (routeCmp != 0) return routeCmp
            val boundCmp = boundRank(a.normalizedBound).compareTo(boundRank(b.normalizedBound))
            if (boundCmp != 0) return boundCmp
            val stA = a.serviceType.toIntOrNull() ?: Int.MAX_VALUE
            val stB = b.serviceType.toIntOrNull() ?: Int.MAX_VALUE
            val stCmp = stA.compareTo(stB)
            return if (stCmp != 0) stCmp else a.serviceType.compareTo(b.serviceType)
        }

        private fun boundRank(bound: String): Int = if (bound == "O") 0 else 1

        private fun compareRouteCode(a: String, b: String): Int {
            val ma = regex.matchEntire(a.trim())
            val mb = regex.matchEntire(b.trim())
            if (ma != null && mb != null) {
                val prefA = ma.groupValues[1].uppercase()
                val prefB = mb.groupValues[1].uppercase()
                val prefCmp = prefA.compareTo(prefB)
                if (prefCmp != 0) return prefCmp
                val numA = ma.groupValues[2].toIntOrNull() ?: Int.MAX_VALUE
                val numB = mb.groupValues[2].toIntOrNull() ?: Int.MAX_VALUE
                val numCmp = numA.compareTo(numB)
                if (numCmp != 0) return numCmp
                return ma.groupValues[3].uppercase().compareTo(mb.groupValues[3].uppercase())
            }
            return a.compareTo(b, ignoreCase = true)
        }
    }
}
