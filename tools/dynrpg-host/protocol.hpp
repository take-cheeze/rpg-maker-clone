// The `--serve` protocol's text handling and the save file, shared by
// dynrpg-host and dynrpg-emu.
#pragma once
#include <cstdio>
#include <cstring>
#include <map>
#include <string>
#include <utility>
#include <vector>

#include "layout.hpp"

#ifdef PLUGIN_HOST_PAGE
bool read_line(std::string& line);  // tools/dynrpg-emu/page.cpp
#else
// In blocks: a screen makes a line of 300 KB, 60 times a second.
inline bool read_line(std::string& line) {
  static char buffer[65536];
  line.clear();
  while (fgets(buffer, sizeof(buffer), stdin)) {
    line += buffer;
    if (line.back() != '\n')
      continue;
    line.pop_back();
    while (!line.empty() && line.back() == '\r')
      line.pop_back();
    return true;
  }
  return false;
}
#endif

// Undoes the engine's `%XX`. The text is in the game's code page, so no byte
// but '%' is special.
inline std::string unescape(const char* p) {
  std::string out;
  for (; *p; ++p) {
    unsigned code;
    if (*p == '%' && sscanf(p + 1, "%2x", &code) == 1) {
      out.push_back(static_cast<char>(code));
      p += 2;
    } else {
      out.push_back(*p);
    }
  }
  return out;
}

// RPG_RT hands a plugin the lines of a comment joined by CR LF.
inline std::string crlf(const std::string& text) {
  std::string out;
  for (char c : text) {
    if (c == '\n')
      out.push_back('\r');
    out.push_back(c);
  }
  return out;
}

// DynRPG's side file of plugin data beside each save: "DYNSAVE1", then every
// plugin's name and data, each behind its 32-bit length.
inline std::string save_file(int slot) {
  char name[32];
  snprintf(name, sizeof(name), "Save%02d.dyn", slot);
  return name;
}

inline void write_block(FILE* file, const std::string& block) {
  const int length = block.size();
  fwrite(&length, sizeof(length), 1, file);
  fwrite(block.data(), 1, block.size(), file);
}

inline bool read_block(FILE* file, std::string& block) {
  int length = 0;
  if (fread(&length, sizeof(length), 1, file) != 1 || length < 0 ||
      length > (1 << 24))
    return false;
  block.resize(length);
  return !length || fread(&block[0], 1, length, file) == size_t(length);
}

using SavedData = std::vector<std::pair<std::string, std::string>>;

inline SavedData read_save(int slot) {
  SavedData saved;
  if (FILE* file = fopen(save_file(slot).c_str(), "rb")) {
    char magic[8];
    std::string name, data;
    if (fread(magic, 1, 8, file) == 8 && !memcmp(magic, "DYNSAVE1", 8))
      while (read_block(file, name) && read_block(file, data))
        saved.emplace_back(name, data);
    fclose(file);
  }
  return saved;
}

// The six stats as the engine worked them out, less the actor's differences, so
// that a difference a plugin changes shows at once.
class HeroTotals {
 public:
  // `values` is an `L` line's: the fields, then the totals.
  void set(int id, const std::vector<int>& values) {
    std::vector<int>& rest = rest_[id];
    rest.resize(HERO_TOTAL_COUNT);
    for (int i = 0; i < HERO_TOTAL_COUNT; ++i)
      rest[i] = values[HERO_FIELD_COUNT + i] - values[HERO_DIFF_FIELD + i];
  }
  int get(int id, int which, int difference) const {
    const auto hero = rest_.find(id);
    if (hero == rest_.end())
      return 0;
    const int least = which == 1 ? 0 : 1, most = which < 2 ? 9999 : 999,
              total = hero->second[which] + difference;
    return total < least ? least : total > most ? most : total;
  }

 private:
  std::map<int, std::vector<int>> rest_;
};

inline std::vector<int> read_numbers(const char* p) {
  std::vector<int> numbers;
  int number, used;
  while (sscanf(p, "%d%n", &number, &used) == 1) {
    numbers.push_back(number);
    p += used;
  }
  return numbers;
}

// Answers the engine's requests (Game::DynRPG::Bridge) until stdin ends.
//
// Request lines, ended by ".": `R` (zero all variables and switches), `V id
// value`, `S id 0|1`, `D id name` (a database hero), `A id name` (its current
// name), `K id condition...` (its conditions), `L id number...` (its numbers:
// HERO_FIELDS, then max HP, max MP, attack, defense, intelligence and agility
// in all), `P id...` (the party in order), `N` (new game), `W slot` (the game
// was saved), `O slot` (a save was loaded), `I hex` (the screen for the next
// frame, see Drawing::show), `T scene` (a frame), `C eventId
// text` (a comment, with `%`, CR and LF as `%XX`). Names and text are in the
// game's code page. Reply lines start with '\x01' so plugin output cannot be
// mistaken for them: `V`, `S`, `K` and `L id field value` for what the plugins
// changed, `H 1` if one handled the comment, `F` after `N` or `O` if one wants
// `T`, `G` if one uses the screen and wants `I`, `I y x hex` for the pixels
// drawn on it, then a lone ".".
template <class Game>
void answer_requests(Game& game) {
  std::string line;
  std::vector<int> variables = game.variables();
  std::vector<bool> switches = game.switches();
  std::map<int, std::vector<int>> heroes, conditions;  // as the engine has them
  int handled = -1;
  bool started = false, told_screen = false;
  bool dirty = false;  // whether `variables`/`switches` must be retaken
  while (read_line(line)) {
    int id, value, at = 0;
    if (line == ".") {
      const std::vector<int> now = game.variables();
      for (size_t i = 0; i < now.size(); ++i)
        if (now[i] != (i < variables.size() ? variables[i] : 0))
          printf("\n\x01V %u %d\n", unsigned(i + 1), now[i]);
      const std::vector<bool> on = game.switches();
      for (size_t i = 0; i < on.size(); ++i)
        if (on[i] != (i < switches.size() && switches[i]))
          printf("\n\x01S %u %d\n", unsigned(i + 1), int(on[i]));
      for (auto& hero : heroes) {
        const std::vector<int> has = game.hero_numbers(hero.first);
        for (size_t i = 0; i < has.size(); ++i)
          if (has[i] != hero.second[i])
            printf("\n\x01L %d %d %d\n", hero.first, int(i), has[i]);
        hero.second = has;
      }
      for (auto& hero : conditions) {
        const std::vector<int> has = game.hero_conditions(hero.first);
        if (has != hero.second) {
          printf("\n\x01K %d", hero.first);
          for (int condition : has)
            printf(" %d", condition);
          printf("\n");
        }
        hero.second = has;
      }
      if (started && game.wants_frames())
        printf(
            "\n\x01"
            "F\n");  // apart, or it is \x1F
      if (started)
        told_screen = false;
      started = false;
      if (!told_screen && game.wants_screen()) {
        told_screen = true;
        printf("\n\x01G\n");
      }
      // In one write: stdout is unbuffered, which is slow a piece at a time.
      std::string pixels;
      for (const std::string& run : game.drawn())
        pixels += "\n\x01I " + run + "\n";
      fwrite(pixels.data(), 1, pixels.size(), stdout);
      if (handled >= 0)
        printf("\n\x01H %d\n", handled);
      printf("\n\x01.\n");
      variables = now;
      switches = on;
      handled = -1;
      continue;
    }
    if (sscanf(line.c_str(), "V %d %d", &id, &value) == 2) {
      game.on_variable(id, value);
      dirty = true;
    } else if (sscanf(line.c_str(), "S %d %d", &id, &value) == 2) {
      game.on_switch(id, value != 0);
      dirty = true;
    } else if (line[0] == 'I' && line[1] == ' ') {
      game.on_screen(line.c_str() + 2);
    } else if (line == "R") {
      game.on_clear();
      dirty = true;
    } else if (sscanf(line.c_str(), "D %d %n", &id, &at) == 1 && at) {
      game.on_hero(id, line.c_str() + at);
    } else if (sscanf(line.c_str(), "A %d %n", &id, &at) == 1 && at) {
      game.on_hero_name(id, line.c_str() + at);
    } else if (sscanf(line.c_str(), "K %d%n", &id, &at) == 1) {
      game.on_conditions(id, line.c_str() + at);
      conditions[id] = game.hero_conditions(id);
    } else if (sscanf(line.c_str(), "L %d%n", &id, &at) == 1) {
      const std::vector<int> numbers = read_numbers(line.c_str() + at);
      if (numbers.size() == size_t(HERO_FIELD_COUNT + HERO_TOTAL_COUNT)) {
        game.on_hero_numbers(id, numbers);
        heroes[id] = game.hero_numbers(id);
      }
    } else if (line[0] == 'P') {
      game.on_party(line.c_str() + 1);
    } else if (line == "N" || sscanf(line.c_str(), "W %d", &id) == 1 ||
               sscanf(line.c_str(), "O %d", &id) == 1 ||
               sscanf(line.c_str(), "T %d", &id) == 1 ||
               (sscanf(line.c_str(), "C %d %n", &id, &at) == 1 && at)) {
      // What the engine sent is its own state, not a change to report back.
      if (dirty) {
        variables = game.variables();
        switches = game.switches();
        dirty = false;
      }
      started = started || line == "N" || line[0] == 'O';
      if (line == "N")
        game.on_new_game();
      else if (line[0] == 'W')
        game.on_save(id);
      else if (line[0] == 'O')
        game.on_load(id);
      else if (line[0] == 'T')
        game.on_frame(id);
      else
        handled = game.on_comment(crlf(unescape(line.c_str() + at)), id);
    }
  }
}
