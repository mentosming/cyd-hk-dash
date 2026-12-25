// 假期 small card — next public holiday (the M1 pilot consumer of the generic
// WidgetData TLV path). Payload: days_until u8 (0 today, 0xFF none in window),
// month u8, day u8, name_len u8, UTF-8 name (short statutory-holiday vocab).
#include "../ui_internal.h"

namespace ui {
namespace {

struct Ctx {
  uint8_t inst;
  lv_obj_t* name;   // holiday name
  lv_obj_t* date;   // M月D日
  lv_obj_t* days;   // big countdown
  lv_obj_t* suffix; // 日後 / blank
};

void* create(lv_obj_t* card, uint8_t instance) {
  Ctx* c = new Ctx();
  c->inst = instance;

  lv_obj_t* title = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "下個假期");
  lv_obj_set_pos(title, 10, 6);

  c->name = makeLabel(card, &font_cjk_20, COL_TEXT, "--");
  lv_obj_set_pos(c->name, 10, 26);
  lv_obj_set_width(c->name, 170);
  lv_label_set_long_mode(c->name, LV_LABEL_LONG_DOT);

  c->date = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "");
  lv_obj_align(c->date, LV_ALIGN_RIGHT_MID, -10, 14);

  c->days = makeLabel(card, &lv_font_montserrat_28, COL_ETOLL, "");
  lv_obj_align(c->days, LV_ALIGN_RIGHT_MID, -46, -10);

  c->suffix = makeLabel(card, &font_cjk_16, COL_TEXT_DIM, "");
  lv_obj_align(c->suffix, LV_ALIGN_RIGHT_MID, -10, -8);
  return c;
}

void update(void* vp, const AppState& s, bool) {
  Ctx* c = (Ctx*)vp;
  const WidgetEntry* w = s.widgets.find(proto::kCardHoliday, c->inst);
  if (!w || w->len < 4) {
    lv_label_set_text(c->name, "--");
    lv_label_set_text(c->date, "");
    lv_label_set_text(c->days, "");
    lv_label_set_text(c->suffix, "");
    return;
  }
  uint8_t daysUntil = w->payload[0];
  uint8_t month = w->payload[1];
  uint8_t day = w->payload[2];
  uint8_t nameLen = w->payload[3];
  if (nameLen > w->len - 4) nameLen = w->len - 4;

  char name[proto::kWidgetPayloadMax + 1];
  memcpy(name, w->payload + 4, nameLen);
  name[nameLen] = '\0';

  if (daysUntil == proto::kHolidayNone) {
    lv_label_set_text(c->name, "--");
    lv_label_set_text(c->date, "");
    lv_label_set_text(c->days, "");
    lv_label_set_text(c->suffix, "");
    return;
  }
  lv_label_set_text(c->name, name[0] ? name : "--");
  lv_label_set_text_fmt(c->date, "%u月%u日", (unsigned)month, (unsigned)day);
  if (daysUntil == 0) {
    lv_label_set_text(c->days, "");
    lv_obj_set_style_text_font(c->suffix, &font_cjk_20, 0);
    lv_obj_set_style_text_color(c->suffix, C(COL_ETOLL), 0);
    lv_label_set_text(c->suffix, "今日");
    lv_obj_align(c->suffix, LV_ALIGN_RIGHT_MID, -10, -8);
  } else {
    lv_label_set_text_fmt(c->days, "%u", (unsigned)daysUntil);
    lv_obj_set_style_text_font(c->suffix, &font_cjk_16, 0);
    lv_obj_set_style_text_color(c->suffix, C(COL_TEXT_DIM), 0);
    lv_label_set_text(c->suffix, "日後");
    lv_obj_align(c->days, LV_ALIGN_RIGHT_MID, -46, -10);
    lv_obj_align(c->suffix, LV_ALIGN_RIGHT_MID, -10, -8);
  }
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardHolidayDef = {proto::kCardHoliday, false, "公眾假期", "假期",
                                 create, update, destroy};

}  // namespace ui
