// LVGL custom allocator (LV_STDLIB_CUSTOM, S3/PSRAM builds only): serve LVGL
// allocations from PSRAM (8MB) with an internal-heap fallback, keeping the
// scarce internal DRAM free for WiFi / TLS / NimBLE. Mirrors the CLIB core
// (stdlib/clib/lv_mem_core_clib.c) with heap_caps routing.
#include <lvgl.h>

#if defined(BOARD_HAS_PSRAM) && LV_USE_STDLIB_MALLOC == LV_STDLIB_CUSTOM

#include <esp_heap_caps.h>

extern "C" {

void lv_mem_init(void) {}

void lv_mem_deinit(void) {}

lv_mem_pool_t lv_mem_add_pool(void*, size_t) { return nullptr; }

void lv_mem_remove_pool(lv_mem_pool_t) {}

void* lv_malloc_core(size_t size) {
  void* p = heap_caps_malloc(size, MALLOC_CAP_SPIRAM);
  return p ? p : malloc(size);  // PSRAM first, internal as a fallback
}

void* lv_realloc_core(void* p, size_t new_size) {
  void* np = heap_caps_realloc(p, new_size, MALLOC_CAP_SPIRAM);
  return np ? np : realloc(p, new_size);
}

void lv_free_core(void* p) { free(p); }

void lv_mem_monitor_core(lv_mem_monitor_t* mon) {
  lv_memset(mon, 0, sizeof(lv_mem_monitor_t));
  mon->total_size = heap_caps_get_total_size(MALLOC_CAP_SPIRAM);
  mon->free_size = heap_caps_get_free_size(MALLOC_CAP_SPIRAM);
  mon->free_biggest_size = heap_caps_get_largest_free_block(MALLOC_CAP_SPIRAM);
  if (mon->total_size > 0)
    mon->used_pct = 100 - (100 * mon->free_size) / mon->total_size;
}

lv_result_t lv_mem_test_core(void) { return LV_RESULT_OK; }

}  // extern "C"

#endif
