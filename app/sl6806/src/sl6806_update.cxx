// UPDATE: a new firmware over the USB serial port, with no power cycle
// (scripts/sl6806/serial_upload.py). A "sl6806-update" line on the port stops
// the game and hands the port to this protocol; the flash is written through
// the boot ROM's own flash driver, and a restart enters the new RAM payload as
// the boot ROM would. The whole object runs from SRAM (app/sl6806/Makefile,
// RAM_APP_OBJS): no code may be fetched from the flash while it is erased or
// programmed.
//
// Frames, little-endian; each request gets one reply byte (0 = done), then the
// reply's fields:
//   'C' addr len              CRC-32 of the flash bytes      -> status, crc
//   'E' addr len              erase (4 KiB-aligned)          -> status
//   'W' addr len data crc     program (<= 4 KiB, 256-aligned) -> status
//   'P' len data crc          the RAM payload, kept for 'R'  -> status
//   'R'                       restart into it                -> status
//   'X'                       back to the game               -> status
// FLASH_DIRTY: once an erase has run, the code in the flash is no longer this
// firmware's. Nothing outside SRAM is called after it ('P', whose malloc lives
// in the flash, has to come first), and the game cannot resume: 'X' is
// refused and a broken-off upload waits for the host to come back.

#include "sl6806_update.h"

#include <cstdint>
#include <cstdlib>

extern "C" {
#include "sl6806_usbcdc.h"
}

extern "C" void sl6806_flash_release(void);
extern "C" void sl6806_flash_fast(void);
extern "C" uint32_t millis(void);

namespace {

// The mask ROM's flash driver (maskrom 0x8850 runs command-table entry n
// against the handle at 0x0080093C). The table, at 0x8A4C, is 12-byte entries
// with the opcode in the first byte.
constexpr uintptr_t kRomTable = 0x8A4C;
constexpr uint32_t kCmdProgram = 2, kErase4K = 3, kErase64K = 5, kRead = 7;
using EraseFn = int (*)(uint32_t index, uint32_t addr, uint32_t wait);
using ProgramFn = int (*)(const void* buf,
                          uint32_t addr,
                          uint32_t len,
                          uint32_t wait);
using ReadFn = int (*)(void* buf, uint32_t addr, uint32_t len, uint32_t index);
const EraseFn rom_erase = reinterpret_cast<EraseFn>(0x89BCu | 1u);
const ProgramFn rom_program = reinterpret_cast<ProgramFn>(0x8988u | 1u);
const ReadFn rom_read = reinterpret_cast<ReadFn>(0x893Cu | 1u);

// What this firmware owns (sl6806.ld's FLASH): the boot loader, the partition
// table and the TONE/PSMP tail stay out of reach.
constexpr uint32_t kFlashBase = 0x10000, kFlashLimit = 0x3F9000;
constexpr uint32_t kPayload = 0x00820000;
// The boot ROM's stack region (the top 64 KiB, sl6806.ld), where it enters the
// payload.
constexpr uint32_t kBootStack = 0x008FFF00;

enum Status : uint8_t {
  kOk = 0,
  kBadRange = 1,
  kBadCrc = 2,
  kVerify = 3,
  kNoPayload = 4,
  kTimeout = 5,
  kNoDriver = 6,
  kDirty = 7,
};

constexpr uint32_t kChunk = 4096;
alignas(4) uint8_t g_buf[kChunk];
alignas(4) uint8_t g_back[256];
uint8_t* g_payload = nullptr;
uint32_t g_payload_len = 0;
bool g_dirty = false;

bool driver_is_known() {
  const uint8_t* t = reinterpret_cast<const uint8_t*>(kRomTable);
  return t[kCmdProgram * 12] == 0x02 && t[kErase4K * 12] == 0x20 &&
         t[kErase64K * 12] == 0xD8 && t[kRead * 12] == 0x03;
}

uint32_t crc32(uint32_t crc, const uint8_t* p, uint32_t n) {
  crc = ~crc;
  while (n--) {
    crc ^= *p++;
    for (int k = 0; k < 8; ++k)
      crc = (crc >> 1) ^ (0xEDB88320u & (0u - (crc & 1u)));
  }
  return ~crc;
}

// The flash in the boot ROM's mode, with nothing to fetch from it, around
// each ROM call; the fast quad reads (sl6806_xip_open.c) after.
struct FlashOp {
  uint32_t primask;
  FlashOp() {
    __asm__ volatile("mrs %0, primask\ncpsid i" : "=r"(primask)::"memory");
    sl6806_flash_release();
  }
  ~FlashOp() {
    sl6806_flash_fast();
    __asm__ volatile("msr primask, %0" ::"r"(primask) : "memory");
  }
};

void flash_read(void* buf, uint32_t addr, uint32_t len) {
  FlashOp op;
  rom_read(buf, addr, len, kRead);
}

bool in_range(uint32_t addr, uint32_t len) {
  return addr >= kFlashBase && len <= kFlashLimit - addr &&
         addr + len <= kFlashLimit;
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

void reply(uint8_t status) {
  put(&status, 1);
}

void reply_u32(uint8_t status, uint32_t v) {
  const uint8_t b[5] = {
      status, static_cast<uint8_t>(v), static_cast<uint8_t>(v >> 8),
      static_cast<uint8_t>(v >> 16), static_cast<uint8_t>(v >> 24)};
  put(b, 5);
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
    {
      FlashOp op;
      rom_erase(block ? kErase64K : kErase4K, addr, 1);
    }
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
    {
      FlashOp op;
      rom_program(g_buf + off, addr + off, n, 1);
    }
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
      "movw ip, #0xFF00\n"
      "movt ip, #0x008F\n"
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
static_assert(kBootStack == 0x008FFF00, "trampoline's movw/movt");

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
  if (!driver_is_known()) {
    static const char kNo[] =
        "\nUPDATE UNAVAILABLE: unknown ROM flash driver\n";
    put(kNo, sizeof(kNo) - 1);
    return false;
  }
  put(kReady, sizeof(kReady) - 1);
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
