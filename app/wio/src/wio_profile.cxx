// See wio_profile.h. TC4 (tone() has TC0) on GCLK5, the core's 1 MHz
// generator, interrupts WIO_PROFILE_HZ times a second; its handler reads PC
// and LR off the exception frame into a ring the game loop drains. While
// interrupts are off (a QSPI write, wio_qspi.c) the sample waits and lands
// on the first instruction after. A frame longer than the ring keeps only
// every g_stride-th tick from the next frame on, so long frames are sampled
// evenly instead of only at their start. The handler also scans the stack
// for return addresses (the words a BL or BLX left there), so a sample names
// the bc2cpp-compiled Ruby methods above the leaf; stale words in a frame can
// add a false caller, so read the chain as a hint.
#include "wio_profile.h"

#ifdef WIO_PROFILE_HZ

#include <Arduino.h>

#include <algorithm>
#include <cstdio>

namespace {

constexpr uint32_t kRing = 128;  // samples; a power of two
constexpr int kDepth = 8;        // return addresses kept per sample
constexpr int kScanWords = 384;  // stack words searched for them
constexpr int kPerLine = 8;      // samples a "[PROF]" line carries

struct Sample {
  uint32_t pc;
  uint32_t lr;
  uint32_t ret[kDepth];  // 0 past the last one found
};

Sample g_ring[kRing];
volatile uint32_t g_head = 0;  // only the handler writes it
uint32_t g_tail = 0;           // only the drain writes it
volatile uint32_t g_dropped = 0;
volatile uint32_t g_stride = 1;  // only the drain writes it
uint32_t g_tick = 0;             // only the handler writes it
uint32_t g_frame_start = 0;

// Card file activity this frame, per stdio slot.
struct FileIo {
  char path[48];
  uint32_t reads, bytes, seeks;
};
FileIo g_io[kWioProfileFiles];

void put_hex(char* out, uint32_t v) {
  static const char kDigits[] = "0123456789abcdef";
  for (int i = 7; i >= 0; --i, v >>= 4)
    out[i] = kDigits[v & 15];
}

}  // namespace

extern "C" uint32_t __StackTop;

// Code a return address can point into: internal flash or the QSPI window.
bool is_code(uint32_t a) {
  return (a >= 0x4000 && a < 0x80000) || (a >= 0x04000000 && a < 0x04400000);
}

// Whether `v` (Thumb bit set) follows a BL, BLX <imm> or BLX <reg>.
bool is_return_address(uint32_t v) {
  if (!(v & 1))
    return false;
  const uint32_t a = v & ~1u;
  if (!is_code(a - 4))
    return false;
  const uint16_t h1 = *reinterpret_cast<const uint16_t*>(a - 4);
  const uint16_t h2 = *reinterpret_cast<const uint16_t*>(a - 2);
  if ((h1 & 0xF800) == 0xF000 && (h2 & 0xC000) == 0xC000)
    return true;                   // BL / BLX <imm>
  return (h2 & 0xFF87) == 0x4780;  // BLX <reg>
}

// `exc_return` is the handler's LR: bit 4 clear means the frame carries the
// FPU state (26 words, not 8); xPSR bit 9 marks a padding word for alignment.
extern "C" void wio_profile_sample(const uint32_t* frame, uint32_t exc_return) {
  TC4->COUNT16.INTFLAG.reg = TC_INTFLAG_OVF;
  if (++g_tick % g_stride != 0)
    return;
  const uint32_t head = g_head;
  if (head - g_tail >= kRing) {
    g_dropped = g_dropped + 1;
    return;
  }
  Sample& out = g_ring[head % kRing];
  out.pc = frame[6];
  out.lr = frame[5];
  const uint32_t* p =
      frame + ((exc_return & 0x10) ? 8 : 26) + ((frame[7] >> 9) & 1);
  const uint32_t* end = p + kScanWords;
  if (end > &__StackTop)
    end = &__StackTop;
  int n = 0;
  for (; p < end && n < kDepth; ++p)
    if (*p != out.lr && is_return_address(*p))
      out.ret[n++] = *p;
  for (; n < kDepth; ++n)
    out.ret[n] = 0;
  g_head = head + 1;
}

// Naked: the frame is where the interrupted code's stack pointer was.
extern "C" __attribute__((naked)) void TC4_Handler(void) {
  __asm volatile(
      "tst lr, #4\n"
      "ite eq\n"
      "mrseq r0, msp\n"
      "mrsne r0, psp\n"
      "mov r1, lr\n"
      "b wio_profile_sample\n");
}

void wio_profile_begin() {
  MCLK->APBCMASK.reg |= MCLK_APBCMASK_TC4;
  GCLK->PCHCTRL[TC4_GCLK_ID].reg = GCLK_PCHCTRL_GEN_GCLK5 | GCLK_PCHCTRL_CHEN;
  while (!(GCLK->PCHCTRL[TC4_GCLK_ID].reg & GCLK_PCHCTRL_CHEN)) {
  }
  TC4->COUNT16.CTRLA.reg = TC_CTRLA_SWRST;
  while (TC4->COUNT16.SYNCBUSY.reg & TC_SYNCBUSY_SWRST) {
  }
  TC4->COUNT16.CTRLA.reg = TC_CTRLA_MODE_COUNT16 | TC_CTRLA_PRESCALER_DIV1;
  TC4->COUNT16.WAVE.reg = TC_WAVE_WAVEGEN_MFRQ;  // the top is CC0
  TC4->COUNT16.CC[0].reg = 1000000 / WIO_PROFILE_HZ - 1;
  while (TC4->COUNT16.SYNCBUSY.reg) {
  }
  TC4->COUNT16.INTENSET.reg = TC_INTENSET_OVF;
  NVIC_SetPriority(TC4_IRQn, 0);  // samples inside other handlers too
  NVIC_EnableIRQ(TC4_IRQn);
  TC4->COUNT16.CTRLA.reg |= TC_CTRLA_ENABLE;
  while (TC4->COUNT16.SYNCBUSY.reg & TC_SYNCBUSY_ENABLE) {
  }
  g_frame_start = millis();
}

void wio_profile_open(int fd, const char* path) {
  if (fd < 0 || fd >= kWioProfileFiles)
    return;
  FileIo& f = g_io[fd];
  std::snprintf(f.path, sizeof(f.path), "%s", path);
  f.reads = f.bytes = f.seeks = 0;
  char line[64];
  const int n = std::snprintf(line, sizeof(line), "[SDIO] open %s\n", path);
  Serial.write(line, std::min<int>(n, sizeof(line) - 1));
}

void wio_profile_read(int fd, int bytes) {
  if (fd < 0 || fd >= kWioProfileFiles)
    return;
  ++g_io[fd].reads;
  g_io[fd].bytes += bytes > 0 ? bytes : 0;
}

void wio_profile_seek(int fd) {
  if (fd >= 0 && fd < kWioProfileFiles)
    ++g_io[fd].seeks;
}

// "[SDIO] <path> <reads> <bytes> <seeks>" for each file the frame used.
static void drain_io() {
  for (FileIo& f : g_io) {
    if (f.reads == 0 && f.seeks == 0)
      continue;
    char line[96];
    const int n = std::snprintf(line, sizeof(line), "[SDIO] %s %lu %lu %lu\n",
                                f.path, static_cast<unsigned long>(f.reads),
                                static_cast<unsigned long>(f.bytes),
                                static_cast<unsigned long>(f.seeks));
    Serial.write(line, std::min<int>(n, sizeof(line) - 1));
    f.reads = f.bytes = f.seeks = 0;
  }
}

// "[PROF] <frame ms> <dropped> <stride> <pc>:<lr>[,<return address>...] ...",
// hex addresses, kPerLine samples a line; each sample stands for <stride>
// ticks.
void wio_profile_drain() {
  const uint32_t now = millis();
  const uint32_t frame_ms = now - g_frame_start;
  g_frame_start = now;
  const uint32_t dropped = g_dropped;
  g_dropped = 0;
  const uint32_t stride = g_stride;
  // the next frame: coarser after an overflow, finer once one fits easily
  if (dropped > 0 && stride < 256)
    g_stride = stride * 2;
  else if (dropped == 0 && stride > 1 && g_head - g_tail < kRing / 4)
    g_stride = stride / 2;
  static char line[32 + kPerLine * (18 + kDepth * 9) + 2];
  int n = std::snprintf(line, sizeof(line), "[PROF] %lu %lu %lu",
                        static_cast<unsigned long>(frame_ms),
                        static_cast<unsigned long>(dropped),
                        static_cast<unsigned long>(stride));
  int in_line = 0;
  const uint32_t head = g_head;
  while (g_tail != head) {
    const Sample& s = g_ring[g_tail % kRing];
    line[n++] = ' ';
    put_hex(line + n, s.pc);
    line[n + 8] = ':';
    put_hex(line + n + 9, s.lr);
    n += 17;
    for (int i = 0; i < kDepth && s.ret[i]; ++i) {
      line[n++] = ',';
      put_hex(line + n, s.ret[i]);
      n += 8;
    }
    ++g_tail;  // after the read: the handler may now reuse the slot
    if (++in_line == kPerLine && g_tail != head) {
      line[n++] = '\n';
      Serial.write(line, n);
      n = std::snprintf(line, sizeof(line), "[PROF] + 0 0");
      in_line = 0;
    }
  }
  line[n++] = '\n';
  Serial.write(line, n);
  drain_io();
}

#endif  // WIO_PROFILE_HZ
