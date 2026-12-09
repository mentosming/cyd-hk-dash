package com.kmai.hkcardash.alerts

import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.time.Clock
import java.util.UUID

interface FcmTokenProvider {
    suspend fun getToken(): String?
}

sealed interface BusAlertActionResult {
    data class Confirmed(val record: BusAlertRecord) : BusAlertActionResult
    data class MissingConfig(val message: String) : BusAlertActionResult
    data class MissingToken(val message: String) : BusAlertActionResult
    data class Error(
        val message: String,
        val preservedRecord: BusAlertRecord? = null,
    ) : BusAlertActionResult
}

internal data class SendingReconcileTracker(
    val attempts: Int = 0,
    val lastAttemptEpochMillis: Long = 0L,
    val checkedAfterExpiry: Boolean = false,
)

/**
 * Coordinates installation registration, token rotation, idempotent one-shot alert
 * arming/cancellation, persisted unknown-arm recovery, and bounded reconciliation.
 */
class BusAlertRepository(
    val config: BusAlertConfig,
    private val storage: BusAlertStorage,
    private val tokenProvider: FcmTokenProvider,
    private val apiClient: BusAlertsApiClient? = config.normalizedBaseUrl?.let { BusAlertsApiClient(it) },
    private val clock: Clock = Clock.systemUTC(),
    private val uuidGenerator: () -> String = { UUID.randomUUID().toString().lowercase() },
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
) {
    private val mutex = Mutex()
    private var hydrated = false
    private val pendingAttempts = LinkedHashMap<String, PendingArmAttempt>()
    private val sendingTrackers = LinkedHashMap<String, SendingReconcileTracker>()

    private val _alertsByTargetKey = MutableStateFlow<Map<String, BusAlertRecord>>(emptyMap())
    val alertsByTargetKey: StateFlow<Map<String, BusAlertRecord>> = _alertsByTargetKey.asStateFlow()

    fun currentRecordFor(targetKey: String): BusAlertRecord? = _alertsByTargetKey.value[targetKey]

    /**
     * Loads persisted alerts and pending arm attempts off the main thread.
     */
    suspend fun hydrate() = mutex.withLock {
        ensureHydratedLocked()
    }

    /**
     * Returns true when there is active foreground reconciliation work remaining
     * (unresolved pending arm attempts or SENDING alerts still within their bounded window).
     */
    suspend fun hasPendingForegroundReconcileWork(): Boolean = mutex.withLock {
        if (!config.isFullyConfigured || apiClient == null) return@withLock false
        ensureHydratedLocked()
        val now = clock.millis()
        if (pendingAttempts.isNotEmpty()) return@withLock true
        _alertsByTargetKey.value.values.any { record ->
            record.state == BusAlertState.SENDING &&
                hasRemainingAutoSendingReconcileWork(
                    record = record,
                    tracker = sendingTrackers[record.id],
                    nowEpochMillis = now,
                )
        }
    }

    /**
     * Arms a one-shot bus arrival alert.
     *
     * - Persists unknown arm ID / lead / installation identity across restarts.
     * - Reuses the same UUIDv4 `alertId` across retries for the same target + leadMinutes
     *   until a definitive server response is received.
     * - Reconciles an unresolved attempt via GET before permitting a different lead/sequence.
     * - Marks confirmed ONLY when the server confirms `armed` and unexpired.
     */
    suspend fun armAlert(
        target: BusAlertTarget,
        leadMinutes: Int,
        notifyWindow: BusAlertNotifyWindow? = null,
    ): BusAlertActionResult = mutex.withLock {
        ensureHydratedLocked()
        val client = apiClient
        if (!config.isFullyConfigured || client == null) {
            return@withLock BusAlertActionResult.MissingConfig(
                config.missingConfigMessageTc ?: "此建置未設定到站提醒服務，功能暫時停用。"
            )
        }
        if (!target.isValidForBackend) {
            return@withLock BusAlertActionResult.Error("此車站或路線資料不完整，未能設定到站提醒。")
        }
        val normalizedLead = BusAlertCanonical.normalizeLeadMinutes(leadMinutes)
            ?: return@withLock BusAlertActionResult.Error("提醒時間必須為 3、5 或 10 分鐘。")
        if (notifyWindow != null) {
            val windowError = notifyWindow.validationError(clock.millis())
            if (windowError != null) {
                return@withLock BusAlertActionResult.Error(windowError)
            }
        }

        val credentials = withStorageIo { storage.getOrCreateCredentials() }
        pruneForeignPendingAttemptsLocked(credentials.installId)

        val now = clock.millis()
        var existing = _alertsByTargetKey.value[target.targetKey]
        if (existing != null && existing.effectiveState(now) == BusAlertState.SENDING) {
            reconcileRecordLocked(
                client = client,
                credentials = credentials,
                targetKey = target.targetKey,
                local = existing,
                forceSendingPoll = true,
            )
            existing = _alertsByTargetKey.value[target.targetKey]
        }

        val effectiveExisting = existing?.effectiveState(clock.millis())
        if (existing != null && effectiveExisting == BusAlertState.SENDING) {
            return@withLock BusAlertActionResult.Error(
                message = "先前提醒正在傳送中，未能建立新提醒，請稍候再試。",
                preservedRecord = existing,
            )
        }
        if (existing != null && effectiveExisting == BusAlertState.ARMED) {
            return@withLock if (
                existing.leadMinutes == normalizedLead &&
                existing.stopSequence == target.stopSequence &&
                existing.notifyWindow == notifyWindow
            ) {
                BusAlertActionResult.Confirmed(existing)
            } else {
                BusAlertActionResult.Error(
                    message = "此車站路線已有進行中的提醒（提前 ${existing.leadMinutes} 分鐘），請先取消原有提醒再重新設定。",
                    preservedRecord = existing,
                )
            }
        }

        // If an unresolved pending arm exists for this installation with a DIFFERENT lead/sequence,
        // GET-reconcile it first before allowing any new attempt.
        val unresolved = pendingAttempts[target.targetKey]
        if (
            unresolved != null &&
            unresolved.installId == credentials.installId &&
            !unresolved.sameArmIdentity(normalizedLead, target.stopSequence, notifyWindow)
        ) {
            when (val getRes = client.getAlert(credentials, unresolved.alertId)) {
                is BusAlertsApiResult.Success -> {
                    val serverRecord = getRes.value
                    if (!matchesPendingResponse(unresolved, serverRecord)) {
                        return@withLock rejectUnexpectedResponseLocked(client, credentials, unresolved, serverRecord)
                    }
                    removePendingAttemptLocked(target.targetKey)
                    persistAlertLocked(serverRecord)
                    val eff = serverRecord.effectiveState(clock.millis())
                    if (eff == BusAlertState.ARMED) {
                        return@withLock BusAlertActionResult.Error(
                            message = "先前提交的提醒（提前 ${serverRecord.leadMinutes} 分鐘）已在伺服器生效，請先取消再更改提醒時間。",
                            preservedRecord = serverRecord,
                        )
                    }
                    if (eff == BusAlertState.SENDING) {
                        return@withLock BusAlertActionResult.Error(
                            message = "先前提交的提醒正在傳送中，未能建立新提醒。",
                            preservedRecord = serverRecord,
                        )
                    }
                    existing = serverRecord
                }
                is BusAlertsApiResult.NotFound -> {
                    removePendingAttemptLocked(target.targetKey)
                }
                is BusAlertsApiResult.AuthError -> {
                    clearRegisteredTokenLocked()
                    return@withLock BusAlertActionResult.Error(getRes.message)
                }
                is BusAlertsApiResult.PushUnavailable ->
                    return@withLock BusAlertActionResult.Error(getRes.message)
                is BusAlertsApiResult.UpstreamUnavailable,
                is BusAlertsApiResult.RateLimited,
                is BusAlertsApiResult.NetworkError,
                is BusAlertsApiResult.Conflict,
                is BusAlertsApiResult.ValidationError -> {
                    return@withLock BusAlertActionResult.Error(
                        "未能確認早前提交的提醒（提前 ${unresolved.leadMinutes} 分鐘）狀態，暫時無法更改提醒時間，請稍後重試。"
                    )
                }
            }
        }

        val token = resolveFcmToken()
        if (token.isNullOrBlank()) {
            return@withLock BusAlertActionResult.MissingToken(
                "尚未取得推送權杖（FCM Token），請確認網絡連線及 Google Play 服務後重試。"
            )
        }

        val regError = ensureInstallationRegisteredLocked(client, credentials, token)
        if (regError != null) {
            return@withLock regError
        }

        val attempt = getOrCreatePendingAttemptLocked(
            targetKey = target.targetKey,
            installId = credentials.installId,
            leadMinutes = normalizedLead,
            stopSequence = target.stopSequence,
            notifyWindow = notifyWindow,
            existingRecord = existing,
        )

        val response = if (notifyWindow == null) {
            client.upsertAlert(credentials, attempt.alertId, target, normalizedLead)
        } else {
            client.upsertScheduledAlert(
                credentials,
                attempt.alertId,
                target,
                normalizedLead,
                notifyWindow,
            )
        }
        when (response) {
            is BusAlertsApiResult.Success -> {
                val record = response.value
                if (!matchesPendingResponse(attempt, record)) {
                    return@withLock rejectUnexpectedResponseLocked(client, credentials, attempt, record)
                }
                removePendingAttemptLocked(target.targetKey)
                persistAlertLocked(record)
                val effective = record.effectiveState(clock.millis())
                if (record.state == BusAlertState.ARMED && effective == BusAlertState.ARMED) {
                    sendingTrackers.remove(record.id)
                    BusAlertActionResult.Confirmed(record)
                } else {
                    BusAlertActionResult.Error(
                        message = nonArmedPutMessage(record, effective),
                        preservedRecord = record,
                    )
                }
            }
            is BusAlertsApiResult.Conflict -> {
                removePendingAttemptLocked(target.targetKey)
                response.currentAlert?.let { persistAlertLocked(it) }
                BusAlertActionResult.Error(
                    message = response.message,
                    preservedRecord = response.currentAlert ?: _alertsByTargetKey.value[target.targetKey],
                )
            }
            is BusAlertsApiResult.ValidationError -> {
                removePendingAttemptLocked(target.targetKey)
                BusAlertActionResult.Error(response.message)
            }
            is BusAlertsApiResult.NotFound -> {
                removePendingAttemptLocked(target.targetKey)
                BusAlertActionResult.Error(response.message)
            }
            is BusAlertsApiResult.AuthError -> {
                clearRegisteredTokenLocked()
                BusAlertActionResult.Error(response.message)
            }
            is BusAlertsApiResult.PushUnavailable -> BusAlertActionResult.Error(response.message)
            is BusAlertsApiResult.RateLimited -> BusAlertActionResult.Error(response.message)
            is BusAlertsApiResult.UpstreamUnavailable -> BusAlertActionResult.Error(response.message)
            is BusAlertsApiResult.NetworkError -> BusAlertActionResult.Error(response.message)
        }
    }

    /**
     * Reconciles a locally tracked non-terminal alert or unresolved pending arm attempt
     * with the backend on sheet reopen.
     */
    suspend fun reconcileAlert(targetKey: String): BusAlertRecord? = mutex.withLock {
        ensureHydratedLocked()
        val client = apiClient
        if (!config.isFullyConfigured || client == null) {
            return@withLock _alertsByTargetKey.value[targetKey]
        }

        val credentials = withStorageIo { storage.getOrCreateCredentials() }
        pruneForeignPendingAttemptsLocked(credentials.installId)

        val pending = pendingAttempts[targetKey]
        if (pending != null && pending.installId == credentials.installId) {
            val resolved = reconcilePendingAttemptLocked(client, credentials, pending)
            if (resolved != null) {
                return@withLock resolved
            }
        }

        val local = _alertsByTargetKey.value[targetKey] ?: return@withLock null
        if (local.state.isTerminal) {
            return@withLock local
        }

        return@withLock reconcileRecordLocked(
            client = client,
            credentials = credentials,
            targetKey = targetKey,
            local = local,
            forceSendingPoll = true,
        )
    }

    /**
     * Reconciles unresolved pending attempts and active (ARMED / bounded SENDING) alerts
     * when the app enters foreground or ticks while SENDING alerts are in flight.
     */
    suspend fun reconcileForegroundAlerts(forceSendingPoll: Boolean = false) = mutex.withLock {
        ensureHydratedLocked()
        val client = apiClient
        if (!config.isFullyConfigured || client == null) {
            return@withLock
        }

        val credentials = withStorageIo { storage.getOrCreateCredentials() }
        pruneForeignPendingAttemptsLocked(credentials.installId)

        val pendingSnapshot = pendingAttempts.values.toList()
        for (attempt in pendingSnapshot) {
            if (attempt.installId == credentials.installId) {
                reconcilePendingAttemptLocked(client, credentials, attempt)
            }
        }

        val activeSnapshot = _alertsByTargetKey.value.entries
            .filter { !it.value.state.isTerminal }
            .map { it.key to it.value }

        for ((targetKey, record) in activeSnapshot) {
            reconcileRecordLocked(
                client = client,
                credentials = credentials,
                targetKey = targetKey,
                local = record,
                forceSendingPoll = forceSendingPoll,
            )
        }
    }

    /**
     * Idempotently cancels an unsent alert.
     *
     * - Confirmed ONLY when the server returns HTTP 204 or a 200 record with `state == cancelled`.
     * - On HTTP 409 or non-cancelled 200, updates and preserves the server's current state
     *   and NEVER claims cancellation.
     * - On HTTP 404, demotes expired ARMED to EXPIRED or removes phantom ARMED/SENDING
     *   so the target is never locked forever.
     */
    suspend fun cancelAlert(targetKey: String): BusAlertActionResult = mutex.withLock {
        ensureHydratedLocked()
        val local = _alertsByTargetKey.value[targetKey]
            ?: return@withLock BusAlertActionResult.Error("目前沒有進行中的提醒。")
        val client = apiClient
        if (!config.isFullyConfigured || client == null) {
            return@withLock BusAlertActionResult.MissingConfig(
                config.missingConfigMessageTc ?: "此建置未設定到站提醒服務，未能取消提醒。"
            )
        }
        val credentials = withStorageIo { storage.getOrCreateCredentials() }
        pruneForeignPendingAttemptsLocked(credentials.installId)

        when (val response = client.cancelAlert(credentials, local.id)) {
            is BusAlertsApiResult.Success -> {
                val serverRecord = response.value
                if (serverRecord != null) {
                    persistAlertLocked(serverRecord)
                    if (serverRecord.state == BusAlertState.CANCELLED) {
                        clearPendingIfMatchingLocked(targetKey, local.id)
                        sendingTrackers.remove(local.id)
                        BusAlertActionResult.Confirmed(serverRecord)
                    } else {
                        if (serverRecord.state.isTerminal) {
                            clearPendingIfMatchingLocked(targetKey, local.id)
                            sendingTrackers.remove(local.id)
                        }
                        BusAlertActionResult.Error(
                            message = nonCancelledDeleteMessage(serverRecord),
                            preservedRecord = serverRecord,
                        )
                    }
                } else if (response.statusCode == 204) {
                    clearPendingIfMatchingLocked(targetKey, local.id)
                    sendingTrackers.remove(local.id)
                    val cancelled = local.copy(state = BusAlertState.CANCELLED)
                    persistAlertLocked(cancelled)
                    BusAlertActionResult.Confirmed(cancelled)
                } else {
                    BusAlertActionResult.Error(
                        message = "伺服器未確認取消提醒，請稍後核對狀態。",
                        preservedRecord = local,
                    )
                }
            }
            is BusAlertsApiResult.Conflict -> {
                val current = response.currentAlert ?: local
                response.currentAlert?.let { persistAlertLocked(it) }
                BusAlertActionResult.Error(
                    message = response.message,
                    preservedRecord = current,
                )
            }
            is BusAlertsApiResult.NotFound -> {
                val now = clock.millis()
                clearPendingIfMatchingLocked(targetKey, local.id)
                sendingTrackers.remove(local.id)
                when {
                    local.state == BusAlertState.ARMED && local.expiresAtEpochMillis <= now -> {
                        val expired = local.copy(state = BusAlertState.EXPIRED)
                        persistAlertLocked(expired)
                        BusAlertActionResult.Error(
                            message = "伺服器已找不到此提醒（已過期），已更新本地狀態。",
                            preservedRecord = expired,
                        )
                    }
                    local.state.isActiveOnServer -> {
                        removeAlertLocked(targetKey)
                        BusAlertActionResult.Error(
                            message = "伺服器已找不到此提醒，已清除本地進行中狀態。",
                            preservedRecord = null,
                        )
                    }
                    else -> BusAlertActionResult.Error(
                        message = response.message,
                        preservedRecord = local,
                    )
                }
            }
            is BusAlertsApiResult.AuthError -> {
                clearRegisteredTokenLocked()
                BusAlertActionResult.Error(response.message, preservedRecord = local)
            }
            is BusAlertsApiResult.PushUnavailable ->
                BusAlertActionResult.Error(response.message, preservedRecord = local)
            is BusAlertsApiResult.ValidationError ->
                BusAlertActionResult.Error(response.message, preservedRecord = local)
            is BusAlertsApiResult.RateLimited ->
                BusAlertActionResult.Error(response.message, preservedRecord = local)
            is BusAlertsApiResult.UpstreamUnavailable ->
                BusAlertActionResult.Error(response.message, preservedRecord = local)
            is BusAlertsApiResult.NetworkError ->
                BusAlertActionResult.Error(response.message, preservedRecord = local)
        }
    }

    /**
     * Handles FCM token rotation (`onNewToken`) by storing the new token and
     * re-registering the installation with the configured HTTPS backend.
     */
    suspend fun onTokenRotated(newToken: String): Boolean = mutex.withLock {
        ensureHydratedLocked()
        val trimmed = newToken.trim()
        if (trimmed.isEmpty()) return@withLock false

        withStorageIo {
            val currentState = storage.readRegistrationState()
            storage.saveRegistrationState(currentState.copy(cachedFcmToken = trimmed))
        }

        val client = apiClient
        if (!config.isFullyConfigured || client == null) {
            return@withLock false
        }
        val credentials = withStorageIo { storage.getOrCreateCredentials() }
        return@withLock when (client.registerInstallation(credentials, trimmed)) {
            is BusAlertsApiResult.Success -> {
                withStorageIo {
                    storage.saveRegistrationState(
                        TokenRegistrationState(
                            registeredInstallId = credentials.installId,
                            registeredToken = trimmed,
                            registeredBaseUrl = client.normalizedBaseUrl,
                            cachedFcmToken = trimmed,
                        )
                    )
                }
                true
            }
            else -> false
        }
    }

    /**
     * Marks a locally tracked active alert as SENT when a validated FCM push is delivered.
     * Never overwrites a previously CANCELLED (or other terminal) state.
     */
    suspend fun onPushDelivered(payload: BusAlertPushPayload) = mutex.withLock {
        ensureHydratedLocked()
        val currentMap = _alertsByTargetKey.value
        val existing = currentMap[payload.targetKey]
            ?: currentMap.values.firstOrNull { it.id == payload.alertId }

        if (existing != null) {
            if (existing.id == payload.alertId && existing.state.isActiveOnServer) {
                clearPendingIfMatchingLocked(existing.targetKey, existing.id)
                sendingTrackers.remove(existing.id)
                persistAlertLocked(existing.copy(state = BusAlertState.SENT))
            }
            return@withLock
        }

        // If PUT outcome was unknown (pending attempt) and push arrived for that exact alertId,
        // resolve the pending attempt into SENT.
        val matchingPending = pendingAttempts[payload.targetKey]
            ?.takeIf { it.alertId == payload.alertId }
            ?: pendingAttempts.values.firstOrNull { it.alertId == payload.alertId }
        if (matchingPending != null) {
            removePendingAttemptLocked(matchingPending.targetKey)
            persistAlertLocked(
                BusAlertRecord(
                    id = payload.alertId,
                    state = BusAlertState.SENT,
                    expiresAtIso = payload.expiresAtIso,
                    expiresAtEpochMillis = payload.expiresAtEpochMillis,
                    stopId = payload.stopId,
                    route = payload.route,
                    direction = payload.direction,
                    serviceType = payload.serviceType,
                    stopSequence = payload.stopSequence ?: matchingPending.stopSequence,
                    leadMinutes = matchingPending.leadMinutes,
                    notifyFromIso = matchingPending.notifyFromIso,
                    notifyUntilIso = matchingPending.notifyUntilIso,
                )
            )
        }
    }

    private suspend fun ensureHydratedLocked() {
        if (hydrated) return
        val (loadedAlerts, loadedPending) = withStorageIo {
            Pair(storage.readAllAlerts(), storage.readPendingAttempts())
        }
        _alertsByTargetKey.value = loadedAlerts
        pendingAttempts.clear()
        pendingAttempts.putAll(loadedPending)
        hydrated = true
    }

    private suspend fun reconcilePendingAttemptLocked(
        client: BusAlertsApiClient,
        credentials: InstallationCredentials,
        attempt: PendingArmAttempt,
    ): BusAlertRecord? = when (val response = client.getAlert(credentials, attempt.alertId)) {
        is BusAlertsApiResult.Success -> {
            if (matchesPendingResponse(attempt, response.value)) {
                removePendingAttemptLocked(attempt.targetKey)
                persistAlertLocked(response.value)
                response.value
            } else {
                rejectUnexpectedResponseLocked(client, credentials, attempt, response.value)
                null
            }
        }
        is BusAlertsApiResult.NotFound -> {
            removePendingAttemptLocked(attempt.targetKey)
            null
        }
        is BusAlertsApiResult.AuthError -> {
            clearRegisteredTokenLocked()
            null
        }
        else -> null
    }

    private fun matchesPendingResponse(attempt: PendingArmAttempt, record: BusAlertRecord): Boolean =
        record.id == attempt.alertId && record.targetKey == attempt.targetKey &&
            (attempt.stopSequence == null || record.stopSequence == attempt.stopSequence) &&
            record.leadMinutes == attempt.leadMinutes && record.notifyWindow == attempt.notifyWindow

    /** Do not adopt an alert that the server armed with different settings. */
    private suspend fun rejectUnexpectedResponseLocked(
        client: BusAlertsApiClient,
        credentials: InstallationCredentials,
        attempt: PendingArmAttempt,
        record: BusAlertRecord,
    ): BusAlertActionResult.Error {
        if (record.id == attempt.alertId && record.targetKey == attempt.targetKey) {
            if (record.state.isTerminal) {
                removePendingAttemptLocked(attempt.targetKey)
                return BusAlertActionResult.Error("伺服器回傳嘅提醒設定唔一致，嗰次提醒已結束，請重新設定。")
            }
            val cancelled = client.cancelAlert(credentials, attempt.alertId)
            if (cancelled is BusAlertsApiResult.NotFound ||
                cancelled is BusAlertsApiResult.Success &&
                (cancelled.statusCode == 204 || cancelled.value?.state == BusAlertState.CANCELLED)
            ) {
                removePendingAttemptLocked(attempt.targetKey)
                return BusAlertActionResult.Error("伺服器回傳嘅提醒設定唔一致，已清除嗰次設定，請重試。")
            }
        }
        return BusAlertActionResult.Error("伺服器未能確認提醒設定，請重新檢查或重試。")
    }

    private suspend fun reconcileRecordLocked(
        client: BusAlertsApiClient,
        credentials: InstallationCredentials,
        targetKey: String,
        local: BusAlertRecord,
        forceSendingPoll: Boolean,
    ): BusAlertRecord? {
        val now = clock.millis()
        if (local.state == BusAlertState.SENDING) {
            val tracker = sendingTrackers[local.id]
            if (
                !shouldPollSendingRecord(
                    record = local,
                    tracker = tracker,
                    nowEpochMillis = now,
                    force = forceSendingPoll,
                )
            ) {
                return local
            }
        }

        return when (val response = client.getAlert(credentials, local.id)) {
            is BusAlertsApiResult.Success -> {
                val serverRecord = response.value
                if (serverRecord.id != local.id || serverRecord.targetKey != targetKey ||
                    serverRecord.notifyWindow != local.notifyWindow) return local
                persistAlertLocked(serverRecord)
                if (serverRecord.state == BusAlertState.SENDING) {
                    recordSendingPollAttempt(
                        alertId = local.id,
                        nowEpochMillis = now,
                        markCheckedAfterExpiry = now >= serverRecord.expiresAtEpochMillis,
                    )
                } else {
                    sendingTrackers.remove(local.id)
                    if (serverRecord.state.isTerminal) {
                        clearPendingIfMatchingLocked(targetKey, local.id)
                    }
                }
                serverRecord
            }
            is BusAlertsApiResult.NotFound -> {
                sendingTrackers.remove(local.id)
                clearPendingIfMatchingLocked(targetKey, local.id)
                when {
                    local.state == BusAlertState.ARMED && local.expiresAtEpochMillis <= now -> {
                        local.copy(state = BusAlertState.EXPIRED).also { persistAlertLocked(it) }
                    }
                    local.state.isActiveOnServer -> {
                        removeAlertLocked(targetKey)
                        null
                    }
                    else -> local
                }
            }
            is BusAlertsApiResult.AuthError -> {
                clearRegisteredTokenLocked()
                if (local.state == BusAlertState.SENDING) {
                    recordSendingPollAttempt(
                        alertId = local.id,
                        nowEpochMillis = now,
                        markCheckedAfterExpiry = false,
                    )
                }
                local
            }
            else -> {
                if (local.state == BusAlertState.SENDING) {
                    recordSendingPollAttempt(
                        alertId = local.id,
                        nowEpochMillis = now,
                        markCheckedAfterExpiry = false,
                    )
                }
                local
            }
        }
    }

    private fun recordSendingPollAttempt(
        alertId: String,
        nowEpochMillis: Long,
        markCheckedAfterExpiry: Boolean,
    ) {
        val prev = sendingTrackers[alertId]
        sendingTrackers[alertId] = SendingReconcileTracker(
            attempts = (prev?.attempts ?: 0) + 1,
            lastAttemptEpochMillis = nowEpochMillis,
            checkedAfterExpiry = markCheckedAfterExpiry || (prev?.checkedAfterExpiry == true),
        )
    }

    private suspend fun resolveFcmToken(): String? {
        val live = try {
            tokenProvider.getToken()?.trim()?.takeIf { it.isNotEmpty() }
        } catch (_: Exception) {
            null
        }
        if (live != null) {
            withStorageIo {
                val reg = storage.readRegistrationState()
                if (reg.cachedFcmToken != live) {
                    storage.saveRegistrationState(reg.copy(cachedFcmToken = live))
                }
            }
            return live
        }
        return withStorageIo {
            storage.readRegistrationState().cachedFcmToken?.trim()?.takeIf { it.isNotEmpty() }
        }
    }

    private suspend fun ensureInstallationRegisteredLocked(
        client: BusAlertsApiClient,
        credentials: InstallationCredentials,
        token: String,
    ): BusAlertActionResult? {
        val reg = withStorageIo { storage.readRegistrationState() }
        if (
            reg.registeredInstallId == credentials.installId &&
            reg.registeredToken == token &&
            reg.registeredBaseUrl == client.normalizedBaseUrl
        ) {
            return null
        }
        return when (val res = client.registerInstallation(credentials, token)) {
            is BusAlertsApiResult.Success -> {
                withStorageIo {
                    storage.saveRegistrationState(
                        TokenRegistrationState(
                            registeredInstallId = credentials.installId,
                            registeredToken = token,
                            registeredBaseUrl = client.normalizedBaseUrl,
                            cachedFcmToken = token,
                        )
                    )
                }
                null
            }
            is BusAlertsApiResult.AuthError -> BusAlertActionResult.Error(res.message)
            is BusAlertsApiResult.ValidationError -> BusAlertActionResult.Error(res.message)
            is BusAlertsApiResult.RateLimited -> BusAlertActionResult.Error(res.message)
            is BusAlertsApiResult.PushUnavailable -> BusAlertActionResult.Error(res.message)
            is BusAlertsApiResult.UpstreamUnavailable -> BusAlertActionResult.Error(res.message)
            is BusAlertsApiResult.Conflict -> BusAlertActionResult.Error(res.message)
            is BusAlertsApiResult.NotFound -> BusAlertActionResult.Error(res.message)
            is BusAlertsApiResult.NetworkError -> BusAlertActionResult.Error(res.message)
        }
    }

    private suspend fun getOrCreatePendingAttemptLocked(
        targetKey: String,
        installId: String,
        leadMinutes: Int,
        stopSequence: Int?,
        notifyWindow: BusAlertNotifyWindow?,
        existingRecord: BusAlertRecord?,
    ): PendingArmAttempt {
        val current = pendingAttempts[targetKey]
        if (
            current != null &&
            current.installId == installId &&
            current.sameArmIdentity(leadMinutes, stopSequence, notifyWindow) &&
            (existingRecord == null || existingRecord.id != current.alertId || !existingRecord.state.isTerminal)
        ) {
            return current
        }
        val (fromIso, untilIso) = notifyWindow?.toWireIso() ?: (null to null)
        val fresh = PendingArmAttempt(
            targetKey = targetKey,
            installId = installId,
            alertId = uuidGenerator(),
            leadMinutes = leadMinutes,
            stopSequence = stopSequence,
            notifyFromIso = fromIso,
            notifyUntilIso = untilIso,
        )
        pendingAttempts[targetKey] = fresh
        persistPendingAttemptsLocked()
        return fresh
    }

    private suspend fun pruneForeignPendingAttemptsLocked(currentInstallId: String) {
        val removed = pendingAttempts.entries.removeIf { it.value.installId != currentInstallId }
        if (removed) {
            persistPendingAttemptsLocked()
        }
    }

    private suspend fun removePendingAttemptLocked(targetKey: String) {
        if (pendingAttempts.remove(targetKey) != null) {
            persistPendingAttemptsLocked()
        }
    }

    private suspend fun clearPendingIfMatchingLocked(targetKey: String, alertId: String) {
        val current = pendingAttempts[targetKey]
        if (current != null && current.alertId == alertId) {
            pendingAttempts.remove(targetKey)
            persistPendingAttemptsLocked()
        }
    }

    private suspend fun persistPendingAttemptsLocked() {
        val snapshot = LinkedHashMap(pendingAttempts)
        withStorageIo { storage.savePendingAttempts(snapshot) }
    }

    private suspend fun clearRegisteredTokenLocked() {
        withStorageIo {
            val reg = storage.readRegistrationState()
            storage.saveRegistrationState(
                reg.copy(
                    registeredInstallId = null,
                    registeredToken = null,
                    registeredBaseUrl = null,
                )
            )
        }
    }

    private suspend fun persistAlertLocked(record: BusAlertRecord) {
        val updated = LinkedHashMap(_alertsByTargetKey.value)
        updated[record.targetKey] = record
        withStorageIo { storage.saveAllAlerts(updated) }
        _alertsByTargetKey.value = updated
    }

    private suspend fun removeAlertLocked(targetKey: String) {
        val updated = LinkedHashMap(_alertsByTargetKey.value)
        if (updated.remove(targetKey) != null) {
            withStorageIo { storage.saveAllAlerts(updated) }
            _alertsByTargetKey.value = updated
        }
    }

    private suspend inline fun <T> withStorageIo(crossinline block: () -> T): T =
        withContext(ioDispatcher) { block() }

    private fun nonArmedPutMessage(record: BusAlertRecord, effective: BusAlertState): String =
        when (effective) {
            BusAlertState.SENDING -> "伺服器顯示此提醒正在傳送中，未有建立新提醒。"
            BusAlertState.SENT -> "伺服器顯示此提醒已發出，未有建立新提醒；如需監察下一班，請重新設定。"
            BusAlertState.EXPIRED -> "伺服器顯示此提醒已過期，未有建立新提醒；請重新設定。"
            BusAlertState.CANCELLED -> "伺服器顯示此提醒已取消，未有建立新提醒；請重新設定。"
            BusAlertState.FAILED -> "伺服器顯示此提醒傳送失敗，未有建立新提醒；請重新設定。"
            BusAlertState.ARMED -> "伺服器未能確認新提醒已生效，請稍後重試。"
        }

    private fun nonCancelledDeleteMessage(record: BusAlertRecord): String =
        when (record.state) {
            BusAlertState.SENDING -> "提醒正在傳送中，未能取消。"
            BusAlertState.SENT -> "提醒已發出，未能取消。"
            BusAlertState.EXPIRED -> "提醒已過期，無需取消。"
            BusAlertState.FAILED -> "提醒傳送失敗，已結束。"
            BusAlertState.ARMED -> "伺服器仍顯示提醒為已設定狀態，未能確認取消，請稍後再試。"
            BusAlertState.CANCELLED -> "已取消此到站提醒。"
        }

    internal companion object {
        const val MAX_SENDING_RECONCILE_ATTEMPTS = 6
        const val MIN_SENDING_RECONCILE_INTERVAL_MS = 15_000L
        const val SENDING_RECONCILE_EXPIRY_GRACE_MS = 5 * 60_000L

        internal fun hasRemainingAutoSendingReconcileWork(
            record: BusAlertRecord,
            tracker: SendingReconcileTracker?,
            nowEpochMillis: Long,
        ): Boolean {
            if (record.state != BusAlertState.SENDING) return false
            val attempts = tracker?.attempts ?: 0
            if (attempts >= MAX_SENDING_RECONCILE_ATTEMPTS) return false
            val pastGrace = nowEpochMillis >= record.expiresAtEpochMillis + SENDING_RECONCILE_EXPIRY_GRACE_MS
            if (pastGrace && tracker?.checkedAfterExpiry == true) return false
            return true
        }

        internal fun shouldPollSendingRecord(
            record: BusAlertRecord,
            tracker: SendingReconcileTracker?,
            nowEpochMillis: Long,
            force: Boolean,
        ): Boolean {
            if (record.state != BusAlertState.SENDING) return false
            if (tracker != null && nowEpochMillis - tracker.lastAttemptEpochMillis < MIN_SENDING_RECONCILE_INTERVAL_MS) {
                return false
            }
            if (force) return true
            return hasRemainingAutoSendingReconcileWork(
                record = record,
                tracker = tracker,
                nowEpochMillis = nowEpochMillis,
            )
        }
    }
}
