package com.kmai.hkcardash.ui.alerts

import android.Manifest
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material.icons.filled.Place
import androidx.compose.material.icons.outlined.Notifications
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.TextButton
import androidx.compose.material3.TimePicker
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberTimePickerState
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.app.NotificationManagerCompat
import com.kmai.hkcardash.alerts.BusAlertCanonical
import com.kmai.hkcardash.alerts.BusAlertConfig
import com.kmai.hkcardash.alerts.BusAlertNotificationHelper
import com.kmai.hkcardash.alerts.BusAlertNotifyWindow
import com.kmai.hkcardash.alerts.BusAlertRecord
import com.kmai.hkcardash.alerts.BusAlertState
import com.kmai.hkcardash.ui.today.BusAlertArmMode
import com.kmai.hkcardash.domain.HkTimeFormat
import com.kmai.hkcardash.ui.theme.HkPalette
import com.kmai.hkcardash.ui.theme.YaugakDisplayFontFamily
import com.kmai.hkcardash.ui.today.BusAlertSheetUiState

/**
 * Reusable bell pill button used on the Today card and BusMap route ETA cards.
 * Shows armed state ONLY when [record] is server-confirmed armed and not expired.
 */
@Composable
fun BusAlertBellChip(
    record: BusAlertRecord?,
    nowEpochMillis: Long,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val effectiveState = record?.effectiveState(nowEpochMillis)
    val isArmed = effectiveState == BusAlertState.ARMED
    val isSending = effectiveState == BusAlertState.SENDING

    val containerColor = when {
        isArmed -> HkPalette.LiveJade
        isSending -> HkPalette.StaleAmber
        else -> HkPalette.CardCream
    }
    val contentColor = when {
        isArmed || isSending -> Color.White
        else -> HkPalette.DarkInk
    }
    val border = if (isArmed || isSending) {
        null
    } else {
        BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.35f))
    }
    val label = when {
        isArmed && record != null -> "已設 ${record.leadMinutes}分"
        isSending -> "傳送中"
        else -> "提醒"
    }

    val accessibilityLabel = when {
        isArmed && record != null -> "已設定提前 ${record.leadMinutes} 分鐘到站提醒"
        isSending -> "到站提醒傳送中"
        else -> "設定到站提醒"
    }

    Surface(
        shape = RoundedCornerShape(10.dp),
        color = containerColor,
        border = border,
        modifier = modifier
            .minimumInteractiveComponentSize()
            .semantics(mergeDescendants = true) {
                role = Role.Button
                contentDescription = accessibilityLabel
            }
            .clickable(role = Role.Button, onClick = onClick),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 9.dp, vertical = 7.dp),
            horizontalArrangement = Arrangement.Center,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                imageVector = if (isArmed || isSending) Icons.Default.Notifications else Icons.Outlined.Notifications,
                contentDescription = null,
                tint = contentColor,
                modifier = Modifier.size(15.dp),
            )
            Spacer(Modifier.width(4.dp))
            Text(
                text = label,
                color = contentColor,
                fontSize = 12.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/**
 * Compact square bell icon button for dense route-stop rows on BusMap.
 */
@Composable
fun BusAlertBellIconButton(
    record: BusAlertRecord?,
    nowEpochMillis: Long,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val effectiveState = record?.effectiveState(nowEpochMillis)
    val isArmed = effectiveState == BusAlertState.ARMED
    val isSending = effectiveState == BusAlertState.SENDING

    val containerColor = when {
        isArmed -> HkPalette.LiveJade
        isSending -> HkPalette.StaleAmber
        else -> HkPalette.PaleSalmonChip
    }
    val tint = if (isArmed || isSending) Color.White else HkPalette.DarkInk
    val accessibilityLabel = when {
        isArmed -> "已設定到站提醒"
        isSending -> "到站提醒傳送中"
        else -> "設定到站提醒"
    }

    Box(
        modifier = modifier
            .sizeIn(minWidth = 48.dp, minHeight = 48.dp)
            .semantics(mergeDescendants = true) {
                role = Role.Button
                contentDescription = accessibilityLabel
            }
            .clickable(role = Role.Button, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Surface(
            shape = RoundedCornerShape(10.dp),
            color = containerColor,
            border = if (isArmed || isSending) null else BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.3f)),
            modifier = Modifier.size(32.dp),
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(
                    imageVector = if (isArmed || isSending) Icons.Default.Notifications else Icons.Outlined.Notifications,
                    contentDescription = null,
                    tint = tint,
                    modifier = Modifier.size(16.dp),
                )
            }
        }
    }
}

/**
 * Shared one-shot bus arrival alert bottom sheet opened from Today card or BusMap.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BusAlertBottomSheet(
    sheetState: BusAlertSheetUiState,
    config: BusAlertConfig,
    existingRecord: BusAlertRecord?,
    nowEpochMillis: Long,
    onDismiss: () -> Unit,
    onSelectLeadMinutes: (Int) -> Unit,
    onSelectArmMode: (BusAlertArmMode) -> Unit,
    onChangeNotifyEndpoint: (isUntil: Boolean, epochMillis: Long) -> Unit,
    onPermissionResult: (Boolean) -> Unit,
    onConfirmArm: () -> Unit,
    onCancelAlert: () -> Unit,
    onRecheckStatus: () -> Unit = {},
) {
    val target = sheetState.target ?: return
    val context = LocalContext.current
    val modalSheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val scrollState = rememberScrollState()

    val permissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission(),
    ) { granted ->
        onPermissionResult(granted && BusAlertNotificationHelper.canPostNotifications(context))
    }

    val effectiveState = existingRecord?.effectiveState(nowEpochMillis)
    val isArmed = effectiveState == BusAlertState.ARMED
    val isSending = effectiveState == BusAlertState.SENDING
    val isBusy = sheetState.isSubmitting || sheetState.isCancelling || sheetState.isLoadingStatus

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = modalSheetState,
        containerColor = HkPalette.OffWhiteCanvas,
        contentColor = HkPalette.DarkInk,
        shape = RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(scrollState)
                .navigationBarsPadding()
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            // Header
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "單次到站提醒",
                        modifier = Modifier.semantics { heading() },
                        fontFamily = YaugakDisplayFontFamily,
                        fontSize = 20.sp,
                        fontWeight = FontWeight.Black,
                        color = HkPalette.DarkInk,
                    )
                    Text(
                        text = "只提醒下一班實時班次（不包括原定班次），發出後自動結束。",
                        fontSize = 12.sp,
                        color = HkPalette.MutedInk,
                    )
                }
                IconButton(onClick = onDismiss) {
                    Icon(
                        imageVector = Icons.Default.Close,
                        contentDescription = "關閉提醒設定",
                        tint = HkPalette.DarkInk,
                    )
                }
            }

            // Exact Route / Direction / Stop Summary Card
            Surface(
                shape = RoundedCornerShape(16.dp),
                color = HkPalette.PaleSalmonCard,
                border = BorderStroke(1.3.dp, HkPalette.DarkInk),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Surface(
                            shape = RoundedCornerShape(10.dp),
                            color = HkPalette.Vermilion,
                            border = BorderStroke(1.dp, HkPalette.DarkInk),
                        ) {
                            Text(
                                text = target.normalizedRoute,
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 3.dp),
                                fontFamily = YaugakDisplayFontFamily,
                                fontSize = 20.sp,
                                fontWeight = FontWeight.Black,
                                color = Color.White,
                            )
                        }
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = if (target.destTc.isNotBlank()) {
                                    "往 ${target.destTc}"
                                } else {
                                    target.directionLabelTc
                                },
                                fontFamily = YaugakDisplayFontFamily,
                                fontSize = 16.sp,
                                fontWeight = FontWeight.ExtraBold,
                                color = HkPalette.DarkInk,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            val meta = buildString {
                                append("${target.directionLabelTc}（${target.normalizedDirection}）")
                                append(" · 班次 ${target.serviceType}")
                                target.stopSequence?.let { append(" · 第 $it 站") }
                            }
                            Text(
                                text = meta,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = HkPalette.MutedInk,
                            )
                        }
                    }

                    HorizontalDivider(thickness = 1.dp, color = HkPalette.DarkInk.copy(alpha = 0.16f))

                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Default.Place,
                            contentDescription = null,
                            tint = HkPalette.Vermilion,
                            modifier = Modifier.size(16.dp),
                        )
                        Text(
                            text = target.stopNameTc,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Bold,
                            color = HkPalette.DarkInk,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }

            if (sheetState.isLoadingStatus) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(16.dp),
                        strokeWidth = 2.dp,
                        color = HkPalette.TrafficBlue,
                    )
                    Text(
                        text = "正在核對伺服器提醒狀態…",
                        fontSize = 12.sp,
                        color = HkPalette.MutedInk,
                    )
                }
            }

            // Missing build config explicit UI state (no crash)
            if (!config.isFullyConfigured) {
                AlertNoticeBanner(
                    title = "此建置未啟用推送提醒",
                    body = config.missingConfigMessageTc ?: "缺少伺服器網址或 Firebase 設定，無法設定到站提醒。",
                    containerColor = HkPalette.StaleAmberTint,
                    borderColor = HkPalette.StaleAmber.copy(alpha = 0.5f),
                    titleColor = HkPalette.DarkInk,
                )
            }

            // Confirmed server state or preserved stale/terminal state
            if (existingRecord != null && effectiveState != null) {
                ExistingAlertStateBanner(
                    record = existingRecord,
                    effectiveState = effectiveState,
                )
            }

            // Permission denied or disabled notification channel notice with Settings shortcut
            if (sheetState.permissionDenied) {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = HkPalette.StaleAmberTint,
                    border = BorderStroke(1.dp, HkPalette.StaleAmber.copy(alpha = 0.5f)),
                    modifier = Modifier
                        .fillMaxWidth()
                        .semantics { liveRegion = LiveRegionMode.Polite },
                ) {
                    Column(
                        modifier = Modifier.padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            text = "尚未開啟通知權限",
                            fontWeight = FontWeight.Bold,
                            fontSize = 13.sp,
                            color = HkPalette.DarkInk,
                        )
                        Text(
                            text = "香港有格需要通知權限及啟用「巴士到站提醒」通知頻道才能顯示提醒。",
                            fontSize = 12.sp,
                            color = HkPalette.MutedInk,
                        )
                        OutlinedButton(
                            onClick = {
                                val appEnabled = NotificationManagerCompat.from(context).areNotificationsEnabled()
                                val channelDisabled = appEnabled && !BusAlertNotificationHelper.isAlertChannelEnabled(context)
                                val primaryIntent = if (channelDisabled) {
                                    Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).apply {
                                        putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                                        putExtra(Settings.EXTRA_CHANNEL_ID, BusAlertNotificationHelper.CHANNEL_ID)
                                    }
                                } else {
                                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                                        putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                                    }
                                }
                                try {
                                    context.startActivity(primaryIntent)
                                } catch (_: Exception) {
                                    if (channelDisabled) {
                                        val fallbackIntent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                                            putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                                        }
                                        try {
                                            context.startActivity(fallbackIntent)
                                        } catch (_: Exception) {
                                            // Ignore if settings activity is unavailable
                                        }
                                    }
                                }
                            },
                            modifier = Modifier.heightIn(min = 48.dp),
                            shape = RoundedCornerShape(10.dp),
                            border = BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.4f)),
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp),
                        ) {
                            Text(
                                text = "前往通知設定",
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold,
                                color = HkPalette.DarkInk,
                            )
                        }
                    }
                }
            }

            if (sheetState.errorMessage != null && !sheetState.permissionDenied) {
                AlertNoticeBanner(
                    title = "未能完成操作",
                    body = sheetState.errorMessage,
                    containerColor = HkPalette.VermilionSoft,
                    borderColor = HkPalette.Vermilion.copy(alpha = 0.45f),
                    titleColor = HkPalette.VermilionDeep,
                    liveAnnounce = true,
                )
            }

            if (sheetState.infoMessage != null) {
                AlertNoticeBanner(
                    title = "操作已確認",
                    body = sheetState.infoMessage,
                    containerColor = HkPalette.LiveJadeTint,
                    borderColor = HkPalette.LiveJade.copy(alpha = 0.45f),
                    titleColor = HkPalette.LiveJade,
                    liveAnnounce = true,
                )
            }

            if (!isArmed && !isSending) {
                AlertModeSelector(
                    mode = sheetState.armMode,
                    enabled = !isBusy,
                    onSelect = onSelectArmMode,
                )
                if (sheetState.armMode == BusAlertArmMode.SCHEDULED) {
                    val defaults = BusAlertCanonical.nextHalfHourWindow(nowEpochMillis)
                    val fromMillis = sheetState.notifyFromEpochMillis ?: defaults.notifyFromEpochMillis
                    val untilMillis = sheetState.notifyUntilEpochMillis ?: defaults.notifyUntilEpochMillis
                    ScheduledWindowFields(
                        fromEpochMillis = fromMillis,
                        untilEpochMillis = untilMillis,
                        enabled = !isBusy,
                        onChange = onChangeNotifyEndpoint,
                    )
                }
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        text = "預計到站前幾分鐘提醒（預設 5 分鐘）",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        color = HkPalette.DarkInk,
                    )
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .selectableGroup(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        BusAlertCanonical.VALID_LEAD_MINUTES.forEach { minutes ->
                            val selected = sheetState.selectedLeadMinutes == minutes
                            Surface(
                                shape = RoundedCornerShape(12.dp),
                                color = if (selected) HkPalette.DarkInk else HkPalette.CardCream,
                                border = BorderStroke(
                                    width = if (selected) 1.5.dp else 1.dp,
                                    color = if (selected) HkPalette.DarkInk else HkPalette.DarkInk.copy(alpha = 0.35f),
                                ),
                                modifier = Modifier
                                    .weight(1f)
                                    .heightIn(min = 48.dp)
                                    .selectable(
                                        selected = selected,
                                        enabled = !isBusy,
                                        role = Role.RadioButton,
                                        onClick = { onSelectLeadMinutes(minutes) },
                                    ),
                            ) {
                                Box(
                                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 12.dp),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        text = "$minutes 分鐘",
                                        fontFamily = YaugakDisplayFontFamily,
                                        fontSize = 15.sp,
                                        fontWeight = FontWeight.ExtraBold,
                                        textAlign = TextAlign.Center,
                                        color = if (selected) Color.White else HkPalette.DarkInk,
                                    )
                                }
                            }
                        }
                    }
                }
            }

            // Primary action button(s)
            when {
                isArmed -> {
                    Button(
                        onClick = onCancelAlert,
                        enabled = config.isFullyConfigured && !isBusy,
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp),
                        shape = RoundedCornerShape(14.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = HkPalette.Vermilion,
                            contentColor = Color.White,
                        ),
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 13.dp),
                    ) {
                        if (sheetState.isCancelling) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(18.dp),
                                strokeWidth = 2.dp,
                                color = Color.White,
                            )
                            Spacer(Modifier.width(8.dp))
                            Text(
                                text = "正在取消提醒…",
                                fontWeight = FontWeight.ExtraBold,
                                fontSize = 15.sp,
                                textAlign = TextAlign.Center,
                            )
                        } else {
                            Text(
                                text = "取消到站提醒",
                                fontWeight = FontWeight.ExtraBold,
                                fontSize = 15.sp,
                                textAlign = TextAlign.Center,
                            )
                        }
                    }
                }
                isSending -> {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(
                            onClick = onRecheckStatus,
                            enabled = config.isFullyConfigured && !isBusy,
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 48.dp),
                            shape = RoundedCornerShape(14.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = HkPalette.TrafficBlue,
                                contentColor = Color.White,
                            ),
                            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 13.dp),
                        ) {
                            if (sheetState.isLoadingStatus) {
                                CircularProgressIndicator(
                                    modifier = Modifier.size(18.dp),
                                    strokeWidth = 2.dp,
                                    color = Color.White,
                                )
                                Spacer(Modifier.width(8.dp))
                                Text(
                                    text = "正在重新檢查…",
                                    fontWeight = FontWeight.ExtraBold,
                                    fontSize = 15.sp,
                                    textAlign = TextAlign.Center,
                                )
                            } else {
                                Text(
                                    text = "重新檢查",
                                    fontWeight = FontWeight.ExtraBold,
                                    fontSize = 15.sp,
                                    textAlign = TextAlign.Center,
                                )
                            }
                        }
                        OutlinedButton(
                            onClick = onDismiss,
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 48.dp),
                            shape = RoundedCornerShape(14.dp),
                            border = BorderStroke(1.2.dp, HkPalette.DarkInk),
                            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
                        ) {
                            Text(
                                text = "通知傳送中，關閉視窗",
                                fontWeight = FontWeight.Bold,
                                fontSize = 14.sp,
                                textAlign = TextAlign.Center,
                                color = HkPalette.DarkInk,
                            )
                        }
                    }
                }
                else -> {
                    Button(
                        onClick = {
                            if (
                                Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                                !BusAlertNotificationHelper.hasRuntimeNotificationPermission(context)
                            ) {
                                permissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                            } else if (!BusAlertNotificationHelper.canPostNotifications(context)) {
                                onPermissionResult(false)
                            } else {
                                onConfirmArm()
                            }
                        },
                        enabled = config.isFullyConfigured && target.isValidForBackend && !isBusy,
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp),
                        shape = RoundedCornerShape(14.dp),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = HkPalette.TrafficBlue,
                            contentColor = Color.White,
                        ),
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 13.dp),
                    ) {
                        if (sheetState.isSubmitting) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(18.dp),
                                strokeWidth = 2.dp,
                                color = Color.White,
                            )
                            Spacer(Modifier.width(8.dp))
                            Text(
                                text = "正在向伺服器確認…",
                                fontWeight = FontWeight.ExtraBold,
                                fontSize = 15.sp,
                                textAlign = TextAlign.Center,
                            )
                        } else {
                            Icon(
                                imageVector = Icons.Default.Notifications,
                                contentDescription = null,
                                modifier = Modifier.size(18.dp),
                            )
                            Spacer(Modifier.width(6.dp))
                            Text(
                                text = if (sheetState.armMode == BusAlertArmMode.SCHEDULED) {
                                    "設定指定時段（提前 ${sheetState.selectedLeadMinutes} 分鐘）"
                                } else {
                                    "設定單次提醒（提前 ${sheetState.selectedLeadMinutes} 分鐘）"
                                },
                                fontWeight = FontWeight.ExtraBold,
                                fontSize = 15.sp,
                                textAlign = TextAlign.Center,
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun AlertModeSelector(
    mode: BusAlertArmMode,
    enabled: Boolean,
    onSelect: (BusAlertArmMode) -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(
            text = "提醒方式",
            fontSize = 13.sp,
            fontWeight = FontWeight.Bold,
            color = HkPalette.DarkInk,
        )
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .selectableGroup(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            listOf(
                BusAlertArmMode.INSTANT to "即時提醒",
                BusAlertArmMode.SCHEDULED to "指定時段",
            ).forEach { (value, label) ->
                val selected = mode == value
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = if (selected) HkPalette.DarkInk else HkPalette.CardCream,
                    border = BorderStroke(
                        width = if (selected) 1.5.dp else 1.dp,
                        color = if (selected) HkPalette.DarkInk else HkPalette.DarkInk.copy(alpha = 0.35f),
                    ),
                    modifier = Modifier
                        .weight(1f)
                        .heightIn(min = 48.dp)
                        .selectable(
                            selected = selected,
                            enabled = enabled,
                            role = Role.RadioButton,
                            onClick = { onSelect(value) },
                        ),
                ) {
                    Box(
                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 12.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = label,
                            fontFamily = YaugakDisplayFontFamily,
                            fontSize = 15.sp,
                            fontWeight = FontWeight.ExtraBold,
                            textAlign = TextAlign.Center,
                            color = if (selected) Color.White else HkPalette.DarkInk,
                        )
                    }
                }
            }
        }
    }
}

private enum class WindowField { FROM_DATE, FROM_TIME, UNTIL_DATE, UNTIL_TIME }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ScheduledWindowFields(
    fromEpochMillis: Long,
    untilEpochMillis: Long,
    enabled: Boolean,
    onChange: (isUntil: Boolean, epochMillis: Long) -> Unit,
) {
    var picking by remember { mutableStateOf<WindowField?>(null) }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(
            text = "通知時段（香港時間）",
            fontSize = 13.sp,
            fontWeight = FontWeight.Bold,
            color = HkPalette.DarkInk,
        )
        WindowEndpointRow(
            label = "開始",
            epochMillis = fromEpochMillis,
            enabled = enabled,
            onPickDate = { picking = WindowField.FROM_DATE },
            onPickTime = { picking = WindowField.FROM_TIME },
        )
        WindowEndpointRow(
            label = "結束",
            epochMillis = untilEpochMillis,
            enabled = enabled,
            onPickDate = { picking = WindowField.UNTIL_DATE },
            onPickTime = { picking = WindowField.UNTIL_TIME },
        )
        Text(
            text = "開始包括、結束不包括。跨午夜請把結束日期改為翌日。",
            fontSize = 12.sp,
            color = HkPalette.MutedInk,
            lineHeight = 16.sp,
        )
    }

    val active = picking
    if (active == WindowField.FROM_DATE || active == WindowField.UNTIL_DATE) {
        val isUntil = active == WindowField.UNTIL_DATE
        val current = if (isUntil) untilEpochMillis else fromEpochMillis
        val date = BusAlertNotifyWindow.hongKongDate(current)
        val time = BusAlertNotifyWindow.hongKongTime(current)
        val pickerState = rememberDatePickerState(
            initialSelectedDateMillis = BusAlertNotifyWindow.dateToPickerMillis(date),
        )
        DatePickerDialog(
            onDismissRequest = { picking = null },
            confirmButton = {
                TextButton(onClick = {
                    val selected = pickerState.selectedDateMillis
                    if (selected != null) {
                        val pickedDate = BusAlertNotifyWindow.pickerMillisToDate(selected)
                        onChange(
                            isUntil,
                            BusAlertNotifyWindow.combineHongKong(pickedDate, time.hour, time.minute),
                        )
                    }
                    picking = null
                }) { Text("確定") }
            },
            dismissButton = {
                TextButton(onClick = { picking = null }) { Text("取消") }
            },
        ) {
            DatePicker(state = pickerState)
        }
    } else if (active == WindowField.FROM_TIME || active == WindowField.UNTIL_TIME) {
        val isUntil = active == WindowField.UNTIL_TIME
        val current = if (isUntil) untilEpochMillis else fromEpochMillis
        val date = BusAlertNotifyWindow.hongKongDate(current)
        val time = BusAlertNotifyWindow.hongKongTime(current)
        val pickerState = rememberTimePickerState(
            initialHour = time.hour,
            initialMinute = time.minute,
            is24Hour = true,
        )
        DatePickerDialog(
            onDismissRequest = { picking = null },
            confirmButton = {
                TextButton(onClick = {
                    onChange(
                        isUntil,
                        BusAlertNotifyWindow.combineHongKong(date, pickerState.hour, pickerState.minute),
                    )
                    picking = null
                }) { Text("確定") }
            },
            dismissButton = {
                TextButton(onClick = { picking = null }) { Text("取消") }
            },
        ) {
            Box(modifier = Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                TimePicker(state = pickerState)
            }
        }
    }
}

@Composable
private fun WindowEndpointRow(
    label: String,
    epochMillis: Long,
    enabled: Boolean,
    onPickDate: () -> Unit,
    onPickTime: () -> Unit,
) {
    val date = BusAlertNotifyWindow.hongKongDate(epochMillis)
    val time = BusAlertNotifyWindow.hongKongTime(epochMillis)
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = label,
            modifier = Modifier.width(36.dp),
            fontSize = 13.sp,
            fontWeight = FontWeight.Bold,
            color = HkPalette.DarkInk,
        )
        OutlinedButton(
            onClick = onPickDate,
            enabled = enabled,
            modifier = Modifier
                .weight(1.2f)
                .heightIn(min = 48.dp)
                .semantics { contentDescription = "$label 日期，香港時間 ${date.monthValue}月${date.dayOfMonth}日" },
            shape = RoundedCornerShape(12.dp),
            border = BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.35f)),
            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 8.dp),
        ) {
            Text(
                text = "${date.monthValue}月${date.dayOfMonth}日",
                fontSize = 14.sp,
                fontWeight = FontWeight.Bold,
                color = HkPalette.DarkInk,
            )
        }
        OutlinedButton(
            onClick = onPickTime,
            enabled = enabled,
            modifier = Modifier
                .weight(0.8f)
                .heightIn(min = 48.dp)
                .semantics { contentDescription = "$label 時間，香港時間 %02d:%02d".format(time.hour, time.minute) },
            shape = RoundedCornerShape(12.dp),
            border = BorderStroke(1.dp, HkPalette.DarkInk.copy(alpha = 0.35f)),
            contentPadding = PaddingValues(horizontal = 10.dp, vertical = 8.dp),
        ) {
            Text(
                text = "%02d:%02d".format(time.hour, time.minute),
                fontFamily = YaugakDisplayFontFamily,
                fontSize = 15.sp,
                fontWeight = FontWeight.ExtraBold,
                color = HkPalette.DarkInk,
            )
        }
    }
}

@Composable
private fun ExistingAlertStateBanner(
    record: BusAlertRecord,
    effectiveState: BusAlertState,
) {
    val expiryHm = HkTimeFormat.formatClockHm(record.expiresAtEpochMillis)
    val window = record.notifyWindow
    val windowBody = window?.let {
        "通知時段 ${it.summaryTc()}（香港時間，開始包括、結束不包括）。"
    }
    when (effectiveState) {
        BusAlertState.ARMED -> AlertNoticeBanner(
            title = if (window != null) {
                "已設定指定時段 · 提前 ${record.leadMinutes} 分鐘"
            } else {
                "已設定提醒 · 提前 ${record.leadMinutes} 分鐘"
            },
            body = if (window != null) {
                "$windowBody 只提醒時段內第一班符合提前時間的實時班次，最遲於 $expiryHm 結束。"
            } else {
                "伺服器已確認此單次提醒，最遲於 $expiryHm 自動失效；只提醒下一班實時班次。"
            },
            containerColor = HkPalette.LiveJadeTint,
            borderColor = HkPalette.LiveJade.copy(alpha = 0.55f),
            titleColor = HkPalette.LiveJade,
        )
        BusAlertState.SENDING -> AlertNoticeBanner(
            title = "提醒正在傳送中",
            body = "系統正在派發到站通知（提前 ${record.leadMinutes} 分鐘），此時無法取消。",
            containerColor = HkPalette.StaleAmberTint,
            borderColor = HkPalette.StaleAmber.copy(alpha = 0.55f),
            titleColor = HkPalette.StaleAmber,
        )
        BusAlertState.SENT -> AlertNoticeBanner(
            title = "上次提醒已發出",
            body = "先前提前 ${record.leadMinutes} 分鐘的單次提醒已完成；如需監察下一班，可重新設定。",
            containerColor = HkPalette.TrafficBlueTint,
            borderColor = HkPalette.TrafficBlue.copy(alpha = 0.45f),
            titleColor = HkPalette.TrafficBlueDeep,
        )
        BusAlertState.EXPIRED -> AlertNoticeBanner(
            title = "上次提醒已過期",
            body = "先前提前 ${record.leadMinutes} 分鐘的提醒已於 $expiryHm 失效；可重新設定新提醒。",
            containerColor = HkPalette.ExpiredSlateTint,
            borderColor = HkPalette.ExpiredSlate.copy(alpha = 0.45f),
            titleColor = HkPalette.ExpiredSlate,
        )
        BusAlertState.CANCELLED -> AlertNoticeBanner(
            title = "上次提醒已取消",
            body = "此路線車站現時未有進行中的到站提醒，可隨時重新設定。",
            containerColor = HkPalette.WarmStone,
            borderColor = HkPalette.DarkInk.copy(alpha = 0.25f),
            titleColor = HkPalette.DarkInk,
        )
        BusAlertState.FAILED -> AlertNoticeBanner(
            title = "上次提醒傳送失敗",
            body = "先前提前 ${record.leadMinutes} 分鐘的推送未能完成；可重新設定新提醒。",
            containerColor = HkPalette.VermilionSoft,
            borderColor = HkPalette.Vermilion.copy(alpha = 0.45f),
            titleColor = HkPalette.VermilionDeep,
        )
    }
}

@Composable
private fun AlertNoticeBanner(
    title: String,
    body: String,
    containerColor: Color,
    borderColor: Color,
    titleColor: Color,
    liveAnnounce: Boolean = false,
) {
    Surface(
        shape = RoundedCornerShape(14.dp),
        color = containerColor,
        border = BorderStroke(1.dp, borderColor),
        modifier = Modifier
            .fillMaxWidth()
            .then(
                if (liveAnnounce) {
                    Modifier.semantics { liveRegion = LiveRegionMode.Polite }
                } else {
                    Modifier
                }
            ),
    ) {
        Column(
            modifier = Modifier.padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(3.dp),
        ) {
            Text(
                text = title,
                fontWeight = FontWeight.ExtraBold,
                fontSize = 13.sp,
                color = titleColor,
            )
            Text(
                text = body,
                fontSize = 12.sp,
                color = HkPalette.DarkInk,
                lineHeight = 17.sp,
            )
        }
    }
}
