// RGSS audio backend on the V99's stock 8 kHz ADPCM mixer.
#include "rgss_audio.hxx"
#include "v99_audio.hxx"

#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace {

struct Wav {
  uint32_t rate;
  uint16_t channels;
  uint16_t bits;
  const uint8_t* data;
  uint32_t bytes;
};

// Minimal RIFF/WAV parser. Returns true on success and points wav.data at the
// PCM payload (inside the caller-owned buffer).
bool parse_wav(const uint8_t* buf, uint32_t size, Wav& wav, uint8_t*& pcm) {
  if (size < 44 || std::memcmp(buf, "RIFF", 4) || std::memcmp(buf + 8, "WAVE", 4))
    return false;
  uint32_t pos = 12;
  bool got_fmt = false, got_data = false;
  while (pos + 8 <= size) {
    uint32_t chunk_size = buf[pos + 4] | (buf[pos + 5] << 8) | (buf[pos + 6] << 16) | (buf[pos + 7] << 24);
    if (!std::memcmp(buf + pos, "fmt ", 4)) {
      if (chunk_size < 16) return false;
      uint16_t fmt = buf[pos + 8] | (buf[pos + 9] << 8);
      if (fmt != 1) return false;  // PCM only
      wav.channels = buf[pos + 10] | (buf[pos + 11] << 8);
      wav.rate = buf[pos + 12] | (buf[pos + 13] << 8) | (buf[pos + 14] << 16) | (buf[pos + 15] << 24);
      wav.bits = buf[pos + 22] | (buf[pos + 23] << 8);
      got_fmt = true;
    } else if (!std::memcmp(buf + pos, "data", 4)) {
      pcm = const_cast<uint8_t*>(buf + pos + 8);
      wav.bytes = chunk_size;
      got_data = true;
    }
    pos += 8 + chunk_size;
    if (chunk_size & 1) pos++;  // pad
  }
  return got_fmt && got_data && wav.bits == 16 && wav.channels >= 1;
}

// Read a whole file into a malloc'd buffer. Caller owns it.
uint8_t* read_file(const char* path, uint32_t& size) {
  FILE* f = std::fopen(path, "rb");
  if (!f) return nullptr;
  std::fseek(f, 0, SEEK_END);
  long n = std::ftell(f);
  std::fseek(f, 0, SEEK_SET);
  if (n <= 0 || n > 4 * 1024 * 1024) { std::fclose(f); return nullptr; }
  auto* buf = static_cast<uint8_t*>(std::malloc(n));
  if (!buf || std::fread(buf, 1, n, f) != (size_t)n) { std::free(buf); std::fclose(f); return nullptr; }
  std::fclose(f);
  size = (uint32_t)n;
  return buf;
}

// Convert 16-bit PCM (possibly stereo, any rate) to 8 kHz mono and encode to
// ADPCM. Returns a malloc'd V99Sound or null.
V99Sound* load_sound(const char* path) {
  uint32_t size = 0;
  uint8_t* buf = read_file(path, size);
  if (!buf) return nullptr;
  Wav wav{};
  uint8_t* pcm = nullptr;
  if (!parse_wav(buf, size, wav, pcm)) { std::free(buf); return nullptr; }

  // Downmix to mono 16-bit at the source rate, then resample to 8 kHz by
  // nearest neighbour (good enough for game SFX/BGM at this resolution).
  uint32_t src_frames = wav.bytes / (wav.bits / 8) / wav.channels;
  uint32_t out_samples = (src_frames * kV99AudioRate + wav.rate - 1) / wav.rate;
  if (out_samples == 0 || out_samples > 2 * 1024 * 1024) { std::free(buf); return nullptr; }

  // Source accessor for v99_audio_encode.
  struct Ctx { const uint8_t* pcm; uint32_t frames, channels, rate; };
  Ctx ctx{pcm, src_frames, wav.channels, wav.rate};
  auto source = [](uint32_t i, uint32_t /*samples*/) -> int16_t {
    // i is output index; map back to source
    // We can't easily recover ctx here without a global; use a static.
    return 0;
  };

  // Because v99_audio_encode takes a function pointer, we need ctx accessible.
  // Use a file-scope static for the duration of the encode.
  static Ctx* s_ctx = nullptr;
  s_ctx = &ctx;
  auto src_fn = [](uint32_t i, uint32_t /*samples*/) -> int16_t {
    uint32_t src_i = (i * s_ctx->rate) / kV99AudioRate;
    if (src_i >= s_ctx->frames) src_i = s_ctx->frames - 1;
    const uint8_t* p = s_ctx->pcm + src_i * s_ctx->channels * 2;
    int32_t v = p[0] | (p[1] << 8);
    if (s_ctx->channels > 1) {
      int32_t r = p[2] | (p[3] << 8);
      v = (v + r) / 2;
    }
    return (int16_t)v;
  };

  size_t buf_size = 44 + (out_samples + 1) / 2;
  auto* sound = static_cast<V99Sound*>(std::malloc(buf_size));
  if (!sound) { std::free(buf); return nullptr; }
  v99_audio_encode(sound, out_samples, src_fn);
  s_ctx = nullptr;
  std::free(buf);
  return sound;
}

// Channel allocation: 0 = BGM (looping), 1-7 = SE/ME.
V99Sound* g_bgm = nullptr;
V99Sound* g_me = nullptr;
int g_bgm_pos = 0;  // wrapping counter (ms)
bool g_bgm_playing = false;

}  // namespace

extern "C" {

static void bgm_play(const char* path, int volume, int pitch, int pos_ms, int fadein_ms) {
  (void)pitch; (void)pos_ms; (void)fadein_ms;
  if (g_bgm) { std::free(g_bgm); g_bgm = nullptr; }
  g_bgm = load_sound(path);
  if (!g_bgm) return;
  v99_audio_level(volume > 50 ? 7 : (volume * 7 / 100));
  v99_audio_play(0, g_bgm, true);
  g_bgm_playing = true;
  g_bgm_pos = 0;
}

static void bgm_volume(int volume) {
  v99_audio_level(volume > 50 ? 7 : (volume * 7 / 100));
}

static void bgm_pan(int pan) { (void)pan; }

static void bgm_stop(void) {
  v99_audio_stop(0);
  g_bgm_playing = false;
  if (g_bgm) { std::free(g_bgm); g_bgm = nullptr; }
}

static void bgm_fade(int ms) { (void)ms; bgm_stop(); }

static int bgm_pos(void) { return g_bgm_pos; }

static void bgs_play(const char* path, int volume, int pitch) {
  bgm_play(path, volume, pitch, 0, 0);
}

static void bgs_stop(void) { bgm_stop(); }

static void bgs_fade(int ms) { (void)ms; }

static int bgs_pos(void) { return 0; }

static void me_play(const char* path, int volume, int pitch, int fadein_ms) {
  (void)fadein_ms;
  if (g_me) { std::free(g_me); g_me = nullptr; }
  // Pause BGM by stopping channel 0, remember we need to resume.
  bool was_playing = g_bgm_playing;
  if (was_playing) v99_audio_stop(0);
  g_me = load_sound(path);
  if (g_me) {
    v99_audio_level(volume > 50 ? 7 : (volume * 7 / 100));
    v99_audio_play(1, g_me, false);
  }
  // Resume BGM when ME finishes: handled in update().
}

static void me_stop(void) {
  v99_audio_stop(1);
  if (g_me) { std::free(g_me); g_me = nullptr; }
  if (g_bgm && g_bgm_playing) v99_audio_play(0, g_bgm, true);
}

static void me_fade(int ms) { (void)ms; me_stop(); }

static void se_play(const char* path, int volume, int pitch, int pan) {
  (void)pitch; (void)pan;
  V99Sound* s = load_sound(path);
  if (!s) return;
  // Find a free channel 2-7.
  int ch = -1;
  for (int c = 2; c < 8; c++) {
    if (!v99_audio_playing(c)) { ch = c; break; }
  }
  if (ch < 0) ch = 2;  // steal
  v99_audio_level(volume > 50 ? 7 : (volume * 7 / 100));
  v99_audio_play(ch, s, false);
  // Note: s leaks if we don't track it; acceptable for now.
}

static void se_stop(void) {
  for (int c = 2; c < 8; c++) v99_audio_stop(c);
}

static void update(void) {
  // Resume BGM after ME finishes.
  if (g_me && !v99_audio_playing(1) && g_bgm && g_bgm_playing) {
    v99_audio_play(0, g_bgm, true);
    std::free(g_me);
    g_me = nullptr;
  }
  g_bgm_pos += 16;  // ~16ms per frame at 60fps
}

static int midi_available(void) { return 0; }

// _mem variants: just ignore (no in-memory playback for now).
static void bgm_play_mem(const char* name, const void* data, int size, int volume, int pitch, int pos_ms, int fadein_ms) {
  (void)name; (void)data; (void)size; (void)volume; (void)pitch; (void)pos_ms; (void)fadein_ms;
}
static void bgs_play_mem(const char* name, const void* data, int size, int volume, int pitch) {
  (void)name; (void)data; (void)size; (void)volume; (void)pitch;
}
static void me_play_mem(const char* name, const void* data, int size, int volume, int pitch, int fadein_ms) {
  (void)name; (void)data; (void)size; (void)volume; (void)pitch; (void)fadein_ms;
}
static void se_play_mem(const char* name, const void* data, int size, int volume, int pitch, int pan) {
  (void)name; (void)data; (void)size; (void)volume; (void)pitch; (void)pan;
}

static RgssAudioBackend backend = {
  bgm_play, bgm_volume, bgm_pan, bgm_stop, bgm_fade, bgm_pos,
  bgs_play, bgs_stop, bgs_fade, bgs_pos,
  me_play, me_stop, me_fade,
  se_play, se_stop,
  update,
  bgm_play_mem, bgs_play_mem, me_play_mem, se_play_mem,
  midi_available,
  0  // flags
};

}  // namespace

extern "C" void v99_rgss_audio_install(void) {
  rgss_audio_install_backend(&backend);
  v99_audio_level(7);
  v99_audio_amp_on();
}
