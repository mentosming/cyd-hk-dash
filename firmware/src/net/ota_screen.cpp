#include "ota_screen.h"

#include <lvgl.h>

#include "../ui/ui_internal.h"

namespace otascreen {
namespace {

lv_obj_t* g_status = nullptr;
lv_obj_t* g_bar = nullptr;
lv_obj_t* g_pct = nullptr;

}  // namespace

void show() {
  lv_obj_t* scr = lv_screen_active();
  lv_obj_set_style_bg_color(scr, ui::C(ui::COL_BG), 0);
  lv_obj_remove_flag(scr, LV_OBJ_FLAG_SCROLLABLE);

  lv_obj_t* title = ui::makeLabel(scr, &font_cjk_20, ui::COL_TEXT, "CYD-DASH 更新");
  lv_obj_align(title, LV_ALIGN_TOP_MID, 0, 48);

  g_status = ui::makeLabel(scr, &font_cjk_16, ui::COL_TEXT_DIM, "");
  lv_obj_align(g_status, LV_ALIGN_CENTER, 0, -14);

  g_bar = lv_bar_create(scr);
  lv_obj_set_size(g_bar, 240, 14);
  lv_obj_align(g_bar, LV_ALIGN_CENTER, 0, 22);
  lv_obj_set_style_bg_color(g_bar, ui::C(ui::COL_CARD), LV_PART_MAIN);
  lv_obj_set_style_bg_color(g_bar, ui::C(ui::COL_ETOLL), LV_PART_INDICATOR);
  lv_bar_set_range(g_bar, 0, 100);
  lv_bar_set_value(g_bar, 0, LV_ANIM_OFF);

  g_pct = ui::makeLabel(scr, &lv_font_montserrat_14, ui::COL_TEXT_DIM, "");
  lv_obj_align(g_pct, LV_ALIGN_CENTER, 0, 48);

  lv_obj_t* hint = ui::makeLabel(scr, &font_cjk_16, ui::COL_TEXT_DIM, "更新期間請勿斷電");
  lv_obj_align(hint, LV_ALIGN_BOTTOM_MID, 0, -20);

  lv_timer_handler();
}

void setStatus(const char* text) {
  if (!g_status) return;
  lv_label_set_text(g_status, text);
  lv_timer_handler();
}

void setProgress(uint8_t pct) {
  if (!g_bar) return;
  lv_bar_set_value(g_bar, pct, LV_ANIM_OFF);
  lv_label_set_text_fmt(g_pct, "%u%%", (unsigned)pct);
}

}  // namespace otascreen
