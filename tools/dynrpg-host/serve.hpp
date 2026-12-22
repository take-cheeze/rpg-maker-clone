// `--serve`: keeps the plugins loaded and answers the engine's requests
// (Game::DynRPG::Bridge) on stdin/stdout. Included by host.cpp, inside its
// namespace.
//
// Request lines, ended by ".": `R` (zero all variables and switches), `V id
// value`, `S id 0|1`, `P` (empty the party), `D id name` then `A id name` (a
// party member's database name and current name), `N` (new game), `C eventId
// text` (a comment, with `%`, CR and LF as `%XX`). Names and text are in the
// game's code page. Reply lines start with '\x01' so plugin output cannot be
// mistaken for them: `V`, `S` for what the plugins changed, `H 1` if one handled
// the comment, then a lone ".".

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
  std::string database_name;  // from the `D` line ahead of an `A`
  bool dirty = false;         // whether `variables`/`switches` must be retaken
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
    } else if (line == "P") {
      for (void*& member : party)
        member = nullptr;
    } else if (sscanf(line.c_str(), "D %d %n", &id, &at) == 1 && at) {
      database_name = line.substr(at);
    } else if (sscanf(line.c_str(), "A %d %n", &id, &at) == 1 && at) {
      set_actor(id, database_name.c_str(), line.c_str() + at);
    } else if (line == "N" ||
               (sscanf(line.c_str(), "C %d %n", &id, &at) == 1 && at)) {
      // What the engine sent is its own state, not a change to report back.
      if (dirty) {
        variables = snapshot_variables();
        switches = snapshot_switches();
        dirty = false;
      }
      if (line == "N")
        new_game(plugins);
      else
        handled = run_comment(plugins, unescape(line.c_str() + at), id);
    }
  }
  return 0;
}
