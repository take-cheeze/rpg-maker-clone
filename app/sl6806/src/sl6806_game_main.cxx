// The SL6806 game firmware: plays the RPG2000/2003 game image in the SPI flash
// (scripts/wio/game_rom.rb, written by scripts/sl6806/upload.bash) on the P20
// Player's panel. Built RUN_MODE=takeover: the engine runs from setup() and
// never gives the boot ROM its USB loop back, so the boot shows its steps on
// the panel, and anything that stops the game ends on a screen naming it.
// Power-cycling into bootloader mode is the way back to USB.

#include <Arduino.h>
#include <malloc.h>

#include <mruby.h>

#include <cstdio>
#include <cstring>

#include "wio.hxx"
#include "wio_game.h"
#include "wio_game_rom.h"

extern "C" unsigned rgss_wio_mrb_state_size(void);
extern "C" void sl6806_console_write(const uint8_t* buf, size_t len);
bool sl6806_touch_ready(void);

namespace {

constexpr int32_t kMidX = 160;
constexpr int32_t kW = 320;
constexpr int32_t kLineH = 10;
constexpr uint16_t kWhite = 0xFFFF;
constexpr uint16_t kRed = 0xF800;
constexpr uint16_t kGrey = 0x8410;

mrb_state* g_mrb = nullptr;
int32_t g_status_y = 30;
long g_frames = 0;

void status(uint16_t colour, const char* text) {
  wio_display_text(kMidX, g_status_y, colour, kW, text);
  g_status_y += kLineH;
  wio_logf("[SL6806] %s\n", text);
}

unsigned heap_in_use() {
  return static_cast<unsigned>(mallinfo().uordblks);
}

int32_t draw_wrapped(int32_t y, uint16_t colour, const char* text) {
  constexpr size_t kLineChars = 49;  // 6-pixel cells across the 296-pixel panel
  char line[kLineChars + 1];
  while (*text && y < 240 - kLineH) {
    size_t n = std::strlen(text);
    if (n > kLineChars) {
      n = kLineChars;
      for (size_t i = kLineChars; i > kLineChars / 2; --i)
        if (text[i] == ' ') {
          n = i;
          break;
        }
    }
    std::memcpy(line, text, n);
    line[n] = '\0';
    wio_display_text(kMidX, y, colour, kW, line);
    y += kLineH;
    text += n;
    while (*text == ' ')
      ++text;
  }
  return y;
}

// The panel says why the game stopped; it stays there until the player
// power-cycles the board.
[[noreturn]] void stop(const char* title, const char* detail) {
  wio_display_set_flush_hook(nullptr);
  for (int32_t y = 0; y < 240; y += 8)
    wio_display_text(kMidX, y, kWhite, kW, " ");
  wio_display_text(kMidX, 20, kRed, kW, title);
  int32_t y = draw_wrapped(40, kWhite, detail);
  char heap[64];
  std::snprintf(heap, sizeof(heap), "heap: %u bytes in use", heap_in_use());
  draw_wrapped(y + kLineH, kGrey, heap);
  wio_logf("[SL6806] STOPPED: %s: %s\n", title, detail);
  for (;;)
    millis();
}

void stop_on_exc(const char* title) {
  char text[200];
  wio_game_describe_exc(g_mrb, text, sizeof(text));
  const char* scene = wio_game_last_scene();
  char detail[280];
  std::snprintf(detail, sizeof(detail), "%s (scene %s, frame %ld)", text,
                scene[0] ? scene : "none", g_frames);
  stop(title, detail);
}

[[noreturn]] void run_game() {
  wio_input_init();
  if (!wio_display_begin(320, 240))
    stop("Cannot start", "the panel did not come up");
  wio_display_text(kMidX, 10, kWhite, kW, "rpg2k on SL6806");
  status(kGrey, sl6806_touch_ready() ? "Touch panel found"
                                     : "No touch panel: volume keys only");
  if (rgss_wio_mrb_state_size() != sizeof(mrb_state)) {
    char detail[96];
    std::snprintf(
        detail, sizeof(detail),
        "mrb_state is %u bytes in libmruby, %u in the firmware: rebuild both",
        rgss_wio_mrb_state_size(), static_cast<unsigned>(sizeof(mrb_state)));
    stop("Cannot start", detail);
  }
  if (!wio_game_rom_present())
    stop("No game",
         "No game image in the flash: write one with "
         "scripts/sl6806/upload.bash.");
  status(kGrey, "Starting the engine");
  WioGameOptions opt;
  const char* step = "";
  g_mrb = wio_game_open(opt, &step);
  if (!g_mrb)
    stop("Cannot start", "mrb_open_core failed: out of memory");
  if (g_mrb->exc)
    stop_on_exc(step);
  status(kGrey, "Loading the game");
  if (!wio_game_new(g_mrb, opt, false))
    stop_on_exc("RPG2k.new failed");
  status(kGrey, "Game ready");
  wio_logf("[SL6806] game started, heap %u bytes in use\n", heap_in_use());
  for (;;) {
    if (!wio_game_frame(g_mrb)) {
      if (wio_game_exited(g_mrb)) {
        g_mrb->exc = nullptr;
        stop("The game has ended", "The game quit (Shutdown on the title).");
      }
      stop_on_exc("The game stopped");
    }
    char scene[64];
    if (wio_game_scene(g_mrb, scene, sizeof(scene)))
      wio_logf("[SL6806] frame %ld: scene %s, heap %u\n", g_frames, scene,
               heap_in_use());
    ++g_frames;
  }
}

// STACK: the payload is entered on the boot ROM's stack, whose size nobody has
// measured; the engine runs on this one. The ROM's USB loop is never returned
// to (takeover), so nothing else uses the old one.
constexpr size_t kStackBytes = 64 * 1024;
__attribute__((aligned(8))) uint8_t g_stack[kStackBytes];

}  // namespace

void wio_log_write(const char* text, size_t len) {
  sl6806_console_write(reinterpret_cast<const uint8_t*>(text), len);
}

void wio_game_out_of_memory(size_t bytes) {
  char detail[80];
  std::snprintf(detail, sizeof(detail), "operator new: no room for %u bytes",
                static_cast<unsigned>(bytes));
  stop("Out of memory", detail);
}

extern "C" uintptr_t sl6806_stack_floor(void) {
  return reinterpret_cast<uintptr_t>(g_stack);
}

void setup() {
  Serial.begin(115200);
  void (*body)() = run_game;
  __asm__ volatile(
      "mov sp, %0\n"
      "blx %1\n"
      :
      : "r"(g_stack + kStackBytes), "r"(body)
      : "memory");
  __builtin_unreachable();
}

void loop() {}
