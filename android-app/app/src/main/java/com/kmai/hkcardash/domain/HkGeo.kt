package com.kmai.hkcardash.domain

import com.kmai.hkcardash.data.kmb.KmbStopInfo
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

data class GeoPoint(
    val lat: Double,
    val lng: Double,
)

data class DistrictPreset(
    val labelTc: String,
    val center: GeoPoint,
    val zoom: Double = 15.8,
)

data class NearbyKmbStop(
    val stop: KmbStopInfo,
    val distanceMeters: Double,
)

/**
 * Pure WGS84 geo helpers for Hong Kong bus stop proximity and marker capping.
 */
object HkGeo {
    private const val EARTH_RADIUS_METERS = 6_371_000.0

    val DEFAULT_HK_CENTER = GeoPoint(lat = 22.3193, lng = 114.1694) // 旺角
    const val DEFAULT_HK_ZOOM = 15.8

    val HK_MIN_LAT = 22.13
    val HK_MAX_LAT = 22.58
    val HK_MIN_LNG = 113.82
    val HK_MAX_LNG = 114.45

    val DISTRICT_PRESETS: List<DistrictPreset> = listOf(
        DistrictPreset("旺角", GeoPoint(22.3193, 114.1694), 16.0),
        DistrictPreset("尖沙咀", GeoPoint(22.2974, 114.1722), 16.0),
        DistrictPreset("中環", GeoPoint(22.2820, 114.1582), 16.0),
        DistrictPreset("沙田", GeoPoint(22.3824, 114.1886), 15.6),
        DistrictPreset("觀塘", GeoPoint(22.3122, 114.2259), 15.8),
        DistrictPreset("屯門", GeoPoint(22.3917, 113.9762), 15.6),
    )

    fun haversineMeters(
        lat1: Double,
        lng1: Double,
        lat2: Double,
        lng2: Double,
    ): Double {
        val dLat = Math.toRadians(lat2 - lat1)
        val dLng = Math.toRadians(lng2 - lng1)
        val rLat1 = Math.toRadians(lat1)
        val rLat2 = Math.toRadians(lat2)
        val a = sin(dLat / 2.0) * sin(dLat / 2.0) +
            cos(rLat1) * cos(rLat2) * sin(dLng / 2.0) * sin(dLng / 2.0)
        val c = 2.0 * atan2(sqrt(a), sqrt((1.0 - a).coerceAtLeast(0.0)))
        return EARTH_RADIUS_METERS * c
    }

    /**
     * Returns up to [maxCount] KMB stops with valid WGS84 coordinates sorted by
     * distance to ([centerLat], [centerLng]). Prefers stops within [maxRadiusMeters],
     * falling back to the closest stops overall if the viewport is outside dense areas.
     */
    fun findNearbyStops(
        allStops: List<KmbStopInfo>,
        centerLat: Double,
        centerLng: Double,
        maxCount: Int = 80,
        maxRadiusMeters: Double = 2_500.0,
    ): List<NearbyKmbStop> {
        if (allStops.isEmpty() || maxCount <= 0) return emptyList()
        val withDist = ArrayList<NearbyKmbStop>(minOf(allStops.size, 256))
        for (stop in allStops) {
            val lat = stop.lat ?: continue
            val lng = stop.lng ?: continue
            val d = haversineMeters(centerLat, centerLng, lat, lng)
            if (d <= maxRadiusMeters) {
                withDist.add(NearbyKmbStop(stop = stop, distanceMeters = d))
            }
        }
        if (withDist.isNotEmpty()) {
            withDist.sortBy { it.distanceMeters }
            return if (withDist.size > maxCount) withDist.subList(0, maxCount) else withDist
        }

        val fallback = allStops.mapNotNull { stop ->
            val lat = stop.lat ?: return@mapNotNull null
            val lng = stop.lng ?: return@mapNotNull null
            NearbyKmbStop(
                stop = stop,
                distanceMeters = haversineMeters(centerLat, centerLng, lat, lng),
            )
        }.sortedBy { it.distanceMeters }
        return if (fallback.size > maxCount) fallback.subList(0, maxCount) else fallback
    }

    fun formatDistanceTc(meters: Double): String {
        val safe = meters.coerceAtLeast(0.0)
        return if (safe < 1_000.0) {
            "${safe.roundToInt()} 米"
        } else {
            String.format(java.util.Locale.US, "%.1f 公里", safe / 1_000.0)
        }
    }
}
