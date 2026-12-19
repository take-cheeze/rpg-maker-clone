// SCENARIO: /rpg2k/wio_scenario.txt, read off the card at boot, starts a map
// or a battle without the title screen and stops after a frame count, so a
// device run needs no button presses. Lines: "map ID X Y", "battle TROOP",
// "frames N", "mute" (silence the buzzer), "shot N" (the panel at frame N as
// /rpg2k/shot_N.bmp). No file is the normal boot. A map or battle line is the
// game's preview options (WioGameOptions), as a Renode run's config gives
// them; the map starts at its centre, X Y aside. The file is deleted as soon as
// it is read: a scenario that stops the game (out of memory) restarts the
// board from the stop screen, and must not run again on that boot.

#include "wio_scenario.h"

#include <cstdio>
#include <cstring>

#include "wio.hxx"
#include "wio_audio.hxx"
#include "wio_sd.h"

#ifdef SL6806
#define WIO_TAG "[SL6806]"
#else
#define WIO_TAG "[Wio]"
#endif

namespace {

constexpr char kFile[] = "wio_scenario.txt";

long g_frames = 0;
long g_shot_frame = 0;

#ifndef SL6806
// "tap FRAME KEY [EVERY]": the key is held for kTapFrames frames from FRAME,
// and again every EVERY frames when that is given.
constexpr int kMaxTaps = 8;
constexpr long kTapFrames = 3;
struct Tap {
  long frame;
  long every;
  uint8_t key;
};
Tap g_taps[kMaxTaps];
int g_ntaps = 0;

int key_of(const char* name) {
  static const char* const kNames[] = {"UP", "DOWN", "LEFT", "RIGHT",
                                       "A",  "B",    "C"};
  for (int i = 0; i < 7; ++i)
    if (std::strcmp(name, kNames[i]) == 0)
      return i;  // WIO_INPUT_UP.. WIO_INPUT_C are 0..6
  return -1;
}
#endif

#ifndef SL6806
// The SL6806 panel cannot be read back (wio_lcd_read there is blank).
void put_le32(uint8_t* p, uint32_t v) {
  for (int i = 0; i < 4; ++i)
    p[i] = static_cast<uint8_t>(v >> (8 * i));
}

// A 16-bit BMP, top row first.
bool write_shot(long frame) {
  char rel[40];
  std::snprintf(rel, sizeof(rel), "shot_%ld.bmp", frame);
  const int h = wio_sd_create(rel);
  if (h < 0) {
    wio_logf(WIO_TAG " SCREENSHOT: cannot create %s (%d)\n", rel, h);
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
  // A single row fits on the reserved stack and uses no RAM between shots.
  uint16_t row[w];
  for (int32_t y = 0; ok && y < static_cast<int32_t>(ht); ++y) {
    wio_lcd_read(0, y, w, 1, row);
    ok = wio_sd_write(h, row, sizeof(row)) == static_cast<int>(sizeof(row));
  }
  wio_sd_close(h);
  wio_logf(WIO_TAG " SCREENSHOT %s %s\n", rel, ok ? "saved" : "FAILED");
  return ok;
}
#endif

}  // namespace

static long g_scenario_frames = 0;

#ifndef SL6806
// The keys the scenario's taps hold now, for the input scan to add.
static uint64_t scenario_keys(void) {
  uint64_t mask = 0;
  for (int i = 0; i < g_ntaps; ++i) {
    const long since = g_frames - g_taps[i].frame;
    if (since >= 0 &&
        (g_taps[i].every ? since % g_taps[i].every : since) < kTapFrames)
      mask |= 1ull << g_taps[i].key;
  }
  return mask;
}
#endif

void wio_scenario_load(WioGameOptions& opt) {
  const int h = wio_sd_open(kFile);
  if (h < 0)
    return;
  char text[512];  // on the stack: no fixed RAM for a boot-time read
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
  const int r = wio_sd_remove(kFile);
  wio_logf(WIO_TAG " SCENARIO file %s\n", r == 0 ? "deleted" : "NOT deleted");
  text[len] = 0;
  for (char* line = text; *line;) {
    char* end = std::strchr(line, '\n');
    if (end)
      *end = 0;
    long a = 0, b = 0, c = 0;
    if (std::sscanf(line, "map %ld %ld %ld", &a, &b, &c) == 3) {
      opt.preview_map = a;
      opt.new_game = true;
      wio_logf(WIO_TAG " SCENARIO map %ld (its centre, not %ld,%ld)\n", a, b,
               c);
    } else if (std::sscanf(line, "battle %ld", &a) == 1) {
      opt.battle_troop = a;
      opt.new_game = true;
      wio_logf(WIO_TAG " SCENARIO battle troop %ld\n", a);
#ifndef SL6806
    } else if (char key[8];
               std::sscanf(line, "tap %ld %7s %ld", &a, key, &b) >= 2 &&
               key_of(key) >= 0 && g_ntaps < kMaxTaps) {
      g_taps[g_ntaps++] = {a, b > 0 ? b : 0, static_cast<uint8_t>(key_of(key))};
      wio_input_set_extra(scenario_keys);
      wio_logf(WIO_TAG " SCENARIO tap %s at frame %ld every %ld\n", key, a, b);
#endif
    } else if (std::sscanf(line, "shot %ld", &a) == 1) {
      g_shot_frame = a;
      wio_logf(WIO_TAG " SCENARIO screenshot at frame %ld\n", a);
    } else if (std::strcmp(line, "mute") == 0) {
      wio_audio_mute(1);
      wio_logf(WIO_TAG " SCENARIO mute: the buzzer is silent\n");
    } else if (std::sscanf(line, "frames %ld", &a) == 1) {
      g_scenario_frames = a;
      wio_logf(WIO_TAG " SCENARIO run %ld frames\n", a);
    } else if (*line) {
      wio_logf(WIO_TAG " SCENARIO: ignored line: %s\n", line);
    }
    if (!end)
      break;
    line = end + 1;
  }
}

bool wio_scenario_frame(long frames) {
  g_frames = frames;
#ifndef SL6806
  if (g_shot_frame && g_frames == g_shot_frame)
    write_shot(g_frames);
#endif
  if (!g_scenario_frames || g_frames < g_scenario_frames)
    return false;
  wio_logf(WIO_TAG " SCENARIO DONE after %ld frames\n", g_frames);
  return true;
}
