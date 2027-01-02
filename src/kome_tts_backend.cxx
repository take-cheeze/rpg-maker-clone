// kome-tts backend for RGSS::Tts (optional).
//
// Integrates satoru-net/kome-tts as an external synthesizer binary. When
// configured with a working `kome-tts` command path, it renders text to a
// temporary WAV file and plays it via SDL_mixer. This keeps kome-tts optional
// (no Rust toolchain/build dependency) and runtime opt-in.
//
// Disabled when no binary is configured or when SDL_mixer is unavailable.

#include "rgss_tts.hxx"

#if defined(__has_include)
#if __has_include(<SDL2/SDL_mixer.h>)
#include <SDL2/SDL.h>
#include <SDL2/SDL_mixer.h>
#define KOME_TTS_HAS_SDL_MIXER 1
#elif __has_include(<SDL_mixer.h>)
#include <SDL2/SDL.h>
#include <SDL_mixer.h>
#define KOME_TTS_HAS_SDL_MIXER 1
#endif
#endif

#include <ng-log/logging.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#if defined(_WIN32)
#include <windows.h>
#else
#include <sys/stat.h>
#include <unistd.h>
#endif

namespace {

bool g_init_attempted = false;
bool g_available = false;
std::string g_bin;

#if defined(KOME_TTS_HAS_SDL_MIXER)
int g_channel = -1;
Mix_Chunk* g_chunk = nullptr;
#endif

static bool file_exists(const std::string& path) {
  FILE* f = std::fopen(path.c_str(), "rb");
  if (!f)
    return false;
  std::fclose(f);
  return true;
}

static std::string make_temp_wav_path() {
#if defined(_WIN32)
  char tmp[MAX_PATH];
  DWORD n = GetTempPathA(MAX_PATH, tmp);
  if (n == 0 || n >= MAX_PATH)
    return "kome-tts-out.wav";
  return std::string(tmp) + "kome-tts-out.wav";
#else
  const char* tmp = std::getenv("TMPDIR");
  if (!tmp || !*tmp)
    tmp = "/tmp";
  return std::string(tmp) + "/kome-tts-out.wav";
#endif
}

static std::string shell_quote(const std::string& s) {
#if defined(_WIN32)
  // Minimal quoting for cmd.exe / CreateProcess command line use is tricky;
  // keep this path conservative.
  std::string out = "\"";
  for (char c : s) {
    if (c == '"')
      out += "\\\"";
    else
      out += c;
  }
  out += "\"";
  return out;
#else
  std::string out = "'";
  for (char c : s) {
    if (c == '\'')
      out += "'\\''";
    else
      out += c;
  }
  out += "'";
  return out;
#endif
}

#if defined(KOME_TTS_HAS_SDL_MIXER)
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
#endif

int available_fn(void) {
  return g_available ? 1 : 0;
}

void speak_fn(const char* utf8_text) {
#if defined(KOME_TTS_HAS_SDL_MIXER)
  if (!g_available || !utf8_text || !*utf8_text)
    return;
  const std::string out = make_temp_wav_path();
  std::remove(out.c_str());
  const std::string cmd = shell_quote(g_bin) + " " +
                          shell_quote(std::string(utf8_text)) + " " +
                          shell_quote(out);
  int rc = std::system(cmd.c_str());
  if (rc != 0 || !file_exists(out)) {
    LOG(WARNING) << "Tts(kome): synth command failed (rc=" << rc << ")";
    return;
  }
  free_chunk();
  g_chunk = Mix_LoadWAV(out.c_str());
  if (!g_chunk) {
    LOG(WARNING) << "Tts(kome): failed to load wav: " << Mix_GetError();
    std::remove(out.c_str());
    return;
  }
  g_channel = Mix_PlayChannel(-1, g_chunk, 0);
  if (g_channel < 0) {
    LOG(WARNING) << "Tts(kome): Mix_PlayChannel failed: " << Mix_GetError();
    Mix_FreeChunk(g_chunk);
    g_chunk = nullptr;
  }
  std::remove(out.c_str());
#else
  (void)utf8_text;
#endif
}

void stop_fn(void) {
#if defined(KOME_TTS_HAS_SDL_MIXER)
  free_chunk();
#endif
}

const RgssTtsBackend kBackend = {available_fn, speak_fn, stop_fn};

}  // namespace

extern "C" void rgss_kome_tts_init(const char* bin_path) {
  if (g_init_attempted)
    return;
  g_init_attempted = true;
  g_bin = bin_path ? bin_path : "";
  if (g_bin.empty()) {
    LOG(INFO) << "Tts(kome): no binary configured";
    return;
  }
#if !defined(KOME_TTS_HAS_SDL_MIXER)
  LOG(INFO) << "Tts(kome): no SDL_mixer playback on this build";
  return;
#else
  if (!file_exists(g_bin)) {
    LOG(WARNING) << "Tts(kome): binary not found: " << g_bin;
    return;
  }
  g_available = true;
  rgss_tts_install_backend(&kBackend);
  LOG(INFO) << "Tts(kome): using binary '" << g_bin << "'";
#endif
}

extern "C" void rgss_kome_tts_shutdown(void) {
  if (!g_init_attempted)
    return;
#if defined(KOME_TTS_HAS_SDL_MIXER)
  free_chunk();
#endif
  g_available = false;
  g_init_attempted = false;
}
