package com.kmai.hkcardash.ui.today

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.kmai.hkcardash.data.kmb.KmbRouteOption
import com.kmai.hkcardash.data.kmb.KmbRouteStop
import com.kmai.hkcardash.domain.ComputedArrival
import com.kmai.hkcardash.domain.EtaStatus
import com.kmai.hkcardash.domain.EvaluatedEta
import com.kmai.hkcardash.domain.HkTimeFormat
import com.kmai.hkcardash.ui.components.DoubleDeckerBusArt
import com.kmai.hkcardash.ui.theme.HkPalette

@Composable
fun TodayScreen(
    state: TodayUiState,
    onRefresh: () -> Unit,
    onOpenPicker: () -> Unit,
    onToggleDemo: () -> Unit,
    onExitDemo: () -> Unit,
    onDismissPicker: () -> Unit,
    onRetryRoutes: () -> Unit,
    onRouteQueryChange: (String) -> Unit,
    onSelectRouteCode: (String) -> Unit,
    onBackToRoutes: () -> Unit,
    onSelectDirection: (KmbRouteOption) -> Unit,
    onBackToDirections: () -> Unit,
    onStopQueryChange: (String) -> Unit,
    onSelectStop: (KmbRouteOption, KmbRouteStop) -> Unit,
) {
    Scaffold(
        containerColor = HkPalette.OffWhiteCanvas,
        topBar = {
            TodayTopBar(
                isRefreshing = state.isRefreshing,
                canRefresh = state.activeSelection != null,
                isDemoMode = state.isDemoMode,
                onRefresh = onRefresh,
                onOpenPicker = onOpenPicker,
            )
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 18.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            if (state.isDemoMode) {
                DemoNoticeBanner(
                    onExitDemo = onExitDemo,
                    onPickLiveStop = onOpenPicker,
                )
            }

            HeroKmbBusCard(
                state = state,
                onCardClick = {
                    if (state.activeSelection == null) onOpenPicker() else onRefresh()
                },
                onPickStop = onOpenPicker,
            )

            if (state.lastErrorMessage != null && !state.isDemoMode) {
                ErrorNoticeCard(
                    message = state.lastErrorMessage,
                    hasFallbackCache = state.evaluatedEta != null,
                    onRetry = onRefresh,
                )
            }

            if (state.activeSelection != null) {
                DeparturesDetailCard(
                    evaluated = state.evaluatedEta,
                    isRefreshing = state.isRefreshing,
                    onRefresh = onRefresh,
                    onChangeStop = onOpenPicker,
                )
            }

            PrimaryActionRow(
                hasSelection = state.persistedSelection != null,
                isDemoMode = state.isDemoMode,
                onPickStop = onOpenPicker,
                onToggleDemo = onToggleDemo,
            )

            WidgetStatusCard(state = state)

            ScopeFooterNote()
            Spacer(Modifier.height(12.dp))
        }
    }

    if (state.picker.isOpen) {
        KmbStopPickerSheet(
            state = state.picker,
            onDismiss = onDismissPicker,
            onRetryRoutes = onRetryRoutes,
            onRouteQueryChange = onRouteQueryChange,
            onSelectRouteCode = onSelectRouteCode,
            onBackToRoutes = onBackToRoutes,
            onSelectDirection = onSelectDirection,
            onBackToDirections = onBackToDirections,
            onStopQueryChange = onStopQueryChange,
            onSelectStop = onSelectStop,
        )
    }
}

@Composable
private fun TodayTopBar(
    isRefreshing: Boolean,
    canRefresh: Boolean,
    isDemoMode: Boolean,
    onRefresh: () -> Unit,
    onOpenPicker: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(HkPalette.OffWhiteCanvas)
            .padding(start = 20.dp, end = 12.dp, top = 14.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = "今日",
                    fontSize = 26.sp,
                    fontWeight = FontWeight.Black,
                    color = HkPalette.DarkInk,
                )
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = if (isDemoMode) HkPalette.DemoInk else HkPalette.TrafficBlueTint,
                ) {
                    Text(
                        text = if (isDemoMode) "示範預覽" else "HK CarDash",
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 3.dp),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        color = if (isDemoMode) HkPalette.DemoGold else HkPalette.TrafficBlueDeep,
                    )
                }
            }
            Text(
                text = "九巴實時到站預報 · DATA.GOV.HK",
                fontSize = 12.sp,
                color = HkPalette.MutedInk,
            )
        }

        if (canRefresh) {
            IconButton(
                onClick = onRefresh,
                enabled = !isRefreshing,
            ) {
                if (isRefreshing) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(18.dp),
                        strokeWidth = 2.dp,
                        color = HkPalette.TrafficBlue,
                    )
                } else {
                    Icon(
                        imageVector = Icons.Default.Refresh,
                        contentDescription = "更新到站時間",
                        tint = HkPalette.TrafficBlue,
                    )
                }
            }
        }

        IconButton(onClick = onOpenPicker) {
            Icon(
                imageVector = Icons.Default.Edit,
                contentDescription = "揀選九巴路線及車站",
                tint = HkPalette.DarkInk,
            )
        }
    }
}

@Composable
private fun DemoNoticeBanner(
    onExitDemo: () -> Unit,
    onPickLiveStop: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = HkPalette.DemoInk,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = "示範數據 · 非實時班次",
                    color = HkPalette.DemoGold,
                    fontWeight = FontWeight.ExtraBold,
                    fontSize = 14.sp,
                )
                Text(
                    text = "只供介面預覽，不會寫入實時快取或主畫面小工具。",
                    color = Color.White.copy(alpha = 0.88f),
                    fontSize = 12.sp,
                )
            }
            Spacer(Modifier.width(8.dp))
            Surface(
                shape = RoundedCornerShape(10.dp),
                color = HkPalette.TrafficBlue,
                modifier = Modifier.clickable(onClick = onExitDemo),
            ) {
                Text(
                    text = "返回實時",
                    color = Color.White,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 7.dp),
                )
            }
        }
    }
}

/**
 * Primary hero card styled after the approved HK CarDash vermilion bus card:
 * cream upper zone with bold vermilion route number + double-decker bus artwork,
 * grounded by a vibrant vermilion lower ETA band.
 */
@Composable
private fun HeroKmbBusCard(
    state: TodayUiState,
    onCardClick: () -> Unit,
    onPickStop: () -> Unit,
) {
    val selection = state.activeSelection
    val evaluated = state.evaluatedEta

    Surface(
        shape = RoundedCornerShape(22.dp),
        color = HkPalette.CardCream,
        border = BorderStroke(1.5.dp, HkPalette.DarkInk),
        shadowElevation = 2.dp,
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onCardClick),
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            // Upper cream zone
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 18.dp, end = 12.dp, top = 16.dp, bottom = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    if (selection == null) {
                        Text(
                            text = "KMB",
                            fontSize = 38.sp,
                            fontWeight = FontWeight.Black,
                            color = HkPalette.Vermilion,
                            lineHeight = 40.sp,
                        )
                        Spacer(Modifier.height(4.dp))
                        Text(
                            text = "尚未揀選九巴路線",
                            fontSize = 16.sp,
                            fontWeight = FontWeight.ExtraBold,
                            color = HkPalette.DarkInk,
                        )
                        Text(
                            text = "揀選路線、方向及車站即可顯示 DATA.GOV.HK 實時到站時間",
                            fontSize = 12.sp,
                            color = HkPalette.MutedInk,
                        )
                    } else {
                        Text(
                            text = selection.route,
                            fontSize = 44.sp,
                            fontWeight = FontWeight.Black,
                            color = HkPalette.Vermilion,
                            lineHeight = 46.sp,
                        )
                        Spacer(Modifier.height(2.dp))
                        Text(
                            text = if (selection.destTc.isNotBlank()) "往${selection.destTc}" else selection.directionLabelTc,
                            fontSize = 17.sp,
                            fontWeight = FontWeight.ExtraBold,
                            color = HkPalette.DarkInk,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Spacer(Modifier.height(4.dp))
                        Text(
                            text = selection.stopNameTc,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = HkPalette.MutedInk,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Spacer(Modifier.height(6.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            HeroMetaTag(text = "${selection.directionLabelTc} · 班次 ${selection.serviceType}")
                            if (state.isDemoMode) {
                                HeroMetaTag(
                                    text = "示範 · 非實時",
                                    containerColor = HkPalette.DemoInk,
                                    contentColor = HkPalette.DemoGold,
                                )
                            }
                        }
                    }
                }

                DoubleDeckerBusArt()
            }

            // Lower vermilion ETA band
            val bandColor = when (evaluated?.status) {
                EtaStatus.EXPIRED -> HkPalette.ExpiredSlate
                else -> HkPalette.Vermilion
            }
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(bandColor)
                    .padding(horizontal = 18.dp, vertical = 14.dp),
            ) {
                if (selection == null) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Column {
                            Text(
                                text = "-- 分鐘",
                                fontSize = 30.sp,
                                fontWeight = FontWeight.Black,
                                color = Color.White,
                            )
                            Text(
                                text = "點按開始設定實時到站",
                                fontSize = 12.sp,
                                color = Color.White.copy(alpha = 0.88f),
                            )
                        }
                        Surface(
                            shape = RoundedCornerShape(12.dp),
                            color = Color.White,
                            modifier = Modifier.clickable(onClick = onPickStop),
                        ) {
                            Text(
                                text = "揀選車站",
                                color = HkPalette.VermilionDeep,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.ExtraBold,
                                modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
                            )
                        }
                    }
                } else {
                    HeroEtaBandContent(
                        evaluated = evaluated,
                        isRefreshing = state.isRefreshing,
                    )
                }
            }
        }
    }
}

@Composable
private fun HeroEtaBandContent(
    evaluated: EvaluatedEta?,
    isRefreshing: Boolean,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Column(modifier = Modifier.weight(1f)) {
            when {
                evaluated == null && isRefreshing -> {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(22.dp),
                            strokeWidth = 2.5.dp,
                            color = Color.White,
                        )
                        Text(
                            text = "讀取實時班次…",
                            fontSize = 22.sp,
                            fontWeight = FontWeight.ExtraBold,
                            color = Color.White,
                        )
                    }
                }
                evaluated == null -> {
                    Text(
                        text = "未知狀態",
                        fontSize = 26.sp,
                        fontWeight = FontWeight.Black,
                        color = Color.White,
                    )
                    Text(
                        text = "尚未取得實時到站資料，點按重試",
                        fontSize = 12.sp,
                        color = Color.White.copy(alpha = 0.88f),
                    )
                }
                evaluated.status == EtaStatus.EXPIRED -> {
                    Text(
                        text = "已過期",
                        fontSize = 30.sp,
                        fontWeight = FontWeight.Black,
                        color = Color.White,
                    )
                    Text(
                        text = "上次更新 ${HkTimeFormat.formatClockHms(evaluated.fetchedAtEpochMillis)} · 點按重新讀取",
                        fontSize = 12.sp,
                        color = Color.White.copy(alpha = 0.90f),
                    )
                }
                evaluated.status == EtaStatus.TIMETABLE_ONLY -> {
                    Text(
                        text = "按時間表",
                        fontSize = 28.sp,
                        fontWeight = FontWeight.Black,
                        color = Color.White,
                    )
                    val rmk = evaluated.scheduledRemarks.firstOrNull()?.remarkTc
                        ?.takeIf { it.isNotBlank() } ?: "九巴暫無實時定位班次"
                    Text(
                        text = rmk,
                        fontSize = 12.sp,
                        color = Color.White.copy(alpha = 0.90f),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                evaluated.status == EtaStatus.EMPTY -> {
                    Text(
                        text = "暫無班次",
                        fontSize = 28.sp,
                        fontWeight = FontWeight.Black,
                        color = Color.White,
                    )
                    Text(
                        text = "此方向現時未有即將開出班次",
                        fontSize = 12.sp,
                        color = Color.White.copy(alpha = 0.90f),
                    )
                }
                else -> {
                    val primary = evaluated.primaryArrival
                    if (primary != null) {
                        Row(verticalAlignment = Alignment.Bottom) {
                            if (primary.isArriving) {
                                Text(
                                    text = "即將到達",
                                    fontSize = 32.sp,
                                    fontWeight = FontWeight.Black,
                                    color = Color.White,
                                )
                            } else {
                                Text(
                                    text = primary.minutes.toString(),
                                    fontSize = 42.sp,
                                    fontWeight = FontWeight.Black,
                                    color = Color.White,
                                    lineHeight = 42.sp,
                                )
                                Spacer(Modifier.width(6.dp))
                                Text(
                                    text = "分鐘",
                                    fontSize = 19.sp,
                                    fontWeight = FontWeight.ExtraBold,
                                    color = Color.White,
                                    modifier = Modifier.padding(bottom = 4.dp),
                                )
                            }
                        }
                    }
                    val statusCaption = when (evaluated.status) {
                        EtaStatus.LIVE -> "實時 · 更新 ${HkTimeFormat.formatClockHms(evaluated.fetchedAtEpochMillis)}"
                        EtaStatus.STALE -> "資料可能過時 · 更新 ${HkTimeFormat.formatClockHms(evaluated.fetchedAtEpochMillis)}"
                        EtaStatus.DEMO -> "示範數據 · 非實時"
                        else -> ""
                    }
                    if (statusCaption.isNotEmpty()) {
                        Text(
                            text = statusCaption,
                            fontSize = 12.sp,
                            color = Color.White.copy(alpha = 0.92f),
                        )
                    }
                }
            }
        }

        if (evaluated != null && evaluated.secondaryArrivals.isNotEmpty()) {
            Column(
                horizontalAlignment = Alignment.End,
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    text = "下幾班",
                    fontSize = 11.sp,
                    color = Color.White.copy(alpha = 0.85f),
                    fontWeight = FontWeight.SemiBold,
                )
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    evaluated.secondaryArrivals.forEach { next ->
                        Box(
                            modifier = Modifier
                                .clip(RoundedCornerShape(10.dp))
                                .background(Color.White.copy(alpha = 0.22f))
                                .padding(horizontal = 9.dp, vertical = 4.dp),
                        ) {
                            Text(
                                text = if (next.isArriving) "即將" else "${next.minutes} 分",
                                color = Color.White,
                                fontWeight = FontWeight.ExtraBold,
                                fontSize = 13.sp,
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun HeroMetaTag(
    text: String,
    containerColor: Color = HkPalette.WarmStone,
    contentColor: Color = HkPalette.DarkInk,
) {
    Surface(
        shape = RoundedCornerShape(999.dp),
        color = containerColor,
    ) {
        Text(
            text = text,
            modifier = Modifier.padding(horizontal = 9.dp, vertical = 3.dp),
            fontSize = 11.sp,
            fontWeight = FontWeight.Bold,
            color = contentColor,
        )
    }
}

@Composable
private fun ErrorNoticeCard(
    message: String,
    hasFallbackCache: Boolean,
    onRetry: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = HkPalette.StaleAmberTint,
        border = BorderStroke(1.dp, HkPalette.StaleAmber.copy(alpha = 0.45f)),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier.padding(14.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = if (hasFallbackCache) "未能更新，現正顯示上次快取" else "未能讀取九巴實時班次",
                    fontWeight = FontWeight.Bold,
                    fontSize = 13.sp,
                    color = HkPalette.DarkInk,
                )
                Text(
                    text = message,
                    fontSize = 12.sp,
                    color = HkPalette.MutedInk,
                )
            }
            Spacer(Modifier.width(8.dp))
            Button(
                onClick = onRetry,
                colors = ButtonDefaults.buttonColors(containerColor = HkPalette.TrafficBlue),
                shape = RoundedCornerShape(10.dp),
            ) {
                Text("重試", fontSize = 12.sp, fontWeight = FontWeight.Bold)
            }
        }
    }
}

@Composable
private fun DeparturesDetailCard(
    evaluated: EvaluatedEta?,
    isRefreshing: Boolean,
    onRefresh: () -> Unit,
    onChangeStop: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(18.dp),
        color = HkPalette.CardCream,
        border = BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.22f)),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.padding(16.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = "班次詳情",
                    fontSize = 15.sp,
                    fontWeight = FontWeight.ExtraBold,
                    color = HkPalette.DarkInk,
                )
                StatusPill(evaluated = evaluated, isRefreshing = isRefreshing)
            }

            Spacer(Modifier.height(10.dp))

            when {
                evaluated == null -> {
                    Text(
                        text = if (isRefreshing) "正在向 DATA.GOV.HK 查詢到站時間…" else "暫無可用快取，請按「更新」重試。",
                        fontSize = 13.sp,
                        color = HkPalette.MutedInk,
                    )
                }
                evaluated.status == EtaStatus.EXPIRED -> {
                    Text(
                        text = "上次抓取時間為 ${HkTimeFormat.formatClockHms(evaluated.fetchedAtEpochMillis)}（${HkTimeFormat.formatAgeTc(evaluated.ageMillis)}），已超過 5 分鐘有效時限或班次已駛離，為免誤導不再顯示舊倒數。",
                        fontSize = 13.sp,
                        color = HkPalette.MutedInk,
                    )
                }
                evaluated.upcoming.isNotEmpty() -> {
                    evaluated.upcoming.forEachIndexed { index, arrival ->
                        ArrivalDetailRow(index = index + 1, arrival = arrival)
                        if (index < evaluated.upcoming.lastIndex) {
                            HorizontalDivider(
                                modifier = Modifier.padding(vertical = 8.dp),
                                color = HkPalette.WarmStone,
                            )
                        }
                    }
                }
                evaluated.status == EtaStatus.TIMETABLE_ONLY -> {
                    evaluated.scheduledRemarks.take(3).forEachIndexed { idx, rmk ->
                        Text(
                            text = "第 ${idx + 1} 班：${rmk.remarkTc.ifBlank { "原定班次（無實時定位）" }}",
                            fontSize = 13.sp,
                            color = HkPalette.DarkInk,
                        )
                        Spacer(Modifier.height(4.dp))
                    }
                }
                else -> {
                    Text(
                        text = "DATA.GOV.HK 未有返回此方向之即將開出班次（可能已過尾班車或未到頭班車）。",
                        fontSize = 13.sp,
                        color = HkPalette.MutedInk,
                    )
                }
            }

            if (evaluated != null) {
                Spacer(Modifier.height(12.dp))
                HorizontalDivider(color = HkPalette.WarmStone)
                Spacer(Modifier.height(8.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = if (evaluated.isDemo) {
                            "來源：內置示範預覽（非實時）"
                        } else {
                            "最後更新：${HkTimeFormat.formatClockHms(evaluated.fetchedAtEpochMillis)}（${HkTimeFormat.formatAgeTc(evaluated.ageMillis)}）"
                        },
                        fontSize = 11.sp,
                        color = HkPalette.MutedInk,
                    )
                    Text(
                        text = "更新",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                        color = HkPalette.TrafficBlue,
                        modifier = Modifier.clickable(enabled = !isRefreshing, onClick = onRefresh),
                    )
                }
            }
        }
    }
}

@Composable
private fun ArrivalDetailRow(index: Int, arrival: ComputedArrival) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Surface(
            shape = RoundedCornerShape(8.dp),
            color = if (index == 1) HkPalette.VermilionSoft else HkPalette.WarmStone,
        ) {
            Text(
                text = "第 $index 班",
                modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
                fontSize = 11.sp,
                fontWeight = FontWeight.Bold,
                color = if (index == 1) HkPalette.Vermilion else HkPalette.DarkInk,
            )
        }
        Spacer(Modifier.width(10.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = "預計 ${HkTimeFormat.formatClockHm(arrival.arrivalEpochMillis)} 到站",
                fontSize = 14.sp,
                fontWeight = FontWeight.Bold,
                color = HkPalette.DarkInk,
            )
            if (arrival.remarkTc.isNotBlank()) {
                Text(
                    text = arrival.remarkTc,
                    fontSize = 12.sp,
                    color = HkPalette.MutedInk,
                )
            }
        }
        Text(
            text = if (arrival.isArriving) "即將到達" else "${arrival.minutes} 分鐘",
            fontSize = 16.sp,
            fontWeight = FontWeight.Black,
            color = if (index == 1) HkPalette.Vermilion else HkPalette.DarkInk,
        )
    }
}

@Composable
private fun StatusPill(evaluated: EvaluatedEta?, isRefreshing: Boolean) {
    val (label, bg, fg) = when {
        isRefreshing -> Triple("更新中…", HkPalette.TrafficBlueTint, HkPalette.TrafficBlueDeep)
        evaluated == null -> Triple("未知", HkPalette.ExpiredSlateTint, HkPalette.ExpiredSlate)
        evaluated.status == EtaStatus.LIVE -> Triple("實時", HkPalette.LiveJadeTint, HkPalette.LiveJade)
        evaluated.status == EtaStatus.STALE -> Triple("可能過時", HkPalette.StaleAmberTint, HkPalette.StaleAmber)
        evaluated.status == EtaStatus.EXPIRED -> Triple("已過期", HkPalette.ExpiredSlateTint, HkPalette.ExpiredSlate)
        evaluated.status == EtaStatus.TIMETABLE_ONLY -> Triple("時間表", HkPalette.WarmStone, HkPalette.DarkInk)
        evaluated.status == EtaStatus.EMPTY -> Triple("暫無班次", HkPalette.WarmStone, HkPalette.MutedInk)
        evaluated.status == EtaStatus.DEMO -> Triple("示範 · 非實時", HkPalette.DemoInk, HkPalette.DemoGold)
        else -> Triple("未知", HkPalette.ExpiredSlateTint, HkPalette.ExpiredSlate)
    }
    Surface(
        shape = RoundedCornerShape(999.dp),
        color = bg,
    ) {
        Text(
            text = label,
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
            fontSize = 11.sp,
            fontWeight = FontWeight.Bold,
            color = fg,
        )
    }
}

@Composable
private fun PrimaryActionRow(
    hasSelection: Boolean,
    isDemoMode: Boolean,
    onPickStop: () -> Unit,
    onToggleDemo: () -> Unit,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Button(
            onClick = onPickStop,
            modifier = Modifier.weight(1.35f),
            shape = RoundedCornerShape(14.dp),
            colors = ButtonDefaults.buttonColors(containerColor = HkPalette.TrafficBlue),
        ) {
            Text(
                text = if (hasSelection) "更改路線／車站" else "揀選九巴路線",
                fontWeight = FontWeight.Bold,
                fontSize = 14.sp,
                modifier = Modifier.padding(vertical = 4.dp),
            )
        }
        OutlinedButton(
            onClick = onToggleDemo,
            modifier = Modifier.weight(1f),
            shape = RoundedCornerShape(14.dp),
            border = BorderStroke(1.2.dp, HkPalette.DarkInk.copy(alpha = 0.45f)),
            colors = ButtonDefaults.outlinedButtonColors(
                containerColor = if (isDemoMode) HkPalette.WarmStone else HkPalette.CardCream,
                contentColor = HkPalette.DarkInk,
            ),
        ) {
            Text(
                text = if (isDemoMode) "結束示範" else "示範預覽",
                fontWeight = FontWeight.Bold,
                fontSize = 13.sp,
                modifier = Modifier.padding(vertical = 4.dp),
            )
        }
    }
}

@Composable
private fun WidgetStatusCard(state: TodayUiState) {
    val liveSnapshot = state.persistedLiveSnapshot
    val persistedSelection = state.persistedSelection
    Surface(
        shape = RoundedCornerShape(18.dp),
        color = HkPalette.TrafficBlueTint,
        border = BorderStroke(1.dp, HkPalette.TrafficBlue.copy(alpha = 0.35f)),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(
                text = "Android 主畫面小工具（Glance Widget）",
                fontSize = 14.sp,
                fontWeight = FontWeight.ExtraBold,
                color = HkPalette.TrafficBlueDeep,
            )
            val summary = when {
                persistedSelection == null ->
                    "長按主畫面 → 小工具 → 揀「HK CarDash 九巴到站」。先喺上方揀選車站，小工具便會自動同步。"
                liveSnapshot == null ->
                    "已儲存車站：${persistedSelection.route} · ${persistedSelection.stopNameTc}（待取得首次實時快取）"
                else ->
                    "已同步：${liveSnapshot.selection.route} 往${liveSnapshot.selection.destTc}（${liveSnapshot.selection.stopNameTc}），最後實時快取 ${HkTimeFormat.formatClockHms(liveSnapshot.fetchedAtEpochMillis)}。點按小工具可直接開啟此頁更新。"
            }
            Text(
                text = summary,
                fontSize = 12.sp,
                color = HkPalette.DarkInk,
                lineHeight = 18.sp,
            )
        }
    }
}

@Composable
private fun ScopeFooterNote() {
    Text(
        text = "數據來源：九巴／龍運公開數據（DATA.GOV.HK）。本階段先提供九巴實時到站及主畫面小工具；地圖、BLE 車載屏及更多交通卡片將於後續階段加入。",
        fontSize = 11.sp,
        color = HkPalette.MutedInk,
        lineHeight = 16.sp,
        modifier = Modifier.padding(horizontal = 4.dp),
    )
}
