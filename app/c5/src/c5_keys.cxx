// The board's keys, as the Cardputer's cardputer_keys.h interface: a virtual
// D-pad and a confirm zone on the touch panel, and the BOOT key for cancel.
// Coordinates are the landscape game view (c5_board.h).
#include <stdlib.h>

#include "c5_board.h"
#include "cardputer_keys.h"
#include "wio.hxx"

namespace {

// The D-pad: a disc whose centre is at the lower left of the view; a touch
// inside it points along its larger offset once past the dead zone.
constexpr int32_t kPadX = 56;
constexpr int32_t kPadY = 176;
constexpr int32_t kPadReach = 56;
constexpr int32_t kPadDead = 12;
// Confirm: the lower right corner.
constexpr int32_t kConfirmX = 232;
constexpr int32_t kConfirmY = 160;
// The button drawn inside the confirm zone.
constexpr int32_t kButtonX = 276;
constexpr int32_t kButtonY = 200;
constexpr int32_t kButtonR = 30;

bool g_ok;

uint64_t touch_bits(int32_t x, int32_t y) {
  if (x >= kConfirmX && y >= kConfirmY)
    return 1ull << WIO_INPUT_C;
  const int32_t dx = x - kPadX;
  const int32_t dy = y - kPadY;
  if (dx * dx + dy * dy > kPadReach * kPadReach)
    return 0;
  if (abs(dx) >= abs(dy)) {
    if (dx < -kPadDead)
      return 1ull << WIO_INPUT_LEFT;
    if (dx > kPadDead)
      return 1ull << WIO_INPUT_RIGHT;
  } else {
    if (dy < -kPadDead)
      return 1ull << WIO_INPUT_UP;
    if (dy > kPadDead)
      return 1ull << WIO_INPUT_DOWN;
  }
  return 0;
}

// How much white covers the view at (x, y): 0 none, 1 an eighth, 2 a quarter.
int shade(int32_t x, int32_t y) {
  const int32_t bx = x - kButtonX;
  const int32_t by = y - kButtonY;
  const int32_t b = bx * bx + by * by;
  if (b <= kButtonR * kButtonR)
    return b > (kButtonR - 3) * (kButtonR - 3) ? 2 : 1;
  const int32_t dx = x - kPadX;
  const int32_t dy = y - kPadY;
  const int32_t d = dx * dx + dy * dy;
  if (d > kPadReach * kPadReach)
    return 0;
  if (d > (kPadReach - 3) * (kPadReach - 3))
    return 2;
  // The four arrow heads, pointing away from the centre.
  const int32_t along = abs(dx) > abs(dy) ? abs(dx) : abs(dy);
  const int32_t across = abs(dx) > abs(dy) ? abs(dy) : abs(dx);
  if (along >= 28 && along <= 44 && across <= 44 - along)
    return 2;
  return 1;
}

}  // namespace

void c5_keys_overlay(int32_t x, int32_t y, int32_t w, int32_t h, uint16_t* px) {
  // Only rows and columns that can reach a button.
  if (y + h <= kPadY - kPadReach)
    return;
  for (int32_t r = 0; r < h; ++r)
    for (int32_t c = 0; c < w; ++c) {
      const int s = shade(x + c, y + r);
      if (!s)
        continue;
      uint16_t& out = px[r * w + c];
      uint16_t v = static_cast<uint16_t>((out << 8) | (out >> 8));
      // an eighth or a quarter of the way to white, per 565 channel
      v = s == 1 ? static_cast<uint16_t>(v - ((v & 0xC718) >> 3) + 0x18E3)
                 : static_cast<uint16_t>(v - ((v & 0xE79C) >> 2) + 0x39E7);
      out = static_cast<uint16_t>((v << 8) | (v >> 8));
    }
}

bool cardputer_keys_begin() {
  g_ok = c5_board_begin();
  return g_ok;
}

bool cardputer_keys_present() {
  return g_ok;
}

uint64_t cardputer_keys_scan() {
  if (!g_ok)
    return 0;
  uint64_t mask = 0;
  if (c5_board_boot_pressed())
    mask |= 1ull << WIO_INPUT_B;
  int32_t x = 0;
  int32_t y = 0;
  if (c5_board_touch_read(&x, &y))
    mask |= touch_bits(x, y);
  return mask;
}
