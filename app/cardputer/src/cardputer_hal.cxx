// include/wio.hxx on the Cardputer: the RGSS screen drawn onto the built-in
// 240x135 panel, narrowed and shortened (nearest rows and columns), or 1:1 onto
// TERM512's 320x240 one, and the keyboard as the game's buttons.

#include <string.h>

#include <mruby.h>

#ifdef C5_TOUCH_LCD28
#include "c5_board.h"
#endif
#include "cardputer_hw.h"
#include "cardputer_keys.h"
#include "cardputer_lcd.h"
#include "rgss_gfx_own.hxx"
#include "tiny_font.hxx"
#include "wio.hxx"

extern "C" uint32_t millis(void);
extern "C" void delay(uint32_t ms);

namespace {

constexpr int32_t kGameW = 320;
constexpr int32_t kGameH = 240;
constexpr int32_t kBufRows = 16;
constexpr uint32_t kRefreshMs = 33;

// The panel's row of `game` pixels takes the game row that starts its group;
// the other rows of a group are dropped.
int16_t g_col_dst[kGameW + 1];
int16_t g_row_dst[kGameH + 1];

uint16_t g_buf[kGameW * kBufRows];
// The panel's byte order: two strips of the output, one filled while the other
// is sent.
alignas(4) uint16_t g_out[2][kScreenW * kBufRows];
int g_next = 0;

WioFlushHook g_hook = nullptr;
RgssOwnDisplay* g_disp = nullptr;

uint32_t tick_cb(void) {
  return millis();
}

void delay_cb(uint32_t ms) {
  delay(ms);
}

inline uint16_t swap16(uint16_t v) {
  return static_cast<uint16_t>((v << 8) | (v >> 8));
}

void push(int32_t x, int32_t y, int32_t w, int32_t h, const uint16_t* px) {
  if (g_hook) {
    g_hook(x, y, w, h, px);
    return;
  }
  const int32_t x0 = g_col_dst[x];
  const int32_t ow = g_col_dst[x + w] - x0;
  const int32_t y0 = g_row_dst[y];
  const int32_t oh = g_row_dst[y + h] - y0;
  if (ow <= 0 || oh <= 0)
    return;
  // A strip is kBufRows game rows, so its output is never taller than that.
  int32_t orow = 0;
  for (int32_t r = 0; r < h && orow < oh; ++r) {
    if (g_row_dst[y + r + 1] == g_row_dst[y + r])
      continue;
    const uint16_t* src = px + r * w;
    uint16_t* dst = g_out[g_next] + orow * ow;
    for (int32_t c = 0; c < w; ++c)
      if (g_col_dst[x + c + 1] != g_col_dst[x + c])
        dst[g_col_dst[x + c] - x0] = swap16(src[c]);
    ++orow;
  }
#ifdef C5_TOUCH_LCD28
  c5_keys_overlay(x0, y0, ow, oh, g_out[g_next]);  // the panel is the view 1:1
#endif
  cardputer_lcd_window(x0, y0, ow, oh);  // waits for the strip before
  cardputer_lcd_queue(g_out[g_next], static_cast<size_t>(ow) * oh);
  g_next ^= 1;
}

void fill_black() {
  cardputer_lcd_wait();
  memset(g_out, 0, sizeof(g_out));
  for (int32_t y = 0; y < kScreenH; y += kBufRows) {
    const int32_t h = kScreenH - y < kBufRows ? kScreenH - y : kBufRows;
    cardputer_lcd_window(0, y, kScreenW, h);
    cardputer_lcd_write(g_out[0], static_cast<size_t>(kScreenW) * h);
  }
}

}  // namespace

bool wio_display_begin(int32_t hor_res, int32_t ver_res) {
  if (hor_res != kGameW || ver_res != kGameH || !cardputer_lcd_begin())
    return false;
  // g_col_dst[c] is the panel column the game's column c lands on; equal
  // neighbours are the dropped ones.
  for (int32_t c = 0; c <= kGameW; ++c)
    g_col_dst[c] = static_cast<int16_t>(c * kScreenW / kGameW);
  for (int32_t r = 0; r <= kGameH; ++r)
    g_row_dst[r] = static_cast<int16_t>(r * kScreenH / kGameH);
  fill_black();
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

void wio_display_draw_every_frame(void) {
  if (g_disp)
    rgss_own_set_refresh_period(g_disp, 0);
}

// Status text for a firmware that runs no game: tiny_font's few glyphs (digits
// and a handful of letters, a box for the rest), in panel pixels; the full text
// goes to the log as well (cardputer_main.cxx).
void wio_display_text(int32_t x,
                      int32_t y,
                      uint16_t rgb565,
                      int32_t pad,
                      const char* text) {
  const int32_t n = static_cast<int32_t>(strlen(text));
  const int32_t tw = n * tiny_font::kCellW;
  int32_t w = pad * kScreenW / kGameW;
  if (w < tw)
    w = tw;
  if (w > kScreenW)
    w = kScreenW;
  constexpr int32_t kH = tiny_font::kCellH;
  int32_t left = x * kScreenW / kGameW - w / 2;
  if (left < 0)
    left = 0;
  if (left + w > kScreenW)
    left = kScreenW - w;
  const int32_t top = y * kScreenH / kGameH;
  if (top + kH > kScreenH ||
      w * kH > static_cast<int32_t>(sizeof(g_out[0]) / 2))
    return;
  cardputer_lcd_wait();
  memset(g_out[0], 0, static_cast<size_t>(w) * kH * 2);
  const int32_t tx = (w - tw) / 2;
  for (int32_t i = 0; i < n; ++i) {
    const char* const* rows = tiny_font::glyph(text[i]);
    if (!rows && text[i] == ' ')
      continue;
    for (int32_t gy = 0; gy < 7; ++gy)
      for (int32_t gx = 0; gx < 5; ++gx) {
        const bool lit = rows ? rows[gy][gx] == '#'
                              : (gx == 0 || gx == 4 || gy == 0 || gy == 6);
        if (lit)
          g_out[0][gy * w + tx + i * tiny_font::kCellW + gx] = swap16(rgb565);
      }
  }
  cardputer_lcd_window(left, top, w, kH);
  cardputer_lcd_write(g_out[0], static_cast<size_t>(w) * kH);
}

void wio_lcd_read(int32_t, int32_t, int32_t w, int32_t h, uint16_t* out) {
  memset(out, 0, static_cast<size_t>(w) * h * 2);
}

void wio_input_init(void) {
  cardputer_keys_begin();
}

uint64_t wio_input_scan(void) {
  return cardputer_keys_scan();
}
