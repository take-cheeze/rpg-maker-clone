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
void rpg_maker_init_renpy_gem(mrb_state* M); /* runs the closed world alone */
void rpg_maker_init_rpgxp_gem(mrb_state* M);
#ifdef GEM_TEST_INIT
void GEM_TEST_INIT(mrb_state* M);
#endif
}

static mrb_value body(mrb_state* M, void* data) {
  (void)data;
  rpg_maker_init_shared_gems(M);
  mrb_mruby_rpg2k_gem_init(M);
  mrb_mruby_mvjs_gem_init(M);
  mrb_mruby_wolf_gem_init(M);
#ifdef GEM_TEST_INIT
  GEM_TEST_INIT(M);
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

static int report_raise(mrb_state* M, mrb_value err, const char* what) {
  fprintf(stderr, "%s raised %s\n", what, describe(M, err).c_str());
  return 1;
}

int main(int argc, char** argv) {
  mrb_state* M = mrb_open();
  mrb_bool failed = false;
  mrb_value err = mrb_protect_error(M, body, NULL, &failed);
  if (failed)
    return report_raise(M, err, "the test program");
#ifdef GEM_TEST_XP
  for (int i = 1; i < argc; ++i) {
    std::ifstream in(argv[i], std::ios::binary);
    std::stringstream text;
    text << in.rdbuf();
    const std::string src = text.str();
    section_path = argv[i];
    err = mrb_protect_error(M, run_section, (void*)&src, &failed);
    if (failed) {
      /* the file's tests did not run: a failure of its own, which the runner
       * counts as any other */
      const char* base = strrchr(argv[i], '/');
      printf("Fail: %s did not load\n - %s\n", base ? base + 1 : argv[i],
             describe(M, err).c_str());
      fflush(stdout);
    }
  }
  return 0; /* the last section reports; the runner reads the results from the
               output */
#else
  (void)argc;
  (void)argv;
#endif
  fprintf(stderr, "the test program ended without its report\n");
  return 1;
}
