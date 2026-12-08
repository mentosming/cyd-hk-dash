package com.kmai.hkcardash.ui.today

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.kmai.hkcardash.data.kmb.KmbApiClient
import com.kmai.hkcardash.data.kmb.KmbEtaSnapshot
import com.kmai.hkcardash.data.kmb.KmbRouteOption
import com.kmai.hkcardash.data.kmb.KmbRouteStop
import com.kmai.hkcardash.data.kmb.KmbSelection
import com.kmai.hkcardash.data.store.KmbPreferencesStore
import com.kmai.hkcardash.data.store.PersistedKmbState
import com.kmai.hkcardash.domain.EtaEvaluator
import com.kmai.hkcardash.domain.EvaluatedEta
import com.kmai.hkcardash.domain.Freshness
import com.kmai.hkcardash.domain.KmbDeepLink
import com.kmai.hkcardash.domain.KmbDemoFixtures
import com.kmai.hkcardash.widget.KmbWidgetUpdater
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class PickerUiState(
    val isOpen: Boolean = false,
    val isLoadingRoutes: Boolean = false,
    val routesError: String? = null,
    val allRoutes: List<KmbRouteOption> = emptyList(),
    val routeQuery: String = "",
    val selectedRouteCode: String? = null,
    val selectedDirectionOption: KmbRouteOption? = null,
    val isLoadingStops: Boolean = false,
    val stopsError: String? = null,
    val stops: List<KmbRouteStop> = emptyList(),
    val stopQuery: String = "",
) {
    val distinctRouteCodes: List<RouteDirectoryEntry>
        get() {
            val q = routeQuery.trim()
            val grouped = LinkedHashMap<String, MutableList<KmbRouteOption>>()
            for (opt in allRoutes) {
                grouped.getOrPut(opt.route.uppercase()) { mutableListOf() }.add(opt)
            }
            return grouped.entries.mapNotNull { (_, variants) ->
                val primary = variants.firstOrNull { it.normalizedBound == "O" && it.serviceType == "1" }
                    ?: variants.first()
                val matches = q.isEmpty() ||
                    primary.route.contains(q, ignoreCase = true) ||
                    variants.any {
                        it.origTc.contains(q, ignoreCase = true) ||
                            it.destTc.contains(q, ignoreCase = true) ||
                            it.origEn.contains(q, ignoreCase = true) ||
                            it.destEn.contains(q, ignoreCase = true)
                    }
                if (!matches) {
                    null
                } else {
                    RouteDirectoryEntry(
                        route = primary.route,
                        summaryOrigTc = primary.origTc,
                        summaryDestTc = primary.destTc,
                        variantCount = variants.size,
                    )
                }
            }
        }

    val directionsForSelectedRoute: List<KmbRouteOption>
        get() {
            val code = selectedRouteCode ?: return emptyList()
            return allRoutes.filter { it.route.equals(code, ignoreCase = true) }
        }

    val filteredStops: List<KmbRouteStop>
        get() {
            val q = stopQuery.trim()
            if (q.isEmpty()) return stops
            return stops.filter {
                it.nameTc.contains(q, ignoreCase = true) ||
                    it.nameEn.contains(q, ignoreCase = true) ||
                    it.seq.toString() == q
            }
        }
}

data class RouteDirectoryEntry(
    val route: String,
    val summaryOrigTc: String,
    val summaryDestTc: String,
    val variantCount: Int,
)

data class TodayUiState(
    val persistedSelection: KmbSelection? = null,
    val persistedLiveSnapshot: KmbEtaSnapshot? = null,
    val isDemoMode: Boolean = false,
    val demoSnapshot: KmbEtaSnapshot? = null,
    val isRefreshing: Boolean = false,
    val lastErrorMessage: String? = null,
    val nowEpochMillis: Long = System.currentTimeMillis(),
    val picker: PickerUiState = PickerUiState(),
) {
    val activeSnapshot: KmbEtaSnapshot?
        get() = if (isDemoMode) demoSnapshot else persistedLiveSnapshot

    val activeSelection: KmbSelection?
        get() = if (isDemoMode) demoSnapshot?.selection else persistedSelection

    val evaluatedEta: EvaluatedEta?
        get() = activeSnapshot?.let { EtaEvaluator.evaluate(it, nowEpochMillis) }
}

internal fun shouldRefreshOnVisible(
    selection: KmbSelection?,
    liveSnapshot: KmbEtaSnapshot?,
    isDemoMode: Boolean,
    isRefreshInFlight: Boolean,
    nowEpochMillis: Long,
): Boolean {
    if (selection == null || isDemoMode || isRefreshInFlight) return false
    if (liveSnapshot == null || liveSnapshot.isDemo) return true
    if (liveSnapshot.selection.selectionKey != selection.selectionKey) return true
    return EtaEvaluator.evaluate(liveSnapshot, nowEpochMillis).freshness != Freshness.FRESH
}

class TodayViewModel(application: Application) : AndroidViewModel(application) {
    private val store = KmbPreferencesStore(application)
    private val api = KmbApiClient()

    private val _uiState = MutableStateFlow(TodayUiState())
    val uiState: StateFlow<TodayUiState> = _uiState.asStateFlow()

    private val initialPersistenceLoaded = CompletableDeferred<PersistedKmbState>()

    private var refreshJob: Job? = null
    private var selectionCommitJob: Job? = null
    private var routesJob: Job? = null
    private var stopsJob: Job? = null
    private var deepLinkJob: Job? = null

    init {
        observePersistence()
    }

    private fun observePersistence() {
        viewModelScope.launch {
            var didInitialFetch = false
            store.stateFlow.collect { persisted ->
                _uiState.update {
                    it.copy(
                        persistedSelection = persisted.selection,
                        persistedLiveSnapshot = persisted.liveSnapshot,
                        nowEpochMillis = System.currentTimeMillis(),
                    )
                }
                if (!didInitialFetch) {
                    didInitialFetch = true
                    if (persisted.selection != null && !_uiState.value.isDemoMode && !isRefreshInFlight()) {
                        refreshLiveEta(persisted.selection)
                    }
                }
                if (!initialPersistenceLoaded.isCompleted) {
                    initialPersistenceLoaded.complete(persisted)
                }
            }
        }
    }

    suspend fun runForegroundSchedulers() {
        tickClock()
        coroutineScope {
            launch {
                while (true) {
                    delay(CLOCK_TICK_INTERVAL_MS)
                    tickClock()
                }
            }
            launch {
                initialPersistenceLoaded.await()
                val initial = _uiState.value
                val initialSelection = initial.persistedSelection
                if (
                    initialSelection != null &&
                    shouldRefreshOnVisible(
                        selection = initialSelection,
                        liveSnapshot = initial.persistedLiveSnapshot,
                        isDemoMode = initial.isDemoMode,
                        isRefreshInFlight = isRefreshInFlight(initial),
                        nowEpochMillis = System.currentTimeMillis(),
                    )
                ) {
                    refreshLiveEta(initialSelection)
                }
                while (true) {
                    delay(AUTO_REFRESH_INTERVAL_MS)
                    val state = _uiState.value
                    val selection = state.persistedSelection
                    if (selection != null && !state.isDemoMode && !isRefreshInFlight(state)) {
                        refreshLiveEta(selection)
                    }
                }
            }
        }
    }

    private fun tickClock() {
        _uiState.update { it.copy(nowEpochMillis = System.currentTimeMillis()) }
    }

    private fun isRefreshInFlight(state: TodayUiState = _uiState.value): Boolean =
        state.isRefreshing ||
            refreshJob?.isActive == true ||
            selectionCommitJob?.isActive == true

    fun handleDeepLink(payload: KmbDeepLink.Payload) {
        deepLinkJob?.cancel()
        deepLinkJob = viewModelScope.launch {
            // Wait for the first DataStore emission on cold start before deciding
            // whether a persisted selection exists or the picker should open.
            initialPersistenceLoaded.await()

            if (payload.openPicker) {
                openPicker()
                return@launch
            }
            val state = _uiState.value
            val selection = state.persistedSelection
            if (state.isDemoMode) {
                exitDemoModeInternal(refreshIfConfigured = payload.triggerRefresh)
                if (selection == null) {
                    openPicker()
                }
                return@launch
            }
            if (selection == null) {
                openPicker()
            } else if (payload.triggerRefresh && !state.isRefreshing) {
                refreshLiveEta(selection)
            }
        }
    }

    fun refreshNow() {
        val state = _uiState.value
        if (state.isDemoMode) {
            val now = System.currentTimeMillis()
            _uiState.update {
                it.copy(
                    demoSnapshot = KmbDemoFixtures.buildDemoSnapshot(now),
                    nowEpochMillis = now,
                    lastErrorMessage = null,
                )
            }
            return
        }
        val selection = state.persistedSelection ?: return
        refreshLiveEta(selection)
    }

    private fun refreshLiveEta(selection: KmbSelection) {
        refreshJob?.cancel()
        refreshJob = viewModelScope.launch {
            _uiState.update {
                it.copy(
                    isRefreshing = true,
                    lastErrorMessage = null,
                    nowEpochMillis = System.currentTimeMillis(),
                )
            }
            try {
                val snapshot = api.fetchLiveEta(selection)
                val saved = store.saveLiveSnapshot(snapshot)
                if (saved) {
                    KmbWidgetUpdater.updateAll(getApplication())
                    _uiState.update {
                        it.copy(
                            isRefreshing = false,
                            lastErrorMessage = null,
                            nowEpochMillis = System.currentTimeMillis(),
                        )
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (_uiState.value.persistedSelection?.selectionKey == selection.selectionKey) {
                    _uiState.update {
                        it.copy(
                            isRefreshing = false,
                            lastErrorMessage = "無法連接 DATA.GOV.HK 九巴實時數據（${e.message ?: "網絡錯誤"}）",
                            nowEpochMillis = System.currentTimeMillis(),
                        )
                    }
                }
            }
        }
    }

    fun toggleDemoMode() {
        val current = _uiState.value
        if (current.isDemoMode) {
            exitDemoMode()
        } else {
            val now = System.currentTimeMillis()
            _uiState.update {
                it.copy(
                    isDemoMode = true,
                    demoSnapshot = KmbDemoFixtures.buildDemoSnapshot(now),
                    nowEpochMillis = now,
                    lastErrorMessage = null,
                )
            }
        }
    }

    fun exitDemoMode() {
        exitDemoModeInternal(refreshIfConfigured = true)
    }

    private fun exitDemoModeInternal(refreshIfConfigured: Boolean) {
        _uiState.update {
            it.copy(
                isDemoMode = false,
                demoSnapshot = null,
                nowEpochMillis = System.currentTimeMillis(),
            )
        }
        if (refreshIfConfigured) {
            _uiState.value.persistedSelection?.let { refreshLiveEta(it) }
        }
    }

    // MARK: Route / Direction / Stop Picker

    fun openPicker() {
        _uiState.update {
            it.copy(
                picker = it.picker.copy(
                    isOpen = true,
                    selectedRouteCode = null,
                    selectedDirectionOption = null,
                    stops = emptyList(),
                    stopsError = null,
                    stopQuery = "",
                )
            )
        }
        if (_uiState.value.picker.allRoutes.isEmpty()) {
            loadRoutes(forceRefresh = false)
        }
    }

    fun closePicker() {
        stopsJob?.cancel()
        _uiState.update { it.copy(picker = it.picker.copy(isOpen = false)) }
    }

    fun loadRoutes(forceRefresh: Boolean = true) {
        routesJob?.cancel()
        routesJob = viewModelScope.launch {
            _uiState.update {
                it.copy(picker = it.picker.copy(isLoadingRoutes = true, routesError = null))
            }
            try {
                val routes = api.fetchRoutes(forceRefresh = forceRefresh)
                _uiState.update {
                    it.copy(
                        picker = it.picker.copy(
                            isLoadingRoutes = false,
                            allRoutes = routes,
                            routesError = if (routes.isEmpty()) "未找到九巴路線目錄" else null,
                        )
                    )
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _uiState.update {
                    it.copy(
                        picker = it.picker.copy(
                            isLoadingRoutes = false,
                            routesError = "載入九巴路線表失敗（${e.message ?: "網絡錯誤"}）",
                        )
                    )
                }
            }
        }
    }

    fun updateRouteQuery(query: String) {
        _uiState.update { it.copy(picker = it.picker.copy(routeQuery = query)) }
    }

    fun selectRouteCode(routeCode: String) {
        _uiState.update {
            it.copy(
                picker = it.picker.copy(
                    selectedRouteCode = routeCode,
                    selectedDirectionOption = null,
                    stops = emptyList(),
                    stopsError = null,
                    stopQuery = "",
                )
            )
        }
    }

    fun clearSelectedRouteCode() {
        stopsJob?.cancel()
        _uiState.update {
            it.copy(
                picker = it.picker.copy(
                    selectedRouteCode = null,
                    selectedDirectionOption = null,
                    stops = emptyList(),
                    stopsError = null,
                    stopQuery = "",
                )
            )
        }
    }

    fun selectDirectionOption(option: KmbRouteOption) {
        _uiState.update {
            it.copy(
                picker = it.picker.copy(
                    selectedDirectionOption = option,
                    isLoadingStops = true,
                    stopsError = null,
                    stops = emptyList(),
                    stopQuery = "",
                )
            )
        }
        stopsJob?.cancel()
        stopsJob = viewModelScope.launch {
            try {
                val stops = api.fetchStopsForRoute(
                    route = option.route,
                    bound = option.normalizedBound,
                    serviceType = option.serviceType,
                )
                _uiState.update {
                    it.copy(
                        picker = it.picker.copy(
                            isLoadingStops = false,
                            stops = stops,
                            stopsError = if (stops.isEmpty()) "此方向暫無車站資料" else null,
                        )
                    )
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _uiState.update {
                    it.copy(
                        picker = it.picker.copy(
                            isLoadingStops = false,
                            stopsError = "載入車站列表失敗（${e.message ?: "網絡錯誤"}）",
                        )
                    )
                }
            }
        }
    }

    fun clearSelectedDirectionOption() {
        stopsJob?.cancel()
        _uiState.update {
            it.copy(
                picker = it.picker.copy(
                    selectedDirectionOption = null,
                    isLoadingStops = false,
                    stops = emptyList(),
                    stopsError = null,
                    stopQuery = "",
                )
            )
        }
    }

    fun updateStopQuery(query: String) {
        _uiState.update { it.copy(picker = it.picker.copy(stopQuery = query)) }
    }

    fun confirmStopSelection(option: KmbRouteOption, stop: KmbRouteStop) {
        val selection = KmbSelection(
            route = option.route,
            bound = option.normalizedBound,
            serviceType = option.serviceType,
            stopId = stop.stopId,
            stopNameTc = stop.nameTc,
            stopNameEn = stop.nameEn,
            origTc = option.origTc,
            destTc = option.destTc,
            destEn = option.destEn,
        )
        // Cancel any previous in-flight refresh or selection commit BEFORE writing the new selection.
        stopsJob?.cancel()
        refreshJob?.cancel()
        refreshJob = null
        selectionCommitJob?.cancel()
        selectionCommitJob = viewModelScope.launch {
            store.saveSelection(selection)
            KmbWidgetUpdater.updateAll(getApplication())
            _uiState.update {
                it.copy(
                    isDemoMode = false,
                    demoSnapshot = null,
                    isRefreshing = false,
                    lastErrorMessage = null,
                    picker = it.picker.copy(isOpen = false),
                )
            }
            refreshLiveEta(selection)
        }
    }

    private companion object {
        const val CLOCK_TICK_INTERVAL_MS = 10_000L
        const val AUTO_REFRESH_INTERVAL_MS = 60_000L
    }
}
