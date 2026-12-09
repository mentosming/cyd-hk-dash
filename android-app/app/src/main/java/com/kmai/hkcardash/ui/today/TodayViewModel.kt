package com.kmai.hkcardash.ui.today

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.kmai.hkcardash.alerts.BusAlertActionResult
import com.kmai.hkcardash.alerts.BusAlertCanonical
import com.kmai.hkcardash.alerts.BusAlertConfig
import com.kmai.hkcardash.alerts.BusAlertNotifyWindow
import com.kmai.hkcardash.alerts.BusAlertRecord
import com.kmai.hkcardash.alerts.BusAlertRuntime
import com.kmai.hkcardash.alerts.BusAlertTarget
import com.kmai.hkcardash.data.kmb.KmbApiClient
import com.kmai.hkcardash.data.kmb.KmbEtaSnapshot
import com.kmai.hkcardash.data.kmb.KmbRouteOption
import com.kmai.hkcardash.data.kmb.KmbRouteStop
import com.kmai.hkcardash.data.kmb.KmbSelection
import com.kmai.hkcardash.data.kmb.KmbStopEtaSnapshot
import com.kmai.hkcardash.data.kmb.KmbStopInfo
import com.kmai.hkcardash.data.kmb.KmbStopRouteEta
import com.kmai.hkcardash.data.store.KmbPreferencesStore
import com.kmai.hkcardash.data.store.PersistedKmbState
import com.kmai.hkcardash.domain.EtaEvaluator
import com.kmai.hkcardash.domain.EvaluatedEta
import com.kmai.hkcardash.domain.Freshness
import com.kmai.hkcardash.domain.HkGeo
import com.kmai.hkcardash.domain.KmbDeepLink
import com.kmai.hkcardash.domain.KmbDemoFixtures
import com.kmai.hkcardash.domain.NearbyKmbStop
import com.kmai.hkcardash.widget.KmbWidgetUpdater
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicLong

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

enum class AppDestination {
    TODAY,
    MAP,
}

data class MapCameraRequest(
    val lat: Double,
    val lng: Double,
    val zoom: Double = HkGeo.DEFAULT_HK_ZOOM,
    val requestId: Long,
)

data class BusMapUiState(
    val isLoadingDirectory: Boolean = false,
    val directoryError: String? = null,
    val allStops: List<KmbStopInfo> = emptyList(),
    val allRoutes: List<KmbRouteOption> = emptyList(),
    val searchQuery: String = "",
    val cameraCenterLat: Double = HkGeo.DEFAULT_HK_CENTER.lat,
    val cameraCenterLng: Double = HkGeo.DEFAULT_HK_CENTER.lng,
    val cameraRequest: MapCameraRequest? = null,
    val selectedStop: KmbStopInfo? = null,
    val isLoadingStopEta: Boolean = false,
    val stopEtaError: String? = null,
    val stopEtaSnapshot: KmbStopEtaSnapshot? = null,
    val inspectedRouteCode: String? = null,
    val inspectedDirection: KmbRouteOption? = null,
    val isLoadingRouteStops: Boolean = false,
    val routeStopsError: String? = null,
    val routeStops: List<KmbRouteStop> = emptyList(),
    val pinnedFeedbackMessage: String? = null,
    val focusedTargetKey: String? = null,
    val focusedStopSequence: Int? = null,
    /** Bumped when Today or a KMB notification opens the map, so the tab returns to 九巴. */
    val kmbExternalFocusRevision: Long = 0,
) {
    val nearbyStops: List<NearbyKmbStop>
        get() = HkGeo.findNearbyStops(
            allStops = allStops,
            centerLat = cameraCenterLat,
            centerLng = cameraCenterLng,
            maxCount = MAX_MAP_NEARBY_MARKERS,
        )

    val matchingRoutes: List<RouteDirectoryEntry>
        get() {
            val q = searchQuery.trim()
            if (q.isEmpty()) return emptyList()
            val grouped = LinkedHashMap<String, MutableList<KmbRouteOption>>()
            for (opt in allRoutes) {
                grouped.getOrPut(opt.route.uppercase()) { mutableListOf() }.add(opt)
            }
            return grouped.entries.mapNotNull { (_, variants) ->
                val primary = variants.firstOrNull { it.normalizedBound == "O" && it.serviceType == "1" }
                    ?: variants.first()
                val matches = primary.route.contains(q, ignoreCase = true) ||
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
            }.take(24)
        }

    val matchingStops: List<NearbyKmbStop>
        get() {
            val q = searchQuery.trim()
            if (q.isEmpty()) return emptyList()
            return allStops.asSequence()
                .filter { stop ->
                    stop.nameTc.contains(q, ignoreCase = true) ||
                        stop.nameEn.contains(q, ignoreCase = true) ||
                        stop.stopId.contains(q, ignoreCase = true)
                }
                .map { stop ->
                    val dist = if (stop.lat != null && stop.lng != null) {
                        HkGeo.haversineMeters(cameraCenterLat, cameraCenterLng, stop.lat, stop.lng)
                    } else {
                        Double.MAX_VALUE
                    }
                    NearbyKmbStop(stop = stop, distanceMeters = dist)
                }
                .sortedBy { it.distanceMeters }
                .take(30)
                .toList()
        }

    val directionsForInspectedRoute: List<KmbRouteOption>
        get() {
            val code = inspectedRouteCode ?: return emptyList()
            return allRoutes.filter { it.route.equals(code, ignoreCase = true) }
        }

    companion object {
        const val MAX_MAP_NEARBY_MARKERS = 80
    }
}

enum class BusAlertArmMode {
    INSTANT,
    SCHEDULED,
}

data class BusAlertSheetUiState(
    val target: BusAlertTarget? = null,
    val selectedLeadMinutes: Int = BusAlertCanonical.DEFAULT_LEAD_MINUTES,
    val armMode: BusAlertArmMode = BusAlertArmMode.INSTANT,
    val notifyFromEpochMillis: Long? = null,
    val notifyUntilEpochMillis: Long? = null,
    val isLoadingStatus: Boolean = false,
    val isSubmitting: Boolean = false,
    val isCancelling: Boolean = false,
    val permissionDenied: Boolean = false,
    val errorMessage: String? = null,
    val infoMessage: String? = null,
) {
    val isOpen: Boolean
        get() = target != null
}

data class TodayUiState(
    val activeDestination: AppDestination = AppDestination.TODAY,
    val persistedSelection: KmbSelection? = null,
    val persistedLiveSnapshot: KmbEtaSnapshot? = null,
    val isDemoMode: Boolean = false,
    val demoSnapshot: KmbEtaSnapshot? = null,
    val isRefreshing: Boolean = false,
    val lastErrorMessage: String? = null,
    val nowEpochMillis: Long = System.currentTimeMillis(),
    val picker: PickerUiState = PickerUiState(),
    val busMap: BusMapUiState = BusMapUiState(),
    val alertsByTargetKey: Map<String, BusAlertRecord> = emptyMap(),
    val alertConfig: BusAlertConfig = BusAlertConfig.fromBuildConfig(),
    val alertSheet: BusAlertSheetUiState = BusAlertSheetUiState(),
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

internal fun BusMapUiState.transitionSelectedStop(
    stop: KmbStopInfo,
    moveCamera: Boolean,
    cameraRequest: MapCameraRequest?,
    clearSearchQuery: Boolean = false,
): BusMapUiState {
    val matchingSnapshot = matchingStopEtaSnapshot(selectedStop = stop, snapshot = stopEtaSnapshot)
    return copy(
        searchQuery = if (clearSearchQuery) "" else searchQuery,
        selectedStop = stop,
        isLoadingStopEta = false,
        stopEtaError = null,
        stopEtaSnapshot = matchingSnapshot,
        cameraCenterLat = if (moveCamera && stop.lat != null) stop.lat else cameraCenterLat,
        cameraCenterLng = if (moveCamera && stop.lng != null) stop.lng else cameraCenterLng,
        cameraRequest = cameraRequest,
        pinnedFeedbackMessage = null,
    )
}

internal fun matchingStopEtaSnapshot(
    selectedStop: KmbStopInfo?,
    snapshot: KmbStopEtaSnapshot?,
): KmbStopEtaSnapshot? {
    val selectedStopId = selectedStop?.stopId?.trim().orEmpty()
    if (selectedStopId.isEmpty() || snapshot == null) return null
    return snapshot.takeIf { it.stopId.trim() == selectedStopId }
}

internal fun shouldApplyStopEtaResult(
    currentSelectedStopId: String?,
    targetStopId: String,
    currentSelectionGeneration: Long,
    expectedSelectionGeneration: Long,
    currentRequestId: Long,
    requestId: Long,
): Boolean =
    currentSelectedStopId == targetStopId &&
        currentSelectionGeneration == expectedSelectionGeneration &&
        currentRequestId == requestId

internal fun canApplyLateStopResolution(
    currentSelectedStopId: String?,
    targetStopId: String,
    currentGeneration: Long,
    targetGeneration: Long,
): Boolean =
    currentSelectedStopId == targetStopId &&
        currentGeneration == targetGeneration

internal fun canApplyLateExactRouteFocus(
    currentSelectedStopId: String?,
    targetStopId: String,
    currentStopGeneration: Long,
    targetStopGeneration: Long,
    currentRouteGeneration: Long,
    targetRouteGeneration: Long,
    currentSearchGeneration: Long,
    targetSearchGeneration: Long,
    currentSearchQuery: String,
): Boolean =
    canApplyLateStopResolution(
        currentSelectedStopId = currentSelectedStopId,
        targetStopId = targetStopId,
        currentGeneration = currentStopGeneration,
        targetGeneration = targetStopGeneration,
    ) &&
        currentRouteGeneration == targetRouteGeneration &&
        currentSearchGeneration == targetSearchGeneration &&
        currentSearchQuery.isBlank()

internal data class RouteDirectionResolution(
    val option: KmbRouteOption?,
    val errorMessage: String?,
)

internal fun resolveRouteDirectionOption(
    allRoutes: List<KmbRouteOption>,
    routeCode: String,
    preferredBound: String?,
    preferredServiceType: String?,
    requireExactMatch: Boolean,
): RouteDirectionResolution {
    val normalizedCode = routeCode.trim().uppercase()
    val normalizedBound = preferredBound?.trim()?.uppercase()?.takeIf { it == "O" || it == "I" }
    val normalizedServiceType = preferredServiceType?.trim()?.takeIf { it.isNotEmpty() }
    val options = allRoutes.filter { it.route.equals(normalizedCode, ignoreCase = true) }

    val exactMatch = options.firstOrNull { opt ->
        (normalizedBound == null || opt.normalizedBound == normalizedBound) &&
            (normalizedServiceType == null || opt.serviceType == normalizedServiceType)
    }
    if (exactMatch != null) {
        return RouteDirectionResolution(option = exactMatch, errorMessage = null)
    }
    if (requireExactMatch) {
        val detail = buildList {
            normalizedBound?.let { add(BusAlertCanonical.directionLabelTc(it)) }
            normalizedServiceType?.let { add("班次 $it") }
        }.joinToString(" · ")
        val message = if (detail.isNotEmpty()) {
            "找不到路線 $normalizedCode（$detail）的準確資料，已保留目前車站。"
        } else {
            "找不到路線 $normalizedCode 的準確資料，已保留目前車站。"
        }
        return RouteDirectionResolution(option = null, errorMessage = message)
    }
    val fallback = options.firstOrNull { it.normalizedBound == "O" && it.serviceType == "1" }
        ?: options.firstOrNull()
    return RouteDirectionResolution(option = fallback, errorMessage = null)
}

internal fun canPinStopRouteToToday(
    stopRoute: KmbStopRouteEta,
    stop: KmbStopInfo,
    currentSelectedStop: KmbStopInfo?,
    currentStopEtaSnapshot: KmbStopEtaSnapshot?,
): Boolean {
    val routeStopId = stopRoute.stopId.trim()
    val stopId = stop.stopId.trim()
    if (routeStopId.isEmpty() || stopId.isEmpty()) return false
    if (routeStopId != stopId) return false
    if (currentSelectedStop?.stopId?.trim() != stopId) return false
    if (currentStopEtaSnapshot?.stopId?.trim() != stopId) return false
    return true
}

class TodayViewModel(application: Application) : AndroidViewModel(application) {
    private val store = KmbPreferencesStore(application)
    private val api = KmbApiClient()
    private val alertRepository = BusAlertRuntime.repository(application)

    private val _uiState = MutableStateFlow(
        TodayUiState(
            alertsByTargetKey = alertRepository.alertsByTargetKey.value,
            alertConfig = alertRepository.config,
        )
    )
    val uiState: StateFlow<TodayUiState> = _uiState.asStateFlow()
    private var appliedKmbExternalFocusRevision = 0L

    /** Consume a map focus only once, including when the user leaves and reopens the tab. */
    fun consumeKmbExternalFocus(revision: Long): Boolean {
        if (revision <= appliedKmbExternalFocusRevision) return false
        appliedKmbExternalFocusRevision = revision
        return true
    }

    private val initialPersistenceLoaded = CompletableDeferred<PersistedKmbState>()

    private var refreshJob: Job? = null
    private var selectionCommitJob: Job? = null
    private var routesJob: Job? = null
    private var stopsJob: Job? = null
    private var deepLinkJob: Job? = null
    private var mapDirectoryJob: Job? = null
    private var mapStopEtaJob: Job? = null
    private var mapRouteStopsJob: Job? = null
    private var alertReconcileJob: Job? = null
    private var alertActionJob: Job? = null
    private val cameraRequestCounter = AtomicLong(1L)
    private val stopSelectionGeneration = AtomicLong(0L)
    private val stopEtaRequestCounter = AtomicLong(0L)
    private val routeInspectionGeneration = AtomicLong(0L)
    private val searchQueryGeneration = AtomicLong(0L)

    init {
        observePersistence()
        observeAlerts()
        viewModelScope.launch {
            alertRepository.hydrate()
        }
    }

    private fun observeAlerts() {
        viewModelScope.launch {
            alertRepository.alertsByTargetKey.collect { alerts ->
                _uiState.update {
                    it.copy(
                        alertsByTargetKey = alerts,
                        nowEpochMillis = System.currentTimeMillis(),
                    )
                }
            }
        }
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
                alertRepository.hydrate()
                if (alertRepository.config.isFullyConfigured) {
                    alertRepository.reconcileForegroundAlerts(forceSendingPoll = false)
                    while (alertRepository.hasPendingForegroundReconcileWork()) {
                        delay(ALERT_RECONCILE_POLL_INTERVAL_MS)
                        alertRepository.reconcileForegroundAlerts(forceSendingPoll = false)
                    }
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
                    val mapSelectionGen = stopSelectionGeneration.get()
                    val latestState = _uiState.value
                    val selectedMapStop = latestState.busMap.selectedStop
                    if (
                        latestState.activeDestination == AppDestination.MAP &&
                        selectedMapStop != null &&
                        !latestState.busMap.isLoadingStopEta &&
                        mapSelectionGen == stopSelectionGeneration.get()
                    ) {
                        fetchMapStopEta(
                            stopId = selectedMapStop.stopId,
                            expectedGeneration = mapSelectionGen,
                        )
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

            if (payload.destination == KmbDeepLink.Destination.MAP) {
                handleMapAlertDeepLink(payload)
                return@launch
            }

            _uiState.update { it.copy(activeDestination = AppDestination.TODAY) }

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

    private fun handleMapAlertDeepLink(payload: KmbDeepLink.Payload) {
        val now = System.currentTimeMillis()
        if (payload.isExpiredAlert(now)) {
            return
        }
        val route = BusAlertCanonical.normalizeRoute(payload.route) ?: return
        val bound = BusAlertCanonical.normalizeDirection(payload.bound) ?: return
        val serviceType = BusAlertCanonical.normalizeServiceType(payload.serviceType) ?: return
        val stopId = BusAlertCanonical.normalizeStopId(payload.stopId) ?: return

        openExactStopAndRouteOnMap(
            stopId = stopId,
            route = route,
            bound = bound,
            serviceType = serviceType.toString(),
            stopSequence = payload.stopSequence,
            fallbackStopNameTc = stopId,
            fallbackStopNameEn = "",
        )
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
        commitSelectionToToday(selection = selection, closePicker = true, feedbackMessage = null)
    }

    private fun commitSelectionToToday(
        selection: KmbSelection,
        closePicker: Boolean,
        feedbackMessage: String?,
    ) {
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
                    picker = if (closePicker) it.picker.copy(isOpen = false) else it.picker,
                    busMap = if (feedbackMessage != null) {
                        it.busMap.copy(pinnedFeedbackMessage = feedbackMessage)
                    } else {
                        it.busMap
                    },
                )
            }
            refreshLiveEta(selection)
        }
    }

    // MARK: Navigation & Bus Map

    fun selectDestination(destination: AppDestination) {
        _uiState.update {
            it.copy(
                activeDestination = destination,
                busMap = it.busMap.copy(pinnedFeedbackMessage = null),
            )
        }
        if (destination == AppDestination.MAP) {
            ensureMapDirectoryLoaded(forceRefresh = false)
        }
    }

    fun openStopOnMapFromToday() {
        val state = _uiState.value
        val selection = state.activeSelection
        _uiState.update {
            it.copy(
                activeDestination = AppDestination.MAP,
                busMap = it.busMap.copy(
                    pinnedFeedbackMessage = null,
                    kmbExternalFocusRevision = it.busMap.kmbExternalFocusRevision + 1,
                ),
            )
        }

        // Demo fixture uses a synthetic stop ID; open map and filter by its route instead.
        if (selection == null || state.isDemoMode || selection.stopId.startsWith("DEMO_")) {
            ensureMapDirectoryLoaded(forceRefresh = false)
            if (selection != null) {
                updateMapSearchQuery(selection.route)
            }
            return
        }

        openExactStopAndRouteOnMap(
            stopId = selection.stopId,
            route = selection.route,
            bound = selection.normalizedBound,
            serviceType = selection.serviceType,
            fallbackStopNameTc = selection.stopNameTc,
            fallbackStopNameEn = selection.stopNameEn,
        )
    }

    private fun openExactStopAndRouteOnMap(
        stopId: String,
        route: String,
        bound: String,
        serviceType: String,
        stopSequence: Int? = null,
        fallbackStopNameTc: String,
        fallbackStopNameEn: String,
    ) {
        val state = _uiState.value
        val targetStopId = stopId.trim().uppercase()
        val normalizedServiceType = BusAlertCanonical.normalizeServiceType(serviceType) ?: 1
        val targetKey = BusAlertCanonical.canonicalTargetKey(
            route = route,
            direction = bound,
            serviceType = normalizedServiceType,
            stopId = targetStopId,
        )
        val normalizedSeq = stopSequence?.takeIf { it >= 1 }
        val cached = api.cachedStop(targetStopId)
            ?: state.busMap.allStops.firstOrNull { it.stopId.equals(targetStopId, ignoreCase = true) }
        val placeholderStop = cached ?: KmbStopInfo(
            stopId = targetStopId,
            nameTc = fallbackStopNameTc,
            nameEn = fallbackStopNameEn,
        )

        val targetGeneration = stopSelectionGeneration.incrementAndGet()
        val targetRouteGeneration = routeInspectionGeneration.incrementAndGet()
        val targetSearchGeneration = searchQueryGeneration.incrementAndGet()
        mapStopEtaJob?.cancel()
        mapStopEtaJob = null

        _uiState.update { current ->
            val camReq = if (placeholderStop.lat != null && placeholderStop.lng != null) {
                nextCameraRequest(placeholderStop.lat, placeholderStop.lng, zoom = 16.6)
            } else {
                current.busMap.cameraRequest
            }
            current.copy(
                activeDestination = AppDestination.MAP,
                isDemoMode = false,
                demoSnapshot = null,
                busMap = current.busMap.transitionSelectedStop(
                    stop = placeholderStop,
                    moveCamera = true,
                    cameraRequest = camReq,
                    clearSearchQuery = true,
                ).copy(
                    focusedTargetKey = targetKey,
                    focusedStopSequence = normalizedSeq,
                    kmbExternalFocusRevision = current.busMap.kmbExternalFocusRevision + 1,
                )
            )
        }

        fetchMapStopEta(stopId = targetStopId, expectedGeneration = targetGeneration)

        mapDirectoryJob?.cancel()
        mapDirectoryJob = viewModelScope.launch {
            loadMapDirectoryInternal(forceRefresh = false)
            if (
                !canApplyLateStopResolution(
                    currentSelectedStopId = _uiState.value.busMap.selectedStop?.stopId,
                    targetStopId = targetStopId,
                    currentGeneration = stopSelectionGeneration.get(),
                    targetGeneration = targetGeneration,
                )
            ) {
                return@launch
            }
            val resolved = api.cachedStop(targetStopId)
                ?: _uiState.value.busMap.allStops.firstOrNull { it.stopId.equals(targetStopId, ignoreCase = true) }
            var stillCurrent = true
            if (resolved != null) {
                _uiState.update { current ->
                    if (
                        !canApplyLateStopResolution(
                            currentSelectedStopId = current.busMap.selectedStop?.stopId,
                            targetStopId = targetStopId,
                            currentGeneration = stopSelectionGeneration.get(),
                            targetGeneration = targetGeneration,
                        )
                    ) {
                        stillCurrent = false
                        current
                    } else {
                        val camReq = if (resolved.lat != null && resolved.lng != null) {
                            nextCameraRequest(resolved.lat, resolved.lng, zoom = 16.6)
                        } else {
                            current.busMap.cameraRequest
                        }
                        current.copy(
                            busMap = current.busMap.copy(
                                selectedStop = resolved,
                                cameraCenterLat = resolved.lat ?: current.busMap.cameraCenterLat,
                                cameraCenterLng = resolved.lng ?: current.busMap.cameraCenterLng,
                                cameraRequest = camReq,
                            )
                        )
                    }
                }
            }
            val latestMap = _uiState.value.busMap
            if (
                !stillCurrent ||
                !canApplyLateExactRouteFocus(
                    currentSelectedStopId = latestMap.selectedStop?.stopId,
                    targetStopId = targetStopId,
                    currentStopGeneration = stopSelectionGeneration.get(),
                    targetStopGeneration = targetGeneration,
                    currentRouteGeneration = routeInspectionGeneration.get(),
                    targetRouteGeneration = targetRouteGeneration,
                    currentSearchGeneration = searchQueryGeneration.get(),
                    targetSearchGeneration = targetSearchGeneration,
                    currentSearchQuery = latestMap.searchQuery,
                )
            ) {
                return@launch
            }
            applyInspectedRouteOnMap(
                routeCode = route,
                preferredBound = bound,
                preferredServiceType = serviceType,
                preserveSelectedStop = true,
                requireExactMatch = true,
                clearSearchQuery = false,
            )
        }
    }

    fun ensureMapDirectoryLoaded(forceRefresh: Boolean = false) {
        val mapState = _uiState.value.busMap
        if (!forceRefresh && mapState.allStops.isNotEmpty() && mapState.allRoutes.isNotEmpty()) {
            return
        }
        if (mapDirectoryJob?.isActive == true && !forceRefresh) return
        mapDirectoryJob?.cancel()
        mapDirectoryJob = viewModelScope.launch {
            loadMapDirectoryInternal(forceRefresh = forceRefresh)
        }
    }

    private suspend fun loadMapDirectoryInternal(forceRefresh: Boolean) {
        _uiState.update {
            it.copy(
                busMap = it.busMap.copy(
                    isLoadingDirectory = true,
                    directoryError = null,
                )
            )
        }
        try {
            val (stops, routes) = coroutineScope {
                val stopsDeferred = async { api.fetchAllStops(forceRefresh = forceRefresh) }
                val routesDeferred = async { api.fetchRoutes(forceRefresh = forceRefresh) }
                Pair(stopsDeferred.await(), routesDeferred.await())
            }
            _uiState.update { current ->
                val updatedSelected = current.busMap.selectedStop?.let { sel ->
                    stops.firstOrNull { it.stopId == sel.stopId } ?: sel
                }
                current.copy(
                    picker = if (current.picker.allRoutes.isEmpty()) {
                        current.picker.copy(allRoutes = routes)
                    } else {
                        current.picker
                    },
                    busMap = current.busMap.copy(
                        isLoadingDirectory = false,
                        directoryError = if (stops.isEmpty()) "未找到九巴車站座標目錄" else null,
                        allStops = stops,
                        allRoutes = routes,
                        selectedStop = updatedSelected,
                    ),
                )
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            _uiState.update {
                it.copy(
                    busMap = it.busMap.copy(
                        isLoadingDirectory = false,
                        directoryError = "載入九巴車站及路線目錄失敗（${e.message ?: "網絡錯誤"}）",
                    )
                )
            }
        }
    }

    fun updateMapSearchQuery(query: String) {
        searchQueryGeneration.incrementAndGet()
        _uiState.update {
            it.copy(
                busMap = it.busMap.copy(
                    searchQuery = query,
                    pinnedFeedbackMessage = null,
                )
            )
        }
    }

    fun onMapCameraIdle(lat: Double, lng: Double) {
        if (!lat.isFinite() || !lng.isFinite()) return
        _uiState.update {
            it.copy(
                busMap = it.busMap.copy(
                    cameraCenterLat = lat,
                    cameraCenterLng = lng,
                )
            )
        }
    }

    fun jumpMapToPreset(lat: Double, lng: Double, zoom: Double = HkGeo.DEFAULT_HK_ZOOM) {
        val req = nextCameraRequest(lat, lng, zoom)
        _uiState.update {
            it.copy(
                busMap = it.busMap.copy(
                    cameraCenterLat = lat,
                    cameraCenterLng = lng,
                    cameraRequest = req,
                    pinnedFeedbackMessage = null,
                )
            )
        }
    }

    fun selectMapStopById(stopId: String, moveCamera: Boolean = true) {
        val trimmed = stopId.trim()
        if (trimmed.isEmpty()) return
        val mapState = _uiState.value.busMap
        val resolved = api.cachedStop(trimmed)
            ?: mapState.allStops.firstOrNull { it.stopId == trimmed }
            ?: mapState.routeStops.firstOrNull { it.stopId == trimmed }?.let { rs ->
                KmbStopInfo(
                    stopId = rs.stopId,
                    nameTc = rs.nameTc,
                    nameEn = rs.nameEn,
                    lat = rs.lat,
                    lng = rs.lng,
                )
            }
            ?: return

        val selectionGeneration = stopSelectionGeneration.incrementAndGet()
        mapStopEtaJob?.cancel()
        mapStopEtaJob = null

        _uiState.update { current ->
            val camReq = if (moveCamera && resolved.lat != null && resolved.lng != null) {
                nextCameraRequest(resolved.lat, resolved.lng, zoom = 16.5)
            } else {
                current.busMap.cameraRequest
            }
            current.copy(
                busMap = current.busMap.transitionSelectedStop(
                    stop = resolved,
                    moveCamera = moveCamera,
                    cameraRequest = camReq,
                    clearSearchQuery = false,
                ).copy(
                    focusedTargetKey = null,
                    focusedStopSequence = null,
                )
            )
        }
        fetchMapStopEta(stopId = resolved.stopId, expectedGeneration = selectionGeneration)
    }

    fun refreshSelectedStopEta() {
        val selectionGeneration = stopSelectionGeneration.get()
        val stopId = _uiState.value.busMap.selectedStop?.stopId ?: return
        if (selectionGeneration != stopSelectionGeneration.get()) return
        fetchMapStopEta(stopId = stopId, expectedGeneration = selectionGeneration)
    }

    private fun fetchMapStopEta(
        stopId: String,
        expectedGeneration: Long = stopSelectionGeneration.get(),
    ) {
        val requestId = stopEtaRequestCounter.incrementAndGet()
        mapStopEtaJob?.cancel()
        _uiState.update { current ->
            if (
                !shouldApplyStopEtaResult(
                    currentSelectedStopId = current.busMap.selectedStop?.stopId,
                    targetStopId = stopId,
                    currentSelectionGeneration = stopSelectionGeneration.get(),
                    expectedSelectionGeneration = expectedGeneration,
                    currentRequestId = stopEtaRequestCounter.get(),
                    requestId = requestId,
                )
            ) {
                current
            } else {
                current.copy(
                    busMap = current.busMap.copy(
                        isLoadingStopEta = true,
                        stopEtaError = null,
                    ),
                    nowEpochMillis = System.currentTimeMillis(),
                )
            }
        }
        mapStopEtaJob = viewModelScope.launch {
            try {
                val snapshot = api.fetchStopEta(stopId)
                _uiState.update { current ->
                    if (
                        !shouldApplyStopEtaResult(
                            currentSelectedStopId = current.busMap.selectedStop?.stopId,
                            targetStopId = stopId,
                            currentSelectionGeneration = stopSelectionGeneration.get(),
                            expectedSelectionGeneration = expectedGeneration,
                            currentRequestId = stopEtaRequestCounter.get(),
                            requestId = requestId,
                        )
                    ) {
                        current
                    } else {
                        current.copy(
                            busMap = current.busMap.copy(
                                isLoadingStopEta = false,
                                stopEtaError = null,
                                stopEtaSnapshot = snapshot,
                            ),
                            nowEpochMillis = System.currentTimeMillis(),
                        )
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _uiState.update { current ->
                    if (
                        !shouldApplyStopEtaResult(
                            currentSelectedStopId = current.busMap.selectedStop?.stopId,
                            targetStopId = stopId,
                            currentSelectionGeneration = stopSelectionGeneration.get(),
                            expectedSelectionGeneration = expectedGeneration,
                            currentRequestId = stopEtaRequestCounter.get(),
                            requestId = requestId,
                        )
                    ) {
                        current
                    } else {
                        current.copy(
                            busMap = current.busMap.copy(
                                isLoadingStopEta = false,
                                stopEtaError = "讀取車站實時班次失敗（${e.message ?: "網絡錯誤"}）",
                                stopEtaSnapshot = matchingStopEtaSnapshot(
                                    selectedStop = current.busMap.selectedStop,
                                    snapshot = current.busMap.stopEtaSnapshot,
                                ),
                            ),
                            nowEpochMillis = System.currentTimeMillis(),
                        )
                    }
                }
            }
        }
    }

    fun clearSelectedMapStop() {
        stopSelectionGeneration.incrementAndGet()
        stopEtaRequestCounter.incrementAndGet()
        mapStopEtaJob?.cancel()
        mapStopEtaJob = null
        _uiState.update {
            it.copy(
                busMap = it.busMap.copy(
                    selectedStop = null,
                    isLoadingStopEta = false,
                    stopEtaError = null,
                    stopEtaSnapshot = null,
                    pinnedFeedbackMessage = null,
                    focusedTargetKey = null,
                    focusedStopSequence = null,
                )
            )
        }
    }

    fun inspectRouteOnMap(
        routeCode: String,
        preferredBound: String? = null,
        preferredServiceType: String? = null,
        preserveSelectedStop: Boolean = false,
        requireExactMatch: Boolean = false,
    ) {
        routeInspectionGeneration.incrementAndGet()
        applyInspectedRouteOnMap(
            routeCode = routeCode,
            preferredBound = preferredBound,
            preferredServiceType = preferredServiceType,
            preserveSelectedStop = preserveSelectedStop,
            requireExactMatch = requireExactMatch,
            clearSearchQuery = true,
        )
    }

    private fun applyInspectedRouteOnMap(
        routeCode: String,
        preferredBound: String? = null,
        preferredServiceType: String? = null,
        preserveSelectedStop: Boolean = false,
        requireExactMatch: Boolean = false,
        clearSearchQuery: Boolean = true,
    ) {
        val normalizedCode = routeCode.trim().uppercase()
        if (normalizedCode.isEmpty()) return
        val resolution = resolveRouteDirectionOption(
            allRoutes = _uiState.value.busMap.allRoutes,
            routeCode = normalizedCode,
            preferredBound = preferredBound,
            preferredServiceType = preferredServiceType,
            requireExactMatch = requireExactMatch,
        )
        val chosen = resolution.option

        if (!preserveSelectedStop) {
            stopSelectionGeneration.incrementAndGet()
            stopEtaRequestCounter.incrementAndGet()
            mapStopEtaJob?.cancel()
            mapStopEtaJob = null
        }

        _uiState.update {
            it.copy(
                busMap = it.busMap.copy(
                    inspectedRouteCode = normalizedCode,
                    inspectedDirection = chosen,
                    isLoadingRouteStops = false,
                    routeStops = emptyList(),
                    routeStopsError = resolution.errorMessage,
                    selectedStop = if (preserveSelectedStop) it.busMap.selectedStop else null,
                    isLoadingStopEta = if (preserveSelectedStop) it.busMap.isLoadingStopEta else false,
                    stopEtaError = if (preserveSelectedStop) it.busMap.stopEtaError else null,
                    stopEtaSnapshot = if (preserveSelectedStop) it.busMap.stopEtaSnapshot else null,
                    searchQuery = if (clearSearchQuery) "" else it.busMap.searchQuery,
                    pinnedFeedbackMessage = null,
                )
            )
        }
        if (chosen != null) {
            loadInspectedRouteStops(chosen, autoMoveCamera = !preserveSelectedStop)
        }
    }

    fun selectInspectedRouteDirection(option: KmbRouteOption) {
        routeInspectionGeneration.incrementAndGet()
        _uiState.update {
            it.copy(
                busMap = it.busMap.copy(
                    inspectedRouteCode = option.route,
                    inspectedDirection = option,
                    routeStops = emptyList(),
                    routeStopsError = null,
                    pinnedFeedbackMessage = null,
                )
            )
        }
        loadInspectedRouteStops(option, autoMoveCamera = true)
    }

    private fun loadInspectedRouteStops(option: KmbRouteOption, autoMoveCamera: Boolean) {
        mapRouteStopsJob?.cancel()
        mapRouteStopsJob = viewModelScope.launch {
            _uiState.update {
                it.copy(
                    busMap = it.busMap.copy(
                        isLoadingRouteStops = true,
                        routeStopsError = null,
                    )
                )
            }
            try {
                // Ensure static stop coordinates are cached before resolving route stops
                // so no per-pin /stop/{id} fan-out is needed.
                if (_uiState.value.busMap.allStops.isEmpty()) {
                    api.fetchAllStops(forceRefresh = false)
                }
                val stops = api.fetchStopsForRoute(
                    route = option.route,
                    bound = option.normalizedBound,
                    serviceType = option.serviceType,
                )
                val firstWithCoord = stops.firstOrNull { it.hasCoordinates }
                _uiState.update { current ->
                    if (current.busMap.inspectedDirection?.key != option.key) {
                        current
                    } else {
                        val camReq = if (autoMoveCamera && firstWithCoord?.lat != null && firstWithCoord.lng != null) {
                            nextCameraRequest(firstWithCoord.lat, firstWithCoord.lng, zoom = 14.2)
                        } else {
                            current.busMap.cameraRequest
                        }
                        current.copy(
                            busMap = current.busMap.copy(
                                isLoadingRouteStops = false,
                                routeStops = stops,
                                routeStopsError = if (stops.isEmpty()) "此方向暫無沿線車站資料" else null,
                                cameraCenterLat = if (autoMoveCamera && firstWithCoord?.lat != null) {
                                    firstWithCoord.lat
                                } else {
                                    current.busMap.cameraCenterLat
                                },
                                cameraCenterLng = if (autoMoveCamera && firstWithCoord?.lng != null) {
                                    firstWithCoord.lng
                                } else {
                                    current.busMap.cameraCenterLng
                                },
                                cameraRequest = camReq,
                            )
                        )
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _uiState.update { current ->
                    if (current.busMap.inspectedDirection?.key != option.key) {
                        current
                    } else {
                        current.copy(
                            busMap = current.busMap.copy(
                                isLoadingRouteStops = false,
                                routeStopsError = "載入沿線車站失敗（${e.message ?: "網絡錯誤"}）",
                            )
                        )
                    }
                }
            }
        }
    }

    fun clearInspectedRoute() {
        routeInspectionGeneration.incrementAndGet()
        mapRouteStopsJob?.cancel()
        _uiState.update {
            it.copy(
                busMap = it.busMap.copy(
                    inspectedRouteCode = null,
                    inspectedDirection = null,
                    isLoadingRouteStops = false,
                    routeStopsError = null,
                    routeStops = emptyList(),
                    pinnedFeedbackMessage = null,
                )
            )
        }
    }

    fun pinStopRouteToToday(stopRoute: KmbStopRouteEta, stop: KmbStopInfo) {
        val generationBefore = stopSelectionGeneration.get()
        val mapState = _uiState.value.busMap
        if (
            !canPinStopRouteToToday(
                stopRoute = stopRoute,
                stop = stop,
                currentSelectedStop = mapState.selectedStop,
                currentStopEtaSnapshot = mapState.stopEtaSnapshot,
            )
        ) {
            return
        }
        if (generationBefore != stopSelectionGeneration.get()) return

        val routeMeta = mapState.allRoutes.firstOrNull {
            it.route.equals(stopRoute.route, ignoreCase = true) &&
                it.normalizedBound == stopRoute.normalizedBound &&
                it.serviceType == stopRoute.serviceType
        }
        val selection = stopRoute.toSelection(
            stopNameTc = stop.nameTc,
            stopNameEn = stop.nameEn,
            origTc = routeMeta?.origTc.orEmpty(),
        ).let { sel ->
            sel.copy(
                destTc = sel.destTc.ifBlank { routeMeta?.destTc.orEmpty() },
                destEn = sel.destEn.ifBlank { routeMeta?.destEn.orEmpty() },
            )
        }
        commitSelectionToToday(
            selection = selection,
            closePicker = false,
            feedbackMessage = "已將 ${selection.route}（${selection.stopNameTc}）加到今日及主畫面小工具",
        )
    }

    fun pinRouteStopToToday(option: KmbRouteOption, stop: KmbRouteStop) {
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
        commitSelectionToToday(
            selection = selection,
            closePicker = false,
            feedbackMessage = "已將 ${selection.route}（${selection.stopNameTc}）加到今日及主畫面小工具",
        )
    }

    // MARK: One-Shot Bus Arrival Alerts (Stage B)

    fun openAlertSheetForToday() {
        val state = _uiState.value
        val selection = state.activeSelection ?: return
        if (state.isDemoMode || selection.stopId.startsWith("DEMO_")) return
        val cachedSeq = resolveCachedStopSequence(
            route = selection.route,
            bound = selection.normalizedBound,
            serviceType = selection.serviceType,
            stopId = selection.stopId,
        )
        openAlertSheet(BusAlertTarget.fromSelection(selection, stopSequence = cachedSeq))
    }

    fun openAlertSheetForStopRoute(stopRoute: KmbStopRouteEta, stop: KmbStopInfo) {
        val base = BusAlertTarget.fromStopRoute(stopRoute, stop)
        val mapState = _uiState.value.busMap
        val resolved = if (base.stopSequence == null && mapState.focusedTargetKey == base.targetKey) {
            base.copy(stopSequence = mapState.focusedStopSequence)
        } else {
            base
        }
        openAlertSheet(resolved)
    }

    fun openAlertSheetForRouteStop(option: KmbRouteOption, stop: KmbRouteStop) {
        openAlertSheet(BusAlertTarget.fromRouteStop(option, stop))
    }

    private fun openAlertSheet(target: BusAlertTarget) {
        val existing = _uiState.value.alertsByTargetKey[target.targetKey]
        val initialLead = existing?.leadMinutes
            ?.takeIf { it in BusAlertCanonical.VALID_LEAD_MINUTES }
            ?: BusAlertCanonical.DEFAULT_LEAD_MINUTES
        val savedWindow = existing?.takeIf { it.effectiveState(_uiState.value.nowEpochMillis).isActiveOnServer }
            ?.notifyWindow
        val initialMode = if (savedWindow != null) BusAlertArmMode.SCHEDULED else BusAlertArmMode.INSTANT
        val shouldShowLoading = existing != null &&
            !existing.state.isTerminal &&
            alertRepository.config.isFullyConfigured
        val shouldReconcile = alertRepository.config.isFullyConfigured &&
            (existing == null || !existing.state.isTerminal)

        _uiState.update {
            it.copy(
                alertSheet = BusAlertSheetUiState(
                    target = target,
                    selectedLeadMinutes = initialLead,
                    armMode = initialMode,
                    notifyFromEpochMillis = savedWindow?.notifyFromEpochMillis,
                    notifyUntilEpochMillis = savedWindow?.notifyUntilEpochMillis,
                    isLoadingStatus = shouldShowLoading,
                    isSubmitting = false,
                    isCancelling = false,
                    permissionDenied = false,
                    errorMessage = null,
                    infoMessage = null,
                )
            )
        }

        if (shouldReconcile) {
            alertReconcileJob?.cancel()
            alertReconcileJob = viewModelScope.launch {
                alertRepository.reconcileAlert(target.targetKey)
                _uiState.update { current ->
                    if (current.alertSheet.target?.targetKey == target.targetKey) {
                        current.copy(alertSheet = current.alertSheet.copy(isLoadingStatus = false))
                    } else {
                        current
                    }
                }
            }
        }
    }

    fun dismissAlertSheet() {
        alertReconcileJob?.cancel()
        _uiState.update { it.copy(alertSheet = BusAlertSheetUiState()) }
    }

    fun recheckCurrentAlertStatus() {
        val sheet = _uiState.value.alertSheet
        val target = sheet.target ?: return
        if (!alertRepository.config.isFullyConfigured) return
        if (sheet.isLoadingStatus || sheet.isSubmitting || sheet.isCancelling) return

        _uiState.update { current ->
            if (current.alertSheet.target?.targetKey == target.targetKey) {
                current.copy(
                    alertSheet = current.alertSheet.copy(
                        isLoadingStatus = true,
                        errorMessage = null,
                        infoMessage = null,
                    )
                )
            } else {
                current
            }
        }
        alertReconcileJob?.cancel()
        alertReconcileJob = viewModelScope.launch {
            alertRepository.reconcileAlert(target.targetKey)
            _uiState.update { current ->
                if (current.alertSheet.target?.targetKey == target.targetKey) {
                    current.copy(alertSheet = current.alertSheet.copy(isLoadingStatus = false))
                } else {
                    current
                }
            }
        }
    }

    fun selectAlertArmMode(mode: BusAlertArmMode) {
        _uiState.update { current ->
            val sheet = current.alertSheet
            val needsDefault = mode == BusAlertArmMode.SCHEDULED &&
                (sheet.notifyFromEpochMillis == null || sheet.notifyUntilEpochMillis == null)
            val defaults = if (needsDefault) {
                BusAlertCanonical.nextHalfHourWindow(current.nowEpochMillis)
            } else {
                null
            }
            current.copy(
                alertSheet = sheet.copy(
                    armMode = mode,
                    notifyFromEpochMillis = defaults?.notifyFromEpochMillis ?: sheet.notifyFromEpochMillis,
                    notifyUntilEpochMillis = defaults?.notifyUntilEpochMillis ?: sheet.notifyUntilEpochMillis,
                    errorMessage = null,
                    infoMessage = null,
                )
            )
        }
    }

    fun updateAlertNotifyEndpoint(isUntil: Boolean, epochMillis: Long) {
        _uiState.update { current ->
            val sheet = current.alertSheet
            current.copy(
                alertSheet = if (isUntil) {
                    sheet.copy(notifyUntilEpochMillis = epochMillis, errorMessage = null, infoMessage = null)
                } else {
                    sheet.copy(notifyFromEpochMillis = epochMillis, errorMessage = null, infoMessage = null)
                }
            )
        }
    }

    fun selectAlertLeadMinutes(leadMinutes: Int) {
        val normalized = BusAlertCanonical.normalizeLeadMinutes(leadMinutes) ?: return
        _uiState.update {
            it.copy(
                alertSheet = it.alertSheet.copy(
                    selectedLeadMinutes = normalized,
                    errorMessage = null,
                    infoMessage = null,
                )
            )
        }
    }

    fun onAlertNotificationPermissionResult(granted: Boolean) {
        if (granted) {
            _uiState.update {
                it.copy(
                    alertSheet = it.alertSheet.copy(
                        permissionDenied = false,
                        errorMessage = null,
                    )
                )
            }
            confirmArmAlert()
        } else {
            _uiState.update {
                it.copy(
                    alertSheet = it.alertSheet.copy(
                        permissionDenied = true,
                        errorMessage = "未開啟通知權限，請允許香港有格發送通知後再設定到站提醒。",
                        infoMessage = null,
                    )
                )
            }
        }
    }

    fun confirmArmAlert() {
        val sheet = _uiState.value.alertSheet
        val target = sheet.target ?: return
        if (sheet.isSubmitting || sheet.isCancelling || alertActionJob?.isActive == true) return

        val leadMinutes = sheet.selectedLeadMinutes
        val notifyWindow = if (sheet.armMode == BusAlertArmMode.SCHEDULED) {
            val from = sheet.notifyFromEpochMillis
            val until = sheet.notifyUntilEpochMillis
            if (from == null || until == null) {
                _uiState.update {
                    it.copy(
                        alertSheet = it.alertSheet.copy(
                            errorMessage = "請設定通知開始同結束時間。",
                            infoMessage = null,
                        )
                    )
                }
                return
            }
            val window = BusAlertNotifyWindow(from, until)
            val windowError = window.validationError(_uiState.value.nowEpochMillis)
            if (windowError != null) {
                _uiState.update {
                    it.copy(
                        alertSheet = it.alertSheet.copy(
                            errorMessage = windowError,
                            infoMessage = null,
                        )
                    )
                }
                return
            }
            window
        } else {
            null
        }
        alertActionJob = viewModelScope.launch {
            _uiState.update {
                it.copy(
                    alertSheet = it.alertSheet.copy(
                        isSubmitting = true,
                        permissionDenied = false,
                        errorMessage = null,
                        infoMessage = null,
                    )
                )
            }
            val result = alertRepository.armAlert(
                target = target,
                leadMinutes = leadMinutes,
                notifyWindow = notifyWindow,
            )
            _uiState.update { current ->
                if (current.alertSheet.target?.targetKey != target.targetKey) {
                    current
                } else {
                    when (result) {
                        is BusAlertActionResult.Confirmed -> {
                            val saved = result.record.notifyWindow
                            current.copy(
                                alertSheet = current.alertSheet.copy(
                                    isSubmitting = false,
                                    selectedLeadMinutes = result.record.leadMinutes,
                                    armMode = if (saved != null) BusAlertArmMode.SCHEDULED else BusAlertArmMode.INSTANT,
                                    notifyFromEpochMillis = saved?.notifyFromEpochMillis,
                                    notifyUntilEpochMillis = saved?.notifyUntilEpochMillis,
                                    errorMessage = null,
                                    infoMessage = if (saved != null) {
                                        "已確認設定指定時段提醒（${saved.summaryTc()}，提前 ${result.record.leadMinutes} 分鐘）。"
                                    } else {
                                        "已確認設定單次到站提醒（提前 ${result.record.leadMinutes} 分鐘）。"
                                    },
                                )
                            )
                        }
                        is BusAlertActionResult.MissingConfig -> current.copy(
                            alertSheet = current.alertSheet.copy(
                                isSubmitting = false,
                                errorMessage = result.message,
                                infoMessage = null,
                            )
                        )
                        is BusAlertActionResult.MissingToken -> current.copy(
                            alertSheet = current.alertSheet.copy(
                                isSubmitting = false,
                                errorMessage = result.message,
                                infoMessage = null,
                            )
                        )
                        is BusAlertActionResult.Error -> current.copy(
                            alertSheet = current.alertSheet.copy(
                                isSubmitting = false,
                                errorMessage = result.message,
                                infoMessage = null,
                            )
                        )
                    }
                }
            }
        }
    }

    fun cancelCurrentAlert() {
        val sheet = _uiState.value.alertSheet
        val target = sheet.target ?: return
        if (sheet.isSubmitting || sheet.isCancelling || alertActionJob?.isActive == true) return

        alertActionJob = viewModelScope.launch {
            _uiState.update {
                it.copy(
                    alertSheet = it.alertSheet.copy(
                        isCancelling = true,
                        errorMessage = null,
                        infoMessage = null,
                    )
                )
            }
            val result = alertRepository.cancelAlert(target.targetKey)
            _uiState.update { current ->
                if (current.alertSheet.target?.targetKey != target.targetKey) {
                    current
                } else {
                    when (result) {
                        is BusAlertActionResult.Confirmed -> current.copy(
                            alertSheet = current.alertSheet.copy(
                                isCancelling = false,
                                errorMessage = null,
                                infoMessage = "已取消此到站提醒。",
                            )
                        )
                        is BusAlertActionResult.MissingConfig -> current.copy(
                            alertSheet = current.alertSheet.copy(
                                isCancelling = false,
                                errorMessage = result.message,
                                infoMessage = null,
                            )
                        )
                        is BusAlertActionResult.MissingToken -> current.copy(
                            alertSheet = current.alertSheet.copy(
                                isCancelling = false,
                                errorMessage = result.message,
                                infoMessage = null,
                            )
                        )
                        is BusAlertActionResult.Error -> current.copy(
                            alertSheet = current.alertSheet.copy(
                                isCancelling = false,
                                errorMessage = result.message,
                                infoMessage = null,
                            )
                        )
                    }
                }
            }
        }
    }

    private fun resolveCachedStopSequence(
        route: String,
        bound: String,
        serviceType: String,
        stopId: String,
    ): Int? {
        val mapState = _uiState.value.busMap
        val fromStopEta = mapState.stopEtaSnapshot?.routes?.firstOrNull {
            it.stopId.equals(stopId, ignoreCase = true) &&
                it.route.equals(route, ignoreCase = true) &&
                it.normalizedBound == bound &&
                it.serviceType == serviceType
        }?.seq
        if (fromStopEta != null && fromStopEta >= 1) return fromStopEta

        val normalizedServiceType = BusAlertCanonical.normalizeServiceType(serviceType) ?: 1
        val targetKey = BusAlertCanonical.canonicalTargetKey(
            route = route,
            direction = bound,
            serviceType = normalizedServiceType,
            stopId = stopId,
        )
        if (mapState.focusedTargetKey == targetKey) {
            val focusedSeq = mapState.focusedStopSequence
            if (focusedSeq != null && focusedSeq >= 1) return focusedSeq
        }

        val inspected = mapState.inspectedDirection
        if (
            inspected != null &&
            inspected.route.equals(route, ignoreCase = true) &&
            inspected.normalizedBound == bound &&
            inspected.serviceType == serviceType
        ) {
            val matching = mapState.routeStops.filter { it.stopId.equals(stopId, ignoreCase = true) }
            if (matching.size == 1) {
                return matching.first().seq.takeIf { it >= 1 }
            }
        }
        return null
    }

    private fun nextCameraRequest(lat: Double, lng: Double, zoom: Double): MapCameraRequest =
        MapCameraRequest(
            lat = lat,
            lng = lng,
            zoom = zoom,
            requestId = cameraRequestCounter.incrementAndGet(),
        )

    private companion object {
        const val CLOCK_TICK_INTERVAL_MS = 10_000L
        const val AUTO_REFRESH_INTERVAL_MS = 60_000L
        const val ALERT_RECONCILE_POLL_INTERVAL_MS = 15_000L
    }
}
