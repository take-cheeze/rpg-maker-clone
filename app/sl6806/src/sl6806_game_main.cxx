// The SL6806 game firmware: plays the RPG2000/2003 game in /rpg2k on the TF
// card (sl6806_sd.cxx) or, without one, the game image in the SPI flash
// (scripts/wio/game_rom.rb, written by scripts/sl6806/upload.bash) on the P20
// Player's panel. The boot shows its steps on the panel, and anything that
// stops the game ends on a screen naming it.
//
// Two builds (app/sl6806/Makefile):
// - default: the engine runs from setup() and never gives the boot ROM its USB
//   loop back. The player becomes a USB serial port carrying the [SL6806] log;
//   power-cycling into bootloader mode is the way back to uploads.
// - DEV=1 (SL6806_DEV): poll mode. Each poll of scripts/sl6806/monitor.bash
//   runs one boot step or one frame, so USB stays up: the [SL6806] log reaches
//   the monitor, and scripts/sl6806/upload.bash replaces the firmware with no
//   power cycle (HOT_SWAP, sl6806.ld).

#include <Arduino.h>
#include <malloc.h>

#include <mruby.h>

#include <cstdio>
#include <cstring>

#include "sl6806_stats.h"
#include "sl6806_update.h"
#include "wio.hxx"
#include "wio_game.h"
#include "wio_game_rom.h"
#include "wio_profile.h"
#include "wio_scenario.h"
#include "wio_sd.h"

extern "C" unsigned rgss_wio_mrb_state_size(void);
extern "C" void sl6806_console_write(const uint8_t* buf, size_t len);
extern "C" void sl6806_flash_release(void);
bool sl6806_touch_ready(void);

namespace {

constexpr int32_t kMidX = 160;
constexpr int32_t kW = 320;
constexpr int32_t kLineH = 10;
constexpr uint16_t kWhite = 0xFFFF;
constexpr uint16_t kRed = 0xF800;
constexpr uint16_t kGrey = 0x8410;
constexpr uint16_t kYellow = 0xFFE0;

mrb_state* g_mrb = nullptr;
int32_t g_status_y = 30;
long g_frames = 0;

enum class Step { kBegin, kOpen, kNew, kFrame, kStopped };
Step g_step = Step::kBegin;
bool g_from_sd = false;
// TIMING: every kWindow frames, how long they took and the panel's, the
// keys' and the card's shares.
constexpr long kWindow = 60;
uint32_t g_window_start = 0;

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

// Set by stop(): a key restarts the board; armed once every key is released.
bool g_restartable = false;
bool g_armed = false;

// The panel and the log say why the game stopped; the steps stop running until
// a key is pressed (stop_poll), which restarts the board.
void stop(const char* title, const char* detail) {
  wio_display_set_flush_hook(nullptr);
  for (int32_t y = 0; y < 240; y += 8)
    wio_display_text(kMidX, y, kWhite, kW, " ");
  wio_display_text(kMidX, 20, kRed, kW, title);
  int32_t y = draw_wrapped(40, kWhite, detail);
  char heap[64];
  std::snprintf(heap, sizeof(heap), "heap: %u bytes in use", heap_in_use());
  draw_wrapped(y + kLineH, kGrey, heap);
  wio_display_text(kMidX, 220, kYellow, kW, "Press any key to restart");
  g_restartable = true;
  g_armed = wio_input_scan() == 0;
  const struct mallinfo mi = mallinfo();
  wio_logf("[SL6806] STOPPED: %s: %s (heap %u in use, %u free)\n", title,
           detail, static_cast<unsigned>(mi.uordblks),
           static_cast<unsigned>(mi.fordblks));
  g_step = Step::kStopped;
}

// A key press after the release of the one held at the stop restarts the
// board through the core's reset, as a power cycle would (the boot ROM then
// loads the flash firmware, or waits for a download in DEV).
void stop_poll() {
  if (!g_restartable)
    return;  // a DEV "release" stops the steps for an upload, not for a key
  const bool held = wio_input_scan() != 0;
  if (g_armed && held) {
    wio_logf("[SL6806] RESTART\n");
    delay(50);
    SCB->AIRCR = 0x05FA0004u;  // VECTKEY | SYSRESETREQ
    for (;;)
      millis();
  }
  g_armed = g_armed || !held;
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

void step_begin() {
  wio_input_init();
  if (!wio_display_begin(320, 240))
    return stop("Cannot start", "the panel did not come up");
  wio_display_text(kMidX, 10, kWhite, kW,
                   SL6806_DEV ? "rpg2k on SL6806 (dev)" : "rpg2k on SL6806");
  status(kGrey, sl6806_touch_ready() ? "Touch panel found"
                                     : "No touch panel: volume keys only");
  if (rgss_wio_mrb_state_size() != sizeof(mrb_state)) {
    char detail[96];
    std::snprintf(
        detail, sizeof(detail),
        "mrb_state is %u bytes in libmruby, %u in the firmware: rebuild both",
        rgss_wio_mrb_state_size(), static_cast<unsigned>(sizeof(mrb_state)));
    return stop("Cannot start", detail);
  }
  status(kGrey, "Looking for a game on the TF card");
  status(kWhite, wio_game_files_begin());
  g_from_sd = wio_sd_state() == WIO_SD_GAME;
  if (!g_from_sd && !wio_game_rom_present())
    return stop("No game",
                "Put the game folder's contents in /rpg2k on a FAT32 TF card, "
                "or write a game image with scripts/sl6806/upload.bash.");
  status(kGrey, "Starting the engine");
  g_step = Step::kOpen;
}

WioGameOptions g_opt;

void step_open() {
  const char* step = "";
  g_mrb = wio_game_open(g_opt, &step);
  if (!g_mrb)
    return stop("Cannot start", "mrb_open_core failed: out of memory");
  if (g_mrb->exc)
    return stop_on_exc(step);
  if (g_from_sd)
    wio_scenario_load(g_opt);
  status(kGrey, "Loading the game");
  g_step = Step::kNew;
}

void step_new() {
  if (!wio_game_new(g_mrb, g_opt, g_from_sd))
    return stop_on_exc("RPG2k.new failed");
  status(kGrey, "Game ready");
  g_window_start = millis();
  sl6806_sd_take_stats();
  sl6806_hal_take_stats();
  wio_logf("[SL6806] game started, heap %u bytes in use\n", heap_in_use());
  wio_profile_begin();
  g_step = Step::kFrame;
}

void step_frame() {
  if (!wio_game_frame(g_mrb)) {
    if (wio_game_exited(g_mrb)) {
      g_mrb->exc = nullptr;
      return stop("The game has ended",
                  "The game quit (Shutdown on the title).");
    }
    return stop_on_exc("The game stopped");
  }
  wio_profile_drain();
  if (wio_scenario_frame(g_frames))
    return stop("Scenario done",
                "the frame count in wio_scenario.txt was reached");
  char scene[64];
  if (wio_game_scene(g_mrb, scene, sizeof(scene)))
    wio_logf("[SL6806] frame %ld: scene %s, heap %u\n", g_frames, scene,
             heap_in_use());
  if (++g_frames % kWindow == 0) {
    const uint32_t now = millis();
    const SdStats sd = sl6806_sd_take_stats();
    const HalStats hal = sl6806_hal_take_stats();
    wio_logf(
        "[SL6806] %ld frames in %lu ms; %lu draws in %lu ms, panel %lu ms, "
        "input %lu "
        "ms; card: %lu blocks in %lu ms, %lu cache hits, %lu opens; heap "
        "%u\n",
        kWindow, static_cast<unsigned long>(now - g_window_start),
        static_cast<unsigned long>(hal.draws),
        static_cast<unsigned long>(hal.draw_ms),
        static_cast<unsigned long>(hal.flush_ms),
        static_cast<unsigned long>(hal.input_ms),
        static_cast<unsigned long>(sd.blocks),
        static_cast<unsigned long>(sd.ms), static_cast<unsigned long>(sd.hits),
        static_cast<unsigned long>(sd.opens), heap_in_use());
    g_window_start = now;
  }
}

void step() {
  switch (g_step) {
    case Step::kBegin:
      return step_begin();
    case Step::kOpen:
      return step_open();
    case Step::kNew:
      return step_new();
    case Step::kFrame:
      return step_frame();
    case Step::kStopped:
      return stop_poll();
  }
}

// STACK: the payload is entered on the boot ROM's stack (and, in DEV, polled
// on its USB handler's), whose size nobody has measured; the engine runs on
// this one.
constexpr size_t kStackBytes = 64 * 1024;
__attribute__((aligned(8))) uint8_t g_stack[kStackBytes];

// fn() on g_stack, back on the caller's stack when it returns. r4 is
// callee-saved, so it carries the old stack pointer across the call.
__attribute__((naked, noinline)) void on_engine_stack(void (*)(), void*) {
  __asm__ volatile(
      "push {r4, lr}\n"
      "mov r4, sp\n"
      "mov sp, r1\n"
      "blx r0\n"
      "mov sp, r4\n"
      "pop {r4, pc}\n");
}

// The port's input: "sl6806-update" hands the port to a firmware upload
// (scripts/sl6806/serial_upload.rb); in DEV, "release" puts the flash
// controller back the way the boot ROM's own flash commands expect it, ahead
// of an upload.
void read_commands() {
  static char line[24];
  static size_t len = 0;
  while (Serial.available() > 0) {
    const int c = Serial.read();
    if (c == '\r' || c == '\n') {
      line[len] = '\0';
      len = 0;
      if (std::strcmp(line, "sl6806-update") == 0) {
        wio_logf("[SL6806] UPDATE: the game pauses for an upload\n");
        const bool resumed = sl6806_update_run();
        wio_logf("[SL6806] UPDATE: %s, back to the game\n",
                 resumed ? "done" : "the host went quiet");
      }
#if SL6806_DEV
      if (std::strcmp(line, "release") == 0) {
        g_step = Step::kStopped;
        sl6806_flash_release();
        wio_logf("[SL6806] RELEASED: flash in boot ROM mode, steps stopped\n");
      }
#endif
    } else if (len + 1 < sizeof(line)) {
      line[len++] = static_cast<char>(c);
    }
  }
}

[[noreturn]] void run_forever() {
  for (;;) {
    step();
    yield();  // services the USB serial port
    read_commands();
  }
}

}  // namespace

bool sl6806_log_muted = false;

void wio_log_write(const char* text, size_t len) {
  if (!sl6806_log_muted)
    sl6806_console_write(reinterpret_cast<const uint8_t*>(text), len);
}

// No way back from operator new: the panel says so, and the board spins (in
// DEV, USB goes with it).
void wio_game_out_of_memory(size_t bytes) {
  char detail[80];
  std::snprintf(detail, sizeof(detail), "operator new: no room for %u bytes",
                static_cast<unsigned>(bytes));
  stop("Out of memory", detail);
  // The USB port keeps being served, so a new build can be uploaded.
  for (;;) {
    yield();
    read_commands();
    stop_poll();
  }
}

extern "C" uintptr_t sl6806_stack_floor(void) {
  return reinterpret_cast<uintptr_t>(g_stack);
}

void setup() {
  Serial.begin(115200);
#if !SL6806_DEV
  on_engine_stack(run_forever, g_stack + kStackBytes);
#endif
}

void loop() {
#if SL6806_DEV
  read_commands();
  on_engine_stack(step, g_stack + kStackBytes);
#endif
}
