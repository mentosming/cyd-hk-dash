package com.kmai.hkcardash

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.runtime.getValue
import androidx.compose.ui.graphics.toArgb
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.kmai.hkcardash.domain.KmbDeepLink
import com.kmai.hkcardash.ui.theme.HkCarDashTheme
import com.kmai.hkcardash.ui.theme.HkPalette
import com.kmai.hkcardash.ui.today.TodayScreen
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
                TodayScreen(
                    state = uiState,
                    onRefresh = viewModel::refreshNow,
                    onOpenPicker = viewModel::openPicker,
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
        val payload = KmbDeepLink.parse(rawUri) ?: return
        viewModel.handleDeepLink(payload)
    }
}
