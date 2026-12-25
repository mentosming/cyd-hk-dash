/**
 * LVGL 9 configuration for CYD-DASH.
 * Partial override file — anything not defined here takes the LVGL default
 * (lv_conf_internal.h). Included via LV_CONF_PATH.
 */
#ifndef LV_CONF_H
#define LV_CONF_H

#define LV_COLOR_DEPTH 16

/* CYD (no PSRAM): a modest fixed LVGL pool. S3 (BOARD_HAS_PSRAM): custom
 * allocator (src/ui/lv_mem_psram.cpp) that puts LVGL objects in PSRAM —
 * a fixed 56KB pool is exhausted by heavy multi-page / stacked-skin layouts
 * (LVGL's OOM assert halts the board), and plain CLIB malloc ate the INTERNAL
 * heap instead, starving WiFi/TLS ("記憶體不足" heap guard). PSRAM has 8MB. */
#ifdef BOARD_HAS_PSRAM
#define LV_USE_STDLIB_MALLOC LV_STDLIB_CUSTOM
#else
#define LV_MEM_SIZE (56 * 1024U)
#endif

#define LV_DEF_REFR_PERIOD 33

/* Fonts: Montserrat for digits/Latin, custom CJK subset compiled in src/ui/fonts */
#define LV_FONT_MONTSERRAT_14 1
#define LV_FONT_MONTSERRAT_20 1
#define LV_FONT_MONTSERRAT_28 1
#define LV_FONT_MONTSERRAT_40 1
#define LV_FONT_DEFAULT &lv_font_montserrat_14

/* Trim widgets we do not use */
#define LV_USE_ANIMIMG 0
#define LV_USE_CALENDAR 0
#define LV_USE_CANVAS 1  /* required by LV_USE_QRCODE */
#define LV_USE_CHART 0
#define LV_USE_CHECKBOX 0
#define LV_USE_DROPDOWN 0
#define LV_USE_IMAGEBUTTON 0
#define LV_USE_BUTTONMATRIX 1  /* required by LV_USE_KEYBOARD */
#define LV_USE_KEYBOARD 1      /* on-board WiFi password entry (settings) */
#define LV_USE_LED 0
#define LV_USE_LIST 1          /* WiFi SSID picker (settings) */
#define LV_USE_MENU 0
#define LV_USE_MSGBOX 0
#define LV_USE_ROLLER 0
#define LV_USE_SLIDER 0
#define LV_USE_SPINBOX 0
#define LV_USE_TABLE 0
#define LV_USE_TEXTAREA 1      /* WiFi password field (settings) */
#define LV_USE_TILEVIEW 0
#define LV_USE_WIN 0

#define LV_USE_THEME_DEFAULT 1
#define LV_THEME_DEFAULT_DARK 1

/* QR code widget for BLE pairing */
#define LV_USE_QRCODE 1

/* Serial screenshot (S3 only — needs PSRAM for the RGB565 snapshot buffer) */
#ifdef DASH_SCREENSHOT
#define LV_USE_SNAPSHOT 1
#endif

#define LV_USE_LOG 0

#endif /* LV_CONF_H */
