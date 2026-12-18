// WIO_INPUT_LATCH: a frame can take longer than a button tap, so the buttons
// are sampled from the 1 ms SysTick and presses kept until the game reads them.
// No Arduino or mruby here: app/wio/test/input_latch_test.cxx runs it on a
// host.

#pragma once

#include <cstdint>

class WioInputLatch {
 public:
  // Keys 0..kKeys-1 (WIO_INPUT_UP..WIO_INPUT_C), the ones with a pin.
  static constexpr int kKeys = 7;
  // A level counts once this many samples in a row show it.
  static constexpr uint8_t kDebounceSamples = 5;

  // One sample of the pins, a bit per held key.
  void sample(uint32_t raw) {
    for (int i = 0; i < kKeys; ++i) {
      const uint32_t bit = 1u << i;
      if (!((raw ^ held_) & bit)) {
        run_[i] = 0;
      } else if (++run_[i] >= kDebounceSamples) {
        run_[i] = 0;
        held_ ^= bit;
        pressed_ |= held_ & bit;
      }
    }
  }

  // The keys held now, and those pressed since the last take. The caller keeps
  // sample() out while this runs.
  void take(uint32_t* held, uint32_t* pressed) {
    *held = held_;
    *pressed = pressed_;
    pressed_ = 0;
  }

 private:
  uint32_t held_ = 0;
  uint32_t pressed_ = 0;
  uint8_t run_[kKeys] = {};
};

// One poll's transitions: send(key, press) for RGSS::Input. A press that was
// already over by this poll is sent now and released on the next, so trigger?
// and press? see it for a frame. A new press of a key still reported held is
// sent again. Returns the keys now reported held, the next call's `prev`.
template <class Send>
uint64_t wio_input_apply(uint64_t prev,
                         uint64_t held,
                         uint64_t pressed,
                         Send send) {
  const uint64_t cur = held | pressed;
  for (uint64_t left = (prev ^ cur) | pressed; left; left &= left - 1) {
    const int key = __builtin_ctzll(left);
    send(key, (cur >> key & 1) != 0);
  }
  return cur;
}
