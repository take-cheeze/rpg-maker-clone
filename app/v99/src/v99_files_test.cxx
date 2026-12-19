// Board test for the file layer: reads a stock card file and checks it, then
// writes and re-reads /v99test.bin. Each step is on screen before it runs, so a
// hang names itself.
#include "v99_lcd.hxx"
#include "wio.hxx"

#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cstring>

namespace {

const char kStock[] = "/YogaGameData/gamecode/code_ARCHERY.bin.dfxz";
constexpr int kStockSize = 100882;
constexpr uint32_t kStockSum = 12817756,
                   kSliceSum = 125512;  // whole file; bytes 3..1002
const char kOwn[] = "/v99test.bin";
constexpr int kBig = 20000;

// Free PSRAM well past this image, so the buffers do not grow the file.
uint8_t* const g_data = reinterpret_cast<uint8_t*>(0x38100000);
uint8_t* const g_back = reinterpret_cast<uint8_t*>(0x38140000);
int g_line = 0;

void say(int x, uint16_t color, const char* text) {
  wio_display_text(x, 8 + g_line * 14, color, 0, text);
  v99_lcd_present();
}
void step(const char* name) {
  say(100, 0xffff, name);
  v99_delay(150);
}
bool result(bool ok) {
  say(260, ok ? 0x07e0 : 0xf800, ok ? "PASS" : "FAIL");
  ++g_line;
  return ok;
}

uint32_t sum(const uint8_t* p, int n) {
  uint32_t s = 0;
  for (int i = 0; i < n; ++i)
    s += p[i];
  return s;
}

bool read_stock_whole() {
  int fd = open(kStock, O_RDONLY);
  if (fd < 0)
    return false;
  struct stat st;
  int total = 0;
  for (ssize_t n;
       total < kStockSize + 4096 && (n = read(fd, g_data + total, 4096)) > 0;)
    total += static_cast<int>(n);
  const bool ok = !fstat(fd, &st) && st.st_size == kStockSize;
  return !close(fd) && ok && total == kStockSize &&
         sum(g_data, total) == kStockSum;
}

bool read_stock_slice() {
  int fd = open(kStock, O_RDONLY);
  if (fd < 0)
    return false;
  const bool ok = lseek(fd, 3, SEEK_SET) == 3 &&
                  read(fd, g_back + 1, 1000) == 1000 &&
                  sum(g_back + 1, 1000) == kSliceSum &&
                  lseek(fd, -10, SEEK_END) == kStockSize - 10 &&
                  read(fd, g_back, 100) == 10;
  return !close(fd) && ok;
}

bool write_then_read(int size) {
  for (int i = 0; i < size; ++i)
    g_data[i] = static_cast<uint8_t>(i * 7 + size);
  int fd = open(kOwn, O_WRONLY | O_CREAT | O_TRUNC, 0666);
  if (fd < 0)
    return false;
  const bool wrote = write(fd, g_data, size) == size;
  if (close(fd) || !wrote)
    return false;
  fd = open(kOwn, O_RDONLY);
  if (fd < 0)
    return false;
  const bool ok =
      read(fd, g_back, size + 8) == size && !std::memcmp(g_back, g_data, size);
  return !close(fd) && ok;
}

bool patch_in_place() {
  int fd = open(kOwn, O_RDWR);
  if (fd < 0)
    return false;
  const bool ok =
      lseek(fd, 5000, SEEK_SET) == 5000 && write(fd, "patched", 7) == 7 &&
      lseek(fd, 5000, SEEK_SET) == 5000 && read(fd, g_back, 7) == 7 &&
      !std::memcmp(g_back, "patched", 7) && lseek(fd, 0, SEEK_END) == kBig;
  return !close(fd) && ok;
}

// The same file open twice used to reset the device.
bool two_at_once() {
  const int a = open(kStock, O_RDONLY), b = open(kStock, O_RDONLY);
  if (a < 0 || b < 0)
    return false;
  bool ok = read(a, g_data, 600) == 600 && read(b, g_back, 600) == 600 &&
            !std::memcmp(g_data, g_back, 600);
  ok = !close(b) && ok && read(a, g_data, 600) == 600;
  return !close(a) && ok;
}

}  // namespace

extern "C" void v99_main() {
  for (int y = 0; y < 240; ++y) {
    static const uint16_t kBlack[320] = {};
    v99_lcd_copy(0, y, 320, 1, kBlack);
  }
  step("OPEN MISSING FILE");
  result(open("/no-such-file", O_RDONLY) < 0 && errno == ENOENT);
  step("READ 100K FILE");
  result(read_stock_whole());
  step("SEEK AND SHORT READ");
  result(read_stock_slice());
  step("WRITE 9 BYTES");
  result(write_then_read(9));
  step("WRITE 20000 BYTES");
  result(write_then_read(kBig));
  step("PATCH IN PLACE");
  result(patch_in_place());
  step("TWO OPEN AT ONCE");
  result(two_at_once());
  step("DONE");
  for (uint32_t n = 0;; ++n) {
    wio_display_text(260, 8 + g_line * 14, n & 1 ? 0x07e0 : 0x0400, 0, "ALIVE");
    v99_lcd_present();
    v99_delay(500);
  }
}
