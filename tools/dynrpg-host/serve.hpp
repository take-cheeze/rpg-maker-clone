// `--serve`: keeps the plugins loaded and answers the engine's requests
// (protocol.hpp) on stdin/stdout. Included by host.cpp, inside its namespace.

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

std::string plugin_data;

void __cdecl keep_plugin_data(char* data, int length) {
  plugin_data.assign(data, length > 0 ? length : 0);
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
  const SavedData saved = read_save(slot);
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

std::vector<int> actor_conditions(int id) {
  std::vector<int> held;
  if (BYTE* actor = actor_record(ACTORS_GLOBAL, id)) {
    const Conditions& conditions = conditions_of(actor);
    for (int i = 0; i < conditions.size; ++i)
      if (conditions.items[i])
        held.push_back(i + 1);
  }
  return held;
}

void set_actor_numbers(int id, const std::vector<int>& numbers) {
  BYTE* actor = actor_record(ACTORS_GLOBAL, id);
  if (!actor)
    return;
  for (int i = 0; i < HERO_FIELD_COUNT; ++i)
    memcpy(actor + HERO_FIELDS[i].at, &numbers[i], HERO_FIELDS[i].width);
  totals.set(id, numbers);
}

std::vector<int> actor_numbers(int id) {
  std::vector<int> numbers;
  if (const BYTE* actor = actor_record(ACTORS_GLOBAL, id))
    for (const HeroField& f : HERO_FIELDS) {
      const BYTE* at = actor + f.at;
      numbers.push_back(f.width == 4   ? *reinterpret_cast<const int*>(at)
                        : f.width == 2 ? *reinterpret_cast<const short*>(at)
                                       : *at);
    }
  return numbers;
}

void run_frame(int scene) {
  field<BYTE>(SYSTEM_SCENE_AT) = scene;
  ++field<int>(SYSTEM_FRAMES_AT);
  callbacks.tell("onFrame", {uint32_t(scene)});
  callbacks.tell("onDrawScreen", {});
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
  static BYTE script_line[LINE_SIZE];
  void* script_data = reinterpret_cast<void*>(battlers.script_data(event_id));
  parse_comment(text.c_str(), parsed, variable, actor_name);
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

// What answer_requests() drives.
struct Requests {
  const std::vector<Loaded>& plugins;
  std::vector<int> variables() const {
    std::vector<int> values(field<int>(VARIABLES_AT));
    for (size_t i = 0; i < values.size(); ++i)
      values[i] = variable(i + 1);
    return values;
  }
  std::vector<bool> switches() const {
    std::vector<bool> values(field<int>(SWITCHES_AT));
    for (size_t i = 0; i < values.size(); ++i)
      values[i] = field<bool*>(SWITCHES_AT + 4)[i];
    return values;
  }
  void on_variable(int id, int value) { set_variable(id, value); }
  void on_switch(int id, bool value) { set_switch(id, value); }
  void on_clear() { clear_state(); }
  void on_hero(int id, const char* name) { define_actor(id, name); }
  void on_hero_name(int id, const char* name) { set_actor_name(id, name); }
  void on_conditions(int id, const char* list) {
    set_actor_conditions(id, list);
  }
  void on_hero_numbers(int id, const std::vector<int>& numbers) {
    set_actor_numbers(id, numbers);
  }
  std::vector<int> hero_numbers(int id) const { return actor_numbers(id); }
  std::vector<int> hero_conditions(int id) const {
    return actor_conditions(id);
  }
  void on_party(const char* list) { set_party(list); }
  void on_frame(int scene) { run_frame(scene); }
  void on_title() { callbacks.tell("onInitTitleScreen", {}); }
  void on_exit() { callbacks.tell("onExit", {}); }
  void on_system_graphic(int which, const char* name) {
    drawing.system_graphic(which, name);
  }
  // The plugins ask Windows for the keys themselves.
  void on_keys(const std::vector<int>&) {}
  bool ask(const char* name, const std::vector<uint32_t>& arguments) {
    return callbacks.ask(name, arguments);
  }
  Hooks<Local, Callbacks>& hooks() const { return battlers; }
  uint32_t battler(char side, int id) const {
    return side == 'm'
               ? battlers.monster(id)
               : reinterpret_cast<DWORD>(actor_record(ACTORS_GLOBAL, id));
  }
  void on_screen(const char* hex) { drawing.show(hex); }
  void on_screen_rows(const char* rows) { drawing.show_rows(rows); }
  bool wants_screen() const { return drawing.used(); }
  std::vector<std::string> drawn() { return drawing.drawn(); }
  bool wants_frames() const {
    return callbacks.has("onFrame") || callbacks.has("onDrawScreen");
  }
  std::string wants_requests() const {
    std::string letters;
    if (callbacks.has("onDoBattlerAction") ||
        callbacks.has("onBattlerActionDone"))
      letters += 'b';
    if (callbacks.has("onEventCommand"))
      letters += 'c';
    if (callbacks.has("onSetVariable") || callbacks.has("onSetSwitch"))
      letters += 's';
    return letters;
  }
  void on_new_game() { new_game(plugins); }
  void on_save(int slot) { save_game(plugins, slot); }
  void on_load(int slot) { load_game(plugins, slot); }
  bool on_comment(const std::string& text, int event_id) {
    return run_comment(plugins, text, event_id);
  }
};

int serve(int count, char** files) {
  std::vector<Loaded>& plugins = callbacks.plugins;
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

  Requests requests{plugins};
  answer_requests(requests);
  return 0;
}
