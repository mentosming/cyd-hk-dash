#include "ui.h"

#include <Preferences.h>
#include <esp32_smartdisplay.h>

#include "../../include/app_config.h"
#include "../ble/gatt_server.h"
#include "../model/hk_clock.h"
#include "../net/net_data.h"
#include "calibrate.h"
#include "pair_qr.h"
#include "settings.h"
#include "ui_internal.h"

namespace ui {

// Live screen dimensions (declared extern in ui_internal.h). Seeded to the
// panel's landscape size; setOrientation()/applyStoredOrientation() overwrite
// them from the real display resolution once a rotation is applied.
#if defined(DISPLAY_WIDTH) && defined(DISPLAY_HEIGHT)
int SCR_W = DISPLAY_WIDTH > DISPLAY_HEIGHT ? DISPLAY_WIDTH : DISPLAY_HEIGHT;
int SCR_H = DISPLAY_WIDTH > DISPLAY_HEIGHT ? DISPLAY_HEIGHT : DISPLAY_WIDTH;
#else
int SCR_W = 320, SCR_H = 240;
#endif
int PAGE_H = SCR_H - HDR_H - FTR_H;

namespace {

// ---- Dynamic page engine (protocol v3) -------------------------------------
// Pages and their cards are built at runtime from the ScreenConfig pushed by
// the phone (NVS-persisted), falling back to defaultScreenConfig(). Rebuilds
// happen ONLY in the main/LVGL task (ui::tick), never in a BLE callback.
struct CardInst {
  const CardDef* def;
  uint8_t inst;
  void* ctx;
};

struct PageInst {
  lv_obj_t* obj = nullptr;
  const char* title = "";
  uint8_t nCards = 0;
  bool fullscreen = false;  // skin page: hide header + tab bar, use whole screen
  CardInst cards[proto::kCardsPerPage];
};

lv_obj_t* g_scr = nullptr;
lv_obj_t* g_hdr = nullptr;  // header container (clock/title/BT dot)
lv_obj_t* g_ftr = nullptr;  // footer container; tab buttons are its children
PageInst g_pages[proto::kMaxPages];
uint8_t g_pageCount = 0;
lv_obj_t* g_tabs[proto::kMaxPages];
lv_obj_t* g_tabLabels[proto::kMaxPages];
lv_obj_t* g_lblTitle;
lv_obj_t* g_lblClock;
lv_obj_t* g_btDot;
lv_obj_t* g_wifiIcon;  // header WiFi symbol — teal while home-mode WiFi is up
lv_obj_t* g_lblUpdated;
int g_page = 0;

// On a full-screen skin page the tab bar is normally hidden. Tapping the screen
// reveals it for a few seconds so you can still navigate, then it auto-hides.
constexpr uint32_t TAB_REVEAL_MS = 4000;
uint32_t g_tabRevealUntil = 0;  // 0 = not revealing; else millis() deadline

// ---- Orientation ----------------------------------------------------------
uint8_t g_orient = ORIENT_LANDSCAPE;

// Map the abstract orientation to the board-specific LVGL rotation. The CYD
// panel is native portrait (240×320 → needs 270° for landscape); RGB-panel
// boards (JC4827W543C etc.) are native landscape.
lv_display_rotation_t rotationFor(uint8_t o) {
#if defined(ESP32_2432S028R)
  switch (o) {
    case ORIENT_PORTRAIT: return LV_DISPLAY_ROTATION_0;
    case ORIENT_LANDSCAPE_FLIP: return LV_DISPLAY_ROTATION_90;
    case ORIENT_PORTRAIT_FLIP: return LV_DISPLAY_ROTATION_180;
    default: return LV_DISPLAY_ROTATION_270;  // ORIENT_LANDSCAPE
  }
#else
  switch (o) {
    case ORIENT_PORTRAIT: return LV_DISPLAY_ROTATION_90;
    case ORIENT_LANDSCAPE_FLIP: return LV_DISPLAY_ROTATION_180;
    case ORIENT_PORTRAIT_FLIP: return LV_DISPLAY_ROTATION_270;
    default: return LV_DISPLAY_ROTATION_0;  // ORIENT_LANDSCAPE
  }
#endif
}

void updateDims() {
  lv_display_t* d = lv_display_get_default();
  SCR_W = lv_display_get_horizontal_resolution(d);
  SCR_H = lv_display_get_vertical_resolution(d);
  PAGE_H = SCR_H - HDR_H - FTR_H;
}

uint8_t loadStoredOrient() {
  Preferences p;
  p.begin("disp", true);
  uint8_t o = p.getUChar("orient", ORIENT_LANDSCAPE);
  p.end();
  return o > ORIENT_PORTRAIT_FLIP ? ORIENT_LANDSCAPE : o;
}

void persistOrient(uint8_t o) {
  Preferences p;
  p.begin("disp", false);
  p.putUChar("orient", o);
  p.end();
}

void showPage(int idx) {
  if (g_pageCount == 0) return;
  g_page = ((idx % g_pageCount) + g_pageCount) % g_pageCount;
  for (int i = 0; i < g_pageCount; i++) {
    if (i == g_page)
      lv_obj_remove_flag(g_pages[i].obj, LV_OBJ_FLAG_HIDDEN);
    else
      lv_obj_add_flag(g_pages[i].obj, LV_OBJ_FLAG_HIDDEN);
    bool active = (i == g_page);
    lv_obj_set_style_bg_color(g_tabs[i], C(active ? COL_ETOLL : COL_CARD), 0);
    lv_obj_set_style_text_color(g_tabLabels[i], C(active ? 0xFFFFFF : COL_TEXT_DIM), 0);
  }
  lv_label_set_text(g_lblTitle, g_pages[g_page].title);

  // Full-screen skin page (e.g. 巴士站牌): hide the app header + tab bar and let
  // the card own the whole screen. Swipe still changes page.
  bool full = g_pages[g_page].fullscreen;
  g_tabRevealUntil = 0;  // a page change cancels any in-progress tab reveal
  if (g_hdr) {
    if (full) lv_obj_add_flag(g_hdr, LV_OBJ_FLAG_HIDDEN);
    else lv_obj_remove_flag(g_hdr, LV_OBJ_FLAG_HIDDEN);
  }
  if (g_ftr) {
    if (full) lv_obj_add_flag(g_ftr, LV_OBJ_FLAG_HIDDEN);
    else lv_obj_remove_flag(g_ftr, LV_OBJ_FLAG_HIDDEN);
  }
}

// Tap anywhere on a full-screen skin page → briefly reveal the tab bar (on top
// of the page, which otherwise covers the footer region) so navigation stays
// reachable without permanently breaking the immersive look.
void onFullscreenTap(lv_event_t*) {
  if (!g_pages[g_page].fullscreen || !g_ftr) return;
  g_tabRevealUntil = millis() + TAB_REVEAL_MS;
  lv_obj_remove_flag(g_ftr, LV_OBJ_FLAG_HIDDEN);
  lv_obj_move_foreground(g_ftr);  // page was created after g_ftr → bring it up
}

void onGesture(lv_event_t* e) {
  lv_dir_t dir = lv_indev_get_gesture_dir(lv_indev_active());
  if (dir == LV_DIR_LEFT) showPage(g_page + 1);
  else if (dir == LV_DIR_RIGHT) showPage(g_page - 1);
}

void onTitleTap(lv_event_t*) { showPage(g_page + 1); }

void onTitleLongPress(lv_event_t*) { calibrate::start(); }

// Long-press the clock: forget all BLE bonds + regenerate token (full reset)
void onClockLongPress(lv_event_t*) {
  ble::clearBonds();
}

// Tap the BT dot toggles the pairing QR overlay (manual enrol / re-scan)
void onBtDotTap(lv_event_t*) {
  appstate::with([](AppState& s) {
    s.forceQR = !s.forceQR;
    s.linkDirty = true;
  });
}

void onTabTap(lv_event_t* e) {
  intptr_t idx = (intptr_t)lv_event_get_user_data(e);
  showPage((int)idx);
}

void destroyPages() {
  for (int p = 0; p < g_pageCount; p++) {
    PageInst& pi = g_pages[p];
    for (int c = 0; c < pi.nCards; c++) pi.cards[c].def->destroy(pi.cards[c].ctx);
    if (pi.obj) lv_obj_delete(pi.obj);  // card LVGL objects die with the page
    pi = PageInst{};
  }
  if (g_ftr) lv_obj_clean(g_ftr);  // tab buttons
  g_pageCount = 0;
}

void buildPages(const proto::ScreenConfig& cfg) {
  destroyPages();
  g_pageCount = cfg.count > proto::kMaxPages ? proto::kMaxPages : cfg.count;

  for (int p = 0; p < g_pageCount; p++) {
    const proto::ScreenPage& sp = cfg.pages[p];
    PageInst& pi = g_pages[p];
    pi.title = "";
    pi.nCards = 0;

    // A large card whose def is fullscreen (巴士站牌) gets the whole screen; the
    // header/tab bar are hidden when it's shown (see showPage). A split large
    // page stacks two such skins top/bottom and is always fullscreen.
    const bool large = sp.flags & proto::kPageFlagLarge;
    const bool split = large && (sp.flags & proto::kPageFlagSplit);
    bool fullscreen = false;
    if (large) fullscreen = split ? true : cardDefFor(sp.type[0])->fullscreen;
    pi.fullscreen = fullscreen;

    pi.obj = makeBox(g_scr);
    lv_obj_set_pos(pi.obj, 0, fullscreen ? 0 : PAGE_Y);
    lv_obj_set_size(pi.obj, SCR_W, fullscreen ? SCR_H : PAGE_H);
    lv_obj_add_flag(pi.obj, LV_OBJ_FLAG_HIDDEN);
    if (fullscreen) {
      // The skin owns the whole screen (tab bar hidden). Make the page itself
      // catch taps — its labels aren't clickable, so a tap falls through to
      // here — to briefly reveal the tab bar for navigation.
      lv_obj_add_flag(pi.obj, LV_OBJ_FLAG_CLICKABLE);
      lv_obj_add_event_cb(pi.obj, onFullscreenTap, LV_EVENT_CLICKED, nullptr);
    }

    if (split) {
      // Stacked zones (1..3, top→bottom): a flexible portrait mix of skins and
      // small cards. Full-screen skins share the leftover height equally; small
      // cards take a fixed height. Each skin reads a distinct transit-instance
      // group via its instance (see boardInstanceMap on the phone), so stacked
      // bus/MTR panes show different lines.
      constexpr int kSmallZoneH = 60;
      int nSkin = 0, nSmall = 0;
      for (int k = 0; k < proto::kCardsPerPage; k++) {
        if (sp.type[k] == proto::kCardNone) continue;
        (cardDefFor(sp.type[k])->fullscreen ? nSkin : nSmall)++;
      }
      const int skinH = nSkin > 0 ? (SCR_H - nSmall * kSmallZoneH) / nSkin : 0;
      int y = 0;
      for (int k = 0; k < proto::kCardsPerPage; k++) {
        if (sp.type[k] == proto::kCardNone) continue;
        const CardDef* def = cardDefFor(sp.type[k]);
        const int zoneH = def->fullscreen ? skinH : kSmallZoneH;
        if (def->fullscreen) {
          lv_obj_t* pane = makeBox(pi.obj);
          lv_obj_set_pos(pane, 0, y);
          lv_obj_set_size(pane, SCR_W, zoneH);
          lv_obj_update_layout(pane);  // so the skin's lv_obj_get_height is valid
          pi.cards[pi.nCards++] = {def, sp.inst[k], def->create(pane, sp.inst[k])};
        } else {
          lv_obj_t* slot = makeCard(pi.obj, 6, y + 3, SCR_W - 12, zoneH - 6);
          pi.cards[pi.nCards++] = {def, sp.inst[k], def->create(slot, sp.inst[k])};
        }
        y += zoneH;
      }
      pi.title = cardDefFor(sp.type[0])->pageTitle;
    } else if (large) {
      lv_obj_update_layout(pi.obj);  // skins read lv_obj_get_height(page)
      const CardDef* def = cardDefFor(sp.type[0]);
      void* ctx = def->create(pi.obj, sp.inst[0]);
      pi.cards[pi.nCards++] = {def, sp.inst[0], ctx};
      pi.title = def->pageTitle;
    } else {
      for (int c = 0; c < proto::kCardsPerPage; c++) {
        if (sp.type[c] == proto::kCardNone) continue;
        const CardDef* def = cardDefFor(sp.type[c]);
        lv_obj_t* slot = makeCard(pi.obj, 6, 2 + c * CARD_PITCH, SCR_W - 12, CARD_H);
        void* ctx = def->create(slot, sp.inst[c]);
        pi.cards[pi.nCards++] = {def, sp.inst[c], ctx};
        if (pi.title[0] == '\0') pi.title = def->pageTitle;
      }
    }
  }

  // Footer tab bar, one tab per page (labelled by the page's first card).
  const int gap = 4;
  const int tabW = (SCR_W - gap * (g_pageCount + 1)) / g_pageCount;
  for (int i = 0; i < g_pageCount; i++) {
    g_tabs[i] = lv_obj_create(g_ftr);
    lv_obj_set_size(g_tabs[i], tabW, FTR_H - 4);
    lv_obj_set_pos(g_tabs[i], gap + i * (tabW + gap), 2);
    lv_obj_set_style_bg_color(g_tabs[i], C(COL_CARD), 0);
    lv_obj_set_style_bg_opa(g_tabs[i], LV_OPA_COVER, 0);
    lv_obj_set_style_border_width(g_tabs[i], 0, 0);
    lv_obj_set_style_radius(g_tabs[i], 8, 0);
    lv_obj_set_style_pad_all(g_tabs[i], 0, 0);
    lv_obj_remove_flag(g_tabs[i], LV_OBJ_FLAG_SCROLLABLE);
    lv_obj_add_flag(g_tabs[i], LV_OBJ_FLAG_CLICKABLE);
    lv_obj_add_event_cb(g_tabs[i], onTabTap, LV_EVENT_CLICKED, (void*)(intptr_t)i);
    // Grow the tap target past the visual bounds so it absorbs the inter-tab
    // gaps, the screen edge, and GT911 calibration slack. Without this the
    // left-most tab (過海) was unreachable: left-edge touches clamp to x=0,
    // which fell in the 4px gap before the first tab rather than on it.
    lv_obj_set_ext_click_area(g_tabs[i], gap + 8);

    const CardDef* first = g_pages[i].nCards ? g_pages[i].cards[0].def : &kCardUnknownDef;
    g_tabLabels[i] = makeLabel(g_tabs[i], &font_cjk_20, COL_TEXT_DIM, first->tabLabel);
    lv_obj_center(g_tabLabels[i]);
  }

  // Pages are created after the header/footer, so they'd otherwise render on
  // top. Keep the chrome in front — harmless for normal pages (no overlap),
  // and lets the tab bar appear above a full-screen skin when revealed.
  if (g_hdr) lv_obj_move_foreground(g_hdr);
  if (g_ftr) lv_obj_move_foreground(g_ftr);

  lv_mem_monitor_t mon;
  lv_mem_monitor(&mon);
  log_i("buildPages: %d pages, LV_MEM used %u%% frag %u%%, heap %u", g_pageCount,
        (unsigned)mon.used_pct, (unsigned)mon.frag_pct, (unsigned)ESP.getFreeHeap());

  showPage(g_page < g_pageCount ? g_page : 0);
}

// Pairing PIN modal, driven by AppState.showPasskey
lv_obj_t* g_pinOverlay = nullptr;

void updatePasskeyOverlay(uint32_t passkey) {
  if (passkey != 0 && g_pinOverlay == nullptr) {
    g_pinOverlay = lv_obj_create(lv_layer_top());
    lv_obj_set_size(g_pinOverlay, 240, 110);
    lv_obj_center(g_pinOverlay);
    lv_obj_set_style_bg_color(g_pinOverlay, C(COL_CARD), 0);
    lv_obj_set_style_border_color(g_pinOverlay, C(COL_ETOLL), 0);
    lv_obj_set_style_border_width(g_pinOverlay, 2, 0);
    lv_obj_set_style_radius(g_pinOverlay, 12, 0);
    lv_obj_remove_flag(g_pinOverlay, LV_OBJ_FLAG_SCROLLABLE);

    lv_obj_t* title = makeLabel(g_pinOverlay, &font_cjk_16, COL_TEXT_DIM, "藍牙 PIN");
    lv_obj_align(title, LV_ALIGN_TOP_MID, 0, 4);
    lv_obj_t* pin = makeLabel(g_pinOverlay, &lv_font_montserrat_40, COL_ETOLL, "");
    lv_label_set_text_fmt(pin, "%06lu", (unsigned long)passkey);
    lv_obj_align(pin, LV_ALIGN_BOTTOM_MID, 0, -10);
  } else if (passkey == 0 && g_pinOverlay != nullptr) {
    lv_obj_delete(g_pinOverlay);
    g_pinOverlay = nullptr;
  }
}

}  // namespace

lv_obj_t* makeBox(lv_obj_t* parent) {
  lv_obj_t* o = lv_obj_create(parent);
  lv_obj_set_style_bg_opa(o, LV_OPA_TRANSP, 0);
  lv_obj_set_style_border_width(o, 0, 0);
  lv_obj_set_style_pad_all(o, 0, 0);
  lv_obj_set_style_radius(o, 0, 0);
  lv_obj_remove_flag(o, LV_OBJ_FLAG_SCROLLABLE);
  return o;
}

lv_obj_t* makeCard(lv_obj_t* parent, int x, int y, int w, int h) {
  lv_obj_t* o = lv_obj_create(parent);
  lv_obj_set_pos(o, x, y);
  lv_obj_set_size(o, w, h);
  lv_obj_set_style_bg_color(o, C(COL_CARD), 0);
  lv_obj_set_style_bg_opa(o, LV_OPA_COVER, 0);
  lv_obj_set_style_border_color(o, C(COL_CARD_BORDER), 0);
  lv_obj_set_style_border_width(o, 1, 0);
  lv_obj_set_style_radius(o, 10, 0);
  lv_obj_set_style_pad_all(o, 0, 0);
  lv_obj_remove_flag(o, LV_OBJ_FLAG_SCROLLABLE);
  return o;
}

lv_obj_t* makeLabel(lv_obj_t* parent, const lv_font_t* font, uint32_t colour, const char* text) {
  lv_obj_t* l = lv_label_create(parent);
  lv_obj_set_style_text_font(l, font, 0);
  lv_obj_set_style_text_color(l, C(colour), 0);
  lv_label_set_text(l, text);
  return l;
}

void setTrendArrow(lv_obj_t* label, uint8_t nowMin, uint8_t prevMin) {
  // Only meaningful when both captures carry real minutes
  if (nowMin >= proto::kMinutesClosed || prevMin >= proto::kMinutesClosed || prevMin == 0) {
    lv_label_set_text(label, "");
    return;
  }
  int delta = (int)nowMin - (int)prevMin;
  if (delta >= 2) {
    lv_label_set_text(label, "↑");
    lv_obj_set_style_text_color(label, C(COL_RED), 0);
  } else if (delta <= -2) {
    lv_label_set_text(label, "↓");
    lv_obj_set_style_text_color(label, C(COL_GREEN), 0);
  } else {
    lv_label_set_text(label, "");
  }
}

void setMinutesLabel(lv_obj_t* label, uint8_t minutes, uint8_t colour, bool dim,
                     const lv_font_t* bigFont) {
  const lv_font_t* big = bigFont;
  switch (minutes) {
    case proto::kMinutesNA:
      lv_obj_set_style_text_font(label, big, 0);
      lv_label_set_text(label, "--");
      lv_obj_set_style_text_color(label, C(COL_TEXT_DIM), 0);
      return;
    case proto::kMinutesCongestion:
      lv_obj_set_style_text_font(label, &font_cjk_20, 0);
      lv_label_set_text(label, "擠塞");
      lv_obj_set_style_text_color(label, C(COL_RED), 0);
      return;
    case proto::kMinutesClosed:
      lv_obj_set_style_text_font(label, &font_cjk_20, 0);
      lv_label_set_text(label, "封閉");
      lv_obj_set_style_text_color(label, C(COL_RED), 0);
      return;
    default: {
      lv_obj_set_style_text_font(label, big, 0);
      lv_label_set_text_fmt(label, "%d", minutes);
      lv_obj_set_style_text_color(label, dim ? C(COL_TEXT_DIM) : tdColour(colour), 0);
    }
  }
}

void applyStoredOrientation() {
  g_orient = loadStoredOrient();
  lv_display_set_rotation(lv_display_get_default(), rotationFor(g_orient));
  updateDims();
}

void setOrientation(uint8_t orient) {
  if (orient > ORIENT_PORTRAIT_FLIP) orient = ORIENT_LANDSCAPE;
  if (orient == g_orient) return;
  g_orient = orient;
  persistOrient(orient);
  lv_display_set_rotation(lv_display_get_default(), rotationFor(orient));
  updateDims();
  // Resize the chrome to the new dimensions (children use alignments → reflow).
  if (g_hdr) {
    lv_obj_set_pos(g_hdr, 0, 0);
    lv_obj_set_size(g_hdr, SCR_W, HDR_H);
  }
  if (g_ftr) {
    lv_obj_set_pos(g_ftr, 0, SCR_H - FTR_H);
    lv_obj_set_size(g_ftr, SCR_W, FTR_H);
  }
  // Rebuild every page so cards lay out for the new dimensions.
  AppState s = appstate::snapshot();
  buildPages(s.screenCfgValid ? s.screenCfg : defaultScreenConfig());
}

uint8_t orientation() { return g_orient; }

void init() {
  g_scr = lv_screen_active();
  lv_obj_set_style_bg_color(g_scr, C(COL_BG), 0);
  lv_obj_remove_flag(g_scr, LV_OBJ_FLAG_SCROLLABLE);

  // ---- Header ----
  g_hdr = makeBox(g_scr);
  lv_obj_t* hdr = g_hdr;
  lv_obj_set_pos(hdr, 0, 0);
  lv_obj_set_size(hdr, SCR_W, HDR_H);

  // 易通行-style teal accent strip on the left of the title
  lv_obj_t* accent = lv_obj_create(hdr);
  lv_obj_set_pos(accent, 8, 7);
  lv_obj_set_size(accent, 4, 18);
  lv_obj_set_style_bg_color(accent, C(COL_ETOLL), 0);
  lv_obj_set_style_bg_opa(accent, LV_OPA_COVER, 0);
  lv_obj_set_style_border_width(accent, 0, 0);
  lv_obj_set_style_radius(accent, 2, 0);

  g_lblTitle = makeLabel(hdr, &font_cjk_20, COL_TEXT, "CYD-DASH");
  lv_obj_align(g_lblTitle, LV_ALIGN_LEFT_MID, 20, 0);
  lv_obj_add_flag(g_lblTitle, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_add_event_cb(g_lblTitle, onTitleTap, LV_EVENT_CLICKED, nullptr);
  lv_obj_add_event_cb(g_lblTitle, onTitleLongPress, LV_EVENT_LONG_PRESSED, nullptr);

  // WiFi icon (home mode): hidden until the board is joined to WiFi.
  g_wifiIcon = makeLabel(hdr, &lv_font_montserrat_14, COL_ETOLL, LV_SYMBOL_WIFI);
  lv_obj_align(g_wifiIcon, LV_ALIGN_RIGHT_MID, -88, 0);
  lv_obj_add_flag(g_wifiIcon, LV_OBJ_FLAG_HIDDEN);

  g_lblClock = makeLabel(hdr, &lv_font_montserrat_20, COL_TEXT, "--:--");
  lv_obj_align(g_lblClock, LV_ALIGN_RIGHT_MID, -26, 0);
  lv_obj_add_flag(g_lblClock, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_add_event_cb(g_lblClock, onClockLongPress, LV_EVENT_LONG_PRESSED, nullptr);

  // updated-age text, centred in the header
  g_lblUpdated = makeLabel(hdr, &font_cjk_16, COL_TEXT_DIM, "等待數據");
  lv_obj_align(g_lblUpdated, LV_ALIGN_CENTER, 10, 0);

  g_btDot = lv_obj_create(hdr);
  lv_obj_set_size(g_btDot, 10, 10);
  lv_obj_align(g_btDot, LV_ALIGN_RIGHT_MID, -8, 0);
  lv_obj_set_style_radius(g_btDot, LV_RADIUS_CIRCLE, 0);
  lv_obj_set_style_border_width(g_btDot, 0, 0);
  lv_obj_set_style_bg_color(g_btDot, C(COL_TEXT_DIM), 0);
  lv_obj_set_style_bg_opa(g_btDot, LV_OPA_COVER, 0);
  // Enlarge the tap target and let it toggle the pairing QR
  lv_obj_set_ext_click_area(g_btDot, 16);
  lv_obj_add_flag(g_btDot, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_add_event_cb(g_btDot, onBtDotTap, LV_EVENT_CLICKED, nullptr);

  // Settings gear → 車用/家用 + WiFi overlay.
  lv_obj_t* gear = makeLabel(hdr, &lv_font_montserrat_20, COL_TEXT_DIM, LV_SYMBOL_SETTINGS);
  lv_obj_align(gear, LV_ALIGN_RIGHT_MID, -108, 0);
  lv_obj_set_ext_click_area(gear, 14);
  lv_obj_add_flag(gear, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_add_event_cb(gear, [](lv_event_t*) { settingsToggle(); }, LV_EVENT_CLICKED, nullptr);

  // ---- Footer container (tab buttons are rebuilt with the pages) ----
  g_ftr = makeBox(g_scr);
  lv_obj_set_pos(g_ftr, 0, SCR_H - FTR_H);
  lv_obj_set_size(g_ftr, SCR_W, FTR_H);

  // ---- Pages: phone-authored layout (restored from NVS by datacache::begin,
  // which runs before ui::init) or the classic default. This snapshot consumes
  // the boot dirty flags — intended: tick() repaints unconditionally anyway.
  AppState s = appstate::snapshot();
  buildPages(s.screenCfgValid ? s.screenCfg : defaultScreenConfig());

  lv_obj_add_event_cb(g_scr, onGesture, LV_EVENT_GESTURE, nullptr);
}

void tick(const AppState& s) {
  // Phone changed the orientation: rotate + rebuild here, in the main/LVGL task.
  // (Do this before the layout rebuild so a combined change rebuilds once.)
  if (s.orientationDirty) {
    setOrientation(s.orientationReq);
  }

  // Phone pushed a new layout: rebuild here, in the main/LVGL task only.
  if (s.screenCfgDirty) {
    buildPages(s.screenCfgValid ? s.screenCfg : defaultScreenConfig());
  }

  // Full-screen skin: auto-hide the tab bar once the tap-reveal window lapses.
  if (g_tabRevealUntil && (int32_t)(millis() - g_tabRevealUntil) >= 0) {
    g_tabRevealUntil = 0;
    if (g_ftr && g_page < g_pageCount && g_pages[g_page].fullscreen)
      lv_obj_add_flag(g_ftr, LV_OBJ_FLAG_HIDDEN);
  }

  // Clock. Unsynced: show uptime seconds — doubles as an on-screen heartbeat
  // (liveness check on boards where USB serial logs are unavailable).
  if (hkclock::syncState() != hkclock::Sync::NEVER) {
    hkclock::Local t = hkclock::now();
    lv_label_set_text_fmt(g_lblClock, "%02d:%02d", t.hour, t.min);
  } else {
    lv_label_set_text_fmt(g_lblClock, "T+%lus", (unsigned long)(millis() / 1000));
  }

  // Link state — conveyed by the header BT dot colour
  // teal = authorised, amber = connected/pairing, grey = idle
  lv_obj_set_style_bg_color(
      g_btDot, C(s.authorized ? COL_ETOLL : (s.connected ? COL_AMBER : COL_TEXT_DIM)), 0);

  // Home-mode WiFi: show the header WiFi icon while joined.
  if (netdata::wifiConnected())
    lv_obj_remove_flag(g_wifiIcon, LV_OBJ_FLAG_HIDDEN);
  else
    lv_obj_add_flag(g_wifiIcon, LV_OBJ_FLAG_HIDDEN);

  pairQRUpdate(s);
  settingsTick();

  // Journey staleness
  bool haveJourney = s.journeyReceivedMs != 0;
  uint32_t ageS = haveJourney ? (millis() - s.journeyReceivedMs) / 1000 : 0;
  bool dim = haveJourney && ageS > JOURNEY_DEAD_S;
  if (!haveJourney) {
    lv_label_set_text(g_lblUpdated, "等待數據");
    lv_obj_set_style_text_color(g_lblUpdated, C(COL_TEXT_DIM), 0);
  } else {
    lv_label_set_text_fmt(g_lblUpdated, "更新 %lu分前", (unsigned long)(ageS / 60));
    lv_obj_set_style_text_color(
        g_lblUpdated, C(ageS > JOURNEY_STALE_S ? (uint32_t)COL_AMBER : (uint32_t)COL_TEXT_DIM), 0);
  }

  updatePasskeyOverlay(s.showPasskey);

  for (int p = 0; p < g_pageCount; p++) {
    PageInst& pi = g_pages[p];
    for (int c = 0; c < pi.nCards; c++) pi.cards[c].def->update(pi.cards[c].ctx, s, dim);
  }
}

}  // namespace ui
