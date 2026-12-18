// The game loop shared by env:wio and env:wio_renode_game (wio_game.h).

#include "wio_game.h"

#include <malloc.h>

#include <mruby.h>
#include <mruby/array.h>
#include <mruby/class.h>
#include <mruby/error.h>
#include <mruby/presym.h>
#include <mruby/string.h>
#include <mruby/variable.h>

#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>

#include "lcf_file_map.h"
#include "rgss_rom_bitmaps.h"
#include "wio.hxx"
#include "wio_game_rom.h"
#include "wio_msg.h"
#include "wio_sbrk.h"

extern "C" void rpg_maker_init_shared_gems(mrb_state* mrb);
extern "C" void rpg_maker_init_rpg2k_gem(mrb_state* mrb);
extern "C" bool rgss_oom_gc(void);
#ifdef NFCX_MRUBY_COMPAT_H
extern "C" void* mrbbc_pool_native_alloc(size_t n);
extern "C" int mrbbc_pool_native_free(void* p);
#endif

#ifdef NFCX_MRUBY_COMPAT_H
extern "C" void mrbbc_entry_RPG2k_initialize(mrb_value*,
                                             mrb_value*,
                                             mrb_value*);
extern "C" void mrbbc_entry_RPG2k_main_loop(mrb_value*, mrb_value*, mrb_value*);
extern "C" void mrbbc_entry_RPG2k_current_scene_name(mrb_value*,
                                                     mrb_value*,
                                                     mrb_value*);
#endif

namespace {

mrb_value g_game = mrb_nil_value();
char g_scene[64];
unsigned long g_new_gcs = 0;
// MRBBC_EXIT: the last entry ended in Kernel#exit. Only the run's status says
// so: the runtime has no SystemExit class, and the exception object made for an
// exit is a StandardError.
bool g_exited = false;

// RUBY_ENTRY: a raise in a gem's init is a C++ throw (MRB_USE_CXX_EXCEPTION)
// with no handler on the Arduino side; each step runs as an mrb_protect_error
// body, and build_src_flags gives this file the unwind tables to reach it.
bool run_step(mrb_state* M, mrb_protect_error_func* body) {
  mrb_bool failed = FALSE;
  const mrb_value exc = mrb_protect_error(M, body, nullptr, &failed);
  if (failed)
    M->exc = mrb_obj_ptr(exc);
  return !failed;
}

mrb_value init_shared_gems(mrb_state* M, void*) {
  rpg_maker_init_shared_gems(M);
  return mrb_nil_value();
}

mrb_value init_rpg2k_gem(mrb_state* M, void*) {
  rpg_maker_init_rpg2k_gem(M);
  return mrb_nil_value();
}

mrb_value full_gc(mrb_state* M, void*) {
  mrb_full_gc(M);
  return mrb_nil_value();
}

void set_const(mrb_state* M, mrb_sym name, mrb_value v) {
  mrb_const_set(M, mrb_obj_value(M->object_class), name, v);
}

#ifdef NFCX_MRUBY_COMPAT_H
void run_entry(mrb_state* M, void (*entry)(mrb_value*), mrb_value* result) {
  MrbbcCallError error;
  const int status = mrbbc_run_status(entry, result, &error);
  if (status != MRBBC_RUN_OK)
    M->exc = mrb_obj_ptr(nfcx_error_object(M, &error));
  g_exited = status == MRBBC_RUN_EXIT;
}
#endif

// MRBBC_RUN: the mrbbc runtime frees nothing outside mrbbc_run_status, which
// also marks where its scan of the C stack ends, so every entry into the game
// that allocates goes through one. A raise that leaves body is M->exc, as one
// body catches itself. mruby (the VM build) just calls body.
template <class Body>
void in_run(mrb_state* M, Body body) {
#ifdef NFCX_MRUBY_COMPAT_H
  static Body* pending;
  pending = &body;
  mrb_value ret = mrb_nil_value();
  run_entry(M, [](mrb_value*) { (*pending)(); }, &ret);
#else
  (void)M;
  body();
#endif
}

}  // namespace

void wio_logf(const char* fmt, ...) {
  char buf[200];
  va_list ap;
  va_start(ap, fmt);
  const int n = std::vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);
  if (n > 0)
    wio_log_write(buf, static_cast<size_t>(n) < sizeof(buf)
                           ? static_cast<size_t>(n)
                           : sizeof(buf) - 1);
}

// The core's operator new returns nullptr when malloc fails, and the caller
// (a bitmap's std::vector) then writes through it. A full GC gets one try at
// making the room (rgss_oom_gc says when one may run); then the firmware
// stops (wio_game_out_of_memory).
void* operator new(size_t n) {
  void* p = malloc(n);
  if (!p && rgss_oom_gc()) {
    p = malloc(n);
#ifdef NFCX_MRUBY_COMPAT_H
    // The collection left free cells in the pool's chunks, which malloc cannot
    // use.
    if (!p)
      p = mrbbc_pool_native_alloc(n);
#endif
    ++g_new_gcs;
    // Not in the message table: operator new can run from a static constructor,
    // before the QSPI window opens (qspi_xip_check), so this line's text stays
    // in internal flash.
    wio_logf("[Wio] operator new %u bytes: full GC #%lu, %s\n",
             static_cast<unsigned>(n), g_new_gcs, p ? "fits" : "still no room");
  }
  if (!p)
    wio_game_out_of_memory(n);
  if (wio_game_big_new && malloc_usable_size(p) >= kWioGameBigNew)
    wio_game_big_new(static_cast<long>(malloc_usable_size(p)));
  return p;
}
void* operator new[](size_t n) {
  return operator new(n);
}
void operator delete(void* p) noexcept {
#ifdef NFCX_MRUBY_COMPAT_H
  if (p && mrbbc_pool_native_free(p))
    return;
#endif
  if (p && wio_game_big_new && malloc_usable_size(p) >= kWioGameBigNew)
    wio_game_big_new(-static_cast<long>(malloc_usable_size(p)));
  free(p);
}
void operator delete[](void* p) noexcept {
  operator delete(p);
}
void operator delete(void* p, size_t) noexcept {
  operator delete(p);
}
void operator delete[](void* p, size_t) noexcept {
  operator delete(p);
}

namespace {

void open_gems(mrb_state* M, const WioGameOptions& opt, const char** step) {
  // GC_STEP_RATIO: mruby paces an incremental mark step by object allocations,
  // and a map load stores far more references than it allocates. At the
  // default a large map's whole load ran inside one unfinished mark.
  M->gc.step_ratio = opt.gc_step;
  // GC_INTERVAL_RATIO: at mruby's 200 a map load's garbage could double the
  // heap's object pages before a collection, and a page that keeps one live
  // object is never given back.
  M->gc.interval_ratio = opt.gc_interval;
  if (opt.opened)
    opt.opened(M);
  *step = "rpg_maker_init_shared_gems";
  if (!run_step(M, init_shared_gems))
    return;
  *step = "rpg_maker_init_rpg2k_gem";
  if (!run_step(M, init_rpg2k_gem))
    return;
  // The boot's load scaffolding is garbage now: collect it before the game
  // allocates around it.
  *step = "mrb_full_gc";
  run_step(M, full_gc);
}

bool new_game(mrb_state* M, const WioGameOptions& opt, bool from_sd) {
  wio_display_attach(M);
  // What the boot leaves in the GC arena is kept by a constant or by the game,
  // registered below; the arena entries would hold the rest forever.
  const int boot_ai = mrb_gc_arena_save(M);
  // scripts/wio/game_rom.rb's decoded images, read in place (ROM_BITMAP).
  // A card game's come from its pack, through the QSPI cache (IMAGE_CACHE).
  size_t bitmaps_len = 0;
  const void* bitmaps =
      from_sd ? nullptr : wio_game_rom_file("/rgss/bitmaps", &bitmaps_len);
  if (bitmaps)
    rgss_set_rom_bitmaps(bitmaps, bitmaps_len, WIO_GAME_ROOT);
  else if (from_sd && wio_image_cache_begin(WIO_GAME_ROOT, M))
    wio_file_cache_ldb(opt.cache_ldb);
  // The image's other images decode from the window, not a heap copy, and its
  // database and maps are read there in place (MAPPED_LCF), as a card's are
  // from the cache (FILE_CACHE).
  rgss_set_file_map(wio_game_file_map);
  lcf_set_file_map(wio_game_lcf_map);
  set_const(M, MRB_SYM(GAME_DIR), mrb_str_new_cstr(M, WIO_GAME_ROOT));
  set_const(M, MRB_SYM(RTP_DIR), mrb_str_new_cstr(M, ""));
  set_const(M, MRB_SYM(TEST_PLAY), mrb_false_value());
  set_const(M, MRB_SYM(NO_RENDER_WAIT), mrb_bool_value(opt.no_render_wait));
  set_const(M, MRB_SYM(RPG2K_NEW_GAME), mrb_bool_value(opt.new_game));
  set_const(M, MRB_SYM(RPG2K_CONTINUE), mrb_false_value());
  set_const(M, MRB_SYM(RPG2K_PREVIEW_MAP), mrb_fixnum_value(opt.preview_map));
  set_const(M, MRB_SYM(RPG2K_BATTLE_TROOP), mrb_fixnum_value(opt.battle_troop));
  set_const(M, MRB_SYM(RPG2K_BATTLE_PLAY), mrb_bool_value(opt.battle_play));
  if (opt.eager_db)
    set_const(M, MRB_SYM(LCF_EAGER_DATABASE), mrb_true_value());
  if (opt.eager_ce)
    set_const(M, MRB_SYM(RPG2K_EAGER_COMMON_EVENTS), mrb_true_value());
  // RELEASE_MAP_VIEW (mruby-rpg2k scene/map.rb): a battle drops the hidden map
  // layers' recorded draws and recomposes them after, for the RAM its screen
  // needs.
  set_const(M, mrb_intern_lit(M, "RPG2K_VIEW_TEST"),
            mrb_str_new_cstr(M, opt.view_test));
  if (opt.release_map_view)
    set_const(M, mrb_intern_lit(M, "RPG2K_RELEASE_MAP_VIEW"), mrb_true_value());

  mrb_value args = mrb_ary_new(M);
#ifdef NFCX_MRUBY_COMPAT_H
  RObject* object = mrb_obj_alloc(M, MRB_TT_OBJECT, mrb_class_get(M, "RPG2k"));
  mrb_value init_args[] = {object->v, args};
  mrb_value ignored = mrb_nil_value();
  mrb_value block = mrb_nil_value();
  mrbbc_entry_RPG2k_initialize(&ignored, init_args, &block);
  g_game = object->v;
#endif
  if (M->exc)
    return false;
  mrb_gc_register(M, g_game);
  mrb_gc_arena_restore(M, boot_ai);
#ifdef MRB_CLASS_SHRINK
  // The boot and RPG2k.new have set the classes' constants: their tables give
  // their doubling's spare room back.
  mrb_class_shrink(M);
#endif
  return true;
}

}  // namespace

mrb_state* wio_game_open(const WioGameOptions& opt, const char** step) {
  *step = "mrb_open_core";
  mrb_state* M = mrb_open_core();
  if (!M || M->exc)
    return M;
  in_run(M, [&] { open_gems(M, opt, step); });
  return M;
}

bool wio_game_new(mrb_state* M, const WioGameOptions& opt, bool from_sd) {
  bool ok = false;
  in_run(M, [&] { ok = new_game(M, opt, from_sd); });
  return ok;
}

bool wio_game_frame(mrb_state* M) {
  // Every call leaves its result in the GC arena (mrb_funcall's contract);
  // without the restore it grows by a slot per frame.
  const int ai = mrb_gc_arena_save(M);
  if (!M->exc) {
#ifdef NFCX_MRUBY_COMPAT_H
    mrb_value result = mrb_nil_value();
    run_entry(
        M,
        [](mrb_value* ret) {
          mrb_value self = g_game;
          mrb_value block = mrb_nil_value();
          mrbbc_entry_RPG2k_main_loop(ret, &self, &block);
        },
        &result);
#endif
  }
  mrb_gc_arena_restore(M, ai);
  return !M->exc;
}

bool wio_game_exited(mrb_state* M) {
#ifdef NFCX_MRUBY_COMPAT_H
  return M->exc && g_exited;
#else
  return M->exc && MRB_EXC_EXIT_P(M->exc);
#endif
}

void wio_game_describe_exc(mrb_state* M, char* buf, size_t cap) {
  if (!M->exc) {
    std::snprintf(buf, cap, "(no exception)");
    return;
  }
  const mrb_value e = mrb_obj_value(M->exc);
  M->exc = nullptr;
  // Naming the message cannot allocate: a NoMemoryError must still be shown.
  RBasic* mesg = mrb_exc_ptr(e)->mesg;
  int len = 0;
  const char* text = "";
  if (mesg && mesg->tt == MRB_TT_STRING) {
    const mrb_value m = mrb_obj_value(mesg);
    len = static_cast<int>(RSTRING_LEN(m));
    text = RSTRING_PTR(m);
  }
  std::snprintf(buf, cap, "%s: %.*s", mrb_obj_classname(M, e), len, text);
}

bool wio_game_scene(mrb_state* M, char* buf, size_t cap) {
  const int ai = mrb_gc_arena_save(M);
  mrb_value name = mrb_nil_value();
#ifdef NFCX_MRUBY_COMPAT_H
  run_entry(
      M,
      [](mrb_value* ret) {
        mrb_value self = g_game;
        mrb_value block = mrb_nil_value();
        mrbbc_entry_RPG2k_current_scene_name(ret, &self, &block);
      },
      &name);
#endif
  bool changed = false;
  if (M->exc) {
    char why[96];
    wio_game_describe_exc(M, why, sizeof(why));
    wio_msg_logf(kWioMsg023, why);
  } else {
    name = mrb_obj_as_string(M, name);
    const char* s = RSTRING_PTR(name);
    const size_t n = RSTRING_LEN(name);
    if (n < sizeof(g_scene) &&
        (std::strlen(g_scene) != n || std::strncmp(g_scene, s, n) != 0)) {
      std::memcpy(g_scene, s, n);
      g_scene[n] = '\0';
      changed = true;
    }
  }
  mrb_gc_arena_restore(M, ai);
  std::snprintf(buf, cap, "%s", g_scene);
  return changed;
}

const char* wio_game_last_scene() {
  return g_scene;
}
