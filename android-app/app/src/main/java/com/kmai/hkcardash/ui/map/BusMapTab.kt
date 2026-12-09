package com.kmai.hkcardash.ui.map

import android.content.Context
import androidx.annotation.DrawableRes
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Place
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import com.kmai.hkcardash.R
import com.kmai.hkcardash.alerts.BusAlertRecord
import com.kmai.hkcardash.data.bus.BusOperator
import com.kmai.hkcardash.data.bus.OperatorBusArrival
import com.kmai.hkcardash.data.bus.OperatorBusDirectory
import com.kmai.hkcardash.data.bus.OperatorBusStop
import com.kmai.hkcardash.data.kmb.KmbRouteOption
import com.kmai.hkcardash.data.kmb.KmbRouteStop
import com.kmai.hkcardash.data.kmb.KmbSelection
import com.kmai.hkcardash.data.kmb.KmbStopInfo
import com.kmai.hkcardash.data.kmb.KmbStopRouteEta
import com.kmai.hkcardash.domain.HkGeo
import com.kmai.hkcardash.domain.NearbyKmbStop
import com.kmai.hkcardash.ui.theme.HkPalette
import com.kmai.hkcardash.ui.theme.YaugakDisplayFontFamily
import com.kmai.hkcardash.ui.today.BusMapUiState
import com.kmai.hkcardash.ui.today.MapCameraRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

private const val FILTER_PREFS = "hk_bus_map_filter"
private const val FILTER_KEY = "operator"
private const val FILTER_ALL = "ALL"
private const val OPERATOR_PIN_CAP = 140
private const val HKBUS_CRAWLING_URL = "https://github.com/hkbus/hk-bus-crawling"

private data class OperatorChip(val operator: BusOperator?, val label: String)

private data class OperatorIdentity(
    val background: Color,
    val accent: Color,
    val ink: Color,
    @DrawableRes val art: Int? = null,
)

private fun BusOperator.identity(): OperatorIdentity = when (this) {
    BusOperator.KMB -> OperatorIdentity(HkPalette.PaleSalmonCard, HkPalette.Vermilion, HkPalette.DarkInk)
    BusOperator.CTB -> OperatorIdentity(Color(0xFFFFF2CC), Color(0xFFD19603), Color(0xFF553700), R.drawable.bus_citybus)
    BusOperator.LWB -> OperatorIdentity(Color(0xFFFFE6D3), Color(0xFFD85A00), Color(0xFF752900), R.drawable.bus_longwin)
    BusOperator.NLB -> OperatorIdentity(Color(0xFFDDF5F6), Color(0xFF007783), Color(0xFF00444B), R.drawable.bus_lantao)
    BusOperator.MTR_BUS -> OperatorIdentity(Color(0xFFF4E5F0), Color(0xFFA33D6F), Color(0xFF622345), R.drawable.bus_mtrbus)
    BusOperator.GMB -> OperatorIdentity(Color(0xFFDFF4E4), Color(0xFF198348), Color(0xFF125736), R.drawable.bus_minibus)
}

private val OPERATOR_CHIPS = listOf(
    OperatorChip(null, "全部"),
    OperatorChip(BusOperator.KMB, "九巴"),
    OperatorChip(BusOperator.CTB, "城巴"),
    OperatorChip(BusOperator.LWB, "龍運"),
    OperatorChip(BusOperator.NLB, "嶼巴"),
    OperatorChip(BusOperator.MTR_BUS, "港鐵巴士"),
    OperatorChip(BusOperator.GMB, "專線小巴"),
)

@Composable
fun BusMapTab(
    mapState: BusMapUiState,
    persistedSelection: KmbSelection?,
    alertsByTargetKey: Map<String, BusAlertRecord>,
    nowEpochMillis: Long,
    onSearchQueryChange: (String) -> Unit,
    onRetryDirectory: () -> Unit,
    onCameraIdle: (lat: Double, lng: Double) -> Unit,
    onJumpToPreset: (lat: Double, lng: Double, zoom: Double) -> Unit,
    onSelectStopId: (String) -> Unit,
    onRefreshStopEta: () -> Unit,
    onClearSelectedStop: () -> Unit,
    onInspectRoute: (routeCode: String, bound: String?, serviceType: String?) -> Unit,
    onSelectRouteDirection: (KmbRouteOption) -> Unit,
    onClearInspectedRoute: () -> Unit,
    onPinStopRouteToToday: (KmbStopRouteEta, KmbStopInfo) -> Unit,
    onPinRouteStopToToday: (KmbRouteOption, KmbRouteStop) -> Unit,
    onOpenStopRouteAlert: (KmbStopRouteEta, KmbStopInfo) -> Unit,
    onOpenRouteStopAlert: (KmbRouteOption, KmbRouteStop) -> Unit,
    onGoToTodayTab: () -> Unit,
    consumeKmbFocus: (Long) -> Boolean,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences(FILTER_PREFS, Context.MODE_PRIVATE) }
    var filterKey by remember {
        mutableStateOf(prefs.getString(FILTER_KEY, BusOperator.KMB.name) ?: BusOperator.KMB.name)
    }
    var lwbOnlyStopIds by remember { mutableStateOf(emptySet<String>()) }
    val selectedOperator = enumValues<BusOperator>().firstOrNull { it.name == filterKey }

    LaunchedEffect(mapState.kmbExternalFocusRevision) {
        if (consumeKmbFocus(mapState.kmbExternalFocusRevision)) {
            filterKey = BusOperator.KMB.name
        }
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(HkPalette.OffWhiteCanvas)
            .statusBarsPadding(),
    ) {
        OperatorChipRow(
            selectedKey = filterKey,
            onSelect = { next ->
                filterKey = next
                prefs.edit().putString(FILTER_KEY, next).apply()
            },
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 6.dp),
        )
        if (selectedOperator == BusOperator.KMB) {
            BusMapScreen(
                mapState = mapState,
                persistedSelection = persistedSelection,
                alertsByTargetKey = alertsByTargetKey,
                nowEpochMillis = nowEpochMillis,
                onSearchQueryChange = onSearchQueryChange,
                onRetryDirectory = onRetryDirectory,
                onCameraIdle = onCameraIdle,
                onJumpToPreset = onJumpToPreset,
                onSelectStopId = onSelectStopId,
                onRefreshStopEta = onRefreshStopEta,
                onClearSelectedStop = onClearSelectedStop,
                onInspectRoute = onInspectRoute,
                onSelectRouteDirection = onSelectRouteDirection,
                onClearInspectedRoute = onClearInspectedRoute,
                onPinStopRouteToToday = onPinStopRouteToToday,
                onPinRouteStopToToday = onPinRouteStopToToday,
                onOpenStopRouteAlert = onOpenStopRouteAlert,
                onOpenRouteStopAlert = onOpenRouteStopAlert,
                onGoToTodayTab = onGoToTodayTab,
                lwbOnlyStopIds = lwbOnlyStopIds,
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f),
            )
        } else {
            key(selectedOperator) {
                OperatorBusMapPanel(
                    directoryOperator = selectedOperator,
                    nowEpochMillis = nowEpochMillis,
                    onDirectoryStops = { stops -> lwbOnlyStopIds = findLongWinOnlyStopIds(stops) },
                    modifier = Modifier.fillMaxWidth().weight(1f),
                )
            }
        }
    }

    LaunchedEffect(selectedOperator) {
        if (selectedOperator != BusOperator.KMB || lwbOnlyStopIds.isNotEmpty()) return@LaunchedEffect
        try {
            val stops = OperatorBusDirectory(context.applicationContext).load(force = false)
            lwbOnlyStopIds = findLongWinOnlyStopIds(stops)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // Leave the independently loaded legacy KMB map available.
        }
    }
}

@Composable
private fun OperatorChipRow(
    selectedKey: String,
    onSelect: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier.horizontalScroll(rememberScrollState()).selectableGroup(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        OPERATOR_CHIPS.forEach { chip ->
            val key = chip.operator?.name ?: FILTER_ALL
            val isSelected = key == selectedKey
            val identity = chip.operator?.identity()
            Surface(
                shape = RoundedCornerShape(999.dp),
                color = if (isSelected) identity?.background ?: HkPalette.DarkInk else HkPalette.CardCream,
                border = BorderStroke(1.4.dp, identity?.accent ?: HkPalette.DarkInk),
                modifier = Modifier.selectable(selected = isSelected, role = Role.Tab, onClick = { onSelect(key) }),
            ) {
                Text(
                    text = chip.label,
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
                    fontFamily = YaugakDisplayFontFamily,
                    fontWeight = FontWeight.ExtraBold,
                    fontSize = 14.sp,
                    color = if (isSelected) identity?.ink ?: Color.White else HkPalette.DarkInk,
                )
            }
        }
    }
}

@Composable
private fun OperatorBusMapPanel(
    directoryOperator: BusOperator?,
    nowEpochMillis: Long,
    onDirectoryStops: (List<OperatorBusStop>) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val directory = remember { OperatorBusDirectory(context.applicationContext) }
    var allStops by remember { mutableStateOf<List<OperatorBusStop>>(emptyList()) }
    var directoryError by remember { mutableStateOf<String?>(null) }
    var directoryLoading by remember { mutableStateOf(true) }
    var directoryAttempt by remember { mutableIntStateOf(0) }
    var query by remember { mutableStateOf("") }
    var centerLat by remember { mutableStateOf(HkGeo.DEFAULT_HK_CENTER.lat) }
    var centerLng by remember { mutableStateOf(HkGeo.DEFAULT_HK_CENTER.lng) }
    var cameraRequest by remember { mutableStateOf<MapCameraRequest?>(null) }
    var selected by remember { mutableStateOf<OperatorBusStop?>(null) }
    var arrivals by remember { mutableStateOf<List<OperatorBusArrival>>(emptyList()) }
    var etaLoading by remember { mutableStateOf(false) }
    var etaError by remember { mutableStateOf<String?>(null) }
    var etaAttempt by remember { mutableIntStateOf(0) }
    val etaTicket = remember { intArrayOf(0) }

    val showAll = directoryOperator == null

    LaunchedEffect(directoryAttempt) {
        directoryLoading = true
        directoryError = null
        try {
            val loaded = directory.load(force = directoryAttempt > 0)
            allStops = loaded
            onDirectoryStops(loaded)
            directoryError = null
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            directoryError = error.message?.takeIf { it.isNotBlank() } ?: "車站目錄載入失敗"
        } finally {
            directoryLoading = false
        }
    }

    val filteredStops = remember(allStops, directoryOperator, showAll) {
        if (showAll || directoryOperator == null) allStops else allStops.filter { it.op == directoryOperator }
    }

    LaunchedEffect(selected?.id, directoryOperator, etaAttempt, lifecycle) {
        val stop = selected
        if (stop == null || (directoryOperator != null && stop.op != directoryOperator)) {
            arrivals = emptyList()
            etaError = null
            etaLoading = false
            if (stop != null && directoryOperator != null && stop.op != directoryOperator) {
                selected = null
            }
            return@LaunchedEffect
        }
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            val ticket = ++etaTicket[0]
            etaLoading = true
            etaError = null
            while (ticket == etaTicket[0] && selected?.id == stop.id) {
                try {
                    val rows = directory.fetchArrivals(stop)
                    if (ticket != etaTicket[0] || selected?.id != stop.id) break
                    arrivals = rows
                    etaError = null
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    if (ticket != etaTicket[0] || selected?.id != stop.id) break
                    arrivals = emptyList()
                    etaError = "到站時間載入失敗"
                }
                etaLoading = false
                delay(30_000)
            }
        }
    }

    val queryTrimmed = query.trim()
    val visibleStops = remember(filteredStops, queryTrimmed, centerLat, centerLng) {
        val matched = if (queryTrimmed.isEmpty()) {
            filteredStops
        } else {
            filteredStops.filter { stop -> stop.matchesQuery(queryTrimmed) }
        }
        val asKmb = matched.map { it.toMapStop() }
        if (queryTrimmed.isEmpty()) {
            HkGeo.findNearbyStops(
                allStops = asKmb,
                centerLat = centerLat,
                centerLng = centerLng,
                maxCount = OPERATOR_PIN_CAP,
            )
        } else {
            asKmb.map { stop ->
                val lat = stop.lat
                val lng = stop.lng
                val distance = if (lat != null && lng != null) {
                    HkGeo.haversineMeters(centerLat, centerLng, lat, lng)
                } else {
                    Double.MAX_VALUE
                }
                NearbyKmbStop(stop = stop, distanceMeters = distance)
            }.sortedBy { it.distanceMeters }.take(OPERATOR_PIN_CAP)
        }
    }
    val stopsByMapId = remember(filteredStops) {
        filteredStops.associateBy { it.mapPinId() }
    }
    val selectedMapStop = selected?.toMapStop()

    BoxWithConstraints(modifier = modifier.fillMaxSize()) {
        val isSplitPane = (maxWidth >= 720.dp && maxWidth > maxHeight) || maxWidth >= 840.dp
        if (isSplitPane) {
            Row(Modifier.fillMaxSize()) {
                OperatorMapCanvas(
                    nearbyStops = visibleStops,
                    selectedStop = selectedMapStop,
                    cameraRequest = cameraRequest,
                    query = query,
                    directoryLoading = directoryLoading,
                    onQueryChange = { query = it },
                    onCameraIdle = { lat, lng ->
                        centerLat = lat
                        centerLng = lng
                    },
                    onSelectMapId = { mapId ->
                        if (selected?.mapPinId() != mapId) {
                            selected = stopsByMapId[mapId]
                            arrivals = emptyList()
                            etaError = null
                        }
                    },
                    modifier = Modifier.weight(1.22f).fillMaxHeight(),
                )
                Box(
                    Modifier
                        .width(1.5.dp)
                        .fillMaxHeight()
                        .background(HkPalette.DarkInk.copy(alpha = 0.2f)),
                )
                OperatorBoard(
                    query = queryTrimmed,
                    visibleStops = visibleStops,
                    selected = selected,
                    arrivals = arrivals,
                    etaLoading = etaLoading,
                    etaError = etaError,
                    directoryLoading = directoryLoading,
                    directoryError = directoryError,
                    nowEpochMillis = nowEpochMillis,
                    stopsByMapId = stopsByMapId,
                    operator = directoryOperator,
                    onSelect = { stop ->
                        selected = stop
                        arrivals = emptyList()
                        etaError = null
                        cameraRequest = MapCameraRequest(
                            lat = stop.latitude,
                            lng = stop.longitude,
                            zoom = 16.4,
                            requestId = System.currentTimeMillis(),
                        )
                    },
                    onClear = { selected = null },
                    onRefresh = { etaAttempt += 1 },
                    onRetryDirectory = { directoryAttempt += 1 },
                    modifier = Modifier.weight(1f).fillMaxHeight(),
                )
            }
        } else {
            Column(Modifier.fillMaxSize()) {
                OperatorMapCanvas(
                    nearbyStops = visibleStops,
                    selectedStop = selectedMapStop,
                    cameraRequest = cameraRequest,
                    query = query,
                    directoryLoading = directoryLoading,
                    onQueryChange = { query = it },
                    onCameraIdle = { lat, lng ->
                        centerLat = lat
                        centerLng = lng
                    },
                    onSelectMapId = { mapId ->
                        if (selected?.mapPinId() != mapId) {
                            selected = stopsByMapId[mapId]
                            arrivals = emptyList()
                            etaError = null
                        }
                    },
                    modifier = Modifier.fillMaxWidth().weight(0.46f),
                )
                HorizontalDivider(thickness = 1.5.dp, color = HkPalette.DarkInk)
                OperatorBoard(
                    query = queryTrimmed,
                    visibleStops = visibleStops,
                    selected = selected,
                    arrivals = arrivals,
                    etaLoading = etaLoading,
                    etaError = etaError,
                    directoryLoading = directoryLoading,
                    directoryError = directoryError,
                    nowEpochMillis = nowEpochMillis,
                    stopsByMapId = stopsByMapId,
                    operator = directoryOperator,
                    onSelect = { stop ->
                        selected = stop
                        arrivals = emptyList()
                        etaError = null
                        cameraRequest = MapCameraRequest(
                            lat = stop.latitude,
                            lng = stop.longitude,
                            zoom = 16.4,
                            requestId = System.currentTimeMillis(),
                        )
                    },
                    onClear = { selected = null },
                    onRefresh = { etaAttempt += 1 },
                    onRetryDirectory = { directoryAttempt += 1 },
                    modifier = Modifier.fillMaxWidth().weight(0.54f),
                )
            }
        }
    }
}

@Composable
private fun OperatorMapCanvas(
    nearbyStops: List<NearbyKmbStop>,
    selectedStop: KmbStopInfo?,
    cameraRequest: MapCameraRequest?,
    query: String,
    directoryLoading: Boolean,
    onQueryChange: (String) -> Unit,
    onCameraIdle: (Double, Double) -> Unit,
    onSelectMapId: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    Box(modifier) {
        LandsdBusMapView(
            nearbyStops = nearbyStops,
            routeStops = emptyList(),
            selectedStop = selectedStop,
            cameraRequest = cameraRequest,
            onCameraIdle = onCameraIdle,
            onSelectStopId = onSelectMapId,
            modifier = Modifier.fillMaxSize(),
        )
        Column(
            modifier = Modifier
                .align(Alignment.TopCenter)
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 8.dp),
        ) {
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = HkPalette.CardCream.copy(alpha = 0.96f),
                border = BorderStroke(1.2.dp, HkPalette.DarkInk),
                shadowElevation = 3.dp,
                modifier = Modifier.fillMaxWidth(),
            ) {
                OutlinedTextField(
                    value = query,
                    onValueChange = onQueryChange,
                    modifier = Modifier.fillMaxWidth(),
                    singleLine = true,
                    placeholder = {
                        Text(
                            text = "搜尋站名或路線（中／英）",
                            fontSize = 13.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    },
                    leadingIcon = {
                        Icon(Icons.Default.Search, contentDescription = "搜尋", tint = HkPalette.TrafficBlue)
                    },
                    trailingIcon = {
                        if (query.isNotEmpty()) {
                            IconButton(onClick = { onQueryChange("") }) {
                                Icon(Icons.Default.Close, contentDescription = "清除搜尋", tint = HkPalette.MutedInk)
                            }
                        }
                    },
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedContainerColor = Color.Transparent,
                        unfocusedContainerColor = Color.Transparent,
                        focusedBorderColor = Color.Transparent,
                        unfocusedBorderColor = Color.Transparent,
                    ),
                )
            }
        }
        Surface(
            shape = RoundedCornerShape(8.dp),
            color = HkPalette.CardCream.copy(alpha = 0.92f),
            border = BorderStroke(0.8.dp, HkPalette.DarkInk.copy(alpha = 0.25f)),
            modifier = Modifier.align(Alignment.BottomStart).padding(8.dp),
        ) {
            Text(
                text = "地圖資料 © 香港特別行政區政府地政總署",
                modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                fontSize = 10.sp,
                fontWeight = FontWeight.Medium,
                color = HkPalette.DarkInk,
            )
        }
        if (directoryLoading) {
            Surface(
                shape = RoundedCornerShape(999.dp),
                color = HkPalette.DarkInk.copy(alpha = 0.88f),
                modifier = Modifier.align(Alignment.BottomEnd).padding(8.dp),
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    CircularProgressIndicator(modifier = Modifier.size(12.dp), strokeWidth = 1.8.dp, color = Color.White)
                    Text("載入車站…", color = Color.White, fontSize = 10.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

@Composable
private fun OperatorBoard(
    query: String,
    visibleStops: List<NearbyKmbStop>,
    selected: OperatorBusStop?,
    arrivals: List<OperatorBusArrival>,
    etaLoading: Boolean,
    etaError: String?,
    directoryLoading: Boolean,
    directoryError: String?,
    nowEpochMillis: Long,
    stopsByMapId: Map<String, OperatorBusStop>,
    operator: BusOperator?,
    onSelect: (OperatorBusStop) -> Unit,
    onClear: () -> Unit,
    onRefresh: () -> Unit,
    onRetryDirectory: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val shownArrivals = arrivals.filter { it.route.isNotBlank() }

    LazyColumn(
        modifier = modifier.background(HkPalette.OffWhiteCanvas),
        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (directoryError != null) {
            item(key = "op_dir_error") {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = HkPalette.StaleAmberTint,
                    border = BorderStroke(1.dp, HkPalette.StaleAmber.copy(alpha = 0.45f)),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(directoryError, modifier = Modifier.weight(1f), fontSize = 12.sp, color = HkPalette.DarkInk)
                        Spacer(Modifier.width(8.dp))
                        Button(
                            onClick = onRetryDirectory,
                            colors = ButtonDefaults.buttonColors(containerColor = HkPalette.TrafficBlue),
                            shape = RoundedCornerShape(10.dp),
                        ) { Text("重試", fontSize = 12.sp) }
                    }
                }
            }
        }

        val currentStop = selected
        if (currentStop != null) {
            val identity = currentStop.op.identity()
            item(key = "op_selected") {
                Surface(
                    shape = RoundedCornerShape(18.dp),
                    color = identity.background,
                    border = BorderStroke(1.5.dp, identity.accent),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        Modifier.padding(start = 14.dp, end = 6.dp, top = 12.dp, bottom = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (identity.art != null) {
                            OperatorArt(identity.art, identity, Modifier.size(46.dp))
                        } else {
                            Icon(Icons.Default.Place, contentDescription = null, tint = identity.accent)
                        }
                        Spacer(Modifier.width(8.dp))
                        Column(Modifier.weight(1f)) {
                            Text(
                                currentStop.nameZh.ifBlank { currentStop.nameEn },
                                fontFamily = YaugakDisplayFontFamily,
                                fontWeight = FontWeight.ExtraBold,
                                fontSize = 17.sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                color = identity.ink,
                            )
                            Text(
                                listOf(operatorChipLabel(currentStop.op), currentStop.nameEn).filter { it.isNotBlank() }
                                    .joinToString(" · "),
                                fontSize = 11.sp,
                                color = identity.ink,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        IconButton(onClick = onRefresh, enabled = !etaLoading) {
                            if (etaLoading) {
                                CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp, color = HkPalette.DarkInk)
                            } else {
                                Icon(Icons.Default.Refresh, contentDescription = "更新到站時間", tint = HkPalette.DarkInk)
                            }
                        }
                        IconButton(onClick = onClear) {
                            Icon(Icons.Default.Close, contentDescription = "關閉車站", tint = HkPalette.DarkInk)
                        }
                    }
                }
            }
            when {
                etaError != null -> item(key = "op_eta_error") {
                    Surface(shape = RoundedCornerShape(12.dp), color = HkPalette.StaleAmberTint, modifier = Modifier.fillMaxWidth()) {
                        Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text(etaError, modifier = Modifier.weight(1f), fontSize = 12.sp, color = HkPalette.DarkInk)
                            TextButton(onClick = onRefresh) {
                                Text("重試", color = HkPalette.TrafficBlue)
                            }
                        }
                    }
                }
                etaLoading && shownArrivals.isEmpty() -> item(key = "op_eta_loading") {
                    Row(Modifier.fillMaxWidth().padding(vertical = 18.dp), horizontalArrangement = Arrangement.Center) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp, color = HkPalette.TrafficBlue)
                        Spacer(Modifier.width(8.dp))
                        Text("正在查詢到站時間…", fontSize = 13.sp, color = HkPalette.MutedInk)
                    }
                }
                shownArrivals.isEmpty() -> item(key = "op_eta_empty") {
                    Text(
                        "此站暫時沒有到站資料。",
                        modifier = Modifier.padding(8.dp),
                        fontSize = 13.sp,
                        color = HkPalette.MutedInk,
                    )
                }
                else -> items(shownArrivals, key = { "arr_${currentStop.id}_${it.id}" }) { row ->
                    OperatorArrivalCard(row = row, operator = currentStop.op, nowEpochMillis = nowEpochMillis)
                }
            }
        } else {
            item(key = "op_nearby_h") {
                Text(
                    text = if (query.isEmpty()) {
                        "附近車站（最多 $OPERATOR_PIN_CAP）"
                    } else {
                        "符合車站（${visibleStops.size}）"
                    },
                    fontFamily = YaugakDisplayFontFamily,
                    fontWeight = FontWeight.ExtraBold,
                    fontSize = 13.sp,
                    color = HkPalette.DarkInk,
                )
            }
            if (directoryLoading && visibleStops.isEmpty()) {
                item(key = "op_loading") {
                    Text("正在載入車站目錄…", fontSize = 13.sp, color = HkPalette.MutedInk, modifier = Modifier.padding(8.dp))
                }
            } else if (visibleStops.isEmpty() && directoryError == null) {
                item(key = "op_empty") {
                    Text(
                        if (query.isEmpty()) "拖動地圖瀏覽附近車站。" else "找不到符合「$query」的車站。",
                        fontSize = 13.sp,
                        color = HkPalette.MutedInk,
                        modifier = Modifier.padding(8.dp),
                    )
                }
            } else {
                items(visibleStops.take(40), key = { "vis_${it.stop.stopId}" }) { near ->
                    val stop = near.stop
                    Surface(
                        shape = RoundedCornerShape(14.dp),
                        color = HkPalette.CardCream,
                        border = BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.22f)),
                        modifier = Modifier.fillMaxWidth().clickable {
                            stopsByMapId[stop.stopId]?.let(onSelect)
                        },
                    ) {
                        Row(Modifier.padding(horizontal = 12.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                            val badgeOp = operatorFromMapId(stop.stopId) ?: operator ?: BusOperator.CTB
                            Text(
                                operatorChipLabel(badgeOp),
                                fontSize = 11.sp,
                                fontWeight = FontWeight.Bold,
                                color = badgeOp.identity().ink,
                                modifier = Modifier
                                    .background(badgeOp.identity().background, RoundedCornerShape(8.dp))
                                    .padding(horizontal = 6.dp, vertical = 2.dp),
                            )
                            Spacer(Modifier.width(8.dp))
                            Column(Modifier.weight(1f)) {
                                Text(stop.nameTc, fontWeight = FontWeight.Bold, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                if (stop.nameEn.isNotBlank()) {
                                    Text(stop.nameEn, fontSize = 11.sp, color = HkPalette.MutedInk, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                }
                            }
                            if (near.distanceMeters.isFinite()) {
                                Text(HkGeo.formatDistanceTc(near.distanceMeters), fontSize = 11.sp, color = HkPalette.TrafficBlueDeep)
                            }
                        }
                    }
                }
            }
        }

        item(key = "op_credit") {
            val uriHandler = LocalUriHandler.current
            Column(Modifier.padding(top = 6.dp, bottom = 12.dp)) {
                Text(
                    text = "車站目錄參考 HK Bus Crawling",
                    fontSize = 11.sp,
                    color = HkPalette.TrafficBlue,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.clickable { uriHandler.openUri(HKBUS_CRAWLING_URL) },
                )
                Text(
                    text = "到站時間來源：運輸署／營辦商",
                    fontSize = 11.sp,
                    color = HkPalette.MutedInk,
                )
            }
        }
    }
}

@Composable
private fun OperatorArrivalCard(row: OperatorBusArrival, operator: BusOperator, nowEpochMillis: Long) {
    val identity = operator.identity()
    val times = countdownLabels(row.eta, nowEpochMillis)
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = identity.background,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            identity.art?.let { OperatorArt(it, identity, Modifier.size(64.dp)) }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        row.route,
                        modifier = Modifier.weight(1f),
                        color = identity.ink,
                        fontFamily = YaugakDisplayFontFamily,
                        fontWeight = FontWeight.Black,
                        fontSize = 22.sp,
                    )
                    Text(
                        text = times.firstOrNull() ?: "未有時間",
                        color = identity.ink,
                        fontFamily = YaugakDisplayFontFamily,
                        fontWeight = FontWeight.Black,
                        fontSize = 18.sp,
                    )
                }
                Text(
                    row.destination.ifBlank { "目的地未提供" },
                    fontWeight = FontWeight.Bold,
                    fontSize = 15.sp,
                    color = identity.ink,
                )
                Text(
                    operatorChipLabel(operator),
                    color = identity.ink,
                    fontSize = 12.sp,
                )
                if (times.size > 1) {
                    Text(times.drop(1).joinToString("  ·  "), color = identity.ink, fontSize = 14.sp)
                }
                row.remark?.takeIf { it.isNotBlank() }?.let { remark ->
                    Text(remark, fontSize = 12.sp, color = identity.ink)
                }
            }
        }
    }
}

@Composable
private fun OperatorArt(@DrawableRes asset: Int, identity: OperatorIdentity, modifier: Modifier = Modifier) {
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = HkPalette.CardCream,
        border = BorderStroke(1.2.dp, identity.accent),
        modifier = modifier,
    ) {
        Image(painterResource(asset), contentDescription = null, modifier = Modifier.padding(5.dp))
    }
}

private fun countdownLabels(epochs: List<Long>, nowEpochMillis: Long): List<String> {
    return epochs.filter { it >= nowEpochMillis - 30_000 }.take(3).map { epoch ->
        val minutes = (epoch - nowEpochMillis) / 60_000
        when {
            minutes <= 0 -> "即將"
            minutes >= 60 -> "${minutes / 60}小時${minutes % 60}分"
            else -> "${minutes}分鐘"
        }
    }
}

private fun OperatorBusStop.matchesQuery(query: String): Boolean {
    if (nameZh.contains(query, ignoreCase = true) || nameEn.contains(query, ignoreCase = true)) return true
    return visits.any { visit ->
        visit.route.contains(query, ignoreCase = true) ||
            visit.destination.contains(query, ignoreCase = true) ||
            visit.route.equals(query, ignoreCase = true)
    }
}

private fun OperatorBusStop.mapPinId(): String = "ext:${op.name}:$providerId"

private fun OperatorBusStop.toMapStop(): KmbStopInfo = KmbStopInfo(
    stopId = mapPinId(),
    nameTc = nameZh.ifBlank { nameEn },
    nameEn = nameEn,
    lat = latitude,
    lng = longitude,
)

private fun operatorFromMapId(mapId: String): BusOperator? {
    val name = mapId.removePrefix("ext:").substringBefore(':')
    return enumValues<BusOperator>().firstOrNull { it.name == name }
}

private fun operatorChipLabel(op: BusOperator): String = when (op) {
    BusOperator.KMB -> "九巴"
    BusOperator.CTB -> "城巴"
    BusOperator.LWB -> "龍運"
    BusOperator.NLB -> "嶼巴"
    BusOperator.MTR_BUS -> "港鐵巴士"
    BusOperator.GMB -> "專線小巴"
}

private fun findLongWinOnlyStopIds(stops: List<OperatorBusStop>): Set<String> {
    val kmb = stops.filter { it.op == BusOperator.KMB }.mapTo(mutableSetOf()) { it.providerId }
    val longWin = stops.filter { it.op == BusOperator.LWB }.mapTo(mutableSetOf()) { it.providerId }
    return longWin - kmb
}
