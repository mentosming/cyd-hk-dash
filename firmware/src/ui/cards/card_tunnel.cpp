// 過海隧道 small card — one crossing per instance (0 紅隧 / 1 東隧 / 2 西隧):
// both directions + current toll in a HKeToll (易通行) teal pill with
// next-change countdown. Converted from the old fixed page_harbour.cpp; the
// 58px pitch / 54px height rule lives in the page engine now (at the old
// 62/58 pitch the third card ran to y=184 but PAGE_H is 176, clipping 西隧).
#include "../../../include/app_config.h"
#include "../../model/hk_clock.h"
#include "../../model/toll_engine.h"
#include "../ui_internal.h"

namespace ui {
namespace {

// Card order: 紅隧, 東隧, 西隧
const char* kNames[3] = {"紅隧", "東隧", "西隧"};
const toll::Crossing kCrossing[3] = {toll::Crossing::CHT, toll::Crossing::EHC,
                                     toll::Crossing::WHC};
// Slot registry: 1-3 = H2→CH/EH/WH (港→九), 4-6 = K03→CH/EH/WH (九→港)
const uint8_t kSlotHK2K[3] = {1, 2, 3};
const uint8_t kSlotK2HK[3] = {4, 5, 6};

struct Ctx {
  uint8_t idx;            // 0..2 (clamped instance)
  lv_obj_t* minutesHK2K;  // 港→九
  lv_obj_t* minutesK2HK;  // 九→港
  lv_obj_t* arrowHK2K;    // trend vs previous capture
  lv_obj_t* arrowK2HK;
  lv_obj_t* tollPill;
  lv_obj_t* tollLabel;
  lv_obj_t* tollNext;
};

void* create(lv_obj_t* card, uint8_t instance) {
  Ctx* c = new Ctx();
  c->idx = instance < 3 ? instance : 0;

  lv_obj_t* name = makeLabel(card, &font_cjk_20, COL_TEXT, kNames[c->idx]);
  lv_obj_align(name, LV_ALIGN_LEFT_MID, 10, 0);

  // 港→九 group
  lv_obj_t* lbl1 = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "港→九");
  lv_obj_set_pos(lbl1, 62, 3);
  c->minutesHK2K = makeLabel(card, &lv_font_montserrat_28, COL_TEXT_DIM, "--");
  lv_obj_set_pos(c->minutesHK2K, 62, 21);
  c->arrowHK2K = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "");
  lv_obj_set_pos(c->arrowHK2K, 112, 25);

  // 九→港 group
  lv_obj_t* lbl2 = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "九→港");
  lv_obj_set_pos(lbl2, 142, 3);
  c->minutesK2HK = makeLabel(card, &lv_font_montserrat_28, COL_TEXT_DIM, "--");
  lv_obj_set_pos(c->minutesK2HK, 142, 21);
  c->arrowK2HK = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "");
  lv_obj_set_pos(c->arrowK2HK, 192, 25);

  // HKeToll-style toll pill
  c->tollPill = lv_obj_create(card);
  lv_obj_set_size(c->tollPill, 78, 26);
  lv_obj_align(c->tollPill, LV_ALIGN_TOP_RIGHT, -8, 5);
  lv_obj_set_style_bg_color(c->tollPill, C(COL_ETOLL), 0);
  lv_obj_set_style_bg_opa(c->tollPill, LV_OPA_COVER, 0);
  lv_obj_set_style_border_width(c->tollPill, 0, 0);
  lv_obj_set_style_radius(c->tollPill, 13, 0);
  lv_obj_set_style_pad_all(c->tollPill, 0, 0);
  lv_obj_remove_flag(c->tollPill, LV_OBJ_FLAG_SCROLLABLE);

  c->tollLabel = makeLabel(c->tollPill, &lv_font_montserrat_20, 0xFFFFFF, "$--");
  lv_obj_center(c->tollLabel);

  c->tollNext = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "");
  lv_obj_align(c->tollNext, LV_ALIGN_BOTTOM_RIGHT, -8, -5);
  return c;
}

void update(void* vp, const AppState& s, bool dim) {
  Ctx* c = (Ctx*)vp;
  SlotLookup lk(s);

  setMinutesLabel(c->minutesHK2K, lk.mins[kSlotHK2K[c->idx]], lk.cols[kSlotHK2K[c->idx]], dim);
  setMinutesLabel(c->minutesK2HK, lk.mins[kSlotK2HK[c->idx]], lk.cols[kSlotK2HK[c->idx]], dim);
  setTrendArrow(c->arrowHK2K, lk.mins[kSlotHK2K[c->idx]], s.prevMinutes[kSlotHK2K[c->idx]]);
  setTrendArrow(c->arrowK2HK, lk.mins[kSlotK2HK[c->idx]], s.prevMinutes[kSlotK2HK[c->idx]]);

  if (hkclock::syncState() == hkclock::Sync::NEVER) {
    lv_obj_set_style_bg_color(c->tollPill, C(COL_CARD_BORDER), 0);
    lv_label_set_text(c->tollLabel, "$--");
    lv_label_set_text(c->tollNext, "時鐘未同步");
    return;
  }
  hkclock::Local now = hkclock::now();
  toll::Result r = toll::query(kCrossing[c->idx], now.secOfDay, hkclock::sundayOrPH());
  lv_obj_set_style_bg_color(c->tollPill, C(COL_ETOLL), 0);
  lv_label_set_text_fmt(c->tollLabel, "$%d", r.dollars);
  if (r.next_change_sec >= 86400) {
    lv_label_set_text(c->tollNext, "");
  } else {
    uint32_t minsTo = (r.next_change_sec - now.secOfDay + 59) / 60;
    if (minsTo < 60) {
      // Imminent: count down. During a ramp this ticks every 2 minutes.
      lv_label_set_text_fmt(c->tollNext, "%lu分後 $%d", (unsigned long)minsTo, r.next_dollars);
    } else {
      // Hours away: "283分後" is useless — give the wall-clock time instead.
      lv_label_set_text_fmt(c->tollNext, "%02lu:%02lu $%d",
                            (unsigned long)(r.next_change_sec / 3600),
                            (unsigned long)((r.next_change_sec % 3600) / 60), r.next_dollars);
    }
  }
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardTunnelDef = {proto::kCardTunnel, false, "過海隧道", "過海",
                                create, update, destroy};

}  // namespace ui
