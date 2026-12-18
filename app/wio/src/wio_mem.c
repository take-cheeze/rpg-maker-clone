// memset/memcpy/memmove: newlib-nano's copy a byte a time (four instructions each), and a frame's row clears and
// copies are most of what they are called for. These move 32-bit words when the pointers allow it. Linked before the
// libc archive, so these definitions are the ones used.
#include <stddef.h>
#include <stdint.h>

// A loop here must not be turned back into a call to the function it is.
#pragma GCC optimize("no-tree-loop-distribute-patterns")

void* memset(void* dst, int c, size_t n) {
  uint8_t* p = (uint8_t*)dst;
  const uint8_t b = (uint8_t)c;
  while (n != 0 && ((uintptr_t)p & 3) != 0) {
    *p++ = b;
    --n;
  }
  if (n >= 4) {
    const uint32_t w = b * 0x01010101u;
    uint32_t* q = (uint32_t*)p;
    for (size_t k = n >> 2; k != 0; --k)
      *q++ = w;
    p = (uint8_t*)q;
    n &= 3;
  }
  while (n != 0) {
    *p++ = b;
    --n;
  }
  return dst;
}

// Forward copy: whole words once both pointers are word-aligned together (else bytes).
static void copy_forward(uint8_t* d, const uint8_t* s, size_t n) {
  if ((((uintptr_t)d ^ (uintptr_t)s) & 3) == 0) {
    while (n != 0 && ((uintptr_t)d & 3) != 0) {
      *d++ = *s++;
      --n;
    }
    uint32_t* dw = (uint32_t*)d;
    const uint32_t* sw = (const uint32_t*)s;
    for (size_t k = n >> 2; k != 0; --k)
      *dw++ = *sw++;
    d = (uint8_t*)dw;
    s = (const uint8_t*)sw;
    n &= 3;
  }
  while (n != 0) {
    *d++ = *s++;
    --n;
  }
}

void* memcpy(void* dst, const void* src, size_t n) {
  copy_forward((uint8_t*)dst, (const uint8_t*)src, n);
  return dst;
}

void* memmove(void* dst, const void* src, size_t n) {
  uint8_t* d = (uint8_t*)dst;
  const uint8_t* s = (const uint8_t*)src;
  if ((uintptr_t)d <= (uintptr_t)s || (uintptr_t)d >= (uintptr_t)s + n) {
    copy_forward(d, s, n);
  } else {
    while (n != 0) {
      --n;
      d[n] = s[n];
    }
  }
  return dst;
}
