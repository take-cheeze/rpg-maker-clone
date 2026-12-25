// The Windows and C runtime functions DynRPG plugins import, as far as they
// need them. Guest code reaches nothing else of the host: files only under the
// working directory, no processes, no network.
#pragma once
#include <cstdio>
#include <map>
#include <set>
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

  // The keys held down from now on, as Windows numbers them, and whether a
  // plugin imports a function that tells of them.
  void hold_keys(const std::vector<int>& keys) {
    keys_.clear();
    keys_.insert(keys.begin(), keys.end());
  }
  bool reads_keys() const {
    for (const char* name :
         {"GetKeyState", "GetAsyncKeyState", "GetKeyboardState"})
      if (resolved_.count(name))
        return true;
    return false;
  }

  // What LoadLibrary and GetModuleHandle give for a DLL's name (null: for the
  // program itself), and GetProcAddress for such a handle; 0 by default.
  std::function<uint32_t(const char*)> module_handle;
  std::function<uint32_t(uint32_t, const std::string&)> proc_address;

  // What the working directory is called in absolute paths.
  static constexpr const char* GAME_FOLDER = "C:\\Game";
  // `path` relative to the working directory if a plugin may open it, else "".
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
  // runtime_more.cpp
  void add_text();
  void add_time();
  void add_files();
  void add_answers();
  // runtime_win32.cpp
  void add_heap();
  void add_startup();
  void add_handles();
  void add_visual_c();
  std::string wide_text(uint32_t at);  // as UTF-8
  static void append_utf8(std::string& out, uint32_t character);
  static std::vector<uint16_t> to_units(const std::string& utf8);
  uint32_t table_runner(bool checked);
  // GetModuleHandle and GetProcAddress for Windows' own DLLs; 0 for others.
  uint32_t system_module(const std::string& name);
  uint32_t system_function(uint32_t module, const std::string& name);
  uint32_t data(const std::string& name);  // of a variable; 0 for a function
  FILE* descriptor(uint32_t fd);
  void opened(uint32_t handle);    // gives a new FILE its descriptor
  void note_end(uint32_t handle);  // after reading, for the guest's feof()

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
  std::map<uint32_t, FILE*> handles_;  // CreateFile's
  // VirtualAlloc's address -> the block it lies in and its size.
  std::map<uint32_t, std::pair<uint32_t, uint32_t>> virtual_;
  std::vector<uint32_t> tls_;
  std::set<int> keys_;
  uint32_t token_ = 0, random_ = 1, tm_ = 0, unwind_ = 0, next_descriptor_ = 3;
  uint32_t iob_ = 0, errno_ = 0, last_error_ = 0, handle_ = 0x100;
};
