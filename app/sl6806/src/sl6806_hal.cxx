// The P20 Player's side of include/wio.hxx (the libmruby is the Wio build with
// RGSS_WIO_EXTERNAL_HAL): the panel, turned landscape, and the two volume keys
// plus the touch panel as the game's buttons.

#include <Arduino.h>
#include <mruby.h>

#include "gfx/Panel.h"
#include "gfx/font5x7.h"
#include "rgss_gfx_own.hxx"
#include "sl6806_adc.h"
#include "sl6806_padctl.h"
#include "sl6806_pwm.h"
#include "sl6806_stats.h"
#include "sl6806_touch.h"
#include "variant.h"
#include "wio.hxx"

extern "C" const sl6806_dcs_panel_t sl6806_p20_panel;

namespace {

// LANDSCAPE: MADCTL MV|MY turns the 240x296 portrait panel so the long side
// runs across; the controller RAM's 12-row offset becomes a column offset.
constexpr uint8_t kMadctlLandscape = 0xA0;
constexpr int32_t kPanelW = 296;
constexpr int32_t kPanelH = 240;
sl6806_dcs_panel_t g_panel;

// The game draws 320 wide; each row is narrowed to the panel's 296 by dropping
// every 40/3rd column.
constexpr int32_t kGameW = 320;
int16_t g_col_dst[kGameW + 1];

constexpr int32_t kBufRows = 16;
uint16_t g_buf[kGameW * kBufRows];
uint16_t g_out[kGameW * kBufRows];

constexpr uint32_t kRefreshMs = 33;

WioFlushHook g_hook = nullptr;
HalStats g_stats;
RgssOwnDisplay* g_disp = nullptr;

uint32_t tick_cb(void) {
  return millis();
}

void delay_cb(uint32_t ms) {
  delay(ms);
}

void panel_push(int32_t x,
                int32_t y,
                int32_t w,
                int32_t h,
                const uint16_t* px) {
  sl6806_dcs_flush(&g_panel, static_cast<int16_t>(x), static_cast<int16_t>(y),
                   static_cast<int16_t>(w), static_cast<int16_t>(h), px);
}

void push_rows(int32_t x, int32_t y, int32_t w, int32_t h, const uint16_t* px);

void push(int32_t x, int32_t y, int32_t w, int32_t h, const uint16_t* px) {
  static uint32_t draw_t0;
  const uint32_t t = millis();
  if (y == 0) {
    ++g_stats.draws;
    draw_t0 = t;
  }
  push_rows(x, y, w, h, px);
  const uint32_t end = millis();
  g_stats.flush_ms += end - t;
  if (y + h >= kPanelH)
    g_stats.draw_ms += end - draw_t0;
}

void push_rows(int32_t x, int32_t y, int32_t w, int32_t h, const uint16_t* px) {
  if (g_hook) {
    g_hook(x, y, w, h, px);
    return;
  }
  const int32_t x0 = g_col_dst[x];
  const int32_t x1 = g_col_dst[x + w];
  const int32_t ow = x1 - x0;
  if (ow <= 0)
    return;
  for (int32_t r = 0; r < h; ++r) {
    const uint16_t* src = px + r * w;
    uint16_t* dst = g_out + r * ow;
    for (int32_t c = 0; c < w; ++c) {
      const int32_t d = g_col_dst[x + c];
      if (d != g_col_dst[x + c + 1])
        dst[d - x0] = src[c];
    }
  }
  panel_push(x0, y, ow, h, g_out);
}

// Volume up confirms, volume down cancels (opens the menu).
uint64_t key_scan() {
  const int key = sl6806_key_decode(sl6806_adc_read(SL6806_KEY_ADC_CHANNEL));
  if (key == SL6806_KEY_VOL_UP)
    return 1ull << WIO_INPUT_C;
  if (key == SL6806_KEY_VOL_DOWN)
    return 1ull << WIO_INPUT_B;
  return 0;
}

// TOUCH_PAD: a finger away from the centre holds the direction it is in, one
// near the centre confirms. The controller reports portrait coordinates (x
// across the 240 side, y down the 296 one); turned landscape (MADCTL 0xA0),
// the game's x runs against the controller's y and the game's y with its x.
constexpr int kTouchCx = 120;
constexpr int kTouchCy = 143;
constexpr int kTouchDead = 30;

bool g_touch_ok = false;

uint64_t touch_scan() {
  SL6806Touch t;
  if (!g_touch_ok || !sl6806_touch_read(&t) || !t.down)
    return 0;
  const int gx = kTouchCy - t.y;
  const int gy = t.x - kTouchCx;
  const int ax = gx < 0 ? -gx : gx;
  const int ay = gy < 0 ? -gy : gy;
  if (ax < kTouchDead && ay < kTouchDead)
    return 1ull << WIO_INPUT_C;
  if (ax >= ay)
    return 1ull << (gx < 0 ? WIO_INPUT_LEFT : WIO_INPUT_RIGHT);
  return 1ull << (gy < 0 ? WIO_INPUT_UP : WIO_INPUT_DOWN);
}

}  // namespace

bool wio_display_begin(int32_t hor_res, int32_t ver_res) {
  sl6806_backlight_begin(100);
  if (!sl6806_panel_get() || sl6806_dcs_begin(&sl6806_p20_panel) != 0)
    return false;
  g_panel = sl6806_p20_panel;
  g_panel.width = kPanelW;
  g_panel.height = kPanelH;
  g_panel.x_offset = sl6806_p20_panel.y_offset;
  g_panel.y_offset = sl6806_p20_panel.x_offset;
  sl6806_lcd_bus()->command(0x36, &kMadctlLandscape, 1);
  for (int32_t c = 0; c <= kGameW; ++c)
    g_col_dst[c] = static_cast<int16_t>(c * kPanelW / kGameW);
  for (int32_t y = 0; y < kPanelH; y += kBufRows) {
    for (uint16_t& p : g_out)
      p = 0;
    panel_push(0, y, kPanelW, kBufRows, g_out);
  }
  RgssOwnConfig c{};
  c.width = hor_res;
  c.height = ver_res;
  c.strip = g_buf;
  c.strip_px = sizeof(g_buf) / sizeof(g_buf[0]);
  c.flush = push;
  c.tick_ms = tick_cb;
  c.delay_ms = delay_cb;
  c.refresh_period_ms = kRefreshMs;
  g_disp = rgss_own_display_create(&c);
  return g_disp != nullptr;
}

void wio_display_attach(mrb_state* M) {
  rgss_set_display(M, g_disp);
}

void wio_display_set_flush_hook(WioFlushHook hook) {
  g_hook = hook;
}

// The whole screen, drawn into `hook` instead of the panel.
void sl6806_display_capture(WioFlushHook hook) {
  if (!g_disp)
    return;
  const WioFlushHook saved = g_hook;
  g_hook = hook;
  // Setting the size it already has is how the compositor is told to draw
  // everything again.
  rgss_own_set_size(g_disp, kGameW, kPanelH, g_buf,
                    sizeof(g_buf) / sizeof(g_buf[0]));
  rgss_own_draw_now(g_disp);
  g_hook = saved;
}

// The compositor's node tree, one line per node.
void sl6806_display_dump(void (*line)(const char* text, void* ctx), void* ctx) {
  if (g_disp)
    rgss_own_dump(g_disp, line, ctx);
}

void wio_display_draw_every_frame(void) {
  if (g_disp)
    rgss_own_set_refresh_period(g_disp, 0);
}

// One line of the 5x7 font, centred on x over `pad` columns of black, in game
// coordinates.
// One line of the 5x7 font, centred on game column x over `pad` columns of
// black. Laid out and drawn in panel columns, not through push(): narrowing the
// line would drop columns out of the glyphs.
void wio_display_text(int32_t x,
                      int32_t y,
                      uint16_t rgb565,
                      int32_t pad,
                      const char* text) {
  constexpr int32_t kH = SL6806_FONT_HEIGHT + 1;
  int32_t n = 0;
  while (text[n])
    ++n;
  const int32_t tw = n * SL6806_FONT_ADVANCE;
  const int32_t want = pad > tw ? pad : tw;
  const int32_t w = want > kPanelW ? kPanelW : want;
  int32_t left = g_col_dst[x < 0 ? 0 : (x > kGameW ? kGameW : x)] - w / 2;
  if (left < 0)
    left = 0;
  if (left + w > kPanelW)
    left = kPanelW - w;
  const int32_t tx = (w - tw) / 2;
  for (int32_t i = 0; i < w * kH; ++i)
    g_buf[i] = 0;
  for (int32_t i = 0; i < n; ++i) {
    unsigned char ch = static_cast<unsigned char>(text[i]);
    if (ch < SL6806_FONT_FIRST || ch > SL6806_FONT_LAST)
      ch = '?';
    const uint8_t* g =
        &sl6806_font5x7[(ch - SL6806_FONT_FIRST) * SL6806_FONT_WIDTH];
    for (int32_t col = 0; col < SL6806_FONT_WIDTH; ++col) {
      const int32_t px = tx + i * SL6806_FONT_ADVANCE + col;
      if (px < 0 || px >= w)
        continue;
      for (int32_t row = 0; row < SL6806_FONT_HEIGHT; ++row)
        if ((g[col] >> row) & 1)
          g_buf[row * w + px] = rgb565;
    }
  }
  panel_push(left, y, w, kH, g_buf);
}

void wio_lcd_read(int32_t, int32_t, int32_t w, int32_t h, uint16_t* out) {
  for (int32_t i = 0; i < w * h; ++i)
    out[i] = 0;
}

void wio_input_init(void) {
  sl6806_pad_configure(SL6806_KEY_ADC_PAD);
  if (sl6806_adc_begin())
    sl6806_adc_channel(SL6806_KEY_ADC_CHANNEL, 1);
  uint8_t id = 0;
  g_touch_ok = sl6806_touch_begin(&id) != 0;
}

namespace {
constexpr uint32_t kRemoteMax = 32;  // LOWRAM has little room
RemoteKey g_remote[kRemoteMax];
uint32_t g_remote_head = 0, g_remote_count = 0, g_remote_left = 0;

// The queue's front, one scan's worth of it.
uint64_t remote_scan() {
  while (g_remote_count) {
    const RemoteKey& k = g_remote[g_remote_head];
    if (g_remote_left == 0)
      g_remote_left = k.frames;
    if (g_remote_left) {
      --g_remote_left;
      const uint64_t keys = k.keys;
      if (g_remote_left == 0) {
        g_remote_head = (g_remote_head + 1) % kRemoteMax;
        --g_remote_count;
      }
      return keys;
    }
    g_remote_head = (g_remote_head + 1) % kRemoteMax;  // a 0-frame entry
    --g_remote_count;
  }
  return 0;
}
}  // namespace

bool sl6806_remote_keys(const RemoteKey* keys, uint32_t n) {
  if (n > kRemoteMax - g_remote_count)
    return false;
  for (uint32_t i = 0; i < n; ++i)
    g_remote[(g_remote_head + g_remote_count + i) % kRemoteMax] = keys[i];
  g_remote_count += n;
  return true;
}

uint64_t wio_input_scan(void) {
  const uint32_t t = millis();
  const uint64_t keys = key_scan() | touch_scan() | remote_scan();
  g_stats.input_ms += millis() - t;
  return keys;
}

HalStats sl6806_hal_take_stats(void) {
  const HalStats s = g_stats;
  g_stats = HalStats{};
  return s;
}

bool sl6806_touch_ready(void) {
  return g_touch_ok;
}

// SRAM is 0x00800000..0x008FFFFF; the mask ROM sits below it and the XIP flash
// window above it, and nothing writes either while the engine runs.
extern "C" mrb_bool mrb_ro_data_p(const char* p) {
  const uintptr_t a = reinterpret_cast<uintptr_t>(p);
  return a < 0x00800000u || (a >= 0x00C00000u && a < 0x01000000u);
}
