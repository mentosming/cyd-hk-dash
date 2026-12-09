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
        assertEquals("提醒正在傳送中，未能取消", conflict.message)
    }

    @Test
    fun cancel200RequiresValidParsedRecordAnd204AllowsEmptyBody() = runTest {
        val creds = InstallationCredentials.generate()
        val alertId = "11111111-2222-4333-8444-555555555555"

        val malformed200Client = BusAlertsApiClient(
            "https://alerts.example.test",
            FakeTransport { BusAlertsHttpResponse(200, """{"ok":true}""") },
        )
        val malformedRes = malformed200Client.cancelAlert(creds, alertId)
        assertTrue(malformedRes is BusAlertsApiResult.NetworkError)

        val empty204Client = BusAlertsApiClient(
            "https://alerts.example.test",
            FakeTransport { BusAlertsHttpResponse(204, "") },
        )
        val empty204Res = empty204Client.cancelAlert(creds, alertId)
        assertTrue(empty204Res is BusAlertsApiResult.Success)
        assertNull((empty204Res as BusAlertsApiResult.Success).value)
        assertEquals(204, empty204Res.statusCode)
    }

    @Test
    fun maps422And503PushUnavailableAndPreservesUpstreamMessages() = runTest {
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
        assertEquals("ambiguous stopSequence", (res422 as BusAlertsApiResult.ValidationError).message)

        val client503Upstream = BusAlertsApiClient(
            "https://alerts.example.test",
            FakeTransport {
                BusAlertsHttpResponse(
                    503,
                    """{"error":"upstream_unavailable","message":"KMB ETA feed temporarily unavailable"}""",
                )
            },
        )
        val res503Upstream = client503Upstream.upsertAlert(creds, alertId, target, 5)
        assertTrue(res503Upstream is BusAlertsApiResult.UpstreamUnavailable)
        assertEquals(
            "KMB ETA feed temporarily unavailable",
            (res503Upstream as BusAlertsApiResult.UpstreamUnavailable).message,
        )

        val client503Push = BusAlertsApiClient(
            "https://alerts.example.test",
            FakeTransport {
                BusAlertsHttpResponse(
                    503,
                    """{"error":"push_unavailable","message":"FCM credentials missing on server"}""",
                )
            },
        )
        val res503Push = client503Push.upsertAlert(creds, alertId, target, 5)
        assertTrue(res503Push is BusAlertsApiResult.PushUnavailable)
        val pushMsg = (res503Push as BusAlertsApiResult.PushUnavailable).message
        assertTrue(pushMsg.contains("推送"))
        assertTrue(pushMsg.contains("FCM credentials missing on server"))

        val client503PushNoMsg = BusAlertsApiClient(
            "https://alerts.example.test",
            FakeTransport { BusAlertsHttpResponse(503, """{"error":"push_unavailable"}""") },
        )
        val res503PushNoMsg = client503PushNoMsg.upsertAlert(creds, alertId, target, 5)
        assertTrue(res503PushNoMsg is BusAlertsApiResult.PushUnavailable)
        assertTrue((res503PushNoMsg as BusAlertsApiResult.PushUnavailable).message.contains("推送"))

        val client404 = BusAlertsApiClient(
            "https://alerts.example.test",
            FakeTransport { BusAlertsHttpResponse(404, "") },
        )
        val res404 = client404.getAlert(creds, alertId)
        assertTrue(res404 is BusAlertsApiResult.NotFound)
        assertNull(client404.parseAlertRecord("not-json"))
    }

    @Test
    fun scheduledPutUsesDedicatedPathAndKeepsAbsentWindowFieldsOptional() = runTest {
        val creds = InstallationCredentials.generate()
        val alertId = "11111111-2222-4333-8444-555555555555"
        val immediateUrls = mutableListOf<String>()
        val transport = FakeTransport { req ->
            if (req.url.contains("/alerts/") && !req.url.contains("/scheduled-alerts/")) {
                immediateUrls.add(req.url)
            }
            if (req.method == "PUT" && req.url.endsWith("/scheduled-alerts/$alertId")) {
                BusAlertsHttpResponse(
                    201,
                    """
                    {
                      "id": "$alertId",
                      "state": "armed",
                      "expiresAt": "2026-12-10T07:30:00+08:00",
                      "stopId": "B3E60EE895DBBF06",
                      "route": "1A",
                      "direction": "O",
                      "serviceType": 1,
                      "stopSequence": 4,
                      "leadMinutes": 10,
                      "notifyFrom": "2026-12-10T07:00:00+08:00",
                      "notifyUntil": "2026-12-10T07:30:00+08:00"
                    }
                    """.trimIndent(),
                )
            } else {
                BusAlertsHttpResponse(404, "")
            }
        }
        val client = BusAlertsApiClient("https://alerts.example.test", transport)
        val window = BusAlertNotifyWindow(
            notifyFromEpochMillis = java.time.ZonedDateTime.of(
                2026, 12, 10, 7, 0, 0, 0, java.time.ZoneId.of("Asia/Hong_Kong"),
            ).toInstant().toEpochMilli(),
            notifyUntilEpochMillis = java.time.ZonedDateTime.of(
                2026, 12, 10, 7, 30, 0, 0, java.time.ZoneId.of("Asia/Hong_Kong"),
            ).toInstant().toEpochMilli(),
        )
        val target = BusAlertTarget(
            route = "1A",
            direction = "O",
            serviceType = 1,
            stopId = "B3E60EE895DBBF06",
            stopSequence = 4,
            stopNameTc = "旺角奶路臣街",
        )
        val result = client.upsertScheduledAlert(creds, alertId, target, 10, window)
        assertTrue(result is BusAlertsApiResult.Success)
        val record = (result as BusAlertsApiResult.Success).value
        assertEquals("2026-12-10T07:30:00+08:00", record.expiresAtIso)
        assertEquals(record.notifyUntilIso, record.expiresAtIso)
        assertEquals(window, record.notifyWindow)
        val body = transport.requests.single().jsonBody!!
        assertTrue(body.contains("\"notifyFrom\":\"2026-12-10T07:00:00+08:00\""))
        assertTrue(body.contains("\"notifyUntil\":\"2026-12-10T07:30:00+08:00\""))
        assertTrue(body.contains("\"leadMinutes\":10"))
        assertTrue(transport.requests.single().url.contains("/scheduled-alerts/$alertId"))
        assertEquals(0, immediateUrls.size)

        val legacy = client.parseAlertRecord(
            """
            {
              "id": "$alertId",
              "state": "armed",
              "expiresAt": "2026-12-09T02:20:00Z",
              "stopId": "B3E60EE895DBBF06",
              "route": "1A",
              "direction": "O",
              "serviceType": 1,
              "leadMinutes": 5
            }
            """.trimIndent(),
        )
        assertEquals(5, legacy?.leadMinutes)
        assertNull(legacy?.notifyFromIso)
        assertNull(legacy?.notifyUntilIso)
        assertNull(legacy?.notifyWindow)
    }

    @Test
    fun unsupportedScheduledRouteDoesNotFallBackToImmediatePut() = runTest {
        val creds = InstallationCredentials.generate()
        val alertId = "11111111-2222-4333-8444-555555555555"
        val transport = FakeTransport { BusAlertsHttpResponse(404, """{"error":"not_found"}""") }
        val client = BusAlertsApiClient("https://alerts.example.test", transport)
        val window = BusAlertNotifyWindow(
            notifyFromEpochMillis = 1_765_324_800_000L,
            notifyUntilEpochMillis = 1_765_326_600_000L,
        )
        val target = BusAlertTarget(
            route = "1A",
            direction = "O",
            serviceType = 1,
            stopId = "B3E60EE895DBBF06",
            stopNameTc = "旺角",
        )
        val result = client.upsertScheduledAlert(creds, alertId, target, 5, window)
        assertTrue(result is BusAlertsApiResult.NotFound)
        assertEquals(
            "伺服器尚未支援指定時段提醒，未有改為即時提醒。",
            (result as BusAlertsApiResult.NotFound).message,
        )
        assertEquals(1, transport.requests.size)
        assertTrue(transport.requests.single().url.contains("/scheduled-alerts/"))
        assertTrue(transport.requests.single().jsonBody!!.contains("\"leadMinutes\":5"))
    }
}
