// RGSS.plugin_host_request(text) -> reply or nil: one request/reply exchange
// with an external DynRPG plugin host (tools/dynrpg-host --serve).
// RGSS.dll_host_request(text) is the same for the DLLs of Win32API
// (tools/rgss-dll-host). A host runs native code, so it starts only when the
// user names both its command (DYNRPG_HOST, RGSS_DLL_HOST) and the files
// (DYNRPG_PLUGINS, RGSS_DLLS, ':'-separated) in the environment -- never from
// game data. In the browser nothing native runs: the host is the x86 emulator
// as a second WebAssembly module (tools/dynrpg-emu/page.cpp), which the page
// starts with the game's own DLLs (src/dll_host_page.js).
#pragma once

#include <mruby.h>
#include <mruby/string.h>

#if (defined(__linux__) && !defined(__ANDROID__)) || defined(__APPLE__)
#define RGSS_PLUGIN_HOST 1
#include <poll.h>
#include <signal.h>
#include <sys/wait.h>
#include <unistd.h>

#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>
#elif defined(__EMSCRIPTEN__)
#define RGSS_PLUGIN_HOST 1
#include <emscripten.h>

#include <cstdio>
#include <cstdlib>
#include <string>

// The reply, to free(), or null when the page runs no host for `files`.
EM_JS(char*,
      rgss_dll_host_exchange,
      (const char* files, const char* data, int size, int* reply_size),
      {
        const host =
            Module['dllHosts'] && Module['dllHosts'][UTF8ToString(files)];
        if (!host)
          return 0;
        const reply = host(HEAPU8.slice(data, data + size));
        if (!reply)
          return 0;
        const at = _malloc(reply.length + 1);
        HEAPU8.set(reply, at);
        HEAP32[reply_size >> 2] = reply.length;
        return at;
      });
#endif

namespace rgss_plugin_host {

#ifdef RGSS_PLUGIN_HOST

struct Host {
  // Environment variables: the command, the files, the working directory.
  const char *command, *files, *dir;
  const char* label;
  Host(const char* command,
       const char* files,
       const char* dir,
       const char* label)
      : command(command), files(files), dir(dir), label(label) {}
#ifndef __EMSCRIPTEN__
  pid_t pid = -1;
  int in = -1, out = -1;
#endif
  bool failed = false;
  std::string pending;
};

inline Host& dynrpg() {
  static Host h{"DYNRPG_HOST", "DYNRPG_PLUGINS", "DYNRPG_DIR",
                "[RPG2k] DynRPG"};
  return h;
}

inline Host& dll() {
  static Host h{"RGSS_DLL_HOST", "RGSS_DLLS", "RGSS_DLL_DIR", "[RGSS] DLL"};
  return h;
}

// Protocol lines start with '\x01' and end at "\x01."; anything else is a
// plugin's own output, passed to the log. True once the reply is whole.
inline bool take_lines(Host& h, std::string& reply) {
  size_t begin = 0, newline;
  bool whole = false;
  while (!whole &&
         (newline = h.pending.find('\n', begin)) != std::string::npos) {
    std::string line = h.pending.substr(begin, newline - begin);
    begin = newline + 1;
    if (!line.empty() && line.back() == '\r')
      line.pop_back();
    if (line == "\x01.")
      whole = true;
    else if (!line.empty() && line[0] == '\x01')
      reply.append(line, 1, std::string::npos).push_back('\n');
    else if (!line.empty())
      std::fprintf(stderr, "%s: %s\n", h.label, line.c_str());
  }
  h.pending.erase(0, begin);
  return whole;
}

#ifdef __EMSCRIPTEN__
inline bool start(Host& h) {
  return !h.failed;
}

inline bool exchange(Host& h,
                     const char* data,
                     size_t size,
                     std::string& reply) {
  int got = 0;
  char* text =
      rgss_dll_host_exchange(h.files, data, static_cast<int>(size), &got);
  if (text) {
    h.pending.append(text, got);
    std::free(text);
    if (take_lines(h, reply))
      return true;
    std::fprintf(stderr, "%s host stopped\n", h.label);
  }
  h.failed = true;
  return false;
}
#else
inline void stop(Host& h, const char* why) {
  std::fprintf(stderr, "%s host stopped: %s\n", h.label, why);
  close(h.in);
  close(h.out);
  if (h.pid > 0) {
    kill(h.pid, SIGKILL);
    waitpid(h.pid, nullptr, 0);
  }
  h.pid = -1;
  h.failed = true;
}

inline bool start(Host& h) {
  if (h.pid > 0)
    return true;
  const char* command = std::getenv(h.command);
  const char* plugins = std::getenv(h.files);
  if (h.failed || !command || !*command || !plugins || !*plugins)
    return false;

  // The shell word-splits the command ("wine /path/dynrpg-host.exe"); plugin
  // paths stay whole arguments.
  std::vector<std::string> args = {"/bin/sh", "-c",
                                   std::string("cd \"${") + h.dir +
                                       ":-.}\" && exec $" + h.command +
                                       " --serve \"$@\"",
                                   "sh"};
  const std::string list = plugins;
  for (size_t begin = 0; begin <= list.size();) {
    size_t end = list.find(':', begin);
    if (end == std::string::npos)
      end = list.size();
    if (end > begin)
      args.push_back(list.substr(begin, end - begin));
    begin = end + 1;
  }
  std::vector<char*> argv;
  for (std::string& a : args)
    argv.push_back(&a[0]);
  argv.push_back(nullptr);

  int to_child[2], from_child[2];
  if (pipe(to_child) != 0)
    return false;
  if (pipe(from_child) != 0) {
    close(to_child[0]);
    close(to_child[1]);
    return false;
  }
  // A host that died must show up as a write error, not kill the game.
  signal(SIGPIPE, SIG_IGN);
  h.pid = fork();
  if (h.pid == 0) {
    dup2(to_child[0], 0);
    dup2(from_child[1], 1);
    close(to_child[0]);
    close(to_child[1]);
    close(from_child[0]);
    close(from_child[1]);
    execv(argv[0], argv.data());
    _exit(127);
  }
  close(to_child[0]);
  close(from_child[1]);
  h.in = to_child[1];
  h.out = from_child[0];
  h.pending.clear();
  if (h.pid < 0) {
    stop(h, "fork failed");
    return false;
  }
  return true;
}

inline bool exchange(Host& h,
                     const char* data,
                     size_t size,
                     std::string& reply) {
  while (size) {
    const ssize_t n = write(h.in, data, size);
    if (n <= 0)
      return stop(h, "cannot write to it"), false;
    data += n;
    size -= n;
  }
  for (;;) {
    if (take_lines(h, reply))
      return true;
    pollfd fd = {h.out, POLLIN, 0};
    // Wine's first start can take many seconds; a stuck plugin must still not
    // freeze the game for good.
    if (poll(&fd, 1, 30000) <= 0)
      return stop(h, "no reply in 30 seconds"), false;
    char buffer[4096];
    const ssize_t n = read(h.out, buffer, sizeof(buffer));
    if (n <= 0)
      return stop(h, "it exited"), false;
    h.pending.append(buffer, n);
  }
}
#endif

inline mrb_value request_of(mrb_state* M, Host& h) {
  const char* text;
  mrb_int size;
  mrb_get_args(M, "s", &text, &size);
  std::string reply;
  if (start(h) && exchange(h, text, size, reply))
    return mrb_str_new(M, reply.data(), reply.size());
  return mrb_nil_value();
}

inline mrb_value request(mrb_state* M, mrb_value) {
  return request_of(M, dynrpg());
}

inline mrb_value dll_request(mrb_state* M, mrb_value) {
  return request_of(M, dll());
}
#else
inline mrb_value request(mrb_state*, mrb_value) {
  return mrb_nil_value();
}

inline mrb_value dll_request(mrb_state*, mrb_value) {
  return mrb_nil_value();
}
#endif

inline void define(mrb_state* M, RClass* rgss) {
  mrb_define_module_function(M, rgss, "plugin_host_request", request,
                             MRB_ARGS_REQ(1));
  mrb_define_module_function(M, rgss, "dll_host_request", dll_request,
                             MRB_ARGS_REQ(1));
}

}  // namespace rgss_plugin_host
