// The Maix firmwares' calls into Ruby, on the mruby VM or on nfcxx's mrbbc
// (MAIX_MRBBC=1, scripts/maix/mrbbc_mruby.bash: the library's headers are
// mruby_compat's, which define NFCX_MRUBY_COMPAT_H).
#pragma once

#include <mruby.h>
#include <mruby/class.h>

#ifdef NFCX_MRUBY_COMPAT_H
extern "C" void rpg_maker_init_shared_gems(mrb_state* M);
extern "C" void rpg_maker_init_rpg2k_gem(mrb_state* M);
extern "C" void mrbbc_entry_RPG2k_initialize(mrb_value*,
                                             mrb_value*,
                                             mrb_value*);
extern "C" void mrbbc_entry_RPG2k_main_loop(mrb_value*, mrb_value*, mrb_value*);
extern "C" void mrbbc_entry_RPG2k_current_scene_name(mrb_value*,
                                                     mrb_value*,
                                                     mrb_value*);
#else
#include "bc2cpp_entry.hxx"
#endif

// MRBBC_RUN: the mrbbc runtime frees nothing outside mrbbc_run_status, which
// also bounds its scan of the C stack and catches a raise (a longjmp), so
// every call into Ruby goes through one. A raise out of body is left in
// M->exc, as the VM leaves it.
template <class Body>
void maix_ruby_run(mrb_state* M, Body body) {
#ifdef NFCX_MRUBY_COMPAT_H
  static Body* pending;
  pending = &body;
  mrb_value ret = mrb_nil_value();
  MrbbcCallError error;
  if (mrbbc_run_status([](mrb_value*) { (*pending)(); }, &ret, &error) !=
      MRBBC_RUN_OK)
    M->exc = mrb_obj_ptr(nfcx_error_object(M, &error));
#else
  (void)M;
  body();
#endif
}

// mrb_open with every gem started. A gem whose start raised leaves M->exc set.
inline mrb_state* maix_ruby_open(void) {
  mrb_state* M = mrb_open();
#ifdef NFCX_MRUBY_COMPAT_H
  if (M && !M->exc) {
    maix_ruby_run(M, [M] {
      rpg_maker_init_shared_gems(M);
      rpg_maker_init_rpg2k_gem(M);
    });
  }
#endif
  return M;
}

// RPG2k.new(*args); call it inside maix_ruby_run.
inline mrb_value maix_ruby_new_game(mrb_state* M, mrb_value args) {
#ifdef NFCX_MRUBY_COMPAT_H
  RObject* object = mrb_obj_alloc(M, MRB_TT_OBJECT, mrb_class_get(M, "RPG2k"));
  mrb_value init_args[] = {object->v, args};
  mrb_value ignored = mrb_nil_value();
  mrb_value block = mrb_nil_value();
  mrbbc_entry_RPG2k_initialize(&ignored, init_args, &block);
  return object->v;
#else
  return bc2cpp_entry_RPG2k_new(M, 1, &args);
#endif
}

// RPG2k#main_loop; call it inside maix_ruby_run.
inline void maix_ruby_main_loop(mrb_state* M, mrb_value game) {
#ifdef NFCX_MRUBY_COMPAT_H
  (void)M;
  mrb_value ret = mrb_nil_value();
  mrb_value block = mrb_nil_value();
  mrbbc_entry_RPG2k_main_loop(&ret, &game, &block);
#else
  bc2cpp_entry_RPG2k_main_loop(M, game);
#endif
}

// RPG2k#current_scene_name; call it inside maix_ruby_run.
inline mrb_value maix_ruby_scene_name(mrb_state* M, mrb_value game) {
#ifdef NFCX_MRUBY_COMPAT_H
  (void)M;
  mrb_value ret = mrb_nil_value();
  mrb_value block = mrb_nil_value();
  mrbbc_entry_RPG2k_current_scene_name(&ret, &game, &block);
  return ret;
#else
  return bc2cpp_entry_RPG2k_current_scene_name(M, game);
#endif
}
