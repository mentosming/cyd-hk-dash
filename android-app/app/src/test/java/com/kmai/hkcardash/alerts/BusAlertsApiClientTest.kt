package com.kmai.hkcardash.alerts

import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BusAlertsApiClientTest {

    private data class RecordedRequest(
        val method: String,
        val url: String,
        val bearerSecret: String,
        val jsonBody: String?,
    )

    private class FakeTransport(
        private val handler: (RecordedRequest) -> BusAlertsHttpResponse,
    ) : BusAlertsHttpTransport {
        val requests = mutableListOf<RecordedRequest>()
        override suspend fun request(
            method: String,
            url: String,
            bearerSecret: String,
            jsonBody: String?,
        ): BusAlertsHttpResponse {
            val req = RecordedRequest(method, url, bearerSecret, jsonBody)
            requests.add(req)
            return handler(req)
        }
    }

    @Test(expected = IllegalArgumentException::class)
    fun rejectsNonHttpsBaseUrl() {
        BusAlertsApiClient("http://127.0.0.1:8443")
    }

    @Test
    fun registerInstallationAndUpsertAlertUseSharedBearerAuthAndCanonicalBody() = runTest {
        val creds = InstallationCredentials.generate()
        val alertId = "11111111-2222-4333-8444-555555555555"
        val transport = FakeTransport { req ->
            when {
                req.method == "PUT" && req.url.endsWith("/v1/installations/${creds.installId}") ->
                    BusAlertsHttpResponse(200, """{"ok":true}""")
                req.method == "PUT" && req.url.endsWith("/v1/installations/${creds.installId}/alerts/$alertId") ->
                    BusAlertsHttpResponse(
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
                else -> BusAlertsHttpResponse(404, """{"error":"not_found"}""")
            }
        }
        val client = BusAlertsApiClient("https://alerts.example.test/", transport)

        val regResult = client.registerInstallation(creds, "fake-fcm-token-1")
        assertTrue(regResult is BusAlertsApiResult.Success)
        assertEquals(creds.secret, transport.requests[0].bearerSecret)
        assertTrue(transport.requests[0].jsonBody!!.contains("\"platform\":\"android\""))

        val target = BusAlertTarget(
            route = "1a",
            direction = "o",
            serviceType = 1,
            stopId = "b3e60ee895dbbf06",
            stopSequence = 4,
            stopNameTc = "旺角奶路臣街",
        )
        val upsertResult = client.upsertAlert(creds, alertId, target, leadMinutes = 5)
        assertTrue(upsertResult is BusAlertsApiResult.Success)
        val record = (upsertResult as BusAlertsApiResult.Success).value
        assertEquals(BusAlertState.ARMED, record.state)
        assertEquals(5, record.leadMinutes)
        assertEquals(4, record.stopSequence)
        assertEquals("B3E60EE895DBBF06", record.stopId)
        assertEquals(creds.secret, transport.requests[1].bearerSecret)
    }

    @Test
    fun cancelDuringSendingReturnsConflictWithCurrentState() = runTest {
        val creds = InstallationCredentials.generate()
        val alertId = "11111111-2222-4333-8444-555555555555"
        val transport = FakeTransport {
            BusAlertsHttpResponse(
                409,
                """
                {
                  "error": "alert_sending",
                  "message": "提醒正在傳送中，未能取消",
                  "alert": {
                    "id": "$alertId",
                    "state": "sending",
                    "expiresAt": "2026-12-09T02:20:00Z",
                    "stopId": "B3E60EE895DBBF06",
                    "route": "1A",
                    "direction": "O",
                    "serviceType": 1,
                    "leadMinutes": 5
                  }
                }
                """.trimIndent(),
            )
        }
        val client = BusAlertsApiClient("https://alerts.example.test", transport)

        val result = client.cancelAlert(creds, alertId)
        assertTrue(result is BusAlertsApiResult.Conflict)
        val conflict = result as BusAlertsApiResult.Conflict
        assertEquals(BusAlertState.SENDING, conflict.currentAlert?.state)
    }

    @Test
    fun maps422And503ResponsesClearly() = runTest {
        val creds = InstallationCredentials.generate()
        val alertId = "11111111-2222-4333-8444-555555555555"
        val target = BusAlertTarget(
            route = "1A",
            direction = "O",
            serviceType = 1,
            stopId = "B3E60EE895DBBF06",
            stopSequence = null,
            stopNameTc = "旺角奶路臣街",
        )

        val client422 = BusAlertsApiClient(
            "https://alerts.example.test",
            FakeTransport { BusAlertsHttpResponse(422, """{"message":"ambiguous stopSequence"}""") },
        )
        val res422 = client422.upsertAlert(creds, alertId, target, 5)
        assertTrue(res422 is BusAlertsApiResult.ValidationError)

        val client503 = BusAlertsApiClient(
            "https://alerts.example.test",
            FakeTransport { BusAlertsHttpResponse(503, """{"error":"upstream_unavailable"}""") },
        )
        val res503 = client503.upsertAlert(creds, alertId, target, 5)
        assertTrue(res503 is BusAlertsApiResult.UpstreamUnavailable)

        val client404 = BusAlertsApiClient(
            "https://alerts.example.test",
            FakeTransport { BusAlertsHttpResponse(404, "") },
        )
        val res404 = client404.getAlert(creds, alertId)
        assertTrue(res404 is BusAlertsApiResult.NotFound)
        assertNull(client404.parseAlertRecord("not-json"))
    }
}
