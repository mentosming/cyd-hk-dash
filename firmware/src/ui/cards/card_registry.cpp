// Card registry: resolves a ScreenConfig card type to its renderer, plus the
// baked default layout (the classic four pages) and the forward-compatibility
// placeholder for card types this firmware doesn't know yet.
#include "../ui_internal.h"

namespace ui {
namespace {

// ---- Unknown-type placeholder ----------------------------------------------
void* unknownCreate(lv_obj_t* slot, uint8_t) {
  lv_obj_t* l = makeLabel(slot, &font_cjk_16, COL_TEXT_DIM, "此卡需要更新");
  lv_obj_align(l, LV_ALIGN_TOP_MID, 0, 8);
  lv_obj_t* s = makeLabel(slot, &font_cjk_16, COL_TEXT_DIM, "firmware");
  lv_obj_align(s, LV_ALIGN_BOTTOM_MID, 0, -8);
  return nullptr;
}
void unknownUpdate(void*, const AppState&, bool) {}
void unknownDestroy(void*) {}

}  // namespace

const CardDef kCardUnknownDef = {proto::kCardNone, false, "CYD-DASH", "· ·",
                                 unknownCreate, unknownUpdate, unknownDestroy};

const CardDef* cardDefFor(uint8_t type) {
  switch (type) {
    case proto::kCardTunnel: return &kCardTunnelDef;
    case proto::kCardRoute: return &kCardRouteDef;
    case proto::kCardMeters: return &kCardMetersDef;
    case proto::kCardFuel: return &kCardFuelDef;
    case proto::kCardWeather: return &kCardWeatherDef;
    case proto::kCardAQHI: return &kCardAQHIDef;
    case proto::kCardTide: return &kCardTideDef;
    case proto::kCardHospital: return &kCardHospitalDef;
    case proto::kCardTransit: return &kCardTransitDef;
    case proto::kCardCarpark: return &kCardCarparkDef;
    case proto::kCardBeach: return &kCardBeachDef;
    case proto::kCardHSI: return &kCardHSIDef;
    case proto::kCardFX: return &kCardFXDef;
    case proto::kCardHoliday: return &kCardHolidayDef;
    case proto::kCardTransitBoard: return &kCardTransitBoardDef;
    case proto::kCardMtrBoard: return &kCardMtrBoardDef;
    case proto::kCardWeatherSkin: return &kCardWeatherSkinDef;
    case proto::kCardTollSkin: return &kCardTollSkinDef;
    case proto::kCardClockSkin: return &kCardClockSkinDef;
    case proto::kCardTideSkin: return &kCardTideSkinDef;
    case proto::kCardTrafficNews: return &kCardTrafficNewsDef;
    default: return &kCardUnknownDef;
  }
}

// The classic four pages, byte-for-byte what an unconfigured board shows:
// 過海隧道 (3 tunnel cards) / 主要幹道 (route slots 7-9) / 咪錶 / 油價.
proto::ScreenConfig defaultScreenConfig() {
  proto::ScreenConfig cfg{};
  cfg.count = 4;
  cfg.pages[0] = {0, {proto::kCardTunnel, proto::kCardTunnel, proto::kCardTunnel}, {0, 1, 2}};
  cfg.pages[1] = {0, {proto::kCardRoute, proto::kCardRoute, proto::kCardRoute}, {7, 8, 9}};
  cfg.pages[2] = {proto::kPageFlagLarge, {proto::kCardMeters, 0, 0}, {0, 0, 0}};
  cfg.pages[3] = {proto::kPageFlagLarge, {proto::kCardFuel, 0, 0}, {0, 0, 0}};
  return cfg;
}

}  // namespace ui
