// The stock loader takes at most 1 MB of image, so this small one goes in the
// CHESS file and reads the program from the card.
#include "v99_lcd.hxx"
#include "wio.hxx"

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace {

const char kApp[] = "/v99/app.bin";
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

}  // namespace

extern "C" void v99_main() {
  static const uint16_t kBlack[320] = {};
  for (int y = 0; y < 240; ++y)
    v99_lcd_copy(0, y, 320, 1, kBlack);
  line(0, 0xffff, "LOADING /V99/APP.BIN");
  const uint32_t start = v99_millis();
  const int fd = open(kApp, O_RDONLY);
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
  v99_delay(2000);
  flush_cache();
  reinterpret_cast<void (*)()>(kLoadAt)();
  fail("PROGRAM RETURNED");
}
