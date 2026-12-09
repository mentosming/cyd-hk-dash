package com.kmai.hkcardash.alerts

import com.kmai.hkcardash.domain.KmbDeepLink
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.time.Instant

class BusAlertModelsAndPayloadTest {

    private fun serverWireV1Fixture(): Map<String, String> = mapOf(
        "type" to "bus_arrival_alert",
        "version" to "1",
        "eventId" to "f47ac10b-58cc-4372-a567-0e02b2c3d479",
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
    fun pushPayloadValidatesAllWireV1FieldsAndFormatsHongKongClock() {
        // 2026-12-09T01:30:00Z == 09:30 Asia/Hong_Kong
        val nowMs = Instant.parse("2026-12-09T01:25:00Z").toEpochMilli()
        val parsed = BusAlertPushPayload.parseAndValidate(
            data = serverWireV1Fixture(),
            nowEpochMillis = nowMs,
        )
        assertNotNull(parsed)
        assertEquals("bus_arrival_alert", parsed!!.type)
        assertEquals(1, parsed.version)
        assertEquals("f47ac10b-58cc-4372-a567-0e02b2c3d479", parsed.eventId)
        assertEquals("a1b2c3d4-e5f6-4789-8abc-def012345678", parsed.alertId)
        assertEquals("1A", parsed.route)
        assertEquals("B3E60EE895DBBF06", parsed.stopId)
        assertEquals("O", parsed.direction)
        assertEquals(1, parsed.serviceType)
        assertEquals(4, parsed.stopSequence)
        assertEquals("旺角奶路臣街", parsed.stopName)

        assertEquals("九巴 1A · 預計 09:30 到站", BusAlertNotificationHelper.formatNotificationTitle(parsed))
        assertEquals("旺角奶路臣街（去程）· 點按查看巴士地圖", BusAlertNotificationHelper.formatNotificationBody(parsed))

        // Optional stopSequence omitted is valid
        val withoutSeq = BusAlertPushPayload.parseAndValidate(
            data = serverWireV1Fixture() - "stopSequence",
            nowEpochMillis = nowMs,
        )
        assertNotNull(withoutSeq)
        assertNull(withoutSeq!!.stopSequence)
    }

    @Test
    fun pushPayloadDropsMissingOrMalformedWireV1FieldsAndExpiredOrStalePushes() {
        val nowMs = Instant.parse("2026-12-09T01:25:00Z").toEpochMilli()
        val base = mapOf(
            "type" to "bus_arrival_alert",
            "version" to "1",
            "eventId" to "22222222-3333-4444-8555-666666666666",
            "alertId" to "11111111-2222-4333-8444-555555555555",
            "route" to "968",
            "stopId" to "B3E60EE895DBBF06",
            "direction" to "I",
            "serviceType" to "1",
            "etaAt" to "2026-12-09T01:30:00Z",
            "stopName" to "元朗（西）總站",
            "expiresAt" to "2026-12-09T02:20:00Z",
        )

        // Exact wire v1 type & version required
        assertNull(BusAlertPushPayload.parseAndValidate(base - "type", nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("type" to "BUS_ARRIVAL_ALERT"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("type" to "other_alert"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base - "version", nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("version" to "2"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("version" to "01"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("version" to "v1"), nowMs))

        // UUIDv4 required for eventId and alertId (reject missing, UUIDv1, nil, wrong variant, short)
        assertNull(BusAlertPushPayload.parseAndValidate(base - "eventId", nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("eventId" to "11111111-2222-1333-8444-555555555555"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("eventId" to "00000000-0000-0000-0000-000000000000"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("eventId" to "11111111-2222-4333-c444-555555555555"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("eventId" to "1-2-43-84-5"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("alertId" to "11111111-2222-1333-8444-555555555555"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("alertId" to "00000000-0000-0000-0000-000000000000"), nowMs))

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
        // Invalid stopSequence strings
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("stopSequence" to "0"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("stopSequence" to "+1"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("stopSequence" to "01"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("stopSequence" to "abc"), nowMs))
        // Invalid serviceType strings
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("serviceType" to "-1"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("serviceType" to "0"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("serviceType" to "+1"), nowMs))
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("serviceType" to "01"), nowMs))
        // Blank stopName
        assertNull(BusAlertPushPayload.parseAndValidate(base + ("stopName" to "   "), nowMs))
    }

    @Test
    fun deterministicDeepLinkPreservesExactAlertTargetFields() {
        val nowMs = Instant.parse("2026-12-09T01:25:00Z").toEpochMilli()
        val parsed = BusAlertPushPayload.parseAndValidate(serverWireV1Fixture(), nowMs)!!
        val uri1 = BusAlertNotificationHelper.buildLaunchUriString(parsed)
        val uri2 = BusAlertNotificationHelper.buildLaunchUriString(parsed)
        assertEquals(uri1, uri2)

        val deepLink = KmbDeepLink.parse(uri1)
        assertNotNull(deepLink)
        assertEquals(KmbDeepLink.Destination.MAP, deepLink!!.destination)
        assertEquals("1A", deepLink.route)
        assertEquals("O", deepLink.bound)
        assertEquals("1", deepLink.serviceType)
        assertEquals("B3E60EE895DBBF06", deepLink.stopId)
        assertEquals(4, deepLink.stopSequence)
        assertEquals("a1b2c3d4-e5f6-4789-8abc-def012345678", deepLink.alertId)
        assertEquals(parsed.expiresAtEpochMillis, deepLink.expiresAtEpochMillis)
        assertTrue(deepLink.triggerRefresh)
    }

    @Test
    fun replayDedupePersistsAcrossProcessDeathAndEnforcesBound() {
        val tempDir = Files.createTempDirectory("bus-alert-dedupe-test").toFile()
        try {
            val file = File(tempDir, "seen_events.txt")
            val nowMs = Instant.parse("2026-12-09T01:25:00Z").toEpochMilli()
            val futureMs = Instant.parse("2026-12-09T02:20:00Z").toEpochMilli()
            val event1 = "f47ac10b-58cc-4372-a567-0e02b2c3d479"
            val event2 = "11111111-2222-4333-8444-555555555555"
            val event3 = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
            val event4 = "99999999-8888-4777-8666-555555555555"

            val storeBeforeDeath = BusAlertPushEventDedupeStore(file = file, maxEntries = 3)
            assertTrue(storeBeforeDeath.recordIfNew(event1, futureMs, nowMs))
            // Immediate replay in same process is suppressed
            assertFalse(storeBeforeDeath.recordIfNew(event1.uppercase(), futureMs, nowMs))

            // Simulate process death (new store instance reading persisted no-backup file)
            val storeAfterRestart = BusAlertPushEventDedupeStore(file = file, maxEntries = 3)
            assertTrue(storeAfterRestart.contains(event1))
            assertFalse(storeAfterRestart.recordIfNew(event1, futureMs, nowMs))

            // Distinct eventIds are accepted; maxEntries=3 evicts oldest (event1) on 4th insert
            assertTrue(storeAfterRestart.recordIfNew(event2, futureMs, nowMs))
            assertTrue(storeAfterRestart.recordIfNew(event3, futureMs, nowMs))
            assertTrue(storeAfterRestart.recordIfNew(event4, futureMs, nowMs))

            val storeAfterEviction = BusAlertPushEventDedupeStore(file = file, maxEntries = 3)
            assertFalse(storeAfterEviction.contains(event1))
            assertTrue(storeAfterEviction.contains(event2))
            assertTrue(storeAfterEviction.contains(event3))
            assertTrue(storeAfterEviction.contains(event4))

            // Expired entries are pruned on subsequent write
            val laterMs = futureMs + 1_000L
            val event5 = "12345678-1234-4123-8123-123456789abc"
            assertTrue(storeAfterEviction.recordIfNew(event5, laterMs + 60_000L, laterMs))
            val storeAfterPrune = BusAlertPushEventDedupeStore(file = file, maxEntries = 3)
            assertFalse(storeAfterPrune.contains(event2))
            assertFalse(storeAfterPrune.contains(event3))
            assertFalse(storeAfterPrune.contains(event4))
            assertTrue(storeAfterPrune.contains(event5))
        } finally {
            tempDir.deleteRecursively()
        }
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
