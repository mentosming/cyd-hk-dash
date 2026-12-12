// pio test -e native
// Protocol v3 decode/encode + WidgetStore. The byte vectors here are duplicated
// verbatim in ios-app/HKCarDashTests/ProtocolV3Tests.swift — change together.
#include <unity.h>

#include <cstring>

#include "../../src/ble/gatt_layout.h"
#include "../../src/ble/protocol.h"
#include "../../src/model/widget_store.h"
#include "../../src/net/wifi_policy.h"

// ---- ScreenConfig -----------------------------------------------------------

// 2 pages: [3× tunnel small] + [meters large]. Mirrors ProtocolV3Tests
// testScreenConfigLayout.
static const uint8_t kScreenCfgVec[] = {
    0x03, 0x02,                                       // ver, page_count
    0x00, 0x01, 0x00, 0x01, 0x01, 0x01, 0x02,         // p0: small, tunnel 0/1/2
    0x01, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00,         // p1: large, meters
};

void test_screencfg_decode_valid() {
  proto::ScreenConfig cfg;
  TEST_ASSERT_TRUE(proto::decodeScreenConfig(kScreenCfgVec, sizeof(kScreenCfgVec), cfg));
  TEST_ASSERT_EQUAL_UINT8(2, cfg.count);
  TEST_ASSERT_EQUAL_UINT8(0, cfg.pages[0].flags);
  TEST_ASSERT_EQUAL_UINT8(proto::kCardTunnel, cfg.pages[0].type[0]);
  TEST_ASSERT_EQUAL_UINT8(2, cfg.pages[0].inst[2]);
  TEST_ASSERT_EQUAL_UINT8(proto::kPageFlagLarge, cfg.pages[1].flags);
  TEST_ASSERT_EQUAL_UINT8(proto::kCardMeters, cfg.pages[1].type[0]);
}

void test_screencfg_roundtrip() {
  proto::ScreenConfig cfg;
  TEST_ASSERT_TRUE(proto::decodeScreenConfig(kScreenCfgVec, sizeof(kScreenCfgVec), cfg));
  uint8_t buf[2 + 7 * proto::kMaxPages];
  size_t n = proto::encodeScreenConfig(buf, cfg);
  TEST_ASSERT_EQUAL_size_t(sizeof(kScreenCfgVec), n);
  TEST_ASSERT_EQUAL_MEMORY(kScreenCfgVec, buf, n);
}

void test_screencfg_decode_rejects() {
  proto::ScreenConfig cfg;
  // wrong version byte (legacy 2)
  uint8_t v2[sizeof(kScreenCfgVec)];
  memcpy(v2, kScreenCfgVec, sizeof(v2));
  v2[0] = 0x02;
  TEST_ASSERT_FALSE(proto::decodeScreenConfig(v2, sizeof(v2), cfg));
  // page_count 0 and > kMaxPages
  uint8_t zero[] = {0x03, 0x00};
  TEST_ASSERT_FALSE(proto::decodeScreenConfig(zero, sizeof(zero), cfg));
  uint8_t seven[] = {0x03, 0x07};
  TEST_ASSERT_FALSE(proto::decodeScreenConfig(seven, sizeof(seven), cfg));
  // truncated: says 2 pages, carries 1
  TEST_ASSERT_FALSE(proto::decodeScreenConfig(kScreenCfgVec, 9, cfg));
  // large page with a card in slot 1
  uint8_t largeBad[] = {0x03, 0x01, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00};
  TEST_ASSERT_FALSE(proto::decodeScreenConfig(largeBad, sizeof(largeBad), cfg));
  // all-empty page
  uint8_t empty[] = {0x03, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00};
  TEST_ASSERT_FALSE(proto::decodeScreenConfig(empty, sizeof(empty), cfg));
}

// ---- WidgetData TLV ---------------------------------------------------------

// 2 records: holiday (days=3, 1月1日, "元旦") + AQHI (5/6/risk3). Mirrors
// ProtocolV3Tests testWidgetBatchLayout.
static const uint8_t kBatchVec[] = {
    0x03, 0x02,                                                        // ver, count
    0x19, 0x00, 0x0A, 0x03, 0x01, 0x01, 0x06, 0xE5, 0x85, 0x83, 0xE6,  // holiday
    0x97, 0xA6,                                                        //   "元旦"
    0x11, 0x00, 0x04, 0x05, 0x06, 0x03, 0x00,                          // AQHI
};

void test_widgetbatch_decode() {
  proto::WidgetBatch b;
  TEST_ASSERT_TRUE(proto::decodeWidgetBatch(kBatchVec, sizeof(kBatchVec), b));
  TEST_ASSERT_EQUAL_UINT8(2, b.count);
  TEST_ASSERT_EQUAL_UINT8(proto::kCardHoliday, b.recs[0].type);
  TEST_ASSERT_EQUAL_UINT8(10, b.recs[0].len);
  TEST_ASSERT_EQUAL_UINT8(3, b.recs[0].payload[0]);   // days_until
  TEST_ASSERT_EQUAL_UINT8(6, b.recs[0].payload[3]);   // name_len
  TEST_ASSERT_EQUAL_UINT8(proto::kCardAQHI, b.recs[1].type);
  TEST_ASSERT_EQUAL_UINT8(4, b.recs[1].len);
  TEST_ASSERT_EQUAL_UINT8(5, b.recs[1].payload[0]);
}

void test_widgetbatch_unknown_type_accepted() {
  // Future card type must decode fine (board renders a placeholder card).
  uint8_t vec[] = {0x03, 0x01, 0x55, 0x02, 0x02, 0xAA, 0xBB};
  proto::WidgetBatch b;
  TEST_ASSERT_TRUE(proto::decodeWidgetBatch(vec, sizeof(vec), b));
  TEST_ASSERT_EQUAL_UINT8(0x55, b.recs[0].type);
}

void test_widgetbatch_rejects() {
  proto::WidgetBatch b;
  // type 0 record
  uint8_t t0[] = {0x03, 0x01, 0x00, 0x00, 0x01, 0xAA};
  TEST_ASSERT_FALSE(proto::decodeWidgetBatch(t0, sizeof(t0), b));
  // len beyond kWidgetPayloadMax
  uint8_t big[] = {0x03, 0x01, 0x11, 0x00, 0x15};
  TEST_ASSERT_FALSE(proto::decodeWidgetBatch(big, sizeof(big), b));
  // truncated payload
  TEST_ASSERT_FALSE(proto::decodeWidgetBatch(kBatchVec, sizeof(kBatchVec) - 1, b));
  // wrong version
  uint8_t v2[] = {0x02, 0x00};
  TEST_ASSERT_FALSE(proto::decodeWidgetBatch(v2, sizeof(v2), b));
}

// ---- CardLabels ---------------------------------------------------------

// 1 entry: route slot 7 = "獅隧". Mirrors ProtocolV3Tests testCardLabelsLayout.
static const uint8_t kLabelsVec[] = {
    0x03, 0x01, 0x02, 0x07, 0x06, 0xE7, 0x8D, 0x85, 0xE9, 0x9A, 0xA7,
};

void test_cardlabels_decode() {
  proto::CardLabels l;
  TEST_ASSERT_TRUE(proto::decodeCardLabels(kLabelsVec, sizeof(kLabelsVec), l));
  TEST_ASSERT_EQUAL_UINT8(1, l.count);
  TEST_ASSERT_EQUAL_UINT8(proto::kCardRoute, l.entries[0].type);
  TEST_ASSERT_EQUAL_UINT8(7, l.entries[0].inst);
  TEST_ASSERT_EQUAL_STRING("獅隧", l.entries[0].label);
}

void test_cardlabels_rejects() {
  proto::CardLabels l;
  TEST_ASSERT_FALSE(proto::decodeCardLabels(kLabelsVec, 6, l));  // truncated
  uint8_t longLabel[] = {0x03, 0x01, 0x02, 0x07, 0x29};          // len 41 > max 40
  TEST_ASSERT_FALSE(proto::decodeCardLabels(longLabel, sizeof(longLabel), l));
}

// ---- WidgetStore ---------------------------------------------------------

void test_widgetstore_upsert_and_find() {
  WidgetStore ws;
  uint8_t p1[] = {1, 2, 3};
  TEST_ASSERT_TRUE(ws.upsertData(proto::kCardAQHI, 0, p1, 3, 1000));
  const WidgetEntry* e = ws.find(proto::kCardAQHI, 0);
  TEST_ASSERT_NOT_NULL(e);
  TEST_ASSERT_EQUAL_UINT8(3, e->len);
  TEST_ASSERT_EQUAL_UINT8(2, e->payload[1]);
  TEST_ASSERT_TRUE(e->receivedMs != 0);
  // replace in place — same key must not consume a second slot
  uint8_t p2[] = {9};
  TEST_ASSERT_TRUE(ws.upsertData(proto::kCardAQHI, 0, p2, 1, 2000));
  e = ws.find(proto::kCardAQHI, 0);
  TEST_ASSERT_EQUAL_UINT8(1, e->len);
  TEST_ASSERT_EQUAL_UINT8(9, e->payload[0]);
  TEST_ASSERT_NULL(ws.find(proto::kCardAQHI, 1));
}

void test_widgetstore_label_before_data() {
  // CardLabels may land before any WidgetData: entry exists with label only,
  // then the data upsert reuses the same slot.
  WidgetStore ws;
  TEST_ASSERT_TRUE(ws.upsertLabel(proto::kCardTransit, 3, "獅隧"));
  const WidgetEntry* e = ws.find(proto::kCardTransit, 3);
  TEST_ASSERT_NOT_NULL(e);
  TEST_ASSERT_EQUAL_STRING("獅隧", e->label);
  TEST_ASSERT_EQUAL_UINT32(0, e->receivedMs);  // no data yet
  uint8_t p[] = {5, 12, 23, 0};
  TEST_ASSERT_TRUE(ws.upsertData(proto::kCardTransit, 3, p, 4, 500));
  e = ws.find(proto::kCardTransit, 3);
  TEST_ASSERT_EQUAL_STRING("獅隧", e->label);
  TEST_ASSERT_EQUAL_UINT8(4, e->len);
}

void test_widgetstore_capacity() {
  WidgetStore ws;
  uint8_t p[] = {1};
  for (int i = 0; i < proto::kMaxWidgetInstances; i++) {
    TEST_ASSERT_TRUE(ws.upsertData(proto::kCardTransit, i, p, 1, 100));
  }
  // 19th distinct key: dropped, existing keys still updatable
  TEST_ASSERT_FALSE(ws.upsertData(proto::kCardWeather, 0, p, 1, 100));
  TEST_ASSERT_TRUE(ws.upsertData(proto::kCardTransit, 0, p, 1, 200));
}

void test_widgetstore_mark_loaded() {
  WidgetStore ws;
  uint8_t p[] = {1};
  ws.upsertData(proto::kCardAQHI, 0, p, 1, 99999);
  ws.upsertLabel(proto::kCardTransit, 1, "x");  // label-only: no data timestamp
  ws.markLoaded(5000);
  TEST_ASSERT_EQUAL_UINT32(5000 | 1, ws.find(proto::kCardAQHI, 0)->receivedMs);
  TEST_ASSERT_EQUAL_UINT32(0, ws.find(proto::kCardTransit, 1)->receivedMs);
}

// ---- Legacy v2 payloads & GATT handle ordering (2c00b7e compatibility) -----

void test_legacy_gatt_order_matches_2c00b7e() {
  // Exact registration order from main @ 2c00b7e so Command (0005) and Status
  // (0006) keep their legacy ATT handles across upgrades.
  static const char* kExpectedLegacyPrefix[ble::kLegacyGattCharCount] = {
      UUID_JOURNEY,    UUID_TIMESYNC,  UUID_METERS,  UUID_SLOTNAMES,
      UUID_FUELPRICES, UUID_AUTH,      UUID_COMMAND, UUID_STATUS,
  };
  TEST_ASSERT_EQUAL_size_t(8, ble::kLegacyGattCharCount);
  TEST_ASSERT_TRUE(ble::kGattCharCount >= ble::kLegacyGattCharCount);
  for (size_t i = 0; i < ble::kLegacyGattCharCount; i++) {
    TEST_ASSERT_EQUAL_STRING(kExpectedLegacyPrefix[i], ble::kGattCharOrder[i]);
  }
  // Ensure every UUID in the full table is unique (no accidental duplicate).
  for (size_t i = 0; i < ble::kGattCharCount; i++) {
    for (size_t j = i + 1; j < ble::kGattCharCount; j++) {
      TEST_ASSERT_NOT_EQUAL(0, strcmp(ble::kGattCharOrder[i], ble::kGattCharOrder[j]));
    }
  }
  TEST_ASSERT_EQUAL_UINT8(5, ble::kGattLayoutVersion);
}

void test_legacy_payload_decoders_unchanged() {
  // TimeSync (ver=2, 8B)
  const uint8_t tsVec[8] = {0x02, 0x10, 0x20, 0x30, 0x67, 0xE0, 0x01, 0x05};
  proto::TimeSync ts{};
  TEST_ASSERT_TRUE(proto::decodeTimeSync(tsVec, sizeof(tsVec), ts));
  TEST_ASSERT_EQUAL_UINT32(0x67302010UL, ts.epoch_utc);
  TEST_ASSERT_EQUAL_INT16(480, ts.tz_min);
  TEST_ASSERT_EQUAL_UINT8(0x05, ts.flags);

  // Journey (ver=2, 6 + 3*1 B)
  const uint8_t jVec[9] = {0x02, 0x01, 0x00, 0x00, 0x67, 0x01, 0x01, 14, 3};
  proto::Journey j{};
  TEST_ASSERT_TRUE(proto::decodeJourney(jVec, sizeof(jVec), j));
  TEST_ASSERT_EQUAL_UINT8(1, j.count);
  TEST_ASSERT_EQUAL_UINT8(1, j.entries[0].slot);
  TEST_ASSERT_EQUAL_UINT8(14, j.entries[0].minutes);
  TEST_ASSERT_EQUAL_UINT8(3, j.entries[0].colour);

  // Status (12B)
  uint8_t st[12] = {};
  proto::encodeStatus(st, PROTOCOL_VERSION, FW_MAJOR, FW_MINOR, 0x01020304UL, 120, 0xFFFF);
  TEST_ASSERT_EQUAL_UINT8(PROTOCOL_VERSION, st[0]);
  TEST_ASSERT_EQUAL_UINT8(FW_MAJOR, st[1]);
  TEST_ASSERT_EQUAL_UINT8(FW_MINOR, st[2]);
  TEST_ASSERT_EQUAL_UINT8(0x04, st[4]);
  TEST_ASSERT_EQUAL_UINT8(0x01, st[7]);
  TEST_ASSERT_EQUAL_UINT8(120, st[8]);
  TEST_ASSERT_EQUAL_UINT8(0xFF, st[10]);
  TEST_ASSERT_EQUAL_UINT8(0xFF, st[11]);
}

// ---- UTF-8 byte-length / capacity safety (settings.cpp) --------------------

void test_wifi_config_payload_utf8_bounds() {
  uint8_t buf[wifiota::kWifiConfigMaxBytes];
  size_t len = 0;

  // Valid ASCII + CJK within limits
  TEST_ASSERT_TRUE(
      wifiota::buildWifiConfigPayload(1, "家用WiFi", "pass1234", buf, sizeof(buf), len));
  TEST_ASSERT_EQUAL_UINT8(3, buf[0]);
  TEST_ASSERT_EQUAL_UINT8(1, buf[1]);
  TEST_ASSERT_EQUAL_UINT8(10, buf[2]);  // 2 CJK (6B) + "WiFi" (4B)
  TEST_ASSERT_EQUAL_UINT8(8, buf[3]);
  TEST_ASSERT_EQUAL_size_t(4 + 10 + 8, len);

  // Reject >63 UTF-8 bytes password (22 CJK chars = 66 bytes, even though <63 codepoints!)
  const char* longCjkPass = "密碼密碼密碼密碼密碼密碼密碼密碼密碼密碼密碼密碼";  // 24 CJK = 72 bytes
  TEST_ASSERT_FALSE(
      wifiota::buildWifiConfigPayload(1, "MyAP", longCjkPass, buf, sizeof(buf), len));
  TEST_ASSERT_EQUAL_size_t(0, len);

  // Reject >32 UTF-8 bytes SSID
  const char* longSsid = "123456789012345678901234567890123";  // 33 bytes
  TEST_ASSERT_FALSE(wifiota::buildWifiConfigPayload(1, longSsid, "pw", buf, sizeof(buf), len));

  // Reject undersized output buffer BEFORE copying
  uint8_t tiny[8];
  TEST_ASSERT_FALSE(wifiota::buildWifiConfigPayload(1, "MyAP", "12345", tiny, sizeof(tiny), len));

  // Reject empty SSID when required
  TEST_ASSERT_FALSE(wifiota::buildWifiConfigPayload(1, "", "pw", buf, sizeof(buf), len, true));

  // utf8SafeCopy never splits a 3-byte CJK character
  char out[8];  // max 7 bytes -> fits 2 CJK chars (6 bytes), never 7 bytes!
  size_t n = wifiota::utf8SafeCopy(out, sizeof(out), "香港隧道");
  TEST_ASSERT_EQUAL_size_t(6, n);
  TEST_ASSERT_EQUAL_STRING("香港", out);
}

// ---- Mode-aware WiFi ownership & actions 1/2/3/4/5/6/7 ---------------------

void test_wifi_policy_s3_home_lifecycle() {
  wifiota::OwnershipState s{};
  s.homeSupported = true;
  s.otaSupported = false;

  // Cold reconfiguration: enable Home mode with absent creds -> accepted, kUnconfigured
  auto p = wifiota::planWifiAction(s, 5, 0, 0);
  TEST_ASSERT_TRUE(p.accepted);
  TEST_ASSERT_TRUE(p.setHomeEnabled);
  TEST_ASSERT_TRUE(p.targetHomeEnabled);
  TEST_ASSERT_FALSE(p.wakeHome);
  TEST_ASSERT_TRUE(p.setStatus);
  TEST_ASSERT_EQUAL_UINT8(wifiota::kUnconfigured, p.nextState);
  s.homeEnabled = true;

  // Later saving first-time creds via action 1 starts Home worker (not Car tempJoin)
  p = wifiota::planWifiAction(s, 1, 6, 8);
  TEST_ASSERT_TRUE(p.accepted);
  TEST_ASSERT_TRUE(p.saveCreds);
  TEST_ASSERT_TRUE(p.wakeHome);
  TEST_ASSERT_FALSE(p.startTempJoin);
  TEST_ASSERT_EQUAL_UINT8(wifiota::kJoining, p.nextState);
  s.hasCreds = true;
  s.homeRadioActive = true;

  // Changing creds while active in Home mode via action 1 wakes Home worker
  p = wifiota::planWifiAction(s, 1, 7, 10);
  TEST_ASSERT_TRUE(p.accepted);
  TEST_ASSERT_TRUE(p.saveCreds);
  TEST_ASSERT_TRUE(p.credsChanged);
  TEST_ASSERT_TRUE(p.wakeHome);
  TEST_ASSERT_FALSE(p.startTempJoin);

  // Action 4 in Home mode requests NTP without starting a Car tempJoin
  p = wifiota::planWifiAction(s, 4, 0, 0);
  TEST_ASSERT_TRUE(p.accepted);
  TEST_ASSERT_TRUE(p.wakeHome);
  TEST_ASSERT_TRUE(p.requestHomeNtp);
  TEST_ASSERT_FALSE(p.startTempJoin);

  // Manual scan in active S3 Home mode must NOT shut Home WiFi down afterward
  TEST_ASSERT_FALSE(wifiota::shouldShutWifiOffAfterTempOp(s));

  // Action 3 (forget) in Home mode clears creds, wakes Home stop, sets kUnconfigured
  p = wifiota::planWifiAction(s, 3, 0, 0);
  TEST_ASSERT_TRUE(p.accepted);
  TEST_ASSERT_TRUE(p.clearCreds);
  TEST_ASSERT_TRUE(p.wakeHome);
  TEST_ASSERT_TRUE(p.setStatus);
  TEST_ASSERT_EQUAL_UINT8(wifiota::kUnconfigured, p.nextState);
  s.hasCreds = false;
  s.homeRadioActive = false;

  // Restore creds + Home active, then switch to Car mode (action 6)
  s.hasCreds = true;
  s.homeRadioActive = true;
  p = wifiota::planWifiAction(s, 6, 0, 0);
  TEST_ASSERT_TRUE(p.accepted);
  TEST_ASSERT_TRUE(p.setHomeEnabled);
  TEST_ASSERT_FALSE(p.targetHomeEnabled);
  TEST_ASSERT_TRUE(p.wakeHome);
  TEST_ASSERT_EQUAL_UINT8(wifiota::kStored, p.nextState);
  s.homeEnabled = false;
  s.homeRadioActive = false;

  // In Car mode, manual scan/join MUST shut temporary WiFi back down
  TEST_ASSERT_TRUE(wifiota::shouldShutWifiOffAfterTempOp(s));

  // Switching back to Home (action 5) while a Car tempJoin is active cancels tempJoin
  s.tempJoinActive = true;
  p = wifiota::planWifiAction(s, 5, 0, 0);
  TEST_ASSERT_TRUE(p.accepted);
  TEST_ASSERT_TRUE(p.cancelTempJoin);
  TEST_ASSERT_TRUE(p.setHomeEnabled);
  TEST_ASSERT_TRUE(p.targetHomeEnabled);
  TEST_ASSERT_TRUE(p.wakeHome);
}

void test_wifi_policy_cyd_home_rejected_and_car_preserved() {
  wifiota::OwnershipState s{};
  s.homeSupported = false;
  s.otaSupported = true;

  // CYD must reject Home mode (action 5) and never report success/active
  auto p = wifiota::planWifiAction(s, 5, 5, 8);
  TEST_ASSERT_FALSE(p.accepted);
  TEST_ASSERT_FALSE(p.saveCreds);
  TEST_ASSERT_FALSE(p.setHomeEnabled);
  TEST_ASSERT_FALSE(p.wakeHome);

  // Car mode action 1 saves creds and starts serialized tempJoin
  p = wifiota::planWifiAction(s, 1, 5, 8);
  TEST_ASSERT_TRUE(p.accepted);
  TEST_ASSERT_TRUE(p.saveCreds);
  TEST_ASSERT_TRUE(p.startTempJoin);
  s.hasCreds = true;

  // Car mode action 4 with inline creds does NOT overwrite already-stored creds
  p = wifiota::planWifiAction(s, 4, 4, 8);
  TEST_ASSERT_TRUE(p.accepted);
  TEST_ASSERT_FALSE(p.saveCreds);
  TEST_ASSERT_TRUE(p.startTempJoin);
  TEST_ASSERT_TRUE(p.useInlineCreds);

  // CYD RAM guard + serialization decisions
  TEST_ASSERT_EQUAL_UINT8((uint8_t)wifiota::TempOpDecision::kHeapLow,
                          (uint8_t)wifiota::decideTempScan(s, true, false));
  TEST_ASSERT_EQUAL_UINT8((uint8_t)wifiota::TempOpDecision::kStart,
                          (uint8_t)wifiota::decideTempScan(s, true, true));
  s.tempScanActive = true;
  TEST_ASSERT_EQUAL_UINT8((uint8_t)wifiota::TempOpDecision::kBusyOtherOp,
                          (uint8_t)wifiota::decideTempJoin(s, true, true));
  // Home stop never kills an active temp scan
  TEST_ASSERT_FALSE(wifiota::shouldShutWifiOffWhenHomeStops(s));
}

// ---- OTA target board guard & manifest parsing -----------------------------

void test_ota_board_guard_and_manifest() {
  // S3 refuses action 2 immediately with kOtaFail + kFailOtaUnsupportedTarget
  wifiota::OwnershipState s3{};
  s3.homeSupported = true;
  s3.otaSupported = false;
  s3.hasCreds = true;
  auto pS3 = wifiota::planWifiAction(s3, 2, 0, 0);
  TEST_ASSERT_FALSE(pS3.accepted);
  TEST_ASSERT_FALSE(pS3.armOta);
  TEST_ASSERT_TRUE(pS3.setStatus);
  TEST_ASSERT_EQUAL_UINT8(wifiota::kOtaFail, pS3.nextState);
  TEST_ASSERT_EQUAL_UINT8(wifiota::kFailOtaUnsupportedTarget, pS3.failReason);

  // CYD preserves action 2 OTA arming
  wifiota::OwnershipState cyd{};
  cyd.homeSupported = false;
  cyd.otaSupported = true;
  cyd.hasCreds = true;
  auto pCyd = wifiota::planWifiAction(cyd, 2, 0, 0);
  TEST_ASSERT_TRUE(pCyd.accepted);
  TEST_ASSERT_TRUE(pCyd.armOta);
  TEST_ASSERT_EQUAL_UINT8(wifiota::kRebootForOta, pCyd.nextState);

  // Legacy CYD-only ota.json (no board field)
  const char* legacyManifest =
      "{\"version\":\"0.4.0\",\"major\":0,\"minor\":4,\"size\":1200000,"
      "\"url\":\"https://mentosming.github.io/cyd-hk-dash/firmware/firmware.bin\"}";
  wifiota::OtaManifest om{};
  uint8_t reason = 0;

  // CYD accepts legacy untargeted manifest
  TEST_ASSERT_TRUE(wifiota::parseOtaManifest(legacyManifest, "cyd", true, om, reason));
  TEST_ASSERT_EQUAL_UINT32(0, om.major);
  TEST_ASSERT_EQUAL_UINT32(4, om.minor);
  TEST_ASSERT_TRUE(wifiota::isOtaNewer(om.major, om.minor, 0, 3));
  TEST_ASSERT_FALSE(wifiota::isOtaNewer(0, 3, 0, 3));

  // S3 MUST reject legacy untargeted CYD manifest
  TEST_ASSERT_FALSE(wifiota::parseOtaManifest(legacyManifest, "s3", false, om, reason));
  TEST_ASSERT_EQUAL_UINT8(wifiota::kFailOtaTargetMismatch, reason);

  // Targeted manifest enforces exact board match
  const char* s3Manifest =
      "{\"board\":\"s3\",\"major\":0,\"minor\":4,"
      "\"url\":\"https://mentosming.github.io/cyd-hk-dash/firmware/firmware-s3.bin\"}";
  TEST_ASSERT_TRUE(wifiota::parseOtaManifest(s3Manifest, "s3", false, om, reason));
  TEST_ASSERT_FALSE(wifiota::parseOtaManifest(s3Manifest, "cyd", true, om, reason));
  TEST_ASSERT_EQUAL_UINT8(wifiota::kFailOtaTargetMismatch, reason);
}

int main() {
  UNITY_BEGIN();
  RUN_TEST(test_screencfg_decode_valid);
  RUN_TEST(test_screencfg_roundtrip);
  RUN_TEST(test_screencfg_decode_rejects);
  RUN_TEST(test_widgetbatch_decode);
  RUN_TEST(test_widgetbatch_unknown_type_accepted);
  RUN_TEST(test_widgetbatch_rejects);
  RUN_TEST(test_cardlabels_decode);
  RUN_TEST(test_cardlabels_rejects);
  RUN_TEST(test_widgetstore_upsert_and_find);
  RUN_TEST(test_widgetstore_label_before_data);
  RUN_TEST(test_widgetstore_capacity);
  RUN_TEST(test_widgetstore_mark_loaded);
  RUN_TEST(test_legacy_gatt_order_matches_2c00b7e);
  RUN_TEST(test_legacy_payload_decoders_unchanged);
  RUN_TEST(test_wifi_config_payload_utf8_bounds);
  RUN_TEST(test_wifi_policy_s3_home_lifecycle);
  RUN_TEST(test_wifi_policy_cyd_home_rejected_and_car_preserved);
  RUN_TEST(test_ota_board_guard_and_manifest);
  return UNITY_END();
}
