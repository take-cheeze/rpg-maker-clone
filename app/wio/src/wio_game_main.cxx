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
#include "wio_sd.h"

extern "C" unsigned rgss_wio_mrb_state_size(void);

void apply_scenario(mrb_state* M);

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
    apply_scenario(g_mrb);
  status(kGrey, "Loading the game");
  if (from_sd)
    status(kGrey, "(the first boot copies it to flash: a few minutes)");
  if (!wio_game_new(g_mrb, opt, from_sd))
    stop_on_exc("RPG2k.new failed");
  wio_msg_logf(kWioMsg029, heap_in_use());
  g_fps_start = millis();
}

// SCENARIO: /rpg2k/wio_scenario.txt, read off the card at boot, starts a map
// or a battle without the title screen and stops after a frame count, so a
// device run needs no button presses. Lines: "map ID X Y", "battle TROOP",
// "frames N", "mute" (silence the buzzer). No file is the normal boot. The Ruby
// side reads the values as $wio_scenario_map, _x, _y, _troop
// (mruby-rpg2k/mrblib/main.rb).
long g_scenario_frames = 0;

void set_global(mrb_state* M, const char* name, long v) {
  mrb_gv_set(M, mrb_intern_cstr(M, name),
             mrb_fixnum_value(static_cast<mrb_int>(v)));
}

// SCREENSHOT: the panel as it is when a "shot N" scenario line's frame ends,
// saved as /rpg2k/shot_N.bmp (a 16-bit BMP, top row first). Read back a few
// rows at a time, so no frame-sized buffer is needed.
long g_shot_frame = 0;
constexpr int32_t kShotRows = 4;

void put_le32(uint8_t* p, uint32_t v) {
  for (int i = 0; i < 4; ++i)
    p[i] = static_cast<uint8_t>(v >> (8 * i));
}

bool write_shot(long frame) {
  char rel[40];
  std::snprintf(rel, sizeof(rel), "shot_%ld.bmp", frame);
  const int h = wio_sd_create(rel);
  if (h < 0) {
    wio_logf("[Wio] SCREENSHOT: cannot create %s (%d)\n", rel, h);
    return false;
  }
  const uint32_t w = 320, ht = 240;
  const uint32_t data = w * ht * 2;
  uint8_t head[66] = {'B', 'M'};
  put_le32(head + 2, 66 + data);
  put_le32(head + 10, 66);
  put_le32(head + 14, 40);
  put_le32(head + 18, w);
  put_le32(head + 22, static_cast<uint32_t>(-static_cast<int32_t>(ht)));
  head[26] = 1;
  head[28] = 16;
  put_le32(head + 30, 3);  // BI_BITFIELDS
  put_le32(head + 34, data);
  put_le32(head + 54, 0xF800);
  put_le32(head + 58, 0x07E0);
  put_le32(head + 62, 0x001F);
  bool ok = wio_sd_write(h, head, sizeof(head)) == sizeof(head);
  static uint16_t rows[kShotRows * 320];
  for (int32_t y = 0; ok && y < static_cast<int32_t>(ht); y += kShotRows) {
    wio_lcd_read(0, y, w, kShotRows, rows);
    ok = wio_sd_write(h, rows, sizeof(rows)) == static_cast<int>(sizeof(rows));
  }
  wio_sd_close(h);
  wio_logf("[Wio] SCREENSHOT %s %s\n", rel, ok ? "saved" : "FAILED");
  return ok;
}

void apply_scenario(mrb_state* M) {
  const int h = wio_sd_open("wio_scenario.txt");
  if (h < 0)
    return;
  static char text[512];
  size_t len = 0;
  for (;;) {
    const int n = wio_sd_read(h, text + len, sizeof(text) - 1 - len);
    if (n <= 0)
      break;
    len += static_cast<size_t>(n);
    if (len >= sizeof(text) - 1)
      break;
  }
  wio_sd_close(h);
  text[len] = 0;
  for (char* line = text; *line;) {
    char* end = std::strchr(line, '\n');
    if (end)
      *end = 0;
    long a = 0, b = 0, c = 0;
    if (std::sscanf(line, "map %ld %ld %ld", &a, &b, &c) == 3) {
      set_global(M, "$wio_scenario_map", a);
      set_global(M, "$wio_scenario_x", b);
      set_global(M, "$wio_scenario_y", c);
      wio_logf("[Wio] SCENARIO map %ld at %ld,%ld\n", a, b, c);
    } else if (std::sscanf(line, "battle %ld", &a) == 1) {
      set_global(M, "$wio_scenario_troop", a);
      wio_logf("[Wio] SCENARIO battle troop %ld\n", a);
    } else if (std::sscanf(line, "shot %ld", &a) == 1) {
      g_shot_frame = a;
      wio_logf("[Wio] SCENARIO screenshot at frame %ld\n", a);
    } else if (std::strcmp(line, "mute") == 0) {
      wio_audio_mute(1);
      wio_logf("[Wio] SCENARIO mute: the buzzer is silent\n");
    } else if (std::sscanf(line, "frames %ld", &a) == 1) {
      g_scenario_frames = a;
      wio_logf("[Wio] SCENARIO run %ld frames\n", a);
    } else if (*line) {
      wio_logf("[Wio] SCENARIO: ignored line: %s\n", line);
    }
    if (!end)
      break;
    line = end + 1;
  }
}

void loop(void) {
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
  if (g_shot_frame && g_frames == g_shot_frame)
    write_shot(g_frames);
  if (g_scenario_frames && g_frames >= g_scenario_frames) {
    wio_logf("[Wio] SCENARIO DONE after %ld frames\n", g_frames);
    stop("Scenario done", "the frame count in wio_scenario.txt was reached");
  }
  if (++g_frames % 600 == 0) {
    const uint32_t now = millis();
    const uint32_t ms = now - g_fps_start;
    g_fps_start = now;
    wio_msg_logf(kWioMsg031, static_cast<unsigned long>(ms),
                 static_cast<unsigned long>(600000 / (ms ? ms : 1)),
                 static_cast<unsigned long>(6000000 / (ms ? ms : 1) % 10));
  }
  wio_profile_drain();
}
