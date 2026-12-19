// WIO_INPUT_LATCH (include/wio_input_latch.hxx): taps shorter than a frame.

#include "wio_input_latch.hxx"

#include <cstdio>
#include <string>

namespace {

constexpr uint32_t kDown = 1u << 1;
int g_failed = 0;

// The latch and the bridge's state, and what one poll sends: "+1" a press of
// key 1, "-1" its release.
struct Pad {
  WioInputLatch latch;
  uint64_t prev = 0;

  void run(uint32_t raw, int ms) {
    while (ms-- > 0)
      latch.sample(raw);
  }

  std::string poll() {
    uint32_t held = 0, pressed = 0;
    latch.take(&held, &pressed);
    std::string sent;
    prev = wio_input_apply(prev, held, pressed, [&](int key, bool press) {
      sent += (press ? "+" : "-") + std::to_string(key);
    });
    return sent;
  }
};

void expect(const std::string& got, const char* want, int line) {
  if (got == want)
    return;
  std::printf("line %d: sent \"%s\", want \"%s\"\n", line, got.c_str(), want);
  ++g_failed;
}

#define EXPECT_POLL(pad, want) expect((pad).poll(), want, __LINE__)

}  // namespace

int main() {
  {  // a tap between two polls: press now, release next, then nothing
    Pad p;
    p.run(kDown, 30);
    p.run(0, 90);
    EXPECT_POLL(p, "+1");
    EXPECT_POLL(p, "-1");
    EXPECT_POLL(p, "");
  }
  {  // a held key is pressed once: repeat counts from there
    Pad p;
    p.run(kDown, 120);
    EXPECT_POLL(p, "+1");
    p.run(kDown, 120);
    EXPECT_POLL(p, "");
    p.run(0, 120);
    EXPECT_POLL(p, "-1");
  }
  {  // a poll before the debounce settles sees nothing, not two presses
    Pad p;
    p.run(kDown, WioInputLatch::kDebounceSamples - 1);
    EXPECT_POLL(p, "");
    p.run(kDown, 1);
    EXPECT_POLL(p, "+1");
    EXPECT_POLL(p, "");
  }
  {  // contact bounce neither presses nor releases
    Pad p;
    for (int i = 0; i < 20; ++i) {
      p.run(kDown, 2);
      p.run(0, 2);
    }
    EXPECT_POLL(p, "");
    p.run(kDown, 30);
    EXPECT_POLL(p, "+1");
    for (int i = 0; i < 20; ++i) {
      p.run(0, 2);
      p.run(kDown, 2);
    }
    EXPECT_POLL(p, "");
  }
  {  // let go and pressed again between polls: a new press
    Pad p;
    p.run(kDown, 30);
    EXPECT_POLL(p, "+1");
    p.run(0, 30);
    p.run(kDown, 30);
    EXPECT_POLL(p, "+1");
    EXPECT_POLL(p, "");
  }
  return g_failed ? 1 : 0;
}
