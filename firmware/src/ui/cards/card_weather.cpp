// 天氣 small card — HKO 現時天氣: big temp + max/min + RH + 最高優先警告.
// Payload (8B): i8 temp_c, u8 rh_pct, u8 hko_icon, u16 warn_mask, u8 uv_x10,
// i8 tmax, i8 tmin. No emoji — the baked CJK font has no emoji glyphs.
#include "../ui_internal.h"

namespace ui {
namespace {

// HKO icon code → short condition word (subset; unknown → blank)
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
    case 70: case 71: case 72: case 73: case 74: case 75: return "天晴";
    case 76: return "多雲";
    case 77: return "薄霧";
    case 83: return "霧";
    case 90: case 91: return "酷熱";
    case 92: case 93: return "寒冷";
    default: return "";
  }
}

// Highest-priority active warning from the mask (see docs/ble-protocol.md)
const char* warnWord(uint16_t m) {
  if (m & (1 << 4)) return "十號風球";
  if (m & (1 << 3)) return "九號風球";
  if (m & (1 << 2)) return "八號風球";
  if (m & (1 << 7)) return "黑雨";
  if (m & (1 << 6)) return "紅雨";
  if (m & (1 << 1)) return "三號風球";
  if (m & (1 << 5)) return "黃雨";
  if (m & (1 << 8)) return "雷暴警告";
  if (m & (1 << 11)) return "酷熱警告";
  if (m & (1 << 10)) return "寒冷警告";
  if (m & (1 << 0)) return "一號風球";
  if (m & (1 << 14)) return "水浸/山泥";
  if (m & (1 << 15)) return "地震報告";
  if (m) return "天氣警告";
  return "";
}

struct Ctx {
  uint8_t inst;
  lv_obj_t* temp;    // big current temp
  lv_obj_t* cond;    // condition word from icon
  lv_obj_t* range;   // tmax/tmin
  lv_obj_t* rh;      // humidity
  lv_obj_t* warn;    // active warning (amber)
};

void* create(lv_obj_t* card, uint8_t instance) {
  Ctx* c = new Ctx();
  c->inst = instance;

  lv_obj_t* title = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "天氣");
  lv_obj_set_pos(title, 10, 4);
  c->cond = makeLabel(card, &font_cjk_16, COL_TEXT, "");
  lv_obj_set_pos(c->cond, 10, 30);

  c->temp = makeLabel(card, &lv_font_montserrat_40, COL_TEXT_DIM, "--");
  lv_obj_align(c->temp, LV_ALIGN_RIGHT_MID, -12, 0);

  c->range = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "");
  lv_obj_set_pos(c->range, 96, 6);
  c->rh = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "");
  lv_obj_set_pos(c->rh, 96, 32);
  c->warn = makeLabel(card, &font_cjk_16, COL_AMBER, "");
  lv_obj_align(c->warn, LV_ALIGN_BOTTOM_LEFT, 10, -2);
  return c;
}

void update(void* vp, const AppState& s, bool) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* w = s.widgets.find(proto::kCardWeather, c->inst);
  if (!w || w->len < 8) {
    lv_label_set_text(c->temp, "--");
    lv_label_set_text(c->cond, "");
    lv_label_set_text(c->range, "");
    lv_label_set_text(c->rh, "");
    lv_label_set_text(c->warn, "");
    return;
  }
  int8_t temp = (int8_t)w->payload[0];
  uint8_t rh = w->payload[1];
  uint16_t warn = w->payload[3] | (w->payload[4] << 8);
  int8_t tmax = (int8_t)w->payload[6];
  int8_t tmin = (int8_t)w->payload[7];

  lv_label_set_text_fmt(c->temp, "%d\xC2\xB0", (int)temp);  // ° = U+00B0... use ·? montserrat has °
  lv_obj_set_style_text_color(c->temp, C(COL_TEXT), 0);
  lv_label_set_text(c->cond, iconWord(w->payload[2]));
  lv_label_set_text_fmt(c->range, "%d/%d", (int)tmax, (int)tmin);
  lv_label_set_text_fmt(c->rh, "%u%%", (unsigned)rh);
  lv_label_set_text(c->warn, warnWord(warn));
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardWeatherDef = {proto::kCardWeather, false, "天氣", "天氣",
                                 create, update, destroy};

}  // namespace ui
