// awa-tts backend for RGSS::Tts.
//
// Uses sizumita/awa-tts (Apache-2.0, 3rd/awa-tts) as a tiny on-device
// synthesizer. A default voice model is embedded (awa-voice-2kb.k2fn) so TTS
// works out of the box; --awa_tts_model overrides it with a file path, and
// --awa_tts_model=off disables it. Missing/invalid models make the backend
// unavailable (RGSS::Tts.available? returns false).
//
// Playback uses SDL_mixer when available (desktop / emscripten / android). On
// builds without SDL_mixer the engine can still be loaded but no playback
// backend is installed (available stays false) — the RGSS::Tts API remains
// registered so scripts don't need platform guards.

#include "rgss_tts.hxx"

#if defined(__has_include)
#if __has_include(<SDL2/SDL_mixer.h>)
#include <SDL2/SDL.h>
#include <SDL2/SDL_mixer.h>
#define AWA_TTS_HAS_SDL_MIXER 1
#elif __has_include(<SDL_mixer.h>)
#include <SDL2/SDL.h>
#include <SDL_mixer.h>
#define AWA_TTS_HAS_SDL_MIXER 1
#endif
#endif

#include <ng-log/logging.h>

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#if defined(__has_include)
#if __has_include("awa_tts_embedded_model.hxx")
#include "awa_tts_embedded_model.hxx"
#define AWA_TTS_HAS_EMBEDDED_MODEL 1
#endif
#endif

namespace {

bool g_init_attempted = false;
bool g_available = false;

#if defined(AWA_TTS_HAS_SDL_MIXER)
int g_channel = -1;
Mix_Chunk* g_chunk = nullptr;
#endif

std::string g_voice_model_path;

struct AwaEngine;

extern "C" {
AwaEngine* awa_engine_create(void);
void awa_engine_destroy(AwaEngine*);
int awa_engine_load(AwaEngine*, const uint8_t*, int);
int awa_engine_synth(const AwaEngine*, const char*, float**);
void awa_pcm_free(float*);
}

AwaEngine* g_engine = nullptr;

static bool read_file(const std::string& path, std::vector<uint8_t>& out) {
  FILE* f = std::fopen(path.c_str(), "rb");
  if (!f)
    return false;
  std::fseek(f, 0, SEEK_END);
  long n = std::ftell(f);
  std::fseek(f, 0, SEEK_SET);
  if (n <= 0) {
    std::fclose(f);
    return false;
  }
  out.resize((size_t)n);
  size_t got = std::fread(out.data(), 1, out.size(), f);
  std::fclose(f);
  return got == out.size();
}

#if defined(AWA_TTS_HAS_SDL_MIXER)
void free_chunk() {
  if (g_channel >= 0) {
    Mix_HaltChannel(g_channel);
    g_channel = -1;
  }
  if (g_chunk) {
    Mix_FreeChunk(g_chunk);
    g_chunk = nullptr;
  }
}

// Build a WAV in memory from float mono PCM (24kHz).
static std::vector<uint8_t> make_wav16(const float* pcm, int n, int sr) {
  const uint32_t data_bytes = (uint32_t)n * 2u;
  const uint32_t byte_rate = (uint32_t)sr * 2u;
  std::vector<uint8_t> out(44 + data_bytes);
  uint8_t* p = out.data();
  auto w4 = [&](uint32_t v) {
    p[0] = v & 0xff;
    p[1] = (v >> 8) & 0xff;
    p[2] = (v >> 16) & 0xff;
    p[3] = (v >> 24) & 0xff;
    p += 4;
  };
  auto w2 = [&](uint16_t v) {
    p[0] = v & 0xff;
    p[1] = (v >> 8) & 0xff;
    p += 2;
  };
  std::memcpy(p, "RIFF", 4);
  p += 4;
  w4(36u + data_bytes);
  std::memcpy(p, "WAVEfmt ", 8);
  p += 8;
  w4(16);
  w2(1);  // PCM
  w2(1);  // mono
  w4((uint32_t)sr);
  w4(byte_rate);
  w2(2);   // block align
  w2(16);  // bits
  std::memcpy(p, "data", 4);
  p += 4;
  w4(data_bytes);
  for (int i = 0; i < n; i++) {
    float x = pcm[i];
    if (x > 1.0f)
      x = 1.0f;
    if (x < -1.0f)
      x = -1.0f;
    int v = (int)(x * 32767.0f);
    *p++ = (uint8_t)(v & 0xff);
    *p++ = (uint8_t)((v >> 8) & 0xff);
  }
  return out;
}
#endif

int available_fn(void) {
  return g_available ? 1 : 0;
}

void speak_fn(const char* utf8_text) {
#if defined(AWA_TTS_HAS_SDL_MIXER)
  if (!g_available || !utf8_text || !*utf8_text)
    return;
  float* pcm = nullptr;
  int n = awa_engine_synth(g_engine, utf8_text, &pcm);
  if (n <= 0 || !pcm) {
    LOG(WARNING) << "Tts(awa): synthesis failed";
    return;
  }
  std::vector<uint8_t> wav = make_wav16(pcm, n, 24000);
  awa_pcm_free(pcm);
  free_chunk();
  SDL_RWops* rw = SDL_RWFromConstMem(wav.data(), (int)wav.size());
  if (!rw) {
    LOG(WARNING) << "Tts(awa): SDL_RWFromConstMem failed: " << SDL_GetError();
    return;
  }
  g_chunk = Mix_LoadWAV_RW(rw, 1);
  if (!g_chunk) {
    LOG(WARNING) << "Tts(awa): failed to decode wav: " << Mix_GetError();
    return;
  }
  g_channel = Mix_PlayChannel(-1, g_chunk, 0);
  if (g_channel < 0) {
    LOG(WARNING) << "Tts(awa): Mix_PlayChannel failed: " << Mix_GetError();
    Mix_FreeChunk(g_chunk);
    g_chunk = nullptr;
  }
#else
  (void)utf8_text;
#endif
}

void stop_fn(void) {
#if defined(AWA_TTS_HAS_SDL_MIXER)
  free_chunk();
#endif
}

const RgssTtsBackend kBackend = {available_fn, speak_fn, stop_fn};

}  // namespace

extern "C" void rgss_awa_tts_init(const char* voice_model_path,
                                  const char* /*g2p_model_path*/) {
  if (g_init_attempted)
    return;
  g_init_attempted = true;
  g_voice_model_path = voice_model_path ? voice_model_path : "";
  if (g_voice_model_path == "off" || g_voice_model_path == "none") {
    LOG(INFO) << "Tts(awa): disabled by --awa_tts_model=" << g_voice_model_path;
    return;
  }
#if !defined(AWA_TTS_HAS_SDL_MIXER)
  LOG(INFO) << "Tts(awa): no SDL_mixer playback on this build";
  return;
#else
  std::vector<uint8_t> model;
  const uint8_t* model_data = nullptr;
  int model_len = 0;
  const char* model_source = nullptr;
  if (!g_voice_model_path.empty()) {
    if (!read_file(g_voice_model_path, model)) {
      LOG(WARNING) << "Tts(awa): could not read voice model: "
                   << g_voice_model_path;
      return;
    }
    model_data = model.data();
    model_len = (int)model.size();
    model_source = g_voice_model_path.c_str();
  }
#if defined(AWA_TTS_HAS_EMBEDDED_MODEL)
  if (!model_data) {
    model_data = rgss_awa_voice_2kb_k2fn;
    model_len = (int)rgss_awa_voice_2kb_k2fn_len;
    model_source = "embedded:awa-voice-2kb.k2fn";
  }
#endif
  if (!model_data || model_len <= 0) {
    LOG(INFO) << "Tts(awa): no voice model configured";
    return;
  }
  g_engine = awa_engine_create();
  if (!g_engine) {
    LOG(WARNING) << "Tts(awa): engine create failed";
    return;
  }
  if (!awa_engine_load(g_engine, model_data, model_len)) {
    LOG(WARNING) << "Tts(awa): failed to load model: " << model_source;
    awa_engine_destroy(g_engine);
    g_engine = nullptr;
    return;
  }
  g_available = true;
  rgss_tts_install_backend(&kBackend);
  LOG(INFO) << "Tts(awa): voice model loaded from '" << model_source << "'";
#endif
}

extern "C" void rgss_awa_tts_shutdown(void) {
  if (!g_init_attempted)
    return;
#if defined(AWA_TTS_HAS_SDL_MIXER)
  free_chunk();
#endif
  if (g_engine) {
    awa_engine_destroy(g_engine);
    g_engine = nullptr;
  }
  g_available = false;
  g_init_attempted = false;
}
