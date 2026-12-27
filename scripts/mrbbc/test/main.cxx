/* The main of a gem's test program (scripts/mrbbc/gem_test.rb): every native
 * gem of the desktop archive, then the gem's test natives (GEM_TEST_INIT, its
 * test/*.c), then the world, whose top level runs the tests and exits with
 * their status. With GEM_TEST_XP the world is the desktop's XP / VX engine, and
 * the tests are the files the arguments name, run as a game's script sections
 * are: compiled at run time into nfcast-rb's World
 * (scripts/mrbbc/xp_world.cxx). */
#include <cstdio>
#include <cstring>
#include <fstream>
#include <sstream>
#include <string>

#include "mruby.h"
#include "mruby/string.h"

extern "C" {
void rpg_maker_init_shared_gems(mrb_state* M);
void mrb_mruby_rpg2k_gem_init(mrb_state* M);
void mrb_mruby_mvjs_gem_init(mrb_state* M);
void mrb_mruby_wolf_gem_init(mrb_state* M);
void mrb_mruby_nscr_gem_init(mrb_state* M);
void rpg_maker_init_renpy_gem(mrb_state* M); /* runs the closed world alone */
void rpg_maker_init_rpgxp_gem(mrb_state* M);
#ifdef GEM_TEST_INIT
void GEM_TEST_INIT(mrb_state* M);
#endif
#ifdef GEM_TEST_INIT_DECLS
GEM_TEST_INIT_DECLS
#endif
}

static mrb_value body(mrb_state* M, void* data) {
  (void)data;
  rpg_maker_init_shared_gems(M);
  mrb_mruby_rpg2k_gem_init(M);
  mrb_mruby_mvjs_gem_init(M);
  mrb_mruby_wolf_gem_init(M);
  mrb_mruby_nscr_gem_init(M);
#ifdef GEM_TEST_INIT
  GEM_TEST_INIT(M);
#endif
#ifdef GEM_TEST_INIT_CALLS
  GEM_TEST_INIT_CALLS
#endif
#ifdef GEM_TEST_XP
  rpg_maker_init_rpgxp_gem(M);
#else
  rpg_maker_init_renpy_gem(M);
#endif
  return mrb_nil_value();
}

#ifdef GEM_TEST_XP
static const char* section_path;

static mrb_value run_section(mrb_state* M, void* data) {
  const std::string& src = *static_cast<const std::string*>(data);
  return mrb_funcall(M, mrb_obj_value(mrb_class_get(M, "RPGXP")),
                     "__world_eval", 2,
                     mrb_str_new(M, src.data(), (mrb_int)src.size()),
                     mrb_str_new_cstr(M, section_path));
}
#endif

/* "Class: message" of an exception (the runtime has no inspect of an object) */
static std::string describe(mrb_state* M, mrb_value err) {
  mrb_value s = mrb_funcall(M, err, "message", 0);
  return std::string(mrb_obj_classname(M, err)) + ": " +
         std::string(RSTRING_PTR(s), (size_t)RSTRING_LEN(s));
}

static int g_argc;
static char** g_argv;
static mrb_state* g_M;
static int g_status = 1;

/* the program, inside a run of the runtime: its collector runs only in one
 * (src/main.cxx's game loop is one too) */
static void run_program(MV* ret) {
  mrb_state* M = g_M;
  /* unprotected: a raise or the report's exit ends the run, which main reports
   */
  body(M, NULL);
  *ret = mrb_nil_value();
#ifdef GEM_TEST_XP
  mrb_bool failed = false;
  mrb_value err;
  for (int i = 1; i < g_argc; ++i) {
    std::ifstream in(g_argv[i], std::ios::binary);
    std::stringstream text;
    text << in.rdbuf();
    const std::string src = text.str();
    section_path = g_argv[i];
    err = mrb_protect_error(M, run_section, (void*)&src, &failed);
    if (failed) {
      /* the file's tests did not run: a failure of its own, which the runner
       * counts as any other */
      const char* base = strrchr(g_argv[i], '/');
      printf("Fail: %s did not load\n - %s\n", base ? base + 1 : g_argv[i],
             describe(M, err).c_str());
      fflush(stdout);
    }
  }
  g_status = 0; /* the last section reports; the runner reads the results from
                   the output */
#else
  fprintf(stderr, "the test program ended without its report\n");
#endif
}

int main(int argc, char** argv) {
  g_argc = argc;
  g_argv = argv;
  g_M = mrb_open();
  MrbbcCallError error{};
  MV ret = mrb_nil_value();
  const int run = mrbbc_run_status(run_program, &ret, &error);
  if (run == MRBBC_RUN_EXIT)
    return mrbbc_run_exit_status();
  if (run != MRBBC_RUN_OK) {
    fprintf(stderr, "the test program raised %s: %s\n", error.kind,
            error.message);
    return 1;
  }
  return g_status;
}
