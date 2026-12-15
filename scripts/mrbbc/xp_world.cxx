// The mrbbc desktop's XP / VX engine, lowered in module mode and linked in
// (symbols renamed), adopted by an nfcast-rb World that then loads the game's
// script sections; and the runtime's entries into the program, which go to
// that World once it exists and to the closed world otherwise
// (scripts/mrbbc/desktop.rb).
#include <unistd.h>

#include <cstdio>
#include <cstdlib>
#include <string>

#include "mruby.h"
#include "mruby/string.h"
#include "nfcast_rb_mruby.hpp"
#include "nfcast_rb_world.hpp"

extern "C" {
void xp_user_call(int, MV*, MV*, MV*, long);
void xp_user_call_kw(int, MV*, MV*, MV*, long, long);
void xp_user_yield(MV*, const MV*, MV*, long);
void xp_irep_0(MV*);
void closed_user_call(int, MV*, MV*, MV*, long);
void closed_user_yield(MV*, const MV*, MV*, long);
// nfcast_rb_world.cpp's mrbbc_user_call and mrbbc_user_yield, renamed
void nfcast_world_user_call(int, MV*, MV*, MV*, long);
void nfcast_world_user_yield(MV*, const MV*, MV*, long);
void mrb_mruby_rpgxp_engine_adopt(mrb_state* M);
}

namespace {
nfcast_rb::World* g_world;

// A tool of the build, in xp-tools/ next to the executable; NAME in the
// environment names another.
std::string tool(const char* env, const char* file) {
  const char* v = std::getenv(env);
  if (v && *v)
    return v;
  char exe[4096];
  const ssize_t n = readlink("/proc/self/exe", exe, sizeof exe - 1);
  const std::string path(exe, n > 0 ? static_cast<size_t>(n) : 0);
  return path.substr(0, path.rfind('/') + 1) + "xp-tools/" + file;
}

// the World runs the compiler through the shell
std::string quoted(const std::string& path) {
  std::string out = "'";
  for (const char c : path)
    out += c == '\'' ? std::string("'\\''") : std::string(1, c);
  return out + "'";
}

// RPGXP.__world_eval(source, name): the section's top level, run as a module of
// the World
mrb_value world_eval(mrb_state* M, mrb_value) {
  const char* src;
  mrb_int len;
  const char* name;
  mrb_get_args(M, "sz", &src, &len, &name);
  nfcast_rb::RunError err;
  MV ret;
  if (!g_world->eval(std::string(src, static_cast<size_t>(len)), &ret, &err,
                     name)) {
    if (mrbbc_tag(&err.exception) == MRBBC_OBJ)
      mrb_exc_raise(M, err.exception);
    const std::string msg =
        std::string(name) + ": " + err.kind + ": " + err.message;
    mrb_raise(M, mrb_class_get(M, "RuntimeError"), msg.c_str());
  }
  return ret;
}
}  // namespace

// One engine family runs per process (src/main.cxx's init_maker_gem), so the
// World, once made, owns every program method number.
extern "C" void mrbbc_user_call(int id, MV* ret, MV* argv, MV* blk, long argc) {
  if (g_world)
    nfcast_world_user_call(id, ret, argv, blk, argc);
  else
    closed_user_call(id, ret, argv, blk, argc);
}
extern "C" void mrbbc_user_yield(MV* ret, const MV* blk, MV* argv, long argc) {
  if (g_world)
    nfcast_world_user_yield(ret, blk, argv, argc);
  else
    closed_user_yield(ret, blk, argv, argc);
}

extern "C" void mrb_mruby_rpgxp_engine_adopt(mrb_state* M) {
  // XP's and VX's gem inits both come here; the engine is one module
  static bool adopted;
  if (adopted)
    return;
  adopted = true;
  const std::string mrbc = tool("NFCAST_RB_MRBC", "mrbc_rb");
  static nfcast_rb::PipelineCompiler compiler(
      std::getenv("NFCAST_RB_MRBC") ? mrbc : quoted(mrbc),
      tool("NFCAST_RB_LOWER", "mrbbc_lower"));
  static nfcast_rb::World world(&compiler);
  g_world = &world;
  const nfcast_rb::World::Compiled engine{xp_user_call,  xp_user_call_kw,
                                          xp_user_yield, xp_irep_0,
                                          XP_METHODS,    XP_BLOCKS};
  nfcast_rb::RunError err;
  MV ret;
  if (!world.adopt(engine, &ret, &err)) {
    std::fprintf(stderr, "[RPGXP] engine: %s: %s\n", err.kind.c_str(),
                 err.message.c_str());
    mrb_raise(M, mrb_class_get(M, "RuntimeError"),
              "the XP engine did not load");
  }
  // the natives' mrb_funcall of a builtin (mruby-marshal's IO#write) runs it
  // through the World
  if (!nfcast_rb::attach_mruby(&world, &err)) {
    std::fprintf(stderr, "[RPGXP] World prelude: %s: %s\n", err.kind.c_str(),
                 err.message.c_str());
    mrb_raise(M, mrb_class_get(M, "RuntimeError"),
              "the XP engine did not load");
  }
  mrb_define_class_method(M, mrb_class_get(M, "RPGXP"), "__world_eval",
                          world_eval, MRB_ARGS_REQ(2));
  // the main object, a section's self, for Kernel#eval
  // (mruby-rpgxp/mrblib_mrbbc/world_eval.rb)
  mrb_gv_set(M, mrb_intern_lit(M, "$__xp_main"), mrb_top_self(M));
}
