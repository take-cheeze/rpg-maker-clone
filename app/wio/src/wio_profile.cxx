// See wio_profile.h. TC4 (tone() has TC0) on GCLK5, the core's 1 MHz
// generator, interrupts WIO_PROFILE_HZ times a second; its handler reads PC
// and LR off the exception frame into a ring the game loop drains. While
// interrupts are off (a QSPI write, wio_qspi.c) the sample waits and lands
// on the first instruction after. A frame longer than the ring keeps only
// every g_stride-th tick from the next frame on, so long frames are sampled
// evenly instead of only at their start.
#include "wio_profile.h"

#ifdef WIO_PROFILE_HZ

#include <Arduino.h>

#include <cstdio>

namespace {

constexpr uint32_t kRing = 256;  // samples; a power of two

struct Sample {
  uint32_t pc;
  uint32_t lr;
};

Sample g_ring[kRing];
volatile uint32_t g_head = 0;  // only the handler writes it
uint32_t g_tail = 0;           // only the drain writes it
volatile uint32_t g_dropped = 0;
volatile uint32_t g_stride = 1;  // only the drain writes it
uint32_t g_tick = 0;             // only the handler writes it
uint32_t g_frame_start = 0;

void put_hex(char* out, uint32_t v) {
  static const char kDigits[] = "0123456789abcdef";
  for (int i = 7; i >= 0; --i, v >>= 4)
    out[i] = kDigits[v & 15];
}

}  // namespace

// The exception frame is r0-r3, r12, lr, pc, xPSR whether or not the FPU
// state follows it.
extern "C" void wio_profile_sample(const uint32_t* frame) {
  TC4->COUNT16.INTFLAG.reg = TC_INTFLAG_OVF;
  if (++g_tick % g_stride != 0)
    return;
  const uint32_t head = g_head;
  if (head - g_tail >= kRing) {
    g_dropped = g_dropped + 1;
    return;
  }
  g_ring[head % kRing] = {frame[6], frame[5]};
  g_head = head + 1;
}

// Naked: the frame is where the interrupted code's stack pointer was.
extern "C" __attribute__((naked)) void TC4_Handler(void) {
  __asm volatile(
      "tst lr, #4\n"
      "ite eq\n"
      "mrseq r0, msp\n"
      "mrsne r0, psp\n"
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

// "[PROF] <frame ms> <dropped> <stride> <pc>:<lr> ...", hex addresses, 16 a
// line; each sample stands for <stride> ticks.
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
  char line[24 + 16 * 18 + 2];
  int n = std::snprintf(line, sizeof(line), "[PROF] %lu %lu %lu",
                        static_cast<unsigned long>(frame_ms),
                        static_cast<unsigned long>(dropped),
                        static_cast<unsigned long>(stride));
  int in_line = 0;
  const uint32_t head = g_head;
  while (g_tail != head) {
    const Sample s = g_ring[g_tail % kRing];
    ++g_tail;
    line[n++] = ' ';
    put_hex(line + n, s.pc);
    line[n + 8] = ':';
    put_hex(line + n + 9, s.lr);
    n += 17;
    if (++in_line == 16 && g_tail != head) {
      line[n++] = '\n';
      Serial.write(line, n);
      n = std::snprintf(line, sizeof(line), "[PROF] + 0 0");
      in_line = 0;
    }
  }
  line[n++] = '\n';
  Serial.write(line, n);
}

#endif  // WIO_PROFILE_HZ
