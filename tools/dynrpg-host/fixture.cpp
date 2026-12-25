// Test plugin for host.cpp, written without the DynRPG SDK: it touches RPG_RT
// the way an SDK plugin does.
#include <windows.h>

#include <cstdio>
#include <cstring>

// As in the SDK headers: a reference bound through two globals during static
// initialisation.
static void*& fake_system = (**reinterpret_cast<void***>(0x4CDC7C));
static bool& fake_test_play = (**reinterpret_cast<bool**>(0x4CDD50));

extern "C" {
__declspec(dllexport) int linkVersion = 3;

__declspec(dllexport) bool onStartup(char* name) {
  printf("fixture: onStartup %s system=%d testPlay=%d\n", name,
         fake_system != nullptr, fake_test_play);
  // Delphi register call with three stack arguments the callee pops; a wrong
  // pop count shows up as a changed ESP.
  unsigned before, after, a, d, c;
  asm volatile(
      "movl %%esp, %0; pushl $1; pushl $2; pushl $3; call *%%esi; movl %%esp, "
      "%1"
      : "=&D"(before), "=&b"(after), "=a"(a), "=d"(d), "=c"(c)
      : "S"(0x4892AC)
      : "cc", "memory");
  printf("fixture: stack balanced=%d result=%u\n", before == after, a);
  MessageBoxA(nullptr, "hello", "fixture", MB_OK);
  return true;
}

__declspec(dllexport) void onNewGame() {
  // Unprotect and patch RPG_RT's code, as SDK-era plugins do.
  DWORD old;
  VirtualProtect(reinterpret_cast<void*>(0x4A2328), 8, PAGE_EXECUTE_READWRITE,
                 &old);
  const unsigned patch[] = {0x90909090, 0x90C30048};
  memcpy(reinterpret_cast<void*>(0x4A2328), patch, sizeof(patch));
}

// The SDK's RPG::ParsedCommentData, and the DArray of RPG::System::variables.
struct Parameter {
  int type;
  double number;
  char text[200];
};
struct Comment {
  char command[200];
  int count;
  Parameter parameters[100];
};
struct Array {
  int size;
  int* items;
};

// `@hero ID`: asks RPG_RT for that hero and the first party member, then plays
// the database's cursor sound.
static void hero(int id) {
  void* catalog = **reinterpret_cast<void***>(0x4CDD54);
  char* entry = nullptr;
  char* member = nullptr;
  int d;
  asm volatile("call *%%esi"
               : "=a"(entry), "=d"(d)
               : "S"(0x475740), "a"(catalog), "d"(id)
               : "ecx", "cc", "memory");
  asm volatile("call *%%esi"
               : "=a"(member), "=d"(d)
               : "S"(0x4A6014), "a"(0), "d"(0)
               : "ecx", "cc", "memory");
  printf("fixture: hero %s party %d\n", *reinterpret_cast<char**>(entry + 8),
         *reinterpret_cast<int*>(member + 4));
  void* sound = (**reinterpret_cast<void****>(0x4CDC0C))[0x50 / 4];
  int a;
  asm volatile("call *%%esi"
               : "=a"(a), "=d"(d)
               : "S"(0x48B538), "a"(fake_system), "d"(sound)
               : "ecx", "cc", "memory");
}

static char* record(unsigned global, int id) {
  void* catalog = **reinterpret_cast<void***>(global);
  char* entry = nullptr;
  int d;
  asm volatile("call *%%esi"
               : "=a"(entry), "=d"(d)
               : "S"(0x475740), "a"(catalog), "d"(id)
               : "ecx", "cc", "memory");
  return entry;
}

// `@objects`: reads what the host's data options set up, then plays the
// database's battle music and rewrites the next script line.
static void objects(const char* next_line, const char* data) {
  const char* item = record(0x4CDB14, 2);
  printf("fixture: item %s|%s\n", *reinterpret_cast<char* const*>(item + 8),
         *reinterpret_cast<char* const*>(item + 12));
  // Battler::conditions, a DArray<short, 1>; monsters is indexed from 0.
  const char* actor = record(0x4CDDC8, 1);
  const char* monsters =
      static_cast<const char*>(**reinterpret_cast<void***>(0x4CDE64));
  const char* list = *reinterpret_cast<const char* const*>(monsters + 8);
  const char* monster = **reinterpret_cast<const char* const* const*>(list + 4);
  printf("fixture: condition actor %d monster %d\n",
         (*reinterpret_cast<short* const*>(actor + 0x38))[2],
         (*reinterpret_cast<short* const*>(monster + 0x38))[2]);
  const char* hero = **reinterpret_cast<char***>(0x4CDE54);
  printf("fixture: hero map %d term %s\n",
         *reinterpret_cast<const int*>(hero + 0x10),
         (**reinterpret_cast<char****>(0x4CDCB4))[1]);
  // The lines behind RPG::EventScriptData; index 2 is the message's second.
  const char* lines = *reinterpret_cast<const char* const*>(data + 0x14);
  const char* entries = *reinterpret_cast<const char* const*>(lines + 4);
  const char* second =
      (*reinterpret_cast<const char* const* const*>(entries + 4))[2];
  printf("fixture: line %d %s, %d %s\n",
         *reinterpret_cast<const int*>(next_line + 4),
         *reinterpret_cast<char* const*>(next_line + 12),
         *reinterpret_cast<const int*>(second + 4),
         *reinterpret_cast<char* const*>(second + 12));
  void* music = (**reinterpret_cast<void****>(0x4CDC0C))[0x34 / 4];
  int a, d, c;
  asm volatile("call *%%esi"
               : "=a"(a), "=d"(d), "=c"(c)
               : "S"(0x48B408), "a"(fake_system), "d"(music), "c"(0)
               : "cc", "memory");
}

// `@stats ID`: the SDK's getName(), getMaxHp() and getAttack(), then hurts the
// hero, adds to its attack, takes its shield and cures or inflicts condition 5.
static void stats(int id) {
  char* actor = record(0x4CDDC8, id);
  void** methods = *reinterpret_cast<void***>(actor);
  char* name = nullptr;
  int a, d, most, attack;
  asm volatile("call *%%esi"
               : "=a"(a), "=d"(d)
               : "S"(methods[9]), "a"(actor), "d"(&name)
               : "ecx", "cc", "memory");
  asm volatile("call *%%esi"
               : "=a"(most)
               : "S"(methods[10]), "a"(actor)
               : "edx", "ecx", "cc", "memory");
  int& hp = *reinterpret_cast<int*>(actor + 0x14);
  int& more_attack = *reinterpret_cast<int*>(actor + 0x104);
  short& shield = *reinterpret_cast<short*>(actor + 0x11E);
  printf("fixture: stats %s level %d hp %d/%d shield %d\n", name,
         *reinterpret_cast<int*>(actor + 0xF4), hp, most, shield);
  hp -= 10;
  more_attack += 7;
  shield = 0;
  short* conditions = *reinterpret_cast<short**>(actor + 0x38);
  conditions[4] = !conditions[4];
  asm volatile("call *%%esi"
               : "=a"(attack)
               : "S"(0x4BFB28), "a"(actor)
               : "edx", "ecx", "cc", "memory");
  printf("fixture: attack %d\n", attack);
}

// `@root N`: floating point, which an emulator can get wrong or skip.
static void root(double value) {
  double result;
  asm volatile("fsqrt" : "=t"(result) : "0"(value));
  printf("fixture: root %d\n", static_cast<int>(result * 1000));
}

// `@text`: writes "A" and a kana in color 13 with the System graphic's palette
// onto an image with the first color effect on red, and prints its pixels.
static void text() {
  char* system_graphic =
      *reinterpret_cast<char**>(static_cast<char*>(fake_system) + 0x18);
  char* image;
  int a, d, c;
  asm volatile("call *%%esi"
               : "=a"(image), "=d"(d)
               : "S"(0x466D3C), "a"(0), "d"(1)
               : "ecx", "cc", "memory");
  asm volatile("call *%%esi"
               : "=a"(a), "=d"(d), "=c"(c)
               : "S"(0x466DEC), "a"(image), "d"(20), "c"(14)
               : "cc", "memory");
  const char* skin = *reinterpret_cast<char**>(system_graphic + 4);
  memcpy(image + 8, skin + 8, 256 * 4);
  int* effect = *reinterpret_cast<int**>(image + 0x61C);
  effect[2] = 200;
  effect[5] = 0;
  asm volatile("call *%%esi"
               : "=a"(a), "=d"(d)
               : "S"(0x467384), "a"(image)
               : "ecx", "cc", "memory");
  char* string = nullptr;
  asm volatile("call *%%esi"
               : "=a"(a), "=d"(d), "=c"(c)
               : "S"(0x4045DC), "a"(&string), "d"("A\x82\xA0"), "c"(3)
               : "cc", "memory");
  asm volatile("pushl $1; pushl %7; pushl $13; call *%%esi"
               : "=a"(a), "=d"(d), "=c"(c)
               : "S"(0x4892AC), "a"(system_graphic), "d"(image), "c"(1),
                 "D"(string)
               : "cc", "memory");
  const unsigned char* pixels = *reinterpret_cast<unsigned char**>(image + 4);
  for (int y = 0; y < 14; ++y) {
    char row[21] = "";
    for (int x = 0; x < 20; ++x) {
      const int pixel = pixels[20 * y + x];
      row[x] = !pixel ? '.' : pixel == 22 ? 's' : pixel == 44 ? '#' : '?';
    }
    printf("fixture: %s\n", row);
  }
  const unsigned short* colors =
      reinterpret_cast<unsigned short*>(image + 0x408);
  printf("fixture: color %04X\n", colors[44]);
}

// `@len ID, "text"`: stores the length of a Delphi string made from the text.
__declspec(dllexport) bool onComment(const char* raw,
                                     const Comment* parsed,
                                     void* next_line,
                                     void* data,
                                     int,
                                     int,
                                     int,
                                     int*) {
  if (!strcmp(parsed->command, "text")) {
    text();
    return false;
  }
  if (!strcmp(parsed->command, "root")) {
    root(parsed->parameters[0].number);
    return false;
  }
  if (!strcmp(parsed->command, "hero")) {
    hero(static_cast<int>(parsed->parameters[0].number));
    return false;
  }
  if (!strcmp(parsed->command, "stats")) {
    stats(static_cast<int>(parsed->parameters[0].number));
    return false;
  }
  if (!strcmp(parsed->command, "objects")) {
    objects(static_cast<const char*>(next_line),
            static_cast<const char*>(data));
    return false;
  }
  if (!strcmp(parsed->command, "lines")) {
    int breaks = 0;
    for (const char* p = strstr(raw, "\r\n"); p; p = strstr(p + 1, "\r\n"))
      ++breaks;
    printf("fixture: %d CR LF\n", breaks);
    return false;
  }
  Array& variables =
      *reinterpret_cast<Array*>(static_cast<char*>(fake_system) + 0x24);
  const int id = static_cast<int>(parsed->parameters[0].number);
  const char* text = parsed->parameters[1].text;
  int a, d, c;
  if (id > variables.size) {
    asm volatile("call *%%esi"
                 : "=a"(a), "=d"(d)
                 : "S"(0x4027AC), "a"(&variables.items), "d"(id * 4)
                 : "ecx", "cc", "memory");
    variables.size = id;
  }
  char* str = nullptr;
  asm volatile("call *%%esi"
               : "=a"(a), "=d"(d), "=c"(c)
               : "S"(0x4045DC), "a"(&str), "d"(text),
                 "c"(static_cast<int>(strlen(text)))
               : "cc", "memory");
  variables.items[id - 1] = str ? reinterpret_cast<int*>(str)[-1] : -1;
  return false;
}

// On the menu's scene (1): loads test.bmp, draws it half visible at 2,1 and
// twice as wide at 10,3, then sets the pixel at 5,239 itself.
static void draw() {
  char* canvas = *reinterpret_cast<char**>(
      static_cast<char*>(**reinterpret_cast<void***>(0x4CDB24)) + 0x40);
  char* image;
  int a, d, c;
  asm volatile("call *%%esi"
               : "=a"(image), "=d"(d)
               : "S"(0x466D3C), "a"(0), "d"(1)
               : "ecx", "cc", "memory");
  char* file = nullptr;
  asm volatile("call *%%esi"
               : "=a"(a), "=d"(d), "=c"(c)
               : "S"(0x4045DC), "a"(&file), "d"("test.bmp"), "c"(8)
               : "cc", "memory");
  asm volatile("call *%%esi"
               : "=a"(a), "=d"(d), "=c"(c)
               : "S"(0x467ABC), "a"(image), "d"(file), "c"(1)
               : "cc", "memory");
  printf("fixture: image %dx%d\n", *reinterpret_cast<int*>(image + 0x608),
         *reinterpret_cast<int*>(image + 0x60C));
  *reinterpret_cast<int*>(image + 0x614) = 128;
  RECT from = {0, 0, 2, 2}, to = {10, 3, 14, 5};
  asm volatile("pushl %7; pushl %8; call *%%esi"
               : "=a"(a), "=d"(d), "=c"(c)
               : "S"(0x4684C0), "a"(canvas), "d"(2), "c"(1), "m"(image),
                 "D"(&from)
               : "cc", "memory");
  *reinterpret_cast<int*>(image + 0x614) = 255;
  asm volatile("pushl %7; call *%%esi"
               : "=a"(a), "=d"(d), "=c"(c)
               : "S"(0x4688B0), "a"(canvas), "d"(&to), "c"(image), "D"(&from)
               : "cc", "memory");
  char* top;
  asm volatile("call *%%esi"
               : "=a"(top), "=d"(d)
               : "S"(0x4683B8), "a"(canvas), "d"(0)
               : "ecx", "cc", "memory");
  const int step = *reinterpret_cast<int*>(canvas + 8);
  *reinterpret_cast<short*>(top + 239 * step + 5 * 2) = 0x1234;
  asm volatile("call *%%esi"
               : "=a"(a), "=d"(d)
               : "S"(0x466DB4), "a"(image), "d"(1)
               : "ecx", "cc", "memory");
}

// Counts frames in variable 1, if there is one; faults on the title screen (6).
__declspec(dllexport) void onFrame(int scene) {
  const char* system = static_cast<const char*>(fake_system);
  const Array& variables = *reinterpret_cast<const Array*>(system + 0x24);
  if (scene == 1)
    draw();
  if (scene == 6)
    printf("fixture: %d\n", *reinterpret_cast<int* volatile*>(4)[0]);
  if (variables.size && system[4] == scene)
    variables.items[0] = *reinterpret_cast<const int*>(system + 8);
}

__declspec(dllexport) void onSaveGame(int, void (*save)(char*, int)) {
  static char kept[] = "kept";
  save(kept, 4);
}

__declspec(dllexport) void onLoadGame(int id, char* data, int length) {
  printf("fixture: load %d '%.*s'\n", id, length, data);
}

__declspec(dllexport) void onInitFinished() {
  int* volatile missing = nullptr;
  printf("fixture: read %d\n", *missing);
}

// One battle's callbacks: a monster's action is made skill 7 on the second
// party member, and it loses 5 HP and gets condition 2 for it.
__declspec(dllexport) bool onDoBattlerAction(char* battler, bool first) {
  const bool monster = *reinterpret_cast<unsigned*>(battler) == 0x4BD35C;
  char* action = *reinterpret_cast<char**>(battler + 0x10);
  int attack, d;
  asm volatile("call *%%esi"
               : "=a"(attack), "=d"(d)
               : "S"(0x4BFB28), "a"(battler)
               : "ecx", "cc", "memory");
  printf(
      "fixture: %s %d acts first=%d kind %d skill %d target %d %d attack %d\n",
      monster ? "monster" : "hero", *reinterpret_cast<int*>(battler + 4), first,
      action[4], *reinterpret_cast<int*>(action + 8),
      *reinterpret_cast<int*>(action + 0x20),
      *reinterpret_cast<int*>(action + 0x24), attack);
  if (monster) {
    action[4] = 1;
    *reinterpret_cast<int*>(action + 8) = 7;
    *reinterpret_cast<int*>(action + 0x20) = 1;
    *reinterpret_cast<int*>(action + 0x24) = 1;
    *reinterpret_cast<int*>(battler + 0x14) -= 5;
    (*reinterpret_cast<short**>(battler + 0x38))[1] = 1;
  }
  return true;
}

__declspec(dllexport) bool onBattlerActionDone(char* battler, bool success) {
  printf("fixture: %d done=%d\n", *reinterpret_cast<int*>(battler + 4),
         success);
  return true;
}

// Command 11410 waits one more, 10310 is skipped, 10210 goes on at line 9 with
// another text.
__declspec(dllexport) bool onEventCommand(char* line,
                                          char* script,
                                          int event,
                                          int page,
                                          int number,
                                          int* next) {
  const int command = *reinterpret_cast<int*>(line + 4);
  int* parameters = *reinterpret_cast<int**>(line + 0x14);
  const char* text = *reinterpret_cast<char**>(line + 0xC);
  printf("fixture: event %d page %d line %d/%d depth %d command %d [%s]\n",
         event, page, number, *reinterpret_cast<int*>(script + 0x18),
         *reinterpret_cast<int*>(line + 8), command, text ? text : "");
  if (command == 11410)
    ++parameters[0];
  if (command == 10210) {
    int a, d, c;
    asm volatile("call *%%esi"
                 : "=a"(a), "=d"(d), "=c"(c)
                 : "S"(0x4045DC), "a"(line + 0xC), "d"("a%b"), "c"(3)
                 : "cc", "memory");
    *next = 9;
  }
  return command != 10310;
}

// Variable 40 may not become negative, and switch 41 turns 42 on.
__declspec(dllexport) bool onSetVariable(int id, int value) {
  return id != 40 || value >= 0;
}
__declspec(dllexport) bool onSetSwitch(int id, bool value) {
  Array& switches =
      *reinterpret_cast<Array*>(static_cast<char*>(fake_system) + 0x1C);
  if (id == 41 && switches.size >= 42)
    reinterpret_cast<bool*>(switches.items)[41] = value;
  return true;
}

__declspec(dllexport) void onInitTitleScreen() {
  printf("fixture: title\n");
}
__declspec(dllexport) void onDrawScreen() {
  static bool told = false;
  if (!told)
    printf("fixture: drawn\n");
  told = true;
}
__declspec(dllexport) void onExit() {
  printf("fixture: exit\n");
}
}
