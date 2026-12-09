package com.kmai.hkcardash

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Place
import androidx.compose.material3.Icon
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.NavigationRailItemDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.kmai.hkcardash.domain.KmbDeepLink
import com.kmai.hkcardash.ui.alerts.BusAlertBottomSheet
import com.kmai.hkcardash.ui.map.BusMapTab
import com.kmai.hkcardash.ui.theme.HkCarDashTheme
import com.kmai.hkcardash.ui.theme.HkPalette
import com.kmai.hkcardash.ui.today.AppDestination
import com.kmai.hkcardash.ui.today.TodayScreen
import com.kmai.hkcardash.ui.today.TodayUiState
import com.kmai.hkcardash.ui.today.TodayViewModel
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val viewModel: TodayViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.light(
                scrim = HkPalette.OffWhiteCanvas.toArgb(),
                darkScrim = HkPalette.OffWhiteCanvas.toArgb(),
            ),
            navigationBarStyle = SystemBarStyle.light(
                scrim = HkPalette.OffWhiteCanvas.toArgb(),
                darkScrim = HkPalette.OffWhiteCanvas.toArgb(),
            ),
        )
        if (savedInstanceState == null) {
            dispatchDeepLinkIfPresent(intent)
        }

        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                viewModel.runForegroundSchedulers()
            }
        }

        setContent {
            HkCarDashTheme {
                val uiState by viewModel.uiState.collectAsStateWithLifecycle()
                HkYaugakAdaptiveShell(
                    state = uiState,
                    viewModel = viewModel,
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        dispatchDeepLinkIfPresent(intent)
    }

    private fun dispatchDeepLinkIfPresent(intent: Intent?) {
        val rawUri = intent?.dataString ?: return
        val payload = KmbDeepLink.parse(rawUri, nowEpochMillis = System.currentTimeMillis()) ?: return
        viewModel.handleDeepLink(payload)
    }
}

@Composable
private fun HkYaugakAdaptiveShell(
    state: TodayUiState,
    viewModel: TodayViewModel,
) {
    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .background(HkPalette.OffWhiteCanvas),
    ) {
        val useNavigationRail = maxWidth >= 600.dp

        if (useNavigationRail) {
            Row(modifier = Modifier.fillMaxSize()) {
                NavigationRail(
                    containerColor = HkPalette.CardCream,
                    contentColor = HkPalette.DarkInk,
                    modifier = Modifier
                        .fillMaxHeight()
                        .statusBarsPadding()
                        .navigationBarsPadding(),
                ) {
                    NavigationRailItem(
                        selected = state.activeDestination == AppDestination.TODAY,
                        onClick = { viewModel.selectDestination(AppDestination.TODAY) },
                        icon = { Icon(Icons.Default.Home, contentDescription = "今日") },
                        label = {
                            Text("今日", fontSize = 12.sp, fontWeight = FontWeight.Bold)
                        },
                        colors = NavigationRailItemDefaults.colors(
                            selectedIconColor = HkPalette.Vermilion,
                            selectedTextColor = HkPalette.DarkInk,
                            indicatorColor = HkPalette.PaleSalmonCard,
                            unselectedIconColor = HkPalette.MutedInk,
                            unselectedTextColor = HkPalette.MutedInk,
                        ),
                    )
                    NavigationRailItem(
                        selected = state.activeDestination == AppDestination.MAP,
                        onClick = { viewModel.selectDestination(AppDestination.MAP) },
                        icon = { Icon(Icons.Default.Place, contentDescription = "巴士地圖") },
                        label = {
                            Text("巴士地圖", fontSize = 12.sp, fontWeight = FontWeight.Bold)
                        },
                        colors = NavigationRailItemDefaults.colors(
                            selectedIconColor = HkPalette.Vermilion,
                            selectedTextColor = HkPalette.DarkInk,
                            indicatorColor = HkPalette.PaleSalmonCard,
                            unselectedIconColor = HkPalette.MutedInk,
                            unselectedTextColor = HkPalette.MutedInk,
                        ),
                    )
                }

                Box(
                    modifier = Modifier
                        .width(1.dp)
                        .fillMaxHeight()
                        .background(HkPalette.DarkInk.copy(alpha = 0.16f)),
                )

                DestinationContent(
                    state = state,
                    viewModel = viewModel,
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxHeight()
                        .navigationBarsPadding(),
                )
            }
        } else {
            Scaffold(
                containerColor = HkPalette.OffWhiteCanvas,
                bottomBar = {
                    NavigationBar(
                        containerColor = HkPalette.CardCream,
                        contentColor = HkPalette.DarkInk,
                    ) {
                        NavigationBarItem(
                            selected = state.activeDestination == AppDestination.TODAY,
                            onClick = { viewModel.selectDestination(AppDestination.TODAY) },
                            icon = { Icon(Icons.Default.Home, contentDescription = "今日") },
                            label = {
                                Text("今日", fontSize = 12.sp, fontWeight = FontWeight.Bold)
                            },
                            colors = NavigationBarItemDefaults.colors(
                                selectedIconColor = HkPalette.Vermilion,
                                selectedTextColor = HkPalette.DarkInk,
                                indicatorColor = HkPalette.PaleSalmonCard,
                                unselectedIconColor = HkPalette.MutedInk,
                                unselectedTextColor = HkPalette.MutedInk,
                            ),
                        )
                        NavigationBarItem(
                            selected = state.activeDestination == AppDestination.MAP,
                            onClick = { viewModel.selectDestination(AppDestination.MAP) },
                            icon = { Icon(Icons.Default.Place, contentDescription = "巴士地圖") },
                            label = {
                                Text("巴士地圖", fontSize = 12.sp, fontWeight = FontWeight.Bold)
                            },
                            colors = NavigationBarItemDefaults.colors(
                                selectedIconColor = HkPalette.Vermilion,
                                selectedTextColor = HkPalette.DarkInk,
                                indicatorColor = HkPalette.PaleSalmonCard,
                                unselectedIconColor = HkPalette.MutedInk,
                                unselectedTextColor = HkPalette.MutedInk,
                            ),
                        )
                    }
                },
            ) { innerPadding ->
                DestinationContent(
                    state = state,
                    viewModel = viewModel,
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(bottom = innerPadding.calculateBottomPadding()),
                )
            }
        }
    }
}

@Composable
private fun DestinationContent(
    state: TodayUiState,
    viewModel: TodayViewModel,
    modifier: Modifier = Modifier,
) {
    when (state.activeDestination) {
        AppDestination.TODAY -> {
            TodayScreen(
                state = state,
                onRefresh = viewModel::refreshNow,
                onOpenPicker = viewModel::openPicker,
                onOpenStopOnMap = viewModel::openStopOnMapFromToday,
                onOpenAlert = viewModel::openAlertSheetForToday,
                onToggleDemo = viewModel::toggleDemoMode,
                onExitDemo = viewModel::exitDemoMode,
                onDismissPicker = viewModel::closePicker,
                onRetryRoutes = { viewModel.loadRoutes(forceRefresh = true) },
                onRouteQueryChange = viewModel::updateRouteQuery,
                onSelectRouteCode = viewModel::selectRouteCode,
                onBackToRoutes = viewModel::clearSelectedRouteCode,
                onSelectDirection = viewModel::selectDirectionOption,
                onBackToDirections = viewModel::clearSelectedDirectionOption,
                onStopQueryChange = viewModel::updateStopQuery,
                onSelectStop = viewModel::confirmStopSelection,
                modifier = modifier,
            )
        }
        AppDestination.MAP -> {
            BusMapTab(
                mapState = state.busMap,
                persistedSelection = state.persistedSelection,
                alertsByTargetKey = state.alertsByTargetKey,
                nowEpochMillis = state.nowEpochMillis,
                onSearchQueryChange = viewModel::updateMapSearchQuery,
                onRetryDirectory = { viewModel.ensureMapDirectoryLoaded(forceRefresh = true) },
                onCameraIdle = viewModel::onMapCameraIdle,
                onJumpToPreset = viewModel::jumpMapToPreset,
                onSelectStopId = { stopId -> viewModel.selectMapStopById(stopId, moveCamera = true) },
                onRefreshStopEta = viewModel::refreshSelectedStopEta,
                onClearSelectedStop = viewModel::clearSelectedMapStop,
                onInspectRoute = { routeCode, bound, st ->
                    viewModel.inspectRouteOnMap(
                        routeCode = routeCode,
                        preferredBound = bound,
                        preferredServiceType = st,
                    )
                },
                onSelectRouteDirection = viewModel::selectInspectedRouteDirection,
                onClearInspectedRoute = viewModel::clearInspectedRoute,
                onPinStopRouteToToday = viewModel::pinStopRouteToToday,
                onPinRouteStopToToday = viewModel::pinRouteStopToToday,
                onOpenStopRouteAlert = viewModel::openAlertSheetForStopRoute,
                onOpenRouteStopAlert = viewModel::openAlertSheetForRouteStop,
                onGoToTodayTab = { viewModel.selectDestination(AppDestination.TODAY) },
                consumeKmbFocus = viewModel::consumeKmbExternalFocus,
                modifier = modifier,
            )
        }
    }

    if (state.alertSheet.isOpen) {
        val sheetTargetKey = state.alertSheet.target?.targetKey
        BusAlertBottomSheet(
            sheetState = state.alertSheet,
            config = state.alertConfig,
            existingRecord = sheetTargetKey?.let { state.alertsByTargetKey[it] },
            nowEpochMillis = state.nowEpochMillis,
            onDismiss = viewModel::dismissAlertSheet,
            onSelectLeadMinutes = viewModel::selectAlertLeadMinutes,
            onSelectArmMode = viewModel::selectAlertArmMode,
            onChangeNotifyEndpoint = viewModel::updateAlertNotifyEndpoint,
            onPermissionResult = viewModel::onAlertNotificationPermissionResult,
            onConfirmArm = viewModel::confirmArmAlert,
            onCancelAlert = viewModel::cancelCurrentAlert,
            onRecheckStatus = viewModel::recheckCurrentAlertStatus,
        )
    }
}
