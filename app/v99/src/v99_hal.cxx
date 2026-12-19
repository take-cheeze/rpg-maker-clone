// The RGSS display on the V99: the engine's compositor draws strips, copied
// into the firmware's framebuffer and sent once per frame.
#include "rgss_gfx_own.hxx"
#include "v99_lcd.hxx"
#include "wio.hxx"

#include <mruby.h>

void v99_lcd_push(int32_t, int32_t, int32_t, int32_t, const uint16_t*);

namespace {

constexpr int32_t kBufRows = 16;
uint16_t g_strip[320 * kBufRows];
constexpr uint32_t kRefreshMs = 33;

RgssOwnDisplay* g_disp = nullptr;

}  // namespace

bool wio_display_begin(int32_t hor_res, int32_t ver_res) {
  RgssOwnConfig c{};
  c.width = hor_res;
  c.height = ver_res;
  c.strip = g_strip;
  c.strip_px = sizeof(g_strip) / sizeof(g_strip[0]);
  c.flush = v99_lcd_push;
  c.tick_ms = v99_millis;
  c.delay_ms = v99_delay;
  c.refresh_period_ms = kRefreshMs;
  c.frame_done = v99_lcd_present;
  g_disp = rgss_own_display_create(&c);
  return g_disp != nullptr;
}

void wio_display_attach(mrb_state* M) {
  rgss_set_display(M, g_disp);
}

void wio_display_draw_every_frame() {
  if (g_disp)
    rgss_own_set_refresh_period(g_disp, 0);
}
