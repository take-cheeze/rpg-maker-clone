// Screen, clock and buttons. No engine dependencies, so the board test links it
// alone.
#include "v99_lcd.hxx"
#include "wio.hxx"

#include <cstring>

namespace {

constexpr int32_t kWidth = 320, kHeight = 240;

// Addresses in the stock CHESS game image; app/v99/pack.py refuses any other
// one.
uint16_t* const kFrame = reinterpret_cast<uint16_t*>(0x2001216c);
void (*const kFlush)(const void*) =
    reinterpret_cast<void (*)(const void*)>(0x3801a568);
void (*const kSleepMs)(int) = reinterpret_cast<void (*)(int)>(0x38026f80);
volatile uint32_t* const kTickMs =
    reinterpret_cast<volatile uint32_t*>(0x200383e8);

// GPIO input registers of ports A and C; every button reads 0 while held.
volatile uint32_t* const kPortA =
    reinterpret_cast<volatile uint32_t*>(0x40020a20);
volatile uint32_t* const kPortC =
    reinterpret_cast<volatile uint32_t*>(0x40020c20);

struct Button {
  bool port_c;
  uint8_t pin, key;
};

// On/Vol (PA1) is left to the volume control; Reset is not an input.
const Button kButtons[] = {
    {true, 7, WIO_INPUT_UP},   {true, 9, WIO_INPUT_DOWN},
    {true, 6, WIO_INPUT_LEFT}, {true, 8, WIO_INPUT_RIGHT},
    {false, 13, WIO_INPUT_C},  // A: confirm
    {false, 14, WIO_INPUT_B},  // B: cancel
    {false, 10, WIO_INPUT_A},  // X
    {false, 11, WIO_INPUT_B},  // Y: cancel
    {false, 8, WIO_INPUT_B},   // Start: menu
    {false, 9, WIO_INPUT_A},   // Select
};

WioFlushHook g_hook = nullptr;

// 3x5 glyphs, top row in the high bits.
const char kChars[] = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ .:-=/!?";
const uint16_t kGlyphs[] = {
    075557, 026227, 071747, 071717, 055711, 074717, 074757, 071111, 075757,
    075717, 025755, 065656, 034443, 065556, 074647, 074644, 034553, 055755,
    072227, 011152, 055655, 044447, 057755, 065555, 025552, 065644, 025563,
    065655, 034216, 072222, 055557, 055552, 055775, 055255, 055222, 071247,
    0,      000002, 002020, 000700, 007070, 011244, 022202, 061202,
};

}  // namespace

void v99_lcd_copy(int32_t x,
                  int32_t y,
                  int32_t w,
                  int32_t h,
                  const uint16_t* px) {
  const int32_t x0 = x < 0 ? 0 : x, y0 = y < 0 ? 0 : y;
  const int32_t x1 = x + w > kWidth ? kWidth : x + w;
  const int32_t y1 = y + h > kHeight ? kHeight : y + h;
  for (int32_t j = y0; j < y1 && x1 > x0; ++j)
    std::memcpy(kFrame + j * kWidth + x0, px + (j - y) * w + (x0 - x),
                static_cast<size_t>(x1 - x0) * sizeof(uint16_t));
}

void v99_lcd_present() {
  kFlush(kFrame);
}

uint32_t v99_millis() {
  return *kTickMs;
}

void v99_delay(uint32_t ms) {
  kSleepMs(static_cast<int>(ms));
}

void wio_display_set_flush_hook(WioFlushHook hook) {
  g_hook = hook;
}

// The hook replaces the push, as on the Wio.
void v99_lcd_push(int32_t x,
                  int32_t y,
                  int32_t w,
                  int32_t h,
                  const uint16_t* px) {
  if (g_hook)
    g_hook(x, y, w, h, px);
  else
    v99_lcd_copy(x, y, w, h, px);
}

// Draws into the framebuffer only; v99_lcd_present shows it.
void wio_display_text(int32_t x,
                      int32_t y,
                      uint16_t rgb565,
                      int32_t pad,
                      const char* text) {
  constexpr int32_t kCell = 8, kRows = 10;
  const int32_t len = static_cast<int32_t>(std::strlen(text)) * kCell;
  const int32_t box = pad > len ? pad : len;
  for (int32_t j = y; j < y + kRows && j >= 0 && j < kHeight; ++j)
    for (int32_t i = x - box / 2; i < x + box / 2; ++i)
      if (i >= 0 && i < kWidth)
        kFrame[j * kWidth + i] = 0;
  for (int32_t at = x - len / 2; *text; ++text, at += kCell) {
    char c = *text;
    if (c >= 'a' && c <= 'z')
      c = static_cast<char>(c - 'a' + 'A');
    const char* found = std::strchr(kChars, c);
    if (!found)
      continue;
    const uint16_t bits = kGlyphs[found - kChars];
    for (int b = 0; b < 15; ++b) {
      if (!(bits & (0x4000 >> b)))
        continue;
      for (int32_t j = y + b / 3 * 2; j < y + b / 3 * 2 + 2; ++j)
        for (int32_t i = at + b % 3 * 2; i < at + b % 3 * 2 + 2; ++i)
          if (i >= 0 && i < kWidth && j >= 0 && j < kHeight)
            kFrame[j * kWidth + i] = rgb565;
    }
  }
}

void wio_lcd_read(int32_t x, int32_t y, int32_t w, int32_t h, uint16_t* out) {
  for (int32_t j = 0; j < h; ++j)
    std::memcpy(out + j * w, kFrame + (y + j) * kWidth + x,
                static_cast<size_t>(w) * sizeof(uint16_t));
}

// The stock firmware has already made the pins pulled-up inputs.
void wio_input_init() {}

uint64_t wio_input_scan() {
  const uint32_t a = *kPortA, c = *kPortC;
  uint64_t mask = 0;
  for (const Button& b : kButtons)
    if (!(((b.port_c ? c : a) >> b.pin) & 1))
      mask |= 1ull << b.key;
  return mask;
}
