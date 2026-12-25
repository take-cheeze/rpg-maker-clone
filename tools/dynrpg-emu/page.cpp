// Both emulator hosts as one WebAssembly module for the browser page
// (src/dll_host_page.js). The page's engine calls the module and needs its
// answer at once, so a host that waits for its next request is unwound with
// Asyncify and goes on from there when that request comes.
#include <emscripten.h>

#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "../dynrpg-host/protocol.hpp"

int dynrpg_emu_main(int argc, char** argv);
int rgss_emu_main(int argc, char** argv);

// Null after the last request.
// clang-format would split an arrow.
EM_JS(char*, next_request, (), {
  return Asyncify.handleSleep(function(wakeUp) { Module['resume'] = wakeUp; });
});

bool read_line(std::string& line) {
  static std::string received;
  static size_t begin = 0;
  size_t end;
  while ((end = received.find('\n', begin)) == std::string::npos) {
    received.erase(0, begin);
    begin = 0;
    char* text = next_request();
    if (!text)
      return false;
    received += text;
    free(text);
  }
  line = received.substr(begin, end - begin);
  begin = end + 1;
  return true;
}

// `files`: one path a line.
extern "C" EMSCRIPTEN_KEEPALIVE int serve(int dynrpg, const char* files) {
  std::vector<std::string> args = {"dll-host", "--serve-found"};
  const std::string list = files;
  for (size_t begin = 0, end; begin < list.size(); begin = end + 1) {
    end = list.find('\n', begin);
    if (end == std::string::npos)
      end = list.size();
    args.push_back(list.substr(begin, end - begin));
  }
  std::vector<char*> argv;
  for (std::string& arg : args)
    argv.push_back(&arg[0]);
  argv.push_back(nullptr);
  const int status =
      (dynrpg ? dynrpg_emu_main : rgss_emu_main)(int(args.size()), argv.data());
  fflush(stdout);
  return status;
}
