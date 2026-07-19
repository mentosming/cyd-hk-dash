#include "net_data.h"

// Whole module is S3/PSRAM-only: TLS + NimBLE together need the extra RAM.
#if defined(BOARD_HAS_PSRAM)

#include <Arduino.h>
#include <ArduinoJson.h>
#include <HTTPClient.h>
#include <Preferences.h>
#include <WiFi.h>
#include <WiFiClientSecure.h>

#include <esp_heap_caps.h>

#include "../ble/protocol.h"
#include "../model/app_state.h"
#include "../model/hk_clock.h"

namespace netdata {
namespace {

// Parse JSON out of PSRAM so it never competes with WiFi/TLS/BLE for the scarce
// internal heap.
struct PsramAllocator : ArduinoJson::Allocator {
  void* allocate(size_t n) override { return heap_caps_malloc(n, MALLOC_CAP_SPIRAM); }
  void deallocate(void* p) override { heap_caps_free(p); }
  void* reallocate(void* p, size_t n) override {
    return heap_caps_realloc(p, n, MALLOC_CAP_SPIRAM);
  }
};
PsramAllocator g_jsonAlloc;

bool g_home = false;
TaskHandle_t g_task = nullptr;

// HKO open data: current weather (rhrread) + warnings (warnsum) + 9-day
// forecast (fnd, for today's max/min).
constexpr char kRhrreadUrl[] =
    "https://data.weather.gov.hk/weatherAPI/opendata/weather.php?dataType=rhrread&lang=en";
constexpr char kWarnsumUrl[] =
    "https://data.weather.gov.hk/weatherAPI/opendata/weather.php?dataType=warnsum&lang=en";
constexpr char kFndUrl[] =
    "https://data.weather.gov.hk/weatherAPI/opendata/weather.php?dataType=fnd&lang=en";
constexpr char kAqhiUrl[] = "https://dashboard.data.gov.hk/api/aqhi-individual?format=json";
constexpr char kHsiUrl[] =
    "https://query1.finance.yahoo.com/v8/finance/chart/%5EHSI?interval=1d&range=2d";
constexpr char kFuelUrl[] =
    "https://www.consumer.org.hk/pricewatch/oilwatch/opendata/oilprice.json";
constexpr char kHolidayUrl[] = "https://www.1823.gov.hk/common/ical/tc.json";
constexpr char kTideUrlFmt[] = "https://data.weather.gov.hk/weatherAPI/opendata/opendata.php"
                               "?dataType=HHOT&station=%s&year=%d&month=%d&rformat=json";
const char* const kFuelBrandsEn[] = {"Sinopec", "PetroChina", "Caltex", "Esso", "Shell"};
const char* const kFuelTypesEn[] = {"Standard Petrol", "Premium Petrol", "Diesel"};
constexpr uint32_t kFetchPeriodMs = 10 * 60 * 1000;  // 10 min
constexpr uint32_t kJoinTimeoutMs = 15000;

Preferences& modePrefs() {
  static Preferences p;
  return p;
}

bool loadHome() {
  Preferences p;
  p.begin("netd", true);
  bool e = p.getBool("home", false);
  p.end();
  return e;
}
void saveHome(bool e) {
  Preferences p;
  p.begin("netd", false);
  p.putBool("home", e);
  p.end();
}

bool wifiCreds(String& ssid, String& pass) {
  Preferences p;
  p.begin("wifi", true);
  ssid = p.getString("ssid", "");
  pass = p.getString("pass", "");
  p.end();
  return ssid.length() > 0;
}

// ---- write a fetched record into the shared WidgetStore (mirrors the BLE
// WidgetData path) so the display renders it identically ------------------
uint8_t g_stType, g_stInst, g_stLen;
uint8_t g_stPayload[proto::kWidgetPayloadMax];
void applyStaged(AppState& s) {
  s.widgets.upsertData(g_stType, g_stInst, g_stPayload, g_stLen, millis());
  s.widgetsDirty = true;
}
void pushWidget(uint8_t type, uint8_t inst, const uint8_t* p, uint8_t len) {
  if (len > sizeof(g_stPayload)) return;
  g_stType = type;
  g_stInst = inst;
  g_stLen = len;
  memcpy(g_stPayload, p, len);
  appstate::with(applyStaged);
}

// GET `url` over HTTPS and parse the JSON body into `doc`.
// NOTE: HK gov open-data (data.weather.gov.hk etc.) is served with a Hongkong
// Post e-Cert CA that is NOT in the standard Mozilla bundle the Arduino core
// embeds — so setCACertBundle() would reject it and no data would ever load.
// The data is public + read-only (no credentials, no privacy), so we skip cert
// validation here rather than pin each gov CA (which also rotates).
bool fetchDoc(const char* url, JsonDocument& doc) {
  WiFiClientSecure client;
  client.setInsecure();
  client.setTimeout(12);
  HTTPClient http;
  if (!http.begin(client, url)) return false;
  http.setConnectTimeout(12000);
  int code = http.GET();
  if (code != HTTP_CODE_OK) {
    log_w("netdata: HTTP %d for %s", code, url);
    http.end();
    return false;
  }

  // Read the body into PSRAM (never the scarce internal heap) when the server
  // gives a Content-Length; the stream is then the raw body (no chunk markers).
  int len = http.getSize();
  DeserializationError err = DeserializationError::EmptyInput;
  if (len > 0) {
    char* buf = (char*)heap_caps_malloc(len + 1, MALLOC_CAP_SPIRAM);
    if (buf) {
      WiFiClient* s = http.getStreamPtr();
      int got = 0;
      while (got < len && http.connected()) {
        int n = s->readBytes(buf + got, len - got);
        if (n <= 0) break;
        got += n;
      }
      buf[got] = '\0';
      // Some feeds (1823 holidays) start with a UTF-8 BOM — skip it.
      const char* json = buf;
      if (got >= 3 && (uint8_t)buf[0] == 0xEF && (uint8_t)buf[1] == 0xBB &&
          (uint8_t)buf[2] == 0xBF) { json = buf + 3; got -= 3; }
      err = deserializeJson(doc, json, got);
      heap_caps_free(buf);
    }
  } else {
    // Chunked / unknown length: getString() de-chunks (small internal spike).
    err = deserializeJson(doc, http.getString());
  }
  http.end();
  if (err) log_w("netdata: JSON %s", err.c_str());
  return !err;
}

// HKO warnsum → the 16-bit warn_mask (mirror of iOS WeatherService bit map).
uint16_t parseWarnings(JsonDocument& doc) {
  uint16_t m = 0;
  for (JsonPair kv : doc.as<JsonObject>()) {
    const char* type = kv.key().c_str();
    const char* code = kv.value()["code"] | "";
    if (!strcmp(type, "WTCSGNL")) {
      if (!strncmp(code, "TC10", 4)) m |= 1 << 4;
      else if (!strncmp(code, "TC9", 3)) m |= 1 << 3;
      else if (!strncmp(code, "TC8", 3)) m |= 1 << 2;
      else if (!strncmp(code, "TC3", 3)) m |= 1 << 1;
      else if (!strncmp(code, "TC1", 3)) m |= 1 << 0;
    } else if (!strcmp(type, "WRAIN")) {
      if (!strcmp(code, "WRAINB")) m |= 1 << 7;
      else if (!strcmp(code, "WRAINR")) m |= 1 << 6;
      else if (!strcmp(code, "WRAINA")) m |= 1 << 5;
    } else if (!strcmp(type, "WTS")) m |= 1 << 8;
    else if (!strcmp(type, "WMSGNL")) m |= 1 << 9;
    else if (!strcmp(type, "WCOLD")) m |= 1 << 10;
    else if (!strcmp(type, "WHOT")) m |= 1 << 11;
    else if (!strcmp(type, "WFROST")) m |= 1 << 12;
    else if (!strcmp(type, "WFIRE")) m |= 1 << 13;
    else if (!strcmp(type, "WL") || !strcmp(type, "WFNTSA")) m |= 1 << 14;
    else if (!strcmp(type, "WTMW")) m |= 1 << 15;
  }
  return m;
}

// ---- weather ------------------------------------------------------------
// rhrread (temp/rh/uv/icon) + warnsum (warn_mask) + fnd (today's max/min) →
// the 8-byte Weather payload (docs/ble-protocol.md).
void fetchWeather() {
  JsonDocument doc(&g_jsonAlloc);
  if (!fetchDoc(kRhrreadUrl, doc)) return;

  int temp = 0;
  bool haveTemp = false;
  for (JsonObject d : doc["temperature"]["data"].as<JsonArray>()) {
    if (!haveTemp) { temp = d["value"] | 0; haveTemp = true; }
    if (strstr(d["place"] | "", "Hong Kong Observatory")) { temp = d["value"] | temp; break; }
  }
  int rh = doc["humidity"]["data"][0]["value"] | 0;
  float uv = doc["uvindex"]["data"][0]["value"] | 0.0f;
  int icon = doc["icon"][0] | 0;

  // Warnings (best-effort — leave 0 if the call fails).
  uint16_t warn = 0;
  {
    JsonDocument wd(&g_jsonAlloc);
    if (fetchDoc(kWarnsumUrl, wd)) warn = parseWarnings(wd);
  }

  // Today's forecast max/min (fnd weatherForecast[0]); fall back to current temp.
  int tmax = temp, tmin = temp;
  {
    JsonDocument fd(&g_jsonAlloc);
    if (fetchDoc(kFndUrl, fd)) {
      JsonObject today = fd["weatherForecast"][0];
      tmax = today["forecastMaxtemp"]["value"] | temp;
      tmin = today["forecastMintemp"]["value"] | temp;
    }
  }

  uint8_t payload[8];
  payload[0] = (int8_t)temp;
  payload[1] = (uint8_t)rh;
  payload[2] = (uint8_t)icon;
  payload[3] = (uint8_t)(warn & 0xFF);
  payload[4] = (uint8_t)(warn >> 8);
  payload[5] = uv > 0 ? (uint8_t)(uv * 10.0f) : 0xFF;
  payload[6] = (int8_t)tmax;
  payload[7] = (int8_t)tmin;
  pushWidget(proto::kCardWeather, 0, payload, sizeof(payload));
  log_i("netdata: weather %d°C rh%d%% max%d min%d warn0x%x heap %u", temp, rh, tmax, tmin,
        warn, (unsigned)ESP.getFreeHeap());
}

// ---- AQHI (空氣質素) — general + roadside band + risk (4B) ----------------
bool isRoadside(const char* s) {  // exact roadside stations (Central/Western is general)
  return !strcmp(s, "Central") || !strcmp(s, "Causeway Bay") || !strcmp(s, "Mong Kok") ||
         !strcmp(s, "中環") || !strcmp(s, "銅鑼灣") || !strcmp(s, "旺角");
}
void fetchAqhi() {
  JsonDocument doc(&g_jsonAlloc);
  if (!fetchDoc(kAqhiUrl, doc)) return;
  uint8_t general = 0, roadside = 0, worstRisk = 0;
  for (JsonObject row : doc.as<JsonArray>()) {
    const char* station = row["station"] | "";
    uint8_t band;
    if (const char* raw = row["aqhi"].as<const char*>())  // "10+" → 11
      band = strchr(raw, '+') ? 11 : (uint8_t)atoi(raw);
    else
      band = (uint8_t)(row["aqhi"] | 0);
    if (band == 0) continue;
    if (isRoadside(station)) { if (band > roadside) roadside = band; }
    else if (band > general) general = band;
    const char* r = row["health_risk"] | "";
    uint8_t risk = strstr(r, "Serious") ? 5 : strstr(r, "Very") ? 4 : strstr(r, "High") ? 3
                 : strstr(r, "Moderate") ? 2 : strstr(r, "Low") ? 1 : 0;
    if (risk > worstRisk) worstRisk = risk;
  }
  if (general == 0 && roadside == 0) return;
  uint8_t payload[4] = {general, roadside, worstRisk, 0};
  pushWidget(proto::kCardAQHI, 0, payload, sizeof(payload));
  log_i("netdata: aqhi g%u r%u risk%u", general, roadside, worstRisk);
}

// ---- 恒指 (Yahoo chart) — level×100 + change bp (7B) ----------------------
bool marketOpen() {
  if (hkclock::syncState() == hkclock::Sync::NEVER) return false;
  hkclock::Local t = hkclock::now();
  if (t.dow == 0 || t.dow == 6) return false;  // weekend
  uint32_t s = t.secOfDay;
  return s >= 9 * 3600 + 1800 && s <= 16 * 3600;  // ~09:30–16:00
}
void fetchHsi() {
  JsonDocument doc(&g_jsonAlloc);
  if (!fetchDoc(kHsiUrl, doc)) return;
  JsonObject meta = doc["chart"]["result"][0]["meta"];
  double price = meta["regularMarketPrice"] | 0.0;
  if (price <= 0) return;
  double prev = meta["chartPreviousClose"] | (meta["previousClose"] | 0.0);
  uint32_t level = (uint32_t)(price * 100.0 + 0.5);
  int16_t change = prev > 0 ? (int16_t)((price / prev - 1.0) * 10000.0) : 0;
  uint8_t payload[7];
  payload[0] = level & 0xFF; payload[1] = (level >> 8) & 0xFF;
  payload[2] = (level >> 16) & 0xFF; payload[3] = (level >> 24) & 0xFF;
  payload[4] = (uint16_t)change & 0xFF; payload[5] = ((uint16_t)change >> 8) & 0xFF;
  payload[6] = marketOpen() ? 0x01 : 0;
  pushWidget(proto::kCardHSI, 0, payload, sizeof(payload));
  log_i("netdata: hsi %u chg%d", level, change);
}

// ---- 油價 (消委會) — legacy FuelPrices state (cents[brand][type]) ----------
proto::FuelPrices g_stFuel;
void applyFuel(AppState& s) {
  s.fuel = g_stFuel;
  s.fuelReceivedMs = millis() | 1;
  s.fuelDirty = true;
}
void fetchFuel() {
  JsonDocument doc(&g_jsonAlloc);
  if (!fetchDoc(kFuelUrl, doc)) return;
  proto::FuelPrices fp{};
  fp.fetch_epoch = hkclock::epochUtc();
  for (int b = 0; b < proto::kFuelBrands; b++)
    for (int t = 0; t < proto::kFuelTypes; t++) fp.cents[b][t] = proto::kFuelNA;
  bool any = false;
  for (JsonObject entry : doc.as<JsonArray>()) {
    const char* typeEn = entry["type"]["en"] | "";
    int t = -1;
    for (int i = 0; i < proto::kFuelTypes; i++)
      if (!strcmp(typeEn, kFuelTypesEn[i])) t = i;
    if (t < 0) continue;
    for (JsonObject p : entry["prices"].as<JsonArray>()) {
      const char* vEn = p["vendor"]["en"] | "";
      int b = -1;
      for (int i = 0; i < proto::kFuelBrands; i++)
        if (!strcmp(vEn, kFuelBrandsEn[i])) b = i;
      if (b < 0) continue;
      double price = atof(p["price"] | "0");
      if (price > 0 && price < 600) {
        fp.cents[b][t] = (uint16_t)(price * 100.0 + 0.5);
        any = true;
      }
    }
  }
  if (!any) return;
  g_stFuel = fp;
  appstate::with(applyFuel);
  log_i("netdata: fuel updated");
}

// ---- 假期 (1823 iCal) — next public holiday → Holiday widget ---------------
int64_t daysFromCivil(int y, unsigned m, unsigned d) {  // Hinnant
  y -= m <= 2;
  int64_t era = (y >= 0 ? y : y - 399) / 400;
  unsigned yoe = (unsigned)(y - era * 400);
  unsigned doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1;
  unsigned doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
  return era * 146097 + (int)doe - 719468;
}
// Map official 1823 TC names to ≤5-CJK short names (mirror of iOS shortName).
void shortHoliday(const char* off, char* out, size_t cap) {
  struct M { const char* full; const char* sh; };
  static const M map[] = {
      {"耶穌受難節", "受難節"}, {"耶穌受難節翌日", "受難節翌日"},
      {"復活節星期一", "復活節"}, {"香港特別行政區成立紀念日", "回歸日"},
      {"聖誕節後第一個周日", "拆禮物日"}, {"國慶日翌日", "國慶翌日"},
  };
  for (auto& m : map)
    if (!strcmp(off, m.full)) { strncpy(out, m.sh, cap - 1); out[cap - 1] = '\0'; return; }
  // else first 5 UTF-8 code points (CJK = 3 bytes → ≤15 bytes)
  size_t i = 0, chars = 0;
  while (off[i] && chars < 5 && i < cap - 1) {
    unsigned char c = off[i];
    int n = (c < 0x80) ? 1 : (c < 0xE0) ? 2 : (c < 0xF0) ? 3 : 4;
    for (int k = 0; k < n && off[i]; k++) out[i] = off[i], i++;
    chars++;
  }
  out[i] = '\0';
}
void fetchHoliday() {
  if (hkclock::syncState() == hkclock::Sync::NEVER) return;  // need the date
  JsonDocument doc(&g_jsonAlloc);
  if (!fetchDoc(kHolidayUrl, doc)) return;
  int64_t today = (int64_t)hkclock::now().days;
  int64_t bestDays = INT64_MAX;
  int bestMon = 0, bestDay = 0;
  char bestName[24] = {0};
  for (JsonObject ev : doc["vcalendar"][0]["vevent"].as<JsonArray>()) {
    const char* ds = ev["dtstart"][0] | "";
    if (strlen(ds) != 8) continue;
    int y = (ds[0] - '0') * 1000 + (ds[1] - '0') * 100 + (ds[2] - '0') * 10 + (ds[3] - '0');
    int mo = (ds[4] - '0') * 10 + (ds[5] - '0');
    int d = (ds[6] - '0') * 10 + (ds[7] - '0');
    int64_t hd = daysFromCivil(y, mo, d);
    if (hd >= today && hd < bestDays) {
      bestDays = hd;
      bestMon = mo;
      bestDay = d;
      shortHoliday(ev["summary"] | "", bestName, sizeof(bestName));
    }
  }
  if (bestDays == INT64_MAX) return;
  int64_t until = bestDays - today;
  uint8_t nameLen = (uint8_t)strlen(bestName);
  uint8_t payload[4 + 24];
  payload[0] = (uint8_t)(until > 254 ? 254 : until);
  payload[1] = (uint8_t)bestMon;
  payload[2] = (uint8_t)bestDay;
  payload[3] = nameLen;
  memcpy(payload + 4, bestName, nameLen);
  pushWidget(proto::kCardHoliday, 0, payload, 4 + nameLen);
  log_i("netdata: holiday +%lld %d/%d %s", until, bestMon, bestDay, bestName);
}

// ---- param cards (階段 B.2): the phone pushed a card's fetch params, so the
// board can pull its data itself in home mode --------------------------------

int splitParams(char* s, char* out[], int max) {  // comma-split in place
  int n = 0;
  out[n++] = s;
  for (char* p = s; *p && n < max; p++)
    if (*p == ',') { *p = '\0'; out[n++] = p + 1; }
  return n;
}

// ISO-ish "yyyy-mm-dd?hh:mm:ss…" → minutes from now (both HK local).
int isoToMinutes(const char* t, int64_t nowDays, uint32_t nowSec) {
  if (strlen(t) < 19) return -9999;
  auto num = [](const char* p, int n) { int v = 0; for (int i = 0; i < n; i++) v = v * 10 + (p[i] - '0'); return v; };
  int64_t etaTot = daysFromCivil(num(t, 4), num(t + 5, 2), num(t + 8, 2)) * 86400 +
                   num(t + 11, 2) * 3600 + num(t + 14, 2) * 60 + num(t + 17, 2);
  return (int)((etaTot - ((int64_t)nowDays * 86400 + nowSec) + 30) / 60);
}
uint8_t etaMin(int m) { return m <= 0 ? proto::kEtaArriving : (uint8_t)(m > 250 ? 250 : m); }

uint8_t mtrLineIndex(const char* code) {  // mirror iOS DashProtocol.mtrLineIndex
  const char* order[] = {"TWL", "KTL", "ISL", "TKL", "TCL", "TML", "EAL", "SIL", "AEL", "DRL"};
  for (uint8_t i = 0; i < 10; i++) if (!strcmp(code, order[i])) return i;
  return 0;
}

// params: "kmb,route,stop,dir,st" | "ctb,route,stop,dir" | "mtr,line,sta,dir"
void fetchTransit(uint8_t inst, char* params) {
  char* f[6];
  int n = splitParams(params, f, 6);
  if (n < 4) return;
  char url[160];
  bool isMtr = !strcmp(f[0], "mtr");
  if (!strcmp(f[0], "kmb") && n >= 5)
    snprintf(url, sizeof(url), "https://data.etabus.gov.hk/v1/transport/kmb/eta/%s/%s/%s", f[2], f[1], f[4]);
  else if (!strcmp(f[0], "ctb"))
    snprintf(url, sizeof(url), "https://rt.data.gov.hk/v2/transport/citybus/eta/CTB/%s/%s", f[2], f[1]);
  else if (isMtr)
    snprintf(url, sizeof(url), "https://rt.data.gov.hk/v1/transport/mtr/getSchedule.php?line=%s&sta=%s", f[1], f[2]);
  else
    return;

  JsonDocument doc(&g_jsonAlloc);
  if (!fetchDoc(url, doc)) return;
  int64_t nowDays = hkclock::now().days;
  uint32_t nowSec = hkclock::now().secOfDay;
  uint8_t mins[3] = {proto::kEtaNA, proto::kEtaNA, proto::kEtaNA};
  uint8_t flags = 0;
  int i = 0;
  if (isMtr) {
    char key[24];
    snprintf(key, sizeof(key), "%s-%s", f[1], f[2]);
    for (JsonObject t : doc["data"][key][f[3]].as<JsonArray>()) {
      if (i >= 3) break;
      char iso[24];
      strncpy(iso, t["time"] | "", 23);
      iso[23] = '\0';
      if (strlen(iso) > 10) iso[10] = 'T';
      mins[i++] = etaMin(isoToMinutes(iso, nowDays, nowSec));
    }
    flags = mtrLineIndex(f[1]) << 4;  // line colour for the MTR skin
  } else {
    bool sched = false;
    for (JsonObject row : doc["data"].as<JsonArray>()) {
      if (strcmp(row["dir"] | "", f[3])) continue;
      if (i >= 3) break;
      const char* eta = row["eta"].as<const char*>();
      if (!eta) { sched = true; continue; }
      mins[i++] = etaMin(isoToMinutes(eta, nowDays, nowSec));
    }
    if (i == 0 && sched) flags |= 0x01;
  }
  uint8_t payload[4] = {mins[0], mins[1], mins[2], flags};
  pushWidget(proto::kCardTransit, inst, payload, 4);
  log_i("netdata: transit inst%u %u,%u,%u", inst, mins[0], mins[1], mins[2]);
}

// ---- 潮汐 (HHOT hourly heights → next high/low extrema) --------------------
void civilFromDays(int64_t z, int& y, int& m, int& d) {  // inverse of daysFromCivil
  z += 719468;
  int64_t era = (z >= 0 ? z : z - 146096) / 146097;
  uint64_t doe = z - era * 146097;
  uint64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
  int64_t yy = (int64_t)yoe + era * 400;
  uint64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
  uint64_t mp = (5 * doy + 2) / 153;
  d = (int)(doy - (153 * mp + 2) / 5 + 1);
  m = (int)(mp < 10 ? mp + 3 : mp - 9);
  y = (int)(yy + (m <= 2));
}
// HHOT {"fields":["MM","DD","01".."24"],"data":[["07","01",h1..h24],..]} →
// 24 hourly heights (metres) for `day`; returns false if that row is missing.
bool hourlyHeights(JsonDocument& doc, int day, float* out) {
  char dd[3];
  snprintf(dd, sizeof(dd), "%02d", day);
  for (JsonArray row : doc["data"].as<JsonArray>()) {
    if (row.size() < 26 || strcmp(row[1].as<const char*>() ? row[1].as<const char*>() : "", dd))
      continue;
    for (int i = 0; i < 24; i++) {
      const char* s = row[i + 2].as<const char*>();
      out[i] = s ? atof(s) : (float)(row[i + 2] | 0.0f);
    }
    return true;
  }
  return false;
}
void fetchTide(uint8_t inst, const char* station) {
  if (!station[0] || hkclock::syncState() == hkclock::Sync::NEVER) return;
  int64_t days = hkclock::now().days;
  int y, mo, d;
  civilFromDays(days, y, mo, d);
  char url[220];
  snprintf(url, sizeof(url), kTideUrlFmt, station, y, mo);
  JsonDocument doc(&g_jsonAlloc);
  if (!fetchDoc(url, doc)) return;
  float hours[48];
  if (!hourlyHeights(doc, d, hours)) return;  // today → 0..23
  int ty, tm, td2;
  civilFromDays(days + 1, ty, tm, td2);
  bool haveTom = false;
  if (tm != mo) {
    char url2[220];
    snprintf(url2, sizeof(url2), kTideUrlFmt, station, ty, tm);
    JsonDocument doc2(&g_jsonAlloc);
    if (fetchDoc(url2, doc2)) haveTom = hourlyHeights(doc2, td2, hours + 24);
  } else {
    haveTom = hourlyHeights(doc, td2, hours + 24);
  }
  int total = haveTom ? 48 : 24;
  uint32_t nowMin = hkclock::now().secOfDay / 60;
  uint8_t payload[8];
  int ev = 0;
  for (int i = 1; i < total - 1 && ev < 2; i++) {
    bool high = hours[i] >= hours[i - 1] && hours[i] > hours[i + 1];
    bool low = hours[i] <= hours[i - 1] && hours[i] < hours[i + 1];
    if (!high && !low) continue;
    int mod = (i + 1) * 60;  // col "01" = 01:00; ≥1440 = tomorrow
    if (mod <= (int)nowMin) continue;
    payload[ev * 4 + 0] = high ? 0 : 1;
    payload[ev * 4 + 1] = mod & 0xFF;
    payload[ev * 4 + 2] = (mod >> 8) & 0xFF;
    payload[ev * 4 + 3] = (uint8_t)(hours[i] * 10.0f + 0.5f);
    ev++;
  }
  if (ev == 0) return;
  pushWidget(proto::kCardTide, inst, payload, ev * 4);
  log_i("netdata: tide inst%u %d events", inst, ev);
}

// Snapshot the (type,inst,params) of every card that carries fetch params.
struct PCard { uint8_t type, inst; char params[proto::kCardParamMax + 1]; };
PCard g_pc[proto::kMaxWidgetInstances];
int g_pcN = 0;
void collectPC(AppState& s) {
  g_pcN = 0;
  for (const WidgetEntry& e : s.widgets) {
    if (e.type != proto::kCardNone && e.params[0]) {
      g_pc[g_pcN].type = e.type;
      g_pc[g_pcN].inst = e.inst;
      strncpy(g_pc[g_pcN].params, e.params, proto::kCardParamMax);
      g_pc[g_pcN].params[proto::kCardParamMax] = '\0';
      g_pcN++;
    }
  }
}
void fetchParamCards() {
  appstate::with(collectPC);  // copy under lock, then fetch outside it
  for (int i = 0; i < g_pcN; i++) {
    if (g_pc[i].type == proto::kCardTransit) fetchTransit(g_pc[i].inst, g_pc[i].params);
    else if (g_pc[i].type == proto::kCardTide) fetchTide(g_pc[i].inst, g_pc[i].params);
    // hospital / carpark dispatch here later (same pattern).
  }
}

void fetchAll() {
  fetchWeather();
  fetchAqhi();
  fetchHsi();
  fetchFuel();
  fetchHoliday();
  fetchParamCards();  // transit (bus/MTR) — needs phone-pushed params
}

void task(void*) {
  String ssid, pass;
  if (!wifiCreds(ssid, pass)) {
    log_w("netdata: no WiFi creds, home mode idle");
    g_task = nullptr;
    vTaskDelete(nullptr);
    return;
  }
  WiFi.mode(WIFI_STA);
  WiFi.setAutoReconnect(true);
  WiFi.begin(ssid.c_str(), pass.c_str());

  for (;;) {
    if (WiFi.status() != WL_CONNECTED) {
      uint32_t start = millis();
      while (WiFi.status() != WL_CONNECTED && millis() - start < kJoinTimeoutMs) {
        vTaskDelay(pdMS_TO_TICKS(250));
      }
    }
    if (WiFi.status() == WL_CONNECTED) {
      fetchAll();
    } else {
      log_w("netdata: WiFi not connected, retrying");
    }
    vTaskDelay(pdMS_TO_TICKS(kFetchPeriodMs));
  }
}

}  // namespace

void begin() {
  g_home = loadHome();
  if (!g_home) return;
  String s, p;
  if (!wifiCreds(s, p)) {
    log_i("netdata: home mode on but no WiFi creds yet");
    return;
  }
  if (g_task) return;
  // 16 KB stack: mbedTLS handshake is stack-hungry (+ HTTPClient + JSON parse).
  xTaskCreatePinnedToCore(task, "netdata", 16384, nullptr, 1, &g_task, 1);
  log_i("netdata: home mode started");
}

void setHomeMode(bool on) {
  saveHome(on);
  g_home = on;
  if (on) {
    begin();  // start now if creds exist
  } else if (g_task) {
    vTaskDelete(g_task);
    g_task = nullptr;
    WiFi.disconnect(true);
    WiFi.mode(WIFI_OFF);
    log_i("netdata: home mode stopped");
  }
}

bool homeMode() { return g_home; }

bool wifiConnected() { return g_home && WiFi.status() == WL_CONNECTED; }

}  // namespace netdata

#else  // !BOARD_HAS_PSRAM — CYD stays phone-only

namespace netdata {
void begin() {}
void setHomeMode(bool) {}
bool homeMode() { return false; }
bool wifiConnected() { return false; }
}  // namespace netdata

#endif
