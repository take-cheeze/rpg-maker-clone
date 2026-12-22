// RGSS.plugin_host_request(text) -> reply or nil: one request/reply exchange
// with an external DynRPG plugin host (tools/dynrpg-host --serve). It runs
// native code, so it starts only when the user names both the host command
// (DYNRPG_HOST) and the plugin files (DYNRPG_PLUGINS, ':'-separated) in the
// environment -- never from game data.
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
#endif

namespace rgss_plugin_host {

#ifdef RGSS_PLUGIN_HOST

struct Host {
  pid_t pid = -1;
  int in = -1, out = -1;
  bool failed = false;
  std::string pending;
};

inline Host& host() {
  static Host h;
  return h;
}

inline void stop(const char* why) {
  Host& h = host();
  std::fprintf(stderr, "[RPG2k] DynRPG host stopped: %s\n", why);
  close(h.in);
  close(h.out);
  if (h.pid > 0) {
    kill(h.pid, SIGKILL);
    waitpid(h.pid, nullptr, 0);
  }
  h.pid = -1;
  h.failed = true;
}

inline bool start() {
  Host& h = host();
  if (h.pid > 0)
    return true;
  const char* command = std::getenv("DYNRPG_HOST");
  const char* plugins = std::getenv("DYNRPG_PLUGINS");
  if (h.failed || !command || !*command || !plugins || !*plugins)
    return false;

  // The shell word-splits DYNRPG_HOST ("wine /path/dynrpg-host.exe"); plugin
  // paths stay whole arguments.
  std::vector<std::string> args = {
      "/bin/sh", "-c",
      "cd \"${DYNRPG_DIR:-.}\" && exec $DYNRPG_HOST --serve \"$@\"", "sh"};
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
    stop("fork failed");
    return false;
  }
  return true;
}

// Protocol lines start with '\x01' and end at "\x01."; anything else is a
// plugin's own output, passed to the log.
inline bool exchange(const char* data, size_t size, std::string& reply) {
  Host& h = host();
  while (size) {
    const ssize_t n = write(h.in, data, size);
    if (n <= 0)
      return stop("cannot write to it"), false;
    data += n;
    size -= n;
  }
  for (;;) {
    size_t newline;
    while ((newline = h.pending.find('\n')) != std::string::npos) {
      std::string line = h.pending.substr(0, newline);
      h.pending.erase(0, newline + 1);
      if (!line.empty() && line.back() == '\r')
        line.pop_back();
      if (line == "\x01.")
        return true;
      if (!line.empty() && line[0] == '\x01')
        reply.append(line, 1, std::string::npos).push_back('\n');
      else if (!line.empty())
        std::fprintf(stderr, "[RPG2k] DynRPG: %s\n", line.c_str());
    }
    pollfd fd = {h.out, POLLIN, 0};
    // Wine's first start can take many seconds; a stuck plugin must still not
    // freeze the game for good.
    if (poll(&fd, 1, 30000) <= 0)
      return stop("no reply in 30 seconds"), false;
    char buffer[4096];
    const ssize_t n = read(h.out, buffer, sizeof(buffer));
    if (n <= 0)
      return stop("it exited"), false;
    h.pending.append(buffer, n);
  }
}

#endif  // RGSS_PLUGIN_HOST

inline mrb_value request(mrb_state* M, mrb_value) {
  const char* text;
  mrb_int size;
  mrb_get_args(M, "s", &text, &size);
#ifdef RGSS_PLUGIN_HOST
  std::string reply;
  if (start() && exchange(text, size, reply))
    return mrb_str_new(M, reply.data(), reply.size());
#endif
  return mrb_nil_value();
}

inline void define(mrb_state* M, RClass* rgss) {
  mrb_define_module_function(M, rgss, "plugin_host_request", request,
                             MRB_ARGS_REQ(1));
}

}  // namespace rgss_plugin_host
