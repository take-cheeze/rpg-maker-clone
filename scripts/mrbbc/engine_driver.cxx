#include <lcf_file_map.h>
#include <mruby.h>

#include <cstdio>
#include <cstring>

extern "C" void mrb_irep_0(MV* ret);
extern "C" void mrb_mruby_lcf_gem_init(mrb_state* M);
extern "C" void mrb_mruby_stringio_gem_init(mrb_state* M);
void profiler_init(mrb_state* M);

void log_bridge_write_stderr(const char* message) {
  std::fputs(message, stderr);
}

namespace {
mrb_state state;
const char* mapped_path;

const void* fixture_map(const char* path, size_t* len) {
  static const char bytes[] = "mapped LCF bytes";
  if (std::strcmp(path, mapped_path) != 0)
    return nullptr;
  *len = sizeof(bytes) - 1;
  return bytes;
}

void entry(MV* ret) {
  nfcx_state_init(&state);
  mrb_mruby_stringio_gem_init(&state);
  mrb_mruby_lcf_gem_init(&state);
  lcf_set_file_map(fixture_map);
  mrb_define_module(&state, "RGSS");
  profiler_init(&state);
  mrb_irep_0(ret);
}
}  // namespace

int main(int argc, char** argv) {
  if (argc != 2)
    return 2;
  mapped_path = argv[1];
  mrbbc_set_args(argc, argv);
  MV result = {};
  mrbbc_progname = argv[0];
  mrbbc_run(entry, &result);
  return 0;
}
