// `--serve`: keeps the plugins loaded and answers the engine's requests
// (Game::DynRPG::Bridge) on stdin/stdout. Included by host.cpp, inside its
// namespace.
//
// Request lines, ended by ".": `R` (zero all variables and switches), `V id
// value`, `S id 0|1`, `D id name` (a database hero), `A id name` (its current
// name), `K id condition...` (its conditions), `P id...` (the party in order),
// `N` (new game), `W slot` (the game was saved), `O slot` (a save was loaded),
// `C eventId text` (a comment, with `%`, CR and LF as `%XX`). Names and text
// are in the game's code page. Reply lines start with '\x01' so plugin output
// cannot be mistaken for them: `V`, `S` for what the plugins changed, `H 1` if
// one handled the comment, then a lone ".".

std::vector<int> snapshot_variables() {
  std::vector<int> values(field<int>(VARIABLES_AT));
  for (size_t i = 0; i < values.size(); ++i)
    values[i] = variable(i + 1);
  return values;
}

std::vector<bool> snapshot_switches() {
  std::vector<bool> values(field<int>(SWITCHES_AT));
  for (size_t i = 0; i < values.size(); ++i)
    values[i] = field<bool*>(SWITCHES_AT + 4)[i];
  return values;
}

struct Loaded {
  HMODULE module;
  std::string name;
};

bool read_line(std::string& line) {
  line.clear();
  int c;
  while ((c = getchar()) != EOF && c != '\n')
    if (c != '\r')
      line.push_back(c);
  return c != EOF;
}

// Undoes the engine's `%XX`. The text is in the game's code page, so no byte
// but '%' is special.
std::string unescape(const char* p) {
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

void clear_state() {
  for (int i = 0; i < field<int>(VARIABLES_AT); ++i)
    set_variable(i + 1, 0);
  for (int i = 0; i < field<int>(SWITCHES_AT); ++i)
    set_switch(i + 1, false);
}

void new_game(const std::vector<Loaded>& plugins) {
  for (const Loaded& p : plugins)
    if (auto call =
            reinterpret_cast<void (*)()>(GetProcAddress(p.module, "onNewGame")))
      guarded("onNewGame", [&] { call(); });
}

// DynRPG's side file of plugin data beside each save: "DYNSAVE1", then every
// plugin's name and data, each behind its 32-bit length.
std::string save_file(int slot) {
  char name[32];
  snprintf(name, sizeof(name), "Save%02d.dyn", slot);
  return name;
}

std::string plugin_data;

void __cdecl keep_plugin_data(char* data, int length) {
  plugin_data.assign(data, length > 0 ? length : 0);
}

void write_block(FILE* file, const std::string& block) {
  const int length = block.size();
  fwrite(&length, sizeof(length), 1, file);
  fwrite(block.data(), 1, block.size(), file);
}

bool read_block(FILE* file, std::string& block) {
  int length = 0;
  if (fread(&length, sizeof(length), 1, file) != 1 || length < 0 ||
      length > (1 << 24))
    return false;
  block.resize(length);
  return !length || fread(&block[0], 1, length, file) == size_t(length);
}

void save_game(const std::vector<Loaded>& plugins, int slot) {
  FILE* file = fopen(save_file(slot).c_str(), "wb");
  if (!file) {
    fprintf(stderr, "dynrpg-host: cannot write %s\n", save_file(slot).c_str());
    return;
  }
  fputs("DYNSAVE1", file);
  for (const Loaded& p : plugins) {
    plugin_data.clear();
    auto call = reinterpret_cast<void (*)(int, void(__cdecl*)(char*, int))>(
        GetProcAddress(p.module, "onSaveGame"));
    if (call)
      guarded("onSaveGame", [&] { call(slot, keep_plugin_data); });
    write_block(file, p.name);
    write_block(file, plugin_data);
  }
  if (fclose(file))
    fprintf(stderr, "dynrpg-host: cannot write %s\n", save_file(slot).c_str());
}

// Every plugin is told, with no data if the save carries none for it.
void load_game(const std::vector<Loaded>& plugins, int slot) {
  std::vector<std::pair<std::string, std::string>> saved;
  if (FILE* file = fopen(save_file(slot).c_str(), "rb")) {
    char magic[8];
    std::string name, data;
    if (fread(magic, 1, 8, file) == 8 && !memcmp(magic, "DYNSAVE1", 8))
      while (read_block(file, name) && read_block(file, data))
        saved.emplace_back(name, data);
    fclose(file);
  }
  for (const Loaded& p : plugins) {
    std::string data;
    for (const auto& entry : saved)
      if (entry.first == p.name)
        data = entry.second;
    auto call = reinterpret_cast<void (*)(int, char*, int)>(
        GetProcAddress(p.module, "onLoadGame"));
    if (call)
      guarded("onLoadGame", [&] { call(slot, &data[0], int(data.size())); });
  }
}

// RPG_RT hands a plugin the lines of a comment joined by CR LF.
std::string crlf(const std::string& text) {
  std::string out;
  for (char c : text) {
    if (c == '\n')
      out.push_back('\r');
    out.push_back(c);
  }
  return out;
}

void set_actor_conditions(int id, const char* list) {
  BYTE* actor = actor_record(ACTORS_GLOBAL, id);
  if (!actor)
    return;
  Conditions& held = conditions_of(actor);
  for (int i = 0; i < held.size; ++i)
    held.items[i] = 0;
  int condition, used;
  while (sscanf(list, "%d%n", &condition, &used) == 1) {
    set_condition("actor", id, condition);
    list += used;
  }
}

void set_party(const char* list) {
  for (void*& member : party)
    member = nullptr;
  int id, used;
  while (sscanf(list, "%d%n", &id, &used) == 1) {
    join_party(id);
    list += used;
  }
}

// A callback returning false claims the command; later plugins do not see it.
bool run_comment(const std::vector<Loaded>& plugins,
                 const std::string& text,
                 int event_id) {
  static Comment parsed;
  static BYTE script_line[24], script_data[BLOCK];
  parse_comment(text.c_str(), parsed);
  bool handled = false;
  for (const Loaded& p : plugins) {
    auto call =
        reinterpret_cast<OnComment>(GetProcAddress(p.module, "onComment"));
    if (!call || handled)
      continue;
    int next = -1;
    guarded("onComment", [&] {
      handled = !call(text.c_str(), &parsed, script_line, script_data, event_id,
                      1, 0, &next);
    });
  }
  return handled;
}

int serve(int count, char** files) {
  std::vector<Loaded> plugins;
  for (int i = 0; i < count; ++i) {
    Loaded p;
    if (!load_plugin(files[i], p.module, p.name))
      return 1;
    bool refused = false;
    if (auto startup = reinterpret_cast<bool (*)(char*)>(
            GetProcAddress(p.module, "onStartup")))
      guarded("onStartup", [&] { refused = !startup(&p.name[0]); });
    if (!refused)
      plugins.push_back(p);
  }
  for (const Loaded& p : plugins)
    if (auto init = reinterpret_cast<void (*)()>(
            GetProcAddress(p.module, "onInitFinished")))
      guarded("onInitFinished", [&] { init(); });

  std::string line;
  std::vector<int> variables = snapshot_variables();
  std::vector<bool> switches = snapshot_switches();
  int handled = -1;
  bool dirty = false;  // whether `variables`/`switches` must be retaken
  while (read_line(line)) {
    int id, value, at = 0;
    if (line == ".") {
      const std::vector<int> now = snapshot_variables();
      for (size_t i = 0; i < now.size(); ++i)
        if (now[i] != (i < variables.size() ? variables[i] : 0))
          printf("\n\x01V %u %d\n", unsigned(i + 1), now[i]);
      const std::vector<bool> on = snapshot_switches();
      for (size_t i = 0; i < on.size(); ++i)
        if (on[i] != (i < switches.size() && switches[i]))
          printf("\n\x01S %u %d\n", unsigned(i + 1), int(on[i]));
      if (handled >= 0)
        printf("\n\x01H %d\n", handled);
      printf("\n\x01.\n");
      variables = now;
      switches = on;
      handled = -1;
      continue;
    }
    if (sscanf(line.c_str(), "V %d %d", &id, &value) == 2) {
      set_variable(id, value);
      dirty = true;
    } else if (sscanf(line.c_str(), "S %d %d", &id, &value) == 2) {
      set_switch(id, value != 0);
      dirty = true;
    } else if (line == "R") {
      clear_state();
      dirty = true;
    } else if (sscanf(line.c_str(), "D %d %n", &id, &at) == 1 && at) {
      define_actor(id, line.c_str() + at);
    } else if (sscanf(line.c_str(), "A %d %n", &id, &at) == 1 && at) {
      set_actor_name(id, line.c_str() + at);
    } else if (sscanf(line.c_str(), "K %d%n", &id, &at) == 1) {
      set_actor_conditions(id, line.c_str() + at);
    } else if (line[0] == 'P') {
      set_party(line.c_str() + 1);
    } else if (line == "N" || sscanf(line.c_str(), "W %d", &id) == 1 ||
               sscanf(line.c_str(), "O %d", &id) == 1 ||
               (sscanf(line.c_str(), "C %d %n", &id, &at) == 1 && at)) {
      // What the engine sent is its own state, not a change to report back.
      if (dirty) {
        variables = snapshot_variables();
        switches = snapshot_switches();
        dirty = false;
      }
      if (line == "N")
        new_game(plugins);
      else if (line[0] == 'W')
        save_game(plugins, id);
      else if (line[0] == 'O')
        load_game(plugins, id);
      else
        handled = run_comment(plugins, crlf(unescape(line.c_str() + at)), id);
    }
  }
  return 0;
}
