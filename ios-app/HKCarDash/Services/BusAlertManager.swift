// Central state & orchestration store for 香港有格 one-shot KMB bus arrival alerts.
// Shared across BusMapScreen station board and Today KMB route board sheets.
// - Requests notification permission ONLY after user taps 開啟提醒.
// - Shows armed state ONLY after server 200/201 confirmation with state == .armed.
// - Reuses one UUIDv4 alertId per arm attempt across transient retries until definitive response.
// - Handles 409 (including DELETE during sending), lost Keychain credentials, and missing APNs token faithfully.
import Foundation
import UIKit
import UserNotifications

// MARK: - Push System Abstraction (Never simulates APNs tokens in production)

@MainActor
protocol BusAlertPushSystem {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAlertAuthorization() async -> (granted: Bool, status: UNAuthorizationStatus)
    func registerForRemoteNotifications()
}

@MainActor
final class SystemBusAlertPush: BusAlertPushSystem {
    func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    func requestAlertAuthorization() async -> (granted: Bool, status: UNAuthorizationStatus) {
        let granted = (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        let status = await authorizationStatus()
        return (granted, status)
    }

    func registerForRemoteNotifications() {
        UIApplication.shared.registerForRemoteNotifications()
    }
}

// MARK: - Manager

@MainActor
final class BusAlertManager: ObservableObject {
    static let shared = BusAlertManager()

    let baseURL: URL?
    var isConfigured: Bool { baseURL != nil }

    @Published private(set) var alertsByTargetKey: [String: BusAlertRecord] = [:]
    @Published private(set) var pendingArmAttemptsByTargetKey: [String: PendingArmAttempt] = [:]
    @Published private(set) var permissionStatus: UNAuthorizationStatus = .notDetermined
    @Published private(set) var inFlightTargetKeys: Set<String> = []
    @Published private(set) var lastErrorByTargetKey: [String: String] = [:]
    @Published private(set) var hasLiveAPNsToken: Bool = false

    private let apiClient: BusAlertAPIClient?
    private let credentialStore: BusAlertCredentialStore
    private let pushSystem: BusAlertPushSystem
    private let defaults: UserDefaults
    private let tokenTimeoutNanoseconds: UInt64

    private struct RegistrationKey: Equatable {
        let installId: String
        let tokenHex: String
    }

    private var apnsTokenHex: String?
    private var lastRegisteredTokenHex: String?
    private var lastRegisteredInstallId: String?
    private var inFlightRegistration: (id: UUID, key: RegistrationKey, task: Task<Void, Error>)?
    private var tokenWaiters: [UUID: CheckedContinuation<Result<String, Error>, Never>] = [:]

    private var storeEpoch: UInt64 = 0
    private var targetRevision: [String: UInt64] = [:]

    struct PendingArmAttempt: Codable, Equatable {
        let alertId: String
        let leadMinutes: BusAlertLeadMinutes
        /// Nil means the unresolved attempt is an immediate alert. Missing on older persisted files.
        var notifyWindow: BusAlertNotifyWindow? = nil
    }

    private struct PersistedStoreEnvelope: Codable {
        let installId: String
        let alerts: [String: BusAlertRecord]
        let pendingArmAttempts: [String: PendingArmAttempt]

        init(
            installId: String,
            alerts: [String: BusAlertRecord],
            pendingArmAttempts: [String: PendingArmAttempt] = [:]
        ) {
            self.installId = installId
            self.alerts = alerts
            self.pendingArmAttempts = pendingArmAttempts
        }

        enum CodingKeys: String, CodingKey {
            case installId, alerts, pendingArmAttempts
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.installId = try c.decode(String.self, forKey: .installId)
            self.alerts = try c.decodeIfPresent([String: BusAlertRecord].self, forKey: .alerts) ?? [:]
            self.pendingArmAttempts = try c.decodeIfPresent([String: PendingArmAttempt].self, forKey: .pendingArmAttempts) ?? [:]
        }
    }
    private static let persistedAlertsKey = "busAlertsActiveRecordsV1"

    enum TokenError: Error, LocalizedError {
        case registrationFailed(String)
        case timedOut

        var errorDescription: String? {
            switch self {
            case .registrationFailed(let detail):
                return "未能取得 APNs 推送權杖：\(detail)"
            case .timedOut:
                return "等候 APNs 推送權杖逾時。請確認裝置已連線及使用已簽署推送權限嘅版本（模擬器不支援 APNs）。"
            }
        }
    }

    init(
        baseURL: URL? = BusAlertConfig.resolveBaseURL(),
        transport: BusAlertHTTPTransport = URLSessionBusAlertTransport(),
        credentialStore: BusAlertCredentialStore = BusAlertCredentialStore(),
        pushSystem: BusAlertPushSystem? = nil,
        defaults: UserDefaults = .standard,
        tokenTimeoutNanoseconds: UInt64 = 10_000_000_000
    ) {
        self.baseURL = baseURL
        self.apiClient = baseURL.map { BusAlertAPIClient(baseURL: $0, transport: transport) }
        self.credentialStore = credentialStore
        self.pushSystem = pushSystem ?? SystemBusAlertPush()
        self.defaults = defaults
        self.tokenTimeoutNanoseconds = tokenTimeoutNanoseconds
        hydratePersistedAlerts()
    }

    // MARK: - Query Helpers

    func record(for target: BusAlertTarget, now: Date = Date()) -> BusAlertRecord? {
        guard let rec = alertsByTargetKey[target.canonicalKey] else { return nil }
        if rec.isEffectivelyExpired(now: now) {
            return rec.replacing(state: .expired)
        }
        return rec
    }

    func isConfirmedArmed(for target: BusAlertTarget, now: Date = Date()) -> Bool {
        guard let rec = record(for: target, now: now) else { return false }
        return rec.state == .armed && !rec.isEffectivelyExpired(now: now)
    }

    func pendingArmAttempt(for target: BusAlertTarget) -> PendingArmAttempt? {
        pendingArmAttemptsByTargetKey[target.canonicalKey]
    }

    func isInFlight(for target: BusAlertTarget) -> Bool {
        inFlightTargetKeys.contains(target.canonicalKey)
    }

    func errorMessage(for target: BusAlertTarget) -> String? {
        lastErrorByTargetKey[target.canonicalKey]
    }

    func clearError(for target: BusAlertTarget) {
        lastErrorByTargetKey.removeValue(forKey: target.canonicalKey)
    }

    // MARK: - Permission & APNs Token Lifecycle

    func refreshPermissionStatus() async {
        permissionStatus = await pushSystem.authorizationStatus()
    }

    /// Called at launch / foreground without prompting the user. Registers for remote
    /// notifications ONLY if the service is configured and permission is already granted.
    func registerForRemoteNotificationsIfAlreadyAuthorized() async {
        await refreshPermissionStatus()
        guard isConfigured else { return }
        switch permissionStatus {
        case .authorized, .provisional, .ephemeral:
            pushSystem.registerForRemoteNotifications()
        default:
            break
        }
    }

    func didReceiveAPNsDeviceToken(_ tokenHex: String) {
        let normalized = tokenHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        let changed = (apnsTokenHex != normalized)
        apnsTokenHex = normalized
        hasLiveAPNsToken = true

        let waiters = Array(tokenWaiters.values)
        tokenWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: .success(normalized))
        }

        // If installation credentials already exist and token rotated, sync silently unless a resumed arm owns registration.
        if changed, waiters.isEmpty, let client = apiClient, let creds = credentialStore.loadExisting() {
            let startEpoch = storeEpoch
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.registerInstallationIfNeeded(
                        installId: creds.installId,
                        tokenHex: normalized
                    ) {
                        try await client.registerInstallation(credentials: creds, apnsTokenHex: normalized)
                    }
                } catch BusAlertAPIError.invalidCredentials {
                    guard self.storeEpoch == startEpoch,
                          self.isCurrentRegistration(installId: creds.installId, tokenHex: normalized) else {
                        return
                    }
                    self.handleLostCredentials(clearKeychain: true)
                } catch {
                    // Token will be re-synced on next arm attempt.
                }
            }
        }
    }

    func didFailToRegisterForRemoteNotifications(_ error: Error) {
        let detail = error.localizedDescription
        let waiters = Array(tokenWaiters.values)
        tokenWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: .failure(TokenError.registrationFailed(detail)))
        }
    }

    // MARK: - Notification Delivery Updates

    func markAlertSent(alertId: String) {
        updateAlertState(alertId: alertId, newState: .sent)
    }

    func markAlertExpired(alertId: String) {
        updateAlertState(alertId: alertId, newState: .expired)
    }

    // MARK: - Arm One-Shot Alert

    func arm(
        target: BusAlertTarget,
        leadMinutes: BusAlertLeadMinutes,
        notifyWindow: BusAlertNotifyWindow? = nil
    ) async {
        let key = target.canonicalKey
        guard !inFlightTargetKeys.contains(key) else { return }
        inFlightTargetKeys.insert(key)
        bumpRevision(for: key)
        lastErrorByTargetKey.removeValue(forKey: key)
        defer { inFlightTargetKeys.remove(key) }

        guard let client = apiClient else {
            lastErrorByTargetKey[key] = BusAlertAPIError.notConfigured.userMessage
            return
        }

        if let notifyWindow, let reason = notifyWindow.rejectionReason() {
            lastErrorByTargetKey[key] = reason
            return
        }

        // 1. Request notification permission ONLY after user taps 開啟提醒.
        let currentStatus = await pushSystem.authorizationStatus()
        permissionStatus = currentStatus
        if currentStatus == .notDetermined {
            let result = await pushSystem.requestAlertAuthorization()
            permissionStatus = result.status
            if !result.granted {
                lastErrorByTargetKey[key] = "你未允許通知權限，請到系統「設定」開啟通知後再試。"
                return
            }
        } else if currentStatus == .denied {
            lastErrorByTargetKey[key] = "系統通知權限已關閉，請到「設定」開啟通知。"
            return
        }

        // 2. Obtain real APNs device token (fail visibly if unavailable; never simulate).
        let tokenHex: String
        switch await obtainAPNsToken() {
        case .success(let hex):
            tokenHex = hex
        case .failure(let error):
            lastErrorByTargetKey[key] = error.localizedDescription
            return
        }

        // 3. Load or create device-local Keychain credentials (UUID + 32B base64url secret).
        guard let loaded = credentialStore.loadOrCreate() else {
            lastErrorByTargetKey[key] = "未能存取裝置 Keychain 憑證，請稍後再試。"
            return
        }
        var creds = loaded.credentials
        if loaded.wasCreated {
            // Keychain was empty or lost — never keep stale alerts or pending attempts from a prior installation.
            clearLocalAlerts()
        }

        // 4. Register installation (and rotate token if changed).
        do {
            let initialCreds = creds
            try await registerInstallationIfNeeded(
                installId: initialCreds.installId,
                tokenHex: tokenHex
            ) {
                try await client.registerInstallation(credentials: initialCreds, apnsTokenHex: tokenHex)
            }
        } catch BusAlertAPIError.invalidCredentials {
            guard isCurrentRegistration(installId: creds.installId, tokenHex: tokenHex) else {
                return
            }
            // Server rejected this installId/secret pair -> rotate cleanly once.
            clearLocalAlerts()
            guard let rotated = credentialStore.rotate() else {
                lastErrorByTargetKey[key] = BusAlertAPIError.invalidCredentials.userMessage
                return
            }
            creds = rotated
            do {
                try await registerInstallationIfNeeded(
                    installId: rotated.installId,
                    tokenHex: tokenHex
                ) {
                    try await client.registerInstallation(credentials: rotated, apnsTokenHex: tokenHex)
                }
            } catch is CancellationError {
                return
            } catch let retryErr as BusAlertAPIError {
                lastErrorByTargetKey[key] = retryErr.userMessage
                return
            } catch {
                lastErrorByTargetKey[key] = BusAlertAPIError.transportError(error.localizedDescription).userMessage
                return
            }
        } catch is CancellationError {
            return
        } catch let err as BusAlertAPIError {
            lastErrorByTargetKey[key] = err.userMessage
            return
        } catch {
            lastErrorByTargetKey[key] = BusAlertAPIError.transportError(error.localizedDescription).userMessage
            return
        }

        // 5. Reconcile any unresolved pending attempt before generating a new alertId or changing
        //    lead/window, and persist that identity BEFORE issuing PUT for crash safety.
        //    A scheduled identity is never replaced by an immediate PUT while it is still unresolved.
        let alertId: String
        let isRetryingPendingAttempt: Bool
        let windowForPut: BusAlertNotifyWindow?
        if let existingAttempt = pendingArmAttemptsByTargetKey[key] {
            if existingAttempt.leadMinutes == leadMinutes && existingAttempt.notifyWindow == notifyWindow {
                alertId = existingAttempt.alertId
                windowForPut = existingAttempt.notifyWindow
                isRetryingPendingAttempt = true
                persistAlerts(installId: creds.installId)
            } else {
                // Reconcile pending alertId via GET before creating a new id or changing lead.
                do {
                    let serverRecord = try await client.getAlert(credentials: creds, alertId: existingAttempt.alertId)
                    guard serverRecord.id.lowercased() == existingAttempt.alertId.lowercased() else {
                        lastErrorByTargetKey[key] = BusAlertAPIError.invalidResponse.userMessage
                        return
                    }
                    guard matchesScheduledResponse(serverRecord, for: key, pending: existingAttempt) else {
                        lastErrorByTargetKey[key] = Self.unconfirmedScheduleMessage
                        return
                    }
                    pendingArmAttemptsByTargetKey.removeValue(forKey: key)
                    alertsByTargetKey[key] = serverRecord
                    bumpRevision(for: key)
                    persistAlerts(installId: creds.installId)
                    if (serverRecord.state.isActive && !serverRecord.isEffectivelyExpired()) || serverRecord.state == .sent {
                        if serverRecord.state.isActive {
                            lastErrorByTargetKey[key] = activeAlertChangeMessage(serverRecord)
                        }
                        return
                    }
                    // Confirmed terminal (.cancelled / .expired / .failed): safe to allocate fresh alertId.
                    let freshId = UUID().uuidString.lowercased()
                    pendingArmAttemptsByTargetKey[key] = PendingArmAttempt(
                        alertId: freshId,
                        leadMinutes: leadMinutes,
                        notifyWindow: notifyWindow)
                    bumpRevision(for: key)
                    persistAlerts(installId: creds.installId)
                    alertId = freshId
                    windowForPut = notifyWindow
                    isRetryingPendingAttempt = false
                } catch BusAlertAPIError.notFound {
                    // Server confirmed pending alertId does not exist; clear pending without overwriting unrelated records.
                    pendingArmAttemptsByTargetKey.removeValue(forKey: key)
                    if alertsByTargetKey[key]?.id.lowercased() == existingAttempt.alertId.lowercased() {
                        alertsByTargetKey.removeValue(forKey: key)
                    }
                    let freshId = UUID().uuidString.lowercased()
                    pendingArmAttemptsByTargetKey[key] = PendingArmAttempt(
                        alertId: freshId,
                        leadMinutes: leadMinutes,
                        notifyWindow: notifyWindow)
                    bumpRevision(for: key)
                    persistAlerts(installId: creds.installId)
                    alertId = freshId
                    windowForPut = notifyWindow
                    isRetryingPendingAttempt = false
                } catch BusAlertAPIError.invalidCredentials {
                    handleLostCredentials(clearKeychain: true)
                    lastErrorByTargetKey[key] = BusAlertAPIError.invalidCredentials.userMessage
                    return
                } catch let err as BusAlertAPIError {
                    lastErrorByTargetKey[key] = err.userMessage
                    return
                } catch {
                    lastErrorByTargetKey[key] = BusAlertAPIError.transportError(error.localizedDescription).userMessage
                    return
                }
            }
        } else {
            let freshId = UUID().uuidString.lowercased()
            pendingArmAttemptsByTargetKey[key] = PendingArmAttempt(
                alertId: freshId,
                leadMinutes: leadMinutes,
                notifyWindow: notifyWindow)
            bumpRevision(for: key)
            persistAlerts(installId: creds.installId)
            alertId = freshId
            windowForPut = notifyWindow
            isRetryingPendingAttempt = false
        }

        // 6. Immediate alerts stay on /alerts/{alertId}. Scheduled alerts use /scheduled-alerts/{alertId}.
        do {
            let record: BusAlertRecord
            if let windowForPut {
                record = try await client.armScheduledAlert(
                    credentials: creds,
                    alertId: alertId,
                    target: target,
                    leadMinutes: leadMinutes,
                    window: windowForPut)
            } else {
                record = try await client.armAlert(
                    credentials: creds,
                    alertId: alertId,
                    target: target,
                    leadMinutes: leadMinutes)
            }
            pendingArmAttemptsByTargetKey.removeValue(forKey: key)
            alertsByTargetKey[key] = record
            bumpRevision(for: key)
            persistAlerts(installId: creds.installId)
            if record.state != .armed {
                lastErrorByTargetKey[key] = "伺服器回報提醒狀態為「\(stateDisplayText(record.state))」。"
            }
        } catch let err as BusAlertAPIError {
            if err == .invalidCredentials {
                handleLostCredentials(clearKeychain: true)
            } else if isRetryingPendingAttempt, Self.preservesPendingOnRetry(err) {
                // Retrying a previously persisted uncertain alertId that receives 429/409 does not
                // prove the prior PUT failed on the server: preserve pending identity & lead until
                // an authoritative GET resolves it or the user cancels this exact alertId.
                persistAlerts(installId: creds.installId)
            } else if err.isDefinitiveArmError {
                pendingArmAttemptsByTargetKey.removeValue(forKey: key)
                if case .conflict(let serverState, _) = err,
                   let serverState,
                   let existing = alertsByTargetKey[key],
                   existing.id.lowercased() == alertId.lowercased() {
                    alertsByTargetKey[key] = replacingState(existing, with: serverState)
                }
                bumpRevision(for: key)
                persistAlerts(installId: creds.installId)
            }
            // Non-definitive errors (503/transport/invalidResponse) keep pendingArmAttemptsByTargetKey[key] persisted.
            lastErrorByTargetKey[key] = err.userMessage
        } catch {
            // Non-definitive transport error: keep pendingArmAttemptsByTargetKey[key] persisted for safe reconciliation/retry.
            lastErrorByTargetKey[key] = BusAlertAPIError.transportError(error.localizedDescription).userMessage
        }
    }

    // MARK: - Cancel Alert (Faithful 409, Pending Unknown Path, & Lost Credentials Handling)

    func cancel(target: BusAlertTarget) async {
        let key = target.canonicalKey
        guard !inFlightTargetKeys.contains(key) else { return }

        let pending = pendingArmAttemptsByTargetKey[key]
        let existing = alertsByTargetKey[key]
        guard let alertId = pending?.alertId ?? existing?.id else { return }

        inFlightTargetKeys.insert(key)
        bumpRevision(for: key)
        lastErrorByTargetKey.removeValue(forKey: key)
        defer { inFlightTargetKeys.remove(key) }

        guard let client = apiClient else {
            lastErrorByTargetKey[key] = BusAlertAPIError.notConfigured.userMessage
            return
        }

        guard let creds = credentialStore.loadExisting() else {
            // Lost Keychain credentials: cannot authenticate DELETE on server; clear stale local state truthfully.
            handleLostCredentials(clearKeychain: false)
            lastErrorByTargetKey[key] = "裝置憑證已遺失，無法向伺服器取消舊提醒，已清除本地狀態。"
            return
        }

        do {
            let finalState = try await client.cancelAlert(credentials: creds, alertId: alertId)
            if pendingArmAttemptsByTargetKey[key]?.alertId.lowercased() == alertId.lowercased() {
                pendingArmAttemptsByTargetKey.removeValue(forKey: key)
            }
            if let existing, existing.id.lowercased() == alertId.lowercased() {
                alertsByTargetKey[key] = replacingState(existing, with: finalState)
            }
            bumpRevision(for: key)
            persistAlerts(installId: creds.installId)
        } catch let err as BusAlertAPIError {
            switch err {
            case .conflict(let serverState, _):
                // 409 during `sending` or terminal state: NEVER claim cancellation!
                if let serverState, let existing, existing.id.lowercased() == alertId.lowercased() {
                    alertsByTargetKey[key] = replacingState(existing, with: serverState)
                    if pendingArmAttemptsByTargetKey[key]?.alertId.lowercased() == alertId.lowercased() {
                        pendingArmAttemptsByTargetKey.removeValue(forKey: key)
                    }
                } else if let refreshed = try? await client.getAlert(credentials: creds, alertId: alertId),
                          refreshed.id.lowercased() == alertId.lowercased() {
                    alertsByTargetKey[key] = refreshed
                    if pendingArmAttemptsByTargetKey[key]?.alertId.lowercased() == alertId.lowercased() {
                        pendingArmAttemptsByTargetKey.removeValue(forKey: key)
                    }
                }
                bumpRevision(for: key)
                persistAlerts(installId: creds.installId)
                lastErrorByTargetKey[key] = err.userMessage
            case .notFound:
                if pendingArmAttemptsByTargetKey[key]?.alertId.lowercased() == alertId.lowercased() {
                    pendingArmAttemptsByTargetKey.removeValue(forKey: key)
                }
                if alertsByTargetKey[key]?.id.lowercased() == alertId.lowercased() {
                    alertsByTargetKey.removeValue(forKey: key)
                }
                bumpRevision(for: key)
                persistAlerts(installId: creds.installId)
            case .invalidCredentials:
                handleLostCredentials(clearKeychain: true)
                lastErrorByTargetKey[key] = err.userMessage
            default:
                lastErrorByTargetKey[key] = err.userMessage
            }
        } catch {
            lastErrorByTargetKey[key] = BusAlertAPIError.transportError(error.localizedDescription).userMessage
        }
    }

    // MARK: - Reconcile Alert Status from Server (Race-Safe Against Cancel / Sent / Arm)

    func refreshAlert(for target: BusAlertTarget) async {
        await reconcileTarget(key: target.canonicalKey)
    }

    /// Safely reconciles all unresolved pending attempts and active alerts (e.g. on app foreground).
    func reconcileAllAlerts() async {
        guard isConfigured else { return }
        let keys = Set(pendingArmAttemptsByTargetKey.keys)
            .union(alertsByTargetKey.filter { $0.value.state.isActive }.keys)
        for key in keys {
            await reconcileTarget(key: key)
        }
    }

    private func reconcileTarget(key: String) async {
        guard !inFlightTargetKeys.contains(key), let client = apiClient else { return }

        let alertIdToCheck: String
        if let pending = pendingArmAttemptsByTargetKey[key] {
            alertIdToCheck = pending.alertId
        } else if let existing = alertsByTargetKey[key], existing.state.isActive {
            alertIdToCheck = existing.id
        } else {
            return
        }

        guard let creds = credentialStore.loadExisting() else {
            handleLostCredentials(clearKeychain: false)
            return
        }

        let startEpoch = storeEpoch
        let startRev = targetRevision[key] ?? 0

        do {
            let latest = try await client.getAlert(credentials: creds, alertId: alertIdToCheck)
            // Discard stale GET if store reset, target mutated (cancel/sent/arm), or an action is now in flight.
            guard storeEpoch == startEpoch,
                  (targetRevision[key] ?? 0) == startRev,
                  !inFlightTargetKeys.contains(key),
                  latest.id.lowercased() == alertIdToCheck.lowercased() else {
                return
            }
            if let pending = pendingArmAttemptsByTargetKey[key] {
                guard matchesScheduledResponse(latest, for: key, pending: pending) else {
                    lastErrorByTargetKey[key] = Self.unconfirmedScheduleMessage
                    return
                }
            } else if let current = alertsByTargetKey[key], current.id.lowercased() == latest.id.lowercased() {
                let matchesWindow = current.schedule?.matchesWireWindow(latest.schedule) ?? (latest.schedule == nil)
                guard matchesWindow else {
                    lastErrorByTargetKey[key] = Self.unconfirmedScheduleMessage
                    return
                }
            }
            // Never regress an already-terminal local state for the same alert back to active.
            if let current = alertsByTargetKey[key],
               current.id.lowercased() == latest.id.lowercased(),
               current.state.isTerminal,
               latest.state.isActive {
                return
            }
            if pendingArmAttemptsByTargetKey[key]?.alertId.lowercased() == alertIdToCheck.lowercased() {
                pendingArmAttemptsByTargetKey.removeValue(forKey: key)
            }
            alertsByTargetKey[key] = latest
            lastErrorByTargetKey.removeValue(forKey: key)
            persistAlerts(installId: creds.installId)
        } catch BusAlertAPIError.notFound {
            guard storeEpoch == startEpoch,
                  (targetRevision[key] ?? 0) == startRev,
                  !inFlightTargetKeys.contains(key) else {
                return
            }
            if pendingArmAttemptsByTargetKey[key]?.alertId.lowercased() == alertIdToCheck.lowercased() {
                pendingArmAttemptsByTargetKey.removeValue(forKey: key)
            }
            if alertsByTargetKey[key]?.id.lowercased() == alertIdToCheck.lowercased() {
                alertsByTargetKey.removeValue(forKey: key)
            }
            lastErrorByTargetKey.removeValue(forKey: key)
            persistAlerts(installId: creds.installId)
        } catch BusAlertAPIError.invalidCredentials {
            guard storeEpoch == startEpoch else { return }
            handleLostCredentials(clearKeychain: true)
            lastErrorByTargetKey[key] = BusAlertAPIError.invalidCredentials.userMessage
        } catch {
            // Keep existing / pending record on transient network failure; expiry check still applies truthfully.
        }
    }

    // MARK: - Private Helpers

    private static let unconfirmedScheduleMessage = "伺服器未能確認原定時段，可以取消呢次提醒。"

    private func matchesScheduledResponse(_ record: BusAlertRecord, for key: String, pending: PendingArmAttempt) -> Bool {
        guard let expected = pending.notifyWindow else { return record.schedule == nil }
        return record.matchesTargetKey(key) && record.leadMinutes == pending.leadMinutes.rawValue &&
            expected.matchesWireWindow(record.schedule)
    }

    private func isCurrentRegistration(installId: String, tokenHex: String) -> Bool {
        apnsTokenHex == tokenHex && credentialStore.loadExisting()?.installId == installId
    }

    private func registerInstallationIfNeeded(
        installId: String,
        tokenHex: String,
        perform: @escaping @MainActor () async throws -> Void
    ) async throws {
        let key = RegistrationKey(installId: installId, tokenHex: tokenHex)

        while true {
            guard isCurrentRegistration(installId: installId, tokenHex: tokenHex) else {
                throw CancellationError()
            }
            if lastRegisteredInstallId == installId && lastRegisteredTokenHex == tokenHex {
                return
            }
            if let pending = inFlightRegistration {
                if pending.key == key {
                    do {
                        try await pending.task.value
                    } catch {
                        guard isCurrentRegistration(installId: installId, tokenHex: tokenHex) else {
                            throw CancellationError()
                        }
                        throw error
                    }
                    guard isCurrentRegistration(installId: installId, tokenHex: tokenHex) else {
                        throw CancellationError()
                    }
                    return
                }
                _ = try? await pending.task.value
                continue
            }
            break
        }

        let taskId = UUID()
        let task = Task<Void, Error> { @MainActor [weak self] in
            defer {
                if let self, self.inFlightRegistration?.id == taskId {
                    self.inFlightRegistration = nil
                }
            }
            guard let self, self.isCurrentRegistration(installId: installId, tokenHex: tokenHex) else {
                throw CancellationError()
            }
            do {
                try await perform()
            } catch {
                guard self.isCurrentRegistration(installId: installId, tokenHex: tokenHex) else {
                    throw CancellationError()
                }
                throw error
            }
            guard self.isCurrentRegistration(installId: installId, tokenHex: tokenHex) else {
                throw CancellationError()
            }
            self.lastRegisteredTokenHex = tokenHex
            self.lastRegisteredInstallId = installId
        }
        inFlightRegistration = (id: taskId, key: key, task: task)
        do {
            try await task.value
        } catch {
            guard isCurrentRegistration(installId: installId, tokenHex: tokenHex) else {
                throw CancellationError()
            }
            throw error
        }
        guard isCurrentRegistration(installId: installId, tokenHex: tokenHex) else {
            throw CancellationError()
        }
    }

    private static func preservesPendingOnRetry(_ error: BusAlertAPIError) -> Bool {
        switch error {
        case .rateLimited, .conflict:
            return true
        default:
            return false
        }
    }

    private func bumpRevision(for key: String) {
        targetRevision[key] = (targetRevision[key] ?? 0) &+ 1
    }

    private func obtainAPNsToken() async -> Result<String, Error> {
        if let existing = apnsTokenHex, !existing.isEmpty {
            return .success(existing)
        }
        let waiterId = UUID()
        return await withCheckedContinuation { continuation in
            tokenWaiters[waiterId] = continuation
            pushSystem.registerForRemoteNotifications()
            let timeout = tokenTimeoutNanoseconds
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: timeout)
                guard let self, let waiter = self.tokenWaiters.removeValue(forKey: waiterId) else { return }
                waiter.resume(returning: .failure(TokenError.timedOut))
            }
        }
    }

    private func handleLostCredentials(clearKeychain: Bool) {
        if clearKeychain {
            credentialStore.clear()
        }
        lastRegisteredInstallId = nil
        lastRegisteredTokenHex = nil
        clearLocalAlerts()
    }

    private func clearLocalAlerts() {
        storeEpoch &+= 1
        targetRevision.removeAll()
        alertsByTargetKey.removeAll()
        pendingArmAttemptsByTargetKey.removeAll()
        defaults.removeObject(forKey: Self.persistedAlertsKey)
    }

    private func updateAlertState(alertId: String, newState: BusAlertState) {
        let normId = alertId.lowercased()
        var mutated = false
        if let pendingEntry = pendingArmAttemptsByTargetKey.first(where: { $0.value.alertId.lowercased() == normId }) {
            pendingArmAttemptsByTargetKey.removeValue(forKey: pendingEntry.key)
            bumpRevision(for: pendingEntry.key)
            mutated = true
        }
        if let entry = alertsByTargetKey.first(where: { $0.value.id.lowercased() == normId }) {
            alertsByTargetKey[entry.key] = replacingState(entry.value, with: newState)
            bumpRevision(for: entry.key)
            mutated = true
        }
        if mutated, let creds = credentialStore.loadExisting() {
            persistAlerts(installId: creds.installId)
        }
    }

    private func replacingState(_ record: BusAlertRecord, with newState: BusAlertState) -> BusAlertRecord {
        record.replacing(state: newState)
    }

    private func activeAlertChangeMessage(_ record: BusAlertRecord) -> String {
        if let schedule = record.schedule {
            return "伺服器已有進行中嘅指定時段提醒（香港時間 \(schedule.readout)，提前 \(record.leadMinutes) 分鐘），請先取消再更改。未改為即時提醒。"
        }
        return "伺服器已有進行中嘅提醒（提前 \(record.leadMinutes) 分鐘），請先取消再更改時間。"
    }

    private func hydratePersistedAlerts() {
        guard let creds = credentialStore.loadExisting(),
              let data = defaults.data(forKey: Self.persistedAlertsKey),
              let envelope = try? JSONDecoder().decode(PersistedStoreEnvelope.self, from: data),
              envelope.installId == creds.installId else {
            defaults.removeObject(forKey: Self.persistedAlertsKey)
            return
        }
        // Keep non-expired active alerts and unresolved pending attempts across app relaunch.
        let now = Date()
        alertsByTargetKey = envelope.alerts.filter { _, rec in
            rec.state.isActive && !rec.isEffectivelyExpired(now: now)
        }
        pendingArmAttemptsByTargetKey = envelope.pendingArmAttempts
    }

    private func persistAlerts(installId: String) {
        let envelope = PersistedStoreEnvelope(
            installId: installId,
            alerts: alertsByTargetKey,
            pendingArmAttempts: pendingArmAttemptsByTargetKey)
        if let data = try? JSONEncoder().encode(envelope) {
            defaults.set(data, forKey: Self.persistedAlertsKey)
        }
    }

    private func stateDisplayText(_ state: BusAlertState) -> String {
        switch state {
        case .armed: return "已開啟"
        case .sending: return "發送中"
        case .sent: return "已發送"
        case .cancelled: return "已取消"
        case .expired: return "已過期"
        case .failed: return "發送失敗"
        }
    }
}
