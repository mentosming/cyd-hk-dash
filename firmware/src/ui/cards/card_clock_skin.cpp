// 時鐘/桂標 skin — a big desk-clock display: large HH:MM, the date + weekday,
// a teal accent, and a current-weather line if the Weather widget is present.
// Time comes from the HK clock (phone TimeSync or home-mode NTP). Native LVGL.
#include "../ui_internal.h"
#include "../../model/hk_clock.h"

namespace ui {
namespace {

constexpr uint32_t COL_TEAL = 0x18AD8E;

const char* kDow[7] = {"日", "一", "二", "三", "四", "五", "六"};

// Days-since-Unix-epoch → Gregorian y/m/d (Howard Hinnant's civil_from_days).
void civil(uint32_t days, int& y, unsigned& m, unsigned& d) {
  int64_t z = (int64_t)days + 719468;
  int64_t era = (z >= 0 ? z : z - 146096) / 146097;
  uint64_t doe = z - era * 146097;
  uint64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
  int64_t yy = (int64_t)yoe + era * 400;
  uint64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
  uint64_t mp = (5 * doy + 2) / 153;
  d = (unsigned)(doy - (153 * mp + 2) / 5 + 1);
  m = (unsigned)(mp < 10 ? mp + 3 : mp - 9);
  y = (int)(yy + (m <= 2));
}

struct Ctx {
  lv_obj_t* time;
  lv_obj_t* date;
  lv_obj_t* weather;
};

void* create(lv_obj_t* page, uint8_t) {
  Ctx* c = new Ctx();
  int H = lv_obj_get_height(page);
  if (H <= 0) H = SCR_H;

  lv_obj_set_style_bg_color(page, C(0x0A1016), 0);
  lv_obj_set_style_bg_grad_color(page, C(0x0E1C22), 0);
  lv_obj_set_style_bg_grad_dir(page, LV_GRAD_DIR_VER, 0);
  lv_obj_set_style_bg_opa(page, LV_OPA_COVER, 0);

  // teal accent strip near the top
  lv_obj_t* strip = lv_obj_create(page);
  lv_obj_set_size(strip, 54, 5);
  lv_obj_align(strip, LV_ALIGN_TOP_MID, 0, H * 0.14);
  lv_obj_set_style_bg_color(strip, C(COL_TEAL), 0);
  lv_obj_set_style_bg_opa(strip, LV_OPA_COVER, 0);
  lv_obj_set_style_border_width(strip, 0, 0);
  lv_obj_set_style_radius(strip, 3, 0);

  c->time = makeLabel(page, &lv_font_montserrat_40, 0xFFFFFF, "--:--");
  lv_obj_set_style_transform_scale(c->time, 690, 0);  // giant clock
  lv_obj_set_style_transform_pivot_x(c->time, lv_pct(50), 0);  // scale about centre
  lv_obj_set_style_transform_pivot_y(c->time, lv_pct(50), 0);
  lv_obj_align(c->time, LV_ALIGN_CENTER, 0, -H * 0.06);

  c->date = makeLabel(page, &font_cjk_20, 0xB8C6D6, "");
  lv_obj_align(c->date, LV_ALIGN_CENTER, 0, H * 0.20);

  c->weather = makeLabel(page, &font_cjk_16, COL_TEAL, "");
  lv_obj_align(c->weather, LV_ALIGN_BOTTOM_MID, 0, -10);
  return c;
}

void update(void* vp, const AppState& s, bool) {
  Ctx* c = (Ctx*)vp;
  if (hkclock::syncState() == hkclock::Sync::NEVER) {
    lv_label_set_text(c->time, "--:--");
    lv_label_set_text(c->date, "等待對時");
    lv_label_set_text(c->weather, "");
    return;
  }
  hkclock::Local t = hkclock::now();
  lv_label_set_text_fmt(c->time, "%02u:%02u", (unsigned)t.hour, (unsigned)t.min);

  int y;
  unsigned mo, d;
  civil(t.days, y, mo, d);
  lv_label_set_text_fmt(c->date, "%u月%u日  星期%s", mo, d, kDow[t.dow % 7]);

  const WidgetEntry* w = s.widgets.find(proto::kCardWeather, 0);
  if (w && w->len >= 8)
    lv_label_set_text_fmt(c->weather, "%d\xC2\xB0  濕度 %u%%", (int)(int8_t)w->payload[0],
                          (unsigned)w->payload[1]);
  else
    lv_label_set_text(c->weather, "");
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardClockSkinDef = {proto::kCardClockSkin, true, "時鐘", "時鐘",
                                   create, update, destroy, /*fullscreen=*/true};

}  // namespace ui
