// Board test for the V99 layer: colour bars through the flush path, the buttons
// as RGSS keys, and the tick clock.
#include "v99_lcd.hxx"
#include "wio.hxx"

void v99_lcd_push(int32_t, int32_t, int32_t, int32_t, const uint16_t*);

namespace {

uint16_t g_strip[320 * 16];

void number(char* out, uint32_t v) {
  for (int i = 5; i >= 0; --i, v /= 10)
    out[i] = static_cast<char>('0' + v % 10);
  out[6] = 0;
}

}  // namespace

extern "C" void v99_main() {
  static const uint16_t kBars[] = {0xffff, 0xf800, 0x07e0, 0x001f};
  struct Key {
    uint8_t key;
    const char* name;
  };
  static const Key kKeys[] = {
      {WIO_INPUT_UP, "UP"},     {WIO_INPUT_DOWN, "DOWN"},
      {WIO_INPUT_LEFT, "LEFT"}, {WIO_INPUT_RIGHT, "RIGHT"},
      {WIO_INPUT_C, "C"},       {WIO_INPUT_B, "B"},
      {WIO_INPUT_A, "A"},
  };
  wio_input_init();
  const uint32_t start = v99_millis();
  for (uint32_t frame = 0;; ++frame) {
    for (int32_t top = 0; top < 240; top += 16) {
      for (int32_t y = 0; y < 16; ++y)
        for (int32_t x = 0; x < 320; ++x)
          g_strip[y * 320 + x] = top < 32 ? kBars[x / 80] : 0;
      v99_lcd_push(0, top, 320, 16, g_strip);
    }
    const uint64_t held = wio_input_scan();
    wio_display_text(160, 48, 0xffff, 0, "V99 HAL TEST");
    for (int i = 0; i < 7; ++i)
      wio_display_text(160, 72 + i * 16,
                       held & (1ull << kKeys[i].key) ? 0xf800 : 0x4208, 0,
                       kKeys[i].name);
    char text[8];
    number(text, (v99_millis() - start) / 1000);
    wio_display_text(120, 200, 0xffe0, 0, "SECONDS");
    wio_display_text(200, 200, 0xffe0, 0, text);
    number(text, frame);
    wio_display_text(120, 216, 0x07ff, 0, "FRAMES");
    wio_display_text(200, 216, 0x07ff, 0, text);
    v99_lcd_present();
    v99_delay(16);
  }
}
