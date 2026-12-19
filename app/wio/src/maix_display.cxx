// Maix Amigo display HAL (PlatformIO side).
//
// Stands up the own compositor's display over the board's TFT through
// Maixduino's Sipeed_ST7789 driver (SPI0): a full-frame RGB565 buffer from the
// newlib heap, redrawn whole on any change and pushed in bands. Unlike the
// Wio Terminal's strips (forced by 192 KB SRAM), a full 320x240 frame is
// 150 KB -- affordable on this board's 8 MB SRAM and much simpler to reason
// about. The clock is millis()/delay().
//
// RGSS::Graphics.width/height (and every game's own coordinate math) come
// straight from the display's resolution, so it stays RPG2k's real
// native 320x240 -- matching the PSP port's own documented rule (app/psp/
// main.cxx's file comment): making it bigger to fill more of the panel
// would silently distort every game's own on-screen layout, not just show
// more of it. What DOES need to match the real panel is where that 320x240
// canvas lands: confirmed on real hardware (not just under Renode, which
// only ever proved the raw byte stream, never on-panel placement) that an
// un-offset flush draws into the panel's top-left corner, small relative
// to its real (3.5", nominal 320x480 portrait) size -- so flush below
// centers the canvas inside the panel's post-rotation landscape extent
// (480x320, portrait transposed by the display direction's MV bit) instead of
// anchoring at (0,0), and maix_display_create clears the whole panel once
// so the letterboxed margin is black, not whatever was left over from
// before this firmware ran. The exact 480x320 figure is inferred from the
// portrait spec plus the rotation, not independently measured -- if the
// margins look wrong (cut off on one edge, too much on another), that is
// the exact place to correct.
//
// Deliberately PIO-side (not in libmruby.a): needs Arduino/SPI/LCD headers
// that the rake cross-build never sees, so nothing here pays the
// RGSS_WIO_ARDUINO_INCLUDES price the wio.cxx HAL does. The mruby side needs
// no counterpart: lib.cxx already reaches the injected display through
// rgss_set_display.

#include "maix.hxx"

#include <cstdlib>

#include <Arduino.h>
#include <SPI.h>
#include <Sipeed_ST7789.h>
#include <string.h>
#ifdef MAIX_FLUSH_ON_CORE1
#include <bsp.h>
#include <sleep.h>
#endif

// lcd_set_direction (the driver's C core, lcd.h, extern "C" itself) to
// override the direction begin() installs -- see maix_display_create.
#include <lcd.h>
// Raw panel command + area/window primitives for the banded flush below.
#include <st7789.h>

// Byte-swap a pixel for the panel's big-endian 16-bit frames (same as the
// driver's own lcd_draw_picture does per pixel).
#define MAIX_SWAP_16(x) \
  ((uint16_t)(((uint16_t)(x) >> 8 & 0xff) | ((uint16_t)(x) << 8)))

// MAIX_LCD_PLAIN_565: an Amigo panel that reads the two bytes of a pixel the
// other way round, so it takes pixels unswapped and needs MADCTL's colour
// order bit for red to stay red. maix-smoke's decoder expects the swapped form.
#ifdef MAIX_LCD_PLAIN_565
#define MAIX_WIRE(x) ((uint16_t)(x))
#define MAIX_DIRECTION static_cast<lcd_dir_t>(DIR_YX_RLUD | 0x08)
#else
#define MAIX_WIRE(x) MAIX_SWAP_16(x)
#define MAIX_DIRECTION DIR_YX_RLUD
#endif

// Flush in four quarter-frame bands, each a single area-setup plus one
// data DMA mirroring the hardware probe's band shape that lands uniformly
// on real silicon: single medium writes land, while one giant 38400-word
// DMA truncates and many back-to-back small DMAs alternate-drop. Pair-wise
// pixel order matches the driver's own copy loop exactly.
#define MAIX_FLUSH_QUARTERS 4

// Scratch for one quarter band max (320x60 px RGB565).
static uint16_t s_flush_band[320 * 60];

// The panel's real landscape extent (post-rotation) and the offset that
// centers RPG2k's fixed 320x240 canvas inside it -- see the file header
// comment above for where these numbers come from and their confidence
// level.
constexpr int32_t kPanelW = 480;
constexpr int32_t kPanelH = 320;
constexpr int32_t kOffsetX = (kPanelW - 320) / 2;
constexpr int32_t kOffsetY = (kPanelH - 240) / 2;

namespace {

// MUST be SPI0 for the Maix series on-board LCD (per the driver's own
// basic_display example); the LCD pins (CS 36 / RST 37 / DC 38) match the
// driver's defaults, same as app/wio/src/maix_amigo_main.cxx. The TF card
// (maix_tf_sd.h) is on the independent SPI1, per the official schematic --
// no bus sharing with the LCD to arbitrate.
SPIClass g_spi(SPI0);
Sipeed_ST7789 g_lcd(320, 480, g_spi);

uint32_t tick_cb(void) {
  return millis();
}

void delay_cb(uint32_t ms) {
  delay(ms);
}

void push(int32_t x, int32_t y, int32_t w, int32_t h, const uint16_t* px) {
  const uint16_t* src = px;
  if (((uint32_t)(w * h) & 1u) != 0u) {
    // Odd pixel count: the pair-wise copy below can't cover the tail --
    // fall back to the driver's own (Renode-proven) helper.
    g_lcd.drawImage(static_cast<uint16_t>(x + kOffsetX),
                    static_cast<uint16_t>(y + kOffsetY),
                    static_cast<uint16_t>(w), static_cast<uint16_t>(h),
                    const_cast<uint16_t*>(px));
    return;
  }
  for (int q = 0; q < MAIX_FLUSH_QUARTERS; ++q) {
    const int32_t y0 = (h * q) / MAIX_FLUSH_QUARTERS;
    const int32_t y1 = (h * (q + 1)) / MAIX_FLUSH_QUARTERS;
    const int32_t rows = y1 - y0;
    // Pair-wise pixel order, matching the driver's own lcd_draw_picture()
    // (Sipeed_ST7789/lcd.c) exactly -- its g_lcd_display_buff[i] =
    // SWAP_16(*(p+1)); g_lcd_display_buff[i+1] = SWAP_16(*(p)); is the same
    // shape. That function pairs this with tft_write_word (32-bit,
    // SPI_TRANS_INT), which is why this does too: tft_write_half (16-bit,
    // SPI_TRANS_SHORT) mallocs a fresh widening buffer on *every single
    // call* with no null-check (framework-maixduino's spi.c,
    // spi_send_data_normal_dma) -- confirmed on real hardware to crash hard
    // (a fault store through the null pointer malloc returned) once enough
    // flushes have run to exhaust/fragment the heap, reproduced twice with
    // an identical crash address. tft_write_word takes the buffer directly,
    // no allocation at all.
    for (int32_t i = 0; i < w * rows; i += 2) {
      const uint32_t s = (uint32_t)(y0 * w) + (uint32_t)i;
      s_flush_band[i] = MAIX_WIRE(src[s + 1]);
      s_flush_band[i + 1] = MAIX_WIRE(src[s]);
    }
    lcd_set_area((uint16_t)(x + kOffsetX), (uint16_t)(y + y0 + kOffsetY),
                 (uint16_t)(x + w - 1 + kOffsetX),
                 (uint16_t)(y + y1 - 1 + kOffsetY));
    tft_write_word(reinterpret_cast<uint32_t*>(s_flush_band),
                   (uint32_t)(w * rows) / 2);
    usleep(5000);
  }
  lcd_set_direction(MAIX_DIRECTION);
  tft_write_command(INVERSION_DISPALY_ON);
}

#ifdef MAIX_FLUSH_ON_CORE1
// FLUSH_CORE1: core 0 copies the finished frame and goes on with the game;
// core 1, which runs nothing else, sends the copy to the panel. Only core 1
// touches the panel while g_pending is set.
static uint16_t s_frame[320 * 240];
int32_t g_area[4];
volatile bool g_pending = false;

// maix_audio.cxx's, in the firmwares that link it.
extern "C" __attribute__((weak)) void maix_audio_core1_poll(void);

int push_core1(void*) {
  for (;;) {
    while (!g_pending) {
      if (maix_audio_core1_poll)
        maix_audio_core1_poll();
      usleep(200);
    }
    __sync_synchronize();
    push(g_area[0], g_area[1], g_area[2], g_area[3], s_frame);
    __sync_synchronize();
    g_pending = false;
  }
  return 0;
}

void panel_wait() {
  while (g_pending)
    usleep(100);
  __sync_synchronize();
}

void flush(int32_t x, int32_t y, int32_t w, int32_t h, const uint16_t* px) {
  panel_wait();
  memcpy(s_frame, px, static_cast<size_t>(w) * h * sizeof(uint16_t));
  g_area[0] = x;
  g_area[1] = y;
  g_area[2] = w;
  g_area[3] = h;
  __sync_synchronize();
  g_pending = true;
}
#else
void panel_wait() {}
void flush(int32_t x, int32_t y, int32_t w, int32_t h, const uint16_t* px) {
  push(x, y, w, h, px);
}
#endif

// Fills the whole physical panel with one RGB565 color, already in wire
// byte order (MAIX_SWAP_16'd, matching what flush sends for real
// content). Reuses s_flush_band -- sized for a 320x60 band, i.e. exactly
// 40 full-width (kPanelW) rows, so kPanelH/40 chunks cover it exactly.
// tft_write_word, not tft_write_half -- see flush's own comment on why
// (a malloc with no null-check on every tft_write_half call). Every pixel
// here is the same value, so pairing two into one 32-bit word needs no
// swap: both halves are identical either way.
void fill_panel(uint16_t wire_color) {
  constexpr int32_t kRowsPerChunk =
      static_cast<int32_t>(sizeof(s_flush_band) / sizeof(s_flush_band[0])) /
      kPanelW;
  static_assert(kPanelH % kRowsPerChunk == 0,
                "fill_panel chunk size must divide kPanelH evenly");
  for (int i = 0; i < kPanelW * kRowsPerChunk; ++i)
    s_flush_band[i] = wire_color;
  for (int32_t y = 0; y < kPanelH; y += kRowsPerChunk) {
    lcd_set_area(0, static_cast<uint16_t>(y),
                 static_cast<uint16_t>(kPanelW - 1),
                 static_cast<uint16_t>(y + kRowsPerChunk - 1));
    tft_write_word(reinterpret_cast<uint32_t*>(s_flush_band),
                   static_cast<uint32_t>(kPanelW * kRowsPerChunk) / 2);
  }
}

// Clears the whole physical panel black, once, before the game ever draws
// anything: RPG2k's canvas only covers the centered kOffsetX/kOffsetY
// region of it (see the file header comment), so without this the margin
// shows whatever was left over from a previous firmware run or the
// panel's own power-on state instead of a clean letterbox.
void clear_panel(void) {
  fill_panel(0);
}

}  // namespace

// Blits a small RGB565 buffer (native order -- this swaps each pixel
// itself, same as flush) directly to panel coordinates (x,y)-(x+w-1,y+h-1).
// For content living outside the game canvas's own kOffsetX/kOffsetY window
// -- the gamepad overlay, drawn in the panel's margins so it never covers the
// game's own screen (see maix_gamepad.cxx).
// w*h must fit in one s_flush_band-sized chunk (320*60 = 19200 px); every
// caller today is a single D-pad cell or button, at most ~3,700 px, so
// this clips (rather than corrupts memory) instead of chunking a case
// that has never actually come up. Declared in maix.hxx.
//
// tft_write_word, not tft_write_half -- see flush's own comment on why
// (a malloc with no null-check on every tft_write_half call). Pairs two
// pixels per 32-bit word, same pair-wise order as lcd_draw_picture's own
// reference implementation. w*h is odd for every caller today (a 25x25
// D-pad cell, a (2r+1)x(2r+1) circle bounding box) -- rather than resize
// every shape to force an even count, the trailing pixel is just dropped:
// it is always the buffer's last element, the bottom-right corner of an
// outline shape's bounding box, which every caller here leaves as
// background (never actually drawn on), so there is nothing to lose.
void maix_panel_blit(int32_t x,
                     int32_t y,
                     int32_t w,
                     int32_t h,
                     const uint16_t* pixels) {
  panel_wait();
  const int32_t count = w * h;
  constexpr int32_t kMaxCount =
      static_cast<int32_t>(sizeof(s_flush_band) / sizeof(s_flush_band[0]));
  if (count <= 0 || count > kMaxCount)
    return;
  const int32_t pairs = count / 2;
  for (int32_t i = 0; i < pairs; ++i) {
    s_flush_band[2 * i] = MAIX_WIRE(pixels[2 * i + 1]);
    s_flush_band[2 * i + 1] = MAIX_WIRE(pixels[2 * i]);
  }
  if (pairs == 0)
    return;
  lcd_set_area(static_cast<uint16_t>(x), static_cast<uint16_t>(y),
               static_cast<uint16_t>(x + w - 1),
               static_cast<uint16_t>(y + h - 1));
  tft_write_word(reinterpret_cast<uint32_t*>(s_flush_band),
                 static_cast<uint32_t>(pairs));
}

// Visible to the boot smoke's diagnostics (maix_rgss_boot_main.cxx reads
// back the first rendered word to tell a render problem from a flush
// problem while this HAL is being brought up). Declared in maix.hxx.
uint16_t* g_maix_framebuffer = nullptr;
namespace {
int32_t g_w = 0, g_h = 0;
}  // namespace

RgssOwnDisplay* maix_display_create(int32_t hor_res, int32_t ver_res) {
  g_lcd.begin();
  // DIR_YX_RLUD (MADCTL 0x20: MY=0, MX=0, MV=1 -- transpose for landscape,
  // neither axis mirrored): confirmed on real hardware with a photo of the
  // actual title screen. begin()'s own default (DIR_YX_RLDU, MY=1) was
  // separately confirmed left-right mirrored on this panel by an earlier,
  // simpler test (P0's own boot-time text, drawn through the driver's high-
  // level helpers, a different code path from this file's banded flush +
  // panel-centering); that earlier test's own fix, DIR_YX_LRDU (only MX
  // flipped from the default), turned out to still be 180 off *on this
  // code path* -- readable only if the whole photographed screen is
  // rotated upside-down, both axes wrong, not just one -- found by cycling
  // all four DIR_YX_* directions on an already-rendered frame and
  // photographing each. Revisit if a panel revision shows otherwise.
  // INVERSION_DISPALY_ON, not OFF: confirmed on real hardware with a
  // labeled full-palette probe (black/white/gray50/red/green/blue/teal, in
  // turn, under each setting back to back) that ON is the one where every
  // color reads correctly -- most tellingly gray50 (a 50% RGB565 gray,
  // R=16/G=32/B=16) actually looks gray under ON, where OFF collapsed it
  // (and the game's own teal background) toward black. An earlier revision
  // had this backwards (OFF), from a probe that only ever checked a few
  // colors, none of them a midtone.
  lcd_set_direction(MAIX_DIRECTION);
  tft_write_command(INVERSION_DISPALY_ON);
  clear_panel();
  const size_t px_count =
      static_cast<size_t>(hor_res) * static_cast<size_t>(ver_res);
  uint16_t* frame =
      static_cast<uint16_t*>(std::malloc(px_count * sizeof(uint16_t)));
  if (!frame)
    return nullptr;
  g_maix_framebuffer = frame;
  g_w = hor_res;
  g_h = ver_res;

  // The whole frame is the strip and every change redraws it: one banded push
  // per drawn frame, as this panel has always been drawn.
  RgssOwnConfig cfg{};
  cfg.width = hor_res;
  cfg.height = ver_res;
  cfg.strip = frame;
#ifdef MAIX_FLUSH_ON_CORE1
  register_core1(push_core1, nullptr);
#endif
  cfg.strip_px = px_count;
  cfg.flush = flush;
  cfg.tick_ms = tick_cb;
  cfg.delay_ms = delay_cb;
  cfg.refresh_period_ms = 33;
  cfg.full_refresh = true;
  return rgss_own_display_create(&cfg);
}

void maix_display_fill(uint16_t rgb565) {
  if (!g_maix_framebuffer)
    return;
  for (int32_t i = 0; i < g_w * g_h; ++i)
    g_maix_framebuffer[i] = rgb565;
  flush(0, 0, g_w, g_h, g_maix_framebuffer);
}
