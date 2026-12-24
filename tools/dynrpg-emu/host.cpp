// dynrpg-host's `--serve` mode without Windows: the plugin DLLs run in an x86
// emulator, against the same stand-in for the parts of RPG_RT 1.08 they touch.
#include <algorithm>
#include <csignal>
#include <cstdio>
#include <cstring>
#include <memory>
#include <set>

#include "../dynrpg-host/comment.hpp"
#include "../dynrpg-host/drawing.hpp"
#include "../dynrpg-host/layout.hpp"
#include "../dynrpg-host/protocol.hpp"
#include "../dynrpg-host/text.hpp"
#include "machine.hpp"
#include "runtime.hpp"

namespace {

const uint32_t BLOCK = 0x10000;
const uint32_t SOUND_SIZE = 20, MUSIC_SIZE = 24, LIST_SIZE = 12;
const uint32_t MAX_ID = 1000000;

struct Plugin {
  Module module;
  std::string name;
};

// RPG_RT as far as a plugin sees it. Offsets and addresses are layout.hpp's.
class Game {
 public:
  Game();
  bool load(const char* file);
  void start();  // onStartup and onInitFinished

  // What answer_requests() drives.
  std::vector<int> variables() { return values<int>(VARIABLES_AT, 4); }
  std::vector<bool> switches() { return values<bool>(SWITCHES_AT, 1); }
  void on_variable(int id, int value);
  void on_switch(int id, bool value);
  void on_clear();
  void on_hero(int id, const char* name);
  void on_hero_name(int id, const char* name);
  void on_conditions(int id, const char* list);
  void on_hero_numbers(int id, const std::vector<int>& numbers);
  std::vector<int> hero_numbers(int id);
  std::vector<int> hero_conditions(int id);
  void on_party(const char* list);
  void on_new_game();
  void on_save(int slot);
  void on_load(int slot);
  void on_frame(int scene);
  void on_title() { tell("onInitTitleScreen", {}); }
  void on_exit() { tell("onExit", {}); }
  void on_system_graphic(int which, const char* name) {
    drawing_.system_graphic(which, name);
  }
  void on_keys(const std::vector<int>& held) { runtime.hold_keys(held); }
  bool wants_frames() { return has("onFrame") || has("onDrawScreen"); }
  std::string wants_requests();
  void on_screen(const char* hex) { drawing_.show(hex); }
  void on_screen_rows(const char* rows) { drawing_.show_rows(rows); }
  bool wants_screen() const { return drawing_.used(); }
  std::vector<std::string> drawn() { return drawing_.drawn(); }
  bool on_comment(const std::string& text, int event_id);

  // Calls a callback in every plugin that has it, `ask` until one returns
  // false, which it then returns. One that faults is not called again: some
  // would every frame.
  bool has(const char* name);
  bool ask(const char* name, const std::vector<uint32_t>& arguments) {
    return call_all(name, arguments, true);
  }
  void tell(const char* name, const std::vector<uint32_t>& arguments) {
    call_all(name, arguments, false);
  }
  Hooks<Machine, Game>& hooks() { return hooks_; }
  uint32_t battler(char side, int id) {
    return side == 'm' ? hooks_.monster(id) : item(object(ACTORS_GLOBAL), id);
  }

 private:
  bool call_all(const char* name,
                const std::vector<uint32_t>& arguments,
                bool asking);
  template <class T>
  std::vector<T> values(uint32_t array_at, uint32_t width);
  uint32_t system() { return object(SYSTEM_GLOBAL); }
  // global -> A -> B.
  uint32_t object(uint32_t global) { return m.r32(m.r32(global)); }

  void build_rpg_rt();
  void build_media();
  uint32_t build_list(uint32_t global);
  const Trap* rpg_rt(uint32_t address);
  uint32_t implemented(uint32_t address, Frame& frame, bool& done);

  // Delphi's AnsiString: the pointer addresses the characters, with the length
  // at -4 and the reference count at -8.
  void release_string(uint32_t slot);
  void assign_string(uint32_t slot, uint32_t str);
  void new_string(uint32_t slot, const std::string& chars);
  std::string string_at(uint32_t slot) { return m.cstr(m.r32(slot)); }

  uint32_t item(uint32_t global, int id);
  int variable(int id);
  std::string actor_name(int id);
  void join_party(int id);
  void play(const char* what, uint32_t sound, bool music);

  bool guarded(const char* name,
               const std::function<void()>& call,
               bool quiet = false);
  uint32_t callback(const Plugin& p, const char* name) {
    return p.module.find(name);
  }

  Machine m;
  Runtime runtime{m};
  Drawing<Machine> drawing_{m};
  Hooks<Machine, Game> hooks_{m, *this};
  std::vector<Plugin> plugins_;
  std::vector<std::pair<uint32_t, Trap>> stubs_;
  std::set<uint32_t> named_catalogs_;
  uint32_t party_[MAX_PARTY] = {};
  HeroTotals totals_;
  uint32_t hero_methods_ = 0;
  std::set<std::pair<std::string, std::string>> faulted_;  // plugin, callback
  bool in_frame_ = false;
  std::set<uint32_t> told_;  // stubs reported from onFrame
  uint32_t parsed_ = 0, script_line_ = 0, next_line_ = 0;
  uint32_t keep_ = 0;
  // The code range as it was, to tell what a callback patched.
  std::string code_;
  void report_patches();
  std::string kept_;  // what onSaveGame handed over
};

Game::Game() {
  build_rpg_rt();
  parsed_ = m.alloc(sizeof(Comment));
  script_line_ = m.alloc(LINE_SIZE);
  next_line_ = m.alloc(4);
  Trap keep;
  keep.name = "keep save data";
  keep.call = [this](Frame& f) {
    const int length = int(f.arg(1));
    kept_ = length > 0 ? m.bytes(f.arg(0), length) : "";
    return 0u;
  };
  keep_ = m.trap(std::move(keep));
}

void Game::build_rpg_rt() {
  // The code is only ever trapped; the pointer globals after it are data.
  m.map(CODE_BEGIN - 0x1000, GLOBALS_END - CODE_BEGIN + 0x1000);
  code_.assign(CODE_END - CODE_BEGIN, '\xFF');  // invalid instructions
  m.write(CODE_BEGIN, code_.data(), code_.size());
  for (const Stub& s : STUBS) {
    Trap trap;
    trap.name = s.name;
    trap.pop = s.pop;
    trap.call = [this, s](Frame& f) {
      bool done = false;
      const uint32_t result = implemented(s.address, f, done);
      // A frame repeats its calls 60 times a second.
      if (!done && (!in_frame_ || told_.insert(s.address).second))
        printf("stub: %06X %s (eax=%08X edx=%08X ecx=%08X)\n", s.address,
               s.name, f.reg(EAX), f.reg(EDX), f.reg(ECX));
      m.set(EDX, 0);
      return result;
    };
    stubs_.emplace_back(s.address, std::move(trap));
  }
  m.trap_range(CODE_BEGIN, CODE_END - 1,
               [this](uint32_t at) { return rpg_rt(at); });

  // Object globals: global -> A, A's first word -> zeroed B. That satisfies
  // both `T *&` and catalog references.
  for (uint32_t address : OBJECT_GLOBALS) {
    const uint32_t a = m.alloc(BLOCK);
    m.w32(a, m.alloc(BLOCK));
    m.w32(address, a);
  }
  for (uint32_t address : BOOL_GLOBALS)
    m.w32(address, m.alloc(BLOCK));

  hero_methods_ = m.alloc(4 * HERO_METHOD_COUNT);
  for (int i = 0; i < HERO_METHOD_COUNT; ++i)
    m.w32(hero_methods_ + 4 * i, hero_method(i));

  drawing_.build(object(SCREEN_GLOBAL));
  build_media();
  for (const Kind& kind : KINDS) {
    build_list(kind.global);
    named_catalogs_.insert(object(kind.global));
  }
  for (uint32_t global : {DB_ACTORS_GLOBAL, ACTORS_GLOBAL}) {
    build_list(global);
    named_catalogs_.insert(object(global));
  }
  // Indexed from 0 without GetFromList; an empty slot reads as no monster.
  m.w32(build_list(MONSTERS_GLOBAL) + 8, MAX_MONSTERS);
  for (int i = 0; i < HERO_METHOD_COUNT; ++i)
    m.w32(MONSTER_METHODS + 4 * i, hero_method(i));
  code_ = m.bytes(CODE_BEGIN, code_.size());
  m.w32(system() + SYSTEM_GRAPHIC_AT, drawing_.build_system());
}

// system-> and dbSystem->...SE and music. The system's own are empty, so the
// SDK's accessors fall back to the database's, named after their slot.
void Game::build_media() {
  const uint32_t db = object(DB_SYSTEM_GLOBAL);
  for (int i = 0; i < 2 * SOUND_COUNT; ++i) {
    const bool database = i >= SOUND_COUNT;
    const uint32_t sound = m.alloc(SOUND_SIZE);
    const uint32_t values[] = {0x475E14, 0, 100, 100, 50};
    m.write(sound, values, sizeof(values));
    if (database)
      new_string(sound + 4, SOUND_NAMES[i - SOUND_COUNT]);
    m.w32((database ? db + DB_SOUNDS_AT : system() + SYSTEM_SOUNDS_AT) +
              4 * (i % SOUND_COUNT),
          sound);
  }
  for (int i = 0; i < 2 * MUSIC_COUNT; ++i) {
    const bool database = i >= MUSIC_COUNT;
    const uint32_t music = m.alloc(MUSIC_SIZE);
    const uint32_t values[] = {0x475E98, 0, 0, 100, 100, 50};
    m.write(music, values, sizeof(values));
    if (database)
      new_string(music + 4, MUSIC_NAMES[i - MUSIC_COUNT]);
    m.w32((database ? db + DB_MUSIC_AT : system() + SYSTEM_MUSIC_AT) +
              4 * (i % MUSIC_COUNT),
          music);
  }
}

// The catalog's RPG::DList: {vtable, items, count}.
uint32_t Game::build_list(uint32_t global) {
  const uint32_t list = m.alloc(LIST_SIZE);
  m.w32(list + 4, m.alloc(BLOCK));
  m.w32(object(global) + 8, list);
  return list;
}

const Trap* Game::rpg_rt(uint32_t address) {
  for (const auto& stub : stubs_)
    if (stub.first == address)
      return &stub.second;
  return nullptr;
}

// The RPG_RT routines that do real work; the rest only return 0.
uint32_t Game::implemented(uint32_t address, Frame& f, bool& done) {
  const uint32_t eax = f.reg(EAX), edx = f.reg(EDX);
  done = true;
  const int total = hero_total(address);
  uint32_t of_monster;
  if (total >= 0 && hooks_.monster_total(eax, total, of_monster))
    return of_monster;
  if (total >= 0 || address == HERO_GET_NAME) {
    const int id = int(m.r32(eax + ACTOR_ID_AT));
    if (item(object(ACTORS_GLOBAL), id) == eax) {
      if (total >= 0)
        return totals_.get(
            id, total,
            int(m.r32(eax + HERO_FIELDS[HERO_DIFF_FIELD + total].at)));
      new_string(edx, actor_name(id));
      return 0;
    }
  }
  switch (address) {
    case 0x4027AC: {  // DArray reallocate
      const uint32_t old = m.r32(eax);
      if (int(edx) <= 0) {
        m.free(old);
        m.w32(eax, 0);
      } else {
        m.w32(eax, m.realloc(old, edx));
      }
      return 0;
    }
    case 0x4044EC:
      release_string(eax);
      return 0;
    case 0x404540:
      assign_string(eax, edx);
      return 0;
    case 0x4045DC: {
      const int length = int(f.reg(ECX));
      new_string(eax, length > 0 ? m.bytes(edx, length) : "");
      return 0;
    }
    case 0x471FBC:
      puts("sound: stop");
      return 0;
    case 0x475740:  // GetFromList: 1-based, only the catalogs built here
      if (!named_catalogs_.count(eax))
        return 0;
      return item(eax, int(edx));
    case 0x48B408:
      play("music", edx, true);
      return 0;
    case 0x48B4E0:
      printf("music: fade out %d\n", int(edx));
      return 0;
    case 0x48B538:
      play("sound", edx, false);
      return 0;
    case 0x4A6014:
      return edx < MAX_PARTY ? party_[edx] : 0;
    default: {
      uint32_t stack[3] = {}, result = 0;
      for (int i = 0; i < drawing_.stack_arguments(address); ++i)
        stack[i] = f.arg(i);
      done = drawing_.call(address, eax, edx, f.reg(ECX), stack, result);
      return result;
    }
  }
}

void Game::play(const char* what, uint32_t at, bool music) {
  if (!at)
    return;
  const std::string name = string_at(at + 4);
  if (music)
    printf("%s: play %s fade %d volume %d speed %d pan %d\n", what,
           name.c_str(), int(m.r32(at + 8)), int(m.r32(at + 12)),
           int(m.r32(at + 16)), int(m.r32(at + 20)));
  else
    printf("%s: play %s volume %d speed %d pan %d\n", what, name.c_str(),
           int(m.r32(at + 8)), int(m.r32(at + 12)), int(m.r32(at + 16)));
}

void Game::release_string(uint32_t slot) {
  if (const uint32_t str = m.r32(slot)) {
    const int count = int(m.r32(str - 8));
    if (count > 0) {
      m.w32(str - 8, count - 1);
      if (count == 1)
        m.free(str - 8);
    }
    m.w32(slot, 0);
  }
}

void Game::assign_string(uint32_t slot, uint32_t str) {
  if (str && int(m.r32(str - 8)) > 0)
    m.w32(str - 8, m.r32(str - 8) + 1);
  release_string(slot);
  m.w32(slot, str);
}

void Game::new_string(uint32_t slot, const std::string& chars) {
  uint32_t str = 0;
  if (!chars.empty()) {
    const uint32_t head = m.alloc(9 + chars.size());
    m.w32(head, 1);
    m.w32(head + 4, chars.size());
    str = head + 8;
    m.write(str, chars.data(), chars.size());
  }
  release_string(slot);
  m.w32(slot, str);
}

// The id-th entry of a catalog, 0 outside it.
uint32_t Game::item(uint32_t catalog, int id) {
  const uint32_t list = m.r32(catalog + 8);
  if (id < 1 || id > int(m.r32(list + 8)))
    return 0;
  return m.r32(m.r32(list + 4) + 4 * (id - 1));
}

template <class T>
std::vector<T> Game::values(uint32_t array_at, uint32_t width) {
  const int size = int(m.r32(system() + array_at));
  if (size <= 0 || size > int(MAX_ID))
    return {};
  const std::string data =
      m.bytes(m.r32(system() + array_at + 4), size_t(size) * width);
  std::vector<T> out(size);
  for (int i = 0; i < size; ++i) {
    int32_t value = 0;
    memcpy(&value, data.data() + i * width, width);
    out[i] = T(value);
  }
  return out;
}

int Game::variable(int id) {
  const uint32_t array = system() + VARIABLES_AT;
  if (id < 1 || id > int(m.r32(array)))
    return 0;
  return int(m.r32(m.r32(array + 4) + 4 * (id - 1)));
}

void Game::on_variable(int id, int value) {
  if (id < 1 || id > int(MAX_ID))
    return;
  const uint32_t array = system() + VARIABLES_AT;
  if (id > int(m.r32(array))) {
    m.w32(array + 4, m.realloc(m.r32(array + 4), 4 * id));
    m.w32(array, id);
  }
  m.w32(m.r32(array + 4) + 4 * (id - 1), value);
}

void Game::on_switch(int id, bool value) {
  if (id < 1 || id > int(MAX_ID))
    return;
  const uint32_t array = system() + SWITCHES_AT;
  if (id > int(m.r32(array))) {
    m.w32(array + 4, m.realloc(m.r32(array + 4), id));
    m.w32(array, id);
  }
  m.w8(m.r32(array + 4) + id - 1, value);
}

void Game::on_clear() {
  const int variables = int(m.r32(system() + VARIABLES_AT));
  for (int i = 0; i < variables; ++i)
    on_variable(i + 1, 0);
  const int switches = int(m.r32(system() + SWITCHES_AT));
  for (int i = 0; i < switches; ++i)
    on_switch(i + 1, false);
}

// The live name and degree hold "\x01", "as in the database", until the actor
// is renamed; plugins read them through the SDK's getName().
void Game::on_hero(int id, const char* name) {
  if (id < 1 || id > MAX_ACTORS)
    return;
  const uint32_t entry = m.alloc(DB_ACTOR_SIZE), actor = m.alloc(ACTOR_SIZE);
  m.w32(actor, hero_methods_);
  m.w32(actor + ACTOR_ID_AT, id);
  new_string(entry + DB_ACTOR_NAME_AT, name);
  new_string(actor + ACTOR_NAME_AT, "\x01");
  new_string(actor + ACTOR_DEGREE_AT, "\x01");
  hooks_.give_action(actor);
  for (const auto& added : {std::make_pair(DB_ACTORS_GLOBAL, entry),
                            std::make_pair(ACTORS_GLOBAL, actor)}) {
    const uint32_t list = m.r32(object(added.first) + 8);
    m.w32(m.r32(list + 4) + 4 * (id - 1), added.second);
    m.w32(list + 8, std::max(id, int(m.r32(list + 8))));
  }
}

void Game::on_hero_name(int id, const char* name) {
  const uint32_t actor = item(object(ACTORS_GLOBAL), id);
  if (!actor)
    return;
  const uint32_t entry = item(object(DB_ACTORS_GLOBAL), id);
  const bool changed = string_at(entry + DB_ACTOR_NAME_AT) != name;
  new_string(actor + ACTOR_NAME_AT, changed ? name : "\x01");
}

std::string Game::actor_name(int id) {
  const uint32_t actor = item(object(ACTORS_GLOBAL), id);
  if (!actor)
    return "";
  const std::string name = string_at(actor + ACTOR_NAME_AT);
  if (name != "\x01")
    return name;
  return string_at(item(object(DB_ACTORS_GLOBAL), id) + DB_ACTOR_NAME_AT);
}

// Battler::conditions, a DArray<short, 1>, holds 1 for each condition held.
void Game::on_conditions(int id, const char* list) {
  const uint32_t actor = item(object(ACTORS_GLOBAL), id);
  if (!actor)
    return;
  const uint32_t array = actor + BATTLER_CONDITIONS_AT;
  const std::string none(2 * std::max(0, std::min(int(m.r32(array)), 1000)), 0);
  m.write(m.r32(array + 4), none.data(), none.size());
  int condition, used;
  while (sscanf(list, "%d%n", &condition, &used) == 1) {
    list += used;
    if (condition < 1 || condition > 1000)
      continue;
    if (condition > int(m.r32(array))) {
      m.w32(array + 4, m.realloc(m.r32(array + 4), 2 * condition));
      m.w32(array, condition);
    }
    m.w16(m.r32(array + 4) + 2 * (condition - 1), 1);
  }
}

std::vector<int> Game::hero_conditions(int id) {
  std::vector<int> held;
  const uint32_t actor = item(object(ACTORS_GLOBAL), id);
  if (!actor)
    return held;
  const uint32_t array = actor + BATTLER_CONDITIONS_AT;
  const int count = std::min(int(m.r32(array)), 1000);
  for (int i = 0; i < count; ++i)
    if (m.r16(m.r32(array + 4) + 2 * i))
      held.push_back(i + 1);
  return held;
}

void Game::on_hero_numbers(int id, const std::vector<int>& numbers) {
  const uint32_t actor = item(object(ACTORS_GLOBAL), id);
  if (!actor)
    return;
  for (int i = 0; i < HERO_FIELD_COUNT; ++i)
    m.write(actor + HERO_FIELDS[i].at, &numbers[i], HERO_FIELDS[i].width);
  totals_.set(id, numbers);
}

std::vector<int> Game::hero_numbers(int id) {
  std::vector<int> numbers;
  if (const uint32_t actor = item(object(ACTORS_GLOBAL), id))
    for (const HeroField& f : HERO_FIELDS)
      numbers.push_back(f.width == 4   ? int(m.r32(actor + f.at))
                        : f.width == 2 ? int(int16_t(m.r16(actor + f.at)))
                                       : int(m.r8(actor + f.at)));
  return numbers;
}

void Game::join_party(int id) {
  const uint32_t actor = item(object(ACTORS_GLOBAL), id);
  if (!actor)
    return;
  for (uint32_t& member : party_) {
    if (member)
      continue;
    member = actor;
    break;
  }
}

void Game::on_party(const char* list) {
  for (uint32_t& member : party_)
    member = 0;
  int id, used;
  while (sscanf(list, "%d%n", &id, &used) == 1) {
    join_party(id);
    list += used;
  }
}

// Writes only: the CPU does not tell of reads.
void Game::report_patches() {
  // After every callback, so the usual case must not copy the range.
  bool changed = false;
  for (size_t at = 0; at < code_.size(); at += 0x1000)
    if (m.take_written(CODE_BEGIN + at) &&
        !m.holds(CODE_BEGIN + at, code_.data() + at,
                 std::min<size_t>(0x1000, code_.size() - at)))
      changed = true;
  if (!changed)
    return;
  const std::string now = m.bytes(CODE_BEGIN, code_.size());
  for (size_t i = 0; i < now.size(); ++i) {
    if (now[i] == code_[i])
      continue;
    size_t last = i;
    for (size_t j = i + 1; j < now.size() && j <= last + 4; ++j)
      if (now[j] != code_[j])
        last = j;
    printf("patch: wrote code at %06X..%06X\n", uint32_t(CODE_BEGIN + i),
           uint32_t(CODE_BEGIN + last));
    i = last;
  }
  code_ = now;
  // A patch is never run, but must not stop a routine from being trapped.
  for (const auto& stub : stubs_) {
    m.w16(stub.first, 0xFFFF);
    code_.replace(stub.first - CODE_BEGIN, 2, 2, '\xFF');
  }
}

// Runs one plugin callback; false if it faulted and was abandoned.
bool Game::guarded(const char* name,
                   const std::function<void()>& call,
                   bool quiet) {
  if (!quiet)
    printf("call: %s\n", name);
  try {
    call();
    report_patches();
    return true;
  } catch (const GuestError& e) {
    printf("fault: %s\nabandoned: %s\n", e.what(), name);
    report_patches();
    return false;
  }
}

bool Game::load(const char* file) {
  Plugin p;
  p.name = file;
  p.name.erase(0, p.name.find_last_of("/\\") + 1);
  p.name.erase(std::min(p.name.rfind('.'), p.name.size()));
  try {
    p.module =
        m.load(file, [this](const std::string& dll, const std::string& symbol) {
          return runtime.resolve(dll, symbol);
        });
    const uint32_t version = p.module.find("linkVersion");
    if (!version || int(m.r32(version)) > LINK_VERSION)
      throw GuestError("not a DynRPG plugin with a supported link version");
    if (p.module.entry != p.module.base)
      m.call(p.module.entry, {p.module.base, 1, 0});  // DLL_PROCESS_ATTACH
  } catch (const GuestError& e) {
    fprintf(stderr, "dynrpg-emu: cannot load %s: %s\n", file, e.what());
    return false;
  }
  plugins_.push_back(p);
  return true;
}

void Game::start() {
  std::vector<Plugin> started;
  for (const Plugin& p : plugins_) {
    bool refused = false;
    if (const uint32_t at = callback(p, "onStartup"))
      guarded("onStartup",
              [&] { refused = !(m.call(at, {m.dup(p.name)}) & 0xFF); });
    if (!refused)
      started.push_back(p);
  }
  plugins_ = started;
  for (const Plugin& p : plugins_)
    if (const uint32_t at = callback(p, "onInitFinished"))
      guarded("onInitFinished", [&] { m.call(at, {}); });
}

void Game::on_new_game() {
  for (const Plugin& p : plugins_)
    if (const uint32_t at = callback(p, "onNewGame"))
      guarded("onNewGame", [&] { m.call(at, {}); });
}

void Game::on_save(int slot) {
  FILE* file = fopen(save_file(slot).c_str(), "wb");
  if (!file) {
    fprintf(stderr, "dynrpg-emu: cannot write %s\n", save_file(slot).c_str());
    return;
  }
  fputs("DYNSAVE1", file);
  for (const Plugin& p : plugins_) {
    kept_.clear();
    if (const uint32_t at = callback(p, "onSaveGame"))
      guarded("onSaveGame", [&] { m.call(at, {uint32_t(slot), keep_}); });
    write_block(file, p.name);
    write_block(file, kept_);
  }
  if (fclose(file))
    fprintf(stderr, "dynrpg-emu: cannot write %s\n", save_file(slot).c_str());
}

// Every plugin is told, with no data if the save carries none for it.
void Game::on_load(int slot) {
  const SavedData saved = read_save(slot);
  for (const Plugin& p : plugins_) {
    std::string data;
    for (const auto& entry : saved)
      if (entry.first == p.name)
        data = entry.second;
    if (const uint32_t at = callback(p, "onLoadGame"))
      guarded("onLoadGame", [&] {
        const uint32_t copy = m.dup(data);
        m.call(at, {uint32_t(slot), copy, uint32_t(data.size())});
        m.free(copy);
      });
  }
}

bool Game::has(const char* name) {
  for (const Plugin& p : plugins_)
    if (callback(p, name) && !faulted_.count({p.name, name}))
      return true;
  return false;
}

bool Game::call_all(const char* name,
                    const std::vector<uint32_t>& arguments,
                    bool asking) {
  in_frame_ = true;
  bool go_on = true;
  for (const Plugin& p : plugins_) {
    const uint32_t at = callback(p, name);
    if (!at || !go_on || faulted_.count({p.name, name}))
      continue;
    uint32_t result = 1;
    if (!guarded(name, [&] { result = m.call(at, arguments); }, true))
      faulted_.insert({p.name, name});
    else if (asking && !(result & 0xFF))
      go_on = false;
  }
  in_frame_ = false;
  return go_on;
}

std::string Game::wants_requests() {
  std::string letters;
  if (has("onDoBattlerAction") || has("onBattlerActionDone"))
    letters += 'b';
  if (has("onEventCommand"))
    letters += 'c';
  if (has("onSetVariable") || has("onSetSwitch"))
    letters += 's';
  if (runtime.reads_keys())
    letters += 'k';
  return letters;
}

void Game::on_frame(int scene) {
  m.w8(system() + SYSTEM_SCENE_AT, scene);
  m.w32(system() + SYSTEM_FRAMES_AT, m.r32(system() + SYSTEM_FRAMES_AT) + 1);
  tell("onFrame", {uint32_t(scene)});
  tell("onDrawScreen", {});
}

// A callback returning false claims the command; later plugins do not see it.
bool Game::on_comment(const std::string& text, int event_id) {
  static Comment parsed;
  parse_comment(
      text.c_str(), parsed, [this](int id) { return variable(id); },
      [this](int id) { return actor_name(id); });
  bool handled = false;
  for (const Plugin& p : plugins_) {
    const uint32_t at = callback(p, "onComment");
    if (!at || handled)
      continue;
    guarded("onComment", [&] {
      m.write(parsed_, &parsed, sizeof(parsed));
      m.w32(next_line_, uint32_t(-1));
      const uint32_t raw = m.dup(text);
      handled = !(
          m.call(at, {raw, parsed_, script_line_, hooks_.script_data(event_id),
                      uint32_t(event_id), 1, 0, next_line_}) &
          0xFF);
      m.free(raw);
    });
  }
  return handled;
}

}  // namespace

// Exit status: 0 ran until stdin ended, 1 could not start. --serve-found is for
// files nobody named one by one: one that does not load is left out.
int main(int argc, char** argv) {
  setvbuf(stdout, nullptr, _IONBF, 0);
  const bool found = argc > 1 && !strcmp(argv[1], "--serve-found");
  if (argc < 3 || (!found && strcmp(argv[1], "--serve"))) {
    fputs("usage: dynrpg-emu --serve <plugin.dll>...\n", stderr);
    return 1;
  }
#ifdef SIGPIPE
  // The engine may be gone when onExit is called.
  signal(SIGPIPE, SIG_IGN);
#endif
  try {
    Game game;
    for (int i = 2; i < argc; ++i)
      if (!game.load(argv[i]) && !found)
        return 1;
    game.start();
    answer_requests(game);
  } catch (const std::exception& e) {
    fprintf(stderr, "dynrpg-emu: %s\n", e.what());
    return 1;
  }
  return 0;
}
