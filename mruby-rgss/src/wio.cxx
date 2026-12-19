// Wio Terminal (Seeed, ATSAMD51) display + input HAL. See include/wio.hxx
// for the contract and why this file is a no-op unless WIO_TERMINAL is defined.
// RGSS_WIO_EXTERNAL_HAL: another board's firmware (app/sl6806) defines these.

#if defined(WIO_TERMINAL) && !defined(RGSS_WIO_EXTERNAL_HAL)

#include "wio.hxx"
#include "wio_input_latch.hxx"

#include <Arduino.h>
#include <TFT_eSPI.h>  // from Seeed_Arduino_LCD (a TFT_eSPI fork)
#include <mruby.h>

#include "rgss_gfx_own.hxx"

namespace {

// The board's LCD driver (a TFT_eSPI fork preconfigured for the Wio Terminal's
// pins in the Seeed board package).
TFT_eSPI g_tft;

// The draw strip: five rows of RGB565 across the 320-wide panel, 3.2 KB (a full
// 320x240x2 framebuffer would take 150 KB of the 192 KB SRAM). One is enough:
// a flush returns only once the transfer is done, so a second strip could never
// be drawn into while the first one is pushed.
constexpr int32_t kPanelWidth = 320;
constexpr int32_t kBufRows = 5;
uint16_t g_buf[kPanelWidth * kBufRows];

// The least time between two draws (30 frames a second).
constexpr uint32_t kRefreshMs = 33;

WioFlushHook g_hook = nullptr;

#ifdef WIO_FRAME_STATS
// WIO_FRAME_STATS (wio_game_main.cxx): microseconds in the panel push and in
// the frame pacing's wait, and the pushes' count.
}  // namespace
extern "C" uint32_t wio_stat_panel_us, wio_stat_idle_us, wio_stat_pushes;
uint32_t wio_stat_panel_us, wio_stat_idle_us, wio_stat_pushes;
namespace {
#endif

uint32_t tick_cb(void) {
  return static_cast<uint32_t>(millis());
}

// IDLE_WFI: the frame pacing's wait sleeps until the next interrupt instead of
// spinning. Arduino's delay() polls micros() (a SysTick register read) the
// whole time: on the board that only burns power, but under Renode every read
// leaves the translated code, and the play run spent about half its time there.
// The SysTick interrupt bumps millis() every millisecond, so this ends on the
// tick that makes ms of them -- up to 1 ms short of delay(ms), which the
// caller's absolute deadline (mruby-rgss/src/lib.cxx, gfx_update) takes back
// next frame. With interrupts masked no tick would come: delay() then, as
// before.
void delay_cb(uint32_t ms) {
  if (__get_PRIMASK()) {
    delay(ms);
    return;
  }
#ifdef WIO_FRAME_STATS
  const uint32_t t0 = micros();
#endif
  const uint32_t start = millis();
  while (millis() - start < ms)
    __WFI();
#ifdef WIO_FRAME_STATS
  wio_stat_idle_us += micros() - t0;
#endif
}

// PANEL_BYTE_ORDER: the panel reads a pixel high byte first, and on the SAMD51
// the Seeed fork's pushColors sends the buffer in memory order whatever its
// `swap` says, so the strip is swapped in place first: draw_area redraws the
// whole strip before every flush, so nothing reads it afterwards. pushColors
// blocks until the SPI transfer has finished (SPIClass::transfer with block =
// true), so the strip is free again when it returns.
void push(int32_t x, int32_t y, int32_t w, int32_t h, const uint16_t* px) {
  if (g_hook) {
    g_hook(x, y, w, h, px);
    return;
  }
#ifdef WIO_FRAME_STATS
  const uint32_t t0 = micros();
#endif
  uint16_t* const p = const_cast<uint16_t*>(px);
  for (int32_t i = 0, n = w * h; i < n; ++i)
    p[i] = __builtin_bswap16(p[i]);
  g_tft.startWrite();
  g_tft.setAddrWindow(x, y, w, h);
  g_tft.pushColors(const_cast<uint16_t*>(px), static_cast<uint32_t>(w) * h,
                   true);
  g_tft.endWrite();
#ifdef WIO_FRAME_STATS
  wio_stat_panel_us += micros() - t0;
  ++wio_stat_pushes;
#endif
}

RgssOwnDisplay* g_disp = nullptr;

// Keys held on top of the pins (the unattended-run scenario's taps).
uint64_t (*g_extra_keys)(void) = nullptr;

RgssOwnDisplay* create_display(int32_t hor_res, int32_t ver_res) {
  RgssOwnConfig c{};
  c.width = hor_res;
  c.height = ver_res;
  c.strip = g_buf;
  c.strip_px = sizeof(g_buf) / sizeof(g_buf[0]);
  c.flush = push;
  c.tick_ms = tick_cb;
  c.delay_ms = delay_cb;
  c.refresh_period_ms = kRefreshMs;
  return rgss_own_display_create(&c);
}

void draw_every_frame() {
  rgss_own_set_refresh_period(g_disp, 0);
}

// The three top buttons and the 5-way switch, mapped to RGSS key ids. The board
// package defines these pin macros. Buttons are active low with a pull-up.
//
// Layout choice: the 5-way switch drives the D-pad and its centre press
// confirms; the three top buttons (physically C, B, A from left to right) map
// to A-button / cancel / confirm, matching the desktop Z/X/C = confirm/cancel/A
// convention so the same games play the same way.
struct PinMap {
  uint8_t pin;
  uint8_t key;
};

const PinMap kPins[] = {
    {WIO_5S_UP, WIO_INPUT_UP},     {WIO_5S_DOWN, WIO_INPUT_DOWN},
    {WIO_5S_LEFT, WIO_INPUT_LEFT}, {WIO_5S_RIGHT, WIO_INPUT_RIGHT},
    {WIO_5S_PRESS, WIO_INPUT_C},   {WIO_KEY_A, WIO_INPUT_C},
    {WIO_KEY_B, WIO_INPUT_B},      {WIO_KEY_C, WIO_INPUT_A},
};

WioInputLatch g_latch;
// The pins are sampled once wio_input_init has set them up.
volatile bool g_sampling = false;

uint32_t read_pins() {
  uint32_t mask = 0;
  for (const PinMap& p : kPins) {
    if (digitalRead(p.pin) == LOW)  // active low
      mask |= (1u << p.key);
  }
  return mask;
}

}  // namespace

// Called by the core's SysTick_Handler every millisecond; 0 lets it go on to
// count millis(). The name matches no QSPI pattern (qspi_xip_placement.txt), so
// the interrupt stays in internal flash.
extern "C" __attribute__((used)) int sysTickHook(void) {
  if (g_sampling)
    g_latch.sample(read_pins());
  return 0;
}

bool wio_display_begin(int32_t hor_res, int32_t ver_res) {
  g_tft.begin();
  g_tft.setRotation(3);  // landscape, USB-C on the right
  g_tft.setSwapBytes(true);
  g_tft.fillScreen(TFT_BLACK);
  g_disp = create_display(hor_res, ver_res);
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
    draw_every_frame();
}

void wio_display_text(int32_t x,
                      int32_t y,
                      uint16_t rgb565,
                      int32_t pad,
                      const char* text) {
  g_tft.setTextColor(rgb565, TFT_BLACK);
  g_tft.setTextDatum(TC_DATUM);
  g_tft.setTextPadding(pad);
  g_tft.drawString(text, x, y, 1);
}

void wio_lcd_read(int32_t x, int32_t y, int32_t w, int32_t h, uint16_t* out) {
  g_tft.readRect(x, y, w, h, out);
}

void wio_input_init(void) {
  for (const PinMap& p : kPins)
    pinMode(p.pin, INPUT_PULLUP);
  g_sampling = true;
}

void wio_input_set_extra(uint64_t (*keys)(void)) {
  g_extra_keys = keys;
}

uint64_t wio_input_scan(void) {
  return read_pins() | (g_extra_keys ? g_extra_keys() : 0);
}

void wio_input_take(uint64_t* held, uint64_t* pressed) {
  uint32_t h = 0, p = 0;
  const uint32_t primask = __get_PRIMASK();
  __disable_irq();
  g_latch.take(&h, &p);
  __set_PRIMASK(primask);
  *held = h | (g_extra_keys ? g_extra_keys() : 0);
  *pressed = p;
}

#ifdef MRB_USE_CUSTOM_RO_DATA_P
// Internal flash (0x0) and the QSPI XIP window (0x04000000) sit below SRAM
// (0x20000000), and nothing writes them while mruby runs.
extern "C" mrb_bool mrb_ro_data_p(const char* p) {
  return reinterpret_cast<uintptr_t>(p) < 0x20000000u;
}
#endif

#endif  // WIO_TERMINAL && !RGSS_WIO_EXTERNAL_HAL
