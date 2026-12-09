package com.kmai.hkcardash.alerts

import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Clock
import java.time.Instant
import java.time.ZoneOffset

class BusAlertRepositoryTest {

    private class InMemoryBusAlertStorage(
        private val creds: InstallationCredentials = InstallationCredentials.generate(),
    ) : BusAlertStorage {
        var registration = TokenRegistrationState()
        var alerts = emptyMap<String, BusAlertRecord>()

        override fun getOrCreateCredentials(): InstallationCredentials = creds
        override fun readRegistrationState(): TokenRegistrationState = registration
        override fun saveRegistrationState(state: TokenRegistrationState) {
            registration = state
        }
        override fun readAllAlerts(): Map<String, BusAlertRecord> = alerts
        override fun saveAllAlerts(alerts: Map<String, BusAlertRecord>) {
            this.alerts = alerts
        }
    }

    private class StubTokenProvider(var token: String?) : FcmTokenProvider {
        override suspend fun getToken(): String? = token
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
                    return BusAlertsHttpResponse(
                        201,
                        """
                        {
                          "id": "$alertId",
                          "state": "armed",
                          "expiresAt": "2026-12-09T02:20:00Z",
                          "stopId": "B3E60EE895DBBF06",
                          "route": "1A",
                          "direction": "O",
                          "serviceType": 1,
                          "stopSequence": 4,
                          "leadMinutes": 5
                        }
                        """.trimIndent(),
                    )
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

        // First attempt hits 503: must NOT mark armed
        val first = repo.armAlert(sampleTarget, 5)
        assertTrue(first is BusAlertActionResult.Error)
        assertNull(repo.currentRecordFor(sampleTarget.targetKey))

        // Retry with same leadMinutes: MUST reuse the exact same alertId
        val second = repo.armAlert(sampleTarget, 5)
        assertTrue(second is BusAlertActionResult.Confirmed)
        assertEquals(2, alertUrls.size)
        assertEquals(alertUrls[0], alertUrls[1])
        assertEquals(BusAlertState.ARMED, repo.currentRecordFor(sampleTarget.targetKey)?.state)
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
                    return BusAlertsHttpResponse(
                        201,
                        """
                        {
                          "id": "$id",
                          "state": "armed",
                          "expiresAt": "2026-12-09T02:20:00Z",
                          "stopId": "B3E60EE895DBBF06",
                          "route": "1A",
                          "direction": "O",
                          "serviceType": 1,
                          "stopSequence": 4,
                          "leadMinutes": 5
                        }
                        """.trimIndent(),
                    )
                }
                if (method == "DELETE" && url.contains("/alerts/")) {
                    val id = url.substringAfterLast('/')
                    return if (cancelMode == "sending") {
                        BusAlertsHttpResponse(
                            409,
                            """
                            {
                              "message": "提醒正在傳送中，未能取消",
                              "alert": {
                                "id": "$id",
                                "state": "sending",
                                "expiresAt": "2026-12-09T02:20:00Z",
                                "stopId": "B3E60EE895DBBF06",
                                "route": "1A",
                                "direction": "O",
                                "serviceType": 1,
                                "stopSequence": 4,
                                "leadMinutes": 5
                              }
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

        // Cancel returns 409 sending: must NOT claim cancelled, must preserve SENDING state
        val cancelSending = repo.cancelAlert(sampleTarget.targetKey)
        assertTrue(cancelSending is BusAlertActionResult.Error)
        assertEquals(BusAlertState.SENDING, repo.currentRecordFor(sampleTarget.targetKey)?.state)

        // Simulate push delivered -> terminal SENT state
        val push = BusAlertPushPayload.parseAndValidate(
            data = mapOf(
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

        // Re-arming after terminal SENT MUST use a fresh alertId
        val rearm = repo.armAlert(sampleTarget, 5)
        assertTrue(rearm is BusAlertActionResult.Confirmed)
        assertEquals(2, seenAlertIds.size)
        assertNotEquals(seenAlertIds[0], seenAlertIds[1])
        assertEquals(alertId2, seenAlertIds[1])

        // Clean cancel succeeds and preserves CANCELLED state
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
}
