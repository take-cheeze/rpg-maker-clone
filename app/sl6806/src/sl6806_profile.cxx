// PROFILE (wio_profile.h) on the SL6806: SysTick interrupts WIO_PROFILE_HZ
// times a second (app/sl6806/Makefile PROFILE_HZ) through a RAM copy of the
// vector table, since the mask ROM's cannot be written, and the handler
// records the interrupted PC and LR; the game loop prints them as "[PROF]"
// lines for scripts/wio/profile_report.rb. SysTick is also the time source,
// so the handler advances it (sl6806_time_tick_mode). A frame longer than the
// ring keeps every g_stride-th tick from the next frame on.
#include "wio_profile.h"

#ifdef WIO_PROFILE_HZ

#include <cstdio>

extern "C" {
#include "sl6806.h"
#include "sl6806_usbcdc.h"
#include "wiring_time.h"
}
#include "sl6806_update.h"
#include "wio_game.h"

namespace {

constexpr uint32_t kRing = 256;  // samples; a power of two
constexpr int kPerLine = 8;

struct Sample {
  uint32_t pc, lr;
};
Sample g_ring[kRing];
volatile uint32_t g_head = 0;  // only the handler writes it
uint32_t g_tail = 0;           // only the drain writes it
volatile uint32_t g_dropped = 0;
volatile uint32_t g_stride = 1;
uint32_t g_tick = 0;
uint32_t g_frame_start = 0;

// The core's 16 exceptions and 112 interrupts, which covers the highest the
// chip uses (74, the LCD controller); VTOR wants the table aligned to its
// size rounded up to a power of two.
constexpr int kVectors = 128;
alignas(kVectors * 4) uint32_t g_vectors[kVectors];
constexpr int kSysTickVector = 15;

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

// STALL: no drain for kStallTicks, so the game loop is stuck where the
// interrupted PC is; the handler says so itself, the loop's log being stuck
// with it. Every kStallTicks while it lasts.
constexpr uint32_t kStallTicks = 5u * WIO_PROFILE_HZ;
volatile uint32_t g_drain_tick = 0;

void raw_write(const char* p, int n) {
  for (uint32_t spins = 0; n > 0 && spins < 2000000u; ++spins) {
    const unsigned w = sl6806_usbcdc_write(p, static_cast<unsigned>(n));
    p += w;
    n -= static_cast<int>(w);
    sl6806_usbcdc_poll();
  }
}

void report(const char* tag, const uint32_t* frame, uint32_t a, uint32_t b) {
  char line[96];
  const int n = std::snprintf(
      line, sizeof(line), "\n[%s] pc %08lx lr %08lx r0 %08lx %08lx %08lx\n",
      tag, static_cast<unsigned long>(frame[6]),
      static_cast<unsigned long>(frame[5]),
      static_cast<unsigned long>(frame[0]), static_cast<unsigned long>(a),
      static_cast<unsigned long>(b));
  raw_write(line, n);
}

}  // namespace

// FAULT: the registers, then USB kept answering so they can be read; nothing
// else runs (SysTick cannot preempt a HardFault).
extern "C" void sl6806_profile_fault(const uint32_t* frame) {
  for (;;) {
    report("FAULT", frame, SCB->CFSR, SCB->BFAR);
    for (uint32_t i = 0; i < 300000u; ++i)
      sl6806_usbcdc_poll();
  }
}

extern "C" __attribute__((naked)) void sl6806_profile_fault_entry(void) {
  __asm volatile(
      "tst lr, #4\n"
      "ite eq\n"
      "mrseq r0, msp\n"
      "mrsne r0, psp\n"
      "b sl6806_profile_fault\n");
}

extern "C" void sl6806_profile_sample(const uint32_t* frame) {
  sl6806_time_tick();
  // The update protocol's replies are binary (sl6806_log_muted).
  if (!sl6806_log_muted && g_tick - g_drain_tick >= kStallTicks &&
      (g_tick - g_drain_tick) % kStallTicks == 0)
    report("STALL", frame, g_tick - g_drain_tick, 0);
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
  g_head = head + 1;
}

// Naked: the frame is where the interrupted code's stack pointer was.
extern "C" __attribute__((naked)) void sl6806_profile_systick(void) {
  __asm volatile(
      "tst lr, #4\n"
      "ite eq\n"
      "mrseq r0, msp\n"
      "mrsne r0, psp\n"
      "b sl6806_profile_sample\n");
}

void wio_profile_begin() {
  const uint32_t* rom = reinterpret_cast<const uint32_t*>(SCB->VTOR);
  for (int i = 0; i < kVectors; ++i)
    g_vectors[i] = rom[i];
  g_vectors[kSysTickVector] =
      reinterpret_cast<uint32_t>(&sl6806_profile_systick) | 1u;
  for (int v = 3; v <= 6; ++v)  // HardFault, MemManage, BusFault, UsageFault
    g_vectors[v] = reinterpret_cast<uint32_t>(&sl6806_profile_fault_entry) | 1u;
  const uint32_t pm = sl6806_irq_save();
  SCB->VTOR = reinterpret_cast<uint32_t>(g_vectors);
  __asm volatile("dsb\nisb" ::: "memory");
  const int r = sl6806_time_tick_mode(F_CPU / WIO_PROFILE_HZ);
  sl6806_irq_restore(pm);
  __asm volatile("cpsie i" ::: "memory");
  wio_logf("[SL6806] profiler: %u Hz, %s\n", WIO_PROFILE_HZ,
           r == 0 ? "running" : "no time source, off");
  g_frame_start = millis();
}

void wio_profile_open(int fd, const char* path) {
  if (fd < 0 || fd >= kWioProfileFiles)
    return;
  FileIo& f = g_io[fd];
  std::snprintf(f.path, sizeof(f.path), "%s", path);
  f.reads = f.bytes = f.seeks = 0;
  wio_logf("[SDIO] open %s\n", path);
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

// "[PROF] <frame ms> <dropped> <stride> <pc>:<lr> ...", kPerLine samples a
// line; each stands for <stride> ticks. Then "[SDIO] <path> <reads> <bytes>
// <seeks>" for each card file the frame used.
void wio_profile_drain() {
  g_drain_tick = g_tick;
  const uint32_t now = millis();
  const uint32_t frame_ms = now - g_frame_start;
  g_frame_start = now;
  const uint32_t dropped = g_dropped;
  g_dropped = 0;
  const uint32_t stride = g_stride;
  if (dropped > 0 && stride < 256)
    g_stride = stride * 2;
  else if (dropped == 0 && stride > 1 && g_head - g_tail < kRing / 4)
    g_stride = stride / 2;
  static char line[32 + kPerLine * 18 + 2];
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
    ++g_tail;
    if (++in_line == kPerLine && g_tail != head) {
      line[n++] = '\n';
      wio_log_write(line, n);
      n = std::snprintf(line, sizeof(line), "[PROF] + 0 0");
      in_line = 0;
    }
  }
  line[n++] = '\n';
  wio_log_write(line, n);
  for (FileIo& f : g_io) {
    if (f.reads == 0 && f.seeks == 0)
      continue;
    wio_logf("[SDIO] %s %lu %lu %lu\n", f.path,
             static_cast<unsigned long>(f.reads),
             static_cast<unsigned long>(f.bytes),
             static_cast<unsigned long>(f.seeks));
    f.reads = f.bytes = f.seeks = 0;
  }
}

#endif  // WIO_PROFILE_HZ
