// CYD-DASH — HK tunnel journey times / tolls / parking meters / fuel prices
// Board: ESP32-2432S028R ("Cheap Yellow Display")
#include <Arduino.h>
#include <esp32_smartdisplay.h>


#include "../include/app_config.h"
#include "ble/gatt_server.h"
#include "model/app_state.h"
#include "model/auth_token.h"
#include "model/data_cache.h"
#include "model/hk_clock.h"
#include "net/net_data.h"
#include "net/wifi_ota.h"
#include "ui/calibrate.h"
#include "ui/ui.h"

// The full-screen skin renderers (native LVGL, deep create/update call chains)
// plus BLE ticking on the Arduino loop task overflow the 8 KB default stack —
// the canary fires as a "loopTask" panic → boot-loop. 16 KB gives headroom.
SET_LOOP_TASK_STACK_SIZE(16 * 1024);

static uint32_t g_lastUiTickMs = 0;
static float g_backlight = -1.0f;
static float g_ldrEMA = -1.0f;

static void clearMetersPending(AppState& s) {
  s.metersPending = false;
  s.metersDirty = true;
}

static void updateBacklight() {
  // Clock says night?
  bool night = false;
  if (hkclock::syncState() != hkclock::Sync::NEVER) {
    hkclock::Local t = hkclock::now();
    uint32_t minOfDay = t.secOfDay / 60;
    night = minOfDay >= NIGHT_START_MIN || minOfDay < NIGHT_END_MIN;
  }
  // LDR says dark? (tunnel / covered car park during the day)
  bool dark = false;
#ifdef BOARD_HAS_CDS
  uint16_t raw = analogRead(CDS);
  g_ldrEMA = g_ldrEMA < 0 ? raw : g_ldrEMA * 0.9f + raw * 0.1f;
  dark = g_ldrEMA > LDR_DARK_RAW;
#endif
  // Any recent touch brings the panel back to full brightness for a while
  float target = ((!night && !dark) || lv_display_get_inactive_time(NULL) < TOUCH_WAKE_MS)
                     ? DAY_BACKLIGHT
                     : NIGHT_BACKLIGHT;
  if (target != g_backlight) {
    g_backlight = target;
    smartdisplay_lcd_set_backlight(target);
  }
}

void setup() {
  Serial.begin(115200);
  log_i("CYD-DASH fw %d.%d proto %d", FW_MAJOR, FW_MINOR, PROTOCOL_VERSION);

  appstate::begin();
  hkclock::begin();
  authtoken::begin();

  smartdisplay_init();
  // esp32_smartdisplay does NOT install an LVGL tick source, so without this
  // LVGL's timers never advance: the screen freezes on the first frame and
  // the touch indev is never read. Drive the LVGL tick from millis().
  lv_tick_set_cb([]() -> uint32_t { return millis(); });
  calibrate::loadFromNVS();
  // Apply the stored screen orientation (phone-settable, portrait ⇄ landscape).
  // Maps to the board's LVGL rotation: CYD panel is native portrait (defaults to
  // 270° for landscape), RGB-panel boards are native landscape. Runs before
  // ui::init() so the chrome + pages build at the right dimensions.
  ui::applyStoredOrientation();
  smartdisplay_lcd_set_backlight(DAY_BACKLIGHT);

  // OTA pending? This takes over the whole boot (net-mode, BLE never starts)
  // and only returns when there is nothing pending.
  wifiota::begin();

  datacache::begin();  // restore cached data + screen layout BEFORE the UI
  ui::init();          // builds pages straight from the persisted layout
  ble::begin();
  // 家用 mode (S3): keep WiFi up and fetch HK open-data ourselves, alongside
  // BLE. No-op unless home mode is on + WiFi creds exist + the board has PSRAM.
  netdata::begin();

#if !defined(ESP32_2432S028R)
  // JC4827W543C: the factory GT911 config reports coordinates in a small
  // non-native space. Four-corner probe on real hardware gave raw ranges
  // X 26..207, Y 4..121 for the 480x272 panel — linear map + clamp.
  if (lv_indev_t* ind = lv_indev_get_next(NULL)) {
    static lv_indev_read_cb_t s_origRead = lv_indev_get_read_cb(ind);
    lv_indev_set_read_cb(ind, [](lv_indev_t* i, lv_indev_data_t* d) {
      s_origRead(i, d);
      int32_t x = ((int32_t)d->point.x - 26) * 480 / 181;
      int32_t y = ((int32_t)d->point.y - 4) * 272 / 117;
      d->point.x = x < 0 ? 0 : (x >= DISPLAY_WIDTH ? DISPLAY_WIDTH - 1 : x);
      d->point.y = y < 0 ? 0 : (y >= DISPLAY_HEIGHT ? DISPLAY_HEIGHT - 1 : y);
    });
  }
#endif
  log_i("Pair URL: %s", authtoken::pairUrl().c_str());  // also shown as on-screen QR
  log_i("Setup complete, free heap %u", (unsigned)ESP.getFreeHeap());
}

#ifdef DASH_SCREENSHOT
// Serial screenshot: on receiving 's' over the port, snapshot the active screen
// into a PSRAM RGB565 buffer and stream it out base64 between framing markers.
// tools/esp_screenshot.py reassembles the PNG. Debug aid so the ESP screen can
// be captured directly instead of relying on phone photos.
#include "esp_heap_caps.h"
static void maybeScreenshot() {
  if (Serial.read() != 's') return;
  lv_display_t* disp = lv_display_get_default();
  int w = lv_display_get_horizontal_resolution(disp);
  int h = lv_display_get_vertical_resolution(disp);
  size_t bytes = (size_t)w * h * 2;
  uint8_t* buf = (uint8_t*)heap_caps_malloc(bytes, MALLOC_CAP_SPIRAM);
  if (!buf) {
    Serial.println("SHOT_ERR nomem");
    return;
  }
  lv_draw_buf_t dbuf;
  lv_draw_buf_init(&dbuf, w, h, LV_COLOR_FORMAT_RGB565, w * 2, buf, bytes);
  if (lv_snapshot_take_to_draw_buf(lv_screen_active(), LV_COLOR_FORMAT_RGB565, &dbuf) != LV_RESULT_OK) {
    Serial.println("SHOT_ERR snapshot");
    heap_caps_free(buf);
    return;
  }
  static const char B64[] =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  Serial.printf("SHOT_BEGIN %d %d 565\n", w, h);
  for (size_t i = 0; i < bytes; i += 3) {
    uint32_t n = (uint32_t)buf[i] << 16;
    if (i + 1 < bytes) n |= (uint32_t)buf[i + 1] << 8;
    if (i + 2 < bytes) n |= buf[i + 2];
    char out[4] = {B64[(n >> 18) & 63], B64[(n >> 12) & 63],
                   (i + 1 < bytes) ? B64[(n >> 6) & 63] : '=',
                   (i + 2 < bytes) ? B64[n & 63] : '='};
    Serial.write(out, 4);
  }
  Serial.print("\nSHOT_END\n");
  heap_caps_free(buf);
}
#endif

void loop() {
#ifdef DASH_SCREENSHOT
  if (Serial.available()) maybeScreenshot();
#endif
  lv_timer_handler();
  ble::tick();
  wifiota::tick();  // delayed reboot into net-mode after an OTA request

  uint32_t now = millis();
  if (now - g_lastUiTickMs >= 400) {
    g_lastUiTickMs = now;

    AppState s = appstate::snapshot();
    // 掃一掃 timed out without a Meters write — re-enable the button
    if (s.metersPending && now - s.metersRequestMs > METERS_TIMEOUT_MS) {
      appstate::with(clearMetersPending);
      s.metersPending = false;
    }
    if (!calibrate::isActive()) ui::tick(s);

    updateBacklight();
    hkclock::persistIfDue();
    datacache::saveIfDue();

    static uint32_t lastHwMs = 0;
    if (now - lastHwMs >= 5000) {
      lastHwMs = now;
      log_i("loopTask stack free (min): %u bytes",
            (unsigned)(uxTaskGetStackHighWaterMark(nullptr)));
    }
  }
  delay(5);
}
