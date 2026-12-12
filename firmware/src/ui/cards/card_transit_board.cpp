// 巴士站牌 large card — an authentic Hong Kong KMB bus-pole arrival board skin.
// White background, red 「分鐘 min(s)」header, big black route numbers, big blue
// arrival minutes — like the real smart bus-stop pole display. Aggregates up to
// 4 transit instances (kCardTransit inst 0..3) that the phone assigns to this
// board. Native LVGL (no bitmap) so it fits both boards' flash.
#include "../ui_internal.h"

namespace ui {
namespace {

// KMB-pole palette
constexpr uint32_t SKIN_WHITE = 0xFFFFFF;
constexpr uint32_t SKIN_BLACK = 0x1A1A1A;
constexpr uint32_t SKIN_BLUE = 0x1E6EEB;   // arrival minutes
constexpr uint32_t SKIN_RED = 0xD60014;    // header block
constexpr uint32_t SKIN_GREY = 0x8A8A8A;   // destination / secondary
constexpr uint32_t SKIN_LINE = 0xDcDcDc;   // row divider

// 4 rows on a tall panel, 3 when short (small CYD, or a split half-height pane)
// so the text stays big. Based on the card's own height (which differs from
// SCR_H when the page is split top/bottom).
inline int rowsForHeight(int h) { return (h >= 260) ? 4 : 3; }

struct Row {
  lv_obj_t* route;   // big black route number (ASCII)
  lv_obj_t* dest;    // grey Chinese destination
  lv_obj_t* eta1;    // big blue minutes
  lv_obj_t* eta2;    // small grey secondary
  lv_obj_t* divider;
};

struct Ctx {
  lv_obj_t* header;  // red block
  int nRows;
  int base;          // first transit instance this pane reads (instance * 4)
  Row rows[4];
};

// "296D往粉嶺站" → route "296D" (leading ASCII) + dest "往粉嶺站".
void splitLabel(const char* label, char* route, size_t cap, const char** dest) {
  size_t i = 0;
  while (label[i] && i < cap - 1) {
    char c = label[i];
    bool ascii = (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z');
    if (!ascii) break;
    route[i] = c;
    i++;
  }
  route[i] = '\0';
  *dest = label + i;
}

void* create(lv_obj_t* page, uint8_t instance) {
  Ctx* c = new Ctx();
  c->base = instance * 4;  // top pane reads transit 0..3, bottom 4..7, etc.

  // Full-page white background (the skin owns its whole pane).
  lv_obj_set_style_bg_color(page, C(SKIN_WHITE), 0);
  lv_obj_set_style_bg_opa(page, LV_OPA_COVER, 0);

  // The pane height: the whole screen for a full page, or half for a split
  // page. buildPages() runs lv_obj_update_layout() before create(), so
  // get_height is valid here; fall back to SCR_H just in case.
  int H = lv_obj_get_height(page);
  if (H <= 0) H = SCR_H;
  const int kRows = rowsForHeight(H);
  c->nRows = kRows;
  const int headerH = H / 8;
  const int colW = SCR_W / 5;  // red minutes column on the right

  // Red 「分鐘 / min(s)」header block, top-right.
  c->header = lv_obj_create(page);
  lv_obj_set_size(c->header, colW, headerH);
  lv_obj_set_pos(c->header, SCR_W - colW, 0);
  lv_obj_set_style_bg_color(c->header, C(SKIN_RED), 0);
  lv_obj_set_style_bg_opa(c->header, LV_OPA_COVER, 0);
  lv_obj_set_style_border_width(c->header, 0, 0);
  lv_obj_set_style_radius(c->header, 0, 0);
  lv_obj_set_style_pad_all(c->header, 0, 0);
  lv_obj_remove_flag(c->header, LV_OBJ_FLAG_SCROLLABLE);
  lv_obj_t* hl = makeLabel(c->header, &font_cjk_16, SKIN_WHITE, "分鐘");
  lv_obj_align(hl, LV_ALIGN_TOP_MID, 0, 2);
  lv_obj_t* hl2 = makeLabel(c->header, &lv_font_montserrat_14, SKIN_WHITE, "min(s)");
  lv_obj_align(hl2, LV_ALIGN_BOTTOM_MID, 0, -2);

  const int topY = headerH;
  const int areaH = H - topY;
  const int rowH = areaH / kRows;

  for (int i = 0; i < kRows; i++) {
    Row& r = c->rows[i];
    int y = topY + i * rowH;

    if (i > 0) {
      r.divider = lv_obj_create(page);
      lv_obj_set_size(r.divider, SCR_W - 16, 1);
      lv_obj_set_pos(r.divider, 8, y);
      lv_obj_set_style_bg_color(r.divider, C(SKIN_LINE), 0);
      lv_obj_set_style_bg_opa(r.divider, LV_OPA_COVER, 0);
      lv_obj_set_style_border_width(r.divider, 0, 0);
    }

    // Route number + destination stack on the left; big blue minutes right.
    r.route = makeLabel(page, &lv_font_montserrat_28, SKIN_BLACK, "");
    lv_obj_set_pos(r.route, 10, y + rowH * 0.04);

    r.dest = makeLabel(page, &font_cjk_16, SKIN_GREY, "");
    lv_obj_set_pos(r.dest, 12, y + rowH * 0.55);
    lv_obj_set_width(r.dest, SCR_W - colW - 100);
    lv_label_set_long_mode(r.dest, LV_LABEL_LONG_DOT);

    r.eta1 = makeLabel(page, &lv_font_montserrat_40, SKIN_BLUE, "");
    lv_obj_align(r.eta1, LV_ALIGN_TOP_RIGHT, -(colW + 8), y + rowH * 0.10);

    r.eta2 = makeLabel(page, &lv_font_montserrat_20, SKIN_GREY, "");
    lv_obj_align(r.eta2, LV_ALIGN_TOP_RIGHT, -10, y + rowH * 0.18);
  }
  return c;
}

void setEta(lv_obj_t* lbl, uint8_t v, bool big) {
  switch (v) {
    case proto::kEtaNA: lv_label_set_text(lbl, big ? "" : ""); break;
    case proto::kEtaArriving:
      lv_obj_set_style_text_font(lbl, &font_cjk_20, 0);
      lv_label_set_text(lbl, "即到");
      break;
    case proto::kEtaNoService:
      lv_obj_set_style_text_font(lbl, &font_cjk_16, 0);
      lv_label_set_text(lbl, big ? "尾班" : "");
      break;
    default:
      lv_obj_set_style_text_font(lbl, big ? &lv_font_montserrat_40 : &lv_font_montserrat_20, 0);
      lv_label_set_text_fmt(lbl, "%u", (unsigned)v);
  }
}

void update(void* vp, const AppState& s, bool) {
  Ctx* c = (Ctx*)vp;
  for (int i = 0; i < c->nRows; i++) {
    Row& r = c->rows[i];
    const WidgetEntry* w = s.widgets.find(proto::kCardTransit, c->base + i);

    if (w && w->label[0] != '\0') {
      char route[8];
      const char* dest;
      splitLabel(w->label, route, sizeof(route), &dest);
      if (route[0] != '\0') {
        lv_obj_set_style_text_font(r.route, &lv_font_montserrat_28, 0);
        lv_label_set_text(r.route, route);
        lv_label_set_text(r.dest, dest);
      } else {
        lv_obj_set_style_text_font(r.route, &font_cjk_20, 0);
        lv_label_set_text(r.route, w->label);
        lv_label_set_text(r.dest, "");
      }
    } else {
      lv_label_set_text(r.route, "");
      lv_label_set_text(r.dest, "");
    }

    if (w && w->len >= 4) {
      setEta(r.eta1, w->payload[0], true);
      setEta(r.eta2, w->payload[1], false);
      lv_obj_set_style_text_color(r.eta1, C(SKIN_BLUE), 0);
    } else {
      lv_label_set_text(r.eta1, "");
      lv_label_set_text(r.eta2, "");
    }
  }
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardTransitBoardDef = {proto::kCardTransitBoard, true, "巴士站牌", "站牌",
                                      create, update, destroy, /*fullscreen=*/true};

}  // namespace ui
