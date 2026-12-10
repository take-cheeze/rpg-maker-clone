// UPDATE: a new firmware over the USB serial port, with no power cycle
// (scripts/sl6806/serial_upload.rb). A "sl6806-update" line on the port stops
// the game and hands the port to this protocol; the flash is written through
// the boot ROM's own flash driver, and a restart enters the new RAM payload as
// the boot ROM would, its flash writes through sl6806_flash.h. The whole object
// runs from SRAM (app/sl6806/Makefile, RAM_APP_OBJS): once the flash is being
// rewritten, no code may be fetched from it.
//
// Frames, little-endian; each request gets one reply byte (0 = done), then the
// reply's fields:
//   'C' addr len              CRC-32 of the flash bytes      -> status, crc
//   'E' addr len              erase (4 KiB-aligned)          -> status
//   'W' addr len data crc     program (<= 4 KiB, 256-aligned) -> status
//   'P' len data crc          the RAM payload, kept for 'R'  -> status
//   'R'                       restart into it                -> status
//   'X'                       back to the game               -> status
//   'F' size namelen name     a new file in the card's game folder -> status
//   'D' len data crc          its next bytes (<= 4 KiB)      -> status
//   'K'                       its directory entry, last      -> status
//   'V' namelen name          a game file's CRC-32, read back -> status, crc
//   'G' namelen name          a game file's bytes            -> status, size,
//                             then the bytes and their CRC-32
//   'M' addr                  a peripheral register's value  -> status, value
//   'S' addr value            store to a peripheral register -> status
//   'H'                       the core clock against USB's 1 kHz frames
//                             -> status, Hz
//   'Q'                       the whole screen, drawn again -> status,
//                             rectangles (x y w h u16, RGB565), 0 0 0 0, status
//   'N'                       the compositor's nodes -> status, text lines,
//   NUL,
//                             status
//   'I' namelen path          the game's object at path and its instance
//                             variables -> status, text lines, NUL, status
//   'Y' n (keys u64 frames u16) x n, n <= 32
//                             button presses for the game to read once 'X'
//                             resumes it (REMOTE_KEYS) -> status
// FLASH_DIRTY: once an erase has run, the code in the flash is no longer this
// firmware's. Nothing outside SRAM is called after it ('P', whose malloc lives
// in the flash, has to come first), and the game cannot resume: 'X' is
// refused and a broken-off upload waits for the host to come back.

#include "sl6806_update.h"

#include <cerrno>

#include <cstdint>
#include <cstdlib>

extern "C" {
#include "sl6806_usbcdc.h"
}
#include "sl6806_flash.h"
#include "sl6806_sd_put.h"
#include "sl6806_stats.h"
#include "wio.hxx"
#include "wio_sd.h"

void sl6806_display_capture(WioFlushHook hook);
void sl6806_display_dump(void (*line)(const char* text, void* ctx), void* ctx);
void sl6806_game_probe(const char* path,
                       void (*line)(const char* text, void* ctx),
                       void* ctx);

extern "C" void sl6806_flash_release(void);
extern "C" uint32_t millis(void);

namespace {

// The boot ROM's initial stack pointer (its vector table's first word), where
// it enters the payload (sl6806.ld, SRAM_MAP).
constexpr uint32_t kBootStack = 0x00806000;
// Where the boot ROM loads the payload and enters it.
constexpr uint32_t kPayload = 0x00820000;

enum Status : uint8_t {
  kOk = 0,
  kBadRange = 1,
  kBadCrc = 2,
  kVerify = 3,
  kNoPayload = 4,
  kTimeout = 5,
  kNoDriver = 6,
  kDirty = 7,
  kCard = 8,
  kExists = 9,
};

constexpr uint32_t kChunk = 4096;
alignas(4) uint8_t g_buf[kChunk];
alignas(4) uint8_t g_back[256];
uint8_t* g_payload = nullptr;
uint32_t g_payload_len = 0;
bool g_dirty = false;

uint32_t crc32(uint32_t crc, const uint8_t* p, uint32_t n) {
  crc = ~crc;
  while (n--) {
    crc ^= *p++;
    for (int k = 0; k < 8; ++k)
      crc = (crc >> 1) ^ (0xEDB88320u & (0u - (crc & 1u)));
  }
  return ~crc;
}

void flash_read(void* buf, uint32_t addr, uint32_t len) {
  sl6806_flash_read(buf, addr, len);
}

bool in_range(uint32_t addr, uint32_t len) {
  return sl6806_flash_in_range(addr, len);
}

// The next byte from the host, polling USB; -1 after 5 s of silence.
int get_byte() {
  const uint32_t start = millis();
  for (;;) {
    const int c = sl6806_usbcdc_read();
    if (c >= 0)
      return c;
    sl6806_usbcdc_poll();
    if (millis() - start > 5000)
      return -1;
  }
}

bool get(void* out, uint32_t n) {
  uint8_t* p = static_cast<uint8_t*>(out);
  for (uint32_t i = 0; i < n; ++i) {
    const int c = get_byte();
    if (c < 0)
      return false;
    p[i] = static_cast<uint8_t>(c);
  }
  return true;
}

bool get_u32(uint32_t* v) {
  uint8_t b[4];
  if (!get(b, 4))
    return false;
  *v = b[0] | (b[1] << 8) | (b[2] << 16) | (static_cast<uint32_t>(b[3]) << 24);
  return true;
}

void put(const void* data, uint32_t n) {
  const uint8_t* p = static_cast<const uint8_t*>(data);
  while (n) {
    const unsigned w = sl6806_usbcdc_write(p, n);
    p += w;
    n -= w;
    sl6806_usbcdc_poll();
  }
}

// 'Q': each rectangle as x, y, w, h (u16) and its RGB565 rows.
void capture_rect(int32_t x,
                  int32_t y,
                  int32_t w,
                  int32_t h,
                  const uint16_t* px) {
  const uint16_t head[4] = {static_cast<uint16_t>(x), static_cast<uint16_t>(y),
                            static_cast<uint16_t>(w), static_cast<uint16_t>(h)};
  put(head, sizeof(head));
  put(px, static_cast<uint32_t>(w * h) * 2);
}

// 'N': one line of the node dump.
void dump_line(const char* text, void*) {
  uint32_t n = 0;
  while (text[n])
    ++n;
  put(text, n);
  put("\n", 1);
}

void reply(uint8_t status) {
  put(&status, 1);
}

void reply_u32(uint8_t status, uint32_t v) {
  const uint8_t b[5] = {
      status, static_cast<uint8_t>(v), static_cast<uint8_t>(v >> 8),
      static_cast<uint8_t>(v >> 16), static_cast<uint8_t>(v >> 24)};
  put(b, 5);
}

// Peripheral registers only: a store elsewhere could land on this code.
bool is_register(uint32_t addr) {
  return addr >= 0x40000000u && addr < 0x60000000u && !(addr & 3u);
}

// MUSB FRAME (+0x0C, 11 bits) counts the host's start-of-frame packets, 1 ms
// apart whatever this core's clock is; millis() counts at F_CPU's assumed
// rate.
uint32_t measure_hz() {
  volatile uint16_t* frame = reinterpret_cast<volatile uint16_t*>(0x4004000Cu);
  const uint16_t f0 = *frame & 0x7FFu;
  while ((*frame & 0x7FFu) == f0) {
  }
  const uint16_t f1 = *frame & 0x7FFu;
  const uint32_t t0 = millis();
  while (((*frame - f1) & 0x7FFu) < 1000u) {
    if (millis() - t0 > 20000)
      return 0;
  }
  return static_cast<uint32_t>(static_cast<uint64_t>(millis() - t0) * F_CPU /
                               1000u);
}

void drain_tx() {
  const uint32_t start = millis();
  while (millis() - start < 200)
    sl6806_usbcdc_poll();
}

uint8_t do_crc(uint32_t addr, uint32_t len, uint32_t* out) {
  if (!in_range(addr, len))
    return kBadRange;
  uint32_t crc = 0;
  while (len) {
    const uint32_t n = len < kChunk ? len : kChunk;
    flash_read(g_buf, addr, n);
    crc = crc32(crc, g_buf, n);
    addr += n;
    len -= n;
    sl6806_usbcdc_poll();
  }
  *out = crc;
  return kOk;
}

uint8_t do_erase(uint32_t addr, uint32_t len) {
  if (!in_range(addr, len) || (addr | len) & 0xFFFu)
    return kBadRange;
  g_dirty = true;
  while (len) {
    const bool block = (addr & 0xFFFFu) == 0 && len >= 0x10000;
    sl6806_flash_erase(addr, block);
    const uint32_t n = block ? 0x10000 : 0x1000;
    addr += n;
    len -= n;
    sl6806_usbcdc_poll();
  }
  return kOk;
}

uint8_t do_write(uint32_t addr, uint32_t len) {
  if (len > kChunk) {
    // Too long to take: the host's data is unread, so the stream is lost.
    return kBadRange;
  }
  if (!get(g_buf, len))
    return kTimeout;
  uint32_t want;
  if (!get_u32(&want))
    return kTimeout;
  if (!in_range(addr, len) || (addr & 0xFFu))
    return kBadRange;
  g_dirty = true;
  if (crc32(0, g_buf, len) != want)
    return kBadCrc;
  for (uint32_t off = 0; off < len; off += 256) {
    const uint32_t n = len - off < 256 ? len - off : 256;
    sl6806_flash_program(addr + off, g_buf + off, n);
    flash_read(g_back, addr + off, n);
    for (uint32_t i = 0; i < n; ++i)
      if (g_back[i] != g_buf[off + i])
        return kVerify;
  }
  return kOk;
}

uint8_t do_payload(uint32_t len) {
  if (g_dirty) {
    for (uint32_t i = 0; i < len + 4; ++i)
      if (get_byte() < 0)
        return kTimeout;
    return kDirty;
  }
  std::free(g_payload);
  g_payload = static_cast<uint8_t*>(std::malloc(len + 64));
  g_payload_len = 0;
  if (!g_payload) {
    // Read the bytes anyway, so the stream stays in step.
    for (uint32_t i = 0; i < len + 4; ++i)
      if (get_byte() < 0)
        return kTimeout;
    return kNoPayload;
  }
  uint32_t want;
  if (!get(g_payload, len) || !get_u32(&want))
    return kTimeout;
  if (len == 0 || len > 0x10000 || crc32(0, g_payload, len) != want)
    return kBadCrc;
  g_payload_len = len;
  return kOk;
}

// Copies r2 bytes from r0 to r1, then enters r3 on the boot ROM's stack:
// position-independent, run from a heap copy so the payload it writes cannot
// be under it.
__attribute__((naked)) void trampoline(const void*, void*, uint32_t, uint32_t) {
  __asm__ volatile(
      "movw ip, #0x6000\n"
      "movt ip, #0x0080\n"
      "mov sp, ip\n"
      "1:\n"
      "cbz r2, 2f\n"
      "ldrb ip, [r0], #1\n"
      "strb ip, [r1], #1\n"
      "subs r2, r2, #1\n"
      "b 1b\n"
      "2:\n"
      "dsb\n"
      "isb\n"
      "bx r3\n");
}
constexpr uint32_t kTrampolineBytes = 64;
static_assert(kBootStack == 0x00806000, "trampoline's movw/movt");

[[noreturn]] void restart() {
  drain_tx();
  sl6806_usbcdc_disconnect();
  // The new payload's sl6806_flash_fast keeps the controller's state as the
  // boot ROM's: leave it that way.
  __asm__ volatile("cpsid i" ::: "memory");
  sl6806_flash_release();
  uint8_t* code = g_payload + ((g_payload_len + 3u) & ~3u);
  const uint8_t* src = reinterpret_cast<const uint8_t*>(
      reinterpret_cast<uintptr_t>(&trampoline) & ~1u);
  for (uint32_t i = 0; i < kTrampolineBytes; ++i)
    code[i] = src[i];
  __asm__ volatile("dsb\nisb" ::: "memory");
  using Jump = void (*)(const void*, void*, uint32_t, uint32_t);
  reinterpret_cast<Jump>(reinterpret_cast<uintptr_t>(code) | 1u)(
      g_payload, reinterpret_cast<void*>(kPayload), g_payload_len,
      kPayload | 1u);
  for (;;) {
  }
}

}  // namespace

bool sl6806_update_run() {
  static const char kReady[] = "\nUPDATE READY\n";
  if (!sl6806_flash_driver_known()) {
    static const char kNo[] =
        "\nUPDATE UNAVAILABLE: unknown ROM flash driver\n";
    put(kNo, sizeof(kNo) - 1);
    return false;
  }
  put(kReady, sizeof(kReady) - 1);
  // The replies are binary: no log line may land between them.
  sl6806_log_muted = true;
  struct Unmute {
    ~Unmute() { sl6806_log_muted = false; }
  } unmute;
  for (;;) {
    const int op = get_byte();
    if (op < 0)
      continue;  // the host may take its time between requests
    uint32_t a = 0, b = 0, crc = 0;
    // A request cut short: start over at the next one, or give the port back
    // to the game while that is still safe.
#define NEED(x)     \
  if (!(x)) {       \
    if (!g_dirty)   \
      return false; \
    continue;       \
  }
    switch (op) {
      case 'C':
        NEED(get_u32(&a) && get_u32(&b));
        {
          const uint8_t s = do_crc(a, b, &crc);
          reply_u32(s, crc);
        }
        break;
      case 'E':
        NEED(get_u32(&a) && get_u32(&b));
        reply(do_erase(a, b));
        break;
      case 'W':
        NEED(get_u32(&a) && get_u32(&b));
        reply(do_write(a, b));
        break;
      case 'P':
        NEED(get_u32(&a));
        reply(do_payload(a));
        break;
      case 'R':
        if (!g_payload_len) {
          reply(kNoPayload);
          break;
        }
        reply(kOk);
        restart();
      case 'F': {
        uint8_t nl[2];
        char name[128];
        NEED(get_u32(&a) && get(nl, 2));
        const uint32_t len = nl[0] | (nl[1] << 8);
        if (len >= sizeof(name)) {
          for (uint32_t i = 0; i < len; ++i)
            get_byte();
          reply(kBadRange);
          break;
        }
        NEED(get(name, len));
        name[len] = '\0';
        // The card's code is in the flash: not once it is being rewritten.
        const int r = g_dirty ? -EBUSY : sl6806_sd_put_begin(name, a);
        reply(r == 0 ? kOk : r == -EEXIST ? kExists : kCard);
        break;
      }
      case 'D':
        NEED(get_u32(&a));
        if (a > kChunk) {
          reply(kBadRange);
          break;
        }
        NEED(get(g_buf, a) && get_u32(&b));
        if (crc32(0, g_buf, a) != b)
          reply(kBadCrc);
        else
          reply(g_dirty || sl6806_sd_put_data(g_buf, a) != 0 ? kCard : kOk);
        break;
      case 'K': {
        const int r = g_dirty ? -EBUSY : sl6806_sd_put_commit();
        reply(r == 0 ? kOk : r == -EEXIST ? kExists : kCard);
        break;
      }
      case 'V': {
        uint8_t nl[2];
        char name[128];
        NEED(get(nl, 2));
        const uint32_t len = nl[0] | (nl[1] << 8);
        if (len >= sizeof(name) || g_dirty) {
          for (uint32_t i = 0; i < len; ++i)
            get_byte();
          reply_u32(kBadRange, 0);
          break;
        }
        NEED(get(name, len));
        name[len] = '\0';
        const int h = wio_sd_open(name);
        if (h < 0) {
          reply_u32(kCard, 0);
          break;
        }
        uint32_t crc = 0;
        int n;
        while ((n = wio_sd_read(h, g_buf, kChunk)) > 0) {
          crc = crc32(crc, g_buf, static_cast<uint32_t>(n));
          sl6806_usbcdc_poll();
        }
        wio_sd_close(h);
        reply_u32(n < 0 ? kCard : kOk, crc);
        break;
      }
      case 'G': {
        uint8_t nl[2];
        char name[128];
        NEED(get(nl, 2));
        const uint32_t len = nl[0] | (nl[1] << 8);
        if (len >= sizeof(name) || g_dirty) {
          for (uint32_t i = 0; i < len; ++i)
            get_byte();
          reply_u32(kBadRange, 0);
          break;
        }
        NEED(get(name, len));
        name[len] = '\0';
        const int h = wio_sd_open(name);
        if (h < 0) {
          reply_u32(kCard, 0);
          break;
        }
        reply_u32(kOk, wio_sd_size(h));
        uint32_t crc = 0;
        int n;
        while ((n = wio_sd_read(h, g_buf, kChunk)) > 0) {
          crc = crc32(crc, g_buf, static_cast<uint32_t>(n));
          put(g_buf, static_cast<uint32_t>(n));
        }
        wio_sd_close(h);
        reply_u32(n < 0 ? kCard : kOk, crc);
        break;
      }
      case 'M':
        NEED(get_u32(&a));
        if (!is_register(a))
          reply_u32(kBadRange, 0);
        else
          reply_u32(kOk, *reinterpret_cast<volatile uint32_t*>(a));
        break;
      case 'S':
        NEED(get_u32(&a) && get_u32(&b));
        if (!is_register(a)) {
          reply(kBadRange);
          break;
        }
        *reinterpret_cast<volatile uint32_t*>(a) = b;
        reply(kOk);
        break;
      case 'H':
        reply_u32(kOk, measure_hz());
        break;
      case 'Q': {
        if (g_dirty) {
          reply(kDirty);
          break;
        }
        reply(kOk);
        sl6806_display_capture(capture_rect);
        const uint16_t end[4] = {0, 0, 0, 0};
        put(end, sizeof(end));
        reply(kOk);
        break;
      }
      case 'N':
        if (g_dirty) {
          reply(kDirty);
          break;
        }
        reply(kOk);
        sl6806_display_dump(dump_line, nullptr);
        put("", 1);
        reply(kOk);
        break;
      case 'I': {
        uint8_t nl[2];
        char path[128];
        NEED(get(nl, 2));
        const uint32_t len = nl[0] | (nl[1] << 8);
        if (len >= sizeof(path) || g_dirty) {
          for (uint32_t i = 0; i < len; ++i)
            get_byte();
          reply(kBadRange);
          break;
        }
        NEED(get(path, len));
        path[len] = '\0';
        reply(kOk);
        sl6806_game_probe(path, dump_line, nullptr);
        put("", 1);
        reply(kOk);
        break;
      }
      case 'Y': {
        uint8_t nb[2];
        NEED(get(nb, 2));
        const uint32_t n = nb[0] | (nb[1] << 8);
        RemoteKey keys[32];
        bool fits = n <= 32;
        for (uint32_t i = 0; i < n; ++i) {
          uint8_t e[10];
          NEED(get(e, sizeof(e)));
          if (i >= 32)
            continue;
          keys[i] = RemoteKey{static_cast<uint16_t>(e[0] | (e[1] << 8)),
                              static_cast<uint16_t>(e[8] | (e[9] << 8))};
        }
        fits = fits && sl6806_remote_keys(keys, n);
        reply(fits ? kOk : kBadRange);
        break;
      }
      case 'X':
        if (g_dirty) {
          reply(kDirty);
          break;
        }
        reply(kOk);
        return true;
      default:
        break;  // noise before the first request
    }
#undef NEED
  }
}
