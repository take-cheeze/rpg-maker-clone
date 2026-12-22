#include "dante98.hxx"

#include <SDL2/SDL.h>
#include <ng-log/logging.h>

#include <chrono>
#include <exception>
#include <memory>
#include <thread>
#include <vector>

#include "app/games.h"
#include "core/host.h"
#include "core/timing.h"
#include "core/util.h"
#include "d1/d1.h"
#include "d2/d2.h"
#include "music/player.h"

namespace {

using Clock = std::chrono::steady_clock;
constexpr int kSampleRate = 44100;

struct SdlDeleter {
  void operator()(SDL_Window* p) const { SDL_DestroyWindow(p); }
  void operator()(SDL_Renderer* p) const { SDL_DestroyRenderer(p); }
  void operator()(SDL_Texture* p) const { SDL_DestroyTexture(p); }
};
template <class T>
using SdlPtr = std::unique_ptr<T, SdlDeleter>;

struct SdlSession {
  ~SdlSession() { SDL_Quit(); }
};

void audio_callback(void* player, Uint8* stream, int len) {
  static_cast<music::MusicPlayer*>(player)->generate(
      reinterpret_cast<int16_t*>(stream), len / 4);
}

// Closed before the player its callback reads goes away.
class AudioOutput {
 public:
  explicit AudioOutput(const std::string& game_dir)
      : player_(game_dir, kSampleRate) {
    player_.setVerbose(true);  // the log says which music could not be played
    if (SDL_InitSubSystem(SDL_INIT_AUDIO) == 0) {
      SDL_AudioSpec want{};
      want.freq = kSampleRate;
      want.format = AUDIO_S16SYS;
      want.channels = 2;
      want.samples = 1024;
      want.callback = audio_callback;
      want.userdata = &player_;
      device_ = SDL_OpenAudioDevice(nullptr, 0, &want, nullptr, 0);
    }
    if (device_ == 0)
      LOG(WARNING) << "Dante98: no sound: " << SDL_GetError();
    else
      SDL_PauseAudioDevice(device_, 0);
  }
  ~AudioOutput() {
    if (device_ != 0)
      SDL_CloseAudioDevice(device_);
  }
  AudioOutput(const AudioOutput&) = delete;
  AudioOutput& operator=(const AudioOutput&) = delete;

  void push(const core::SoundRequest& request) {
    // Only the callback drains the player's queue.
    if (device_ != 0)
      player_.push(request);
  }
  void report() {
    for (const auto& line : player_.takeLog())
      LOG(WARNING) << "Dante98: " << line;
  }

 private:
  music::MusicPlayer player_;
  SDL_AudioDeviceID device_ = 0;
};

class SdlHost : public core::Host {
 public:
  SdlHost(SDL_Renderer* renderer,
          SDL_Texture* texture,
          AudioOutput& audio,
          const Dante98Options& options)
      : renderer_(renderer),
        texture_(texture),
        audio_(audio),
        options_(options),
        start_(Clock::now()),
        next_(start_) {}

  void vsync(const core::Screen& screen) override {
    screen.compose(rgb_.data());
    present();
    audio_.report();
    poll();
    if (options_.timeout_ms >= 0 &&
        Clock::now() - start_ >= std::chrono::milliseconds(options_.timeout_ms))
      throw core::QuitGame();
    wait();
  }

  core::InputState input() override { return input_; }
  bool fastForward() override { return fast_forward_; }
  void sound(const core::SoundRequest& request) override {
    audio_.push(request);
  }
  void log(const std::string& line) override {
    LOG(INFO) << "Dante98: " << line;
  }

  bool write_screenshot(const std::string& path) const {
    return core::writePng(path, rgb_.data(), core::kScreenW, core::kScreenH);
  }

 private:
  void present() {
    SDL_UpdateTexture(texture_, nullptr, rgb_.data(), core::kScreenW * 3);
    SDL_RenderClear(renderer_);
    SDL_RenderCopy(renderer_, texture_, nullptr, nullptr);
    SDL_RenderPresent(renderer_);
  }

  void poll() {
    SDL_Event e;
    while (SDL_PollEvent(&e))
      if (e.type == SDL_QUIT)
        throw core::QuitGame();

    // Confirm and cancel are the other engines' keys (src/sdl_input.cxx).
    const Uint8* k = SDL_GetKeyboardState(nullptr);
    input_.up = k[SDL_SCANCODE_UP] || k[SDL_SCANCODE_KP_8];
    input_.down = k[SDL_SCANCODE_DOWN] || k[SDL_SCANCODE_KP_2];
    input_.left = k[SDL_SCANCODE_LEFT] || k[SDL_SCANCODE_KP_4];
    input_.right = k[SDL_SCANCODE_RIGHT] || k[SDL_SCANCODE_KP_6];
    input_.ok = k[SDL_SCANCODE_Z] || k[SDL_SCANCODE_RETURN] ||
                k[SDL_SCANCODE_KP_ENTER] || k[SDL_SCANCODE_SPACE];
    input_.cancel = k[SDL_SCANCODE_X] || k[SDL_SCANCODE_ESCAPE];
    input_.fast =
        k[SDL_SCANCODE_Q] || k[SDL_SCANCODE_LSHIFT] || k[SDL_SCANCODE_RSHIFT];
    input_.debug = k[SDL_SCANCODE_LCTRL] || k[SDL_SCANCODE_RCTRL];
    input_.rollUp = k[SDL_SCANCODE_PAGEUP];
    input_.rollDown = k[SDL_SCANCODE_PAGEDOWN];
    fast_forward_ = k[SDL_SCANCODE_TAB];
  }

  // The PC-98's vertical sync, not the monitor's, times the game.
  void wait() {
    constexpr auto period = std::chrono::duration_cast<Clock::duration>(
        std::chrono::duration<double>(1.0 / core::kVsyncHz));
    const auto now = Clock::now();
    next_ += period;
    // Far behind (a stall): go on from here rather than racing to catch up.
    if (options_.no_wait || fast_forward_ || now - next_ > period * 8)
      next_ = now;
    else
      std::this_thread::sleep_until(next_);
  }

  SDL_Renderer* renderer_;
  SDL_Texture* texture_;
  AudioOutput& audio_;
  const Dante98Options& options_;
  Clock::time_point start_, next_;
  core::InputState input_;
  bool fast_forward_ = false;
  std::vector<uint8_t> rgb_ =
      std::vector<uint8_t>(core::kScreenW * core::kScreenH * 3);
};

}  // namespace

bool dante98_is_game(const std::string& game_dir) {
  return app::detectGame(game_dir) != core::EngineKind::None;
}

int dante98_run(const Dante98Options& options) {
  const bool d2 = app::engineForRun(options.game_dir) == core::EngineKind::D2;
  LOG(INFO) << "Project: RPG Tsukuru " << (d2 ? "Dante98 II" : "Dante98");

#ifndef __APPLE__
  // As the other engines' window (see the SDL backend in src/main.cxx).
  SDL_SetHint(SDL_HINT_FRAMEBUFFER_ACCELERATION, "0");
#endif
  if (SDL_Init(SDL_INIT_VIDEO) != 0) {
    LOG(ERROR) << "SDL: no video: " << SDL_GetError();
    return EXIT_FAILURE;
  }
  const SdlSession session;
  const SdlPtr<SDL_Window> window(SDL_CreateWindow(
      d2 ? "RPG Tsukuru Dante98 II" : "RPG Tsukuru Dante98",
      SDL_WINDOWPOS_UNDEFINED, SDL_WINDOWPOS_UNDEFINED,
      options.window_width > 0 ? options.window_width : core::kScreenW,
      options.window_height > 0 ? options.window_height : core::kScreenH,
      SDL_WINDOW_RESIZABLE));
  const SdlPtr<SDL_Renderer> renderer(
      window ? SDL_CreateRenderer(window.get(), -1, SDL_RENDERER_SOFTWARE)
             : nullptr);
  const SdlPtr<SDL_Texture> texture(
      renderer ? SDL_CreateTexture(renderer.get(), SDL_PIXELFORMAT_RGB24,
                                   SDL_TEXTUREACCESS_STREAMING, core::kScreenW,
                                   core::kScreenH)
               : nullptr);
  if (!texture) {
    LOG(ERROR) << "SDL: no window: " << SDL_GetError();
    return EXIT_FAILURE;
  }
  SDL_RenderSetLogicalSize(renderer.get(), core::kScreenW, core::kScreenH);

  AudioOutput audio(options.game_dir);
  SdlHost host(renderer.get(), texture.get(), audio, options);
  core::StartOptions start;
  start.noTitle = options.test_play;
  int status = EXIT_SUCCESS;
  try {
    const auto engine = d2 ? d2::createEngine(host, options.game_dir, start)
                           : d1::createEngine(host, options.game_dir, start);
    engine->run();
  } catch (const core::QuitGame&) {
    // The window was closed or the timeout passed.
  } catch (const std::exception& e) {
    LOG(ERROR) << "Dante98: " << e.what();
    status = EXIT_FAILURE;
  }
  if (!options.screenshot.empty() &&
      !host.write_screenshot(options.screenshot)) {
    LOG(ERROR) << "Dante98: could not write " << options.screenshot;
    status = EXIT_FAILURE;
  }
  return status;
}
