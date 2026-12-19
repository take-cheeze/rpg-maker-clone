// The Wio Terminal game firmware (env:wio): plays the RPG2000/2003 game on the
// microSD card's /rpg2k folder (or the QSPI game image) on the LCD, with the
// 5-way switch and the three top buttons (include/wio.hxx; the map is in
// app/wio/README.md), paced at 60 frames a second on millis().
//
// The boot shows its steps on the LCD and logs them with a [Wio] tag on the USB
// serial port. Anything that stops the game -- no card or game, a bad QSPI
// image (wio_qspi_xip.cxx), a gem or RPG2k.new that raised, NoMemoryError --
// ends on a screen naming it, repeated on the serial port, until a button
// restarts the board.

#include <Arduino.h>
#include <malloc.h>

#include <mruby.h>
#include <mruby/presym.h>
#include <mruby/string.h>
#include <mruby/variable.h>

#include <cstdio>
#include <cstring>

#include "wio.hxx"
#include "wio_audio.hxx"
#include "wio_game.h"
#include "wio_game_rom.h"
#include "wio_msg.h"
#include "wio_profile.h"
#include "wio_qspi_xip.h"
#include "wio_sbrk.h"
#include "wio_scenario.h"
#include "wio_sd.h"

extern "C" unsigned rgss_wio_mrb_state_size(void);

namespace {

constexpr int32_t kMidX = 160;
constexpr int32_t kPanelW = 320;
constexpr int32_t kLineH = 10;
constexpr int32_t kFontH = 8;
// The panel's built-in font is 6 pixels wide: 53 characters to a line.
constexpr size_t kLineChars = 52;
// The rgb565 colours TFT_eSPI names, without its header here.
constexpr uint16_t kWhite = 0xFFFF;
constexpr uint16_t kRed = 0xF800;
constexpr uint16_t kYellow = 0xFFE0;
constexpr uint16_t kGrey = 0x8410;

mrb_state* g_mrb = nullptr;
int32_t g_status_y = 40;
uint32_t g_fps_start = 0;
long g_frames = 0;

// A boot step on the LCD, and in the log unless the step logged it itself.
void status(uint16_t colour, const char* text, bool log = true) {
  wio_display_text(kMidX, g_status_y, colour, kPanelW, text);
  g_status_y += kLineH;
  if (log)
    wio_msg_logf(kWioMsg001, text);
}

unsigned heap_in_use() {
  return static_cast<unsigned>(mallinfo().uordblks);
}

// Lines of up to kLineChars, broken at a space where there is one.
int32_t draw_wrapped(int32_t y, uint16_t colour, const char* text) {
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
    wio_display_text(kMidX, y, colour, kPanelW, line);
    y += kLineH;
    text += n;
    while (*text == ' ')
      ++text;
  }
  return y;
}

// The screen every stop ends on: `title`, `detail` and the heap's state,
// on the LCD once and on the serial port every few seconds (a monitor opened
// later still sees it), with the user LED blinking, until a button is pressed
// and released, which restarts the board.
[[noreturn]] void stop(const char* title, const char* detail) {
  char heap[160];
  if (wio_sbrk_describe(heap, sizeof(heap)) <= 0)
    std::snprintf(heap, sizeof(heap), "[Wio] heap: %u bytes in use",
                  heap_in_use());
  // The built-in font's glyphs are kFontH high: a blank line every kFontH
  // rows covers the whole panel.
  for (int32_t y = 0; y < 240; y += kFontH)
    wio_display_text(kMidX, y, kWhite, kPanelW, " ");
  wio_display_text(kMidX, 20, kRed, kPanelW, title);
  int32_t y = draw_wrapped(40, kWhite, detail);
  draw_wrapped(y + kLineH, kGrey, heap + 6);  // without "[Wio] "
  wio_display_text(kMidX, 220, kYellow, kPanelW, "Press any button to restart");
  pinMode(LED_BUILTIN, OUTPUT);
  bool armed = wio_input_scan() == 0;
  for (uint32_t tick = 0;; ++tick) {
    // Internal, not in the message table: stop() is reached from operator new
    // (wio_game_out_of_memory), which can run before the QSPI window opens
    // (qspi_xip_check).
    if (tick % 40 == 0)
      wio_logf("[Wio] STOPPED: %s: %s\n%s\n", title, detail, heap);
    digitalWrite(LED_BUILTIN, (tick / 5) % 2 ? HIGH : LOW);
    const bool held = wio_input_scan() != 0;
    if (armed && held) {
      while (wio_input_scan() != 0)
        delay(10);
      NVIC_SystemReset();
    }
    armed = armed || !held;
    delay(50);
  }
}

void stop_on_exc(const char* title) {
  char text[200];
  wio_game_describe_exc(g_mrb, text, sizeof(text));
  // The last scene seen, not a call into the game: the heap may be exhausted.
  const char* scene = wio_game_last_scene();
  char detail[280];
  std::snprintf(detail, sizeof(detail), "%s (scene %s, frame %ld)", text,
                scene[0] ? scene : "none", g_frames);
  stop(title, detail);
}

}  // namespace

void wio_game_out_of_memory(size_t bytes) {
  char detail[80];
  std::snprintf(detail, sizeof(detail), "operator new: no room for %u bytes",
                static_cast<unsigned>(bytes));
  stop("Out of memory", detail);
}

void setup(void) {
  // A bad QSPI image stops here, on its own red screen.
  wio_qspi_xip_require();
  Serial.begin(115200);
#ifdef WIO_SERIAL_WAIT_MS
  // bring-up: the boot log is dropped until a host opens the port, so wait
  // for one (DTR) before booting
  for (const uint32_t t0 = millis();
       !Serial && millis() - t0 < WIO_SERIAL_WAIT_MS;)
    delay(10);
#endif
  wio_profile_begin();
  wio_display_begin(320, 240);
  wio_input_init();
  // buzzer audio; without it every Audio call is a silent no-op
  wio_audio_install();
  wio_display_text(kMidX, 10, kWhite, kPanelW, "rpg2k on Wio Terminal");
  status(kGrey, "Booting");

  if (rgss_wio_mrb_state_size() != sizeof(mrb_state)) {
    char detail[96];
    std::snprintf(detail, sizeof(detail),
                  "mrb_state is %u bytes in libmruby, %u in the firmware: "
                  "rebuild both",
                  rgss_wio_mrb_state_size(),
                  static_cast<unsigned>(sizeof(mrb_state)));
    stop("Cannot start", detail);
  }

  const char* files = wio_game_files_begin();
  const bool from_sd = wio_sd_state() == WIO_SD_GAME;
  status(kWhite, files, false);
  if (!from_sd && !wio_game_rom_present())
    stop("No game",
         "Put the game folder's contents in /rpg2k on a FAT32 microSD card "
         "(RPG_RT.ldb, Title, ...), then restart.");

  status(kGrey, "Starting the engine");
  WioGameOptions opt;
  const char* step = "";
  g_mrb = wio_game_open(opt, &step);
  if (!g_mrb)
    stop("Cannot start", "mrb_open_core failed: out of memory");
  if (g_mrb->exc)
    stop_on_exc(step);

  if (from_sd)
    wio_scenario_load(opt);
  status(kGrey, "Loading the game");
  if (from_sd)
    status(kGrey, "(the first boot copies it to flash: a few minutes)");
  if (!wio_game_new(g_mrb, opt, from_sd))
    stop_on_exc("RPG2k.new failed");
  wio_msg_logf(kWioMsg029, heap_in_use());
  g_fps_start = millis();
}

#ifdef WIO_FRAME_STATS
extern "C" uint32_t wio_stat_panel_us, wio_stat_idle_us, wio_stat_pushes,
    wio_stat_audio_us, wio_stat_sd_us, wio_stat_sd_opens, wio_stat_sd_miss;
namespace {
uint32_t g_win_start, g_win_max, g_win_max_frame, g_win_panel, g_win_idle,
    g_win_push, g_win_audio, g_win_sd_us, g_win_sd_opens, g_win_sd_miss;
}  // namespace
#endif

void loop(void) {
#ifdef WIO_FRAME_STATS
  const uint32_t frame_t0 = micros();
  const uint32_t panel0 = wio_stat_panel_us, idle0 = wio_stat_idle_us,
                 audio0 = wio_stat_audio_us, sd0 = wio_stat_sd_us;
#endif
  if (!wio_game_frame(g_mrb)) {
    if (wio_game_exited(g_mrb)) {
      g_mrb->exc = nullptr;
      stop("The game has ended", "The game quit (Shutdown on the title).");
    }
    stop_on_exc("The game stopped");
  }
  char scene[64];
  if (wio_game_scene(g_mrb, scene, sizeof(scene)))
    wio_msg_logf(kWioMsg030, g_frames, scene, heap_in_use());
  // FRAME_RATE: a line every 600 frames, ten seconds at full speed.
  if (wio_scenario_frame(g_frames))
    stop("Scenario done", "the frame count in wio_scenario.txt was reached");
  if (++g_frames % 600 == 0) {
    const uint32_t now = millis();
    const uint32_t ms = now - g_fps_start;
    g_fps_start = now;
    wio_msg_logf(kWioMsg031, static_cast<unsigned long>(ms),
                 static_cast<unsigned long>(600000 / (ms ? ms : 1)),
                 static_cast<unsigned long>(6000000 / (ms ? ms : 1) % 10));
  }
  wio_profile_drain();
#ifdef WIO_FRAME_STATS
  const uint32_t us = micros() - frame_t0;
  if (us > g_win_max) {
    g_win_max = us;
    g_win_max_frame = g_frames;
  }
  if (us > 100000)
    wio_logf(
        "[Wio] SLOW frame %ld: %lu ms (panel %lu, idle %lu, audio %lu, "
        "sd %lu)\n",
        g_frames, static_cast<unsigned long>(us / 1000),
        static_cast<unsigned long>((wio_stat_panel_us - panel0) / 1000),
        static_cast<unsigned long>((wio_stat_idle_us - idle0) / 1000),
        static_cast<unsigned long>((wio_stat_audio_us - audio0) / 1000),
        static_cast<unsigned long>((wio_stat_sd_us - sd0) / 1000));
  if (g_frames % 60 == 0) {
    const uint32_t now = millis();
    wio_logf(
        "[Wio] 60f %lu ms: panel %lu idle %lu audio %lu ms, %lu pushes, "
        "sd %lu ms (%lu opens, %lu missed), slowest %lu ms (frame %lu)\n",
        static_cast<unsigned long>(now - g_win_start),
        static_cast<unsigned long>((wio_stat_panel_us - g_win_panel) / 1000),
        static_cast<unsigned long>((wio_stat_idle_us - g_win_idle) / 1000),
        static_cast<unsigned long>((wio_stat_audio_us - g_win_audio) / 1000),
        static_cast<unsigned long>(wio_stat_pushes - g_win_push),
        static_cast<unsigned long>((wio_stat_sd_us - g_win_sd_us) / 1000),
        static_cast<unsigned long>(wio_stat_sd_opens - g_win_sd_opens),
        static_cast<unsigned long>(wio_stat_sd_miss - g_win_sd_miss),
        static_cast<unsigned long>(g_win_max / 1000),
        static_cast<unsigned long>(g_win_max_frame));
    g_win_start = now;
    g_win_panel = wio_stat_panel_us;
    g_win_idle = wio_stat_idle_us;
    g_win_audio = wio_stat_audio_us;
    g_win_push = wio_stat_pushes;
    g_win_sd_us = wio_stat_sd_us;
    g_win_sd_opens = wio_stat_sd_opens;
    g_win_sd_miss = wio_stat_sd_miss;
    g_win_max = 0;
  }
#endif
}
