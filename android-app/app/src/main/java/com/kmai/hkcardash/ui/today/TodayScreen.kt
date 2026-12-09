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
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Place
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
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
import com.kmai.hkcardash.data.kmb.KmbRouteOption
import com.kmai.hkcardash.data.kmb.KmbRouteStop
import com.kmai.hkcardash.domain.ComputedArrival
import com.kmai.hkcardash.domain.EtaStatus
import com.kmai.hkcardash.domain.EvaluatedEta
import com.kmai.hkcardash.domain.HkTimeFormat
import com.kmai.hkcardash.ui.alerts.BusAlertBellChip
import com.kmai.hkcardash.ui.components.DoubleDeckerBusArt
import com.kmai.hkcardash.ui.theme.HkPalette
import com.kmai.hkcardash.ui.theme.YaugakDisplayFontFamily

@Composable
fun TodayScreen(
    state: TodayUiState,
    onRefresh: () -> Unit,
    onOpenPicker: () -> Unit,
    onOpenStopOnMap: () -> Unit,
    onOpenAlert: () -> Unit,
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
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier
            .fillMaxSize()
            .background(HkPalette.OffWhiteCanvas),
    ) {
        TodayTopBar(
            isRefreshing = state.isRefreshing,
            canRefresh = state.activeSelection != null,
            isDemoMode = state.isDemoMode,
            onRefresh = onRefresh,
            onOpenPicker = onOpenPicker,
        )

        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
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
                onOpenStopOnMap = onOpenStopOnMap,
                onOpenAlert = onOpenAlert,
                onRefresh = onRefresh,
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
            .statusBarsPadding()
            .padding(start = 20.dp, end = 12.dp, top = 12.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = "今日",
                    fontFamily = YaugakDisplayFontFamily,
                    fontSize = 26.sp,
                    fontWeight = FontWeight.Black,
                    color = HkPalette.DarkInk,
                )
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = if (isDemoMode) HkPalette.DemoInk else HkPalette.PaleSalmonCard,
                    border = if (isDemoMode) null else BorderStroke(1.dp, HkPalette.DarkInk),
                ) {
                    Text(
                        text = if (isDemoMode) "示範預覽" else "香港有格",
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 3.dp),
                        fontFamily = YaugakDisplayFontFamily,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.ExtraBold,
                        color = if (isDemoMode) HkPalette.DemoGold else HkPalette.DarkInk,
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
 * Primary hero station card with the approved 香港有格 pale-salmon bus-board
 * treatment: distinct route badge, separate destination and stop rows, existing
 * double-decker artwork, large ETA + next two departures, true last update,
 * and station task controls (`地圖睇站` / `換站` / `更新`).
 */
@Composable
private fun HeroKmbBusCard(
    state: TodayUiState,
    onCardClick: () -> Unit,
    onPickStop: () -> Unit,
    onOpenStopOnMap: () -> Unit,
    onOpenAlert: () -> Unit,
    onRefresh: () -> Unit,
) {
    val selection = state.activeSelection
    val evaluated = state.evaluatedEta

    Surface(
        shape = RoundedCornerShape(22.dp),
        color = HkPalette.PaleSalmonCard,
        border = BorderStroke(1.5.dp, HkPalette.DarkInk),
        shadowElevation = 2.dp,
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onCardClick),
    ) {
        Column(modifier = Modifier.fillMaxWidth()) {
            // Upper pale-salmon bus-board header: route badge, separate destination & stop, artwork
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 18.dp, end = 12.dp, top = 16.dp, bottom = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    if (selection == null) {
                        Surface(
                            shape = RoundedCornerShape(10.dp),
                            color = HkPalette.Vermilion,
                            border = BorderStroke(1.2.dp, HkPalette.DarkInk),
                        ) {
                            Text(
                                text = "KMB",
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 4.dp),
                                fontFamily = YaugakDisplayFontFamily,
                                fontSize = 24.sp,
                                fontWeight = FontWeight.Black,
                                color = Color.White,
                            )
                        }
                        Spacer(Modifier.height(8.dp))
                        Text(
                            text = "尚未設定今日主站",
                            fontFamily = YaugakDisplayFontFamily,
                            fontSize = 18.sp,
                            fontWeight = FontWeight.ExtraBold,
                            color = HkPalette.DarkInk,
                        )
                        Spacer(Modifier.height(2.dp))
                        Text(
                            text = "揀選九巴路線或於「巴士地圖」按「加到今日」即可同步到站時間",
                            fontSize = 12.sp,
                            color = HkPalette.MutedInk,
                        )
                    } else {
                        // Route badge + direction / demo tags
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Surface(
                                shape = RoundedCornerShape(10.dp),
                                color = HkPalette.Vermilion,
                                border = BorderStroke(1.2.dp, HkPalette.DarkInk),
                            ) {
                                Text(
                                    text = selection.route,
                                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 3.dp),
                                    fontFamily = YaugakDisplayFontFamily,
                                    fontSize = 26.sp,
                                    fontWeight = FontWeight.Black,
                                    color = Color.White,
                                    lineHeight = 28.sp,
                                )
                            }
                            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                HeroMetaTag(
                                    text = "${selection.directionLabelTc} · 班次 ${selection.serviceType}",
                                    containerColor = HkPalette.PaleSalmonChip,
                                    contentColor = HkPalette.DarkInk,
                                )
                                if (state.isDemoMode) {
                                    HeroMetaTag(
                                        text = "示範 · 非實時",
                                        containerColor = HkPalette.DemoInk,
                                        contentColor = HkPalette.DemoGold,
                                    )
                                }
                            }
                        }

                        Spacer(Modifier.height(10.dp))

                        // Separate Destination row
                        Text(
                            text = if (selection.destTc.isNotBlank()) "往 ${selection.destTc}" else selection.directionLabelTc,
                            fontFamily = YaugakDisplayFontFamily,
                            fontSize = 20.sp,
                            fontWeight = FontWeight.ExtraBold,
                            color = HkPalette.DarkInk,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )

                        Spacer(Modifier.height(4.dp))

                        // Separate Stop row with station marker
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Default.Place,
                                contentDescription = null,
                                tint = HkPalette.Vermilion,
                                modifier = Modifier.size(15.dp),
                            )
                            Text(
                                text = selection.stopNameTc,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = HkPalette.DarkInk.copy(alpha = 0.85f),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }

                Spacer(Modifier.width(8.dp))
                DoubleDeckerBusArt()
            }

            HorizontalDivider(thickness = 1.dp, color = HkPalette.DarkInk.copy(alpha = 0.2f))

            // Bus-board ETA band
            val isExpired = evaluated?.status == EtaStatus.EXPIRED
            val bandColor = if (isExpired) HkPalette.ExpiredSlate else HkPalette.PaleSalmonBand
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
                                fontFamily = YaugakDisplayFontFamily,
                                fontSize = 32.sp,
                                fontWeight = FontWeight.Black,
                                color = HkPalette.DarkInk,
                            )
                            Text(
                                text = "點按開始設定實時到站",
                                fontSize = 12.sp,
                                color = HkPalette.MutedInk,
                            )
                        }
                        Surface(
                            shape = RoundedCornerShape(12.dp),
                            color = HkPalette.DarkInk,
                            modifier = Modifier.clickable(onClick = onPickStop),
                        ) {
                            Text(
                                text = "揀選車站",
                                color = Color.White,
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

            // Station task controls bar (Stage B: includes native one-shot alert bell)
            if (selection != null) {
                val canAlert = !state.isDemoMode && !selection.stopId.startsWith("DEMO_")
                val existingAlert = if (canAlert) {
                    state.alertsByTargetKey[selection.selectionKey]
                } else {
                    null
                }
                HorizontalDivider(thickness = 1.dp, color = HkPalette.DarkInk.copy(alpha = 0.2f))
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(HkPalette.PaleSalmonChip)
                        .padding(horizontal = 14.dp, vertical = 9.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Surface(
                        shape = RoundedCornerShape(10.dp),
                        color = HkPalette.DarkInk,
                        modifier = Modifier
                            .weight(1.1f)
                            .clickable(onClick = onOpenStopOnMap),
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 7.dp),
                            horizontalArrangement = Arrangement.Center,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(
                                imageVector = Icons.Default.Place,
                                contentDescription = null,
                                tint = Color.White,
                                modifier = Modifier.size(15.dp),
                            )
                            Spacer(Modifier.width(4.dp))
                            Text(
                                text = "地圖睇站",
                                color = Color.White,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.ExtraBold,
                            )
                        }
                    }

                    if (canAlert) {
                        BusAlertBellChip(
                            record = existingAlert,
                            nowEpochMillis = state.nowEpochMillis,
                            onClick = onOpenAlert,
                            modifier = Modifier.weight(1.05f),
                        )
                    }

                    Surface(
                        shape = RoundedCornerShape(10.dp),
                        color = HkPalette.CardCream,
                        border = BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.35f)),
                        modifier = Modifier
                            .weight(0.75f)
                            .clickable(onClick = onPickStop),
                    ) {
                        Box(
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 7.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                text = "換站",
                                color = HkPalette.DarkInk,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                    }

                    Surface(
                        shape = RoundedCornerShape(10.dp),
                        color = HkPalette.CardCream,
                        border = BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.35f)),
                        modifier = Modifier
                            .weight(0.75f)
                            .clickable(enabled = !state.isRefreshing, onClick = onRefresh),
                    ) {
                        Box(
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 7.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                text = if (state.isRefreshing) "更新中" else "更新",
                                color = HkPalette.TrafficBlueDeep,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                    }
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
    val isExpired = evaluated?.status == EtaStatus.EXPIRED
    val primaryColor = if (isExpired) Color.White else HkPalette.DarkInk
    val secondaryColor = if (isExpired) Color.White.copy(alpha = 0.90f) else HkPalette.MutedInk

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
                            color = HkPalette.DarkInk,
                        )
                        Text(
                            text = "讀取實時班次…",
                            fontFamily = YaugakDisplayFontFamily,
                            fontSize = 22.sp,
                            fontWeight = FontWeight.ExtraBold,
                            color = primaryColor,
                        )
                    }
                }
                evaluated == null -> {
                    Text(
                        text = "未知狀態",
                        fontFamily = YaugakDisplayFontFamily,
                        fontSize = 26.sp,
                        fontWeight = FontWeight.Black,
                        color = primaryColor,
                    )
                    Text(
                        text = "尚未取得實時到站資料，點按重試",
                        fontSize = 12.sp,
                        color = secondaryColor,
                    )
                }
                evaluated.status == EtaStatus.EXPIRED -> {
                    Text(
                        text = "已過期",
                        fontFamily = YaugakDisplayFontFamily,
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
                        fontFamily = YaugakDisplayFontFamily,
                        fontSize = 28.sp,
                        fontWeight = FontWeight.Black,
                        color = primaryColor,
                    )
                    val rmk = evaluated.scheduledRemarks.firstOrNull()?.remarkTc
                        ?.takeIf { it.isNotBlank() } ?: "九巴暫無實時定位班次"
                    Text(
                        text = "$rmk · 更新 ${HkTimeFormat.formatClockHms(evaluated.fetchedAtEpochMillis)}",
                        fontSize = 12.sp,
                        color = secondaryColor,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                evaluated.status == EtaStatus.EMPTY -> {
                    Text(
                        text = "暫無班次",
                        fontFamily = YaugakDisplayFontFamily,
                        fontSize = 28.sp,
                        fontWeight = FontWeight.Black,
                        color = primaryColor,
                    )
                    Text(
                        text = "此方向現時未有即將開出班次 · 更新 ${HkTimeFormat.formatClockHms(evaluated.fetchedAtEpochMillis)}",
                        fontSize = 12.sp,
                        color = secondaryColor,
                    )
                }
                else -> {
                    val primary = evaluated.primaryArrival
                    val arrivalMix = classifyTimedArrivals(evaluated)
                    if (primary != null) {
                        Row(verticalAlignment = Alignment.Bottom) {
                            if (primary.isArriving) {
                                Text(
                                    text = "即將到達",
                                    fontFamily = YaugakDisplayFontFamily,
                                    fontSize = 34.sp,
                                    fontWeight = FontWeight.Black,
                                    color = HkPalette.Vermilion,
                                )
                            } else {
                                Text(
                                    text = primary.minutes.toString(),
                                    fontFamily = YaugakDisplayFontFamily,
                                    fontSize = 46.sp,
                                    fontWeight = FontWeight.Black,
                                    color = HkPalette.Vermilion,
                                    lineHeight = 46.sp,
                                )
                                Spacer(Modifier.width(6.dp))
                                Text(
                                    text = "分鐘",
                                    fontFamily = YaugakDisplayFontFamily,
                                    fontSize = 19.sp,
                                    fontWeight = FontWeight.ExtraBold,
                                    color = HkPalette.DarkInk,
                                    modifier = Modifier.padding(bottom = 5.dp),
                                )
                            }
                            if (primary.isScheduledRemark) {
                                Spacer(Modifier.width(8.dp))
                                HeroMetaTag(
                                    text = "原定班次",
                                    containerColor = HkPalette.PaleSalmonChip,
                                    contentColor = HkPalette.DarkInk,
                                )
                            } else if (!evaluated.isDemo && arrivalMix == TimedArrivalMix.MIXED) {
                                Spacer(Modifier.width(8.dp))
                                HeroMetaTag(
                                    text = "實時",
                                    containerColor = HkPalette.LiveJadeTint,
                                    contentColor = HkPalette.LiveJade,
                                )
                            }
                        }
                    }
                    val statusCaption = heroStatusCaption(evaluated)
                    if (statusCaption.isNotEmpty()) {
                        Text(
                            text = statusCaption,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium,
                            color = if (evaluated.status == EtaStatus.STALE) HkPalette.StaleAmber else secondaryColor,
                        )
                    }
                }
            }
        }

        if (evaluated != null && evaluated.secondaryArrivals.isNotEmpty()) {
            val arrivalMix = classifyTimedArrivals(evaluated)
            Column(
                horizontalAlignment = Alignment.End,
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    text = "下兩班",
                    fontSize = 11.sp,
                    color = secondaryColor,
                    fontWeight = FontWeight.Bold,
                )
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    evaluated.secondaryArrivals.forEach { next ->
                        val chipTag = secondaryChipTag(
                            arrival = next,
                            mix = arrivalMix,
                            isDemo = evaluated.isDemo,
                        )
                        val isScheduledChip = !evaluated.isDemo && next.isScheduledRemark
                        Surface(
                            shape = RoundedCornerShape(10.dp),
                            color = if (isScheduledChip) HkPalette.WarmStone else HkPalette.PaleSalmonChip,
                            border = BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.35f)),
                        ) {
                            Column(
                                modifier = Modifier.padding(horizontal = 9.dp, vertical = 5.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                            ) {
                                Text(
                                    text = if (next.isArriving) "即將" else "${next.minutes} 分",
                                    fontFamily = YaugakDisplayFontFamily,
                                    color = HkPalette.DarkInk,
                                    fontWeight = FontWeight.ExtraBold,
                                    fontSize = 13.sp,
                                )
                                if (chipTag != null) {
                                    Text(
                                        text = chipTag,
                                        fontSize = 9.sp,
                                        fontWeight = FontWeight.Bold,
                                        color = if (isScheduledChip) HkPalette.MutedInk else HkPalette.LiveJade,
                                    )
                                }
                            }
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
                    val arrivalMix = classifyTimedArrivals(evaluated)
                    evaluated.upcoming.forEachIndexed { index, arrival ->
                        ArrivalDetailRow(
                            index = index + 1,
                            arrival = arrival,
                            mix = arrivalMix,
                            isDemo = evaluated.isDemo,
                        )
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
private fun ArrivalDetailRow(
    index: Int,
    arrival: ComputedArrival,
    mix: TimedArrivalMix,
    isDemo: Boolean,
) {
    val rowBadge = arrivalRowBadge(
        arrival = arrival,
        mix = mix,
        isDemo = isDemo,
    )
    val extraRemark = arrival.remarkTc.trim().takeIf { it.isNotEmpty() && it != rowBadge }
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
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    text = "預計 ${HkTimeFormat.formatClockHm(arrival.arrivalEpochMillis)} 到站",
                    fontSize = 14.sp,
                    fontWeight = FontWeight.Bold,
                    color = HkPalette.DarkInk,
                )
                if (rowBadge != null) {
                    val isScheduledRow = arrival.isScheduledRemark
                    Surface(
                        shape = RoundedCornerShape(999.dp),
                        color = if (isScheduledRow) HkPalette.WarmStone else HkPalette.LiveJadeTint,
                    ) {
                        Text(
                            text = rowBadge,
                            modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp),
                            fontSize = 10.sp,
                            fontWeight = FontWeight.Bold,
                            color = if (isScheduledRow) HkPalette.DarkInk else HkPalette.LiveJade,
                        )
                    }
                }
            }
            if (extraRemark != null) {
                Text(
                    text = extraRemark,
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
    val spec = resolveStatusPill(evaluated = evaluated, isRefreshing = isRefreshing)
    val (bg, fg) = when (spec.tone) {
        StatusPillTone.REFRESHING -> HkPalette.TrafficBlueTint to HkPalette.TrafficBlueDeep
        StatusPillTone.LIVE -> HkPalette.LiveJadeTint to HkPalette.LiveJade
        StatusPillTone.SCHEDULED -> HkPalette.WarmStone to HkPalette.DarkInk
        StatusPillTone.STALE -> HkPalette.StaleAmberTint to HkPalette.StaleAmber
        StatusPillTone.EXPIRED -> HkPalette.ExpiredSlateTint to HkPalette.ExpiredSlate
        StatusPillTone.NEUTRAL -> HkPalette.WarmStone to HkPalette.MutedInk
        StatusPillTone.DEMO -> HkPalette.DemoInk to HkPalette.DemoGold
    }
    Surface(
        shape = RoundedCornerShape(999.dp),
        color = bg,
    ) {
        Text(
            text = spec.label,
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
                    "長按主畫面 → 小工具 → 揀「香港有格 九巴到站」。先喺上方揀選車站或於「巴士地圖」按「加到今日」，小工具便會自動同步。"
                liveSnapshot == null ->
                    "今日主站：${persistedSelection.route} · ${persistedSelection.stopNameTc}（待取得首次實時快取）"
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
        text = "數據來源：九巴／龍運公開數據（DATA.GOV.HK）及地政總署 WGS84 地圖。今日主卡與主畫面小工具共用單一預設九巴車站；可於「巴士地圖」瀏覽附近車站、沿線順序及隨時切換今日主站。",
        fontSize = 11.sp,
        color = HkPalette.MutedInk,
        lineHeight = 16.sp,
        modifier = Modifier.padding(horizontal = 4.dp),
    )
}

internal enum class TimedArrivalMix {
    NONE,
    ALL_LIVE,
    ALL_SCHEDULED,
    MIXED,
}

internal enum class StatusPillTone {
    REFRESHING,
    LIVE,
    SCHEDULED,
    STALE,
    EXPIRED,
    NEUTRAL,
    DEMO,
}

internal data class StatusPillSpec(
    val label: String,
    val tone: StatusPillTone,
)

internal fun classifyTimedArrivals(evaluated: EvaluatedEta?): TimedArrivalMix {
    val upcoming = evaluated?.upcoming.orEmpty()
    if (upcoming.isEmpty()) return TimedArrivalMix.NONE
    val scheduledCount = upcoming.count { it.isScheduledRemark }
    return when {
        scheduledCount == 0 -> TimedArrivalMix.ALL_LIVE
        scheduledCount == upcoming.size -> TimedArrivalMix.ALL_SCHEDULED
        else -> TimedArrivalMix.MIXED
    }
}

internal fun heroStatusCaption(evaluated: EvaluatedEta): String = when (evaluated.status) {
    EtaStatus.LIVE -> {
        val updated = HkTimeFormat.formatClockHms(evaluated.fetchedAtEpochMillis)
        when (classifyTimedArrivals(evaluated)) {
            TimedArrivalMix.ALL_SCHEDULED -> "原定班次 · 最後更新 $updated"
            TimedArrivalMix.MIXED -> "實時／原定 · 最後更新 $updated"
            TimedArrivalMix.ALL_LIVE, TimedArrivalMix.NONE -> "實時 · 最後更新 $updated"
        }
    }
    EtaStatus.STALE -> {
        val updated = HkTimeFormat.formatClockHms(evaluated.fetchedAtEpochMillis)
        when (classifyTimedArrivals(evaluated)) {
            TimedArrivalMix.ALL_SCHEDULED -> "原定班次 · 資料可能過時 · 更新 $updated"
            else -> "資料可能過時 · 更新 $updated"
        }
    }
    EtaStatus.DEMO -> "示範數據 · 非實時"
    else -> ""
}

internal fun resolveStatusPill(evaluated: EvaluatedEta?, isRefreshing: Boolean): StatusPillSpec = when {
    isRefreshing -> StatusPillSpec("更新中…", StatusPillTone.REFRESHING)
    evaluated == null -> StatusPillSpec("未知", StatusPillTone.EXPIRED)
    evaluated.status == EtaStatus.LIVE -> when (classifyTimedArrivals(evaluated)) {
        TimedArrivalMix.ALL_SCHEDULED -> StatusPillSpec("原定班次", StatusPillTone.SCHEDULED)
        TimedArrivalMix.MIXED -> StatusPillSpec("實時／原定", StatusPillTone.SCHEDULED)
        TimedArrivalMix.ALL_LIVE, TimedArrivalMix.NONE -> StatusPillSpec("實時", StatusPillTone.LIVE)
    }
    evaluated.status == EtaStatus.STALE -> when (classifyTimedArrivals(evaluated)) {
        TimedArrivalMix.ALL_SCHEDULED -> StatusPillSpec("原定 · 可能過時", StatusPillTone.STALE)
        else -> StatusPillSpec("可能過時", StatusPillTone.STALE)
    }
    evaluated.status == EtaStatus.EXPIRED -> StatusPillSpec("已過期", StatusPillTone.EXPIRED)
    evaluated.status == EtaStatus.TIMETABLE_ONLY -> StatusPillSpec("時間表", StatusPillTone.SCHEDULED)
    evaluated.status == EtaStatus.EMPTY -> StatusPillSpec("暫無班次", StatusPillTone.NEUTRAL)
    evaluated.status == EtaStatus.DEMO -> StatusPillSpec("示範 · 非實時", StatusPillTone.DEMO)
    else -> StatusPillSpec("未知", StatusPillTone.EXPIRED)
}

internal fun secondaryChipTag(
    arrival: ComputedArrival,
    mix: TimedArrivalMix,
    isDemo: Boolean,
): String? {
    if (isDemo) return null
    return when {
        arrival.isScheduledRemark -> "原定"
        mix == TimedArrivalMix.MIXED -> "實時"
        else -> null
    }
}

internal fun arrivalRowBadge(
    arrival: ComputedArrival,
    mix: TimedArrivalMix,
    isDemo: Boolean,
): String? {
    if (isDemo) return null
    return when {
        arrival.isScheduledRemark -> "原定班次"
        mix == TimedArrivalMix.MIXED -> "實時"
        else -> null
    }
}

internal fun glanceWidgetFootnote(evaluated: EvaluatedEta?): String = when {
    evaluated == null -> "點按開啟或按「更新」讀取實時數據"
    evaluated.status == EtaStatus.LIVE -> {
        val updated = HkTimeFormat.formatClockHm(evaluated.fetchedAtEpochMillis)
        when (classifyTimedArrivals(evaluated)) {
            TimedArrivalMix.ALL_SCHEDULED -> "原定班次 · 更新 $updated"
            TimedArrivalMix.MIXED -> "實時／原定 · 更新 $updated"
            TimedArrivalMix.ALL_LIVE, TimedArrivalMix.NONE -> "更新 $updated · DATA.GOV.HK"
        }
    }
    evaluated.status == EtaStatus.STALE -> {
        val updated = HkTimeFormat.formatClockHm(evaluated.fetchedAtEpochMillis)
        when (classifyTimedArrivals(evaluated)) {
            TimedArrivalMix.ALL_SCHEDULED -> "原定班次 · 可能過時 · 更新 $updated"
            else -> "可能過時 · 更新 $updated"
        }
    }
    evaluated.status == EtaStatus.EXPIRED ->
        "更新 ${HkTimeFormat.formatClockHm(evaluated.fetchedAtEpochMillis)} · 請更新"
    evaluated.status == EtaStatus.TIMETABLE_ONLY ->
        "無實時定位 · 更新 ${HkTimeFormat.formatClockHm(evaluated.fetchedAtEpochMillis)}"
    evaluated.status == EtaStatus.EMPTY ->
        "無即將班次 · 更新 ${HkTimeFormat.formatClockHm(evaluated.fetchedAtEpochMillis)}"
    evaluated.status == EtaStatus.DEMO ->
        "示範數據 · 非實時"
    else -> ""
}

internal fun mapSecondaryArrivalsText(evaluated: EvaluatedEta): String {
    if (evaluated.secondaryArrivals.isEmpty()) return ""
    val mix = classifyTimedArrivals(evaluated)
    return evaluated.secondaryArrivals.joinToString(" · ") { next ->
        val base = if (next.isArriving) "即將" else "${next.minutes}分"
        if (mix == TimedArrivalMix.MIXED) {
            if (next.isScheduledRemark) "$base(原定)" else "$base(實時)"
        } else {
            base
        }
    }
}

internal fun mapRouteRemarkText(evaluated: EvaluatedEta): String? {
    val primary = evaluated.primaryArrival
    if (primary != null) {
        val primaryRemark = primary.remarkTc.takeIf { it.isNotBlank() }
            ?: if (primary.isScheduledRemark) "原定班次" else null
        if (primaryRemark != null) return primaryRemark
    }
    return evaluated.scheduledRemarks.firstOrNull()?.let { rmk ->
        rmk.remarkTc.takeIf { it.isNotBlank() } ?: if (rmk.isScheduledRemark) "原定班次" else null
    }
}
