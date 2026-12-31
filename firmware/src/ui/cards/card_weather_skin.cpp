// 天氣全屏 skin — a full-screen weather display: sky gradient, a big current
// temperature, the condition word, an amber warning chip, and a footer row of
// high/low · humidity · UV. Reads the Weather widget (kCardWeather inst 0),
// which the phone pushes or (home mode) the board fetches itself. Native LVGL.
#include "../ui_internal.h"

namespace ui {
namespace {

// HKO icon code → short condition word (subset; mirrors card_weather.cpp).
const char* iconWord(uint8_t icon) {
  switch (icon) {
    case 50: return "天晴";
    case 51: case 52: return "間晴";
    case 53: case 54: return "晴驟雨";
    case 60: return "多雲";
    case 61: return "密雲";
    case 62: return "微雨";
    case 63: return "有雨";
    case 64: return "大雨";
    case 65: return "雷暴";
    case 76: return "多雲";
    case 77: return "薄霧";
    case 83: return "霧";
    case 90: case 91: return "酷熱";
    case 92: case 93: return "寒冷";
    default: return "";
  }
}
const char* warnWord(uint16_t m) {
  if (m & (1 << 4)) return "十號風球";
  if (m & (1 << 3)) return "九號風球";
  if (m & (1 << 2)) return "八號風球";
  if (m & (1 << 7)) return "黑色暴雨";
  if (m & (1 << 6)) return "紅色暴雨";
  if (m & (1 << 1)) return "三號風球";
  if (m & (1 << 5)) return "黃色暴雨";
  if (m & (1 << 8)) return "雷暴警告";
  if (m & (1 << 11)) return "酷熱天氣";
  if (m & (1 << 10)) return "寒冷天氣";
  if (m & (1 << 0)) return "一號風球";
  if (m) return "天氣警告";
  return "";
}

constexpr uint32_t SKY_TOP = 0x1B3A5B;   // dusk blue
constexpr uint32_t SKY_BOT = 0x0A131E;   // near-black

struct Ctx {
  uint8_t inst;
  lv_obj_t* cond;
  lv_obj_t* temp;
  lv_obj_t* deg;
  lv_obj_t* warn;
  lv_obj_t* range;
  lv_obj_t* rh;
  lv_obj_t* uv;
};

void* create(lv_obj_t* page, uint8_t instance) {
  Ctx* c = new Ctx();
  c->inst = instance;
  int H = lv_obj_get_height(page);
  if (H <= 0) H = SCR_H;

  // Vertical sky gradient background.
  lv_obj_set_style_bg_color(page, C(SKY_TOP), 0);
  lv_obj_set_style_bg_grad_color(page, C(SKY_BOT), 0);
  lv_obj_set_style_bg_grad_dir(page, LV_GRAD_DIR_VER, 0);
  lv_obj_set_style_bg_opa(page, LV_OPA_COVER, 0);

  c->cond = makeLabel(page, &font_cjk_20, 0xDCE6F0, "");
  lv_obj_align(c->cond, LV_ALIGN_TOP_MID, 0, H * 0.10);

  // Big temperature, centred; the ° sits at the top-right of the digits.
  c->temp = makeLabel(page, &lv_font_montserrat_40, 0xFFFFFF, "--");
  lv_obj_align(c->temp, LV_ALIGN_CENTER, -10, -H * 0.02);
  lv_obj_set_style_transform_scale(c->temp, 640, 0);  // ~2.5× → giant temp
  c->deg = makeLabel(page, &lv_font_montserrat_28, 0xFFFFFF, "\xC2\xB0");
  lv_obj_align_to(c->deg, c->temp, LV_ALIGN_OUT_RIGHT_TOP, 40, -6);

  c->warn = makeLabel(page, &font_cjk_16, 0xFFFFFF, "");
  lv_obj_align(c->warn, LV_ALIGN_TOP_RIGHT, -10, 8);

  // Footer: high/low · humidity · UV.
  const int fy = H - 30;
  c->range = makeLabel(page, &font_cjk_16, 0xB8C6D6, "");
  lv_obj_set_pos(c->range, 14, fy);
  c->rh = makeLabel(page, &font_cjk_16, 0xB8C6D6, "");
  lv_obj_align(c->rh, LV_ALIGN_TOP_MID, 0, fy);
  c->uv = makeLabel(page, &font_cjk_16, 0xB8C6D6, "");
  lv_obj_align(c->uv, LV_ALIGN_TOP_RIGHT, -14, fy);
  return c;
}

void update(void* vp, const AppState& s, bool) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* w = s.widgets.find(proto::kCardWeather, c->inst);
  if (!w || w->len < 8) {
    lv_label_set_text(c->temp, "--");
    lv_label_set_text(c->cond, "等待數據");
    lv_label_set_text(c->warn, "");
    lv_label_set_text(c->range, "");
    lv_label_set_text(c->rh, "");
    lv_label_set_text(c->uv, "");
    return;
  }
  int8_t temp = (int8_t)w->payload[0];
  uint8_t rh = w->payload[1];
  uint16_t warn = w->payload[3] | (w->payload[4] << 8);
  uint8_t uvx10 = w->payload[5];
  int8_t tmax = (int8_t)w->payload[6];
  int8_t tmin = (int8_t)w->payload[7];

  lv_label_set_text_fmt(c->temp, "%d", (int)temp);
  lv_obj_align_to(c->deg, c->temp, LV_ALIGN_OUT_RIGHT_TOP, 40, -6);
  lv_label_set_text(c->cond, iconWord(w->payload[2]));

  const char* wm = warnWord(warn);
  lv_label_set_text(c->warn, wm);
  lv_obj_set_style_bg_color(c->warn, C(COL_AMBER), 0);
  lv_obj_set_style_bg_opa(c->warn, wm[0] ? LV_OPA_COVER : LV_OPA_TRANSP, 0);
  lv_obj_set_style_text_color(c->warn, C(wm[0] ? 0x201800 : 0xFFFFFF), 0);
  lv_obj_set_style_pad_hor(c->warn, 6, 0);
  lv_obj_set_style_pad_ver(c->warn, 2, 0);
  lv_obj_set_style_radius(c->warn, 4, 0);

  lv_label_set_text_fmt(c->range, "高 %d\xC2\xB0  低 %d\xC2\xB0", (int)tmax, (int)tmin);
  lv_label_set_text_fmt(c->rh, "濕度 %u%%", (unsigned)rh);
  if (uvx10 == 0xFF)
    lv_label_set_text(c->uv, "");
  else
    lv_label_set_text_fmt(c->uv, "UV %u.%u", uvx10 / 10, uvx10 % 10);
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardWeatherSkinDef = {proto::kCardWeatherSkin, true, "天氣", "天氣",
                                     create, update, destroy, /*fullscreen=*/true};

}  // namespace ui
