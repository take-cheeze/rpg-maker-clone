// Maix Amigo firmware: boot the maix-hello game to its title screen.
//
// setup() brings up Serial, mounts the SD card (env:maix_game_sd only --
// see the MAIX_WITH_SD block below), the display, touch input, the
// virtual gamepad (maix_gamepad.cxx -- the board has no physical buttons;
// drawn once, straight to the panel's margins, outside RPG2k's own canvas
// entirely, so nothing the game itself ever draws can cover it) and the
// interpreter (same stack as maix_rgss_boot_main.cxx), then -- instead of
// evaluating a probe string -- boots a real game the way src/main.cxx's
// desktop build does: inject the display, set GAME_DIR (flash-resident by
// default, served by maix_embed.cxx; SD-resident under MAIX_WITH_SD) and
// RTP_DIR (empty: self-contained), construct RPG2k with no CLI args, and
// pin it against the GC. loop() runs one main_loop iteration per pass (the
// Emscripten frame-loop ownership pattern: Arduino owns the loop, Ruby owns
// the frame), polls input, prints the active scene name every 60
// frames for the log, and reports a Ruby exception once instead of
// spamming it.
//
// Lives under app/wio/src/ only because platformio.ini sets a single,
// project-wide `src_dir` (see maix_amigo_main.cxx's own comment for why).

#include <cstdio>

#include <Arduino.h>
#include <bsp.h>
#include <sleep.h>

#include <mruby.h>
#include <mruby/array.h>
#include <mruby/class.h>
#include <mruby/compile.h>
#include <mruby/error.h>
#include <mruby/gc.h>
#include <mruby/string.h>
#include <mruby/variable.h>

#include "maix.hxx"
#include "maix_ruby.hxx"
#include "mrb_array_access.hxx"

extern "C" void rgss_maix_poll(mrb_state* M);

namespace {

mrb_state* g_mrb = nullptr;
mrb_value g_game = mrb_nil_value();
bool g_failed = false;
int g_frame = 0;

int park_core1(void*) {
  for (;;)
    sleep(1000);
  return 0;
}

void report_scene(void) {
  maix_ruby_run(g_mrb, [] {
    mrb_value name =
        mrb_obj_as_string(g_mrb, maix_ruby_scene_name(g_mrb, g_game));
    Serial.print("maix-game scene: ");
    Serial.println(RSTRING_PTR(name));
  });
  g_mrb->exc = nullptr;
}

#ifdef NFCX_MRUBY_COMPAT_H
// Naming the exception cannot allocate, so a NoMemoryError is still shown.
void report_exc(void) {
  const mrb_value e = mrb_obj_value(g_mrb->exc);
  g_mrb->exc = nullptr;
  Serial.print("maix-game EXCEPTION: ");
  Serial.print(mrb_obj_classname(g_mrb, e));
  Serial.print(" ");
  RBasic* mesg = mrb_exc_ptr(e)->mesg;
  if (mesg && mesg->tt == MRB_TT_STRING) {
    const mrb_value m = mrb_obj_value(mesg);
    Serial.write(RSTRING_PTR(m), RSTRING_LEN(m));
  }
  Serial.println();
}
#else
void report_exc(void) {
  mrb_value exc = mrb_obj_value(g_mrb->exc);
  mrb_value cls = mrb_funcall(g_mrb, exc, "class", 0);
  mrb_value cname = mrb_funcall(g_mrb, cls, "to_s", 0);
  mrb_value msg = mrb_funcall(g_mrb, exc, "message", 0);
  cname = mrb_str_to_str(g_mrb, cname);
  msg = mrb_str_to_str(g_mrb, msg);
  Serial.print("maix-game EXCEPTION: ");
  Serial.print(RSTRING_PTR(cname));
  Serial.print(" ");
  Serial.println(RSTRING_PTR(msg));
  // First frames of the Ruby backtrace, so a failure names its call site
  // without needing a debugger attached to the board.
  mrb_value bt = mrb_funcall(g_mrb, exc, "backtrace", 0);
  if (!mrb_nil_p(bt)) {
    mrb_int len = ary_size(bt);
    for (mrb_int i = 0; i < len && i < 8; ++i) {
      mrb_value line = mrb_str_to_str(g_mrb, mrb_ary_ref(g_mrb, bt, i));
      Serial.print("maix-game   at ");
      Serial.println(RSTRING_PTR(line));
    }
  }
  g_mrb->exc = nullptr;
}
#endif

// The game's constants and RPG2k.new; call it inside maix_ruby_run.
void boot_game(RgssOwnDisplay* disp) {
  rgss_set_display(g_mrb, disp);
#ifdef MAIX_WITH_SD
  // Game data lives on the card under /sd/<game> (pushed with
  // scripts/maix/sd_upload.rb): /sd/game where it holds a database, else
  // /sd/maixgame. Without the flag, embedded data.
  const char* game_dir = "/sd/maixgame";
  if (std::FILE* f = std::fopen("/sd/game/RPG_RT.ldb", "rb")) {
    std::fclose(f);
    game_dir = "/sd/game";
  }
  Serial.print("maix-game: GAME_DIR ");
  Serial.println(game_dir);
  mrb_const_set(g_mrb, mrb_obj_value(g_mrb->object_class),
                mrb_intern_lit(g_mrb, "GAME_DIR"),
                mrb_str_new_cstr(g_mrb, game_dir));
#else
  mrb_const_set(g_mrb, mrb_obj_value(g_mrb->object_class),
                mrb_intern_lit(g_mrb, "GAME_DIR"),
                mrb_str_new_cstr(g_mrb, "/game"));
#endif
  mrb_const_set(g_mrb, mrb_obj_value(g_mrb->object_class),
                mrb_intern_lit(g_mrb, "RTP_DIR"), mrb_str_new_cstr(g_mrb, ""));

  mrb_value args = mrb_ary_new(g_mrb);
  Serial.println("maix-game: RPG2k.new...");
  g_game = maix_ruby_new_game(g_mrb, args);
}

}  // namespace

void setup(void) {
  Serial.begin(115200);
  Serial.println("maix-game: setup");
  // With core 1 left as the framework leaves it, the board froze at random.
  register_core1(park_core1, nullptr);

#ifdef MAIX_WITH_SD
  // Mounted ahead of maix_display_create: the SD card (SPI1) and
  // the LCD (SPI0, see maix_display.cxx) are independent buses with
  // nothing to arbitrate, so ordering is only a matter of taste here.
  Serial.println("maix-game: sd mounting...");
  const bool sd_ok = maix_sd_init();
  Serial.print("maix-game: sd ");
  Serial.println(sd_ok ? "ok" : "absent");
#endif

  RgssOwnDisplay* disp = maix_display_create(320, 240);
  if (!disp) {
    Serial.println("maix-game: display failed");
    return;
  }
  Serial.println("maix-game: display ok");
  maix_input_init();
  Serial.println("maix-game: input ok");
  maix_gamepad_create();
  Serial.println("maix-game: gamepad ok");

  g_mrb = maix_ruby_open();
  if (g_mrb == nullptr) {
    Serial.println("maix-game: mrb_open failed");
    return;
  }
  // mrb_open stops at the first gem whose init raises and returns with
  // mrb->exc set; every later gem is missing, so report it here.
  if (g_mrb->exc) {
    Serial.println("maix-game: gem init failed");
    report_exc();
    return;
  }
  // What the boot leaves in the GC arena is kept by a constant or by the game,
  // registered below; the arena entries would hold the rest forever.
  const int boot_ai = mrb_gc_arena_save(g_mrb);
  maix_ruby_run(g_mrb, [disp] { boot_game(disp); });
  if (g_mrb->exc) {
    report_exc();
    return;
  }
  mrb_gc_register(g_mrb, g_game);
  mrb_gc_arena_restore(g_mrb, boot_ai);
  Serial.println("maix-game: boot ok");
}

void loop(void) {
  // Every Ruby call below leaves its result in the GC arena (mrb_funcall's
  // contract); without the restore it grows by a slot per frame.
  const int ai = g_mrb ? mrb_gc_arena_save(g_mrb) : 0;
  if (g_mrb && !g_failed && !mrb_nil_p(g_game)) {
    maix_ruby_run(g_mrb, [] { maix_ruby_main_loop(g_mrb, g_game); });
    if (g_mrb->exc) {
      report_exc();
      g_failed = true;
    } else if (++g_frame % 60 == 0) {
      report_scene();
    }
  }
  if (g_mrb) {
    maix_ruby_run(g_mrb, [] { rgss_maix_poll(g_mrb); });
    if (g_mrb->exc && !g_failed) {
      report_exc();
      g_failed = true;
    }
    mrb_gc_arena_restore(g_mrb, ai);
  }
  delay(5);
}
