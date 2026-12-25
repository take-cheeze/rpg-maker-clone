// The battlers and event script lines DynRPG's callbacks get, shared by
// dynrpg-host and dynrpg-emu. `Memory` is the plugin's (see drawing.hpp).
// `Plugins` calls a callback in every plugin that has it: `ask` until one
// returns false, which it then returns.
#pragma once
#include <cstdint>
#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "layout.hpp"

// RPG::Action, less its switches: kind, basic action, skill, monster, item,
// RPG::Target and the target's zero-based place in its party.
using ActionNumbers = std::vector<int>;
const int ACTION_NUMBER_COUNT = 7;

// A monster as the engine has it: database id, HP, MP, whether it is in sight,
// turns taken, x and y, then max HP, max MP, attack, defense, intelligence and
// agility, then its conditions.
const int MONSTER_NUMBER_COUNT = 13, MONSTER_TOTALS = 7;

struct EventLine {
  int event, page, line, depth, code;
  std::vector<int> parameters;
  std::string text;
};

template <class Memory, class Plugins>
class Hooks {
 public:
  Hooks(Memory& memory, Plugins& plugins) : m(memory), plugins_(plugins) {}

  // Battler::action, which every battler has.
  void give_action(uint32_t battler) {
    if (!get<uint32_t>(battler + BATTLER_ACTION_AT))
      put(battler + BATTLER_ACTION_AT, m.alloc(ACTION_SIZE));
  }

  // The monster in `slot` (from 1); too few numbers for none.
  void on_monster(int slot, const std::vector<int>& numbers) {
    if (slot < 1 || slot > MAX_MONSTERS)
      return;
    const uint32_t place = items() + 4 * (slot - 1);
    if (int(numbers.size()) < MONSTER_NUMBER_COUNT) {
      put<uint32_t>(place, 0);
      return;
    }
    uint32_t& monster = monsters_[slot];
    if (!monster) {
      monster = m.alloc(MONSTER_SIZE);
      put(monster, MONSTER_METHODS);
      put(monster + BATTLER_ID_AT, slot);
      give_action(monster);
    }
    put(place, monster);
    put(monster + MONSTER_DATABASE_ID_AT, numbers[0]);
    put(monster + BATTLER_HP_AT, numbers[1]);
    put(monster + BATTLER_MP_AT, numbers[2]);
    put<uint8_t>(monster + BATTLER_IN_SIGHT_AT, numbers[3]);
    put(monster + BATTLER_TURNS_AT, numbers[4]);
    put(monster + BATTLER_X_AT, numbers[5]);
    put(monster + BATTLER_Y_AT, numbers[6]);
    const std::vector<int> held(numbers.begin() + MONSTER_NUMBER_COUNT,
                                numbers.end());
    set_conditions(monster, held);
    numbers_[slot] = numbers;
  }

  // The monsters in the battle whose HP, MP or conditions a plugin changed, as
  // "slot hp mp condition..." lines.
  std::vector<std::string> changed_monsters() {
    std::vector<std::string> lines;
    for (const auto& entry : monsters_) {
      const int slot = entry.first;
      const uint32_t monster = entry.second;
      std::vector<int>& was = numbers_[slot];
      if (get<uint32_t>(items() + 4 * (slot - 1)) != monster)
        continue;
      std::vector<int> now(was.begin(), was.begin() + MONSTER_NUMBER_COUNT);
      now[1] = get<int>(monster + BATTLER_HP_AT);
      now[2] = get<int>(monster + BATTLER_MP_AT);
      const std::vector<int> held = conditions(monster);
      now.insert(now.end(), held.begin(), held.end());
      if (now == was)
        continue;
      was = now;
      std::string line = std::to_string(slot);
      for (size_t i = 1; i < now.size(); ++i)
        if (i < 3 || i >= size_t(MONSTER_NUMBER_COUNT))
          line += " " + std::to_string(now[i]);
      lines.push_back(line);
    }
    return lines;
  }

  uint32_t monster(int slot) const {
    const auto found = monsters_.find(slot);
    return found == monsters_.end() ? 0 : found->second;
  }

  // One of the six stats (hero_total) of the monster at `at`, with what the
  // plugins added; false if there is none.
  bool monster_total(uint32_t at, int which, uint32_t& result) {
    for (const auto& entry : monsters_) {
      if (entry.second != at)
        continue;
      int total = numbers_[entry.first][MONSTER_TOTALS + which];
      if (which >= 2)
        total += get<int>(at + BATTLER_DIFFERENCES_AT + 4 * (which - 2));
      result = total < 1 ? which != 1 : total;
      return true;
    }
    return false;
  }

  // onDoBattlerAction: the action as the plugins leave it.
  ActionNumbers on_action(uint32_t battler, const ActionNumbers& action) {
    give_action(battler);
    const uint32_t at = get<uint32_t>(battler + BATTLER_ACTION_AT);
    for (int i = 0; i < ACTION_NUMBER_COUNT; ++i)
      if (i < 2)
        put<uint8_t>(at + ACTION_FIELDS[i], action[i]);
      else
        put(at + ACTION_FIELDS[i], action[i]);
    plugins_.ask("onDoBattlerAction", {battler, 1});
    ActionNumbers now(ACTION_NUMBER_COUNT);
    for (int i = 0; i < ACTION_NUMBER_COUNT; ++i)
      now[i] = i < 2 ? get<uint8_t>(at + ACTION_FIELDS[i])
                     : get<int>(at + ACTION_FIELDS[i]);
    return now;
  }

  void on_action_done(uint32_t battler) {
    plugins_.ask("onBattlerActionDone", {battler, 1});
  }

  // onEventCommand. Returns false if a plugin wants the line skipped; `line`
  // gets the plugins' changes and `next` the line to go on with, or -1.
  bool on_event_line(EventLine& line, int& next) {
    if (!line_) {
      line_ = m.alloc(LINE_SIZE);
      next_ = m.alloc(4);
    }
    const uint32_t count = line.parameters.size(),
                   numbers = m.alloc(4 * count + 4),
                   text = m.alloc(9 + line.text.size());
    m.write(numbers, line.parameters.data(), 4 * count);
    // A Delphi string: its count of references and length stand before it.
    put(text, 1);
    put<int>(text + 4, line.text.size());
    m.write(text + 8, line.text.data(), line.text.size());
    put(line_ + LINE_COMMAND_AT, line.code);
    put(line_ + LINE_DEPTH_AT, line.depth);
    put(line_ + LINE_TEXT_AT, line.text.empty() ? 0 : text + 8);
    put(line_ + LINE_PARAMETERS_AT, count);
    put(line_ + LINE_PARAMETERS_AT + 4, numbers);
    put(next_, -1);
    const uint32_t script = script_data(line.event);
    put(script + SCRIPT_LINE_AT, line.line);
    const bool run = plugins_.ask(
        "onEventCommand", {line_, script, uint32_t(line.event),
                           uint32_t(line.page), uint32_t(line.line), next_});
    next = get<int>(next_);
    line.code = get<int>(line_ + LINE_COMMAND_AT);
    const uint32_t now = get<uint32_t>(line_ + LINE_TEXT_AT);
    line.text.clear();
    if (now) {
      line.text.resize(get<uint32_t>(now - 4) & 0xFFFF);
      if (!line.text.empty())
        m.read(now, &line.text[0], line.text.size());
    }
    const uint32_t size = get<uint32_t>(line_ + LINE_PARAMETERS_AT),
                   from = get<uint32_t>(line_ + LINE_PARAMETERS_AT + 4);
    line.parameters.assign(size < 10000 ? size : 0, 0);
    if (from && !line.parameters.empty())
      m.read(from, line.parameters.data(), 4 * line.parameters.size());
    // What a plugin put in their place is freed too, unless it kept it.
    if (now == text + 8 || !now)
      m.free(text);
    if (from == numbers)
      m.free(numbers);
    return run;
  }

  // RPG::EventScriptData of an event; a plugin tells the events apart by it.
  uint32_t script_data(int event) {
    uint32_t& at = scripts_[event];
    if (!at)
      at = m.alloc(SCRIPT_DATA_SIZE);
    return at;
  }

 private:
  static constexpr uint32_t ACTION_FIELDS[ACTION_NUMBER_COUNT] = {
      0x4, 0x5, 0x8, 0xC, 0x10, 0x20, 0x24};

  template <class T>
  T get(uint32_t at) {
    T value;
    m.read(at, &value, sizeof(value));
    return value;
  }
  template <class T>
  void put(uint32_t at, T value) {
    m.write(at, &value, sizeof(value));
  }

  // RPG::monsters' pointers.
  uint32_t items() {
    const uint32_t catalog = get<uint32_t>(get<uint32_t>(MONSTERS_GLOBAL));
    return get<uint32_t>(get<uint32_t>(catalog + 8) + 4);
  }

  // Battler::conditions, a DArray<short, 1>, of a monster: room for all.
  static const int MOST_CONDITIONS = 1000;
  void set_conditions(uint32_t battler, const std::vector<int>& held) {
    const uint32_t array = battler + BATTLER_CONDITIONS_AT;
    if (!get<uint32_t>(array + 4)) {
      put(array + 4, m.alloc(2 * MOST_CONDITIONS));
      put(array, MOST_CONDITIONS);
    }
    std::vector<int16_t> all(MOST_CONDITIONS);
    for (int id : held)
      if (id >= 1 && id <= MOST_CONDITIONS)
        all[id - 1] = 1;
    m.write(get<uint32_t>(array + 4), all.data(), 2 * all.size());
  }

  std::vector<int> conditions(uint32_t battler) {
    const uint32_t array = battler + BATTLER_CONDITIONS_AT;
    const uint32_t size = get<uint32_t>(array);
    std::vector<int16_t> all(size < MOST_CONDITIONS ? size : MOST_CONDITIONS);
    if (!all.empty())
      m.read(get<uint32_t>(array + 4), all.data(), 2 * all.size());
    std::vector<int> held;
    for (size_t i = 0; i < all.size(); ++i)
      if (all[i])
        held.push_back(int(i) + 1);
    return held;
  }

  Memory& m;
  Plugins& plugins_;
  std::map<int, uint32_t> monsters_, scripts_;
  std::map<int, std::vector<int>> numbers_;
  uint32_t line_ = 0, next_ = 0;
};
