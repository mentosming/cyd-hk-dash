#pragma once
// Shared UI plumbing for the three pages. Dark automotive theme.
#include <lvgl.h>

#include "../model/app_state.h"

LV_FONT_DECLARE(font_cjk_16);
LV_FONT_DECLARE(font_cjk_20);

namespace ui {

// Palette
constexpr uint32_t COL_BG = 0x0B0F14;
constexpr uint32_t COL_CARD = 0x161D26;
constexpr uint32_t COL_CARD_BORDER = 0x232C38;
constexpr uint32_t COL_TEXT = 0xF2F5F8;
constexpr uint32_t COL_TEXT_DIM = 0x8A97A5;
constexpr uint32_t COL_GREEN = 0x34C759;
constexpr uint32_t COL_AMBER = 0xFFB020;
constexpr uint32_t COL_RED = 0xFF4D4F;
constexpr uint32_t COL_BLUE = 0x1788AD;   // HKeToll secondary blue
constexpr uint32_t COL_ETOLL = 0x18AD8E;  // 易通行 brand teal (from hketoll.gov.hk)
constexpr uint32_t COL_ETOLL_LT = 0x60C3B1;

// Layout — logical (post-rotation, landscape) screen size from the board's
// panel defines. CYD: 240x320 portrait panel rotated 270° → 320x240.
// 8048S043: native landscape 800x480, no rotation.
// Live screen dimensions — updated by ui::setOrientation() whenever the display
// is rotated (portrait ⇄ landscape), so SCR_W/SCR_H always reflect the CURRENT
// orientation. Cards read them at create() time (buildPages runs after a
// rotation), so their layouts follow the rotation. Seeded to the panel's
// landscape size; the real values are set the moment the UI applies orientation.
extern int SCR_W, SCR_H;
constexpr int HDR_H = 30, FTR_H = 34;  // footer is a big tappable tab bar
constexpr int PAGE_Y = HDR_H;
extern int PAGE_H;  // = SCR_H - HDR_H - FTR_H, recomputed on rotation
// Small cards: 3 per page at the proven 58px pitch / 54px height (the third
// card must end within PAGE_H=176 — see the clipping note in card_tunnel.cpp).
constexpr int CARD_PITCH = 58, CARD_H = 54;

inline lv_color_t C(uint32_t c) { return lv_color_hex(c); }

// LVGL colour for TD COLOUR_ID (1 red, 2 amber, 3 green)
inline lv_color_t tdColour(uint8_t id) {
  switch (id) {
    case 1: return C(COL_RED);
    case 2: return C(COL_AMBER);
    case 3: return C(COL_GREEN);
    default: return C(COL_TEXT);
  }
}

// Plain container: no border/padding/scroll, transparent by default
lv_obj_t* makeBox(lv_obj_t* parent);
// Rounded card
lv_obj_t* makeCard(lv_obj_t* parent, int x, int y, int w, int h);
lv_obj_t* makeLabel(lv_obj_t* parent, const lv_font_t* font, uint32_t colour, const char* text);

// Renders a journey minutes value + colour into a big-number label
// (handles the 0xFF/0xFE/0xFD sentinels), dimming when stale.
void setMinutesLabel(lv_obj_t* label, uint8_t minutes, uint8_t colour, bool dim,
                     const lv_font_t* bigFont = &lv_font_montserrat_28);

// Trend arrow vs the previous capture: sets "↑" (red) / "↓" (green) or hides.
void setTrendArrow(lv_obj_t* label, uint8_t nowMin, uint8_t prevMin);

// Journey minutes/colour by slot number, built from the latest capture.
struct SlotLookup {
  uint8_t mins[proto::kMaxSlots + 1];
  uint8_t cols[proto::kMaxSlots + 1];
  explicit SlotLookup(const AppState& s) {
    memset(mins, proto::kMinutesNA, sizeof(mins));
    memset(cols, 0, sizeof(cols));
    if (s.journeyReceivedMs != 0) {
      for (uint8_t i = 0; i < s.journey.count; i++) {
        mins[s.journey.entries[i].slot] = s.journey.entries[i].minutes;
        cols[s.journey.entries[i].slot] = s.journey.entries[i].colour;
      }
    }
  }
};

// ---- Card registry (protocol v3) ------------------------------------------
// A card renders one content type into a slot the page engine hands it:
// small cards get a 54px makeCard rect, large cards get the full-page box.
// create() heap-allocates a private ctx (its LVGL objects die with the slot);
// destroy() frees the ctx only.
struct CardDef {
  uint8_t type;            // proto::CardType
  bool large;              // full-page card (one per page)
  const char* pageTitle;   // header title when this is the page's first card
  const char* tabLabel;    // footer tab text (2 CJK chars)
  void* (*create)(lv_obj_t* slot, uint8_t instance);
  void (*update)(void* ctx, const AppState& s, bool dim);
  void (*destroy)(void* ctx);
  // Full-screen skin: page hides the header + tab bar and gets the whole
  // screen (swipe still changes page). Trailing field so existing 7-value
  // CardDef initializers leave it false. (e.g. 巴士站牌)
  bool fullscreen;
};

// Never null: unknown types resolve to the "update firmware" placeholder card.
const CardDef* cardDefFor(uint8_t type);
// The classic four pages (tunnels / routes / meters / fuel), used whenever no
// phone-authored layout is stored.
proto::ScreenConfig defaultScreenConfig();

extern const CardDef kCardTunnelDef;
extern const CardDef kCardRouteDef;
extern const CardDef kCardMetersDef;
extern const CardDef kCardFuelDef;
extern const CardDef kCardWeatherDef;
extern const CardDef kCardAQHIDef;
extern const CardDef kCardTideDef;
extern const CardDef kCardHospitalDef;
extern const CardDef kCardTransitDef;
extern const CardDef kCardCarparkDef;
extern const CardDef kCardBeachDef;
extern const CardDef kCardHSIDef;
extern const CardDef kCardFXDef;
extern const CardDef kCardHolidayDef;
extern const CardDef kCardTransitBoardDef;
extern const CardDef kCardMtrBoardDef;
extern const CardDef kCardWeatherSkinDef;
extern const CardDef kCardTollSkinDef;
extern const CardDef kCardClockSkinDef;
extern const CardDef kCardTideSkinDef;
extern const CardDef kCardTrafficNewsDef;
extern const CardDef kCardUnknownDef;

}  // namespace ui
