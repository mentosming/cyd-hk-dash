package com.kmai.hkcardash.ui.map

import android.graphics.PointF
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.kmai.hkcardash.data.kmb.KmbRouteStop
import com.kmai.hkcardash.data.kmb.KmbStopInfo
import com.kmai.hkcardash.domain.HkGeo
import com.kmai.hkcardash.domain.NearbyKmbStop
import com.kmai.hkcardash.ui.theme.HkPalette
import com.kmai.hkcardash.ui.today.MapCameraRequest
import org.maplibre.android.MapLibre
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.MapView
import org.maplibre.android.maps.Style
import org.maplibre.android.style.layers.CircleLayer
import org.maplibre.android.style.layers.PropertyFactory
import org.maplibre.android.style.sources.GeoJsonSource
import kotlin.math.hypot

private const val SRC_NEARBY_STOPS = "kmb-nearby-stops-src"
private const val SRC_ROUTE_STOPS = "kmb-route-stops-src"
private const val SRC_SELECTED_STOP = "kmb-selected-stop-src"

private const val LAYER_NEARBY_STOPS = "kmb-nearby-stops-layer"
private const val LAYER_ROUTE_STOPS = "kmb-route-stops-layer"
private const val LAYER_SELECTED_RING = "kmb-selected-stop-ring"
private const val LAYER_SELECTED_CORE = "kmb-selected-stop-core"

private const val LANDSD_WGS84_STYLE_JSON = """
{
  "version": 8,
  "name": "HK LandsD WGS84 Raster",
  "sources": {
    "landsd-basemap": {
      "type": "raster",
      "tiles": [
        "https://mapapi.geodata.gov.hk/gs/api/v1.0.0/xyz/basemap/WGS84/{z}/{x}/{y}.png"
      ],
      "tileSize": 256,
      "maxzoom": 20
    },
    "landsd-label-tc": {
      "type": "raster",
      "tiles": [
        "https://mapapi.geodata.gov.hk/gs/api/v1.0.0/xyz/label/hk/tc/WGS84/{z}/{x}/{y}.png"
      ],
      "tileSize": 256,
      "maxzoom": 20
    }
  },
  "layers": [
    {
      "id": "landsd-basemap-layer",
      "type": "raster",
      "source": "landsd-basemap"
    },
    {
      "id": "landsd-label-tc-layer",
      "type": "raster",
      "source": "landsd-label-tc"
    }
  ]
}
"""

private data class MapPinTarget(
    val stopId: String,
    val lat: Double,
    val lng: Double,
)

/**
 * Real WGS84 Hong Kong map backed by MapLibre Native GL Android and LandsD open
 * raster tiles (basemap + Traditional Chinese labels), with capped stop overlays
 * and exact stop-ID hit testing.
 */
@Composable
fun LandsdBusMapView(
    nearbyStops: List<NearbyKmbStop>,
    routeStops: List<KmbRouteStop>,
    selectedStop: KmbStopInfo?,
    cameraRequest: MapCameraRequest?,
    onCameraIdle: (lat: Double, lng: Double) -> Unit,
    onSelectStopId: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val density = LocalDensity.current
    val hitRadiusPx = with(density) { 28.dp.toPx() }

    val latestOnCameraIdle by rememberUpdatedState(onCameraIdle)
    val latestOnSelectStopId by rememberUpdatedState(onSelectStopId)

    val clickablePins = remember(nearbyStops, routeStops, selectedStop) {
        buildList {
            if (selectedStop?.lat != null && selectedStop.lng != null) {
                add(MapPinTarget(selectedStop.stopId, selectedStop.lat, selectedStop.lng))
            }
            for (rs in routeStops) {
                if (rs.lat != null && rs.lng != null) {
                    add(MapPinTarget(rs.stopId, rs.lat, rs.lng))
                }
            }
            for (near in nearbyStops) {
                val lat = near.stop.lat ?: continue
                val lng = near.stop.lng ?: continue
                add(MapPinTarget(near.stop.stopId, lat, lng))
            }
        }
    }
    val latestClickablePins by rememberUpdatedState(clickablePins)

    val nearbyGeoJson = remember(nearbyStops) {
        buildPointsFeatureCollectionJson(
            nearbyStops.mapNotNull { item ->
                val lat = item.stop.lat ?: return@mapNotNull null
                val lng = item.stop.lng ?: return@mapNotNull null
                MapPinTarget(item.stop.stopId, lat, lng)
            }
        )
    }

    val routeStopsGeoJson = remember(routeStops) {
        buildPointsFeatureCollectionJson(
            routeStops.mapNotNull { rs ->
                val lat = rs.lat ?: return@mapNotNull null
                val lng = rs.lng ?: return@mapNotNull null
                MapPinTarget(rs.stopId, lat, lng)
            }
        )
    }

    val selectedStopGeoJson = remember(selectedStop) {
        val list = if (selectedStop?.lat != null && selectedStop.lng != null) {
            listOf(MapPinTarget(selectedStop.stopId, selectedStop.lat, selectedStop.lng))
        } else {
            emptyList()
        }
        buildPointsFeatureCollectionJson(list)
    }

    val mapView = remember(context) {
        MapLibre.getInstance(context.applicationContext)
        MapView(context).apply {
            onCreate(null)
        }
    }

    var mapRef by remember { mutableStateOf<MapLibreMap?>(null) }
    var styleReady by remember { mutableStateOf(false) }

    DisposableEffect(lifecycleOwner, mapView) {
        var isStarted = false
        var isResumed = false
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_START -> {
                    if (!isStarted) {
                        mapView.onStart()
                        isStarted = true
                    }
                }
                Lifecycle.Event.ON_RESUME -> {
                    if (!isResumed) {
                        mapView.onResume()
                        isResumed = true
                    }
                }
                Lifecycle.Event.ON_PAUSE -> {
                    if (isResumed) {
                        mapView.onPause()
                        isResumed = false
                    }
                }
                Lifecycle.Event.ON_STOP -> {
                    if (isStarted) {
                        mapView.onStop()
                        isStarted = false
                    }
                }
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
            if (isResumed) mapView.onPause()
            if (isStarted) mapView.onStop()
            mapView.onDestroy()
        }
    }

    LaunchedEffect(mapRef, styleReady, nearbyGeoJson, routeStopsGeoJson, selectedStopGeoJson) {
        val style = mapRef?.style
        if (style != null && styleReady && style.isFullyLoaded) {
            style.getSourceAs<GeoJsonSource>(SRC_NEARBY_STOPS)?.setGeoJson(nearbyGeoJson)
            style.getSourceAs<GeoJsonSource>(SRC_ROUTE_STOPS)?.setGeoJson(routeStopsGeoJson)
            style.getSourceAs<GeoJsonSource>(SRC_SELECTED_STOP)?.setGeoJson(selectedStopGeoJson)
        }
    }

    LaunchedEffect(mapRef, cameraRequest?.requestId) {
        val map = mapRef ?: return@LaunchedEffect
        val req = cameraRequest ?: return@LaunchedEffect
        map.animateCamera(
            CameraUpdateFactory.newLatLngZoom(LatLng(req.lat, req.lng), req.zoom),
            420,
        )
    }

    AndroidView(
        factory = {
            mapView.apply {
                getMapAsync { map ->
                    mapRef = map
                    map.uiSettings.isAttributionEnabled = false
                    map.uiSettings.isLogoEnabled = false
                    map.uiSettings.isCompassEnabled = true
                    map.uiSettings.isTiltGesturesEnabled = false
                    map.setMinZoomPreference(10.5)
                    map.setMaxZoomPreference(19.0)
                    map.setLatLngBoundsForCameraTarget(
                        LatLngBounds.Builder()
                            .include(LatLng(HkGeo.HK_MIN_LAT, HkGeo.HK_MIN_LNG))
                            .include(LatLng(HkGeo.HK_MAX_LAT, HkGeo.HK_MAX_LNG))
                            .build()
                    )

                    val initialTarget = cameraRequest?.let { LatLng(it.lat, it.lng) }
                        ?: LatLng(HkGeo.DEFAULT_HK_CENTER.lat, HkGeo.DEFAULT_HK_CENTER.lng)
                    val initialZoom = cameraRequest?.zoom ?: HkGeo.DEFAULT_HK_ZOOM
                    map.cameraPosition = CameraPosition.Builder()
                        .target(initialTarget)
                        .zoom(initialZoom)
                        .build()

                    map.setStyle(Style.Builder().fromJson(LANDSD_WGS84_STYLE_JSON)) { style ->
                        installStopOverlayLayers(
                            style = style,
                            nearbyGeoJson = nearbyGeoJson,
                            routeStopsGeoJson = routeStopsGeoJson,
                            selectedStopGeoJson = selectedStopGeoJson,
                        )
                        styleReady = true
                    }

                    map.addOnCameraIdleListener {
                        val center = map.cameraPosition.target
                        if (center != null) {
                            latestOnCameraIdle(center.latitude, center.longitude)
                        }
                    }

                    map.addOnMapClickListener { clicked ->
                        val touchPt = map.projection.toScreenLocation(clicked)
                        val hitStopId = findClosestStopOnScreen(
                            map = map,
                            touchPoint = touchPt,
                            pins = latestClickablePins,
                            maxRadiusPx = hitRadiusPx,
                        )
                        if (hitStopId != null) {
                            latestOnSelectStopId(hitStopId)
                            true
                        } else {
                            false
                        }
                    }
                }
            }
        },
        modifier = modifier,
    )
}

private fun installStopOverlayLayers(
    style: Style,
    nearbyGeoJson: String,
    routeStopsGeoJson: String,
    selectedStopGeoJson: String,
) {
    style.addSource(GeoJsonSource(SRC_NEARBY_STOPS, nearbyGeoJson))
    style.addSource(GeoJsonSource(SRC_ROUTE_STOPS, routeStopsGeoJson))
    style.addSource(GeoJsonSource(SRC_SELECTED_STOP, selectedStopGeoJson))

    style.addLayer(
        CircleLayer(LAYER_NEARBY_STOPS, SRC_NEARBY_STOPS).withProperties(
            PropertyFactory.circleRadius(6.5f),
            PropertyFactory.circleColor(HkPalette.TrafficBlue.toArgb()),
            PropertyFactory.circleStrokeWidth(2.0f),
            PropertyFactory.circleStrokeColor(android.graphics.Color.WHITE),
        )
    )

    style.addLayer(
        CircleLayer(LAYER_ROUTE_STOPS, SRC_ROUTE_STOPS).withProperties(
            PropertyFactory.circleRadius(7.5f),
            PropertyFactory.circleColor(HkPalette.Vermilion.toArgb()),
            PropertyFactory.circleStrokeWidth(2.2f),
            PropertyFactory.circleStrokeColor(HkPalette.CardCream.toArgb()),
        )
    )

    style.addLayer(
        CircleLayer(LAYER_SELECTED_RING, SRC_SELECTED_STOP).withProperties(
            PropertyFactory.circleRadius(13.0f),
            PropertyFactory.circleColor(HkPalette.PaleSalmonCard.toArgb()),
            PropertyFactory.circleStrokeWidth(2.5f),
            PropertyFactory.circleStrokeColor(HkPalette.DarkInk.toArgb()),
        )
    )

    style.addLayer(
        CircleLayer(LAYER_SELECTED_CORE, SRC_SELECTED_STOP).withProperties(
            PropertyFactory.circleRadius(7.5f),
            PropertyFactory.circleColor(HkPalette.Vermilion.toArgb()),
            PropertyFactory.circleStrokeWidth(2.0f),
            PropertyFactory.circleStrokeColor(android.graphics.Color.WHITE),
        )
    )
}

private fun findClosestStopOnScreen(
    map: MapLibreMap,
    touchPoint: PointF,
    pins: List<MapPinTarget>,
    maxRadiusPx: Float,
): String? {
    var bestStopId: String? = null
    var bestDist = maxRadiusPx
    for (pin in pins) {
        val screenPt = map.projection.toScreenLocation(LatLng(pin.lat, pin.lng))
        val dist = hypot((screenPt.x - touchPoint.x).toDouble(), (screenPt.y - touchPoint.y).toDouble()).toFloat()
        if (dist <= bestDist) {
            bestDist = dist
            bestStopId = pin.stopId
        }
    }
    return bestStopId
}

private fun buildPointsFeatureCollectionJson(pins: List<MapPinTarget>): String {
    if (pins.isEmpty()) {
        return """{"type":"FeatureCollection","features":[]}"""
    }
    val sb = StringBuilder(pins.size * 72 + 48)
    sb.append("""{"type":"FeatureCollection","features":[""")
    pins.forEachIndexed { index, pin ->
        if (index > 0) sb.append(',')
        sb.append("""{"type":"Feature","geometry":{"type":"Point","coordinates":[""")
        sb.append(pin.lng)
        sb.append(',')
        sb.append(pin.lat)
        sb.append("""]},"properties":{"stopId":"""")
        sb.append(escapeJsonString(pin.stopId))
        sb.append(""""}""")
        sb.append('}')
    }
    sb.append("]}")
    return sb.toString()
}

private fun escapeJsonString(raw: String): String =
    raw.replace("\\", "\\\\").replace("\"", "\\\"")
