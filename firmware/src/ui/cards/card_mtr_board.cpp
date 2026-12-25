// 港鐵月台 large card — an authentic Hong Kong MTR platform "Next Train" PIDS
// skin. Dark background, a line-coloured vertical bar + line name per row, the
// white destination (往X), and a large amber arrival time with a dim secondary,
// like the real platform passenger-information display. Aggregates up to 4
// transit instances (kCardTransit inst 0..3); the line colour rides in the
// transit flags byte's high nibble (see proto::kTransitLineShift). Native LVGL.
#include "../ui_internal.h"

namespace ui {
namespace {

// MTR PIDS palette
constexpr uint32_t SKIN_BG = 0x0D0D12;     // near-black platform panel
constexpr uint32_t SKIN_DEST = 0xF0F0F0;   // white destination
constexpr uint32_t SKIN_AMBER = 0xF5B733;  // arrival minutes (MTR amber)
constexpr uint32_t SKIN_DIM = 0x8E8E96;    // secondary / 分鐘 label
constexpr uint32_t SKIN_RED = 0xD60014;    // 下一班 header chip
constexpr uint32_t SKIN_DIV = 0x24242C;    // row divider

// Line index → {name, colour}. Order is the wire contract mirrored by iOS
// DashProtocol.mtrLineIndex — do NOT reorder without changing both sides.
struct Line {
  const char* name;
  uint32_t col;
};
constexpr Line kLines[] = {
    {"荃灣綫", 0xE2231A},   // 0 TWL red
    {"觀塘綫", 0x1BA13C},   // 1 KTL green
    {"港島綫", 0x007DC5},   // 2 ISL blue
    {"將軍澳綫", 0x7D499D}, // 3 TKL purple
    {"東涌綫", 0xF7943E},   // 4 TCL orange
    {"屯馬綫", 0x9C5A2E},   // 5 TML brown
    {"東鐵綫", 0x53B7E8},   // 6 EAL light blue
    {"南港島綫", 0xB5BD00}, // 7 SIL lime
    {"機場快綫", 0x00888A}, // 8 AEL teal
    {"迪士尼綫", 0xF173AC}, // 9 DRL pink
};
constexpr int kLineCount = (int)(sizeof(kLines) / sizeof(kLines[0]));

// 4 rows on a tall panel, 3 when short (small CYD, or a split half-height pane)
// so the text stays big. Based on the card's own height (differs from SCR_H
// when the page is split top/bottom).
inline int rowsForHeight(int h) { return (h >= 260) ? 4 : 3; }

struct Row {
  lv_obj_t* bar;    // line-colour vertical bar
  lv_obj_t* name;   // line name (in line colour)
  lv_obj_t* dest;   // white 往destination
  lv_obj_t* eta1;   // big amber minutes
  lv_obj_t* mins;   // 分鐘 label under eta1
  lv_obj_t* eta2;   // dim secondary minutes
  lv_obj_t* divider;
};

struct Ctx {
  int nRows;
  int base;  // first transit instance this pane reads (instance * 4)
  Row rows[4];
};

// "調景嶺往寶琳" → "往寶琳" (the destination is what matters on a platform).
// No 往 → whole label.
const char* towardOf(const char* label) {
  for (const char* p = label; *p; p++)
    if ((uint8_t)p[0] == 0xE5 && (uint8_t)p[1] == 0xBE && (uint8_t)p[2] == 0x80)
      return p;  // UTF-8 for 往
  return label;
}

void* create(lv_obj_t* page, uint8_t instance) {
  Ctx* c = new Ctx();
  c->base = instance * 4;  // top pane reads transit 0..3, bottom 4..7, etc.

  lv_obj_set_style_bg_color(page, C(SKIN_BG), 0);
  lv_obj_set_style_bg_opa(page, LV_OPA_COVER, 0);

  // The pane height: whole screen for a full page, half for a split page.
  // buildPages() runs lv_obj_update_layout() before create(), so get_height is
  // valid here; fall back to SCR_H just in case.
  int H = lv_obj_get_height(page);
  if (H <= 0) H = SCR_H;
  const int kRows = rowsForHeight(H);
  c->nRows = kRows;
  const int headerH = H / 9;

  // Red 「下一班 Next Train」chip, top-right. Needs ~190px for the text; on a
  // narrow portrait panel that won't fit a 2/5 chip, so span the full width.
  int hdrW = SCR_W * 2 / 5;
  if (hdrW < 190) hdrW = SCR_W;
  lv_obj_t* hdr = lv_obj_create(page);
  lv_obj_set_size(hdr, hdrW, headerH);
  lv_obj_set_pos(hdr, SCR_W - hdrW, 0);
  lv_obj_set_style_bg_color(hdr, C(SKIN_RED), 0);
  lv_obj_set_style_bg_opa(hdr, LV_OPA_COVER, 0);
  lv_obj_set_style_border_width(hdr, 0, 0);
  lv_obj_set_style_radius(hdr, 0, 0);
  lv_obj_set_style_pad_all(hdr, 0, 0);
  lv_obj_remove_flag(hdr, LV_OBJ_FLAG_SCROLLABLE);
  lv_obj_t* ht = makeLabel(hdr, &font_cjk_16, 0xFFFFFF, "下一班 Next Train");
  lv_obj_center(ht);

  const int topY = headerH;
  const int areaH = H - topY;
  const int rowH = areaH / kRows;
  const int minsCol = 96;  // width reserved on the right for the ETA numbers

  for (int i = 0; i < kRows; i++) {
    Row& r = c->rows[i];
    int y = topY + i * rowH;

    if (i > 0) {
      r.divider = lv_obj_create(page);
      lv_obj_set_size(r.divider, SCR_W - 16, 1);
      lv_obj_set_pos(r.divider, 8, y);
      lv_obj_set_style_bg_color(r.divider, C(SKIN_DIV), 0);
      lv_obj_set_style_bg_opa(r.divider, LV_OPA_COVER, 0);
      lv_obj_set_style_border_width(r.divider, 0, 0);
    }

    // Line-colour vertical bar on the far left.
    r.bar = lv_obj_create(page);
    lv_obj_set_size(r.bar, 8, rowH - 16);
    lv_obj_set_pos(r.bar, 8, y + 8);
    lv_obj_set_style_bg_opa(r.bar, LV_OPA_COVER, 0);
    lv_obj_set_style_border_width(r.bar, 0, 0);
    lv_obj_set_style_radius(r.bar, 3, 0);

    // Line name (colour) stacked over the white destination.
    r.name = makeLabel(page, &font_cjk_16, SKIN_DIM, "");
    lv_obj_set_pos(r.name, 26, y + rowH * 0.16);

    r.dest = makeLabel(page, &font_cjk_20, SKIN_DEST, "");
    lv_obj_set_pos(r.dest, 26, y + rowH * 0.50);
    lv_obj_set_width(r.dest, SCR_W - minsCol - 34);
    lv_label_set_long_mode(r.dest, LV_LABEL_LONG_DOT);

    // Big amber minutes + 分鐘 label; dim secondary above-right.
    r.eta1 = makeLabel(page, &lv_font_montserrat_40, SKIN_AMBER, "");
    lv_obj_align(r.eta1, LV_ALIGN_TOP_RIGHT, -(minsCol - 44), y + rowH * 0.06);

    r.mins = makeLabel(page, &font_cjk_16, SKIN_DIM, "");
    lv_obj_align(r.mins, LV_ALIGN_TOP_RIGHT, -(minsCol - 50), y + rowH * 0.58);

    r.eta2 = makeLabel(page, &lv_font_montserrat_20, SKIN_DIM, "");
    lv_obj_align(r.eta2, LV_ALIGN_TOP_RIGHT, -8, y + rowH * 0.12);
  }
  return c;
}

// eta1 big → number + 分鐘 label; sentinels render as words instead.
void setEta(Row& r, uint8_t v) {
  switch (v) {
    case proto::kEtaNA:
      lv_label_set_text(r.eta1, "");
      lv_label_set_text(r.mins, "");
      break;
    case proto::kEtaArriving:
      lv_obj_set_style_text_font(r.eta1, &font_cjk_20, 0);
      lv_label_set_text(r.eta1, "即將");
      lv_label_set_text(r.mins, "抵達");
      break;
    case proto::kEtaNoService:
      lv_obj_set_style_text_font(r.eta1, &font_cjk_16, 0);
      lv_label_set_text(r.eta1, "尾班");
      lv_label_set_text(r.mins, "已過");
      break;
    default:
      lv_obj_set_style_text_font(r.eta1, &lv_font_montserrat_40, 0);
      lv_label_set_text_fmt(r.eta1, "%u", (unsigned)v);
      lv_label_set_text(r.mins, "分鐘");
  }
}

void update(void* vp, const AppState& s, bool) {
  Ctx* c = (Ctx*)vp;
  for (int i = 0; i < c->nRows; i++) {
    Row& r = c->rows[i];
    const WidgetEntry* w = s.widgets.find(proto::kCardTransit, c->base + i);

    if (w && w->label[0] != '\0') {
      uint32_t col = SKIN_DIM;
      const char* name = "";
      if (w->len >= 4) {
        int idx = (w->payload[3] >> proto::kTransitLineShift) & proto::kTransitLineMask;
        if (idx < kLineCount) {
          col = kLines[idx].col;
          name = kLines[idx].name;
        }
      }
      lv_obj_set_style_bg_color(r.bar, C(col), 0);
      lv_obj_set_style_text_color(r.name, C(col), 0);
      lv_label_set_text(r.name, name);
      lv_label_set_text(r.dest, towardOf(w->label));
    } else {
      lv_obj_set_style_bg_color(r.bar, C(SKIN_DIV), 0);
      lv_label_set_text(r.name, "");
      lv_label_set_text(r.dest, "");
    }

    if (w && w->len >= 4) {
      setEta(r, w->payload[0]);
      if (w->payload[1] == proto::kEtaNA || w->payload[1] > 250)
        lv_label_set_text(r.eta2, "");
      else
        lv_label_set_text_fmt(r.eta2, "%u", (unsigned)w->payload[1]);
    } else {
      lv_label_set_text(r.eta1, "");
      lv_label_set_text(r.mins, "");
      lv_label_set_text(r.eta2, "");
    }
  }
}

void destroy(void* vp) { delete (Ctx*)vp; }

}  // namespace

const CardDef kCardMtrBoardDef = {proto::kCardMtrBoard, true, "港鐵月台", "月台",
                                  create, update, destroy, /*fullscreen=*/true};

}  // namespace ui
