// The stock loader takes at most 1 MB of image, so this small one goes in the
// CHESS file and reads the program from the card.
#include "v99_lcd.hxx"
#include "wio.hxx"

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace {

const char* const kApps[] = {"/v99/engine.bin", "/v99/audio.bin",
                             "/v99/usb.bin", "/v99/wifi.bin", "/v99/app.bin"};
constexpr int kAppCount = sizeof(kApps) / sizeof(kApps[0]);
uint8_t* const kLoadAt = reinterpret_cast<uint8_t*>(0x38040000);  // v99_app.ld
constexpr uint32_t kMax = 0x38400000 - 0x38040000;
constexpr uint32_t kMagic = 0x41393956;  // v99_start.S

void number(char* out, uint32_t v) {
  for (int i = 6; i >= 0; --i, v /= 10)
    out[i] = static_cast<char>('0' + v % 10);
  out[7] = 0;
}

void line(int row, uint16_t color, const char* text) {
  wio_display_text(160, 40 + row * 16, color, 0, text);
  v99_lcd_present();
}

[[noreturn]] void fail(const char* why) {
  line(3, 0xf800, why);
  for (;;)
    v99_delay(1000);
}

// Clean and invalidate the whole cache (CK803 CIR), so instructions are fetched
// from what was just read.
void flush_cache() {
  *reinterpret_cast<volatile uint32_t*>(0xe000f004) = 0x5;
  __asm__ volatile("sync" ::: "memory");
}

void clear() {
  static const uint16_t kBlack[320] = {};
  for (int y = 0; y < 240; ++y)
    v99_lcd_copy(0, y, 320, 1, kBlack);
}

// The program on the card the user picks: D-pad and A.
const char* choose() {
  const char* found[kAppCount];
  int count = 0;
  for (const char* app : kApps) {
    const int fd = open(app, O_RDONLY);
    if (fd < 0)
      continue;
    close(fd);
    found[count++] = app;
  }
  if (!count)
    fail("NOTHING IN /V99 ON THE CARD");
  clear();
  line(0, 0xffff, "UP/DOWN THEN A");
  // Buttons still held from starting the game do not count.
  uint64_t before = wio_input_scan();
  for (int at = 0;;) {
    for (int i = 0; i < count; ++i)
      wio_display_text(160, 72 + i * 16, i == at ? 0x07e0 : 0x8410, 0,
                       found[i]);
    v99_lcd_present();
    v99_delay(30);
    const uint64_t now = wio_input_scan(), pressed = now & ~before;
    before = now;
    if (pressed & (1ull << WIO_INPUT_UP))
      at = (at + count - 1) % count;
    if (pressed & (1ull << WIO_INPUT_DOWN))
      at = (at + 1) % count;
    if (pressed & (1ull << WIO_INPUT_C))
      return found[at];
  }
}

}  // namespace

extern "C" void v99_main() {
  clear();
  const char* app = choose();
  clear();
  line(0, 0xffff, app);
  const uint32_t start = v99_millis();
  const int fd = open(app, O_RDONLY);
  struct stat st;
  if (fd < 0 || fstat(fd, &st))
    fail("NOT ON THE CARD");
  const uint32_t size = static_cast<uint32_t>(st.st_size);
  if (size < 8 || size > kMax)
    fail("BAD SIZE");
  for (uint32_t at = 0; at < size;) {
    const ssize_t n =
        read(fd, kLoadAt + at, size - at < 0x8000 ? size - at : 0x8000);
    if (n <= 0)
      fail("READ ERROR");
    at += static_cast<uint32_t>(n);
  }
  close(fd);
  if (reinterpret_cast<const uint32_t*>(kLoadAt)[1] != kMagic)
    fail("NOT A V99 PROGRAM");
  char text[8];
  number(text, size);
  line(1, 0xffe0, "BYTES");
  wio_display_text(240, 56, 0xffe0, 0, text);
  number(text, v99_millis() - start);
  line(2, 0x07ff, "TICKS");
  wio_display_text(240, 72, 0x07ff, 0, text);
  v99_lcd_present();
  v99_delay(1000);
  flush_cache();
  reinterpret_cast<void (*)()>(kLoadAt)();
  fail("PROGRAM RETURNED");
}
