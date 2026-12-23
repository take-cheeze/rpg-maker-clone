// The port's half of the compositor (mruby-rgss/src/gfx_own.cxx): the port
// lends it a strip of RGB565 pixels and a way to push a rectangle of them to
// its screen, and gets back the display to hand to rgss_set_display.
#pragma once

#include <cstddef>
#include <cstdint>

struct mrb_state;

// Pushes `px` (w x h RGB565, rows w apart) to the panel at (x, y). The strip
// is drawn into again once this returns.
typedef void (*RgssOwnFlush)(int32_t x,
                             int32_t y,
                             int32_t w,
                             int32_t h,
                             const uint16_t* px);

struct RgssOwnConfig {
  int32_t width, height;
  // At least `width` pixels; a strip is as many whole rows as fit.
  uint16_t* strip;
  size_t strip_px;
  RgssOwnFlush flush;
  uint32_t (*tick_ms)(void);
  void (*delay_ms)(uint32_t);
  // The least time between two draws; 0 draws on
  // every Graphics.update.
  uint32_t refresh_period_ms;
  // Optional. Called after the last flush of a draw that flushed anything: a
  // window presents its frame here.
  void (*frame_done)(void);
  // Optional. Called on every Graphics.update, drawn or not, before the
  // draw: a window drains its event queue here.
  void (*pump)(void);
  // Any change redraws the whole screen, one strip of it at a time, for a port
  // that only sends whole frames.
  bool full_refresh;
  // Optional. The port's own picture of the whole screen (RGB565, `width` a
  // row), for an engine that draws every pixel itself instead of through the
  // compositor (gfx::framebuffer); null when no frame is wanted now.
  // frame_done shows what was written.
  uint16_t* (*framebuffer)(void);
};

// The one display (a second call answers the first). The config is copied.
struct RgssOwnDisplay;
RgssOwnDisplay* rgss_own_display_create(const RgssOwnConfig* config);
void rgss_own_set_refresh_period(RgssOwnDisplay* d, uint32_t ms);
// Draws what changed now, whatever the refresh period says.
void rgss_own_draw_now(RgssOwnDisplay* d);
// The screen changes size; the strip is the port's for the new one (at least
// a row of it). Everything is drawn again.
void rgss_own_set_size(RgssOwnDisplay* d,
                       int32_t width,
                       int32_t height,
                       uint16_t* strip,
                       size_t strip_px);

extern "C" void rgss_set_display(mrb_state* M, RgssOwnDisplay* display);
