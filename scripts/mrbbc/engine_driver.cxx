#include <mruby.h>

#include <cstdio>

extern "C" void mrb_irep_0(MV* ret);
extern "C" void mrb_mruby_lcf_gem_init(mrb_state* M);
extern "C" void mrb_mruby_stringio_gem_init(mrb_state* M);
void profiler_init(mrb_state* M);

void log_bridge_write_stderr(const char* message) {
  std::fputs(message, stderr);
}

namespace {
mrb_state state;

void entry(MV* ret) {
  nfcx_state_init(&state);
  mrb_mruby_stringio_gem_init(&state);
  mrb_mruby_lcf_gem_init(&state);
  mrb_define_module(&state, "RGSS");
  profiler_init(&state);
  mrb_irep_0(ret);
}
}  // namespace

int main(int argc, char** argv) {
  (void)argc;
  MV result = {};
  mrbbc_progname = argv[0];
  mrbbc_run(entry, &result);
  return 0;
}
