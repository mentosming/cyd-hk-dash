package com.kmai.hkcardash.alerts

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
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

/**
 * Coordinates installation registration, token rotation, idempotent one-shot alert
 * arming/cancellation, and stale-state preservation.
 */
class BusAlertRepository(
    val config: BusAlertConfig,
    private val storage: BusAlertStorage,
    private val tokenProvider: FcmTokenProvider,
    private val apiClient: BusAlertsApiClient? = config.normalizedBaseUrl?.let { BusAlertsApiClient(it) },
    private val clock: Clock = Clock.systemUTC(),
    private val uuidGenerator: () -> String = { UUID.randomUUID().toString().lowercase() },
) {
    private data class PendingArmAttempt(
        val alertId: String,
        val leadMinutes: Int,
        val stopSequence: Int?,
    )

    private val mutex = Mutex()
    private val pendingAttempts = LinkedHashMap<String, PendingArmAttempt>()

    private val _alertsByTargetKey = MutableStateFlow(storage.readAllAlerts())
    val alertsByTargetKey: StateFlow<Map<String, BusAlertRecord>> = _alertsByTargetKey.asStateFlow()

    fun currentRecordFor(targetKey: String): BusAlertRecord? = _alertsByTargetKey.value[targetKey]

    /**
     * Arms a one-shot bus arrival alert.
     *
     * - Reuses the same UUIDv4 `alertId` across retries for the same target + leadMinutes
     *   until a definitive server response (200/201/409/422) is received.
     * - Never reuses terminal alert IDs.
     * - Marks armed ONLY after backend confirmation.
     */
    suspend fun armAlert(
        target: BusAlertTarget,
        leadMinutes: Int,
    ): BusAlertActionResult = mutex.withLock {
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

        val existing = _alertsByTargetKey.value[target.targetKey]
        val now = clock.millis()
        if (existing != null && existing.effectiveState(now).isActiveOnServer) {
            return@withLock BusAlertActionResult.Confirmed(existing)
        }

        val credentials = storage.getOrCreateCredentials()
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
            leadMinutes = normalizedLead,
            stopSequence = target.stopSequence,
            existingRecord = existing,
        )

        when (val response = client.upsertAlert(credentials, attempt.alertId, target, normalizedLead)) {
            is BusAlertsApiResult.Success -> {
                pendingAttempts.remove(target.targetKey)
                persistAlertLocked(response.value)
                BusAlertActionResult.Confirmed(response.value)
            }
            is BusAlertsApiResult.Conflict -> {
                pendingAttempts.remove(target.targetKey)
                response.currentAlert?.let { persistAlertLocked(it) }
                BusAlertActionResult.Error(
                    message = response.message,
                    preservedRecord = response.currentAlert ?: _alertsByTargetKey.value[target.targetKey],
                )
            }
            is BusAlertsApiResult.ValidationError -> {
                pendingAttempts.remove(target.targetKey)
                BusAlertActionResult.Error(response.message)
            }
            is BusAlertsApiResult.AuthError -> {
                clearRegisteredTokenLocked()
                BusAlertActionResult.Error(response.message)
            }
            is BusAlertsApiResult.RateLimited -> BusAlertActionResult.Error(response.message)
            is BusAlertsApiResult.UpstreamUnavailable -> BusAlertActionResult.Error(response.message)
            is BusAlertsApiResult.NotFound -> {
                pendingAttempts.remove(target.targetKey)
                BusAlertActionResult.Error(response.message)
            }
            is BusAlertsApiResult.NetworkError -> BusAlertActionResult.Error(response.message)
        }
    }

    /**
     * Reconciles a locally tracked non-terminal alert with the backend on sheet reopen.
     * Preserves stale/terminal states without wiping them.
     */
    suspend fun reconcileAlert(targetKey: String): BusAlertRecord? = mutex.withLock {
        val local = _alertsByTargetKey.value[targetKey] ?: return@withLock null
        val client = apiClient
        if (!config.isFullyConfigured || client == null) {
            return@withLock local
        }
        if (local.state.isTerminal) {
            return@withLock local
        }

        val credentials = storage.getOrCreateCredentials()
        when (val response = client.getAlert(credentials, local.id)) {
            is BusAlertsApiResult.Success -> {
                persistAlertLocked(response.value)
                response.value
            }
            is BusAlertsApiResult.NotFound -> {
                val now = clock.millis()
                val updated = if (local.state == BusAlertState.ARMED && local.expiresAtEpochMillis <= now) {
                    local.copy(state = BusAlertState.EXPIRED).also { persistAlertLocked(it) }
                } else {
                    local
                }
                updated
            }
            else -> local
        }
    }

    /**
     * Idempotently cancels an unsent alert.
     * On HTTP 409 (e.g. `sending`), updates and preserves the server's current state
     * and NEVER claims cancellation.
     */
    suspend fun cancelAlert(targetKey: String): BusAlertActionResult = mutex.withLock {
        val local = _alertsByTargetKey.value[targetKey]
            ?: return@withLock BusAlertActionResult.Error("目前沒有進行中的提醒。")
        val client = apiClient
        if (!config.isFullyConfigured || client == null) {
            return@withLock BusAlertActionResult.MissingConfig(
                config.missingConfigMessageTc ?: "此建置未設定到站提醒服務，未能取消提醒。"
            )
        }
        val credentials = storage.getOrCreateCredentials()

        when (val response = client.cancelAlert(credentials, local.id)) {
            is BusAlertsApiResult.Success -> {
                pendingAttempts.remove(targetKey)
                val updated = response.value ?: local.copy(state = BusAlertState.CANCELLED)
                persistAlertLocked(updated)
                BusAlertActionResult.Confirmed(updated)
            }
            is BusAlertsApiResult.Conflict -> {
                val current = response.currentAlert ?: local
                response.currentAlert?.let { persistAlertLocked(it) }
                BusAlertActionResult.Error(
                    message = response.message,
                    preservedRecord = current,
                )
            }
            is BusAlertsApiResult.NotFound -> BusAlertActionResult.Error(
                message = response.message,
                preservedRecord = local,
            )
            is BusAlertsApiResult.AuthError -> {
                clearRegisteredTokenLocked()
                BusAlertActionResult.Error(response.message, preservedRecord = local)
            }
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
        val trimmed = newToken.trim()
        if (trimmed.isEmpty()) return@withLock false

        val currentState = storage.readRegistrationState()
        storage.saveRegistrationState(currentState.copy(cachedFcmToken = trimmed))

        val client = apiClient
        if (!config.isFullyConfigured || client == null) {
            return@withLock false
        }
        val credentials = storage.getOrCreateCredentials()
        return@withLock when (client.registerInstallation(credentials, trimmed)) {
            is BusAlertsApiResult.Success -> {
                storage.saveRegistrationState(
                    TokenRegistrationState(
                        registeredToken = trimmed,
                        registeredBaseUrl = client.normalizedBaseUrl,
                        cachedFcmToken = trimmed,
                    )
                )
                true
            }
            else -> false
        }
    }

    /**
     * Marks a locally tracked alert as SENT when a validated FCM push is delivered.
     */
    suspend fun onPushDelivered(payload: BusAlertPushPayload) = mutex.withLock {
        val currentMap = _alertsByTargetKey.value
        val existing = currentMap[payload.targetKey]
            ?: currentMap.values.firstOrNull { it.id == payload.alertId }
            ?: return@withLock
        if (existing.id == payload.alertId && existing.state != BusAlertState.SENT) {
            pendingAttempts.remove(existing.targetKey)
            persistAlertLocked(existing.copy(state = BusAlertState.SENT))
        }
    }

    private suspend fun resolveFcmToken(): String? {
        val live = try {
            tokenProvider.getToken()?.trim()?.takeIf { it.isNotEmpty() }
        } catch (_: Exception) {
            null
        }
        if (live != null) {
            val reg = storage.readRegistrationState()
            if (reg.cachedFcmToken != live) {
                storage.saveRegistrationState(reg.copy(cachedFcmToken = live))
            }
            return live
        }
        return storage.readRegistrationState().cachedFcmToken?.trim()?.takeIf { it.isNotEmpty() }
    }

    private suspend fun ensureInstallationRegisteredLocked(
        client: BusAlertsApiClient,
        credentials: InstallationCredentials,
        token: String,
    ): BusAlertActionResult? {
        val reg = storage.readRegistrationState()
        if (reg.registeredToken == token && reg.registeredBaseUrl == client.normalizedBaseUrl) {
            return null
        }
        return when (val res = client.registerInstallation(credentials, token)) {
            is BusAlertsApiResult.Success -> {
                storage.saveRegistrationState(
                    TokenRegistrationState(
                        registeredToken = token,
                        registeredBaseUrl = client.normalizedBaseUrl,
                        cachedFcmToken = token,
                    )
                )
                null
            }
            is BusAlertsApiResult.AuthError -> BusAlertActionResult.Error(res.message)
            is BusAlertsApiResult.ValidationError -> BusAlertActionResult.Error(res.message)
            is BusAlertsApiResult.RateLimited -> BusAlertActionResult.Error(res.message)
            is BusAlertsApiResult.UpstreamUnavailable -> BusAlertActionResult.Error(res.message)
            is BusAlertsApiResult.Conflict -> BusAlertActionResult.Error(res.message)
            is BusAlertsApiResult.NotFound -> BusAlertActionResult.Error(res.message)
            is BusAlertsApiResult.NetworkError -> BusAlertActionResult.Error(res.message)
        }
    }

    private fun getOrCreatePendingAttemptLocked(
        targetKey: String,
        leadMinutes: Int,
        stopSequence: Int?,
        existingRecord: BusAlertRecord?,
    ): PendingArmAttempt {
        val current = pendingAttempts[targetKey]
        if (
            current != null &&
            current.leadMinutes == leadMinutes &&
            current.stopSequence == stopSequence &&
            (existingRecord == null || existingRecord.id != current.alertId || !existingRecord.state.isTerminal)
        ) {
            return current
        }
        val fresh = PendingArmAttempt(
            alertId = uuidGenerator(),
            leadMinutes = leadMinutes,
            stopSequence = stopSequence,
        )
        pendingAttempts[targetKey] = fresh
        return fresh
    }

    private fun clearRegisteredTokenLocked() {
        val reg = storage.readRegistrationState()
        storage.saveRegistrationState(
            reg.copy(
                registeredToken = null,
                registeredBaseUrl = null,
            )
        )
    }

    private fun persistAlertLocked(record: BusAlertRecord) {
        val updated = LinkedHashMap(_alertsByTargetKey.value)
        updated[record.targetKey] = record
        storage.saveAllAlerts(updated)
        _alertsByTargetKey.value = updated
    }
}
