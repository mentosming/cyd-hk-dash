package com.kmai.hkcardash.alerts

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant

class BusAlertModelsAndPayloadTest {

    @Test
    fun configRequiresHttpsBaseUrlAndAllFirebaseFields() {
        val valid = BusAlertConfig(
            baseUrlRaw = "https://alerts.example.test///",
            firebaseProjectId = "demo-proj",
            firebaseSenderId = "1234567890",
            firebaseAppId = "1:1234567890:android:abcdef",
            firebaseApiKey = "test-api-key",
        )
        assertTrue(valid.isFullyConfigured)
        assertEquals("https://alerts.example.test", valid.normalizedBaseUrl)
        assertNull(valid.missingConfigMessageTc)

        val httpRejected = valid.copy(baseUrlRaw = "http://alerts.example.test")
        assertFalse(httpRejected.isBaseUrlConfigured)
        assertFalse(httpRejected.isFullyConfigured)
        assertNull(httpRejected.normalizedBaseUrl)
        assertNotNull(httpRejected.missingConfigMessageTc)

        val missingFirebase = valid.copy(firebaseApiKey = "")
        assertTrue(missingFirebase.isBaseUrlConfigured)
        assertFalse(missingFirebase.isFirebaseConfigured)
        assertFalse(missingFirebase.isFullyConfigured)
        assertNotNull(missingFirebase.missingConfigMessageTc)

        val emptyConfig = BusAlertConfig("", "", "", "", "")
        assertFalse(emptyConfig.isFullyConfigured)
        assertNotNull(emptyConfig.missingConfigMessageTc)
    }

    @Test
    fun installationCredentialsGenerateCanonicalUuidAnd43CharBase64UrlSecret() {
        val creds = InstallationCredentials.generate()
        assertTrue(InstallationCredentials.isValid(creds.installId, creds.secret))
        assertEquals(43, creds.secret.length)
        assertFalse(creds.secret.contains('='))
        assertFalse(creds.secret.contains('+'))
        assertFalse(creds.secret.contains('/'))

        assertFalse(InstallationCredentials.isValid("not-a-uuid", creds.secret))
        assertFalse(InstallationCredentials.isValid(creds.installId, "short"))
        assertFalse(InstallationCredentials.isValid(creds.installId, creds.secret.dropLast(1) + "="))
    }

    @Test
    fun pushPayloadValidatesAllStringFieldsAndFormatsHongKongClock() {
        // 2026-12-09T01:30:00Z == 09:30 Asia/Hong_Kong
        val nowMs = Instant.parse("2026-12-09T01:25:00Z").toEpochMilli()
        val data = mapOf(
            "alertId" to "A1B2C3D4-E5F6-4789-8ABC-DEF012345678",
            "route" to " 1a ",
            "stopId" to "b3e60ee895dbbf06",
            "direction" to "o",
            "serviceType" to "1",
            "stopSequence" to "4",
            "etaAt" to "2026-12-09T01:30:00Z",
            "stopName" to "旺角奶路臣街",
            "expiresAt" to "2026-12-09T02:20:00Z",
        )

        val parsed = BusAlertPushPayload.parseAndValidate(data, nowEpochMillis = nowMs)
        assertNotNull(parsed)
        assertEquals("a1b2c3d4-e5f6-4789-8abc-def012345678", parsed!!.alertId)
        assertEquals("1A", parsed.route)
        assertEquals("B3E60EE895DBBF06", parsed.stopId)
        assertEquals("O", parsed.direction)
        assertEquals(1, parsed.serviceType)
        assertEquals(4, parsed.stopSequence)
        assertEquals("旺角奶路臣街", parsed.stopName)

        assertEquals("九巴 1A · 預計 09:30 到站", BusAlertNotificationHelper.formatNotificationTitle(parsed))
        assertEquals("旺角奶路臣街（去程）· 點按查看巴士地圖", BusAlertNotificationHelper.formatNotificationBody(parsed))
    }

    @Test
    fun pushPayloadDropsExpiredOrStaleAndInvalidFields() {
        val nowMs = Instant.parse("2026-12-09T01:25:00Z").toEpochMilli()
        val base = mapOf(
            "alertId" to "11111111-2222-4333-8444-555555555555",
            "route" to "968",
            "stopId" to "B3E60EE895DBBF06",
            "direction" to "I",
            "serviceType" to "1",
            "etaAt" to "2026-12-09T01:30:00Z",
            "stopName" to "元朗（西）總站",
            "expiresAt" to "2026-12-09T02:20:00Z",
        )

        // Expired push
        assertNull(
            BusAlertPushPayload.parseAndValidate(
                base + ("expiresAt" to "2026-12-09T01:25:00Z"),
                nowEpochMillis = nowMs,
            )
        )
        // Stale ETA > 120s in the past
        assertNull(
            BusAlertPushPayload.parseAndValidate(
                base + ("etaAt" to "2026-12-09T01:22:00Z"),
                nowEpochMillis = nowMs,
            )
        )
        // Invalid stopId (not 16 hex)
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("stopId" to "SHORT_STOP"), nowMs))
        // Invalid direction
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("direction" to "OUTBOUND"), nowMs))
        // Invalid stopSequence
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("stopSequence" to "0"), nowMs))
        // Invalid serviceType
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("serviceType" to "-1"), nowMs))
        // Blank stopName
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("stopName" to "   "), nowMs))
    }

    @Test
    fun stableRequestCodeIsPositiveAndDeterministicPerAlertId() {
        val id1 = "11111111-2222-4333-8444-555555555555"
        val id2 = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        val code1a = BusAlertNotificationHelper.stableRequestCode(id1)
        val code1b = BusAlertNotificationHelper.stableRequestCode(id1)
        val code2 = BusAlertNotificationHelper.stableRequestCode(id2)
        assertTrue(code1a > 0)
        assertEquals(code1a, code1b)
        assertNotEquals(code1a, code2)
    }
}
