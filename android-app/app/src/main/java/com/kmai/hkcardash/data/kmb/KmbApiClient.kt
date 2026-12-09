package com.kmai.hkcardash.data.kmb

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.time.Clock
import java.util.concurrent.ConcurrentHashMap

interface KmbHttpTransport {
    suspend fun get(url: String): String
}

class UrlConnectionKmbTransport(
    private val connectTimeoutMs: Int = 12_000,
    private val readTimeoutMs: Int = 12_000,
) : KmbHttpTransport {
    override suspend fun get(url: String): String = withContext(Dispatchers.IO) {
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = connectTimeoutMs
            readTimeout = readTimeoutMs
            setRequestProperty("Accept", "application/json")
            setRequestProperty("User-Agent", "HKCarDash-Android/0.1")
        }
        try {
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IOException("HTTP $code from $url")
            }
            conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
        } finally {
            conn.disconnect()
        }
    }
}

/**
 * Live KMB/LWB client using official DATA.GOV.HK Open Data API endpoints.
 *
 * Matches the iOS `TransitService` + `TransitCatalog` contract:
 * - Route directory: `/v1/transport/kmb/route/`
 * - Route stop list: `/v1/transport/kmb/route-stop/{route}/{outbound|inbound}/{service_type}`
 * - Stop metadata:   `/v1/transport/kmb/stop/{stop_id}`
 * - Live ETA:        `/v1/transport/kmb/eta/{stop_id}/{route}/{service_type}`
 */
class KmbApiClient(
    private val transport: KmbHttpTransport = UrlConnectionKmbTransport(),
    private val clock: Clock = Clock.systemUTC(),
    private val baseUrl: String = OFFICIAL_BASE_URL,
) {
    @Volatile
    private var cachedRoutes: List<KmbRouteOption>? = null
    @Volatile
    private var cachedAllStops: List<KmbStopInfo>? = null
    private val allStopsMutex = Mutex()
    private val stopCache = ConcurrentHashMap<String, KmbStopInfo>()

    fun cachedStop(stopId: String): KmbStopInfo? = stopCache[stopId]

    suspend fun fetchRoutes(forceRefresh: Boolean = false): List<KmbRouteOption> {
        if (!forceRefresh) {
            cachedRoutes?.let { return it }
        }
        val body = transport.get("$baseUrl/route/")
        val routes = KmbApiParser.parseRoutes(body)
        if (routes.isNotEmpty()) {
            cachedRoutes = routes
        }
        return routes
    }

    /**
     * Fetches and caches the full static KMB stop directory (`GET /stop`) with WGS84
     * coordinates so map markers and route-stop lookups do not make duplicate per-pin calls.
     */
    suspend fun fetchAllStops(forceRefresh: Boolean = false): List<KmbStopInfo> {
        if (!forceRefresh) {
            cachedAllStops?.let { return it }
        }
        return allStopsMutex.withLock {
            if (!forceRefresh) {
                cachedAllStops?.let { return@withLock it }
            }
            val body = transport.get("$baseUrl/stop")
            val stops = KmbApiParser.parseAllStops(body)
            if (stops.isNotEmpty()) {
                for (stop in stops) {
                    stopCache[stop.stopId] = stop
                }
                cachedAllStops = stops
            }
            stops
        }
    }

    suspend fun fetchStopsForRoute(
        route: String,
        bound: String,
        serviceType: String = "1",
    ): List<KmbRouteStop> = coroutineScope {
        val dirSegment = if (bound.equals("I", ignoreCase = true)) "inbound" else "outbound"
        val encodedRoute = encodeSegment(route.trim().uppercase())
        val encodedSt = encodeSegment(serviceType.trim().ifEmpty { "1" })
        val listBody = transport.get("$baseUrl/route-stop/$encodedRoute/$dirSegment/$encodedSt")
        val refs = KmbApiParser.parseRouteStops(listBody)
        if (refs.isEmpty()) return@coroutineScope emptyList()

        // Resolve stop names politely with bounded concurrency and in-memory caching.
        val semaphore = Semaphore(permits = 6)
        refs.map { ref ->
            async {
                val info = stopCache[ref.stopId] ?: semaphore.withPermit {
                    stopCache[ref.stopId] ?: run {
                        val fetched = try {
                            val stopBody = transport.get("$baseUrl/stop/${encodeSegment(ref.stopId)}")
                            KmbApiParser.parseStopInfo(stopBody, fallbackStopId = ref.stopId)
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            KmbStopInfo(stopId = ref.stopId, nameTc = ref.stopId, nameEn = "")
                        }
                        if (fetched.nameTc != ref.stopId || fetched.nameEn.isNotEmpty()) {
                            stopCache[ref.stopId] = fetched
                        }
                        fetched
                    }
                }
                KmbRouteStop(
                    stopId = ref.stopId,
                    seq = ref.seq,
                    nameTc = info.nameTc,
                    nameEn = info.nameEn,
                    lat = info.lat,
                    lng = info.lng,
                )
            }
        }.awaitAll().sortedBy { it.seq }
    }

    suspend fun fetchStopEta(stopId: String): KmbStopEtaSnapshot {
        val trimmedStopId = stopId.trim()
        val encodedStop = encodeSegment(trimmedStopId)
        val body = transport.get("$baseUrl/stop-eta/$encodedStop")
        val fetchedAt = clock.millis()
        val parsed = KmbApiParser.parseStopEtaResponse(
            rawJson = body,
            stopId = trimmedStopId,
        )
        return KmbStopEtaSnapshot(
            stopId = trimmedStopId,
            fetchedAtEpochMillis = fetchedAt,
            generatedAtEpochMillis = parsed.generatedAtEpochMillis,
            routes = parsed.routes,
        )
    }

    suspend fun fetchLiveEta(selection: KmbSelection): KmbEtaSnapshot {
        val encodedStop = encodeSegment(selection.stopId.trim())
        val encodedRoute = encodeSegment(selection.route.trim().uppercase())
        val encodedSt = encodeSegment(selection.serviceType.trim().ifEmpty { "1" })
        val body = transport.get("$baseUrl/eta/$encodedStop/$encodedRoute/$encodedSt")
        val fetchedAt = clock.millis()
        val parsed = KmbApiParser.parseEtaResponse(
            rawJson = body,
            expectedRoute = selection.route,
            expectedBound = selection.normalizedBound,
            expectedServiceType = selection.serviceType,
        )
        val enrichedSelection = selection.copy(
            destTc = selection.destTc.ifBlank { parsed.destTc.orEmpty() },
            destEn = selection.destEn.ifBlank { parsed.destEn.orEmpty() },
        )
        return KmbEtaSnapshot(
            selection = enrichedSelection,
            fetchedAtEpochMillis = fetchedAt,
            generatedAtEpochMillis = parsed.generatedAtEpochMillis,
            arrivals = parsed.arrivals,
            isDemo = false,
        )
    }

    private fun encodeSegment(value: String): String =
        URLEncoder.encode(value, Charsets.UTF_8.name()).replace("+", "%20")

    companion object {
        const val OFFICIAL_BASE_URL = "https://data.etabus.gov.hk/v1/transport/kmb"
    }
}
