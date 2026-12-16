// STACK_RESERVE: the heap and the main stack share the RAM between __end__ and
// __StackTop, and the core's _sbrk only stops the break at the current stack
// pointer, so the next deeper call or interrupt writes over the newest block.
// Linked with --wrap=_sbrk (platformio.ini), this keeps STACK_RESERVE bytes
// free below the lowest stack pointer any growth was asked from (and below
// __StackLimit, when the link reserves a stack) and fails the growth with
// ENOMEM instead: malloc returns NULL, mruby collects and retries, then raises
// NoMemoryError. It must not call malloc or stdio itself.
// STACK_GUARD: the reserve is sized from measured runs, so the stack that does
// go past the heap's top faults there (a read-only MPU region of 32 bytes above
// the top, moved with it) instead of writing over the newest blocks.

#include "wio_sbrk.h"

#include <errno.h>
#include <sam.h>

#include <cstdio>
#include <cstring>

#ifndef WIO_STACK_RESERVE
#error "WIO_STACK_RESERVE comes from platformio.ini's env:wio build_flags"
#endif
// An mrbbc world's (scripts/wio/build.bash): its scenario runs go under 2 KB
// below the floor, and the guard catches what goes past the top.
#ifdef WIO_MRBBC_STACK_RESERVE
#define STACK_RESERVE WIO_MRBBC_STACK_RESERVE
#else
#define STACK_RESERVE WIO_STACK_RESERVE
#endif

extern "C" char __StackLimit;

namespace {

WioSbrkStats g_stats;

constexpr uint32_t kGuardBytes = 32;
constexpr uint32_t kGuardRegion = 7;  // the highest priority

void guard_above(uintptr_t top) {
  const uintptr_t at = (top + kGuardBytes - 1) & ~uintptr_t(kGuardBytes - 1);
  __DSB();
  MPU->RNR = kGuardRegion;
  MPU->RBAR = at;
  // XN, read-only (AP=0b110), normal memory (S, C), 2^(4+1) bytes, enabled
  MPU->RASR = MPU_RASR_XN_Msk | (6u << MPU_RASR_AP_Pos) | MPU_RASR_S_Msk |
              MPU_RASR_C_Msk | (4u << MPU_RASR_SIZE_Pos) | MPU_RASR_ENABLE_Msk;
  MPU->CTRL = MPU_CTRL_PRIVDEFENA_Msk | MPU_CTRL_ENABLE_Msk;
  __DSB();
  __ISB();
  g_stats.guard_end = at + kGuardBytes;
}

}  // namespace

extern "C" {

void* __real__sbrk(ptrdiff_t incr);
char* __real_getenv(const char* name);

// EH_POOL: libstdc++'s static constructor mallocs a 1 KB pool for throwing when
// malloc has failed (a native raise at the heap's end is a C++ throw); an mrbbc
// world keeps one object's worth (--wrap=getenv, platformio.ini).
char* __wrap_getenv(const char* name) {
#ifdef WIO_MRBBC_STACK_RESERVE
  if (name && std::strcmp(name, "GLIBCXX_TUNABLES") == 0)
    return const_cast<char*>("glibcxx.eh_pool.obj_count=1");
#endif
  return __real_getenv(name);
}

void* __wrap__sbrk(ptrdiff_t incr) {
  // An interrupt's malloc between the check and the move would see a stale top.
  uint32_t primask;
  __asm__ volatile("mrs %0, primask\n\tcpsid i" : "=r"(primask)::"memory");
  uintptr_t sp;
  __asm__ volatile("mov %0, sp" : "=r"(sp));
  uintptr_t floor = g_stats.floor;
  if (!floor) {
    const uintptr_t limit = reinterpret_cast<uintptr_t>(&__StackLimit);
    floor = limit < sp ? limit : sp;
  }
  if (sp < floor)
    floor = sp;
  g_stats.floor = floor;
  void* r;
  const uintptr_t top = reinterpret_cast<uintptr_t>(__real__sbrk(0));
  const uintptr_t room = floor > top ? floor - top : 0;
  if (incr > 0 && (room < STACK_RESERVE ||
                   static_cast<uintptr_t>(incr) > room - STACK_RESERVE)) {
    ++g_stats.refusals;
    g_stats.last_incr = static_cast<uint32_t>(incr);
    g_stats.last_top = top;
    errno = ENOMEM;
    r = reinterpret_cast<void*>(-1);
  } else {
    r = __real__sbrk(incr);
    if (r != reinterpret_cast<void*>(-1) && (incr != 0 || !g_stats.guard_end))
      guard_above(reinterpret_cast<uintptr_t>(r) + incr);
  }
  __asm__ volatile("msr primask, %0" ::"r"(primask) : "memory");
  return r;
}

uint32_t wio_sbrk_reserve(void) {
  return STACK_RESERVE;
}

const WioSbrkStats* wio_sbrk_stats(void) {
  return &g_stats;
}

int wio_sbrk_describe(char* buf, size_t len) {
  if (!g_stats.refusals)
    return 0;
  return std::snprintf(
      buf, len,
      "[Wio] heap: %lu growths refused at the %u-byte stack reserve, the last "
      "of %lu bytes at top 0x%lx (stack floor 0x%lx)",
      static_cast<unsigned long>(g_stats.refusals),
      static_cast<unsigned>(STACK_RESERVE),
      static_cast<unsigned long>(g_stats.last_incr),
      static_cast<unsigned long>(g_stats.last_top),
      static_cast<unsigned long>(g_stats.floor));
}

}  // extern "C"
