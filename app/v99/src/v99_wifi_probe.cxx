// Shows the system-control registers that say which silicon this is and whether
// the radio is held in reset. Loads only: the radio blocks are never touched.
#include "v99_lcd.hxx"
#include "wio.hxx"

namespace {

struct Reg {
  const char* name;
  uint32_t offset;
};

// Offsets in the SDK's SYSCTRL_TypeDef; the stock firmware reads CHIP ID too.
constexpr uint32_t kSysctrl = 0x40020000;
const Reg kRegs[] = {
    {"CHIP ID ", 0x5c}, {"SYS CON1", 0x08}, {"SYS CON3", 0x10},
    {"CLK CON2", 0x4c}, {"CLK CON3", 0x50},
};

void row(int y, uint16_t color, const char* name, uint32_t value) {
  char text[24];
  int n = 0;
  while (*name)
    text[n++] = *name++;
  text[n++] = ' ';
  for (int shift = 28; shift >= 0; shift -= 4)
    text[n++] = "0123456789ABCDEF"[(value >> shift) & 15];
  text[n] = 0;
  wio_display_text(160, y, color, 0, text);
}

}  // namespace

extern "C" void v99_main() {
  static const uint16_t kBlack[320] = {};
  for (int y = 0; y < 240; ++y)
    v99_lcd_copy(0, y, 320, 1, kBlack);
  wio_display_text(160, 24, 0xffff, 0, "WIFI PROBE: READ ONLY");
  for (uint32_t n = 0;; ++n) {
    int y = 56;
    for (const Reg& r : kRegs) {
      row(y, 0x07ff, r.name,
          *reinterpret_cast<volatile const uint32_t*>(kSysctrl + r.offset));
      y += 20;
    }
    wio_display_text(160, 200, n & 1 ? 0x07e0 : 0x0400, 0, "RESET TO LEAVE");
    v99_lcd_present();
    v99_delay(500);
  }
}
