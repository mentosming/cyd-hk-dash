package com.kmai.hkcardash.ui.map

import androidx.compose.foundation.BorderStroke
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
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
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.kmai.hkcardash.alerts.BusAlertRecord
import com.kmai.hkcardash.data.bus.BusOperator
import com.kmai.hkcardash.data.kmb.KmbRouteOption
import com.kmai.hkcardash.data.kmb.KmbRouteStop
import com.kmai.hkcardash.data.kmb.KmbSelection
import com.kmai.hkcardash.data.kmb.KmbStopInfo
import com.kmai.hkcardash.data.kmb.KmbStopRouteEta
import com.kmai.hkcardash.domain.EtaEvaluator
import com.kmai.hkcardash.domain.EtaStatus
import com.kmai.hkcardash.domain.EvaluatedEta
import com.kmai.hkcardash.domain.HkGeo
import com.kmai.hkcardash.domain.HkTimeFormat
import com.kmai.hkcardash.ui.alerts.BusAlertBellChip
import com.kmai.hkcardash.ui.alerts.BusAlertBellIconButton
import com.kmai.hkcardash.ui.theme.HkPalette
import com.kmai.hkcardash.ui.theme.YaugakDisplayFontFamily
import com.kmai.hkcardash.ui.today.BusMapUiState
import com.kmai.hkcardash.ui.today.mapRouteRemarkText
import com.kmai.hkcardash.ui.today.mapSecondaryArrivalsText
import com.kmai.hkcardash.ui.today.matchingStopEtaSnapshot

private val MAP_QUICK_ROUTES = listOf("1A", "6", "968", "270A", "296D", "74X")

@Composable
fun BusMapScreen(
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
    lwbOnlyStopIds: Set<String> = emptySet(),
    modifier: Modifier = Modifier,
) {
    BoxWithConstraints(
        modifier = modifier
            .fillMaxSize()
            .background(HkPalette.OffWhiteCanvas),
    ) {
        val isSplitPane = (maxWidth >= 720.dp && maxWidth > maxHeight) || maxWidth >= 840.dp

        if (isSplitPane) {
            Row(modifier = Modifier.fillMaxSize()) {
                BusMapCanvasPane(
                    mapState = mapState,
                    lwbOnlyStopIds = lwbOnlyStopIds,
                    onSearchQueryChange = onSearchQueryChange,
                    onCameraIdle = onCameraIdle,
                    onJumpToPreset = onJumpToPreset,
                    onSelectStopId = onSelectStopId,
                    modifier = Modifier
                        .weight(1.22f)
                        .fillMaxHeight(),
                )
                Box(
                    modifier = Modifier
                        .width(1.5.dp)
                        .fillMaxHeight()
                        .background(HkPalette.DarkInk.copy(alpha = 0.2f)),
                )
                BusMapBoardPane(
                    mapState = mapState,
                    persistedSelection = persistedSelection,
                    alertsByTargetKey = alertsByTargetKey,
                    nowEpochMillis = nowEpochMillis,
                    onRetryDirectory = onRetryDirectory,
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
                        .weight(1f)
                        .fillMaxHeight()
                        .statusBarsPadding(),
                )
            }
        } else {
            Column(modifier = Modifier.fillMaxSize()) {
                BusMapCanvasPane(
                    mapState = mapState,
                    lwbOnlyStopIds = lwbOnlyStopIds,
                    onSearchQueryChange = onSearchQueryChange,
                    onCameraIdle = onCameraIdle,
                    onJumpToPreset = onJumpToPreset,
                    onSelectStopId = onSelectStopId,
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(0.46f),
                )
                HorizontalDivider(
                    thickness = 1.5.dp,
                    color = HkPalette.DarkInk,
                )
                BusMapBoardPane(
                    mapState = mapState,
                    persistedSelection = persistedSelection,
                    alertsByTargetKey = alertsByTargetKey,
                    nowEpochMillis = nowEpochMillis,
                    onRetryDirectory = onRetryDirectory,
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
                        .weight(0.54f),
                )
            }
        }
    }
}

@Composable
private fun BusMapCanvasPane(
    mapState: BusMapUiState,
    lwbOnlyStopIds: Set<String>,
    onSearchQueryChange: (String) -> Unit,
    onCameraIdle: (lat: Double, lng: Double) -> Unit,
    onJumpToPreset: (lat: Double, lng: Double, zoom: Double) -> Unit,
    onSelectStopId: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    Box(modifier = modifier) {
        LandsdBusMapView(
            nearbyStops = mapState.nearbyStops.filter { near ->
                keepLegacyKmbStop(near.stop, mapState, lwbOnlyStopIds)
            },
            routeStops = mapState.routeStops,
            selectedStop = mapState.selectedStop,
            cameraRequest = mapState.cameraRequest,
            onCameraIdle = onCameraIdle,
            onSelectStopId = onSelectStopId,
            modifier = Modifier.fillMaxSize(),
        )

        // Top floating search bar + district presets (safe status-bar inset)
        Column(
            modifier = Modifier
                .align(Alignment.TopCenter)
                .fillMaxWidth()
                .statusBarsPadding()
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = HkPalette.CardCream.copy(alpha = 0.96f),
                border = BorderStroke(1.2.dp, HkPalette.DarkInk),
                shadowElevation = 3.dp,
                modifier = Modifier.fillMaxWidth(),
            ) {
                OutlinedTextField(
                    value = mapState.searchQuery,
                    onValueChange = onSearchQueryChange,
                    modifier = Modifier.fillMaxWidth(),
                    singleLine = true,
                    placeholder = {
                        Text(
                            text = "搜尋九巴路線或車站（例：1A、旺角）",
                            fontSize = 13.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    },
                    leadingIcon = {
                        Icon(
                            imageVector = Icons.Default.Search,
                            contentDescription = "搜尋",
                            tint = HkPalette.TrafficBlue,
                        )
                    },
                    trailingIcon = {
                        if (mapState.searchQuery.isNotEmpty()) {
                            IconButton(onClick = { onSearchQueryChange("") }) {
                                Icon(
                                    imageVector = Icons.Default.Close,
                                    contentDescription = "清除搜尋",
                                    tint = HkPalette.MutedInk,
                                )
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

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                HkGeo.DISTRICT_PRESETS.forEach { preset ->
                    Surface(
                        shape = RoundedCornerShape(999.dp),
                        color = HkPalette.CardCream.copy(alpha = 0.94f),
                        border = BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.35f)),
                        modifier = Modifier.clickable {
                            onJumpToPreset(preset.center.lat, preset.center.lng, preset.zoom)
                        },
                    ) {
                        Text(
                            text = preset.labelTc,
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                            color = HkPalette.DarkInk,
                        )
                    }
                }
            }
        }

        // LandsD official attribution pill (required by CSDI/LandsD raster terms)
        Surface(
            shape = RoundedCornerShape(8.dp),
            color = HkPalette.CardCream.copy(alpha = 0.92f),
            border = BorderStroke(0.8.dp, HkPalette.DarkInk.copy(alpha = 0.25f)),
            modifier = Modifier
                .align(Alignment.BottomStart)
                .padding(8.dp),
        ) {
            Text(
                text = "地圖資料 © 香港特別行政區政府地政總署",
                modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                fontSize = 10.sp,
                color = HkPalette.DarkInk,
                fontWeight = FontWeight.Medium,
            )
        }

        if (mapState.isLoadingDirectory) {
            Surface(
                shape = RoundedCornerShape(999.dp),
                color = HkPalette.DarkInk.copy(alpha = 0.88f),
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(8.dp),
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(12.dp),
                        strokeWidth = 1.8.dp,
                        color = Color.White,
                    )
                    Text(
                        text = "載入車站座標…",
                        color = Color.White,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
        }
    }
}

@Composable
private fun BusMapBoardPane(
    mapState: BusMapUiState,
    persistedSelection: KmbSelection?,
    alertsByTargetKey: Map<String, BusAlertRecord>,
    nowEpochMillis: Long,
    onRetryDirectory: () -> Unit,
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
    lwbOnlyStopIds: Set<String>,
    modifier: Modifier = Modifier,
) {
    LazyColumn(
        modifier = modifier.background(HkPalette.OffWhiteCanvas),
        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (mapState.pinnedFeedbackMessage != null) {
            item(key = "pinned_feedback") {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = HkPalette.LiveJadeTint,
                    border = BorderStroke(1.dp, HkPalette.LiveJade.copy(alpha = 0.5f)),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(
                            imageVector = Icons.Default.Check,
                            contentDescription = null,
                            tint = HkPalette.LiveJade,
                            modifier = Modifier.size(18.dp),
                        )
                        Spacer(Modifier.width(8.dp))
                        Text(
                            text = mapState.pinnedFeedbackMessage,
                            modifier = Modifier.weight(1f),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Bold,
                            color = HkPalette.DarkInk,
                        )
                        Spacer(Modifier.width(8.dp))
                        Surface(
                            shape = RoundedCornerShape(8.dp),
                            color = HkPalette.LiveJade,
                            modifier = Modifier.clickable(onClick = onGoToTodayTab),
                        ) {
                            Text(
                                text = "睇今日",
                                color = Color.White,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.Bold,
                                modifier = Modifier.padding(horizontal = 9.dp, vertical = 5.dp),
                            )
                        }
                    }
                }
            }
        }

        if (mapState.directoryError != null) {
            item(key = "dir_error") {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = HkPalette.StaleAmberTint,
                    border = BorderStroke(1.dp, HkPalette.StaleAmber.copy(alpha = 0.45f)),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        modifier = Modifier.padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            text = mapState.directoryError,
                            modifier = Modifier.weight(1f),
                            fontSize = 12.sp,
                            color = HkPalette.DarkInk,
                        )
                        Spacer(Modifier.width(8.dp))
                        Button(
                            onClick = onRetryDirectory,
                            colors = ButtonDefaults.buttonColors(containerColor = HkPalette.TrafficBlue),
                            shape = RoundedCornerShape(10.dp),
                        ) {
                            Text("重試", fontSize = 12.sp)
                        }
                    }
                }
            }
        }

        when {
            mapState.searchQuery.isNotBlank() -> {
                val routes = mapState.matchingRoutes.filter {
                    keepLegacyKmbRoute(it.route, mapState.focusedTargetKey)
                }
                val stops = mapState.matchingStops.filter {
                    keepLegacyKmbStop(it.stop, mapState, lwbOnlyStopIds)
                }

                if (routes.isNotEmpty()) {
                    item(key = "search_routes_hdr") {
                        SectionHeading("符合路線（${routes.size}）")
                    }
                    items(routes, key = { "sr_${it.route}" }) { entry ->
                        Surface(
                            shape = RoundedCornerShape(14.dp),
                            color = HkPalette.CardCream,
                            border = BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.25f)),
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable { onInspectRoute(entry.route, null, null) },
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                RouteBadgePlate(route = entry.route)
                                Spacer(Modifier.width(10.dp))
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = "${entry.summaryOrigTc} ⇄ ${entry.summaryDestTc}",
                                        fontWeight = FontWeight.Bold,
                                        fontSize = 14.sp,
                                        color = HkPalette.DarkInk,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(
                                        text = "${entry.variantCount} 個方向／班次 · 點按睇沿線車站",
                                        fontSize = 11.sp,
                                        color = HkPalette.MutedInk,
                                    )
                                }
                            }
                        }
                    }
                }

                if (stops.isNotEmpty()) {
                    item(key = "search_stops_hdr") {
                        SectionHeading("符合車站（${stops.size} · 按精準站號區分方向）")
                    }
                    items(stops, key = { "ss_${it.stop.stopId}" }) { item ->
                        StopDirectoryRow(
                            stop = item.stop,
                            distanceMeters = item.distanceMeters.takeIf { it < Double.MAX_VALUE },
                            isSelected = mapState.selectedStop?.stopId == item.stop.stopId,
                            onClick = { onSelectStopId(item.stop.stopId) },
                        )
                    }
                }

                if (routes.isEmpty() && stops.isEmpty() && !mapState.isLoadingDirectory) {
                    item(key = "search_empty") {
                        EmptyBoardNotice("找不到符合「${mapState.searchQuery}」的九巴路線或車站。")
                    }
                }
            }

            mapState.selectedStop != null -> {
                val stop = mapState.selectedStop
                val matchingSnapshot = matchingStopEtaSnapshot(
                    selectedStop = stop,
                    snapshot = mapState.stopEtaSnapshot,
                )
                item(key = "selected_stop_header") {
                    SelectedStopHeaderCard(
                        stop = stop,
                        fetchedAtEpochMillis = matchingSnapshot?.fetchedAtEpochMillis,
                        nowEpochMillis = nowEpochMillis,
                        isLoading = mapState.isLoadingStopEta,
                        onRefresh = onRefreshStopEta,
                        onClose = onClearSelectedStop,
                    )
                }

                if (mapState.inspectedDirection != null) {
                    val dir = mapState.inspectedDirection
                    item(key = "active_route_context") {
                        Surface(
                            shape = RoundedCornerShape(12.dp),
                            color = HkPalette.TrafficBlueTint,
                            border = BorderStroke(1.dp, HkPalette.TrafficBlue.copy(alpha = 0.35f)),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    text = "沿線圖層：${dir.route} 往${dir.destTc}（${dir.directionLabelTc} · 班次 ${dir.serviceType}）",
                                    modifier = Modifier.weight(1f),
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = HkPalette.TrafficBlueDeep,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    text = "睇沿站",
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.ExtraBold,
                                    color = HkPalette.TrafficBlue,
                                    modifier = Modifier
                                        .clickable(onClick = onClearSelectedStop)
                                        .padding(horizontal = 6.dp, vertical = 2.dp),
                                )
                            }
                        }
                    }
                }

                if (mapState.stopEtaError != null) {
                    item(key = "stop_eta_error") {
                        Surface(
                            shape = RoundedCornerShape(12.dp),
                            color = HkPalette.StaleAmberTint,
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Row(
                                modifier = Modifier.padding(12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    text = mapState.stopEtaError,
                                    modifier = Modifier.weight(1f),
                                    fontSize = 12.sp,
                                    color = HkPalette.DarkInk,
                                )
                                Text(
                                    text = "重試",
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = HkPalette.TrafficBlue,
                                    modifier = Modifier
                                        .clickable(onClick = onRefreshStopEta)
                                        .padding(horizontal = 6.dp),
                                )
                            }
                        }
                    }
                }

                val routesAtStop = matchingSnapshot?.routes
                    ?.filter { it.stopId.trim() == stop.stopId.trim() }
                    ?.filter { keepLegacyKmbRoute(it.route, mapState.focusedTargetKey) }
                    .orEmpty()
                if (mapState.isLoadingStopEta && routesAtStop.isEmpty()) {
                    item(key = "stop_eta_loading") {
                        BoardLoadingRow("正在查詢此站全部路線實時到站…")
                    }
                } else if (routesAtStop.isEmpty()) {
                    if (mapState.stopEtaError == null) {
                        item(key = "stop_eta_empty") {
                            EmptyBoardNotice("此站暫時未有返回九巴實時班次（可能已過尾班車或未到頭班車）。")
                        }
                    }
                } else if (matchingSnapshot != null) {
                    items(routesAtStop, key = { "sre_${stop.stopId}_${it.key}" }) { stopRoute ->
                        val evaluated = EtaEvaluator.evaluateStopRoute(
                            stopRoute = stopRoute,
                            stopNameTc = stop.nameTc,
                            stopNameEn = stop.nameEn,
                            fetchedAtEpochMillis = matchingSnapshot.fetchedAtEpochMillis,
                            generatedAtEpochMillis = matchingSnapshot.generatedAtEpochMillis,
                            nowEpochMillis = nowEpochMillis,
                        )
                        val candidateKey = stopRoute.toSelection(stop.nameTc, stop.nameEn).selectionKey
                        val isPinnedToToday = persistedSelection?.selectionKey == candidateKey
                        val alertRecord = alertsByTargetKey[candidateKey]

                        StopRouteEtaCard(
                            stopRoute = stopRoute,
                            evaluated = evaluated,
                            isPinnedToToday = isPinnedToToday,
                            alertRecord = alertRecord,
                            nowEpochMillis = nowEpochMillis,
                            onInspectRoute = {
                                onInspectRoute(
                                    stopRoute.route,
                                    stopRoute.normalizedBound,
                                    stopRoute.serviceType,
                                )
                            },
                            onOpenAlert = { onOpenStopRouteAlert(stopRoute, stop) },
                            onPinToToday = { onPinStopRouteToToday(stopRoute, stop) },
                        )
                    }
                }
            }

            mapState.inspectedRouteCode != null -> {
                val routeCode = mapState.inspectedRouteCode
                val directions = mapState.directionsForInspectedRoute.filter {
                    keepLegacyKmbRoute(it.route, mapState.focusedTargetKey)
                }
                val activeDir = mapState.inspectedDirection

                item(key = "route_header") {
                    Surface(
                        shape = RoundedCornerShape(16.dp),
                        color = HkPalette.PaleSalmonCard,
                        border = BorderStroke(1.3.dp, HkPalette.DarkInk),
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Column(
                            modifier = Modifier.padding(12.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                RouteBadgePlate(route = routeCode)
                                Spacer(Modifier.width(10.dp))
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = activeDir?.let { "往 ${it.destTc}" } ?: "揀選行車方向",
                                        fontFamily = YaugakDisplayFontFamily,
                                        fontWeight = FontWeight.ExtraBold,
                                        fontSize = 16.sp,
                                        color = HkPalette.DarkInk,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(
                                        text = activeDir?.let {
                                            "由 ${it.origTc} 開出 · ${it.directionLabelTc} · 班次 ${it.serviceType}"
                                        } ?: "官方 /route-stop 沿線車站順序",
                                        fontSize = 11.sp,
                                        color = HkPalette.MutedInk,
                                    )
                                }
                                IconButton(onClick = onClearInspectedRoute) {
                                    Icon(
                                        imageVector = Icons.Default.Close,
                                        contentDescription = "返回附近車站",
                                        tint = HkPalette.DarkInk,
                                    )
                                }
                            }

                            if (directions.isNotEmpty()) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .horizontalScroll(rememberScrollState()),
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                ) {
                                    directions.forEach { opt ->
                                        val isCurrent = activeDir?.key == opt.key
                                        Surface(
                                            shape = RoundedCornerShape(10.dp),
                                            color = if (isCurrent) HkPalette.DarkInk else HkPalette.PaleSalmonChip,
                                            border = BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.4f)),
                                            modifier = Modifier.clickable { onSelectRouteDirection(opt) },
                                        ) {
                                            Text(
                                                text = "${opt.directionLabelTc} 往${opt.destTc} · 班次${opt.serviceType}",
                                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                                                fontSize = 11.sp,
                                                fontWeight = FontWeight.Bold,
                                                color = if (isCurrent) Color.White else HkPalette.DarkInk,
                                                maxLines = 1,
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                when {
                    mapState.isLoadingRouteStops -> {
                        item(key = "route_stops_loading") {
                            BoardLoadingRow("正在讀取此方向沿線車站…")
                        }
                    }
                    mapState.routeStopsError != null -> {
                        item(key = "route_stops_error") {
                            EmptyBoardNotice(mapState.routeStopsError)
                        }
                    }
                    mapState.routeStops.isEmpty() -> {
                        item(key = "route_stops_empty") {
                            EmptyBoardNotice("此方向暫無車站資料。")
                        }
                    }
                    else -> {
                        item(key = "route_stops_count") {
                            SectionHeading("沿線車站（共 ${mapState.routeStops.size} 站 · 點按地圖定位及睇全站班次）")
                        }
                        items(mapState.routeStops, key = { "rs_${it.seq}_${it.stopId}" }) { rStop ->
                            val isPinned = activeDir != null && persistedSelection?.selectionKey ==
                                "kmb:${activeDir.route.uppercase()}:${activeDir.normalizedBound}:${activeDir.serviceType}:${rStop.stopId}"
                            Surface(
                                shape = RoundedCornerShape(14.dp),
                                color = HkPalette.CardCream,
                                border = BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.22f)),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clickable { onSelectStopId(rStop.stopId) },
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Box(
                                        modifier = Modifier
                                            .size(26.dp)
                                            .background(HkPalette.Vermilion, CircleShape),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Text(
                                            text = rStop.seq.toString(),
                                            color = Color.White,
                                            fontSize = 11.sp,
                                            fontWeight = FontWeight.ExtraBold,
                                        )
                                    }
                                    Spacer(Modifier.width(10.dp))
                                    Column(modifier = Modifier.weight(1f)) {
                                        Text(
                                            text = rStop.nameTc,
                                            fontWeight = FontWeight.Bold,
                                            fontSize = 14.sp,
                                            color = HkPalette.DarkInk,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                        Text(
                                            text = "站號 ${shortStopId(rStop.stopId)}" +
                                                if (rStop.nameEn.isNotEmpty()) " · ${rStop.nameEn}" else "",
                                            fontSize = 11.sp,
                                            color = HkPalette.MutedInk,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                        )
                                    }
                                    if (activeDir != null) {
                                        val rowTargetKey = "kmb:${activeDir.route.uppercase()}:${activeDir.normalizedBound}:${activeDir.serviceType}:${rStop.stopId.uppercase()}"
                                        Spacer(Modifier.width(8.dp))
                                        BusAlertBellIconButton(
                                            record = alertsByTargetKey[rowTargetKey],
                                            nowEpochMillis = nowEpochMillis,
                                            onClick = { onOpenRouteStopAlert(activeDir, rStop) },
                                        )
                                        Spacer(Modifier.width(6.dp))
                                        PinToTodayChip(
                                            isPinned = isPinned,
                                            onClick = { onPinRouteStopToToday(activeDir, rStop) },
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }

            else -> {
                item(key = "quick_routes_strip") {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        SectionHeading("熱門路線快覽")
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .horizontalScroll(rememberScrollState()),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            MAP_QUICK_ROUTES.forEach { code ->
                                Surface(
                                    shape = RoundedCornerShape(10.dp),
                                    color = HkPalette.PaleSalmonCard,
                                    border = BorderStroke(1.dp, HkPalette.DarkInk),
                                    modifier = Modifier.clickable { onInspectRoute(code, null, null) },
                                ) {
                                    Text(
                                        text = code,
                                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                                        fontFamily = YaugakDisplayFontFamily,
                                        fontWeight = FontWeight.Black,
                                        fontSize = 14.sp,
                                        color = HkPalette.Vermilion,
                                    )
                                }
                            }
                        }
                    }
                }

                item(key = "nearby_header") {
                    SectionHeading("地圖中心附近九巴車站（顯示最多 ${BusMapUiState.MAX_MAP_NEARBY_MARKERS} 站）")
                }

                if (mapState.isLoadingDirectory && mapState.nearbyStops.isEmpty()) {
                    item(key = "nearby_loading") {
                        BoardLoadingRow("正在從 DATA.GOV.HK 讀取九巴車站座標…")
                    }
                } else if (mapState.nearbyStops.isEmpty()) {
                    item(key = "nearby_empty") {
                        EmptyBoardNotice("拖動地圖或點按上方地區按鈕即可瀏覽附近九巴車站。")
                    }
                } else {
                    items(
                        mapState.nearbyStops.filter { near ->
                            keepLegacyKmbStop(near.stop, mapState, lwbOnlyStopIds)
                        }.take(30),
                        key = { "near_${it.stop.stopId}" },
                    ) { item ->
                        StopDirectoryRow(
                            stop = item.stop,
                            distanceMeters = item.distanceMeters,
                            isSelected = false,
                            onClick = { onSelectStopId(item.stop.stopId) },
                        )
                    }
                }
            }
        }

        item(key = "map_footer") {
            Text(
                text = "數據來源：九巴／龍運公開數據（DATA.GOV.HK）· 地政總署 WGS84 底圖。點按車站顯示全站路線實時到站，按「加到今日」同步至今日主卡及小工具。",
                fontSize = 11.sp,
                color = HkPalette.MutedInk,
                lineHeight = 16.sp,
                modifier = Modifier.padding(top = 4.dp, bottom = 12.dp),
            )
        }
    }
}

@Composable
private fun SelectedStopHeaderCard(
    stop: KmbStopInfo,
    fetchedAtEpochMillis: Long?,
    nowEpochMillis: Long,
    isLoading: Boolean,
    onRefresh: () -> Unit,
    onClose: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(18.dp),
        color = HkPalette.PaleSalmonCard,
        border = BorderStroke(1.5.dp, HkPalette.DarkInk),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier.padding(start = 14.dp, end = 6.dp, top = 12.dp, bottom = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                modifier = Modifier
                    .size(34.dp)
                    .background(HkPalette.Vermilion, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = Icons.Default.Place,
                    contentDescription = null,
                    tint = Color.White,
                    modifier = Modifier.size(20.dp),
                )
            }
            Spacer(Modifier.width(10.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = stop.nameTc,
                    fontFamily = YaugakDisplayFontFamily,
                    fontWeight = FontWeight.ExtraBold,
                    fontSize = 17.sp,
                    color = HkPalette.DarkInk,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                val subtitle = buildString {
                    append("站號 ${shortStopId(stop.stopId)}")
                    if (fetchedAtEpochMillis != null) {
                        val age = (nowEpochMillis - fetchedAtEpochMillis).coerceAtLeast(0L)
                        append(" · 更新 ${HkTimeFormat.formatClockHms(fetchedAtEpochMillis)}（${HkTimeFormat.formatAgeTc(age)}）")
                    }
                }
                Text(
                    text = subtitle,
                    fontSize = 11.sp,
                    color = HkPalette.MutedInk,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            IconButton(onClick = onRefresh, enabled = !isLoading) {
                if (isLoading) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(16.dp),
                        strokeWidth = 2.dp,
                        color = HkPalette.DarkInk,
                    )
                } else {
                    Icon(
                        imageVector = Icons.Default.Refresh,
                        contentDescription = "更新車站班次",
                        tint = HkPalette.DarkInk,
                    )
                }
            }
            IconButton(onClick = onClose) {
                Icon(
                    imageVector = Icons.Default.Close,
                    contentDescription = "關閉車站詳情",
                    tint = HkPalette.DarkInk,
                )
            }
        }
    }
}

@Composable
private fun StopRouteEtaCard(
    stopRoute: KmbStopRouteEta,
    evaluated: EvaluatedEta,
    isPinnedToToday: Boolean,
    alertRecord: BusAlertRecord?,
    nowEpochMillis: Long,
    onInspectRoute: () -> Unit,
    onOpenAlert: () -> Unit,
    onPinToToday: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = HkPalette.CardCream,
        border = BorderStroke(1.1.dp, HkPalette.DarkInk.copy(alpha = 0.28f)),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                RouteBadgePlate(route = stopRoute.route)
                Spacer(Modifier.width(10.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = if (stopRoute.destTc.isNotBlank()) "往 ${stopRoute.destTc}" else stopRoute.directionLabelTc,
                        fontFamily = YaugakDisplayFontFamily,
                        fontWeight = FontWeight.ExtraBold,
                        fontSize = 15.sp,
                        color = HkPalette.DarkInk,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = "${stopRoute.directionLabelTc} · 班次 ${stopRoute.serviceType}",
                        fontSize = 11.sp,
                        color = HkPalette.MutedInk,
                    )
                }
                Spacer(Modifier.width(8.dp))
                Column(horizontalAlignment = Alignment.End) {
                    val primary = evaluated.primaryArrival
                    when {
                        evaluated.status == EtaStatus.EXPIRED -> {
                            Text(
                                text = "已過期",
                                fontFamily = YaugakDisplayFontFamily,
                                fontWeight = FontWeight.Black,
                                fontSize = 16.sp,
                                color = HkPalette.ExpiredSlate,
                            )
                        }
                        primary != null -> {
                            Text(
                                text = if (primary.isArriving) "即將到達" else "${primary.minutes} 分鐘",
                                fontFamily = YaugakDisplayFontFamily,
                                fontWeight = FontWeight.Black,
                                fontSize = 20.sp,
                                color = HkPalette.Vermilion,
                            )
                        }
                        evaluated.status == EtaStatus.TIMETABLE_ONLY -> {
                            Text(
                                text = "按時間表",
                                fontFamily = YaugakDisplayFontFamily,
                                fontWeight = FontWeight.ExtraBold,
                                fontSize = 15.sp,
                                color = HkPalette.DarkInk,
                            )
                        }
                        else -> {
                            Text(
                                text = "暫無班次",
                                fontWeight = FontWeight.Bold,
                                fontSize = 14.sp,
                                color = HkPalette.MutedInk,
                            )
                        }
                    }

                    val nextTwoText = mapSecondaryArrivalsText(evaluated)
                    if (nextTwoText.isNotEmpty()) {
                        Text(
                            text = "下兩班 $nextTwoText",
                            fontSize = 11.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = HkPalette.MutedInk,
                        )
                    }
                }
            }

            // Show operator remark (`原定班次` etc.) independently of whether ETA exists
            val remarkText = mapRouteRemarkText(evaluated)
            if (remarkText != null) {
                Surface(
                    shape = RoundedCornerShape(8.dp),
                    color = HkPalette.WarmStone,
                ) {
                    Text(
                        text = remarkText,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = HkPalette.DarkInk,
                    )
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                OutlinedButton(
                    onClick = onInspectRoute,
                    modifier = Modifier.weight(0.95f),
                    shape = RoundedCornerShape(10.dp),
                    border = BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.4f)),
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 6.dp),
                ) {
                    Text(
                        text = "沿線車站",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                        color = HkPalette.DarkInk,
                    )
                }
                BusAlertBellChip(
                    record = alertRecord,
                    nowEpochMillis = nowEpochMillis,
                    onClick = onOpenAlert,
                    modifier = Modifier.weight(0.95f),
                )
                Button(
                    onClick = onPinToToday,
                    modifier = Modifier.weight(1.05f),
                    shape = RoundedCornerShape(10.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = if (isPinnedToToday) HkPalette.LiveJade else HkPalette.DarkInk,
                    ),
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 6.dp),
                ) {
                    Icon(
                        imageVector = if (isPinnedToToday) Icons.Default.Check else Icons.Default.Add,
                        contentDescription = null,
                        modifier = Modifier.size(15.dp),
                    )
                    Spacer(Modifier.width(4.dp))
                    Text(
                        text = if (isPinnedToToday) "已於今日" else "加到今日",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
            }
        }
    }
}

@Composable
private fun StopDirectoryRow(
    stop: KmbStopInfo,
    distanceMeters: Double?,
    isSelected: Boolean,
    onClick: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(14.dp),
        color = if (isSelected) HkPalette.PaleSalmonCard else HkPalette.CardCream,
        border = BorderStroke(
            width = if (isSelected) 1.4.dp else 1.dp,
            color = if (isSelected) HkPalette.DarkInk else HkPalette.DarkInk.copy(alpha = 0.22f),
        ),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = Icons.Default.Place,
                contentDescription = null,
                tint = if (isSelected) HkPalette.Vermilion else HkPalette.TrafficBlue,
                modifier = Modifier.size(20.dp),
            )
            Spacer(Modifier.width(10.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = stop.nameTc,
                    fontWeight = FontWeight.Bold,
                    fontSize = 14.sp,
                    color = HkPalette.DarkInk,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = "站號 ${shortStopId(stop.stopId)}" +
                        if (stop.nameEn.isNotEmpty()) " · ${stop.nameEn}" else "",
                    fontSize = 11.sp,
                    color = HkPalette.MutedInk,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            if (distanceMeters != null) {
                Spacer(Modifier.width(8.dp))
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = HkPalette.TrafficBlueTint,
                ) {
                    Text(
                        text = HkGeo.formatDistanceTc(distanceMeters),
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        color = HkPalette.TrafficBlueDeep,
                    )
                }
            }
        }
    }
}

@Composable
private fun RouteBadgePlate(route: String) {
    Surface(
        shape = RoundedCornerShape(10.dp),
        color = HkPalette.Vermilion,
        border = BorderStroke(1.dp, HkPalette.DarkInk),
    ) {
        Text(
            text = route,
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
            fontFamily = YaugakDisplayFontFamily,
            fontWeight = FontWeight.Black,
            fontSize = 16.sp,
            color = Color.White,
        )
    }
}

@Composable
private fun PinToTodayChip(
    isPinned: Boolean,
    onClick: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(10.dp),
        color = if (isPinned) HkPalette.LiveJade else HkPalette.DarkInk,
        modifier = Modifier.clickable(onClick = onClick),
    ) {
        Text(
            text = if (isPinned) "已於今日" else "加到今日",
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
            fontSize = 11.sp,
            fontWeight = FontWeight.Bold,
            color = Color.White,
        )
    }
}

@Composable
private fun SectionHeading(text: String) {
    Text(
        text = text,
        fontFamily = YaugakDisplayFontFamily,
        fontWeight = FontWeight.ExtraBold,
        fontSize = 13.sp,
        color = HkPalette.DarkInk,
        modifier = Modifier.padding(top = 2.dp),
    )
}

@Composable
private fun BoardLoadingRow(message: String) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 24.dp),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        CircularProgressIndicator(
            modifier = Modifier.size(18.dp),
            strokeWidth = 2.dp,
            color = HkPalette.TrafficBlue,
        )
        Spacer(Modifier.width(10.dp))
        Text(text = message, fontSize = 13.sp, color = HkPalette.MutedInk)
    }
}

@Composable
private fun EmptyBoardNotice(message: String) {
    Surface(
        shape = RoundedCornerShape(14.dp),
        color = HkPalette.CardCream,
        border = BorderStroke(1.dp, HkPalette.WarmStone),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Text(
            text = message,
            modifier = Modifier.padding(14.dp),
            fontSize = 13.sp,
            color = HkPalette.MutedInk,
            lineHeight = 19.sp,
        )
    }
}

private fun shortStopId(stopId: String): String =
    if (stopId.length <= 6) stopId else "…${stopId.takeLast(6)}"

/** Legacy 九巴 branch hides LWB route numbers unless a KMB deep link is focused on that route. */
internal fun keepLegacyKmbRoute(route: String, focusedTargetKey: String?): Boolean {
    if (!BusOperator.isLongWinRoute(route)) return true
    val key = focusedTargetKey?.uppercase() ?: return false
    return key.contains(":${route.trim().uppercase()}:")
}

internal fun keepLegacyKmbStop(
    stop: KmbStopInfo,
    mapState: BusMapUiState,
    lwbOnlyStopIds: Set<String>,
): Boolean {
    if (mapState.selectedStop?.stopId == stop.stopId) return true
    if (mapState.focusedTargetKey?.uppercase()?.contains(":${stop.stopId.trim().uppercase()}") == true) {
        return true
    }
    return stop.stopId !in lwbOnlyStopIds
}
