// RPG_RT 1.08 as DynRPG plugins see it, shared by dynrpg-host and dynrpg-emu.
#pragma once
#include <cstdint>

// RPG_RT 1.08 layout as the DynRPG SDK addresses it. Code (and its in-code
// constants) is left inaccessible so every use traps; the pointer globals are
// real memory.
const uint32_t CODE_BEGIN = 0x401000, CODE_END = 0x4CD000,
               GLOBALS_END = 0x4D0000;
const int LINK_VERSION = 3;

// RPG::System's `DArray<bool, 1> switches` and `DArray<int, 1> variables`, each
// {int size; T *items}.
const uint32_t SYSTEM_GLOBAL = 0x4CDC7C, SWITCHES_AT = 0x1C,
               VARIABLES_AT = 0x24;

// The database and party. Offsets are the SDK's offsetof values.
const uint32_t DB_SYSTEM_GLOBAL = 0x4CDC0C, DB_ACTORS_GLOBAL = 0x4CDD54,
               ACTORS_GLOBAL = 0x4CDDC8;
const uint32_t SYSTEM_SOUNDS_AT = 0x80, DB_SOUNDS_AT = 0x50;
const uint32_t DB_ACTOR_SIZE = 1340, DB_ACTOR_NAME_AT = 0x8;
const uint32_t ACTOR_SIZE = 336, ACTOR_ID_AT = 0x4, ACTOR_NAME_AT = 0xD8;
const char* const SOUND_NAMES[] = {
    "cursor",       "decision", "cancel",       "buzzer",
    "battle_start", "flee",     "enemy_attack", "enemy_damage",
    "hero_damage",  "evasion",  "enemy_death",  "item"};
const int SOUND_COUNT = 12, MAX_ACTORS = 5000, MAX_PARTY = 4;

// Music objects are pointer arrays in this order, ahead of the sounds.
const uint32_t SYSTEM_MUSIC_AT = 0x60, DB_MUSIC_AT = 0x30;
const char* const MUSIC_NAMES[] = {"title", "battle", "victory", "inn",
                                   "skiff", "ship",   "airship", "gameover"};
const int MUSIC_COUNT = 8;

const uint32_t HERO_GLOBAL = 0x4CDE54, HERO_MAP_AT = 0x10, HERO_SPEED_AT = 0x38,
               HERO_CHARSET_AT = 0x6C;
// DArray<short, 1>, at the same offset in actors and monsters (Battler).
const uint32_t BATTLER_CONDITIONS_AT = 0x34, BATTLER_ID_AT = 0x4;
const uint32_t ACTOR_DEGREE_AT = 0xDC, ACTOR_FLAGS_AT = 0x126;
const uint32_t MONSTERS_GLOBAL = 0x4CDE64, MONSTER_SIZE = 232,
               MONSTER_DATABASE_ID_AT = 0xD8;
const int MAX_MONSTERS = 8;

// An array of Delphi strings, read as global -> A -> B, B[id].
const uint32_t VOCABULARY_GLOBAL = 0x4CDCB4;
// Catalogs whose records the host fills: name, then for some a second field.
// Those beyond the SDK headers come from the released plugins' code.
struct Kind {
  const char* name;
  uint32_t global;
  uint32_t extra_at;  // 0: none
  bool extra_number;
};
const uint32_t RECORD_SIZE = 256, RECORD_NAME_AT = 0x8;
const Kind KINDS[] = {
    {"item", 0x4CDB14, 0xC, false},    {"skill", 0x4CDBC4, 0xC, false},
    {"condition", 0x4CDE84, 0, false}, {"attribute", 0x4CDE44, 0, false},
    {"terrain", 0x4CDD80, 0, false},   {"monster", 0x4CDE0C, 0x38, true},
};

// The SDK's RPG::EventScriptLine and the lists behind RPG::EventScriptData.
const uint32_t LINE_SIZE = 24, LINE_COMMAND_AT = 0x4, LINE_TEXT_AT = 0xC,
               SCRIPT_LINES_AT = 0x14;
const int SHOW_MESSAGE = 10110, ADD_MESSAGE_LINE = 20110, MESSAGE_LINES = 4;

// `pop`: bytes of stack arguments the Delphi callee removes; a stub that gets
// this wrong corrupts the caller.
struct Stub {
  uint32_t address;
  int pop;
  const char* name;
};
const Stub STUBS[] = {
    {0x4027AC, 0, "DArray reallocate"},
    {0x4044EC, 0, "LStrClr"},
    {0x404540, 0, "LStrAsg"},
    {0x4045DC, 0, "LStrFromPCharLen"},
    {0x4228CC, 0, "TFont::SetName"},
    {0x4280F8, 0, ""},
    {0x428140, 0, ""},
    {0x45CDF4, 0, "ExecuteBattlerAction (DynRPG)"},
    {0x466D3C, 0, "TAuroraSheet_Constructor"},
    {0x466DB4, 0, "TAuroraSheet_Destructor"},
    {0x466DEC, 0, "CreateImage"},
    {0x466E70, 0, "FreeImage"},
    {0x467384, 0, "FlushPalette"},
    {0x467ABC, 0, ""},
    {0x4680CC, 0, "GetBoardBitmapWidth"},
    {0x4680D8, 0, "GetBoardBitmapHeight"},
    {0x4683AC, 0, "GetCanvas"},
    {0x4683B8, 0, "GetAuroraBoardPixelLineAddress"},
    {0x4684C0, 8, ""},
    {0x4688B0, 4, ""},
    {0x471FBC, 0, "CallHarmonyStopSound"},
    {0x475740, 0, "GetFromList"},
    {0x47A0D0, 0, ""},
    {0x4892AC, 12, "DrawText"},
    {0x48B408, 0, "CallHarmonyPlayMusic"},
    {0x48B4E0, 0, "CallHarmonyFadeOutMusic"},
    {0x48B538, 0, "CallHarmonyPlaySound"},
    {0x48CD40, 0, ""},
    {0x497244, 0, ""},
    {0x4974F4, 0, ""},
    {0x499800, 0, ""},
    {0x49A04C, 0, "ExecuteBattlerAction"},
    {0x4A6014, 0, "GetPartyMember"},
    {0x4AB8B4, 0, ""},
    {0x4BF550, 0, ""},
    {0x4BF5E4, 0, "ShowDamage"},
    {0x4BFB28, 0, "GetATK"},
    {0x4BFBF4, 0, "GetDEF"},
    {0x4BFCC0, 0, "GetINT"},
    {0x4BFD5C, 0, "GetAGI"},
    {0x4C1964, 48, ""},
    {0x4C1AD8, 40, ""},
    {0x4C1C20, 0, ""},
    {0x4C1E6C, 0, ""},
    {0x4C43EC, 12, ""},
    {0x4C445C, 0, ""},
    {0x4C46E8, 0, ""},
    {0x4C47C4, 0, ""},
};

const uint32_t OBJECT_GLOBALS[] = {
    0x4CDAEC, 0x4CDB14, 0x4CDB24, 0x4CDB74, 0x4CDB94, 0x4CDBC4,
    0x4CDBF4, 0x4CDC0C, 0x4CDC1C, 0x4CDC60, 0x4CDC7C, 0x4CDD14,
    0x4CDD38, 0x4CDD4C, 0x4CDD54, 0x4CDD60, 0x4CDD74, 0x4CDDC8,
    0x4CDE4C, 0x4CDE54, 0x4CDE64, 0x4CDE84, 0x4CDF3C, 0x4CDFCC,
    0x4CE008, 0x4CE048, 0x4CDCB4, 0x4CDD80, 0x4CDE0C, 0x4CDE44,
};
// isBattleTest, isTestPlay, showTitle: one level of indirection fewer, and they
// must read false.
const uint32_t BOOL_GLOBALS[] = {0x4CDCB8, 0x4CDD50, 0x4CDF90};
