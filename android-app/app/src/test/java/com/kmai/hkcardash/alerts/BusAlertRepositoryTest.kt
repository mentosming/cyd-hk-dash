package com.kmai.hkcardash.alerts

import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Clock
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset

class BusAlertRepositoryTest {

    private class InMemoryBusAlertStorage(
        var creds: InstallationCredentials = InstallationCredentials.generate(),
    ) : BusAlertStorage {
        var registration = TokenRegistrationState()
        var alerts = emptyMap<String, BusAlertRecord>()
        var pendingAttempts = emptyMap<String, PendingArmAttempt>()

        override fun getOrCreateCredentials(): InstallationCredentials = creds
        override fun readRegistrationState(): TokenRegistrationState = registration
        override fun saveRegistrationState(state: TokenRegistrationState) {
            registration = state
        }
        override fun readAllAlerts(): Map<String, BusAlertRecord> = alerts
        override fun saveAllAlerts(alerts: Map<String, BusAlertRecord>) {
            this.alerts = alerts
        }
        override fun readPendingAttempts(): Map<String, PendingArmAttempt> = pendingAttempts
        override fun savePendingAttempts(attempts: Map<String, PendingArmAttempt>) {
            this.pendingAttempts = attempts
        }
    }

    private class StubTokenProvider(var token: String?) : FcmTokenProvider {
        override suspend fun getToken(): String? = token
    }

    private class MutableClock(var currentInstant: Instant) : Clock() {
        override fun getZone(): ZoneId = ZoneOffset.UTC
        override fun withZone(zone: ZoneId): Clock = this
        override fun instant(): Instant = currentInstant
    }

    private val configured = BusAlertConfig(
        baseUrlRaw = "https://alerts.example.test",
        firebaseProjectId = "proj",
        firebaseSenderId = "123456",
        firebaseAppId = "1:123456:android:abc",
        firebaseApiKey = "key",
    )

    private val sampleTarget = BusAlertTarget(
        route = "1A",
        direction = "O",
        serviceType = 1,
        stopId = "B3E60EE895DBBF06",
        stopSequence = 4,
        stopNameTc = "旺角奶路臣街",
        destTc = "尖沙咀碼頭",
    )

    private val fixedClock = Clock.fixed(Instant.parse("2026-12-09T01:25:00Z"), ZoneOffset.UTC)

    private fun alertJson(
        id: String,
        state: String,
        leadMinutes: Int = 5,
        expiresAt: String = "2026-12-09T02:20:00Z",
    ): String = """
        {
          "id": "$id",
          "state": "$state",
          "expiresAt": "$expiresAt",
          "stopId": "B3E60EE895DBBF06",
          "route": "1A",
          "direction": "O",
          "serviceType": 1,
          "stopSequence": 4,
          "leadMinutes": $leadMinutes
        }
    """.trimIndent()

    @Test
    fun missingConfigAndMissingTokenFailExplicitlyWithoutNetworkCalls() = runTest {
        var calls = 0
        val transport = object : BusAlertsHttpTransport {
            override suspend fun request(
                method: String,
                url: String,
                bearerSecret: String,
                jsonBody: String?,
            ): BusAlertsHttpResponse {
                calls++
                return BusAlertsHttpResponse(200, "{}")
            }
        }
        val unconfiguredRepo = BusAlertRepository(
            config = BusAlertConfig("", "", "", "", ""),
            storage = InMemoryBusAlertStorage(),
            tokenProvider = StubTokenProvider("tok"),
            apiClient = null,
            clock = fixedClock,
        )
        val resUnconfigured = unconfiguredRepo.armAlert(sampleTarget, 5)
        assertTrue(resUnconfigured is BusAlertActionResult.MissingConfig)
        assertEquals(0, calls)

        val missingTokenRepo = BusAlertRepository(
            config = configured,
            storage = InMemoryBusAlertStorage(),
            tokenProvider = StubTokenProvider(null),
            apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
            clock = fixedClock,
        )
        val resMissingToken = missingTokenRepo.armAlert(sampleTarget, 5)
        assertTrue(resMissingToken is BusAlertActionResult.MissingToken)
        assertEquals(0, calls)
    }

    @Test
    fun reusesAlertIdAcrossTransientFailureAndOnlyShowsArmedAfterBackendConfirmation() = runTest {
        val alertUrls = mutableListOf<String>()
        var alertAttempt = 0
        val transport = object : BusAlertsHttpTransport {
            override suspend fun request(
                method: String,
                url: String,
                bearerSecret: String,
                jsonBody: String?,
            ): BusAlertsHttpResponse {
                if (url.contains("/alerts/")) {
                    alertUrls.add(url)
                    alertAttempt++
                    if (alertAttempt == 1) {
                        return BusAlertsHttpResponse(503, """{"error":"upstream_unavailable"}""")
                    }
                    val alertId = url.substringAfterLast('/')
                    return BusAlertsHttpResponse(201, alertJson(alertId, "armed", 5))
                }
                return BusAlertsHttpResponse(200, """{"ok":true}""")
            }
        }
        val uuids = ArrayDeque(
            listOf(
                "11111111-2222-4333-8444-555555555555",
                "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
            )
        )
        val repo = BusAlertRepository(
            config = configured,
            storage = InMemoryBusAlertStorage(),
            tokenProvider = StubTokenProvider("fcm-token-1"),
            apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
            clock = fixedClock,
            uuidGenerator = { uuids.removeFirst() },
        )

        val first = repo.armAlert(sampleTarget, 5)
        assertTrue(first is BusAlertActionResult.Error)
        assertNull(repo.currentRecordFor(sampleTarget.targetKey))

        val second = repo.armAlert(sampleTarget, 5)
        assertTrue(second is BusAlertActionResult.Confirmed)
        assertEquals(2, alertUrls.size)
        assertEquals(alertUrls[0], alertUrls[1])
        assertEquals(BusAlertState.ARMED, repo.currentRecordFor(sampleTarget.targetKey)?.state)
    }

    @Test
    fun put2xxNonArmedStatesDoNotPromiseNewArm() = runTest {
        val statesToReject = listOf("sending", "sent", "expired", "cancelled", "failed")
        for (wireState in statesToReject) {
            val alertId = "11111111-2222-4333-8444-555555555555"
            val transport = object : BusAlertsHttpTransport {
                override suspend fun request(
                    method: String,
                    url: String,
                    bearerSecret: String,
                    jsonBody: String?,
                ): BusAlertsHttpResponse =
                    if (url.contains("/alerts/")) {
                        BusAlertsHttpResponse(200, alertJson(alertId, wireState, 5))
                    } else {
                        BusAlertsHttpResponse(200, """{"ok":true}""")
                    }
            }
            val repo = BusAlertRepository(
                config = configured,
                storage = InMemoryBusAlertStorage(),
                tokenProvider = StubTokenProvider("fcm-token-1"),
                apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
                clock = fixedClock,
                uuidGenerator = { alertId },
            )

            val res = repo.armAlert(sampleTarget, 5)
            assertTrue("Expected Error for PUT 200 $wireState", res is BusAlertActionResult.Error)
            assertEquals(
                BusAlertState.fromWire(wireState),
                repo.currentRecordFor(sampleTarget.targetKey)?.state,
            )
        }
    }

    @Test
    fun deleteConfirmedOnlyWhenActualCancelledAnd404DemotesOrRemovesActiveLock() = runTest {
        val alertId = "11111111-2222-4333-8444-555555555555"
        var deleteResponse = BusAlertsHttpResponse(200, alertJson(alertId, "sent", 5))
        val transport = object : BusAlertsHttpTransport {
            override suspend fun request(
                method: String,
                url: String,
                bearerSecret: String,
                jsonBody: String?,
            ): BusAlertsHttpResponse = when {
                method == "PUT" && url.contains("/alerts/") ->
                    BusAlertsHttpResponse(201, alertJson(alertId, "armed", 5))
                method == "DELETE" && url.contains("/alerts/") -> deleteResponse
                else -> BusAlertsHttpResponse(200, """{"ok":true}""")
            }
        }
        val repo = BusAlertRepository(
            config = configured,
            storage = InMemoryBusAlertStorage(),
            tokenProvider = StubTokenProvider("fcm-token-1"),
            apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
            clock = fixedClock,
            uuidGenerator = { alertId },
        )

        assertTrue(repo.armAlert(sampleTarget, 5) is BusAlertActionResult.Confirmed)

        // DELETE 200 with state=sent must NOT confirm cancellation
        val nonCancelledRes = repo.cancelAlert(sampleTarget.targetKey)
        assertTrue(nonCancelledRes is BusAlertActionResult.Error)
        assertEquals(BusAlertState.SENT, repo.currentRecordFor(sampleTarget.targetKey)?.state)

        // Re-arm and test DELETE 404 removes phantom ARMED instead of locking forever
        assertTrue(repo.armAlert(sampleTarget, 5) is BusAlertActionResult.Confirmed)
        deleteResponse = BusAlertsHttpResponse(404, """{"error":"not_found"}""")
        val delete404Res = repo.cancelAlert(sampleTarget.targetKey)
        assertTrue(delete404Res is BusAlertActionResult.Error)
        assertNull(repo.currentRecordFor(sampleTarget.targetKey))
    }

    @Test
    fun get404DemotesExpiredArmedAndRemovesPhantomActiveAlerts() = runTest {
        val storage = InMemoryBusAlertStorage()
        val activeSending = BusAlertRecord(
            id = "11111111-2222-4333-8444-555555555555",
            state = BusAlertState.SENDING,
            expiresAtIso = "2026-12-09T02:20:00Z",
            expiresAtEpochMillis = Instant.parse("2026-12-09T02:20:00Z").toEpochMilli(),
            stopId = "B3E60EE895DBBF06",
            route = "1A",
            direction = "O",
            serviceType = 1,
            stopSequence = 4,
            leadMinutes = 5,
        )
        storage.alerts = mapOf(activeSending.targetKey to activeSending)

        val transport = object : BusAlertsHttpTransport {
            override suspend fun request(
                method: String,
                url: String,
                bearerSecret: String,
                jsonBody: String?,
            ): BusAlertsHttpResponse = BusAlertsHttpResponse(404, """{"error":"not_found"}""")
        }
        val repo = BusAlertRepository(
            config = configured,
            storage = storage,
            tokenProvider = StubTokenProvider("fcm-token-1"),
            apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
            clock = fixedClock,
        )

        val reconciled = repo.reconcileAlert(activeSending.targetKey)
        assertNull(reconciled)
        assertNull(repo.currentRecordFor(activeSending.targetKey))
    }

    @Test
    fun sendingBoundedReconcileStopsAtCapWithoutAssumingCancelOrSent() = runTest {
        val alertId = "11111111-2222-4333-8444-555555555555"
        val storage = InMemoryBusAlertStorage()
        val sendingRecord = BusAlertRecord(
            id = alertId,
            state = BusAlertState.SENDING,
            expiresAtIso = "2026-12-09T01:30:00Z",
            expiresAtEpochMillis = Instant.parse("2026-12-09T01:30:00Z").toEpochMilli(),
            stopId = "B3E60EE895DBBF06",
            route = "1A",
            direction = "O",
            serviceType = 1,
            stopSequence = 4,
            leadMinutes = 5,
        )
        storage.alerts = mapOf(sendingRecord.targetKey to sendingRecord)

        var getCalls = 0
        val transport = object : BusAlertsHttpTransport {
            override suspend fun request(
                method: String,
                url: String,
                bearerSecret: String,
                jsonBody: String?,
            ): BusAlertsHttpResponse {
                getCalls++
                return BusAlertsHttpResponse(200, alertJson(alertId, "sending", 5, "2026-12-09T01:30:00Z"))
            }
        }
        val clock = MutableClock(Instant.parse("2026-12-09T01:25:00Z"))
        val repo = BusAlertRepository(
            config = configured,
            storage = storage,
            tokenProvider = StubTokenProvider("fcm-token-1"),
            apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
            clock = clock,
        )

        repeat(10) {
            clock.currentInstant = clock.currentInstant.plusSeconds(20)
            repo.reconcileForegroundAlerts(forceSendingPoll = false)
        }

        assertEquals(BusAlertRepository.MAX_SENDING_RECONCILE_ATTEMPTS, getCalls)
        assertFalse(repo.hasPendingForegroundReconcileWork())
        // Must NEVER unilaterally claim SENT or CANCELLED
        assertEquals(BusAlertState.SENDING, repo.currentRecordFor(sendingRecord.targetKey)?.state)
    }

    @Test
    fun manualSendingRecheckAfterAutoCapRecoversTerminalAndEnforcesRateGuard() = runTest {
        val alertId = "11111111-2222-4333-8444-555555555555"
        val storage = InMemoryBusAlertStorage()
        val sendingRecord = BusAlertRecord(
            id = alertId,
            state = BusAlertState.SENDING,
            expiresAtIso = "2026-12-09T01:30:00Z",
            expiresAtEpochMillis = Instant.parse("2026-12-09T01:30:00Z").toEpochMilli(),
            stopId = "B3E60EE895DBBF06",
            route = "1A",
            direction = "O",
            serviceType = 1,
            stopSequence = 4,
            leadMinutes = 5,
        )
        storage.alerts = mapOf(sendingRecord.targetKey to sendingRecord)

        var serverState = "sending"
        var getCalls = 0
        val transport = object : BusAlertsHttpTransport {
            override suspend fun request(
                method: String,
                url: String,
                bearerSecret: String,
                jsonBody: String?,
            ): BusAlertsHttpResponse {
                getCalls++
                return BusAlertsHttpResponse(200, alertJson(alertId, serverState, 5, "2026-12-09T01:30:00Z"))
            }
        }
        val clock = MutableClock(Instant.parse("2026-12-09T01:25:00Z"))
        val repo = BusAlertRepository(
            config = configured,
            storage = storage,
            tokenProvider = StubTokenProvider("fcm-token-1"),
            apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
            clock = clock,
        )

        repeat(BusAlertRepository.MAX_SENDING_RECONCILE_ATTEMPTS) {
            clock.currentInstant = clock.currentInstant.plusSeconds(20)
            repo.reconcileForegroundAlerts(forceSendingPoll = false)
        }
        assertEquals(BusAlertRepository.MAX_SENDING_RECONCILE_ATTEMPTS, getCalls)
        assertFalse(repo.hasPendingForegroundReconcileWork())
        assertEquals(BusAlertState.SENDING, repo.currentRecordFor(sendingRecord.targetKey)?.state)

        // Server reaches terminal state, but immediate manual recheck within 15s is rate-guarded.
        serverState = "sent"
        clock.currentInstant = clock.currentInstant.plusSeconds(5)
        val rateGuarded = repo.reconcileAlert(sendingRecord.targetKey)
        assertEquals(BusAlertRepository.MAX_SENDING_RECONCILE_ATTEMPTS, getCalls)
        assertEquals(BusAlertState.SENDING, rateGuarded?.state)

        // Automatic poll after 15s still stays stopped at cap.
        clock.currentInstant = clock.currentInstant.plusSeconds(10)
        repo.reconcileForegroundAlerts(forceSendingPoll = false)
        assertEquals(BusAlertRepository.MAX_SENDING_RECONCILE_ATTEMPTS, getCalls)

        // Manual recheck after >= 15s bypasses automatic cap and reads terminal state from server.
        val recovered = repo.reconcileAlert(sendingRecord.targetKey)
        assertEquals(BusAlertRepository.MAX_SENDING_RECONCILE_ATTEMPTS + 1, getCalls)
        assertEquals(BusAlertState.SENT, recovered?.state)
        assertEquals(BusAlertState.SENT, repo.currentRecordFor(sendingRecord.targetKey)?.state)
    }

    @Test
    fun afterExpiryFailureDoesNotMarkCheckedAndManualRecheckRecoversAfterDefinitiveSending() = runTest {
        val alertId = "11111111-2222-4333-8444-555555555555"
        val storage = InMemoryBusAlertStorage()
        val sendingRecord = BusAlertRecord(
            id = alertId,
            state = BusAlertState.SENDING,
            expiresAtIso = "2026-12-09T01:30:00Z",
            expiresAtEpochMillis = Instant.parse("2026-12-09T01:30:00Z").toEpochMilli(),
            stopId = "B3E60EE895DBBF06",
            route = "1A",
            direction = "O",
            serviceType = 1,
            stopSequence = 4,
            leadMinutes = 5,
        )
        storage.alerts = mapOf(sendingRecord.targetKey to sendingRecord)

        var responseMode = "503"
        var getCalls = 0
        val transport = object : BusAlertsHttpTransport {
            override suspend fun request(
                method: String,
                url: String,
                bearerSecret: String,
                jsonBody: String?,
            ): BusAlertsHttpResponse {
                getCalls++
                return when (responseMode) {
                    "503" -> BusAlertsHttpResponse(503, """{"error":"upstream_unavailable"}""")
                    "sending" -> BusAlertsHttpResponse(200, alertJson(alertId, "sending", 5, "2026-12-09T01:30:00Z"))
                    else -> BusAlertsHttpResponse(200, alertJson(alertId, "expired", 5, "2026-12-09T01:30:00Z"))
                }
            }
        }
        // Start past expiresAt + 5m grace.
        val clock = MutableClock(Instant.parse("2026-12-09T01:36:00Z"))
        val repo = BusAlertRepository(
            config = configured,
            storage = storage,
            tokenProvider = StubTokenProvider("fcm-token-1"),
            apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
            clock = clock,
        )

        // 503 failure past expiry must NOT mark checkedAfterExpiry.
        repo.reconcileForegroundAlerts(forceSendingPoll = false)
        assertEquals(1, getCalls)
        assertTrue(repo.hasPendingForegroundReconcileWork())
        assertEquals(BusAlertState.SENDING, repo.currentRecordFor(sendingRecord.targetKey)?.state)

        // Definitive 200 SENDING past expiry stops automatic polling.
        responseMode = "sending"
        clock.currentInstant = clock.currentInstant.plusSeconds(20)
        repo.reconcileForegroundAlerts(forceSendingPoll = false)
        assertEquals(2, getCalls)
        assertFalse(repo.hasPendingForegroundReconcileWork())

        // Manual recheck within 15s is rate-guarded.
        responseMode = "expired"
        clock.currentInstant = clock.currentInstant.plusSeconds(5)
        repo.reconcileAlert(sendingRecord.targetKey)
        assertEquals(2, getCalls)
        assertEquals(BusAlertState.SENDING, repo.currentRecordFor(sendingRecord.targetKey)?.state)

        // Manual recheck after >= 15s bypasses checkedAfterExpiry and recovers terminal state.
        clock.currentInstant = clock.currentInstant.plusSeconds(10)
        val recovered = repo.reconcileAlert(sendingRecord.targetKey)
        assertEquals(3, getCalls)
        assertEquals(BusAlertState.EXPIRED, recovered?.state)
        assertEquals(BusAlertState.EXPIRED, repo.currentRecordFor(sendingRecord.targetKey)?.state)
    }

    @Test
    fun pushNeverOverwritesPreviouslyCancelledState() = runTest {
        val alertId = "11111111-2222-4333-8444-555555555555"
        val transport = object : BusAlertsHttpTransport {
            override suspend fun request(
                method: String,
                url: String,
                bearerSecret: String,
                jsonBody: String?,
            ): BusAlertsHttpResponse = when {
                method == "PUT" && url.contains("/alerts/") ->
                    BusAlertsHttpResponse(201, alertJson(alertId, "armed", 5))
                method == "DELETE" && url.contains("/alerts/") ->
                    BusAlertsHttpResponse(200, alertJson(alertId, "cancelled", 5))
                else -> BusAlertsHttpResponse(200, """{"ok":true}""")
            }
        }
        val repo = BusAlertRepository(
            config = configured,
            storage = InMemoryBusAlertStorage(),
            tokenProvider = StubTokenProvider("fcm-token-1"),
            apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
            clock = fixedClock,
            uuidGenerator = { alertId },
        )

        assertTrue(repo.armAlert(sampleTarget, 5) is BusAlertActionResult.Confirmed)
        assertTrue(repo.cancelAlert(sampleTarget.targetKey) is BusAlertActionResult.Confirmed)
        assertEquals(BusAlertState.CANCELLED, repo.currentRecordFor(sampleTarget.targetKey)?.state)

        val latePush = BusAlertPushPayload.parseAndValidate(
            data = mapOf(
                "type" to "bus_arrival_alert",
                "version" to "1",
                "eventId" to "22222222-3333-4444-8555-666666666666",
                "alertId" to alertId,
                "route" to "1A",
                "stopId" to "B3E60EE895DBBF06",
                "direction" to "O",
                "serviceType" to "1",
                "stopSequence" to "4",
                "etaAt" to "2026-12-09T01:30:00Z",
                "stopName" to "旺角奶路臣街",
                "expiresAt" to "2026-12-09T02:20:00Z",
            ),
            nowEpochMillis = fixedClock.millis(),
        )!!
        repo.onPushDelivered(latePush)
        assertEquals(BusAlertState.CANCELLED, repo.currentRecordFor(sampleTarget.targetKey)?.state)
    }

    @Test
    fun persistsUnknownArmAcrossRestartsAndReconcilesBeforeDifferentLead() = runTest {
        val alertId1 = "11111111-2222-4333-8444-555555555555"
        val alertId2 = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        val storage = InMemoryBusAlertStorage()
        val requests = mutableListOf<Pair<String, String>>()
        var getMode = "fail"
        var putMode = "fail"

        val transport = object : BusAlertsHttpTransport {
            override suspend fun request(
                method: String,
                url: String,
                bearerSecret: String,
                jsonBody: String?,
            ): BusAlertsHttpResponse {
                requests.add(method to url)
                return when {
                    method == "PUT" && url.contains("/v1/installations/") && !url.contains("/alerts/") ->
                        BusAlertsHttpResponse(200, """{"ok":true}""")
                    method == "PUT" && url.contains("/alerts/") -> {
                        if (putMode == "fail") {
                            BusAlertsHttpResponse(503, """{"error":"push_unavailable","message":"FCM down"}""")
                        } else {
                            val id = url.substringAfterLast('/')
                            val lead = if (jsonBody?.contains("\"leadMinutes\":10") == true) 10 else 5
                            BusAlertsHttpResponse(201, alertJson(id, "armed", lead))
                        }
                    }
                    method == "GET" && url.contains("/alerts/") -> when (getMode) {
                        "fail" -> BusAlertsHttpResponse(503, """{"error":"upstream_unavailable"}""")
                        "404" -> BusAlertsHttpResponse(404, """{"error":"not_found"}""")
                        else -> BusAlertsHttpResponse(200, alertJson(alertId1, "armed", 5))
                    }
                    else -> BusAlertsHttpResponse(404, "")
                }
            }
        }

        // First process run: PUT fails with 503 push_unavailable -> pending attempt persisted
        val repo1 = BusAlertRepository(
            config = configured,
            storage = storage,
            tokenProvider = StubTokenProvider("fcm-token-1"),
            apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
            clock = fixedClock,
            uuidGenerator = { alertId1 },
        )
        val firstErr = repo1.armAlert(sampleTarget, 5)
        assertTrue(firstErr is BusAlertActionResult.Error)
        assertTrue((firstErr as BusAlertActionResult.Error).message.contains("FCM down"))
        assertEquals(alertId1, storage.pendingAttempts[sampleTarget.targetKey]?.alertId)
        assertEquals(5, storage.pendingAttempts[sampleTarget.targetKey]?.leadMinutes)
        assertEquals(storage.creds.installId, storage.pendingAttempts[sampleTarget.targetKey]?.installId)

        // Simulated restart (new repository sharing storage): trying different lead (10) while GET fails
        // MUST issue GET for alertId1 and MUST NOT issue PUT for alertId2!
        val repo2 = BusAlertRepository(
            config = configured,
            storage = storage,
            tokenProvider = StubTokenProvider("fcm-token-1"),
            apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
            clock = fixedClock,
            uuidGenerator = { alertId2 },
        )
        val blockedDiffLead = repo2.armAlert(sampleTarget, 10)
        assertTrue(blockedDiffLead is BusAlertActionResult.Error)
        assertTrue(requests.any { it.first == "GET" && it.second.endsWith("/alerts/$alertId1") })
        assertFalse(requests.any { it.first == "PUT" && it.second.endsWith("/alerts/$alertId2") })
        assertEquals(alertId1, storage.pendingAttempts[sampleTarget.targetKey]?.alertId)

        // Once GET returns 404 (not created), creating different lead (10) with fresh alertId2 succeeds
        getMode = "404"
        putMode = "ok"
        val diffLeadOk = repo2.armAlert(sampleTarget, 10)
        assertTrue(diffLeadOk is BusAlertActionResult.Confirmed)
        assertEquals(alertId2, (diffLeadOk as BusAlertActionResult.Confirmed).record.id)
        assertEquals(10, diffLeadOk.record.leadMinutes)
        assertTrue(storage.pendingAttempts.isEmpty())
    }

    @Test
    fun registrationCacheTiedToInstallationIdReRegistersAfterKeystoreLoss() = runTest {
        val creds1 = InstallationCredentials.generate()
        val creds2 = InstallationCredentials.generate()
        val storage = InMemoryBusAlertStorage(creds = creds1)
        val registeredInstallUrls = mutableListOf<Pair<String, String>>()

        val transport = object : BusAlertsHttpTransport {
            override suspend fun request(
                method: String,
                url: String,
                bearerSecret: String,
                jsonBody: String?,
            ): BusAlertsHttpResponse {
                if (method == "PUT" && !url.contains("/alerts/")) {
                    registeredInstallUrls.add(url to bearerSecret)
                    return BusAlertsHttpResponse(200, """{"ok":true}""")
                }
                val id = url.substringAfterLast('/')
                return BusAlertsHttpResponse(201, alertJson(id, "armed", 5))
            }
        }
        val repo = BusAlertRepository(
            config = configured,
            storage = storage,
            tokenProvider = StubTokenProvider("same-fcm-token"),
            apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
            clock = fixedClock,
        )

        assertTrue(repo.onTokenRotated("same-fcm-token"))
        assertEquals(creds1.installId, storage.registration.registeredInstallId)

        // Simulate Keystore loss: storage generates new credentials while registration cache still holds creds1
        storage.creds = creds2
        val armed = repo.armAlert(sampleTarget, 5)
        assertTrue(armed is BusAlertActionResult.Confirmed)
        assertEquals(2, registeredInstallUrls.size)
        assertTrue(registeredInstallUrls[1].first.endsWith("/v1/installations/${creds2.installId}"))
        assertEquals(creds2.secret, registeredInstallUrls[1].second)
        assertEquals(creds2.installId, storage.registration.registeredInstallId)
    }

    @Test
    fun cancelDuringSendingPreservesSendingStateAndTerminalIdsAreNeverReused() = runTest {
        val alertId1 = "11111111-2222-4333-8444-555555555555"
        val alertId2 = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        var cancelMode = "sending"
        val seenAlertIds = mutableListOf<String>()

        val transport = object : BusAlertsHttpTransport {
            override suspend fun request(
                method: String,
                url: String,
                bearerSecret: String,
                jsonBody: String?,
            ): BusAlertsHttpResponse {
                if (method == "PUT" && url.contains("/alerts/")) {
                    val id = url.substringAfterLast('/')
                    seenAlertIds.add(id)
                    return BusAlertsHttpResponse(201, alertJson(id, "armed", 5))
                }
                if (method == "DELETE" && url.contains("/alerts/")) {
                    val id = url.substringAfterLast('/')
                    return if (cancelMode == "sending") {
                        BusAlertsHttpResponse(
                            409,
                            """
                            {
                              "message": "提醒正在傳送中，未能取消",
                              "alert": ${alertJson(id, "sending", 5)}
                            }
                            """.trimIndent(),
                        )
                    } else {
                        BusAlertsHttpResponse(204, "")
                    }
                }
                return BusAlertsHttpResponse(200, """{"ok":true}""")
            }
        }

        val uuids = ArrayDeque(listOf(alertId1, alertId2))
        val repo = BusAlertRepository(
            config = configured,
            storage = InMemoryBusAlertStorage(),
            tokenProvider = StubTokenProvider("fcm-token-1"),
            apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
            clock = fixedClock,
            uuidGenerator = { uuids.removeFirst() },
        )

        assertTrue(repo.armAlert(sampleTarget, 5) is BusAlertActionResult.Confirmed)

        val cancelSending = repo.cancelAlert(sampleTarget.targetKey)
        assertTrue(cancelSending is BusAlertActionResult.Error)
        assertEquals(BusAlertState.SENDING, repo.currentRecordFor(sampleTarget.targetKey)?.state)

        val push = BusAlertPushPayload.parseAndValidate(
            data = mapOf(
                "type" to "bus_arrival_alert",
                "version" to "1",
                "eventId" to "33333333-4444-4555-8666-777777777777",
                "alertId" to alertId1,
                "route" to "1A",
                "stopId" to "B3E60EE895DBBF06",
                "direction" to "O",
                "serviceType" to "1",
                "stopSequence" to "4",
                "etaAt" to "2026-12-09T01:30:00Z",
                "stopName" to "旺角奶路臣街",
                "expiresAt" to "2026-12-09T02:20:00Z",
            ),
            nowEpochMillis = fixedClock.millis(),
        )!!
        repo.onPushDelivered(push)
        assertEquals(BusAlertState.SENT, repo.currentRecordFor(sampleTarget.targetKey)?.state)

        val rearm = repo.armAlert(sampleTarget, 5)
        assertTrue(rearm is BusAlertActionResult.Confirmed)
        assertEquals(2, seenAlertIds.size)
        assertNotEquals(seenAlertIds[0], seenAlertIds[1])
        assertEquals(alertId2, seenAlertIds[1])

        cancelMode = "ok"
        val cancelled = repo.cancelAlert(sampleTarget.targetKey)
        assertTrue(cancelled is BusAlertActionResult.Confirmed)
        assertEquals(BusAlertState.CANCELLED, repo.currentRecordFor(sampleTarget.targetKey)?.state)
    }

    @Test
    fun tokenRotationReRegistersWithSameInstallationCredentials() = runTest {
        val registeredBodies = mutableListOf<String>()
        val registeredSecrets = mutableListOf<String>()
        val storage = InMemoryBusAlertStorage()
        val transport = object : BusAlertsHttpTransport {
            override suspend fun request(
                method: String,
                url: String,
                bearerSecret: String,
                jsonBody: String?,
            ): BusAlertsHttpResponse {
                if (method == "PUT" && url.contains("/v1/installations/")) {
                    registeredSecrets.add(bearerSecret)
                    registeredBodies.add(jsonBody.orEmpty())
                }
                return BusAlertsHttpResponse(200, """{"ok":true}""")
            }
        }
        val repo = BusAlertRepository(
            config = configured,
            storage = storage,
            tokenProvider = StubTokenProvider("token-v1"),
            apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
            clock = fixedClock,
        )

        assertTrue(repo.onTokenRotated("token-v1"))
        assertTrue(repo.onTokenRotated("token-v2"))
        assertEquals(2, registeredBodies.size)
        assertTrue(registeredBodies[0].contains("token-v1"))
        assertTrue(registeredBodies[1].contains("token-v2"))
        assertEquals(registeredSecrets[0], registeredSecrets[1])
        assertEquals("token-v2", storage.registration.registeredToken)
        assertEquals(storage.creds.installId, storage.registration.registeredInstallId)
    }

    @Test
    fun expiredArmedRecordReportsExpiredEffectiveState() {
        val record = BusAlertRecord(
            id = "11111111-2222-4333-8444-555555555555",
            state = BusAlertState.ARMED,
            expiresAtIso = "2026-12-09T01:20:00Z",
            expiresAtEpochMillis = Instant.parse("2026-12-09T01:20:00Z").toEpochMilli(),
            stopId = "B3E60EE895DBBF06",
            route = "1A",
            direction = "O",
            serviceType = 1,
            stopSequence = 4,
            leadMinutes = 5,
        )
        assertEquals(BusAlertState.EXPIRED, record.effectiveState(fixedClock.millis()))
    }

    @Test
    fun scheduledRetryReusesAlertIdAndDoesNotCallImmediateEndpoint() = runTest {
        val window = BusAlertNotifyWindow(
            notifyFromEpochMillis = Instant.parse("2026-12-09T02:00:00Z").toEpochMilli(),
            notifyUntilEpochMillis = Instant.parse("2026-12-09T02:30:00Z").toEpochMilli(),
        )
        val urls = mutableListOf<String>()
        var attempts = 0
        var cancellationAttempts = 0
        val transport = object : BusAlertsHttpTransport {
            override suspend fun request(
                method: String,
                url: String,
                bearerSecret: String,
                jsonBody: String?,
            ): BusAlertsHttpResponse {
                if (method == "DELETE") {
                    cancellationAttempts++
                    return BusAlertsHttpResponse(503, """{"error":"upstream_unavailable"}""")
                }
                if (url.contains("/scheduled-alerts/") || url.contains("/alerts/")) {
                    urls.add(url)
                    attempts++
                    if (attempts == 1) {
                        return BusAlertsHttpResponse(503, """{"error":"upstream_unavailable"}""")
                    }
                    val alertId = url.substringAfterLast('/')
                    if (attempts == 2) {
                        return BusAlertsHttpResponse(201, alertJson(alertId, "armed"))
                    }
                    return BusAlertsHttpResponse(
                        201,
                        alertJson(alertId, "armed", expiresAt = "2026-12-09T02:30:00Z").replace(
                            "\"leadMinutes\": 5",
                            """
                            "leadMinutes": 5,
                            "notifyFrom": "2026-12-09T10:00:00+08:00",
                            "notifyUntil": "2026-12-09T10:30:00+08:00"
                            """.trimIndent(),
                        ),
                    )
                }
                return BusAlertsHttpResponse(200, """{"ok":true}""")
            }
        }
        val uuids = ArrayDeque(listOf("11111111-2222-4333-8444-555555555555", "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"))
        val storage = InMemoryBusAlertStorage()
        val repo = BusAlertRepository(
            config = configured,
            storage = storage,
            tokenProvider = StubTokenProvider("fcm-token-1"),
            apiClient = BusAlertsApiClient(configured.normalizedBaseUrl!!, transport),
            clock = fixedClock,
            uuidGenerator = { uuids.removeFirst() },
        )
        val first = repo.armAlert(sampleTarget, 5, window)
        assertTrue(first is BusAlertActionResult.Error)
        val pending = storage.pendingAttempts[sampleTarget.targetKey]
        assertEquals("11111111-2222-4333-8444-555555555555", pending?.alertId)
        assertEquals(window, BusAlertNotifyWindow.fromOptionalIso(pending?.notifyFromIso, pending?.notifyUntilIso))

        val second = repo.armAlert(sampleTarget, 5, window)
        assertTrue(second is BusAlertActionResult.Error)
        assertEquals(1, cancellationAttempts)
        assertEquals(pending?.alertId, storage.pendingAttempts[sampleTarget.targetKey]?.alertId)

        val third = repo.armAlert(sampleTarget, 5, window)
        assertTrue(third is BusAlertActionResult.Confirmed)
        assertEquals(urls[0], urls[1])
        assertEquals(urls[0], urls[2])
        assertTrue(urls.all { it.contains("/scheduled-alerts/") })
        assertTrue(urls.none { it.contains("/alerts/") && !it.contains("scheduled-alerts") })
        assertEquals(window, (third as BusAlertActionResult.Confirmed).record.notifyWindow)

        val legacyPending = kotlinx.serialization.json.Json { ignoreUnknownKeys = true }
            .decodeFromString<PendingArmAttempt>(
                """
                {"targetKey":"kmb:1A:O:1:B3E60EE895DBBF06","installId":"11111111-2222-4333-8444-555555555555","alertId":"11111111-2222-4333-8444-555555555555","leadMinutes":5}
                """.trimIndent(),
            )
        assertNull(legacyPending.notifyFromIso)
        assertTrue(legacyPending.sameArmIdentity(5, null, null))
    }

    @Test
    fun nextHalfHourWindowIsHongKongAndFutureEnd() {
        val now = java.time.ZonedDateTime.of(
            2026, 12, 10, 7, 0, 0, 0, java.time.ZoneId.of("Asia/Hong_Kong"),
        ).toInstant().toEpochMilli()
        val window = BusAlertCanonical.nextHalfHourWindow(now)
        val (fromIso, untilIso) = window.toWireIso()
        assertEquals("2026-12-10T07:30:00+08:00", fromIso)
        assertEquals("2026-12-10T08:00:00+08:00", untilIso)
        assertNull(window.validationError(now))
        val overnight = BusAlertNotifyWindow(
            notifyFromEpochMillis = java.time.ZonedDateTime.of(
                2026, 12, 10, 23, 40, 0, 0, java.time.ZoneId.of("Asia/Hong_Kong"),
            ).toInstant().toEpochMilli(),
            notifyUntilEpochMillis = java.time.ZonedDateTime.of(
                2026, 12, 11, 0, 10, 0, 0, java.time.ZoneId.of("Asia/Hong_Kong"),
            ).toInstant().toEpochMilli(),
        )
        assertNull(overnight.validationError(now))
        assertTrue(overnight.summaryTc().contains("12月11日"))
        val reversed = overnight.copy(
            notifyFromEpochMillis = overnight.notifyUntilEpochMillis,
            notifyUntilEpochMillis = overnight.notifyFromEpochMillis,
        )
        assertTrue(reversed.validationError(now)!!.contains("結束時間"))
    }
}
