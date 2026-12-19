// A program for v99_boot: 1.5 MB of generated words, past the stock loader's
// limit, checked after loading.
#include "v99_lcd.hxx"
#include "wio.hxx"

#define V99_WORDS 393216

__asm__(
    ".section .rodata\n"
    ".balign 4\n"
    "v99_table:\n"
    ".set v99_i, 0\n"
    ".rept 393216\n"
    ".long (v99_i * 0x9e3779b9) & 0xffffffff\n"
    ".set v99_i, v99_i + 1\n"
    ".endr\n"
    ".text\n");
extern "C" const uint32_t v99_table[V99_WORDS];

extern "C" void v99_main() {
  static const uint16_t kBlack[320] = {};
  for (int y = 0; y < 240; ++y)
    v99_lcd_copy(0, y, 320, 1, kBlack);
  uint32_t bad = 0;
  for (uint32_t i = 0; i < V99_WORDS; ++i)
    bad +=
        static_cast<volatile const uint32_t*>(v99_table)[i] != i * 0x9e3779b9u;
  wio_display_text(160, 80, 0xffff, 0, "RUNNING FROM THE CARD");
  wio_display_text(160, 112, bad ? 0xf800 : 0x07e0, 0,
                   bad ? "1.5 MB DATA: FAIL" : "1.5 MB DATA: PASS");
  for (uint32_t n = 0;; ++n) {
    wio_display_text(160, 160, n & 1 ? 0x07e0 : 0x0400, 0, "ALIVE");
    v99_lcd_present();
    v99_delay(500);
  }
}
