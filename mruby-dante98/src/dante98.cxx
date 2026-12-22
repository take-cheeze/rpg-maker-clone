// RPG Tsukuru Dante98 / Dante98 II (PC-9801) games: OpenDT's engines
// (3rd/opendt) on RGSS's display and audio. mrblib/dante98.rb has the frame
// loop: an engine runs its whole game in one call, inside a Fiber that `vsync`
// suspends.
#include <mruby.h>
#include <mruby/class.h>
#include <mruby/string.h>
#include <mruby/variable.h>

#include <cstdio>
#include <exception>
#include <memory>
#include <string>
#include <vector>

#include "app/games.h"
#include "compose.hxx"
#include "core/host.h"
#include "core/util.h"
#include "d1/d1.h"
#include "d2/d2.h"
#include "gfx.hxx"
#include "music/player.h"
#include "rgss_audio.hxx"

namespace {

namespace gfx = rgss::gfx;

// `keys` bits of _dt_input, in dante98.rb's KEYS order.
enum Key {
  kUp,
  kDown,
  kLeft,
  kRight,
  kOk,
  kCancel,
  kFast,
  kDebug,
  kRollUp,
  kRollDown
};

void fill_audio(void* player, int16_t* stereo, int frames) {
  static_cast<music::MusicPlayer*>(player)->generate(stereo, frames);
}

class RgssHost : public core::Host {
 public:
  RgssHost(mrb_state* M,
           mrb_value module,
           gfx::Display* display,
           const std::string& dir)
      : M_(M), module_(module), display_(display), player_(dir) {
    player_.setVerbose(true);  // its log says which music cannot be played
    streaming_ = rgss_audio_stream(fill_audio, &player_) != 0;
    if (!streaming_)
      std::fprintf(stderr, "[DANTE98] no audio device: no sound\n");
  }

  void vsync(const core::Screen& screen) override {
    screen_ = &screen;
    if (draw_) {
      if (uint16_t* px = gfx::framebuffer(display_)) {
        dante98_compose(screen, px);
        gfx::framebuffer_done(display_);
      }
    }
    for (const auto& line : player_.takeLog())
      log(line);
    // mrb_funcall leaves its result in the GC arena.
    const int ai = mrb_gc_arena_save(M_);
    mrb_funcall(M_, module_, "vsync", 0);
    mrb_gc_arena_restore(M_, ai);
  }

  core::InputState input() override {
    const auto on = [this](Key k) { return (keys_ >> k & 1) != 0; };
    core::InputState s;
    s.up = on(kUp);
    s.down = on(kDown);
    s.left = on(kLeft);
    s.right = on(kRight);
    s.ok = on(kOk);
    s.cancel = on(kCancel);
    s.fast = on(kFast);
    s.debug = on(kDebug);
    s.rollUp = on(kRollUp);
    s.rollDown = on(kRollDown);
    return s;
  }

  void sound(const core::SoundRequest& request) override {
    // Only the audio thread drains the player's queue.
    if (streaming_)
      player_.push(request);
  }

  void log(const std::string& line) override {
    std::fprintf(stderr, "[DANTE98] %s\n", line.c_str());
  }

  void set_input(uint32_t keys, bool draw) {
    keys_ = keys;
    draw_ = draw;
  }

  // The last frame, while its engine is alive.
  bool write_screenshot(const std::string& path) const {
    if (!screen_)
      return false;
    std::vector<uint8_t> rgb(core::kScreenW * core::kScreenH * 3);
    screen_->compose(rgb.data());
    return core::writePng(path, rgb.data(), core::kScreenW, core::kScreenH);
  }

 private:
  mrb_state* M_;
  mrb_value module_;
  gfx::Display* display_;
  music::MusicPlayer player_;
  bool streaming_ = false;
  const core::Screen* screen_ = nullptr;
  uint32_t keys_ = 0;
  bool draw_ = true;
};

// Both live as long as the process: the audio thread reads the host's player,
// and an engine suspended in its Fiber is never unwound.
RgssHost* g_host = nullptr;
core::Engine* g_engine = nullptr;

mrb_value to_str(mrb_state* M, const std::string& s) {
  return mrb_str_new(M, s.data(), s.size());
}

// _dt_open(dir, test_play): makes the game's engine; whether it is Dante98 II.
mrb_value dt_open(mrb_state* M, mrb_value self) {
  const char* dir_arg;
  mrb_int dir_len;
  mrb_bool test_play;
  mrb_get_args(M, "sb", &dir_arg, &dir_len, &test_play);
  if (g_engine)
    mrb_raise(M, E_RUNTIME_ERROR, "Dante98: one game a process");
  const mrb_value cptr =
      mrb_const_get(M, mrb_obj_value(mrb_module_get(M, "RGSS")),
                    mrb_intern_lit(M, "_display"));
  auto* display = reinterpret_cast<gfx::Display*>(mrb_cptr(cptr));
  if (!gfx::can_framebuffer(display))
    mrb_raise(M, E_RUNTIME_ERROR, "Dante98: this display takes no frames");

  mrb_value error = mrb_nil_value();
  bool d2 = false;
  try {
    const std::string dir(dir_arg, dir_len);
    d2 = app::engineForRun(dir) == core::EngineKind::D2;
    core::StartOptions start;
    // As the original run without arguments: Dante98 skips its opening,
    // Dante98 II has its debug menu.
    start.noTitle = test_play;
    g_host = new RgssHost(M, self, display, dir);
    g_engine = (d2 ? d2::createEngine(*g_host, dir, start)
                   : d1::createEngine(*g_host, dir, start))
                   .release();
  } catch (const std::exception& e) {
    error = to_str(M, e.what());
  }
  if (!mrb_nil_p(error))
    mrb_exc_raise(M, mrb_exc_new_str(M, E_RUNTIME_ERROR, error));
  return mrb_bool_value(d2);
}

// _dt_run: plays the whole game, calling self.vsync once a frame.
mrb_value dt_run(mrb_state* M, mrb_value) {
  mrb_value error = mrb_nil_value();
  try {
    g_engine->run();
  } catch (const core::QuitGame&) {
    // The game's own way out.
  } catch (const std::exception& e) {
    error = to_str(M, e.what());
  }
  if (!mrb_nil_p(error))
    mrb_exc_raise(M, mrb_exc_new_str(M, E_RUNTIME_ERROR, error));
  return mrb_nil_value();
}

// _dt_input(keys, draw): the keys held for the next frame, and whether to show
// it.
mrb_value dt_input(mrb_state* M, mrb_value) {
  mrb_int keys;
  mrb_bool draw;
  mrb_get_args(M, "ib", &keys, &draw);
  g_host->set_input(static_cast<uint32_t>(keys), draw);
  return mrb_nil_value();
}

mrb_value dt_screenshot(mrb_state* M, mrb_value) {
  const char* path;
  mrb_int len;
  mrb_get_args(M, "s", &path, &len);
  return mrb_bool_value(g_host->write_screenshot(std::string(path, len)));
}

}  // namespace

extern "C" void mrb_mruby_dante98_gem_init(mrb_state* M) {
  RClass* c = mrb_define_class(M, "Dante98", M->object_class);
  mrb_define_class_method(M, c, "_dt_open", dt_open, MRB_ARGS_REQ(2));
  mrb_define_class_method(M, c, "_dt_run", dt_run, MRB_ARGS_NONE());
  mrb_define_class_method(M, c, "_dt_input", dt_input, MRB_ARGS_REQ(2));
  mrb_define_class_method(M, c, "_dt_screenshot", dt_screenshot,
                          MRB_ARGS_REQ(1));
}

extern "C" void mrb_mruby_dante98_gem_final(mrb_state*) {}
