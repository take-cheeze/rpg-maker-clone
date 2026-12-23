// The Windows and C runtime functions DynRPG plugins import, as far as they
// need them. Guest code reaches nothing else of the host: files only under the
// working directory, no processes, no network.
#pragma once
#include <cstdio>
#include <map>
#include <string>
#include <vector>

#include "machine.hpp"

class Runtime {
 public:
  explicit Runtime(Machine& machine);
  ~Runtime();

  // The address for an import slot; unknown functions abandon the callback that
  // calls them.
  uint32_t resolve(const std::string& dll, const std::string& name);

  // printf's `format` with its arguments at guest address `args`.
  std::string format(uint32_t format_at, uint32_t args);

  // `path` if a plugin may open it, else "".
  static std::string sandbox(std::string path);

 private:
  struct Function {
    int pop;
    std::function<uint32_t(Frame&)> call;
    std::function<double(Frame&)> real;
  };
  struct Found {
    std::string name;
    uint32_t size;
    bool directory;
  };
  static std::vector<Found> find(const std::string& pattern);
  void add(const std::string& name,
           int stdcall_args,
           std::function<uint32_t(Frame&)> call);
  void add_c(const std::string& name, std::function<uint32_t(Frame&)> call);
  void add_memory();
  void add_stdio();
  void add_kernel();
  void add_user();

  FILE* file(uint32_t handle);  // null for one that is not open
  uint32_t emit(uint32_t handle, const std::string& text);
  // section -> key -> value of an INI file, keys as written.
  using Ini = std::vector<
      std::pair<std::string, std::vector<std::pair<std::string, std::string>>>>;
  Ini read_ini(uint32_t path_at);

  Machine& machine_;
  std::map<std::string, Function> functions_;
  std::map<std::string, uint32_t> resolved_;
  std::map<uint32_t, FILE*> files_;
  std::map<std::string, uint32_t> atoms_;
  std::map<uint32_t, std::vector<Found>> finds_;
  std::vector<uint32_t> tls_;
  uint32_t iob_ = 0, errno_ = 0, last_error_ = 0, handle_ = 0x100;
};
