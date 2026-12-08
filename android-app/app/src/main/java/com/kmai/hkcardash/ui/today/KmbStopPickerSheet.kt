package com.kmai.hkcardash.ui.today

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.kmai.hkcardash.data.kmb.KmbRouteOption
import com.kmai.hkcardash.data.kmb.KmbRouteStop
import com.kmai.hkcardash.ui.theme.HkPalette

private val QUICK_FILTER_ROUTES = listOf("1A", "6", "968", "270A", "296D", "74X")

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun KmbStopPickerSheet(
    state: PickerUiState,
    onDismiss: () -> Unit,
    onRetryRoutes: () -> Unit,
    onRouteQueryChange: (String) -> Unit,
    onSelectRouteCode: (String) -> Unit,
    onBackToRoutes: () -> Unit,
    onSelectDirection: (KmbRouteOption) -> Unit,
    onBackToDirections: () -> Unit,
    onStopQueryChange: (String) -> Unit,
    onSelectStop: (KmbRouteOption, KmbRouteStop) -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = HkPalette.OffWhiteCanvas,
        contentColor = HkPalette.DarkInk,
        shape = RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .fillMaxHeight(0.86f)
                .padding(horizontal = 20.dp),
        ) {
            val stepTitle = when {
                state.selectedDirectionOption != null -> "步驟 3/3 · 揀選車站"
                state.selectedRouteCode != null -> "步驟 2/3 · 揀選方向及班次"
                else -> "步驟 1/3 · 揀選九巴路線"
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (state.selectedRouteCode != null) {
                    IconButton(
                        onClick = {
                            if (state.selectedDirectionOption != null) {
                                onBackToDirections()
                            } else {
                                onBackToRoutes()
                            }
                        },
                    ) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Filled.ArrowBack,
                            contentDescription = "返回上一步",
                            tint = HkPalette.DarkInk,
                        )
                    }
                }
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = stepTitle,
                        fontSize = 18.sp,
                        fontWeight = FontWeight.ExtraBold,
                        color = HkPalette.DarkInk,
                    )
                    Text(
                        text = "官方 DATA.GOV.HK 九巴路線及車站目錄",
                        fontSize = 12.sp,
                        color = HkPalette.MutedInk,
                    )
                }
                IconButton(onClick = onDismiss) {
                    Icon(
                        imageVector = Icons.Default.Close,
                        contentDescription = "關閉",
                        tint = HkPalette.DarkInk,
                    )
                }
            }

            Spacer(Modifier.height(12.dp))

            when {
                state.selectedDirectionOption != null -> {
                    StopListStep(
                        option = state.selectedDirectionOption,
                        isLoading = state.isLoadingStops,
                        error = state.stopsError,
                        query = state.stopQuery,
                        stops = state.filteredStops,
                        onQueryChange = onStopQueryChange,
                        onRetry = { onSelectDirection(state.selectedDirectionOption) },
                        onSelectStop = { stop -> onSelectStop(state.selectedDirectionOption, stop) },
                    )
                }
                state.selectedRouteCode != null -> {
                    DirectionListStep(
                        routeCode = state.selectedRouteCode,
                        options = state.directionsForSelectedRoute,
                        onSelectDirection = onSelectDirection,
                    )
                }
                else -> {
                    RouteListStep(
                        isLoading = state.isLoadingRoutes,
                        error = state.routesError,
                        query = state.routeQuery,
                        routes = state.distinctRouteCodes,
                        onQueryChange = onRouteQueryChange,
                        onRetry = onRetryRoutes,
                        onSelectRoute = onSelectRouteCode,
                    )
                }
            }
        }
    }
}

@Composable
private fun RouteListStep(
    isLoading: Boolean,
    error: String?,
    query: String,
    routes: List<RouteDirectoryEntry>,
    onQueryChange: (String) -> Unit,
    onRetry: () -> Unit,
    onSelectRoute: (String) -> Unit,
) {
    OutlinedTextField(
        value = query,
        onValueChange = onQueryChange,
        modifier = Modifier.fillMaxWidth(),
        singleLine = true,
        placeholder = { Text("搜尋路線或總站（例如 1A、尖沙咀）", fontSize = 14.sp) },
        leadingIcon = { Icon(Icons.Default.Search, contentDescription = null, tint = HkPalette.TrafficBlue) },
        trailingIcon = {
            if (query.isNotEmpty()) {
                IconButton(onClick = { onQueryChange("") }) {
                    Icon(Icons.Default.Close, contentDescription = "清除", tint = HkPalette.MutedInk)
                }
            }
        },
        shape = RoundedCornerShape(14.dp),
        colors = OutlinedTextFieldDefaults.colors(
            focusedContainerColor = HkPalette.CardCream,
            unfocusedContainerColor = HkPalette.CardCream,
            focusedBorderColor = HkPalette.TrafficBlue,
            unfocusedBorderColor = HkPalette.DarkInk.copy(alpha = 0.35f),
        ),
    )

    Spacer(Modifier.height(10.dp))

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        QUICK_FILTER_ROUTES.forEach { code ->
            Surface(
                shape = RoundedCornerShape(999.dp),
                color = if (query.equals(code, ignoreCase = true)) HkPalette.TrafficBlue else HkPalette.TrafficBlueTint,
                border = BorderStroke(1.dp, HkPalette.TrafficBlue.copy(alpha = 0.4f)),
                modifier = Modifier.clickable { onQueryChange(code) },
            ) {
                Text(
                    text = code,
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                    color = if (query.equals(code, ignoreCase = true)) Color.White else HkPalette.TrafficBlueDeep,
                )
            }
        }
    }

    Spacer(Modifier.height(12.dp))

    when {
        isLoading -> {
            PickerCenterMessage(loading = true, message = "正在從 DATA.GOV.HK 載入九巴路線表…")
        }
        error != null -> {
            PickerCenterMessage(
                loading = false,
                message = error,
                actionLabel = "重新載入",
                onAction = onRetry,
            )
        }
        routes.isEmpty() -> {
            PickerCenterMessage(loading = false, message = "找不到符合「$query」的九巴路線")
        }
        else -> {
            LazyColumn(
                contentPadding = PaddingValues(bottom = 28.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                items(routes, key = { it.route }) { entry ->
                    Surface(
                        shape = RoundedCornerShape(14.dp),
                        color = HkPalette.CardCream,
                        border = BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.22f)),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { onSelectRoute(entry.route) },
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Box(
                                modifier = Modifier
                                    .background(HkPalette.VermilionSoft, RoundedCornerShape(10.dp))
                                    .padding(horizontal = 10.dp, vertical = 6.dp),
                            ) {
                                Text(
                                    text = entry.route,
                                    color = HkPalette.Vermilion,
                                    fontWeight = FontWeight.Black,
                                    fontSize = 16.sp,
                                )
                            }
                            Spacer(Modifier.width(12.dp))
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
                                    text = "${entry.variantCount} 個方向／班次選項",
                                    fontSize = 12.sp,
                                    color = HkPalette.MutedInk,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun DirectionListStep(
    routeCode: String,
    options: List<KmbRouteOption>,
    onSelectDirection: (KmbRouteOption) -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = HkPalette.VermilionSoft,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = routeCode,
                fontSize = 22.sp,
                fontWeight = FontWeight.Black,
                color = HkPalette.Vermilion,
            )
            Spacer(Modifier.width(10.dp))
            Text(
                text = "請揀選行車方向及服務班次（Service Type）",
                fontSize = 13.sp,
                color = HkPalette.DarkInk,
                fontWeight = FontWeight.Medium,
            )
        }
    }

    Spacer(Modifier.height(12.dp))

    LazyColumn(
        contentPadding = PaddingValues(bottom = 28.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        items(options, key = { it.key }) { option ->
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = HkPalette.CardCream,
                border = BorderStroke(1.2.dp, HkPalette.DarkInk.copy(alpha = 0.28f)),
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable { onSelectDirection(option) },
            ) {
                Column(modifier = Modifier.padding(14.dp)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Surface(
                            shape = RoundedCornerShape(999.dp),
                            color = HkPalette.TrafficBlueTint,
                        ) {
                            Text(
                                text = "${option.directionLabelTc} (${option.normalizedBound})",
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 3.dp),
                                color = HkPalette.TrafficBlueDeep,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                        Surface(
                            shape = RoundedCornerShape(999.dp),
                            color = HkPalette.WarmStone,
                        ) {
                            Text(
                                text = if (option.serviceType == "1") "常規班次 · 1" else "特別班次 · ${option.serviceType}",
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 3.dp),
                                color = HkPalette.DarkInk,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    Text(
                        text = "往 ${option.destTc}",
                        fontSize = 17.sp,
                        fontWeight = FontWeight.ExtraBold,
                        color = HkPalette.DarkInk,
                    )
                    Text(
                        text = "由 ${option.origTc} 開出",
                        fontSize = 13.sp,
                        color = HkPalette.MutedInk,
                    )
                }
            }
        }
    }
}

@Composable
private fun StopListStep(
    option: KmbRouteOption,
    isLoading: Boolean,
    error: String?,
    query: String,
    stops: List<KmbRouteStop>,
    onQueryChange: (String) -> Unit,
    onRetry: () -> Unit,
    onSelectStop: (KmbRouteStop) -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = HkPalette.TrafficBlueTint,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = option.route,
                fontSize = 18.sp,
                fontWeight = FontWeight.Black,
                color = HkPalette.Vermilion,
            )
            Spacer(Modifier.width(10.dp))
            Column {
                Text(
                    text = "往 ${option.destTc}",
                    fontSize = 14.sp,
                    fontWeight = FontWeight.Bold,
                    color = HkPalette.DarkInk,
                )
                Text(
                    text = "${option.directionLabelTc} · 班次 ${option.serviceType}",
                    fontSize = 12.sp,
                    color = HkPalette.TrafficBlueDeep,
                )
            }
        }
    }

    Spacer(Modifier.height(10.dp))

    OutlinedTextField(
        value = query,
        onValueChange = onQueryChange,
        modifier = Modifier.fillMaxWidth(),
        singleLine = true,
        placeholder = { Text("搜尋車站名或站序（例如 旺角、5）", fontSize = 14.sp) },
        leadingIcon = { Icon(Icons.Default.Search, contentDescription = null, tint = HkPalette.TrafficBlue) },
        trailingIcon = {
            if (query.isNotEmpty()) {
                IconButton(onClick = { onQueryChange("") }) {
                    Icon(Icons.Default.Close, contentDescription = "清除", tint = HkPalette.MutedInk)
                }
            }
        },
        shape = RoundedCornerShape(14.dp),
        colors = OutlinedTextFieldDefaults.colors(
            focusedContainerColor = HkPalette.CardCream,
            unfocusedContainerColor = HkPalette.CardCream,
            focusedBorderColor = HkPalette.TrafficBlue,
            unfocusedBorderColor = HkPalette.DarkInk.copy(alpha = 0.35f),
        ),
    )

    Spacer(Modifier.height(12.dp))

    when {
        isLoading -> {
            PickerCenterMessage(loading = true, message = "正在讀取沿線車站名稱…")
        }
        error != null -> {
            PickerCenterMessage(
                loading = false,
                message = error,
                actionLabel = "重試",
                onAction = onRetry,
            )
        }
        stops.isEmpty() -> {
            PickerCenterMessage(loading = false, message = "找不到符合的車站")
        }
        else -> {
            LazyColumn(
                contentPadding = PaddingValues(bottom = 28.dp),
            ) {
                items(stops, key = { "${it.seq}_${it.stopId}" }) { stop ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { onSelectStop(stop) }
                            .padding(vertical = 12.dp, horizontal = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(
                            modifier = Modifier
                                .size(28.dp)
                                .background(HkPalette.TrafficBlue, CircleShape),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                text = stop.seq.toString(),
                                color = Color.White,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                        Spacer(Modifier.width(12.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = stop.nameTc,
                                fontSize = 15.sp,
                                fontWeight = FontWeight.Bold,
                                color = HkPalette.DarkInk,
                            )
                            if (stop.nameEn.isNotEmpty()) {
                                Text(
                                    text = stop.nameEn,
                                    fontSize = 11.sp,
                                    color = HkPalette.MutedInk,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                    }
                    HorizontalDivider(color = HkPalette.WarmStone)
                }
            }
        }
    }
}

@Composable
private fun PickerCenterMessage(
    loading: Boolean,
    message: String,
    actionLabel: String? = null,
    onAction: (() -> Unit)? = null,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 40.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (loading) {
            CircularProgressIndicator(
                color = HkPalette.TrafficBlue,
                strokeWidth = 3.dp,
            )
        }
        Text(
            text = message,
            fontSize = 14.sp,
            color = HkPalette.MutedInk,
        )
        if (actionLabel != null && onAction != null) {
            Button(
                onClick = onAction,
                colors = ButtonDefaults.buttonColors(containerColor = HkPalette.TrafficBlue),
            ) {
                Text(actionLabel)
            }
        }
    }
}
