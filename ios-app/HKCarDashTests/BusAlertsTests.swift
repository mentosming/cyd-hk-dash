// Unit tests for 香港有格 one-shot KMB bus arrival alerts (iOS APNs client,
// Keychain credentials, HTTP contract, notification payload routing, and UI state).
import SwiftUI
import UserNotifications
import XCTest
@testable import HKCarDash

// MARK: - Test Doubles

private final class InMemorySecretStorage: BusAlertSecretStorage {
    var data: Data?
    func read() -> Data? { data }
    @discardableResult func write(_ data: Data) -> Bool {
        self.data = data
        return true
    }
    func delete() { data = nil }
}

private final class MockHTTPTransport: BusAlertHTTPTransport, @unchecked Sendable {
    struct RecordedRequest {
        let method: String
        let url: String
        let authHeader: String?
        let bodyJSON: [String: Any]?
    }

    private let lock = NSLock()
    private var handlers: [@Sendable (URLRequest) async throws -> (Int, Data)] = []
    private(set) var requests: [RecordedRequest] = []

    func enqueue(status: Int, json: [String: Any] = [:]) {
        let data = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        enqueue(status: status, data: data)
    }

    func enqueue(status: Int, data: Data) {
        lock.lock()
        handlers.append { _ in (status, data) }
        lock.unlock()
    }

    func enqueueAsync(_ handler: @escaping @Sendable (URLRequest) async throws -> (Int, Data)) {
        lock.lock()
        handlers.append(handler)
        lock.unlock()
    }

    func enqueueError(_ error: Error) {
        lock.lock()
        handlers.append { _ in throw error }
        lock.unlock()
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let bodyJSON: [String: Any]? = request.httpBody.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        let rec = RecordedRequest(
            method: request.httpMethod ?? "GET",
            url: request.url?.absoluteString ?? "",
            authHeader: request.value(forHTTPHeaderField: "Authorization"),
            bodyJSON: bodyJSON)

        lock.lock()
        requests.append(rec)
        let handler = handlers.isEmpty ? nil : handlers.removeFirst()
        lock.unlock()

        guard let handler else {
            throw URLError(.badServerResponse)
        }
        let (status, data) = try await handler(request)
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://alerts.example.com")!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!
        return (data, response)
    }
}

@MainActor
private final class AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for w in pending { w.resume() }
    }
}

@MainActor
private final class MockPushSystem: BusAlertPushSystem {
    var status: UNAuthorizationStatus = .notDetermined
    var grantOnRequest: Bool = true
    var requestCount = 0
    var registerRemoteCount = 0
    var onRegisterRemote: (() -> Void)?

    func authorizationStatus() async -> UNAuthorizationStatus {
        status
    }

    func requestAlertAuthorization() async -> (granted: Bool, status: UNAuthorizationStatus) {
        requestCount += 1
        status = grantOnRequest ? .authorized : .denied
        return (grantOnRequest, status)
    }

    func registerForRemoteNotifications() {
        registerRemoteCount += 1
        onRegisterRemote?()
    }
}

// MARK: - Tests

@MainActor
final class BusAlertsTests: XCTestCase {
    private let sampleStopId = "1234567890ABCDEF"
    private let sampleBaseURL = URL(string: "https://alerts.example.com")!

    private var testDefaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "BusAlertsTests.\(UUID().uuidString)"
        testDefaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        testDefaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func sampleTarget(seq: Int? = 12) -> BusAlertTarget {
        BusAlertTarget(
            stopId: sampleStopId,
            stopName: "旺角奶路臣街",
            route: "1A",
            direction: "O",
            serviceType: 1,
            stopSequence: seq,
            destTc: "中秀茂坪")
    }

    // MARK: 1. Config URL validation

    func testBaseURLRejectsNonHTTPSAndUnexpandedValues() {
        XCTAssertNil(BusAlertConfig.resolveBaseURL(raw: nil))
        XCTAssertNil(BusAlertConfig.resolveBaseURL(raw: ""))
        XCTAssertNil(BusAlertConfig.resolveBaseURL(raw: "   "))
        XCTAssertNil(BusAlertConfig.resolveBaseURL(raw: "$(BUS_ALERTS_BASE_URL)"))
        XCTAssertNil(BusAlertConfig.resolveBaseURL(raw: "http://127.0.0.1:8080"))
        XCTAssertNil(BusAlertConfig.resolveBaseURL(raw: "https://"))
        XCTAssertNil(BusAlertConfig.resolveBaseURL(raw: "https://user:pass@alerts.example.com"))
        XCTAssertNil(BusAlertConfig.resolveBaseURL(raw: "https://alerts.example.com?foo=bar"))

        XCTAssertEqual(
            BusAlertConfig.resolveBaseURL(raw: "https://alerts.example.com/")?.absoluteString,
            "https://alerts.example.com")
        XCTAssertEqual(
            BusAlertConfig.resolveBaseURL(raw: "https://alerts.example.com/api/")?.absoluteString,
            "https://alerts.example.com/api")
    }

    // MARK: 2. Eligibility (KMB only, no CTB / MTR / unknown stop)

    func testEligibilityRejectsCTBMTRAndUnknownStop() {
        // Valid KMB
        let valid = BusAlertTarget.validated(
            op: "kmb", stopId: "abcdef0123456789", stopName: "尖沙咀碼頭",
            route: "1a", dir: "o", serviceType: "1", stopSeq: 3, destTc: "中秀茂坪")
        XCTAssertNotNil(valid)
        XCTAssertEqual(valid?.stopId, "ABCDEF0123456789")
        XCTAssertEqual(valid?.route, "1A")
        XCTAssertEqual(valid?.direction, "O")
        XCTAssertEqual(valid?.serviceType, 1)
        XCTAssertEqual(valid?.stopSequence, 3)

        // Reject CTB
        XCTAssertNil(BusAlertTarget.validated(
            op: "ctb", stopId: sampleStopId, stopName: "中環",
            route: "6", dir: "O", serviceType: "1", stopSeq: 1, destTc: "赤柱"))

        // Reject MTR
        XCTAssertNil(BusAlertTarget.validated(
            op: "mtr", stopId: sampleStopId, stopName: "將軍澳",
            route: "TKL", dir: "O", serviceType: "1", stopSeq: 1, destTc: "寶琳"))

        // Reject unknown / malformed stop ID
        XCTAssertNil(BusAlertTarget.validated(
            op: "kmb", stopId: "SHORT_STOP", stopName: "未知",
            route: "1A", dir: "O", serviceType: "1", stopSeq: 1, destTc: "中秀茂坪"))
        XCTAssertNil(BusAlertTarget.validated(
            op: "kmb", stopId: nil, stopName: nil,
            route: "1A", dir: "O", serviceType: "1", stopSeq: 1, destTc: "中秀茂坪"))
    }

    // MARK: 3. Keychain credentials format (UUIDv4 + 43-char base64url 32B secret)

    func testCredentialsStorePersistsUUIDAnd43CharSecretTogether() throws {
        let storage = InMemorySecretStorage()
        let store = BusAlertCredentialStore(storage: storage)

        XCTAssertNil(store.loadExisting())
        let created = try XCTUnwrap(store.loadOrCreate())
        XCTAssertTrue(created.wasCreated)
        XCTAssertTrue(created.credentials.isValid)
        XCTAssertEqual(created.credentials.secret.count, 43)
        XCTAssertEqual(BusAlertCredentials.decodeBase64URL(created.credentials.secret)?.count, 32)
        XCTAssertNotNil(UUID(uuidString: created.credentials.installId))

        let reloaded = try XCTUnwrap(store.loadOrCreate())
        XCTAssertFalse(reloaded.wasCreated)
        XCTAssertEqual(reloaded.credentials, created.credentials)
    }

    // MARK: 4. Typed APNs payload validation & cold/warm routing

    func testNotificationPayloadValidationAndExpiredDrop() {
        let now = ISO8601DateFormatter().date(from: "2026-07-17T14:30:00Z")!
        let alertUUIDv4 = "11111111-2222-4333-8444-555555555555"
        let canonicalDeepLink =
            "hkcardash://bus/stop?stopId=\(sampleStopId)&route=1A&direction=I&serviceType=2&stopSequence=14&alertId=\(alertUUIDv4)"

        let validUserInfo: [AnyHashable: Any] = [
            "version": "1",
            "type": "bus_arrival_alert",
            "alertId": alertUUIDv4,
            "stopId": sampleStopId,
            "route": "1A",
            "direction": "I",
            "serviceType": 2,
            "stopSequence": 14,
            "etaAt": "2026-07-17T22:35:00+08:00",
            "stopName": "旺角奶路臣街",
            "expiresAt": "2026-07-17T23:30:00+08:00",
            "deepLink": canonicalDeepLink,
        ]

        if case .valid(let payload) = BusAlertNotificationPayload.parse(userInfo: validUserInfo, now: now) {
            XCTAssertEqual(payload.version, "1")
            XCTAssertEqual(payload.type, "bus_arrival_alert")
            XCTAssertEqual(payload.alertId, alertUUIDv4)
            XCTAssertEqual(payload.stopId, sampleStopId)
            XCTAssertEqual(payload.route, "1A")
            XCTAssertEqual(payload.direction, "I")
            XCTAssertEqual(payload.serviceType, 2)
            XCTAssertEqual(payload.stopSequence, 14)
            XCTAssertEqual(payload.stopName, "旺角奶路臣街")
            XCTAssertEqual(payload.etaClockText, "22:35")
            let req = payload.focusRequest
            XCTAssertEqual(req.stopId, sampleStopId)
            XCTAssertEqual(req.route, "1A")
            XCTAssertEqual(req.dir, "I")
            XCTAssertEqual(req.serviceType, "2")
            XCTAssertEqual(req.stopSeq, 14)
        } else {
            XCTFail("Expected valid notification payload")
        }

        // Expired payload must be dropped and suppressed in foreground
        var expiredInfo = validUserInfo
        expiredInfo["expiresAt"] = "2026-07-17T14:29:00Z"
        XCTAssertEqual(
            BusAlertNotificationPayload.parse(userInfo: expiredInfo, now: now),
            .expired(alertId: alertUUIDv4))

        // Incorrect version or type must be rejected as malformed and suppressed (never presented)
        var wrongVersionInfo = validUserInfo
        wrongVersionInfo["version"] = "2"
        XCTAssertEqual(BusAlertNotificationPayload.parse(userInfo: wrongVersionInfo, now: now), .malformed)

        var wrongTypeInfo = validUserInfo
        wrongTypeInfo["type"] = "unexpected_bus_type"
        XCTAssertEqual(BusAlertNotificationPayload.parse(userInfo: wrongTypeInfo, now: now), .malformed)

        // Deep link disagreement with payload fields must be rejected as malformed
        var mismatchDeepLinkInfo = validUserInfo
        mismatchDeepLinkInfo["deepLink"] =
            "hkcardash://bus/stop?stopId=\(sampleStopId)&route=2A&direction=I&serviceType=2&stopSequence=14&alertId=\(alertUUIDv4)"
        XCTAssertEqual(BusAlertNotificationPayload.parse(userInfo: mismatchDeepLinkInfo, now: now), .malformed)

        var mismatchSeqDeepLinkInfo = validUserInfo
        mismatchSeqDeepLinkInfo["deepLink"] =
            "hkcardash://bus/stop?stopId=\(sampleStopId)&route=1A&direction=I&serviceType=2&stopSequence=99&alertId=\(alertUUIDv4)"
        XCTAssertEqual(BusAlertNotificationPayload.parse(userInfo: mismatchSeqDeepLinkInfo, now: now), .malformed)

        // String JSON types for integer APNs fields or naive timestamps must be rejected
        var stringServiceTypeInfo = validUserInfo
        stringServiceTypeInfo["serviceType"] = "2"
        XCTAssertEqual(BusAlertNotificationPayload.parse(userInfo: stringServiceTypeInfo, now: now), .malformed)

        var naiveTimestampInfo = validUserInfo
        naiveTimestampInfo["etaAt"] = "2026-07-17T22:35:00"
        XCTAssertEqual(BusAlertNotificationPayload.parse(userInfo: naiveTimestampInfo, now: now), .malformed)

        // Malformed stopId rejected as malformed bus alert
        var badInfo = validUserInfo
        badInfo["stopId"] = "INVALID"
        XCTAssertEqual(BusAlertNotificationPayload.parse(userInfo: badInfo, now: now), .malformed)

        // Foreground presentation:
        // - valid bus alert -> present
        // - expired bus alert -> suppressed
        // - malformed/unexpected bus alert -> suppressed
        // - non-bus local notification (e.g., Sushiro with empty userInfo) -> still presented!
        XCTAssertEqual(
            BusAlertAppDelegate.foregroundPresentationOptions(
                for: BusAlertNotificationPayload.parse(userInfo: validUserInfo, now: now)),
            [.banner, .list, .sound])
        XCTAssertEqual(
            BusAlertAppDelegate.foregroundPresentationOptions(
                for: BusAlertNotificationPayload.parse(userInfo: expiredInfo, now: now)),
            [])
        XCTAssertEqual(
            BusAlertAppDelegate.foregroundPresentationOptions(
                for: BusAlertNotificationPayload.parse(userInfo: wrongVersionInfo, now: now)),
            [])
        XCTAssertEqual(
            BusAlertAppDelegate.foregroundPresentationOptions(
                for: BusAlertNotificationPayload.parse(userInfo: mismatchDeepLinkInfo, now: now)),
            [])
        XCTAssertEqual(
            BusAlertAppDelegate.foregroundPresentationOptions(
                for: BusAlertNotificationPayload.parse(userInfo: [:], now: now)),
            [.banner, .list, .sound])
    }

    func testColdLaunchPendingRouteRestoredOnRouterAttachAndDeepLinksPreserved() {
        let routeBuffer = BusAlertRouteBuffer()

        // Cold launch: notification tap arrives before Router attaches
        let req = Router.BusStopFocusRequest(
            stopId: sampleStopId, route: "1A", dir: "O", serviceType: "2", stopSeq: 12)
        routeBuffer.enqueueOrDeliverFocus(req)

        let router = Router()
        XCTAssertEqual(router.tab, .dashboard)
        XCTAssertNil(router.busFocusRequest)

        routeBuffer.attachRouter(router)
        XCTAssertEqual(router.tab, .map)
        XCTAssertEqual(router.mapMode, .bus)
        XCTAssertEqual(router.busFocusRequest?.stopId, sampleStopId)
        XCTAssertEqual(router.busFocusRequest?.route, "1A")
        XCTAssertEqual(router.busFocusRequest?.dir, "O")
        XCTAssertEqual(router.busFocusRequest?.serviceType, "2")
        XCTAssertEqual(router.busFocusRequest?.stopSeq, 12)

        // Existing hkcardash://tab/<name> deep links still work
        router.open(URL(string: "hkcardash://tab/device")!)
        XCTAssertEqual(router.tab, .device)

        // Warm delivery: notification tap arrives while Router is already attached
        let warmStopId = "FEDCBA0987654321"
        let warmReq = Router.BusStopFocusRequest(
            stopId: warmStopId, route: "6C", dir: "I", serviceType: "1", stopSeq: 7)
        routeBuffer.enqueueOrDeliverFocus(warmReq)
        XCTAssertEqual(router.tab, .map)
        XCTAssertEqual(router.mapMode, .bus)
        XCTAssertEqual(router.busFocusRequest?.stopId, warmStopId)
        XCTAssertEqual(router.busFocusRequest?.route, "6C")
        XCTAssertEqual(router.busFocusRequest?.dir, "I")
        XCTAssertEqual(router.busFocusRequest?.serviceType, "1")
        XCTAssertEqual(router.busFocusRequest?.stopSeq, 7)

        // Weak router release: pending request is buffered instead of discarded until next attach
        let weakBuffer = BusAlertRouteBuffer()
        do {
            let ephemeralRouter = Router()
            weakBuffer.attachRouter(ephemeralRouter)
        }
        weakBuffer.enqueueOrDeliverFocus(req)
        let reattachedRouter = Router()
        weakBuffer.attachRouter(reattachedRouter)
        XCTAssertEqual(reattachedRouter.tab, .map)
        XCTAssertEqual(reattachedRouter.mapMode, .bus)
        XCTAssertEqual(reattachedRouter.busFocusRequest?.stopId, sampleStopId)
        XCTAssertEqual(reattachedRouter.busFocusRequest?.route, "1A")
        XCTAssertEqual(reattachedRouter.busFocusRequest?.dir, "O")
        XCTAssertEqual(reattachedRouter.busFocusRequest?.serviceType, "2")
        XCTAssertEqual(reattachedRouter.busFocusRequest?.stopSeq, 12)

        // Exact branch highlight matcher distinguishes dir, serviceType, and seq
        let mapModel = BusMapModel()
        mapModel.highlightedBranch = .init(route: "1A", dir: "O", serviceType: "2", seq: 12)
        XCTAssertTrue(mapModel.matchesHighlight(
            KMBBranchKey(stopId: sampleStopId, route: "1A", dir: "O", serviceType: "2", seq: 12)))
        XCTAssertFalse(mapModel.matchesHighlight(
            KMBBranchKey(stopId: sampleStopId, route: "1A", dir: "I", serviceType: "2", seq: 12)))
        XCTAssertFalse(mapModel.matchesHighlight(
            KMBBranchKey(stopId: sampleStopId, route: "1A", dir: "O", serviceType: "1", seq: 12)))
        XCTAssertFalse(mapModel.matchesHighlight(
            KMBBranchKey(stopId: sampleStopId, route: "1A", dir: "O", serviceType: "2", seq: 24)))
    }

    // MARK: 5. Arming, Retry Idempotency, 409 Cancel, Missing Token, Lost Credentials

    func testArmOpensPermissionOnlyOnTapAndConfirmsOnlyOnServerResponse() async {
        let storage = InMemorySecretStorage()
        let transport = MockHTTPTransport()
        let push = MockPushSystem()
        let manager = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push,
            defaults: testDefaults,
            tokenTimeoutNanoseconds: 200_000_000)

        // Permission must NOT be requested before user taps 開啟提醒
        XCTAssertEqual(push.requestCount, 0)

        let target = sampleTarget()
        push.onRegisterRemote = { [weak manager] in
            manager?.didReceiveAPNsDeviceToken("aabbccddeeff00112233445566778899")
        }

        // 1) PUT installation -> 201
        transport.enqueue(status: 201, json: ["ok": true])
        // 2) First PUT alert -> 503 transient upstream error (must NOT show armed!)
        transport.enqueue(status: 503, json: ["error": "KMB upstream unavailable"])

        await manager.arm(target: target, leadMinutes: .five)
        XCTAssertEqual(push.requestCount, 1)
        XCTAssertFalse(manager.isConfirmedArmed(for: target))
        XCTAssertNotNil(manager.errorMessage(for: target))
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(transport.requests[0].method, "PUT")
        XCTAssertEqual(transport.requests[0].bodyJSON?["platform"] as? String, "ios")
        XCTAssertEqual(transport.requests[0].bodyJSON?["token"] as? String, "aabbccddeeff00112233445566778899")
        let firstAlertURL = transport.requests[1].url

        // 3) Retry PUT alert -> 201 armed; MUST reuse exact same UUIDv4 alertId!
        let expiresISO = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let alertId = firstAlertURL.components(separatedBy: "/").last!
        transport.enqueue(status: 201, json: [
            "id": alertId,
            "state": "armed",
            "expiresAt": expiresISO,
            "stopId": sampleStopId,
            "route": "1A",
            "direction": "O",
            "serviceType": 1,
            "stopSequence": 12,
            "leadMinutes": 5,
        ])

        await manager.arm(target: target, leadMinutes: .five)
        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertEqual(transport.requests[2].url, firstAlertURL) // idempotent alertId reuse
        XCTAssertEqual(transport.requests[2].bodyJSON?["serviceType"] as? Int, 1)
        XCTAssertEqual(transport.requests[2].bodyJSON?["stopSequence"] as? Int, 12)
        XCTAssertEqual(transport.requests[2].bodyJSON?["leadMinutes"] as? Int, 5)
        XCTAssertTrue(manager.isConfirmedArmed(for: target))
        XCTAssertNil(manager.errorMessage(for: target))
    }

    func testMissingAPNsTokenFailsVisiblyNeverSimulates() async {
        let storage = InMemorySecretStorage()
        let transport = MockHTTPTransport()
        let push = MockPushSystem()
        let manager = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push,
            defaults: testDefaults,
            tokenTimeoutNanoseconds: 100_000_000)

        push.onRegisterRemote = { [weak manager] in
            manager?.didFailToRegisterForRemoteNotifications(
                NSError(domain: "APNs", code: 3010, userInfo: [NSLocalizedDescriptionKey: "Remote notifications are not supported in the simulator"]))
        }

        let target = sampleTarget()
        await manager.arm(target: target, leadMinutes: .five)
        XCTAssertFalse(manager.isConfirmedArmed(for: target))
        XCTAssertEqual(transport.requests.count, 0)
        XCTAssertNotNil(manager.errorMessage(for: target))
    }

    func testCancel409DuringSendingNeverClaimsCancellation() async {
        let storage = InMemorySecretStorage()
        let transport = MockHTTPTransport()
        let push = MockPushSystem()
        let manager = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push,
            defaults: testDefaults)

        push.onRegisterRemote = { [weak manager] in
            manager?.didReceiveAPNsDeviceToken("00112233445566778899aabbccddeeff")
        }

        let target = sampleTarget()
        let expiresISO = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        transport.enqueue(status: 200, json: ["ok": true])
        transport.enqueue(status: 201, json: [
            "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            "state": "armed",
            "expiresAt": expiresISO,
            "stopId": sampleStopId,
            "route": "1A",
            "direction": "O",
            "serviceType": 1,
            "stopSequence": 12,
            "leadMinutes": 5,
        ])
        await manager.arm(target: target, leadMinutes: .five)
        XCTAssertTrue(manager.isConfirmedArmed(for: target))

        // DELETE returns 409 with current state = sending
        transport.enqueue(status: 409, json: ["state": "sending", "error": "Alert is currently sending"])
        await manager.cancel(target: target)

        XCTAssertEqual(manager.record(for: target)?.state, .sending)
        XCTAssertNotEqual(manager.record(for: target)?.state, .cancelled)
        XCTAssertNotNil(manager.errorMessage(for: target))
    }

    func testLostKeychainCredentialsClearsStaleLocalStateFaithfully() async {
        let storage = InMemorySecretStorage()
        let transport = MockHTTPTransport()
        let push = MockPushSystem()
        let manager = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push,
            defaults: testDefaults)

        push.onRegisterRemote = { [weak manager] in
            manager?.didReceiveAPNsDeviceToken("ffeeddccbbaa99887766554433221100")
        }

        let target = sampleTarget()
        let expiresISO = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        transport.enqueue(status: 200, json: ["ok": true])
        transport.enqueue(status: 201, json: [
            "id": "11111111-1111-1111-1111-111111111111",
            "state": "armed",
            "expiresAt": expiresISO,
            "stopId": sampleStopId,
            "route": "1A",
            "direction": "O",
            "serviceType": 1,
            "stopSequence": 12,
            "leadMinutes": 5,
        ])
        await manager.arm(target: target, leadMinutes: .five)
        XCTAssertTrue(manager.isConfirmedArmed(for: target))

        // Simulate Keychain wipe / lost credentials before cancel
        storage.delete()
        await manager.cancel(target: target)

        XCTAssertNil(manager.record(for: target))
        XCTAssertNotNil(manager.errorMessage(for: target))
        // Must NOT have attempted DELETE without valid credentials
        XCTAssertEqual(transport.requests.count, 2)
    }

    func testBusAlertSheetRendersWithoutCrashWhenUnconfigured() {
        let manager = BusAlertManager(
            baseURL: nil,
            credentialStore: BusAlertCredentialStore(storage: InMemorySecretStorage()),
            pushSystem: MockPushSystem(),
            defaults: testDefaults)
        XCTAssertFalse(manager.isConfigured)

        let hc = UIHostingController(rootView: BusAlertSheet(target: sampleTarget(), manager: manager))
        hc.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        hc.view.layoutIfNeeded()
        XCTAssertNotNil(hc.view)
    }

    // MARK: 6. Canonical hkcardash://bus/stop Router.open Support

    func testRouterOpensCanonicalBusStopDeepLinkAndPreservesTabLinks() {
        let router = Router()
        let alertUUIDv4 = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        let canonicalURL = URL(
            string: "hkcardash://bus/stop?stopId=\(sampleStopId)&route=1A&direction=I&serviceType=2&stopSequence=14&alertId=\(alertUUIDv4)")!

        // Cold open via canonical bus deep link
        router.open(canonicalURL)
        XCTAssertEqual(router.tab, .map)
        XCTAssertEqual(router.mapMode, .bus)
        XCTAssertEqual(router.busFocusRequest?.stopId, sampleStopId)
        XCTAssertEqual(router.busFocusRequest?.route, "1A")
        XCTAssertEqual(router.busFocusRequest?.dir, "I")
        XCTAssertEqual(router.busFocusRequest?.serviceType, "2")
        XCTAssertEqual(router.busFocusRequest?.stopSeq, 14)

        // Existing widget tab deep link preserved
        router.open(URL(string: "hkcardash://tab/settings")!)
        XCTAssertEqual(router.tab, .settings)

        // Warm open via another canonical bus deep link
        let warmStopId = "FEDCBA0987654321"
        let warmURL = URL(
            string: "hkcardash://bus/stop?stopId=\(warmStopId)&route=6C&direction=O&serviceType=1")!
        router.open(warmURL)
        XCTAssertEqual(router.tab, .map)
        XCTAssertEqual(router.mapMode, .bus)
        XCTAssertEqual(router.busFocusRequest?.stopId, warmStopId)
        XCTAssertEqual(router.busFocusRequest?.route, "6C")
        XCTAssertEqual(router.busFocusRequest?.dir, "O")
        XCTAssertEqual(router.busFocusRequest?.serviceType, "1")
        XCTAssertNil(router.busFocusRequest?.stopSeq)

        // Malformed bus deep link must be ignored without clobbering state
        let priorToken = router.busFocusRequest?.token
        router.open(URL(string: "hkcardash://bus/stop?stopId=BAD&route=1A&direction=O&serviceType=1")!)
        XCTAssertEqual(router.busFocusRequest?.token, priorToken)
        XCTAssertEqual(router.busFocusRequest?.stopId, warmStopId)
    }

    // MARK: 7. Persisted Unresolved Arm Attempt, Relaunch, GET Reconciliation, & Safe 404

    func testPersistedPendingArmAttemptRestoresAcrossRelaunchAndReconcilesBeforeLeadChange() async {
        let storage = InMemorySecretStorage()
        let transport1 = MockHTTPTransport()
        let push1 = MockPushSystem()
        push1.status = .authorized
        let manager1 = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport1,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push1,
            defaults: testDefaults)
        push1.onRegisterRemote = { [weak manager1] in
            manager1?.didReceiveAPNsDeviceToken("11223344556677889900aabbccddeeff")
        }

        let target = sampleTarget()
        // 1) PUT installation -> 201
        transport1.enqueue(status: 201, json: ["ok": true])
        // 2) PUT alert -> network timeout (unknown response path!)
        transport1.enqueueError(URLError(.timedOut))

        await manager1.arm(target: target, leadMinutes: .five)
        let pendingBeforeRelaunch = manager1.pendingArmAttempt(for: target)
        XCTAssertNotNil(pendingBeforeRelaunch)
        XCTAssertEqual(pendingBeforeRelaunch?.leadMinutes, .five)
        XCTAssertFalse(manager1.isConfirmedArmed(for: target))

        // Simulate app relaunch with fresh BusAlertManager backed by same Keychain & UserDefaults
        let transport2 = MockHTTPTransport()
        let push2 = MockPushSystem()
        push2.status = .authorized
        let manager2 = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport2,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push2,
            defaults: testDefaults)
        push2.onRegisterRemote = { [weak manager2] in
            manager2?.didReceiveAPNsDeviceToken("11223344556677889900aabbccddeeff")
        }

        XCTAssertEqual(manager2.pendingArmAttempt(for: target), pendingBeforeRelaunch)

        // Attempting to change lead to .ten MUST reconcile pending alertId via GET first!
        let expiresISO = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        transport2.enqueue(status: 200, json: ["ok": true]) // PUT installation
        transport2.enqueue(status: 200, json: [
            "id": pendingBeforeRelaunch!.alertId,
            "state": "armed",
            "expiresAt": expiresISO,
            "stopId": sampleStopId,
            "route": "1A",
            "direction": "O",
            "serviceType": 1,
            "stopSequence": 12,
            "leadMinutes": 5,
        ])

        await manager2.arm(target: target, leadMinutes: .ten)
        // Must have issued PUT installation + GET pending alertId, and NOT a duplicate PUT alert!
        XCTAssertEqual(transport2.requests.count, 2)
        XCTAssertEqual(transport2.requests[1].method, "GET")
        XCTAssertTrue(transport2.requests[1].url.hasSuffix("/alerts/\(pendingBeforeRelaunch!.alertId)"))
        XCTAssertNil(manager2.pendingArmAttempt(for: target))
        XCTAssertTrue(manager2.isConfirmedArmed(for: target))
        XCTAssertEqual(manager2.record(for: target)?.leadMinutes, 5)
    }

    func testPendingArmAttemptReconciles404WithoutStaleOverwriteAndAllowsCancel() async throws {
        let storage = InMemorySecretStorage()
        let transport = MockHTTPTransport()
        let push = MockPushSystem()
        push.status = .authorized
        let manager = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push,
            defaults: testDefaults)
        push.onRegisterRemote = { [weak manager] in
            manager?.didReceiveAPNsDeviceToken("aabb00112233445566778899ccddeeff")
        }

        let target = sampleTarget()
        // Arm with .five -> timeout -> unresolved pending attempt
        transport.enqueue(status: 201, json: ["ok": true])
        transport.enqueueError(URLError(.timedOut))
        await manager.arm(target: target, leadMinutes: .five)
        let pendingId = try XCTUnwrap(manager.pendingArmAttempt(for: target)?.alertId)

        // Cancel unresolved attempt -> DELETE returns 404 -> clears pending cleanly
        transport.enqueue(status: 404, json: ["error": "not_found"])
        await manager.cancel(target: target)
        XCTAssertEqual(transport.requests.last?.method, "DELETE")
        XCTAssertTrue(transport.requests.last?.url.hasSuffix("/alerts/\(pendingId)") == true)
        XCTAssertNil(manager.pendingArmAttempt(for: target))

        // Arm with .five -> timeout again, then change lead to .ten -> GET 404 -> PUT new alertId
        transport.enqueueError(URLError(.timedOut))
        await manager.arm(target: target, leadMinutes: .five)
        let secondPendingId = try XCTUnwrap(manager.pendingArmAttempt(for: target)?.alertId)
        XCTAssertNotEqual(secondPendingId, pendingId)

        let expiresISO = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        transport.enqueue(status: 404, json: ["error": "not_found"]) // GET reconciles 404
        transport.enqueueAsync { req in
            let newId = req.url?.lastPathComponent ?? ""
            let json: [String: Any] = [
                "id": newId,
                "state": "armed",
                "expiresAt": expiresISO,
                "stopId": "1234567890ABCDEF",
                "route": "1A",
                "direction": "O",
                "serviceType": 1,
                "stopSequence": 12,
                "leadMinutes": 10,
            ]
            return (201, try JSONSerialization.data(withJSONObject: json))
        }
        await manager.arm(target: target, leadMinutes: .ten)
        XCTAssertNil(manager.pendingArmAttempt(for: target))
        XCTAssertTrue(manager.isConfirmedArmed(for: target))
        XCTAssertEqual(manager.record(for: target)?.leadMinutes, 10)
        XCTAssertNotEqual(manager.record(for: target)?.id, secondPendingId)
    }

    // MARK: 8. Stale GET Refresh Must Not Overwrite Cancel or Sent

    func testStaleRefreshDoesNotOverwriteCancelOrSent() async {
        let storage = InMemorySecretStorage()
        let transport = MockHTTPTransport()
        let push = MockPushSystem()
        push.status = .authorized
        let manager = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push,
            defaults: testDefaults)
        push.onRegisterRemote = { [weak manager] in
            manager?.didReceiveAPNsDeviceToken("00112233445566778899aabbccddeeff")
        }

        let target = sampleTarget()
        let alertId = "22222222-3333-4444-8555-666666666666"
        let expiresISO = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        transport.enqueue(status: 200, json: ["ok": true])
        transport.enqueue(status: 201, json: [
            "id": alertId,
            "state": "armed",
            "expiresAt": expiresISO,
            "stopId": sampleStopId,
            "route": "1A",
            "direction": "O",
            "serviceType": 1,
            "stopSequence": 12,
            "leadMinutes": 5,
        ])
        await manager.arm(target: target, leadMinutes: .five)
        XCTAssertTrue(manager.isConfirmedArmed(for: target))

        // Pause a slow GET refresh in flight
        let startedGate = AsyncGate()
        let releaseGate = AsyncGate()
        transport.enqueueAsync { _ in
            await startedGate.open()
            await releaseGate.wait()
            let json: [String: Any] = [
                "id": alertId,
                "state": "armed",
                "expiresAt": expiresISO,
                "stopId": "1234567890ABCDEF",
                "route": "1A",
                "direction": "O",
                "serviceType": 1,
                "stopSequence": 12,
                "leadMinutes": 5,
            ]
            return (200, try JSONSerialization.data(withJSONObject: json))
        }

        let refreshTask = Task {
            await manager.refreshAlert(for: target)
        }
        await startedGate.wait()

        // While GET is in flight, notification arrives marking alert as .sent
        manager.markAlertSent(alertId: alertId)
        XCTAssertEqual(manager.record(for: target)?.state, .sent)

        // Release stale GET returning .armed -> MUST NOT overwrite .sent!
        releaseGate.open()
        await refreshTask.value
        XCTAssertEqual(manager.record(for: target)?.state, .sent)
    }

    // MARK: 9. Isolated APNs Token Waiter Timeout

    func testTokenWaiterTimeoutDoesNotAffectOtherWaiters() async {
        let storage = InMemorySecretStorage()
        let transport = MockHTTPTransport()
        let push = MockPushSystem()
        push.status = .authorized
        let manager = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push,
            defaults: testDefaults,
            tokenTimeoutNanoseconds: 300_000_000)

        let targetA = sampleTarget(seq: 1)
        let targetB = sampleTarget(seq: 2)
        let expiresISO = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        transport.enqueue(status: 201, json: ["ok": true])
        transport.enqueueAsync { req in
            let id = req.url?.lastPathComponent ?? ""
            let json: [String: Any] = [
                "id": id,
                "state": "armed",
                "expiresAt": expiresISO,
                "stopId": "1234567890ABCDEF",
                "route": "1A",
                "direction": "O",
                "serviceType": 1,
                "stopSequence": 2,
                "leadMinutes": 5,
            ]
            return (201, try JSONSerialization.data(withJSONObject: json))
        }

        let taskA = Task { await manager.arm(target: targetA, leadMinutes: .five) }
        try? await Task.sleep(nanoseconds: 150_000_000)
        let taskB = Task { await manager.arm(target: targetB, leadMinutes: .five) }

        // Wait past Waiter A's 300ms timeout (t~350ms), while Waiter B still has ~100ms remaining
        try? await Task.sleep(nanoseconds: 200_000_000)
        manager.didReceiveAPNsDeviceToken("abcdef0123456789abcdef0123456789")

        await taskA.value
        await taskB.value

        XCTAssertFalse(manager.isConfirmedArmed(for: targetA))
        XCTAssertNotNil(manager.errorMessage(for: targetA))
        XCTAssertTrue(manager.isConfirmedArmed(for: targetB))
        XCTAssertNil(manager.errorMessage(for: targetB))
    }

    // MARK: 10. HTTP 503 push_unavailable vs upstream_unavailable

    func testHTTP503PushUnavailableAndUpstreamUnavailableAreDistinct() async {
        let transport = MockHTTPTransport()
        let client = BusAlertAPIClient(baseURL: sampleBaseURL, transport: transport)
        let creds = BusAlertCredentials.generate()!
        let target = sampleTarget()

        transport.enqueue(status: 503, json: ["error": "push_unavailable", "message": "APNs provider unavailable"])
        do {
            _ = try await client.armAlert(
                credentials: creds,
                alertId: UUID().uuidString.lowercased(),
                target: target,
                leadMinutes: .five)
            XCTFail("Expected pushUnavailable error")
        } catch let err as BusAlertAPIError {
            guard case .pushUnavailable = err else {
                return XCTFail("Expected .pushUnavailable, got \(err)")
            }
            XCTAssertFalse(err.userMessage.contains("九巴"))
            XCTAssertTrue(err.userMessage.contains("推送"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        transport.enqueue(status: 503, json: ["error": "upstream_unavailable", "message": "KMB ETA timeout"])
        do {
            _ = try await client.armAlert(
                credentials: creds,
                alertId: UUID().uuidString.lowercased(),
                target: target,
                leadMinutes: .five)
            XCTFail("Expected upstreamUnavailable error")
        } catch let err as BusAlertAPIError {
            guard case .upstreamUnavailable = err else {
                return XCTFail("Expected .upstreamUnavailable, got \(err)")
            }
            XCTAssertTrue(err.userMessage.contains("九巴"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: 11. Retried Uncertain Pending Arm Preserves Pending Identity on 429 / 409

    func testRetryPendingArm429PreservesPersistedPendingUntilRecheckAdoptsArmed() async throws {
        let storage = InMemorySecretStorage()
        let transport1 = MockHTTPTransport()
        let push1 = MockPushSystem()
        push1.status = .authorized
        let manager1 = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport1,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push1,
            defaults: testDefaults)
        push1.onRegisterRemote = { [weak manager1] in
            manager1?.didReceiveAPNsDeviceToken("11223344556677889900aabbccddeeff")
        }

        let target = sampleTarget()
        // 1) First PUT installation -> 201, first PUT alert -> timeout (uncertain pending)
        transport1.enqueue(status: 201, json: ["ok": true])
        transport1.enqueueError(URLError(.timedOut))
        await manager1.arm(target: target, leadMinutes: .five)

        let pending = try XCTUnwrap(manager1.pendingArmAttempt(for: target))
        XCTAssertEqual(pending.leadMinutes, .five)
        XCTAssertFalse(manager1.isConfirmedArmed(for: target))

        // 2) Retry same uncertain alertId -> 429 rateLimited must preserve pending & UI error
        transport1.enqueue(status: 429, json: ["error": "rate_limited", "message": "Too many requests"])
        await manager1.arm(target: target, leadMinutes: .five)

        XCTAssertEqual(transport1.requests.count, 3)
        XCTAssertEqual(transport1.requests[2].method, "PUT")
        XCTAssertTrue(transport1.requests[2].url.hasSuffix("/alerts/\(pending.alertId)"))
        XCTAssertEqual(manager1.pendingArmAttempt(for: target), pending)
        XCTAssertNotNil(manager1.errorMessage(for: target))
        XCTAssertFalse(manager1.isConfirmedArmed(for: target))

        // 3) Pending survives relaunch and authoritative GET adopts armed record
        let transport2 = MockHTTPTransport()
        let push2 = MockPushSystem()
        push2.status = .authorized
        let manager2 = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport2,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push2,
            defaults: testDefaults)
        XCTAssertEqual(manager2.pendingArmAttempt(for: target), pending)

        let expiresISO = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        transport2.enqueue(status: 200, json: [
            "id": pending.alertId,
            "state": "armed",
            "expiresAt": expiresISO,
            "stopId": sampleStopId,
            "route": "1A",
            "direction": "O",
            "serviceType": 1,
            "stopSequence": 12,
            "leadMinutes": 5,
        ])
        await manager2.refreshAlert(for: target)

        XCTAssertEqual(transport2.requests.count, 1)
        XCTAssertEqual(transport2.requests[0].method, "GET")
        XCTAssertTrue(transport2.requests[0].url.hasSuffix("/alerts/\(pending.alertId)"))
        XCTAssertNil(manager2.pendingArmAttempt(for: target))
        XCTAssertTrue(manager2.isConfirmedArmed(for: target))
        XCTAssertEqual(manager2.record(for: target)?.id, pending.alertId)
        XCTAssertEqual(manager2.record(for: target)?.leadMinutes, 5)
        XCTAssertNil(manager2.errorMessage(for: target))
    }

    func testRetryPendingArm409PreservesPersistedPendingAndAllowsCancelOfExactPriorId() async throws {
        let storage = InMemorySecretStorage()
        let transport1 = MockHTTPTransport()
        let push1 = MockPushSystem()
        push1.status = .authorized
        let manager1 = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport1,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push1,
            defaults: testDefaults)
        push1.onRegisterRemote = { [weak manager1] in
            manager1?.didReceiveAPNsDeviceToken("ffeeddccbbaa99887766554433221100")
        }

        let target = sampleTarget()
        // 1) First PUT installation -> 201, first PUT alert -> timeout (uncertain pending)
        transport1.enqueue(status: 201, json: ["ok": true])
        transport1.enqueueError(URLError(.timedOut))
        await manager1.arm(target: target, leadMinutes: .five)

        let pending = try XCTUnwrap(manager1.pendingArmAttempt(for: target))
        XCTAssertEqual(pending.leadMinutes, .five)

        // 2) Retry same uncertain alertId -> 409 conflict must preserve pending, keep UI error, and not invent state
        transport1.enqueue(status: 409, json: ["state": "sending", "error": "conflict", "message": "Alert state conflict"])
        await manager1.arm(target: target, leadMinutes: .five)

        XCTAssertEqual(transport1.requests.count, 3)
        XCTAssertEqual(transport1.requests[2].method, "PUT")
        XCTAssertTrue(transport1.requests[2].url.hasSuffix("/alerts/\(pending.alertId)"))
        XCTAssertEqual(manager1.pendingArmAttempt(for: target), pending)
        XCTAssertNotNil(manager1.errorMessage(for: target))
        XCTAssertNil(manager1.record(for: target))
        XCTAssertFalse(manager1.isConfirmedArmed(for: target))

        // 3) Pending survives relaunch; cancel 409 + GET transport failure keeps pending persisted
        let transport2 = MockHTTPTransport()
        let push2 = MockPushSystem()
        push2.status = .authorized
        let manager2 = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport2,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push2,
            defaults: testDefaults)
        XCTAssertEqual(manager2.pendingArmAttempt(for: target), pending)

        transport2.enqueue(status: 409, json: ["state": "sending", "error": "conflict", "message": "Alert is currently sending"])
        transport2.enqueueError(URLError(.timedOut))
        await manager2.cancel(target: target)

        XCTAssertEqual(transport2.requests.count, 2)
        XCTAssertEqual(transport2.requests[0].method, "DELETE")
        XCTAssertTrue(transport2.requests[0].url.hasSuffix("/alerts/\(pending.alertId)"))
        XCTAssertEqual(transport2.requests[1].method, "GET")
        XCTAssertTrue(transport2.requests[1].url.hasSuffix("/alerts/\(pending.alertId)"))
        XCTAssertEqual(manager2.pendingArmAttempt(for: target), pending)
        XCTAssertNil(manager2.record(for: target))
        XCTAssertNotNil(manager2.errorMessage(for: target))

        // 4) Same pending survives relaunch and subsequent cancel succeeds on the exact prior alertId
        let transport3 = MockHTTPTransport()
        let push3 = MockPushSystem()
        push3.status = .authorized
        let manager3 = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport3,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push3,
            defaults: testDefaults)
        XCTAssertEqual(manager3.pendingArmAttempt(for: target), pending)

        transport3.enqueue(status: 200, json: ["state": "cancelled"])
        await manager3.cancel(target: target)

        XCTAssertEqual(transport3.requests.count, 1)
        XCTAssertEqual(transport3.requests[0].method, "DELETE")
        XCTAssertTrue(transport3.requests[0].url.hasSuffix("/alerts/\(pending.alertId)"))
        XCTAssertNil(manager3.pendingArmAttempt(for: target))
        XCTAssertNil(manager3.errorMessage(for: target))
    }

    // MARK: 12. Hong Kong notify window (scheduled create is a different path)

    func testDefaultWindowIsNextHalfHourInHongKongIncludingOvernight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = WidgetFormat.hkTimeZone
        let afternoon = calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 18, minute: 7, second: 10))!
        let afternoonWindow = BusAlertNotifyWindow.defaultWindow(now: afternoon)
        XCTAssertEqual(afternoonWindow.notifyFrom, calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 18, minute: 30))!)
        XCTAssertEqual(afternoonWindow.notifyUntil, calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 19, minute: 0))!)

        let exact = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 7, minute: 0, second: 0))!
        let exactWindow = BusAlertNotifyWindow.defaultWindow(now: exact)
        XCTAssertEqual(exactWindow.notifyFrom, calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 7, minute: 30))!)

        let late = calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 23, minute: 50))!
        let overnight = BusAlertNotifyWindow.defaultWindow(now: late)
        XCTAssertEqual(overnight.notifyFrom, calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 0, minute: 0))!)
        XCTAssertEqual(overnight.notifyUntil, calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 0, minute: 30))!)

        let backwards = BusAlertNotifyWindow(notifyFrom: overnight.notifyUntil, notifyUntil: overnight.notifyFrom)
        XCTAssertNotNil(backwards.rejectionReason(now: late))
        XCTAssertNil(overnight.rejectionReason(now: late))
        let day: TimeInterval = 86_400
        XCTAssertNil(BusAlertNotifyWindow(notifyFrom: late, notifyUntil: late.addingTimeInterval(day))
            .rejectionReason(now: late))
        XCTAssertNotNil(BusAlertNotifyWindow(notifyFrom: late, notifyUntil: late.addingTimeInterval(day + 1))
            .rejectionReason(now: late))
        let nextWeek = late.addingTimeInterval(7 * day)
        XCTAssertNil(BusAlertNotifyWindow(notifyFrom: nextWeek.addingTimeInterval(-1800), notifyUntil: nextWeek)
            .rejectionReason(now: late))
        XCTAssertNotNil(BusAlertNotifyWindow(notifyFrom: nextWeek.addingTimeInterval(-1800),
                                            notifyUntil: nextWeek.addingTimeInterval(1)).rejectionReason(now: late))
    }

    func testScheduledArmUsesDistinctPathAndKeepsWindowOnRetryWithoutImmediateDowngrade() async throws {
        let storage = InMemorySecretStorage()
        let transport = MockHTTPTransport()
        let push = MockPushSystem()
        push.status = .authorized
        let manager = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push,
            defaults: testDefaults)
        push.onRegisterRemote = { [weak manager] in
            manager?.didReceiveAPNsDeviceToken("aabbccddeeff00112233445566778899")
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = WidgetFormat.hkTimeZone
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date()))!
        let from = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: tomorrow)!
        let until = calendar.date(byAdding: .minute, value: 30, to: from)!
        let window = BusAlertNotifyWindow(
            notifyFrom: from, notifyUntil: until)
        let fromISO = BusAlertNotifyWindow.iso8601HongKong(from)
        let untilISO = BusAlertNotifyWindow.iso8601HongKong(until)
        let target = sampleTarget()

        transport.enqueue(status: 201, json: ["ok": true])
        transport.enqueue(status: 404, json: ["error": "not_found"])
        await manager.arm(target: target, leadMinutes: .ten, notifyWindow: window)

        let pending = try XCTUnwrap(manager.pendingArmAttempt(for: target))
        XCTAssertEqual(pending.notifyWindow, window)
        XCTAssertEqual(pending.leadMinutes, .ten)
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertTrue(transport.requests[1].url.contains("/scheduled-alerts/\(pending.alertId)"))
        XCTAssertFalse(transport.requests.contains { $0.url.contains("/alerts/") })
        XCTAssertEqual(transport.requests[1].bodyJSON?["leadMinutes"] as? Int, 10)
        XCTAssertEqual(transport.requests[1].bodyJSON?["notifyFrom"] as? String, fromISO)
        XCTAssertEqual(transport.requests[1].bodyJSON?["notifyUntil"] as? String, untilISO)
        XCTAssertTrue(fromISO.hasSuffix("T07:00:00+08:00"))
        XCTAssertFalse(manager.isConfirmedArmed(for: target))
        XCTAssertTrue(manager.errorMessage(for: target)?.contains("未改為即時提醒") == true)

        var scheduledResponse: [String: Any] = [
            "id": pending.alertId,
            "state": "armed",
            "expiresAt": untilISO,
            "stopId": sampleStopId,
            "route": "1A",
            "direction": "O",
            "serviceType": 1,
            "stopSequence": 12,
            "leadMinutes": 10,
            "notifyFrom": fromISO,
            "notifyUntil": untilISO,
        ]
        var wrongRoute = scheduledResponse
        wrongRoute["route"] = "2"
        transport.enqueue(status: 201, json: wrongRoute)
        await manager.arm(target: target, leadMinutes: .ten, notifyWindow: window)
        XCTAssertEqual(manager.pendingArmAttempt(for: target)?.alertId, pending.alertId)
        XCTAssertFalse(manager.isConfirmedArmed(for: target))

        transport.enqueue(status: 201, json: scheduledResponse)
        await manager.arm(target: target, leadMinutes: .ten, notifyWindow: window)
        XCTAssertEqual(transport.requests.count, 4)
        XCTAssertTrue(transport.requests[3].url.hasSuffix("/scheduled-alerts/\(pending.alertId)"))
        XCTAssertEqual(transport.requests[3].bodyJSON?["leadMinutes"] as? Int, 10)
        XCTAssertNil(manager.pendingArmAttempt(for: target))
        XCTAssertTrue(manager.isConfirmedArmed(for: target))
        XCTAssertEqual(manager.record(for: target)?.leadMinutes, 10)
        XCTAssertEqual(manager.record(for: target)?.schedule, window)
        XCTAssertEqual(manager.record(for: target)?.expiresAt, window.notifyUntil)

        transport.enqueue(status: 200, json: ["state": "cancelled"])
        await manager.cancel(target: target)
        XCTAssertEqual(transport.requests.last?.method, "DELETE")
        XCTAssertTrue(transport.requests.last?.url.hasSuffix("/alerts/\(pending.alertId)") == true)
        XCTAssertEqual(manager.record(for: target)?.state, .cancelled)

        // A finished window on the same route must not block a new pending alert's GET.
        let next = BusAlertNotifyWindow(
            notifyFrom: from.addingTimeInterval(3600), notifyUntil: until.addingTimeInterval(3600))
        transport.enqueueError(URLError(.timedOut))
        await manager.arm(target: target, leadMinutes: .ten, notifyWindow: next)
        let nextPending = try XCTUnwrap(manager.pendingArmAttempt(for: target))
        XCTAssertNotEqual(nextPending.alertId, pending.alertId)
        scheduledResponse["id"] = nextPending.alertId
        scheduledResponse["notifyFrom"] = BusAlertNotifyWindow.iso8601HongKong(next.notifyFrom)
        scheduledResponse["notifyUntil"] = BusAlertNotifyWindow.iso8601HongKong(next.notifyUntil)
        scheduledResponse["expiresAt"] = scheduledResponse["notifyUntil"]
        transport.enqueue(status: 200, json: scheduledResponse)
        await manager.refreshAlert(for: target)
        XCTAssertNil(manager.pendingArmAttempt(for: target))
        XCTAssertEqual(manager.record(for: target)?.schedule, next)

        scheduledResponse["notifyFrom"] = fromISO
        scheduledResponse["notifyUntil"] = untilISO
        scheduledResponse["expiresAt"] = untilISO
        transport.enqueue(status: 200, json: scheduledResponse)
        await manager.refreshAlert(for: target)
        XCTAssertEqual(manager.record(for: target)?.schedule, next)
    }

    func testUnresolvedScheduledIdentityDoesNotSwitchToImmediate() async throws {
        let storage = InMemorySecretStorage()
        let transport = MockHTTPTransport()
        let push = MockPushSystem()
        push.status = .authorized
        let manager = BusAlertManager(
            baseURL: sampleBaseURL,
            transport: transport,
            credentialStore: BusAlertCredentialStore(storage: storage),
            pushSystem: push,
            defaults: testDefaults)
        push.onRegisterRemote = { [weak manager] in
            manager?.didReceiveAPNsDeviceToken("00112233445566778899aabbccddeeff")
        }
        let window = BusAlertNotifyWindow.defaultWindow()
        let target = sampleTarget()
        transport.enqueue(status: 201, json: ["ok": true])
        transport.enqueueError(URLError(.timedOut))
        await manager.arm(target: target, leadMinutes: .five, notifyWindow: window)
        let pending = try XCTUnwrap(manager.pendingArmAttempt(for: target))
        XCTAssertEqual(pending.notifyWindow, window)

        let untilISO = BusAlertNotifyWindow.iso8601HongKong(window.notifyUntil)
        let fromISO = BusAlertNotifyWindow.iso8601HongKong(window.notifyFrom)
        var record: [String: Any] = [
            "id": pending.alertId,
            "state": "armed",
            "expiresAt": untilISO,
            "stopId": sampleStopId,
            "route": "1A",
            "direction": "O",
            "serviceType": 1,
            "stopSequence": 12,
            "leadMinutes": 5,
        ]
        transport.enqueue(status: 200, json: record)
        await manager.refreshAlert(for: target)
        XCTAssertFalse(manager.isConfirmedArmed(for: target))
        XCTAssertEqual(manager.pendingArmAttempt(for: target)?.alertId, pending.alertId)
        record["notifyFrom"] = fromISO
        record["notifyUntil"] = untilISO
        transport.enqueue(status: 200, json: record)
        await manager.arm(target: target, leadMinutes: .five, notifyWindow: nil)
        XCTAssertEqual(transport.requests.last?.method, "GET")
        XCTAssertTrue(transport.requests.last?.url.hasSuffix("/alerts/\(pending.alertId)") == true)
        XCTAssertFalse(transport.requests.contains { $0.method == "PUT" && $0.url.contains("/alerts/") })
        XCTAssertNil(manager.pendingArmAttempt(for: target))
        XCTAssertEqual(manager.record(for: target)?.schedule?.notifyFrom, window.notifyFrom)
        XCTAssertTrue(manager.errorMessage(for: target)?.contains("未改為即時提醒") == true)
    }

    func testLegacyPersistedAlertAndPendingDecodeWithoutWindow() throws {
        let recordJSON = """
        {"id":"11111111-1111-4111-8111-111111111111","state":"armed","expiresAt":767000000,"stopId":"1234567890ABCDEF","route":"1A","direction":"O","serviceType":1,"stopSequence":12,"leadMinutes":5}
        """.data(using: .utf8)!
        let record = try JSONDecoder().decode(BusAlertRecord.self, from: recordJSON)
        XCTAssertNil(record.schedule)
        XCTAssertEqual(record.leadMinutes, 5)

        let pendingJSON = """
        {"alertId":"11111111-1111-4111-8111-111111111111","leadMinutes":5}
        """.data(using: .utf8)!
        let pending = try JSONDecoder().decode(BusAlertManager.PendingArmAttempt.self, from: pendingJSON)
        XCTAssertNil(pending.notifyWindow)
        XCTAssertEqual(pending.leadMinutes, .five)
    }
}
