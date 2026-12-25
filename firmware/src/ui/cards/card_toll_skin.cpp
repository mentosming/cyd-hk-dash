// 收費全屏 skin — 易通行 (HKeToll) style time-varying toll board for the three
// cross-harbour tunnels. Everything is computed on-board from the toll engine +
// the HK clock, so it needs no pushed data (works offline). Native LVGL.
#include "../ui_internal.h"
#include "../../model/hk_clock.h"
#include "../../model/toll_engine.h"

namespace ui {
namespace {

constexpr uint32_t COL_TEAL = 0x18AD8E;  // 易通行 brand teal
constexpr uint32_t COL_ROW = 0x12202A;   // row card
constexpr uint32_t COL_LINE = 0x22323E;

struct Row {
  lv_obj_t* name;
  lv_obj_t* now;    // big current toll
  lv_obj_t* next;   // → $next @ HH:MM
};
struct Ctx {
  lv_obj_t* header;
  Row rows[3];
};

// Board order 紅/東/西 → toll engine crossings CHT/EHC/WHC.
const toll::Crossing kOrder[3] = {toll::Crossing::CHT, toll::Crossing::EHC,
                                  toll::Crossing::WHC};
const char* kNames[3] = {"紅隧", "東隧", "西隧"};

void* create(lv_obj_t* page, uint8_t) {
  Ctx* c = new Ctx();
  int H = lv_obj_get_height(page);
  if (H <= 0) H = SCR_H;

  lv_obj_set_style_bg_color(page, C(0x0A1016), 0);
  lv_obj_set_style_bg_opa(page, LV_OPA_COVER, 0);

  const int headerH = H / 7;
  c->header = lv_obj_create(page);
  lv_obj_set_size(c->header, SCR_W, headerH);
  lv_obj_set_pos(c->header, 0, 0);
  lv_obj_set_style_bg_color(c->header, C(COL_TEAL), 0);
  lv_obj_set_style_bg_opa(c->header, LV_OPA_COVER, 0);
  lv_obj_set_style_border_width(c->header, 0, 0);
  lv_obj_set_style_radius(c->header, 0, 0);
  lv_obj_remove_flag(c->header, LV_OBJ_FLAG_SCROLLABLE);
  lv_obj_t* ht = makeLabel(c->header, &font_cjk_20, 0xFFFFFF, "易通行  過海隧道收費");
  lv_obj_center(ht);

  const int topY = headerH + 4;
  const int rowH = (H - topY - 4) / 3;
  for (int i = 0; i < 3; i++) {
    int y = topY + i * rowH;
    lv_obj_t* box = lv_obj_create(page);
    lv_obj_set_size(box, SCR_W - 16, rowH - 6);
    lv_obj_set_pos(box, 8, y);
    lv_obj_set_style_bg_color(box, C(COL_ROW), 0);
    lv_obj_set_style_bg_opa(box, LV_OPA_COVER, 0);
    lv_obj_set_style_border_color(box, C(COL_LINE), 0);
    lv_obj_set_style_border_width(box, 1, 0);
    lv_obj_set_style_radius(box, 8, 0);
    lv_obj_set_style_pad_all(box, 0, 0);
    lv_obj_remove_flag(box, LV_OBJ_FLAG_SCROLLABLE);

    Row& r = c->rows[i];
    r.name = makeLabel(box, &font_cjk_20, 0xF2F5F8, kNames[i]);
    lv_obj_align(r.name, LV_ALIGN_LEFT_MID, 14, 0);
    r.now = makeLabel(box, &lv_font_montserrat_40, COL_TEAL, "$--");
    lv_obj_align(r.now, LV_ALIGN_LEFT_MID, 92, 0);
    r.next = makeLabel(box, &font_cjk_16, 0x8A97A5, "");
    lv_obj_align(r.next, LV_ALIGN_RIGHT_MID, -14, 0);
  }
  return c;
}

void update(void* vp, const AppState&, bool) {
  Ctx* c = (Ctx*)vp;
  bool synced = hkclock::syncState() != hkclock::Sync::NEVER;
  uint32_t sod = hkclock::now().secOfDay;
  bool sph = hkclock::sundayOrPH();
  for (int i = 0; i < 3; i++) {
    Row& r = c->rows[i];
    if (!synced) {
      lv_label_set_text(r.now, "$--");
      lv_label_set_text(r.next, "等待對時");
      continue;
    }
    toll::Result t = toll::query(kOrder[i], sod, sph);
    lv_label_set_text_fmt(r.now, "$%u", (unsigned)t.dollars);
    if (t.next_change_sec >= 86400 || t.next_dollars == t.dollars) {
      lv_label_set_text(r.next, "全日劃一");
    } else {
      unsigned hh = t.next_change_sec / 3600, mm = (t.next_change_sec % 3600) / 60;
      lv_label_set_text_fmt(r.next, "%02u:%02u 轉 $%u", hh, mm, (unsigned)t.next_dollars);
    }
  }
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardTollSkinDef = {proto::kCardTollSkin, true, "過海收費", "收費",
                                  create, update, destroy, /*fullscreen=*/true};

}  // namespace ui
