// 潮汐圖表 skin — a full-screen tide display: the next high and low tide (time +
// height) with a decorative sine wave. Reads the Tide widget (kCardTide inst 0):
// 2 × { u8 kind (0 high / 1 low), u16 min_of_day, u8 height_dm }. Native LVGL.
#include <math.h>

#include "../ui_internal.h"

namespace ui {
namespace {

constexpr uint32_t COL_WAVE = 0x1788AD;   // HKeToll secondary blue
constexpr uint32_t COL_HIGH = 0x34C759;
constexpr uint32_t COL_LOW = 0x5B9BF6;
constexpr int kPts = 48;

struct Event {
  lv_obj_t* label;   // 高潮 / 低潮
  lv_obj_t* time;    // HH:MM
  lv_obj_t* height;  // x.x m
};
struct Ctx {
  lv_obj_t* wave;
  lv_point_precise_t pts[kPts];
  Event ev[2];
};

void* create(lv_obj_t* page, uint8_t) {
  Ctx* c = new Ctx();
  int H = lv_obj_get_height(page);
  if (H <= 0) H = SCR_H;

  lv_obj_set_style_bg_color(page, C(0x081019), 0);
  lv_obj_set_style_bg_grad_color(page, C(0x0C1E2C), 0);
  lv_obj_set_style_bg_grad_dir(page, LV_GRAD_DIR_VER, 0);
  lv_obj_set_style_bg_opa(page, LV_OPA_COVER, 0);

  lv_obj_t* title = makeLabel(page, &font_cjk_20, 0xB8C6D6, "潮汐");
  lv_obj_set_pos(title, 14, 8);

  // Decorative sine wave across the lower half.
  const int midY = H * 0.60;
  const int amp = H * 0.14;
  for (int i = 0; i < kPts; i++) {
    float x = (float)i / (kPts - 1);
    c->pts[i].x = (lv_value_precise_t)(x * (SCR_W - 8) + 4);
    c->pts[i].y = (lv_value_precise_t)(midY - amp * sinf(x * 2.0f * (float)M_PI));
  }
  c->wave = lv_line_create(page);
  lv_line_set_points(c->wave, c->pts, kPts);
  lv_obj_set_style_line_color(c->wave, C(COL_WAVE), 0);
  lv_obj_set_style_line_width(c->wave, 3, 0);
  lv_obj_set_style_line_rounded(c->wave, true, 0);

  // Two event blocks, left (first) and right (second).
  for (int i = 0; i < 2; i++) {
    int x = (i == 0) ? 20 : SCR_W / 2 + 10;
    c->ev[i].label = makeLabel(page, &font_cjk_20, 0xF2F5F8, "");
    lv_obj_set_pos(c->ev[i].label, x, H * 0.16);
    c->ev[i].time = makeLabel(page, &lv_font_montserrat_28, 0xFFFFFF, "--:--");
    lv_obj_set_pos(c->ev[i].time, x, H * 0.16 + 26);
    c->ev[i].height = makeLabel(page, &font_cjk_16, 0x9FB3C4, "");
    lv_obj_set_pos(c->ev[i].height, x, H * 0.16 + 62);
  }
  return c;
}

void update(void* vp, const AppState& s, bool) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* w = s.widgets.find(proto::kCardTide, 0);
  for (int i = 0; i < 2; i++) {
    if (!w || w->len < (i + 1) * 4) {
      lv_label_set_text(c->ev[i].label, i == 0 ? "等待數據" : "");
      lv_label_set_text(c->ev[i].time, "--:--");
      lv_label_set_text(c->ev[i].height, "");
      continue;
    }
    uint8_t kind = w->payload[i * 4];
    uint16_t mod = w->payload[i * 4 + 1] | (w->payload[i * 4 + 2] << 8);
    uint8_t h = w->payload[i * 4 + 3];
    unsigned m = mod % 1440;
    // "明日" goes on the CJK label — the time uses the ASCII-only montserrat font.
    lv_label_set_text_fmt(c->ev[i].label, "%s%s", kind == 0 ? "高潮" : "低潮",
                          mod >= 1440 ? " 明日" : "");
    lv_obj_set_style_text_color(c->ev[i].label, C(kind == 0 ? COL_HIGH : COL_LOW), 0);
    lv_label_set_text_fmt(c->ev[i].time, "%02u:%02u", m / 60, m % 60);
    lv_label_set_text_fmt(c->ev[i].height, "%u.%u 米", h / 10, h % 10);
  }
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardTideSkinDef = {proto::kCardTideSkin, true, "潮汐", "潮汐",
                                  create, update, destroy, /*fullscreen=*/true};

}  // namespace ui
