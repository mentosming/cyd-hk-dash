// 附近咪錶 large card (full page) — 掃一掃 button + list of the nearest
// streets that HAVE vacant meters (Chinese street names; the phone searches up
// to 4 km). Converted from the old fixed page_meters.cpp.
#include "../../../include/app_config.h"
#include "../../ble/gatt_server.h"
#include "../ui_internal.h"

namespace ui {
namespace {

constexpr int NROWS = 4;

struct Ctx {
  lv_obj_t* btn;
  lv_obj_t* btnLabel;
  lv_obj_t* status;
  lv_obj_t* rows[NROWS];
  lv_obj_t* rowName[NROWS];
  lv_obj_t* rowDist[NROWS];
  lv_obj_t* rowLPP[NROWS];
  lv_obj_t* rowVacant[NROWS];
  lv_obj_t* rowTotal[NROWS];
};

void markPending(AppState& s) {
  s.metersPending = true;
  s.metersRequestMs = millis();
  s.metersDirty = true;
}

void onScanTap(lv_event_t*) {
  appstate::with(markPending);
  ble::notifyCommand(CMD_METERS_REFRESH);
}

void* create(lv_obj_t* page, uint8_t) {
  Ctx* c = new Ctx();

  // 掃一掃 (left) + status text (right)
  c->btn = lv_button_create(page);
  lv_obj_set_pos(c->btn, 6, 2);
  lv_obj_set_size(c->btn, 132, 36);
  lv_obj_set_style_bg_color(c->btn, C(COL_ETOLL), 0);
  lv_obj_set_style_bg_color(c->btn, C(0x0F8A70), LV_STATE_PRESSED);
  lv_obj_set_style_radius(c->btn, 18, 0);
  lv_obj_set_style_shadow_width(c->btn, 0, 0);
  lv_obj_add_event_cb(c->btn, onScanTap, LV_EVENT_CLICKED, nullptr);

  c->btnLabel = makeLabel(c->btn, &font_cjk_20, 0xFFFFFF, "掃一掃");
  lv_obj_center(c->btnLabel);

  c->status = makeLabel(page, &font_cjk_16, COL_TEXT_DIM, "撳掣搜尋空位");
  lv_obj_align(c->status, LV_ALIGN_TOP_RIGHT, -8, 12);

  // Street rows
  for (int i = 0; i < NROWS; i++) {
    c->rows[i] = makeCard(page, 6, 44 + i * 33, SCR_W - 12, 31);
    lv_obj_add_flag(c->rows[i], LV_OBJ_FLAG_HIDDEN);

    c->rowName[i] = makeLabel(c->rows[i], &font_cjk_16, COL_TEXT, "");
    lv_obj_align(c->rowName[i], LV_ALIGN_LEFT_MID, 8, 0);
    lv_obj_set_width(c->rowName[i], 122);
    lv_label_set_long_mode(c->rowName[i], LV_LABEL_LONG_DOT);

    c->rowDist[i] = makeLabel(c->rows[i], &font_cjk_16, COL_TEXT_DIM, "");
    lv_obj_align(c->rowDist[i], LV_ALIGN_RIGHT_MID, -108, 0);

    c->rowLPP[i] = makeLabel(c->rows[i], &font_cjk_16, COL_TEXT_DIM, "");
    lv_obj_align(c->rowLPP[i], LV_ALIGN_RIGHT_MID, -58, 0);

    c->rowVacant[i] = makeLabel(c->rows[i], &lv_font_montserrat_20, COL_GREEN, "");
    lv_obj_align(c->rowVacant[i], LV_ALIGN_RIGHT_MID, -30, 0);

    c->rowTotal[i] = makeLabel(c->rows[i], &font_cjk_16, COL_TEXT_DIM, "");
    lv_obj_align(c->rowTotal[i], LV_ALIGN_RIGHT_MID, -6, 1);
  }
  return c;
}

void update(void* vp, const AppState& s, bool) {
  Ctx* c = (Ctx*)vp;
  if (s.metersPending) {
    lv_label_set_text(c->btnLabel, "搜尋中");
    lv_obj_add_state(c->btn, LV_STATE_DISABLED);
  } else {
    lv_label_set_text(c->btnLabel, "掃一掃");
    lv_obj_remove_state(c->btn, LV_STATE_DISABLED);
  }

  if (s.metersReceivedMs == 0) {
    lv_label_set_text(c->status, s.metersPending ? "搜尋中..." : "撳掣搜尋空位");
    for (int i = 0; i < NROWS; i++) lv_obj_add_flag(c->rows[i], LV_OBJ_FLAG_HIDDEN);
    return;
  }

  const proto::Meters& m = s.meters;
  uint32_t ageMin = (millis() - s.metersReceivedMs) / 60000;
  bool showRows = (m.status == 0 || m.status == 4) && m.count > 0;
  switch (m.status) {
    case 0: lv_label_set_text_fmt(c->status, "更新 %lu分前", (unsigned long)ageMin); break;
    case 1: lv_label_set_text(c->status, "手機定位失敗"); break;
    case 2: lv_label_set_text(c->status, "讀取錯誤"); break;
    case 4: lv_label_set_text(c->status, "4000米內冇空位"); break;
    default: lv_label_set_text(c->status, "附近冇咪錶"); break;
  }

  for (int i = 0; i < NROWS; i++) {
    if (showRows && i < m.count) {
      const proto::MeterGroup& g = m.groups[i];
      lv_obj_remove_flag(c->rows[i], LV_OBJ_FLAG_HIDDEN);
      lv_label_set_text(c->rowName[i], g.name);
      lv_label_set_text_fmt(c->rowDist[i], "%u米", (unsigned)g.dist_m);
      if (g.lpp > 0)
        lv_label_set_text_fmt(c->rowLPP[i], "%u分", (unsigned)g.lpp);
      else
        lv_label_set_text(c->rowLPP[i], "");
      lv_label_set_text_fmt(c->rowVacant[i], "%u", (unsigned)g.vacant);
      lv_label_set_text_fmt(c->rowTotal[i], "/%u", (unsigned)g.total);
      lv_obj_set_style_text_color(c->rowVacant[i], C(g.vacant == 0 ? COL_RED : COL_GREEN), 0);
      lv_obj_align(c->rowVacant[i], LV_ALIGN_RIGHT_MID, -30, 0);
      lv_obj_align(c->rowDist[i], LV_ALIGN_RIGHT_MID, -108, 0);
      lv_obj_align(c->rowLPP[i], LV_ALIGN_RIGHT_MID, -58, 0);
    } else {
      lv_obj_add_flag(c->rows[i], LV_OBJ_FLAG_HIDDEN);
    }
  }
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardMetersDef = {proto::kCardMeters, true, "附近咪錶", "咪錶",
                                create, update, destroy};

}  // namespace ui
