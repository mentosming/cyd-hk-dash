// On-board 設定 overlay — 車用/家用 scenario toggle + WiFi scan/connect with an
// on-screen keyboard. Opened by the header gear icon. Home mode + autonomous
// WiFi fetch are S3/PSRAM-only; on CYD the 家用 toggle is disabled and never
// reports active.
#include "settings.h"

#include <Arduino.h>
#include <string.h>

#include "../net/net_data.h"
#include "../net/wifi_ota.h"
#include "ui_internal.h"

namespace ui {
namespace {

lv_obj_t* g_ov = nullptr;      // overlay root (nullptr = closed)
lv_obj_t* g_main = nullptr;    // scrollable main column (mode + wifi + list)
lv_obj_t* g_modeCar = nullptr;
lv_obj_t* g_modeHome = nullptr;
lv_obj_t* g_wifiState = nullptr;
lv_obj_t* g_list = nullptr;    // SSID list (nullptr until a scan lands)
lv_obj_t* g_scanBtn = nullptr;

lv_obj_t* g_pwPanel = nullptr; // password view (ssid + textarea + keyboard)
lv_obj_t* g_pwHint = nullptr;  // inline validation hint (e.g. password > 63 UTF-8 bytes)
lv_obj_t* g_ta = nullptr;
char g_pickedSsid[wifiota::kMaxSsidBytes + 1] = {0};

bool g_scanPending = false;
uint32_t g_lastStatusMs = 0;

// Every CJK character here is verified present in firmware/src/ui/fonts/font_cjk_16.c.
const char* stateText(uint8_t st) {
  switch (st) {
    case wifiota::kUnconfigured: return "未設定";
    case wifiota::kStored:       return "已儲存";
    case wifiota::kJoining:      return "連接中...";
    case wifiota::kJoined:       return "已連接";
    case wifiota::kAuthFail:     return "密碼錯誤";
    case wifiota::kApNotFound:   return "搵唔到網絡";
    case wifiota::kIpFail:       return "IP 失敗";
    case wifiota::kNtpDone:      return "對時完成";
    case wifiota::kRebootForOta: return "重啟更新中";
    case wifiota::kOtaOk:        return "更新完成";
    case wifiota::kOtaFail:      return "更新失敗";
    case wifiota::kHeapLow:      return "記憶體不足";
    default:                     return "--";
  }
}

lv_obj_t* makeButton(lv_obj_t* parent, const char* text, lv_event_cb_t cb, void* user) {
  lv_obj_t* b = lv_button_create(parent);
  lv_obj_set_height(b, 40);
  lv_obj_set_style_bg_color(b, C(COL_CARD), 0);
  lv_obj_set_style_radius(b, 8, 0);
  lv_obj_t* l = lv_label_create(b);
  lv_obj_set_style_text_font(l, &font_cjk_16, 0);
  lv_label_set_text(l, text);
  lv_obj_center(l);
  if (cb) lv_obj_add_event_cb(b, cb, LV_EVENT_CLICKED, user);
  return b;
}

void refreshMode() {
  const bool homeSupported = netdata::homeModeSupported();
  const bool home = homeSupported && netdata::homeMode();
  if (g_modeCar) lv_obj_set_style_bg_color(g_modeCar, C(home ? COL_CARD : COL_ETOLL), 0);
  if (g_modeHome) {
    lv_obj_set_style_bg_color(g_modeHome, C(home ? COL_ETOLL : COL_CARD), 0);
    if (!homeSupported) {
      lv_obj_add_state(g_modeHome, LV_STATE_DISABLED);
      lv_obj_set_style_opa(g_modeHome, LV_OPA_50, 0);
    }
  }
}

void refreshWifiState() {
  if (!g_wifiState) return;
  uint8_t s[12];
  wifiota::fillStatus(s);
  const bool creds = (s[11] & 0x01) != 0;
  const bool showNoCreds = !creds && s[1] != wifiota::kUnconfigured;
  lv_label_set_text_fmt(g_wifiState, "WiFi: %s%s", stateText(s[1]),
                        showNoCreds ? " (未設定)" : "");
}

// ---- password view -------------------------------------------------------

void closePassword() {
  if (g_pwPanel) {
    lv_obj_delete(g_pwPanel);
    g_pwPanel = nullptr;
    g_pwHint = nullptr;
    g_ta = nullptr;
  }
  if (g_main) lv_obj_remove_flag(g_main, LV_OBJ_FLAG_HIDDEN);
}

void onKbReady(lv_event_t* e) {
  lv_event_code_t code = lv_event_get_code(e);
  if (code == LV_EVENT_CANCEL) {
    closePassword();
    return;
  }
  if (code != LV_EVENT_READY) return;

  const char* pass = g_ta ? lv_textarea_get_text(g_ta) : "";
  uint8_t buf[wifiota::kWifiConfigMaxBytes];
  size_t payloadLen = 0;
  // Validate exact UTF-8 byte counts (<=32B SSID, <=63B password) and buffer
  // capacity BEFORE any copy — never overflow or silently truncate passwords.
  if (!wifiota::buildWifiConfigPayload(/*action=*/1, g_pickedSsid, pass, buf, sizeof(buf),
                                       payloadLen, /*requireSsid=*/true)) {
    if (g_pwHint) {
      lv_label_set_text(g_pwHint, "密碼太長");
      lv_obj_set_style_text_color(g_pwHint, C(COL_RED), 0);
    }
    return;
  }
  wifiota::handleConfig(buf, payloadLen);
  closePassword();
  refreshWifiState();
}

void openPassword(const char* ssid) {
  wifiota::utf8SafeCopy(g_pickedSsid, sizeof(g_pickedSsid), ssid);
  if (!g_pickedSsid[0]) return;
  if (g_main) lv_obj_add_flag(g_main, LV_OBJ_FLAG_HIDDEN);

  g_pwPanel = lv_obj_create(g_ov);
  lv_obj_set_size(g_pwPanel, SCR_W, SCR_H);
  lv_obj_set_pos(g_pwPanel, 0, 0);
  lv_obj_set_style_bg_color(g_pwPanel, C(COL_BG), 0);
  lv_obj_set_style_border_width(g_pwPanel, 0, 0);
  lv_obj_set_style_pad_all(g_pwPanel, 0, 0);
  lv_obj_remove_flag(g_pwPanel, LV_OBJ_FLAG_SCROLLABLE);

  lv_obj_t* name = makeLabel(g_pwPanel, &font_cjk_16, COL_TEXT, g_pickedSsid);
  lv_obj_set_pos(name, 10, 6);

  g_pwHint = makeLabel(g_pwPanel, &font_cjk_16, COL_TEXT_DIM, "");
  lv_obj_align(g_pwHint, LV_ALIGN_TOP_RIGHT, -10, 6);

  g_ta = lv_textarea_create(g_pwPanel);
  lv_textarea_set_one_line(g_ta, true);
  lv_textarea_set_password_mode(g_ta, true);
  lv_textarea_set_max_length(g_ta, wifiota::kMaxPassBytes);
  lv_textarea_set_placeholder_text(g_ta, "WiFi 密碼");
  lv_obj_set_width(g_ta, SCR_W - 20);
  lv_obj_set_pos(g_ta, 10, 30);

  lv_obj_t* kb = lv_keyboard_create(g_pwPanel);
  lv_keyboard_set_textarea(kb, g_ta);
  lv_keyboard_set_mode(kb, LV_KEYBOARD_MODE_TEXT_LOWER);
  lv_obj_set_size(kb, SCR_W, SCR_H * 6 / 10);
  lv_obj_align(kb, LV_ALIGN_BOTTOM_MID, 0, 0);
  // The keyboard's ✓ fires READY (connect); its ✗ fires CANCEL (back).
  lv_obj_add_event_cb(kb, onKbReady, LV_EVENT_READY, nullptr);
  lv_obj_add_event_cb(kb, onKbReady, LV_EVENT_CANCEL, nullptr);
}

// ---- scan / list ---------------------------------------------------------

void onSsidTap(lv_event_t* e) {
  lv_obj_t* btn = (lv_obj_t*)lv_event_get_target(e);
  const char* txt = lv_list_get_button_text(g_list, btn);
  if (txt) openPassword(txt);
}

void rebuildList(const uint8_t* buf, size_t len) {
  if (g_list) {
    lv_obj_delete(g_list);
    g_list = nullptr;
  }
  if (len < 3 || buf[1] != 1) return;      // not ready
  uint8_t n = buf[2];
  g_list = lv_list_create(g_main);
  lv_obj_set_width(g_list, lv_pct(100));
  lv_obj_set_height(g_list, SCR_H / 2);
  size_t off = 3;
  for (uint8_t i = 0; i < n && off < len; i++) {
    uint8_t sl = buf[off++];
    if (off + sl > len) break;
    char ssid[wifiota::kMaxSsidBytes + 1];
    wifiota::utf8SafeCopy(ssid, sizeof(ssid), reinterpret_cast<const char*>(buf + off), sl);
    off += sl;
    if (ssid[0]) {
      lv_obj_t* b = lv_list_add_button(g_list, LV_SYMBOL_WIFI, ssid);
      lv_obj_set_style_text_font(b, &font_cjk_16, 0);
      lv_obj_add_event_cb(b, onSsidTap, LV_EVENT_CLICKED, nullptr);
    }
  }
}

void onScanTap(lv_event_t*) {
  if (!wifiota::startScan()) {
    g_scanPending = false;
    refreshWifiState();
    return;
  }
  g_scanPending = true;
  if (g_scanBtn) {
    lv_obj_t* l = lv_obj_get_child(g_scanBtn, 0);
    if (l) lv_label_set_text(l, "掃描中...");
  }
}

// ---- mode / close --------------------------------------------------------

void onCar(lv_event_t*) {
  wifiota::setHomeMode(false);
  refreshMode();
  refreshWifiState();
}

void onHome(lv_event_t*) {
  if (!netdata::homeModeSupported()) {
    refreshMode();
    refreshWifiState();
    return;
  }
  wifiota::setHomeMode(true);
  refreshMode();
  refreshWifiState();
}

void onClose(lv_event_t*) { settingsToggle(); }

void build() {
  g_ov = lv_obj_create(lv_layer_top());
  lv_obj_set_size(g_ov, SCR_W, SCR_H);
  lv_obj_set_pos(g_ov, 0, 0);
  lv_obj_set_style_bg_color(g_ov, C(COL_BG), 0);
  lv_obj_set_style_bg_opa(g_ov, LV_OPA_COVER, 0);
  lv_obj_set_style_border_width(g_ov, 0, 0);
  lv_obj_set_style_pad_all(g_ov, 0, 0);
  lv_obj_remove_flag(g_ov, LV_OBJ_FLAG_SCROLLABLE);

  lv_obj_t* title = makeLabel(g_ov, &font_cjk_20, COL_TEXT, "設定");
  lv_obj_set_pos(title, 12, 8);
  lv_obj_t* close = makeButton(g_ov, LV_SYMBOL_CLOSE, onClose, nullptr);
  lv_obj_set_size(close, 40, 34);
  lv_obj_align(close, LV_ALIGN_TOP_RIGHT, -8, 6);

  g_main = lv_obj_create(g_ov);
  lv_obj_set_size(g_main, SCR_W, SCR_H - 44);
  lv_obj_set_pos(g_main, 0, 44);
  lv_obj_set_style_bg_opa(g_main, LV_OPA_TRANSP, 0);
  lv_obj_set_style_border_width(g_main, 0, 0);
  lv_obj_set_style_pad_all(g_main, 10, 0);
  lv_obj_set_flex_flow(g_main, LV_FLEX_FLOW_COLUMN);
  lv_obj_set_style_pad_row(g_main, 8, 0);

  lv_obj_t* modeLbl = makeLabel(g_main, &font_cjk_16, COL_TEXT_DIM, "使用場景");
  (void)modeLbl;
  lv_obj_t* modeRow = lv_obj_create(g_main);
  lv_obj_set_size(modeRow, lv_pct(100), 46);
  lv_obj_set_style_bg_opa(modeRow, LV_OPA_TRANSP, 0);
  lv_obj_set_style_border_width(modeRow, 0, 0);
  lv_obj_set_style_pad_all(modeRow, 0, 0);
  lv_obj_set_flex_flow(modeRow, LV_FLEX_FLOW_ROW);
  lv_obj_set_style_pad_column(modeRow, 8, 0);
  g_modeCar = makeButton(modeRow, "車用 · 電話", onCar, nullptr);
  lv_obj_set_flex_grow(g_modeCar, 1);
  const char* homeLabel = netdata::homeModeSupported() ? "家用 · WiFi" : "家用 (S3)";
  g_modeHome = makeButton(modeRow, homeLabel, netdata::homeModeSupported() ? onHome : nullptr,
                          nullptr);
  lv_obj_set_flex_grow(g_modeHome, 1);

  g_wifiState = makeLabel(g_main, &font_cjk_16, COL_TEXT_DIM, "WiFi: --");
  g_scanBtn = makeButton(g_main, "掃描 WiFi", onScanTap, nullptr);
  lv_obj_set_width(g_scanBtn, lv_pct(100));

  refreshMode();
  refreshWifiState();
}

}  // namespace

void settingsToggle() {
  if (g_ov) {
    closePassword();
    lv_obj_delete(g_ov);
    g_ov = nullptr;
    g_main = g_list = g_scanBtn = g_wifiState = g_modeCar = g_modeHome = nullptr;
    g_scanPending = false;
  } else {
    build();
  }
}

bool settingsOpen() { return g_ov != nullptr; }

void settingsTick() {
  if (!g_ov) return;
  uint32_t now = millis();
  if (now - g_lastStatusMs < 500) return;
  g_lastStatusMs = now;

  if (g_scanPending) {
    uint8_t buf[512];
    size_t len = wifiota::fillScan(buf, sizeof(buf));
    if (len >= 2 && buf[1] == 1) {   // results ready
      g_scanPending = false;
      if (g_scanBtn) {
        lv_obj_t* l = lv_obj_get_child(g_scanBtn, 0);
        if (l) lv_label_set_text(l, "重新掃描");
      }
      rebuildList(buf, len);
    }
  }
  if (!g_pwPanel) refreshWifiState();
}

}  // namespace ui
