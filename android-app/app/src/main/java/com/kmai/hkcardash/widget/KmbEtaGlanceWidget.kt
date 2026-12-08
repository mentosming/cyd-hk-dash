package com.kmai.hkcardash.widget

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.action.ActionParameters
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.action.ActionCallback
import androidx.glance.appwidget.action.actionRunCallback
import androidx.glance.appwidget.action.actionStartActivity
import androidx.glance.appwidget.cornerRadius
import androidx.glance.appwidget.provideContent
import androidx.glance.appwidget.updateAll
import androidx.glance.background
import androidx.glance.layout.Alignment
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.width
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import com.kmai.hkcardash.MainActivity
import com.kmai.hkcardash.data.kmb.KmbApiClient
import com.kmai.hkcardash.data.kmb.KmbSelection
import com.kmai.hkcardash.data.store.KmbPreferencesStore
import com.kmai.hkcardash.domain.EtaEvaluator
import com.kmai.hkcardash.domain.EtaStatus
import com.kmai.hkcardash.domain.EvaluatedEta
import com.kmai.hkcardash.domain.HkTimeFormat
import com.kmai.hkcardash.domain.KmbDeepLink
import com.kmai.hkcardash.ui.theme.HkPalette
import kotlinx.coroutines.CancellationException

object KmbWidgetUpdater {
    suspend fun updateAll(context: Context) {
        try {
            KmbEtaGlanceWidget().updateAll(context)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // Safe no-op in non-widget or unit environments.
        }
    }
}

class KmbEtaWidgetReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget: GlanceAppWidget = KmbEtaGlanceWidget()
}

class RefreshKmbWidgetAction : ActionCallback {
    override suspend fun onAction(
        context: Context,
        glanceId: GlanceId,
        parameters: ActionParameters,
    ) {
        val store = KmbPreferencesStore(context)
        val selection = store.readCurrent().selection
        if (selection != null) {
            try {
                val snapshot = KmbApiClient().fetchLiveEta(selection)
                store.saveLiveSnapshot(snapshot)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                // Keep existing snapshot; widget re-evaluates staleness/expiry honestly.
            }
        }
        KmbEtaGlanceWidget().updateAll(context)
    }
}

class KmbEtaGlanceWidget : GlanceAppWidget() {
    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val store = KmbPreferencesStore(context)
        val initialState = store.readCurrent()

        provideContent {
            val persisted by store.stateFlow.collectAsState(initial = initialState)
            val selection = persisted.selection
            val now = System.currentTimeMillis()
            val evaluated = persisted.liveSnapshot?.let { EtaEvaluator.evaluate(it, now) }

            val deepLinkUri = if (selection == null) {
                KmbDeepLink.buildUriString(openPicker = true, triggerRefresh = false)
            } else {
                KmbDeepLink.buildUriString(
                    route = selection.route,
                    bound = selection.normalizedBound,
                    serviceType = selection.serviceType,
                    stopId = selection.stopId,
                    openPicker = false,
                    triggerRefresh = true,
                )
            }

            val launchIntent = Intent(Intent.ACTION_VIEW, Uri.parse(deepLinkUri)).apply {
                setClass(context, MainActivity::class.java)
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }

            KmbWidgetContent(
                selection = selection,
                evaluated = evaluated,
                launchIntent = launchIntent,
            )
        }
    }
}

@Composable
private fun KmbWidgetContent(
    selection: KmbSelection?,
    evaluated: EvaluatedEta?,
    launchIntent: Intent,
) {
    val cream = ColorProvider(HkPalette.CardCream)
    val ink = ColorProvider(HkPalette.DarkInk)
    val mutedInk = ColorProvider(HkPalette.MutedInk)
    val vermilion = ColorProvider(HkPalette.Vermilion)
    val expiredSlate = ColorProvider(HkPalette.ExpiredSlate)
    val trafficBlue = ColorProvider(HkPalette.TrafficBlue)
    val white = ColorProvider(Color.White)

    Column(
        modifier = GlanceModifier
            .fillMaxSize()
            .cornerRadius(18.dp)
            .background(cream)
            .clickable(actionStartActivity(launchIntent)),
    ) {
        // Upper cream header
        Row(
            modifier = GlanceModifier
                .fillMaxWidth()
                .padding(start = 14.dp, end = 12.dp, top = 10.dp, bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(modifier = GlanceModifier.defaultWeight()) {
                if (selection == null) {
                    Text(
                        text = "HK CarDash",
                        style = TextStyle(
                            color = vermilion,
                            fontSize = 18.sp,
                            fontWeight = FontWeight.Bold,
                        ),
                        maxLines = 1,
                    )
                    Text(
                        text = "未設定九巴車站",
                        style = TextStyle(
                            color = ink,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.Bold,
                        ),
                        maxLines = 1,
                    )
                } else {
                    Row(verticalAlignment = Alignment.Bottom) {
                        Text(
                            text = selection.route,
                            style = TextStyle(
                                color = vermilion,
                                fontSize = 24.sp,
                                fontWeight = FontWeight.Bold,
                            ),
                            maxLines = 1,
                        )
                        Spacer(GlanceModifier.width(6.dp))
                        Text(
                            text = if (selection.destTc.isNotBlank()) "往${selection.destTc}" else selection.directionLabelTc,
                            style = TextStyle(
                                color = ink,
                                fontSize = 13.sp,
                                fontWeight = FontWeight.Bold,
                            ),
                            maxLines = 1,
                        )
                    }
                    Text(
                        text = selection.stopNameTc,
                        style = TextStyle(
                            color = mutedInk,
                            fontSize = 11.sp,
                        ),
                        maxLines = 1,
                    )
                }
            }

            if (selection != null) {
                Spacer(GlanceModifier.width(6.dp))
                Column(
                    modifier = GlanceModifier
                        .cornerRadius(10.dp)
                        .background(trafficBlue)
                        .clickable(actionRunCallback<RefreshKmbWidgetAction>())
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(
                        text = "更新",
                        style = TextStyle(
                            color = white,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                        ),
                    )
                }
            }
        }

        // Lower vermilion / slate ETA band showing absolute arrival clock times
        // and actual update time (never potentially frozen relative minutes).
        val bandBg = if (evaluated?.status == EtaStatus.EXPIRED) expiredSlate else vermilion
        Column(
            modifier = GlanceModifier
                .fillMaxWidth()
                .defaultWeight()
                .background(bandBg)
                .padding(horizontal = 14.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (selection == null) {
                Text(
                    text = "點按揀選九巴路線",
                    style = TextStyle(
                        color = white,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.Bold,
                    ),
                    maxLines = 1,
                )
                Text(
                    text = "開啟 HK CarDash 同步 DATA.GOV.HK 班次",
                    style = TextStyle(
                        color = white,
                        fontSize = 10.sp,
                    ),
                    maxLines = 1,
                )
            } else {
                val headline = when {
                    evaluated == null -> "待更新"
                    evaluated.status == EtaStatus.EXPIRED -> "已過期"
                    evaluated.status == EtaStatus.TIMETABLE_ONLY -> "按時間表"
                    evaluated.status == EtaStatus.EMPTY -> "暫無班次"
                    else -> {
                        val first = evaluated.primaryArrival
                        if (first == null) {
                            "--:--"
                        } else {
                            "${HkTimeFormat.formatClockHm(first.arrivalEpochMillis)} 到站"
                        }
                    }
                }

                val secondaryText = if (evaluated != null && evaluated.secondaryArrivals.isNotEmpty()) {
                    evaluated.secondaryArrivals.joinToString(" · ") { next ->
                        HkTimeFormat.formatClockHm(next.arrivalEpochMillis)
                    }
                } else {
                    ""
                }

                val footnote = when {
                    evaluated == null -> "點按開啟或按「更新」讀取實時數據"
                    evaluated.status == EtaStatus.LIVE ->
                        "更新 ${HkTimeFormat.formatClockHm(evaluated.fetchedAtEpochMillis)} · DATA.GOV.HK"
                    evaluated.status == EtaStatus.STALE ->
                        "可能過時 · 更新 ${HkTimeFormat.formatClockHm(evaluated.fetchedAtEpochMillis)}"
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

                Row(
                    modifier = GlanceModifier.fillMaxWidth(),
                    verticalAlignment = Alignment.Bottom,
                ) {
                    Text(
                        text = headline,
                        style = TextStyle(
                            color = white,
                            fontSize = 20.sp,
                            fontWeight = FontWeight.Bold,
                        ),
                        maxLines = 1,
                    )
                    if (secondaryText.isNotEmpty()) {
                        Spacer(GlanceModifier.width(8.dp))
                        Text(
                            text = secondaryText,
                            style = TextStyle(
                                color = white,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium,
                            ),
                            maxLines = 1,
                        )
                    }
                }
                Spacer(GlanceModifier.height(2.dp))
                Text(
                    text = footnote,
                    style = TextStyle(
                        color = white,
                        fontSize = 10.sp,
                    ),
                    maxLines = 1,
                )
            }
        }
    }
}
