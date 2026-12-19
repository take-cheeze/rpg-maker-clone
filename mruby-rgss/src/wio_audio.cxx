// Wio Terminal buzzer audio backend (Seeed ATSAMD51).
//
// The board has a built-in passive buzzer on WIO_BUZZER (pin 12) and no
// speaker, DAC or I2S codec, so this backend renders every channel as square
// waves through Arduino tone()/noTone(). It fills the same RgssAudioBackend
// table the desktop SDL_mixer backend fills (include/rgss_audio.hxx) and is
// installed from the firmware's setup(); Graphics.update already pumps
// rgss_audio_frame() -> update, which drives the note sequencer and the
// ME -> BGM resume below.
//
// Sound model (documented approximations, all forced by the hardware):
// - BGM/ME are Standard MIDI Files on the SD card (what RPG2k games ship).
//   A tiny bounded SMF reader extracts note-on events into a static note
//   list; anything else (WAV, MP3, OGG, unparseable MIDI) plays silence,
//   never noise. Pitch scales every note (freq = base * pitch / 100).
// - SE are short WAV blips the buzzer cannot reproduce; each plays a fixed
//   two-tone beep, pitch-scaled; it takes the buzzer from a playing BGM/ME
//   for its ~145 ms, and the melody's clock keeps running. Volume is accepted
//   and ignored: tone() is fixed 50% duty with no amplitude control, the same
//   way SDL_mixer ignores pitch. Pan is likewise accepted and ignored (mono
//   buzzer).
// - ME interrupts the BGM and the BGM resumes where it left off, mirroring
//   src/sdl_audio.cxx. bgm_pos is a wrapping millisecond counter, which is
//   all the engine's loop detection ("BGM played once") needs.
//
// Whole-TU WIO_TERMINAL guard, mirroring mruby-rgss/src/wio.cxx: the desktop,
// wasm and test builds (which glob every mruby-rgss/src/*.cxx) see nothing.

#ifdef WIO_TERMINAL

#include <Arduino.h>

#include <cstdint>
#include <cstdio>
#include <cstring>

#include "rgss_audio.hxx"

#ifdef WIO_FRAME_STATS
// WIO_FRAME_STATS (wio_game_main.cxx): microseconds inside the play calls.
extern "C" uint32_t wio_stat_audio_us;
uint32_t wio_stat_audio_us;
namespace {
struct AudioTimer {
  uint32_t t0 = micros();
  ~AudioTimer() { wio_stat_audio_us += micros() - t0; }
};
}  // namespace
#define WIO_AUDIO_TIMED() AudioTimer audio_timer_
#else
#define WIO_AUDIO_TIMED() ((void)0)
#endif

namespace {

// The board package defines WIO_BUZZER (variants/wio_terminal/variant.h).
#ifndef WIO_BUZZER
#define WIO_BUZZER (12u)
#endif

// Bounded melody storage, 8 bytes a note: a BGM keeps its first 256 notes
// (2 KB of .bss) and a one-shot ME its first 128, and a longer track plays
// those, then loops.
constexpr int kMaxBgmNotes = 256;
constexpr int kMaxMeNotes = 128;

struct Note {
  uint32_t start_ms;  // offset into the loop
  uint16_t dur_ms;    // sounded length, at most 65 s
  uint8_t pitch;      // MIDI note number
};

// Equal temperament from a MIDI note number, A4 = 440 Hz: the semitone ratios
// of one octave from flash, scaled by powers of two, so no libm and no table
// in RAM.
float midi_freq(int note) {
  static const float kSemi[12] = {1.0f,      1.059463f, 1.122462f, 1.189207f,
                                  1.259921f, 1.334840f, 1.414214f, 1.498307f,
                                  1.587401f, 1.681793f, 1.781797f, 1.887749f};
  if (note < 0)
    note = 0;
  if (note > 127)
    note = 127;
  int semis = note - 69;
  int oct = 0;
  while (semis >= 12) {
    semis -= 12;
    ++oct;
  }
  while (semis < 0) {
    semis += 12;
    --oct;
  }
  float f = 440.0f * kSemi[semis];
  for (; oct > 0; --oct)
    f *= 2.0f;
  for (; oct < 0; ++oct)
    f *= 0.5f;
  return f;
}

// --- Minimal SMF reader ----------------------------------------------------
// Reads MIDI note-ons from the first track chunk that has any, tracking a
// single tempo map (microseconds per quarter note; default 500000). Running
// status, SysEx skips and meta-event skips are handled; permission is
// read-only and streaming (1-byte lookahead), so files of any size parse
// with a fixed ~32-byte cursor. Returns the note count stored.

struct SmfCursor {
  FILE* f;
  long end;     // file offset one past this chunk
  int running;  // running status byte, or -1
};

int smf_getc(SmfCursor* c) {
  if (ftell(c->f) >= c->end)
    return -1;
  return fgetc(c->f);
}

bool smf_read_vlq(SmfCursor* c, uint32_t* out) {
  uint32_t v = 0;
  for (int i = 0; i < 4; ++i) {
    int ch = smf_getc(c);
    if (ch < 0)
      return false;
    v = (v << 7) | (static_cast<uint32_t>(ch) & 0x7f);
    if (!(ch & 0x80)) {
      *out = v;
      return true;
    }
  }
  return false;  // overlong VLQ: corrupt
}

bool smf_skip(SmfCursor* c, uint32_t n) {
  for (uint32_t i = 0; i < n; ++i) {
    if (smf_getc(c) < 0)
      return false;
  }
  return true;
}

// Parse one track chunk into notes. tempo_us_qn is in/out (meta tempo
// events update it). Returns false on any corruption (caller keeps silence).
bool smf_parse_track(FILE* f,
                     long chunk_end,
                     uint32_t* tempo_us_qn,
                     Note* notes,
                     int cap,
                     int* count,
                     uint32_t* loop_ms) {
  SmfCursor c{f, chunk_end, -1};
  uint32_t tick = 0;
  uint32_t division = 480;  // replaced by the MThd division below
  (void)division;
  // note-on state per pitch: start tick, or -1
  int32_t on_tick[128];
  for (int i = 0; i < 128; ++i)
    on_tick[i] = -1;
  uint32_t tick_us = *tempo_us_qn;  // filled by caller from header default
  // A closed note holds its start and length in ticks (the length clamped to
  // 16 bits) until smf_load_stream converts them to milliseconds.
  while (*count < cap) {
    uint32_t delta;
    if (!smf_read_vlq(&c, &delta))
      break;  // end of chunk: normal exit
    tick += delta;
    int ch = smf_getc(&c);
    if (ch < 0)
      break;
    int status;
    int first_data = -1;
    if (ch & 0x80) {
      status = ch;
      c.running = (status < 0xf0) ? status : -1;
    } else {
      if (c.running < 0)
        return false;
      status = c.running;
      first_data = ch;
    }
    int type = status & 0xf0;
    if (status == 0xff) {
      int meta = smf_getc(&c);
      uint32_t len;
      if (meta < 0 || !smf_read_vlq(&c, &len))
        return false;
      if (meta == 0x51 && len == 3) {
        // set-tempo: 3 bytes, microseconds per quarter note
        int b0 = smf_getc(&c), b1 = smf_getc(&c), b2 = smf_getc(&c);
        if (b0 < 0 || b1 < 0 || b2 < 0)
          return false;
        tick_us = (static_cast<uint32_t>(b0) << 16) |
                  (static_cast<uint32_t>(b1) << 8) | static_cast<uint32_t>(b2);
        *tempo_us_qn = tick_us;
        if (tick_us == 0)
          return false;
      } else if (!smf_skip(&c, len)) {
        return false;
      }
      continue;
    }
    if (status == 0xf0 || status == 0xf7) {
      uint32_t len;
      if (!smf_read_vlq(&c, &len) || !smf_skip(&c, len))
        return false;
      c.running = -1;
      continue;
    }
    int need = (type == 0xc0 || type == 0xd0) ? 1 : 2;
    int d0 = (first_data >= 0) ? first_data : smf_getc(&c);
    int d1 = (need == 2) ? smf_getc(&c) : 0;
    if (d0 < 0 || (need == 2 && d1 < 0))
      return false;
    if (type == 0x90 && d1 != 0) {
      // note-on (velocity 0 is note-off per the MIDI spec)
      if (d0 >= 0 && d0 < 128 && on_tick[d0] < 0)
        on_tick[d0] = static_cast<int32_t>(tick);
    } else if (type == 0x80 || (type == 0x90 && d1 == 0)) {
      if (d0 >= 0 && d0 < 128 && on_tick[d0] >= 0) {
        // close the note: convert ticks to ms with the division below
        notes[*count].start_ms = static_cast<uint32_t>(on_tick[d0]);
        const uint32_t len = tick - static_cast<uint32_t>(on_tick[d0]);
        notes[*count].dur_ms = len > 0xffff ? 0xffff : len;
        notes[*count].pitch = static_cast<uint8_t>(d0);
        (*count)++;
        on_tick[d0] = -1;
        if (*count >= cap)
          break;
      }
    }
    // other channel messages: consumed above, ignored
  }
  *loop_ms = tick;  // caller converts ticks -> ms with division + tempo
  return true;
}

// division and tempo convert queued (start_tick, dur_ticks) to ms. Stored in
// start_ms/dur_ms fields temporarily as ticks; rewritten here.
bool smf_load_stream(FILE* f,
                     Note* notes,
                     int cap,
                     int* count,
                     uint32_t* loop_ms) {
  *count = 0;
  *loop_ms = 0;
  char magic[4];
  if (fread(magic, 1, 4, f) != 4 || memcmp(magic, "MThd", 4) != 0)
    return false;
  uint8_t hdr[10];
  if (fread(hdr, 1, 10, f) != 10)
    return false;
  uint16_t division =
      (static_cast<uint16_t>(hdr[8]) << 8) | static_cast<uint16_t>(hdr[9]);
  if (division == 0 || (division & 0x8000))
    return false;  // SMPTE time division: unsupported, silence
  // MThd payload: length(4) format(2) ntracks(2) division(2)
  uint16_t ntracks =
      (static_cast<uint16_t>(hdr[6]) << 8) | static_cast<uint16_t>(hdr[7]);
  uint32_t tempo_us_qn = 500000;
  bool ok = false;
  for (uint16_t t = 0; t < ntracks && *count < cap; ++t) {
    if (fread(magic, 1, 4, f) != 4)
      break;
    uint8_t lenb[4];
    if (fread(lenb, 1, 4, f) != 4)
      break;
    uint32_t chunk_len = (static_cast<uint32_t>(lenb[0]) << 24) |
                         (static_cast<uint32_t>(lenb[1]) << 16) |
                         (static_cast<uint32_t>(lenb[2]) << 8) |
                         static_cast<uint32_t>(lenb[3]);
    long chunk_end = ftell(f) + static_cast<long>(chunk_len);
    if (memcmp(magic, "MTrk", 4) != 0) {
      if (fseek(f, chunk_end, SEEK_SET) != 0)
        break;
      continue;
    }
    uint32_t track_ticks = 0;
    if (!smf_parse_track(f, chunk_end, &tempo_us_qn, notes, cap, count,
                         &track_ticks)) {
      return false;
    }
    // One tempo map for the whole song (game BGM keeps a fixed tempo; a
    // mid-song set-tempo moves the map for the tracks parsed after it).
    // Longest track sets the loop length.
    if (track_ticks > *loop_ms)
      *loop_ms = track_ticks;
    if (fseek(f, chunk_end, SEEK_SET) != 0)
      break;
    ok = true;
  }
  if (!ok || *count == 0)
    return false;
  // ticks -> ms for every stored note and the loop length
  for (int i = 0; i < *count; ++i) {
    uint64_t s = static_cast<uint64_t>(notes[i].start_ms);
    uint64_t d = static_cast<uint64_t>(notes[i].dur_ms);
    notes[i].start_ms =
        static_cast<uint32_t>((s * tempo_us_qn) / (division * 1000u));
    const uint64_t ms = (d * tempo_us_qn) / (division * 1000u);
    notes[i].dur_ms = ms == 0 ? 1 : ms > 0xffff ? 0xffff : ms;  // sub-ms: blip
  }
  uint64_t total = static_cast<uint64_t>(*loop_ms);
  *loop_ms = static_cast<uint32_t>((total * tempo_us_qn) / (division * 1000u));
  if (*loop_ms == 0)
    *loop_ms = 1000;
  return true;
}

// Path-opening wrapper: the backend entry points hand over resolved paths,
// so the file is opened here and closed on every exit (the stream version
// above never owns it).
bool smf_load(const char* path,
              Note* notes,
              int cap,
              int* count,
              uint32_t* loop_ms) {
  FILE* f = fopen(path, "rb");
  if (!f)
    return false;
  bool ok = smf_load_stream(f, notes, cap, count, loop_ms);
  fclose(f);
  return ok;
}

// --- Sequencer ------------------------------------------------------------
// One voice: the buzzer plays one note at a time. BGM loops its note list;
// an ME preempts it one-shot, then update() resumes the BGM where the ME
// found it (same contract as the SDL backend).

struct Voice {
  Note* notes;
  int cap;
  int count = 0;
  uint32_t loop_ms = 0;  // 0 = nothing loaded (silence)
  uint32_t started = 0;  // millis() at loop start
  int pitch = 100;       // percent
  int index = 0;         // next note to sound
  bool active = false;
};

Note g_bgm_notes[kMaxBgmNotes];
Note g_me_notes[kMaxMeNotes];
Voice g_bgm = {g_bgm_notes, kMaxBgmNotes};
Voice g_me = {g_me_notes, kMaxMeNotes};
bool g_me_active = false;
uint32_t g_resume_ms = 0;  // bgm_pos captured when the ME started
uint32_t g_me_end_at = 0;  // millis() when the one-shot ME finishes

// An SE owns the buzzer until g_se_end (zero = no SE); BGM/ME keep their clock
// underneath and take the voice back after it. g_se_freq2 is the pending
// second tone (zero = none).
uint32_t g_se_freq2 = 0;
uint32_t g_se_at = 0;
uint32_t g_se_end = 0;

void voice_start(Voice* v, const char* path, int pitch) {
  v->active = false;
  v->index = 0;
  v->pitch = pitch <= 0 ? 100 : pitch;
  if (!path || !smf_load(path, v->notes, v->cap, &v->count, &v->loop_ms)) {
    v->count = 0;
    v->loop_ms = 0;
    return;  // unparseable: silence, never noise
  }
  v->started = millis();
  v->active = true;
}

void voice_stop(Voice* v) {
  v->active = false;
  v->count = 0;
}

uint32_t voice_pos(const Voice* v) {
  if (!v->active || v->loop_ms == 0)
    return 0;
  return (millis() - v->started) % v->loop_ms;
}

// Advance one voice; call every update() (pumped per frame).
uint32_t g_ringing = 0;  // frequency currently on the buzzer, else 0

bool g_muted = false;

void buzz(uint32_t freq) {
  if (g_muted)
    freq = 0;
  // re-triggering the same frequency every frame would click: only touch
  // the timer on change (rests included)
  if (freq == g_ringing)
    return;
  if (freq == 0)
    noTone(WIO_BUZZER);
  else
    tone(WIO_BUZZER, freq);
  g_ringing = freq;
}

// Silence the melody's note without cutting a ringing SE.
void quiet() {
  if (g_se_end == 0)
    buzz(0);
}

void voice_tick(Voice* v) {
  if (!v->active || v->count == 0) {
    buzz(0);
    return;
  }
  uint32_t pos = voice_pos(v);
  // find the note sounding at pos (notes are stored in file order, which is
  // start-time order within one track)
  const Note* sounding = nullptr;
  for (int i = 0; i < v->count; ++i) {
    if (v->notes[i].start_ms <= pos &&
        pos < v->notes[i].start_ms + v->notes[i].dur_ms) {
      sounding = &v->notes[i];
      break;
    }
  }
  uint32_t want = 0;
  if (sounding) {
    float f =
        midi_freq(sounding->pitch) * (static_cast<float>(v->pitch) / 100.0f);
    if (f < 30.0f)
      f = 30.0f;
    if (f > 12000.0f)
      f = 12000.0f;
    want = static_cast<uint32_t>(f + 0.5f);
  }
  buzz(want);
}

// --- Backend entry points -------------------------------------------------

void wbgm_play(const char* path,
               int volume,
               int pitch,
               int pos_ms,
               int fadein_ms) {
  WIO_AUDIO_TIMED();
  (void)volume;     // fixed 50% duty: accepted, not applied (documented)
  (void)fadein_ms;  // no amplitude control: starts at once (documented)
  (void)pos_ms;     // mid-track resume into a note list: restart (documented)
  g_me_active = false;
  quiet();
  voice_start(&g_bgm, path, pitch);
}

void wbgm_volume(int volume) {
  (void)volume;  // accepted, not applied (documented)
}

void wbgm_pan(int pan) {
  (void)pan;  // mono buzzer (documented)
}

void wbgm_stop(void) {
  voice_stop(&g_bgm);
  g_me_active = false;
  quiet();
}

void wbgm_fade(int ms) {
  (void)ms;  // no amplitude control: halt (documented)
  wbgm_stop();
}

int wbgm_pos(void) {
  if (g_me_active)
    return 0;  // ME owns the voice: BGM position unknown meanwhile
  return static_cast<int>(voice_pos(&g_bgm));
}

void wme_play(const char* path, int volume, int pitch, int fadein_ms) {
  WIO_AUDIO_TIMED();
  (void)volume;
  (void)fadein_ms;
  if (!g_me_active)
    g_resume_ms = voice_pos(&g_bgm);  // capture once per ME (SDL rule)
  g_me_active = true;
  quiet();
  voice_start(&g_me, path, pitch);
  // one-shot: the ME's own loop length is its play length
  g_me_end_at = millis() + (g_me.loop_ms == 0 ? 1 : g_me.loop_ms);
}

void wme_stop(void) {
  if (!g_me_active)
    return;
  g_me_active = false;
  voice_stop(&g_me);
  // resume the BGM where the ME found it (SDL replay_bgm rule)
  quiet();
  uint32_t loop = g_bgm.loop_ms == 0 ? 1 : g_bgm.loop_ms;
  g_bgm.started = millis() - (g_resume_ms % loop);
  g_bgm.index = 0;
}

void wme_fade(int ms) {
  (void)ms;  // no amplitude control: same as stop (documented)
  wme_stop();
}

// SE: a two-tone beep, pitch-scaled. WAV content is not decoded on this
// target; every SE is audible and distinct by timing, never silent. The first
// tone rings immediately (duration-bounded); update() fires the second.
void wse_play(const char* path, int volume, int pitch, int pan) {
  (void)path;
  (void)volume;
  (void)pan;
  float base = 660.0f * (static_cast<float>(pitch <= 0 ? 100 : pitch) / 100.0f);
  if (base < 30.0f)
    base = 30.0f;
  if (base > 12000.0f)
    base = 12000.0f;
  uint32_t f1 = static_cast<uint32_t>(base + 0.5f);
  buzz(f1);
  g_se_freq2 = static_cast<uint32_t>(base * 1.335f + 0.5f);  // a fourth up
  g_se_at = millis() + 75;
  g_se_end = g_se_at + 70;
}

void wse_stop(void) {
  // the melody (if any) takes the voice back on the next update()
  g_se_freq2 = 0;
  g_se_end = 0;
  buzz(0);
}

void wupdate(void) {
  uint32_t now = millis();
  if (g_me_active && (int32_t)(now - g_me_end_at) >= 0)
    wme_stop();  // one-shot done: resume the BGM where it left off
  if (g_se_end != 0) {
    if ((int32_t)(now - g_se_end) < 0) {
      if (g_se_freq2 != 0 && (int32_t)(now - g_se_at) >= 0) {
        buzz(g_se_freq2);
        g_se_freq2 = 0;
      }
      return;
    }
    g_se_end = 0;
    g_se_freq2 = 0;
  }
  voice_tick(g_me_active ? &g_me : &g_bgm);
}

int wmidi_available(void) {
  return 1;  // .mid parses to real melodies above
}

const RgssAudioBackend kBuzzerBackend = {
    wbgm_play,       wbgm_volume,
    wbgm_pan,        wbgm_stop,
    wbgm_fade,       wbgm_pos,
    nullptr,         nullptr,
    nullptr,         nullptr,  // no BGS on a beeper
    wme_play,        wme_stop,
    wme_fade,        wse_play,
    wse_stop,        wupdate,
    nullptr,         nullptr,
    nullptr,         nullptr,  // loose files only
    wmidi_available, RGSS_AUDIO_MIDI_ONLY | RGSS_AUDIO_SE_PATHLESS,
};

}  // namespace

#ifdef WIO_TERMINAL
// wio_audio.hxx: the tone stops at once when muted, and stays off until
// unmuted.
extern "C" void wio_audio_mute(int on) {
  g_muted = on != 0;
  if (g_muted)
    buzz(0);
}
#endif  // WIO_TERMINAL

extern "C" void wio_audio_install(void) {
  rgss_audio_install_backend(&kBuzzerBackend);
}

// Direct access to the installed table for bare-metal tests (no gem linked).
extern "C" const RgssAudioBackend* wio_audio_backend(void) {
  return &kBuzzerBackend;
}

#endif  // WIO_TERMINAL
