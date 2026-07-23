#pragma once
// Binary payload layouts — normative spec: docs/ble-protocol.md
// All integers little-endian. PROTOCOL_VERSION (=2) in app_config.h.
#include <cstdint>
#include <cstring>

namespace proto {

// Payload version bytes are a LAYOUT GENERATION, not the app protocol version.
// The five v2 payloads (Journey/TimeSync/Meters/SlotNames/FuelPrices) kept
// their byte layout, so they still carry (and decoders still require) ver 2.
// Payloads introduced in protocol v3 carry ver 3. Only Status.protocol_ver
// reports the app protocol version (PROTOCOL_VERSION in app_config.h).
constexpr uint8_t kVerLegacy = 2;
constexpr uint8_t kVerV3 = 3;

constexpr uint8_t kMaxSlots = 12;
constexpr uint8_t kMaxMeterGroups = 4;
constexpr uint8_t kMeterNameMax = 36;   // Chinese street names: up to 12 CJK chars
constexpr uint8_t kSlotNameMax = 24;    // route display names: up to 8 CJK chars
constexpr uint8_t kFuelBrands = 5;      // 中石化, 中國石油, 加德士, 埃索, 蜆殼
constexpr uint8_t kFuelTypes = 3;       // 無鉛, 特級無鉛, 柴油
constexpr uint16_t kFuelNA = 0xFFFF;

// Journey minute sentinels
constexpr uint8_t kMinutesNA = 0xFF;
constexpr uint8_t kMinutesCongestion = 0xFE;
constexpr uint8_t kMinutesClosed = 0xFD;

struct TimeSync {
  uint32_t epoch_utc;
  int16_t tz_min;
  uint8_t flags;  // bit0..3: today / +1 / +2 / +3 days use the Sun/PH toll schedule
};

struct JourneyEntry {
  uint8_t slot;     // 1..12
  uint8_t minutes;  // or sentinel
  uint8_t colour;   // 1 red, 2 amber, 3 green, 0 none
};

struct Journey {
  uint32_t capture_epoch;
  uint8_t count;
  JourneyEntry entries[kMaxSlots];
};

struct MeterGroup {
  uint16_t dist_m;
  uint8_t vacant;
  uint8_t total;
  uint8_t lpp;  // longest parking period of the vacant spaces (minutes: 30/60/120), 0 unknown
  char name[kMeterNameMax + 1];  // NUL-terminated Chinese street name
};

struct Meters {
  uint32_t fetch_epoch;
  uint8_t status;  // 0 ok, 1 no-GPS, 2 fetch error, 3 no meters <=4km, 4 no vacancy <=4km
  uint8_t count;
  MeterGroup groups[kMaxMeterGroups];
};

struct SlotName {
  uint8_t slot;
  char name[kSlotNameMax + 1];
};

struct SlotNames {
  uint8_t count;
  SlotName names[kMaxSlots];
};

struct FuelPrices {
  uint32_t fetch_epoch;
  // [brand][type], cents (price * 100); kFuelNA = unavailable
  uint16_t cents[kFuelBrands][kFuelTypes];
};

inline uint32_t rdU32(const uint8_t* p) {
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
inline uint16_t rdU16(const uint8_t* p) { return (uint16_t)p[0] | ((uint16_t)p[1] << 8); }

// Each decoder returns false on malformed input (wrong version / truncated).

inline bool decodeTimeSync(const uint8_t* d, size_t len, TimeSync& out) {
  if (len < 8 || d[0] != kVerLegacy) return false;
  out.epoch_utc = rdU32(d + 1);
  out.tz_min = (int16_t)rdU16(d + 5);
  out.flags = d[7];
  return true;
}

inline bool decodeJourney(const uint8_t* d, size_t len, Journey& out) {
  if (len < 6 || d[0] != kVerLegacy) return false;
  out.capture_epoch = rdU32(d + 1);
  out.count = d[5];
  if (out.count > kMaxSlots || len < 6 + (size_t)out.count * 3) return false;
  for (uint8_t i = 0; i < out.count; i++) {
    const uint8_t* e = d + 6 + i * 3;
    out.entries[i] = {e[0], e[1], e[2]};
    if (out.entries[i].slot < 1 || out.entries[i].slot > kMaxSlots) return false;
  }
  return true;
}

inline bool decodeMeters(const uint8_t* d, size_t len, Meters& out) {
  if (len < 7 || d[0] != kVerLegacy) return false;
  out.fetch_epoch = rdU32(d + 1);
  out.status = d[5];
  out.count = d[6];
  if (out.count > kMaxMeterGroups) return false;
  size_t off = 7;
  for (uint8_t i = 0; i < out.count; i++) {
    if (len < off + 6) return false;
    MeterGroup& g = out.groups[i];
    g.dist_m = rdU16(d + off);
    g.vacant = d[off + 2];
    g.total = d[off + 3];
    g.lpp = d[off + 4];
    uint8_t nl = d[off + 5];
    if (nl > kMeterNameMax || len < off + 6 + nl) return false;
    memcpy(g.name, d + off + 6, nl);
    g.name[nl] = '\0';
    off += 6 + nl;
  }
  return true;
}

inline bool decodeSlotNames(const uint8_t* d, size_t len, SlotNames& out) {
  if (len < 2 || d[0] != kVerLegacy) return false;
  out.count = d[1];
  if (out.count > kMaxSlots) return false;
  size_t off = 2;
  for (uint8_t i = 0; i < out.count; i++) {
    if (len < off + 2) return false;
    SlotName& s = out.names[i];
    s.slot = d[off];
    uint8_t nl = d[off + 1];
    if (s.slot < 1 || s.slot > kMaxSlots || nl > kSlotNameMax || len < off + 2 + nl) return false;
    memcpy(s.name, d + off + 2, nl);
    s.name[nl] = '\0';
    off += 2 + nl;
  }
  return true;
}

inline bool decodeFuelPrices(const uint8_t* d, size_t len, FuelPrices& out) {
  if (len < 5 + 2 * kFuelBrands * kFuelTypes || d[0] != kVerLegacy) return false;
  out.fetch_epoch = rdU32(d + 1);
  size_t off = 5;
  for (int b = 0; b < kFuelBrands; b++)
    for (int t = 0; t < kFuelTypes; t++, off += 2) out.cents[b][t] = rdU16(d + off);
  return true;
}

// ---------------------------------------------------------------------------
// Protocol v3: phone-authored screen layout + generic widget data (TLV).
// The board renders purely by (card type, instance); the phone owns the
// mapping from an instance to the real world (which bus stop / hospital / …).

// Card type ids (registry). 0x00 = empty slot. Unknown ids must be tolerated
// (forward compatibility): the board renders a "update firmware" placeholder.
enum CardType : uint8_t {
  kCardNone = 0x00,
  kCardTunnel = 0x01,    // small; instance 0 紅隧 / 1 東隧 / 2 西隧
  kCardRoute = 0x02,     // small; instance = journey slot 1..12
  kCardMeters = 0x03,    // large; data from the legacy Meters characteristic
  kCardFuel = 0x04,      // large; data from the legacy FuelPrices characteristic
  kCardWeather = 0x10,
  kCardAQHI = 0x11,
  kCardTide = 0x12,
  kCardHospital = 0x13,
  kCardTransit = 0x14,
  kCardCarpark = 0x15,
  kCardBeach = 0x16,
  kCardHSI = 0x17,
  kCardFX = 0x18,
  kCardHoliday = 0x19,
  kCardTransitBoard = 0x1A,  // large; KMB bus-pole skin — reads transit inst 0..3
  kCardMtrBoard = 0x1B,      // large; MTR platform PIDS skin — reads transit inst
                             // 0..3, line colour from the flags high nibble
  kCardWeatherSkin = 0x1C,   // large; full-screen weather (reads Weather inst 0)
  kCardTollSkin = 0x1D,      // large; 易通行 toll board (on-board toll engine)
  kCardClockSkin = 0x1E,     // large; big clock + date (+ weather if present)
  kCardTideSkin = 0x1F,      // large; full-screen tide chart (reads Tide inst 0)
  kCardTrafficNews = 0x20,   // small; active-incident count (payload[0]) + newest
                             // headline (CardLabels). 特別交通消息 / 運輸署
};

// Transit TLV flags byte: low nibble = state bits (b0 scheduled-not-realtime,
// b1 last trip, b2 delayed); HIGH nibble = MTR line index for the MtrBoard skin
// (0-based, order mirrors iOS DashProtocol.mtrLineIndex). Extract with >> 4.
constexpr uint8_t kTransitLineShift = 4;
constexpr uint8_t kTransitLineMask = 0x0F;

constexpr uint8_t kMaxPages = 6;
constexpr uint8_t kCardsPerPage = 3;
// Max distinct (type, instance) cards a layout can reference: 6 pages × 3.
constexpr uint8_t kMaxWidgetInstances = kMaxPages * kCardsPerPage;
constexpr uint8_t kCardLabelMax = 96;     // up to 32 CJK chars — bus-pole dest,
                                          // and a scrolling traffic-news headline
constexpr uint8_t kWidgetPayloadMax = 20; // largest per-type TLV payload
constexpr uint8_t kPageFlagLarge = 0x01;  // page = one full-height card
constexpr uint8_t kPageFlagSplit = 0x02;  // large page split top/bottom: 2 skins
                                          // (slots 0=top, 1=bottom), each half-height

// ScreenConfig (char 000B): 2 + 7*N bytes, N <= kMaxPages -> max 44 bytes.
struct ScreenPage {
  uint8_t flags;                  // bit0: large card page
  uint8_t type[kCardsPerPage];    // card type per slot (kCardNone = empty)
  uint8_t inst[kCardsPerPage];    // instance id per slot
};

struct ScreenConfig {
  uint8_t count;                  // pages, 1..kMaxPages
  ScreenPage pages[kMaxPages];
};

inline bool decodeScreenConfig(const uint8_t* d, size_t len, ScreenConfig& out) {
  if (len < 2 || d[0] != kVerV3) return false;
  out.count = d[1];
  if (out.count < 1 || out.count > kMaxPages) return false;
  if (len < 2 + (size_t)out.count * 7) return false;
  for (uint8_t p = 0; p < out.count; p++) {
    const uint8_t* e = d + 2 + p * 7;
    ScreenPage& pg = out.pages[p];
    pg.flags = e[0];
    bool any = false;
    for (uint8_t c = 0; c < kCardsPerPage; c++) {
      pg.type[c] = e[1 + c * 2];
      pg.inst[c] = e[2 + c * 2];
      if (pg.type[c] != kCardNone) any = true;
    }
    if (!any) return false;  // an all-empty page is malformed
    if (pg.flags & kPageFlagLarge) {
      if (pg.flags & kPageFlagSplit) {
        // A split/stack page is 2..3 stacked zones (slots 0,1 required; 2 opt).
        if (pg.type[0] == kCardNone || pg.type[1] == kCardNone) return false;
      } else if (pg.type[0] == kCardNone || pg.type[1] != kCardNone ||
                 pg.type[2] != kCardNone) {
        return false;  // a plain large page is exactly one card in slot 0
      }
    }
  }
  return true;
}

// Encoder for the 000B read-back (board echoes its active config).
// Returns the number of bytes written (buf must hold 2 + 7*kMaxPages).
inline size_t encodeScreenConfig(uint8_t* buf, const ScreenConfig& cfg) {
  buf[0] = kVerV3;
  buf[1] = cfg.count;
  for (uint8_t p = 0; p < cfg.count && p < kMaxPages; p++) {
    uint8_t* e = buf + 2 + p * 7;
    e[0] = cfg.pages[p].flags;
    for (uint8_t c = 0; c < kCardsPerPage; c++) {
      e[1 + c * 2] = cfg.pages[p].type[c];
      e[2 + c * 2] = cfg.pages[p].inst[c];
    }
  }
  return 2 + (size_t)cfg.count * 7;
}

// WidgetData (char 000C): ver, count, then per record
//   card_type u8, instance u8, len u8, payload[len]   (len <= kWidgetPayloadMax)
struct WidgetRecord {
  uint8_t type;
  uint8_t inst;
  uint8_t len;
  uint8_t payload[kWidgetPayloadMax];
};

struct WidgetBatch {
  uint8_t count;
  WidgetRecord recs[kMaxWidgetInstances];
};

inline bool decodeWidgetBatch(const uint8_t* d, size_t len, WidgetBatch& out) {
  if (len < 2 || d[0] != kVerV3) return false;
  out.count = d[1];
  if (out.count > kMaxWidgetInstances) return false;
  size_t off = 2;
  for (uint8_t i = 0; i < out.count; i++) {
    if (len < off + 3) return false;
    WidgetRecord& r = out.recs[i];
    r.type = d[off];
    r.inst = d[off + 1];
    r.len = d[off + 2];
    if (r.type == kCardNone || r.len > kWidgetPayloadMax || len < off + 3 + r.len) return false;
    memcpy(r.payload, d + off + 3, r.len);
    off += 3 + r.len;
  }
  return true;
}

// CardLabels (char 000D): ver, count, then per entry
//   type u8, instance u8, len u8, UTF-8 bytes (len <= kCardLabelMax).
// Multiple writes merge by (type, instance) — the phone chunks freely.
struct CardLabel {
  uint8_t type;
  uint8_t inst;
  char label[kCardLabelMax + 1];  // NUL-terminated
};

struct CardLabels {
  uint8_t count;
  CardLabel entries[kMaxWidgetInstances];
};

inline bool decodeCardLabels(const uint8_t* d, size_t len, CardLabels& out) {
  if (len < 2 || d[0] != kVerV3) return false;
  out.count = d[1];
  if (out.count > kMaxWidgetInstances) return false;
  size_t off = 2;
  for (uint8_t i = 0; i < out.count; i++) {
    if (len < off + 3) return false;
    CardLabel& e = out.entries[i];
    e.type = d[off];
    e.inst = d[off + 1];
    uint8_t nl = d[off + 2];
    if (e.type == kCardNone || nl > kCardLabelMax || len < off + 3 + nl) return false;
    memcpy(e.label, d + off + 3, nl);
    e.label[nl] = '\0';
    off += 3 + nl;
  }
  return true;
}

// CardParams (char 0012): fetch parameters so a home-mode board can pull a
// card's data itself. Same wire shape as CardLabels but a bigger string:
//   type u8, instance u8, len u8, UTF-8 param string (len <= kCardParamMax).
// Format is a comma-delimited, type-specific string, e.g.
//   transit "kmb,2A,<stopId>,O,1" / "mtr,TKL,TIK,UP"; tide "<station>".
constexpr uint8_t kCardParamMax = 48;
struct CardParam {
  uint8_t type;
  uint8_t inst;
  char params[kCardParamMax + 1];
};
struct CardParams {
  uint8_t count;
  CardParam entries[kMaxWidgetInstances];
};
inline bool decodeCardParams(const uint8_t* d, size_t len, CardParams& out) {
  if (len < 2 || d[0] != kVerV3) return false;
  out.count = d[1];
  if (out.count > kMaxWidgetInstances) return false;
  size_t off = 2;
  for (uint8_t i = 0; i < out.count; i++) {
    if (len < off + 3) return false;
    CardParam& e = out.entries[i];
    e.type = d[off];
    e.inst = d[off + 1];
    uint8_t nl = d[off + 2];
    if (e.type == kCardNone || nl > kCardParamMax || len < off + 3 + nl) return false;
    memcpy(e.params, d + off + 3, nl);
    e.params[nl] = '\0';
    off += 3 + nl;
  }
  return true;
}

// Per-type TLV payload sentinels (see docs/ble-protocol.md §WidgetData)
constexpr uint8_t kEtaNA = 0xFF;        // transit: no ETA
constexpr uint8_t kEtaArriving = 0xFE;  // transit: 即到
constexpr uint8_t kEtaNoService = 0xFD; // transit: 尾班已過
constexpr uint8_t kHolidayNone = 0xFF;  // holiday: none within window

// Status payload (12 bytes) encoder
inline void encodeStatus(uint8_t* out, uint8_t protoVer, uint8_t fwMaj, uint8_t fwMin,
                         uint32_t uptime_s, uint16_t journeyAge_s, uint16_t metersAge_s) {
  out[0] = protoVer;
  out[1] = fwMaj;
  out[2] = fwMin;
  out[3] = 0;
  out[4] = uptime_s & 0xFF;
  out[5] = (uptime_s >> 8) & 0xFF;
  out[6] = (uptime_s >> 16) & 0xFF;
  out[7] = (uptime_s >> 24) & 0xFF;
  out[8] = journeyAge_s & 0xFF;
  out[9] = (journeyAge_s >> 8) & 0xFF;
  out[10] = metersAge_s & 0xFF;
  out[11] = (metersAge_s >> 8) & 0xFF;
}

}  // namespace proto
