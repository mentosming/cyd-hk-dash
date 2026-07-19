// pio test -e native
// Protocol v3 decode/encode + WidgetStore. The byte vectors here are duplicated
// verbatim in ios-app/HKCarDashTests/ProtocolV3Tests.swift — change together.
#include <unity.h>

#include <cstring>

#include "../../src/ble/protocol.h"
#include "../../src/model/widget_store.h"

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
  return UNITY_END();
}
