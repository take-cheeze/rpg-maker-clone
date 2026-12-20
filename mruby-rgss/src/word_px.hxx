#pragma once

#include <cstdint>
#include <cstring>

namespace rgss {

// Four bytes as one word. On the V99's CK803 std::memcpy from a byte pointer is
// a library call, so there the usual aligned case is made one load or store.
__attribute__((always_inline)) inline uint32_t load32(const uint8_t* p) {
  uint32_t v;
#if defined(__CSKY__)
  if ((reinterpret_cast<uintptr_t>(p) & 3) == 0) {
    std::memcpy(&v, __builtin_assume_aligned(p, 4), 4);
    return v;
  }
#endif
  std::memcpy(&v, p, 4);
  return v;
}

__attribute__((always_inline)) inline void store32(uint8_t* p, uint32_t v) {
#if defined(__CSKY__)
  if ((reinterpret_cast<uintptr_t>(p) & 3) == 0) {
    std::memcpy(__builtin_assume_aligned(p, 4), &v, 4);
    return;
  }
#endif
  std::memcpy(p, &v, 4);
}

}  // namespace rgss
