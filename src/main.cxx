
#include <algorithm>
#include <cerrno>
#include <charconv>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iostream>
#include <memory>
#include <optional>
#include <regex>
#include <string>
#include <utility>
#include <vector>

// The terminal game menu forks a child per game (see run_game_menu).
#if (defined(__unix__) || defined(__APPLE__)) && !defined(__EMSCRIPTEN__) && \
    !defined(__ANDROID__)
#define RPG_GAME_MENU 1
#include <sys/wait.h>
#include <unistd.h>
#include <csignal>
#endif

#include <SDL2/SDL.h>
#include <mruby.h>
#include <mruby/array.h>
#include <mruby/error.h>
#include <mruby/object.h>
#include <mruby/string.h>
#include <mruby/variable.h>

#include <gflags/gflags.h>
#include <ng-log/logging.h>
#include <inicpp.hpp>

#include "app/games.h"
#include "default_font.hxx"
#include "error_dump.hxx"
#include "ffmpeg_video.hxx"
#include "gl_shader.hxx"
#include "iterm.hxx"
#include "log_bridge.hxx"
#include "log_console.hxx"
#include "profiler.hxx"
#include "rgss_gfx_own.hxx"
#include "sdl_display.hxx"
#include "sixel.hxx"
#include "terminal.hxx"
#ifdef __EMSCRIPTEN__
#include "wasm_video.hxx"
#endif
#include "window_title.hxx"

#ifdef __EMSCRIPTEN__
#include <emscripten.h>
#endif

#ifdef __ANDROID__
#include <android/log.h>
#include <pthread.h>
#include <unistd.h>
#endif

DEFINE_int64(timeout_ms, -1, "timeout to exit");
DEFINE_int64(width, 320, "width of the window");
DEFINE_int64(height, 240, "height of the window");
DEFINE_string(game_dir, "", "Game directory");
DEFINE_string(games_dir,
              "",
              "Folder the start-up game menu lists games from when no "
              "--game_dir is given (default: the current directory)");
DEFINE_bool(
    test_play,
    false,
    "Explicitly mark this run as a Test Play launch, the same way the RPG "
    "Maker editors' own Test Play button does (Game.ini's [Game] Test=1 for "
    "RPG2000/2003, XP and VX/VX Ace projects is read automatically and does "
    "not need this). The engine's own debugging and CI-automation tooling "
    "-- --profile, --term_console, --term_stats, the --error_dump_probe / "
    "--rgss_effect_probe / --rgss_audio_probe ctest probes, and the "
    "--rpg2k_*/--rgss_host_*/--mv_*/--mz_* headless-drive flags -- only take "
    "effect when the run is in test play; a released game launched without "
    "Test=1 or --test_play ignores all of them");
DEFINE_string(
    mv_screenshot,
    "",
    "For RPG Maker MV: write a PNG of the rendered frame to this path "
    "after boot, then keep running (used to capture output in CI)");
DEFINE_string(
    dante98_screenshot,
    "",
    "For RPG Tsukuru Dante98 / Dante98 II: write a PNG of the last frame to "
    "this path when the run ends (used to capture output in CI)");
DEFINE_string(
    dante98_keys,
    "",
    "For RPG Tsukuru Dante98 / Dante98 II: play these keys instead of the real "
    "ones, fast-forwarded, then quit. Space-separated steps, in the game's "
    "frames: `60` waits, `z` presses, `r*24` holds. Keys: u d l r, z confirm, "
    "x cancel (used to play a game through in CI)");
DEFINE_bool(
    no_render_wait,
    false,
    "Skip RGSS::Graphics.update's real-time frame-pacing sleep (the wait "
    "that throttles the run to wall-clock 60fps), so a headless test-play "
    "run advances frames back-to-back as fast as the CPU allows instead of "
    "at real-play speed. Game logic is timed off Graphics.frame_count, not "
    "the wall clock, so this only removes idle wall-clock wait -- it does "
    "not change what any frame does. Used by the MV/MZ/RPG2k/XP boot-check "
    "smokes, which only need the frames to happen, not to happen on time.");
DEFINE_int32(
    render_fps,
    60,
    "Cap how many of every 60 Graphics.update calls actually repaint the "
    "screen (e.g. 30, 15 or 10), to cut rendering CPU/GPU work and the "
    "memory bandwidth it costs on constrained devices. Game logic, "
    "Graphics.frame_count, animation timers and Wait all still run every "
    "call at the normal rate -- only the redraw itself is skipped on "
    "the frames a lower rate does not need, so the game plays and times "
    "identically at every setting, just visibly updating less often. "
    "Clamped to 1..60; 60 (the default) renders every frame");
DEFINE_bool(
    rpg2k_new_game,
    false,
    "For RPG Maker 2000/2003: once the title screen appears, auto-select New "
    "Game so the game advances into its first map without input, and log the "
    "scene it reaches as [RPG2k-MAP]. Used to smoke-test the LCF path in CI "
    "(the title screen alone never exercises the map renderer)");
DEFINE_bool(
    rpg2k_continue,
    false,
    "For RPG Maker 2000/2003: once the title screen appears, auto-select "
    "Continue so the game resumes from the save in the game directory without "
    "input, and log the map it reaches as [RPG2k-MAP]. Lets both this engine "
    "and a genuine RPG_RT.exe be brought to the same in-game map from the same "
    "Save<N>.lsd (see scripts/compare/nepheshel-save-wine.bash) instead of "
    "being driven there by counting key presses");
DEFINE_int32(
    rpg2k_preview_map,
    0,
    "For RPG Maker 2000/2003: once the title screen appears, auto-select New "
    "Game like --rpg2k_new_game, but start on this map id, centred on its "
    "middle tile, instead of the database's configured start position -- a "
    "quick way to inspect one map's rendering without a save file positioned "
    "there. Combine with --iterm (or --sixel) and --timeout_ms to dump the "
    "map to the terminal and exit. 0 disables the override (default; map ids "
    "start at 1)");
DEFINE_int32(
    rpg2k_battle_troop,
    0,
    "For RPG Maker 2000/2003: once the title screen appears, auto-select New "
    "Game like --rpg2k_new_game, then open a battle against this troop id from "
    "the database (a scripted Enemy Encounter with no encounter wiring in the "
    "project -- the 2003 test beds ship no encounters), logging the fight it "
    "reaches as [RPG2k-BATTLE]. Used to drive a real project into the battle "
    "scene headlessly so the 2003 battle path is exercised end to end; the "
    "fight then waits for input until the run times out. 0 disables it "
    "(default; troop ids start at 1)");
DEFINE_bool(
    rpg2k_battle_play,
    false,
    "For RPG Maker 2000/2003: once the fight --rpg2k_battle_troop opens is up, "
    "play it out -- tap confirm through the Battle/Auto Battle/Escape options "
    "window, the per-actor Attack command and the enemy-target cursor, relying "
    "on their default selections (Battle, Attack, the first living foe), until "
    "the enemy troop's HP falls and the battle hands back to the map -- and "
    "log "
    "the outcome as [RPG2k-BTLPLAY]. Reaching the battle scene "
    "(--rpg2k_battle_troop alone) is a much smaller claim than combat actually "
    "resolving; this covers what lies between. Requires "
    "--rpg2k_battle_troop=N to also be set (unlike --rpg2k_battle_troop, this "
    "does not imply a default troop -- there is no fight to play out without "
    "one). False disables it (default)");
DEFINE_int32(
    rpg2k_walk_test,
    0,
    "For RPG Maker 2000/2003: once the map is up, walk it for this many "
    "frames -- hold a direction, turn to the next one whenever the hero's "
    "tile stops changing, and tap confirm through any message or fight on "
    "the way -- then log the tiles stepped and the frames the camera moved "
    "in as [RPG2k-WALK]. Scrolls the map headlessly, the way a player does, "
    "for a profile or a frame comparison of the drawing. Combine with "
    "--rpg2k_new_game or --rpg2k_preview_map. 0 disables it (default)");
DEFINE_string(
    rpg2k_view_test,
    "",
    "For RPG Maker 2000/2003, with --rpg2k_battle_troop: before the fight, "
    "show "
    "this Picture and start rain, a tint, a long flash and shake and a shown "
    "timer (Scene::Map#view_test), so a frame comparison of the battle covers "
    "every overlay it hides");
DEFINE_bool(
    rpg2k_release_map_view,
    false,
    "For RPG Maker 2000/2003: drop the map's hidden layer drawings while a "
    "battle runs and recompose them after it (RELEASE_MAP_VIEW, which the Wio "
    "build always sets for the RAM its battle screen needs); for comparing "
    "frames with and without it");
DEFINE_bool(
    rpg2k_map_editor,
    false,
    "For RPG Maker 2000/2003: once the title screen appears, auto-select New "
    "Game like --rpg2k_new_game, then push the F9 debug menu's Map viewer "
    "straight into its Edit mode (the in-game Map Editor) on top of the map, "
    "skipping navigating there through F9 by hand. Combine with "
    "--rpg2k_preview_map to choose which map opens, and with --iterm/--sixel "
    "and --timeout_ms for a headless screenshot. False disables it (default)");
DEFINE_bool(
    rpg2k_chipset_editor,
    false,
    "For RPG Maker 2000/2003: once the title screen appears, auto-select New "
    "Game like --rpg2k_new_game, then push the F9 debug menu's chipset "
    "passability editor for the starting map's chipset on top of the map. "
    "Combine with --rpg2k_preview_map to choose which map (and so which "
    "chipset) opens. False disables it (default)");
DEFINE_int32(
    rpg2k_preview_animation,
    0,
    "For RPG Maker 2000/2003: once the title screen appears, auto-select New "
    "Game like --rpg2k_new_game, then immediately play this database battle "
    "animation id back on the field map, screen-centred, the same way a "
    "battle round would -- a quick way to inspect one animation's frames and "
    "flashes without a save file positioned near an encounter, or a real "
    "fight, to trigger it. Combine with --iterm/--sixel and --timeout_ms to "
    "capture it headlessly. 0 disables it (default; animation ids start "
    "at 1)");
DEFINE_bool(
    rgss_script_host,
    true,
    "For the RGSS makers (XP / VX / VX Ace): run the project's own bundled "
    "scripts (Data/Scripts.rxdata, Scripts.rvdata[2]) the way RGSS104E.dll "
    "does. On by default, and the only way a game runs: there is no second "
    "engine, so --norgss_script_host merely loads the project and reports that "
    "it will not run it (docs/adr/0030-rgss-only-the-games-own-engine.md). The "
    "RGSS_SCRIPT_HOST "
    "environment variable seeds this flag (set it to 0/false/off/no to opt "
    "out); an explicit --rgss_script_host on the command line wins over it. "
    "See docs/adr/0029-rgss-script-host-by-default.md");
DEFINE_bool(
    rgss_host_new_game,
    false,
    "For the RGSS makers under the script host: tap the confirm key on the "
    "game's own title screen once a second, so a headless run gets into the "
    "game without a keyboard, and log each scene the game reaches as "
    "[RPGXP-HOST-SCENE]. A game shows its own title screen, so this is how a "
    "headless run gets past it. Used by scripts/rpgxp/boot_check.bash");
DEFINE_bool(
    rgss_host_move_test,
    false,
    "For the RGSS makers under the script host: once the game's own map scene "
    "is "
    "up, hold each direction in turn and log where the party started and ended "
    "as [RPGXP-HOST-MOVE] (implies --rgss_host_new_game to reach the map). The "
    "rung above reaching the map: a game whose own Game_Player reads "
    "Input.dir4 "
    "and steps across its own passability is being played, not just drawn. "
    "Used "
    "by scripts/rpgxp/boot_check.bash");
DEFINE_bool(
    rgss_host_menu_test,
    false,
    "For the RGSS makers under the script host: once the game is on its own "
    "map (and done walking, if --rgss_host_move_test is on too) press the "
    "cancel key and log which scene the game went to as [RPGXP-HOST-MENU] "
    "(implies --rgss_host_new_game). The rung above walking: a game's own menu "
    "is the first thing it draws out of its own Window classes, its own "
    "windowskin and its own font. Used by scripts/rpgxp/boot_check.bash");
DEFINE_bool(
    rgss_host_battle_test,
    false,
    "For the RGSS makers under the script host: once the game is on its own "
    "map, start a battle the way its own Battle Processing event command does "
    "(setting the same five $game_temp fields) and log which scene the game "
    "reached as [RPGXP-HOST-BATTLE] scene=.. reached=.. called=.. (implies "
    "--rgss_host_new_game). The rung above the menu: a battle builds the "
    "game's own Spriteset_Battle, so every enemy is a Sprite_Battler on top "
    "of RPG::Sprite. Unlike the other probes this writes to the game's "
    "globals, because no keypress starts a battle. called=false means the "
    "probe never got that far: the game's own Game_Temp does not implement "
    "the stock battle-calling attributes (a real game may replace Game_Temp "
    "entirely with a custom one, e.g. a custom battle system) -- distinct "
    "from called=true reached=false, where the battle really was requested "
    "but the game's own engine never brought Scene_Battle up. Used by "
    "scripts/rpgxp/boot_check.bash");
DEFINE_bool(
    rgss_host_save_test,
    false,
    "For the RGSS makers under the script host: once the game is on its own "
    "map, open its save screen the way its own Save Screen event command does "
    "(setting $game_temp.save_calling) and log whether it got there as "
    "[RPGXP-HOST-SAVE] (implies --rgss_host_new_game). This is the one place a "
    "game reads a file's timestamp back -- its Window_SaveFile stamps each "
    "slot "
    "from File#mtime -- and where its own save_data writes a real file. Used "
    "by "
    "scripts/rpgxp/boot_check.bash");
DEFINE_int64(
    rgss_random_seed,
    0,
    "For the RGSS makers under the script host: seed the random number "
    "generator with this value before the game's own scripts run, so a "
    "headless "
    "run drives the same game every time. mruby seeds from the clock, and a "
    "game's own engine rolls constantly -- encounter counts, damage variance, "
    "and the action order of a battle -- so without this a check that gets as "
    "far as a fight is a different fight on every run. 0 leaves the clock seed "
    "alone, which is what a player wants. Used by "
    "scripts/rpgxp/boot_check.bash");
DEFINE_bool(
    mv_new_game,
    false,
    "For RPG Maker MV: once the title screen appears, auto-select New Game so "
    "the game advances to its first map without input (used to capture "
    "in-game output in CI)");
DEFINE_bool(
    renpy_start,
    false,
    "For Ren'Py: skip the title menu into the start label so a headless run "
    "reaches the first dialogue without input (used to capture dialogue "
    "output in CI)");
DEFINE_bool(
    renpy_choice_test,
    false,
    "For Ren'Py: drive the choice probe -- tap confirm through dialogue, "
    "pick the second menu entry, and log the branch it runs as "
    "[RENPY-CHOICE-PLAY] (implies --renpy_start to reach the script). Used "
    "to exercise menu dispatch headlessly in CI");
DEFINE_bool(
    nscr_auto_test,
    false,
    "For NScripter: answer every click wait at once and pick the first entry "
    "of every choice, so a headless run plays the script through "
    "([NSCR-TEXT]/[NSCR-PICK]/[NSCR-END]). Used to exercise the interpreter "
    "in CI");
DEFINE_bool(
    renpy_continue_test,
    false,
    "For Ren'Py: boot straight into the Continue path, restoring the save "
    "slot the last run wrote, and log [RENPY-CONTINUE]/[RENPY-RESTORE]. Used "
    "to exercise save/Continue headlessly in CI");
DEFINE_int32(
    mv_battle_test,
    0,
    "For RPG Maker MV: once on the map, start a test battle against this troop "
    "id (implies --mv_new_game to reach the map). 0 disables. Used to capture "
    "the battle scene in CI");
DEFINE_bool(
    mv_move_test,
    false,
    "For RPG Maker MV: once on the map, hold a direction for a spell (implies "
    "--mv_new_game to reach the map) and log the player's start/end tile, so a "
    "headless run confirms input actually moves the player. Used in CI");
DEFINE_int32(
    move_settle_max_frames,
    0,
    "Override for MV::MOVE_SETTLE_MAX_FRAMES (mruby-mvjs/mrblib/mv.rb), the "
    "safety cap on how long --mv_move_test/--mz_move_test wait for a busy "
    "opening event to clear before holding a direction. Shared by the MV and "
    "MZ move probes. 0 (default) keeps the built-in 180-frame cap, which is "
    "enough for an ordinary game's opening dialogue; a real release whose own "
    "scripted intro runs far longer (a wall of Show Text/Wait/forced-battle "
    "steps well past 180 frames) needs a larger one-off value here to get the "
    "probe past it at all instead of reporting blocked=true. Left as a "
    "per-run override rather than a bigger default so every other check keeps "
    "its short safety cap. Used by scripts/mz/boot_check.bash's "
    "MZ_MOVE_SETTLE_MAX_FRAMES");
DEFINE_bool(
    mv_message_test,
    false,
    "For RPG Maker MV: once on the map, show a text message (implies "
    "--mv_new_game to reach the map) and log whether the message window "
    "opened, so a headless run confirms the message/window path renders. "
    "Used in CI");
DEFINE_bool(
    mv_menu_test,
    false,
    "For RPG Maker MV: once on the map, press the cancel/menu button (implies "
    "--mv_new_game to reach the map) and log whether Scene_Menu opened, so a "
    "headless run confirms the menu path works. Used in CI");
DEFINE_bool(
    mv_save_test,
    false,
    "For RPG Maker MV: once on the map, save to a slot and load it back "
    "(implies --mv_new_game to reach the map) and log whether the save/load "
    "round-trip succeeded, so a headless run confirms the save path works. "
    "Used in CI");
DEFINE_bool(
    mv_audio_test,
    false,
    "For RPG Maker MV: once on the map, play a sound effect through the audio "
    "bridge (implies --mv_new_game to reach the map) and log whether the op "
    "reached RGSS::Audio and the asset resolves, so a headless run confirms "
    "the audio path works. Used in CI");
DEFINE_bool(
    mz_new_game,
    false,
    "For RPG Maker MZ: once the title screen appears, auto-select New Game so "
    "the game advances to its start map without input (used to capture "
    "in-game output in CI)");
DEFINE_bool(
    mz_move_test,
    false,
    "For RPG Maker MZ: once on the map, hold a direction for a spell (implies "
    "--mz_new_game to reach the map) and log the player's start/end tile, so a "
    "headless run confirms input actually moves the player. Used in CI");
DEFINE_bool(
    mz_audio_test,
    false,
    "For RPG Maker MZ: once on the map, play a sound effect through the audio "
    "bridge (implies --mz_new_game to reach the map) and log whether the op "
    "reached RGSS::Audio and the asset resolves, so a headless run confirms "
    "the audio path works. Used in CI");
DEFINE_bool(
    mz_message_test,
    false,
    "For RPG Maker MZ: once on the map, show a text message (implies "
    "--mz_new_game to reach the map) and log whether the message window "
    "opened, so a headless run confirms the message/window path renders. "
    "Used in CI");
DEFINE_bool(
    mz_animation_test,
    false,
    "For RPG Maker MZ: once on the map, play an animation on the player "
    "(implies --mz_new_game to reach the map) and log whether its cells "
    "actually drew, so a headless run confirms the animation path renders. MZ "
    "picks between two animation systems by data shape: an animation carrying "
    "a `frames` array draws as sprites (Sprite_AnimationMV), anything else "
    "goes to Effekseer, whose WASM runtime this host does not start. Used in "
    "CI");
DEFINE_bool(
    mz_equip_test,
    false,
    "For RPG Maker MZ: walk the party menu to Equip and put the test bed's "
    "weapon on (implies --mz_new_game to reach the map), then log whether the "
    "actor's attack went up with it. Scene_Equip is the last major scene "
    "nothing else here enters, and equipment is the one place a parameter is "
    "meant to change because of what an actor holds. Used in CI");
DEFINE_bool(
    mz_message_play,
    false,
    "For RPG Maker MZ: show a message and a choice on the map and operate "
    "them — page the text through, move the cursor to the second choice and "
    "confirm it — then log which branch of the event actually ran. The message "
    "probe only asserts that a window opened; this covers the window taking "
    "input, closing again, and the interpreter branching on the answer. "
    "Used in CI");
DEFINE_bool(
    mz_shop_test,
    false,
    "For RPG Maker MZ: open a shop from the map with a Shop Processing command "
    "and buy something in it (implies --mz_new_game to reach the map), then "
    "log whether the gold was spent and the item arrived. Scene_Shop is a "
    "scene nothing else here enters, and the only place the engine spends "
    "gold against a price list rather than an event handing items over. "
    "Used in CI");
DEFINE_bool(
    mz_encounter_test,
    false,
    "For RPG Maker MZ: transfer to the test bed's second map and walk until a "
    "*random encounter* starts a battle by itself (implies --mz_new_game to "
    "reach the map), then log whether one fired and which troop it picked. "
    "Every other battle here is started by a Battle Processing command — a "
    "game telling the engine to fight; this is the engine deciding to, through "
    "the map's own encounter list. Used in CI");
DEFINE_bool(
    mz_common_event_test,
    false,
    "For RPG Maker MZ: once on the map, turn on the switch the test bed's "
    "parallel common event is gated on and call its other common event by id "
    "(implies --mz_new_game to reach the map), then log whether each one ran. "
    "They are separate engine paths — a parallel common event runs on an "
    "interpreter Game_CommonEvent owns, a called one on a child interpreter "
    "nested inside the caller — and an empty CommonEvents.json left both "
    "unexercised. Used in CI");
DEFINE_bool(
    mz_transfer_test,
    false,
    "For RPG Maker MZ: once on the map, run a Transfer Player command to the "
    "test bed's second map (implies --mz_new_game to reach the map) and log "
    "whether the destination actually loaded — its map id, the tile the player "
    "landed on, and whether the arriving map's own events are running. A bed "
    "with one map never loads a second one, so nothing else here covers "
    "DataManager.loadMapData or Scene_Map re-creating itself. Used in CI");
DEFINE_bool(
    mz_menu_test,
    false,
    "For RPG Maker MZ: once on the map, open the party menu (implies "
    "--mz_new_game to reach the map) and log whether Scene_Menu opened, so a "
    "headless run confirms the menu path works. Used in CI");
DEFINE_bool(
    mz_menu_play,
    false,
    "For RPG Maker MZ: once the menu --mz_menu_test opens, use it — walk the "
    "command window to Item, pick the party's healing item, pick the wounded "
    "actor, and back out to the map — and log whether the item actually "
    "healed and was consumed. Opening Scene_Menu says the scene was "
    "constructed, not that the menu works; this covers what lies between. "
    "Implies --mz_menu_test. Used in CI");
DEFINE_bool(
    mz_save_test,
    false,
    "For RPG Maker MZ: once on the map, save to a slot and load it back "
    "(implies --mz_new_game to reach the map) and log whether the save/load "
    "round-trip succeeded, so a headless run confirms the save path works. "
    "MZ's save chain is asynchronous, so the result is reported once it "
    "settles. Used in CI");
DEFINE_int32(
    mz_battle_test,
    0,
    "For RPG Maker MZ: once on the map, start a battle against this troop id "
    "(implies --mz_new_game to reach the map) and log whether Scene_Battle was "
    "reached, so a headless run confirms the combat entry path works. 0 "
    "disables. Used in CI");
DEFINE_bool(
    mz_battle_play,
    false,
    "For RPG Maker MZ: once in the battle --mz_battle_test starts, play it out "
    "— tap confirm through the party/actor command windows and the target "
    "selection until the enemy's HP falls and the battle hands back to the "
    "map — and log whether the fight actually resolved. Reaching Scene_Battle "
    "is a much smaller claim than combat working; this covers what lies "
    "between. Implies --mz_battle_test (troop 1 unless one is named). Used in "
    "CI");
DEFINE_string(
    mz_screenshot,
    "",
    "For RPG Maker MZ: write a PNG of the presented WebGL frame to this path "
    "after boot, then keep running (used to capture output in CI)");
DEFINE_bool(
    rgss_effect_probe,
    false,
    "Drive the RGSS screen effects on a real display and measure the rendered "
    "frame (RGSS.effect_probe): a grey screen, then a viewport colour overlay, "
    "then a viewport tone, each compared against the last. Exits 0 only if the "
    "pixels actually moved. Needs no game; run under xvfb in CI as the "
    "render_probe ctest — the one check that can catch \"the effect code runs "
    "and the screen does not change\"");
DEFINE_bool(
    rgss_audio_probe,
    false,
    "Play a sound through the real mixer, first from a loose file and then out "
    "of an encrypted archive, and check both advance Audio.bgm_pos "
    "(RGSS.audio_probe). Exits 0 only if the archived one played too. Needs no "
    "game; run with SDL_AUDIODRIVER=dummy in CI as the audio_probe ctest, "
    "which decodes and mixes with no sound card");
DEFINE_bool(
    error_dump_probe,
    false,
    "Raise a real Ruby exception through the crash-report path and read the "
    "report back (error_dump_run_probe): it must carry the exception, its "
    "backtrace and the runtime log captured before the raise, and the "
    "--error_dump file must hold the same text that was printed. Exits 0 only "
    "then. Needs no game; run as the error_dump ctest — a report that silently "
    "lost half its content is worse than no report at all");
DEFINE_bool(
    zundamon_tts,
    false,
    "Read the rpg2k message window's text aloud in Zundamon (ずんだもん)'s "
    "voice as each Show Text/Show Choices page opens, via a bundled offline "
    "VOICEVOX CORE synthesis stack (RGSS::Tts, src/voicevox_tts.cxx). Off by "
    "default: the stack is ~90 MiB and not committed, so run "
    "scripts/download/voicevox-zundamon.bash first -- with no assets/voicevox "
    "installed this flag logs why and the game runs silently, same as "
    "--zundamon_tts on a build with no VOICEVOX CORE backend at all (see "
    "RGSS::Tts.available?)");
DEFINE_int32(
    zundamon_tts_style,
    3,
    "Which of Zundamon's four bundled styles --zundamon_tts speaks in: 3 "
    "ノーマル/normal (default), 1 あまあま/sweet, 7 ツンツン/curt, 5 "
    "セクシー/sultry. Reaching a different VOICEVOX character entirely needs "
    "its own downloaded voice model, which scripts/download-voicevox-"
    "zundamon.bash does not fetch.");
DEFINE_double(zundamon_tts_speed,
              1.0,
              "--zundamon_tts speech rate. VOICEVOX's own neutral value is "
              "1.0; roughly 0.5-2.0 stays intelligible.");
DEFINE_double(zundamon_tts_pitch,
              0.0,
              "--zundamon_tts pitch shift. VOICEVOX's own neutral value is "
              "0.0; roughly -0.15-0.15 stays intelligible.");
DEFINE_double(
    zundamon_tts_intonation,
    1.0,
    "--zundamon_tts intonation (pitch variation) strength. VOICEVOX's own "
    "neutral value is 1.0; 0 is flat/monotone, higher is more exaggerated.");
DEFINE_double(zundamon_tts_volume,
              1.0,
              "--zundamon_tts loudness, independent of the SE/BGM volumes "
              "Play SE/Play BGM set. VOICEVOX's own neutral value is 1.0.");
DEFINE_bool(sixel,
            false,
            "Render to the terminal using the sixel protocol instead of "
            "opening an SDL window");
DEFINE_int32(sixel_scale,
             1,
             "Integer upscale factor for the sixel terminal output");
DEFINE_bool(iterm,
            false,
            "Render to the terminal using iTerm2's inline-image protocol "
            "instead of opening an SDL window (works in iTerm2, WezTerm and "
            "VS Code's integrated terminal)");
DEFINE_int32(iterm_scale,
             1,
             "Integer upscale factor for the iTerm2 terminal output");
DEFINE_bool(
    term_stats,
    true,
    "While a terminal backend (--sixel/--iterm) is active, draw the "
    "emit rate (frame size, MB/s, fps) on-screen just under the control "
    "legend, refreshed about once a second");
DEFINE_bool(
    term_console,
    true,
    "While a terminal backend (--sixel/--iterm) is active, draw a log "
    "console above the game image that mirrors ng-log messages on-screen "
    "(so they are not scribbled over the picture via stderr); the last "
    "--term_console_lines messages are tailed, newest at the bottom");
DEFINE_int32(term_console_lines,
             5,
             "Number of ng-log message rows the --term_console panel reserves");
DEFINE_bool(profile,
            false,
            "Enable the CPU/memory profiler: measure per-frame work time and "
            "named sub-sections (scene/input/graphics) plus memory use "
            "(process RSS, the heap and mruby allocation activity), "
            "and print a summary line to stderr about once a second");
DEFINE_int32(profile_interval_ms,
             1000,
             "How often (ms) the --profile summary line is printed");
DEFINE_string(profile_trace,
              "",
              "Stream a Chrome trace (chrome://tracing / Perfetto JSON) of "
              "every frame and section to this file. Implies --profile");
DEFINE_string(script, "", "Runs ruby script directly as entry point");

namespace {

namespace fs = std::filesystem;

// RPG Maker XP's native screen size (RPG2000/MV render at 320x240). Mirrors
// RPGXP::WIDTH / RPGXP::HEIGHT in mruby-rpgxp/mrblib/lib.rb; the display is
// sized to it whenever an XP project is the one being booted.
constexpr int RPGXP_WIDTH = 640;
constexpr int RPGXP_HEIGHT = 480;

// RPG Maker VX / VX Ace's native screen size (mruby-rpgvx).
constexpr int RPGVX_WIDTH = 544;
constexpr int RPGVX_HEIGHT = 416;

#ifndef __EMSCRIPTEN__
// mruby 4.0 removed per-state allocators (mrb_open_allocf); a program now
// customizes allocation by overriding the global mrb_basic_alloc_func (see
// below), whose (ptr, size) contract this matches: size 0 frees, a non-null
// ptr reallocs, otherwise it allocates.
void* heap_allocf(void* p, size_t s) {
  if (s == 0) {
    std::free(p);
    return nullptr;
  }
  return std::realloc(p, s);
}

// When --profile is on, allocations are routed through the profiler so it can
// count activity (it forwards to heap_allocf); otherwise they go straight to
// heap_allocf, so the unprofiled build pays no extra indirection. Set from
// main() before mruby is opened.
bool g_alloc_through_profiler = false;
#endif

fs::path wine_prefix() {
  static const char* prefix_env = std::getenv("WINEPREFIX");
  static fs::path wine_prefix =
      prefix_env ? prefix_env : fs::path(std::getenv("HOME")) / ".wine";
  return wine_prefix;
}

inicpp::IniManager get_reg(const char* n) {
  return inicpp::IniManager(wine_prefix() / n);
}

fs::path reg2path(std::string r) {
  r = std::regex_replace(r, std::regex("\\\\\\\\"), "/");
  r = std::regex_replace(r, std::regex("^\"|\"$"), "");
  if (r.size() >= 2 && r[1] == ':') {
    const char drive_letter = std::tolower(r[0]);
    r = wine_prefix() / "dosdevices" / (drive_letter + std::string(":")) /
        r.substr(3);
  }
  return r;
}

// Whether an LCF file carries a given root chunk id. The root record is a
// sequence of BER length-prefixed chunks (id, length, payload) after a
// BER-prefixed header, so this scans ids without parsing any payload --
// exactly the check LCF::Database#rpg2003? makes for chunk 30, done here
// because RTP_DIR is resolved before the mruby-lcf gem loads.
bool lcf_has_chunk(const fs::path& path, std::uint32_t wanted) {
  std::ifstream in(path, std::ios::binary);
  if (!in)
    return false;
  auto read_ber = [&]() -> std::optional<std::uint64_t> {
    std::uint64_t ret = 0;
    for (;;) {
      int b = in.get();
      if (b == std::char_traits<char>::eof())
        return std::nullopt;
      ret = (ret << 7) | static_cast<std::uint64_t>(b & 0x7f);
      if ((b & 0x80) == 0)
        return ret;
    }
  };
  const auto header_len = read_ber();
  if (!header_len)
    return false;
  in.seekg(static_cast<std::streamoff>(*header_len), std::ios::cur);
  for (;;) {
    const auto id = read_ber();
    if (!id || *id == 0)
      return false;
    const auto len = read_ber();
    if (!len)
      return false;
    if (*id == wanted)
      return true;
    in.seekg(static_cast<std::streamoff>(*len), std::ios::cur);
  }
}

// The RTP a 2000/2003 project asks for, from its own edition's registry
// key. The genuine RPG2003 RTP installer writes its own separate
// Software\Enterbrain\RPG2003\RuntimePackagePath key (scripts/rtp/
// 2003_install.bash), never the 2000 one -- so a 2003 project whose only
// installed RTP is the 2003 one used to resolve to an empty/wrong path.
// The edition is the database's chunk 30 (see lcf_has_chunk).
fs::path rtp_path(const fs::path& game_dir) {
  inicpp::IniManager ini = get_reg("user.reg");
  if (lcf_has_chunk(game_dir / "RPG_RT.ldb", 30)) {
    // The 2003 installer writes the value all-caps (RUNTIMEPACKAGEPATH),
    // unlike the 2000 key's RuntimePackagePath.
    return reg2path(
        ini["Software\\\\Enterbrain\\\\RPG2003"]["\"RUNTIMEPACKAGEPATH\""]);
  }
  return reg2path(
      ini["Software\\\\ASCII\\\\RPG2000"]["\"RuntimePackagePath\""]);
}

// The RTP a project asks for, from its own Game.ini: RPG Maker XP writes
// `RTP1=Standard` (plus optional RTP2/RTP3 slots), VX and VX Ace a single
// `RTP=RPGVX` / `RTP=RPGVXAce`. That name is the registry *value* the runtime
// looks up under its edition's key, so reading it here resolves a project that
// ships with a differently named RTP instead of assuming the stock one.
std::string ini_rtp_name(const fs::path& game_dir) {
  const fs::path ini_path = game_dir / "Game.ini";
  if (!fs::exists(ini_path))
    return std::string();
  inicpp::IniManager ini(ini_path.string());
  std::string name = ini["Game"].toString("RTP1");
  if (name.empty())
    name = ini["Game"].toString("RTP");
  return name;
}

// The RPG Maker editors (2000/2003, XP, VX/VX Ace) write `Test=1` into a
// project's own Game.ini for the duration of a Test Play launch and strip it
// again for a real build, so it is the authentic on-disk signal that this run
// is a playtest rather than a released game -- unlike the CLI, which anyone
// launching the binary controls either way. MV/MZ projects carry no Game.ini
// at all; --test_play is the only signal for those.
bool game_ini_test_flag(const fs::path& game_dir) {
  const fs::path ini_path = game_dir / "Game.ini";
  if (!fs::exists(ini_path))
    return false;
  inicpp::IniManager ini(ini_path.string());
  return ini["Game"].toInt("Test") != 0;
}

// Each RGSS generation registers its RTPs under its own key, keyed by RTP name:
// RGSS (XP) -> "Standard", RGSS2 (VX) -> "RPGVX", RGSS3 (VX Ace) -> "RPGVXAce".
fs::path rgss_rtp_path(const std::string& rgss_key,
                       const std::string& name,
                       const char* fallback) {
  inicpp::IniManager ini = get_reg("system.reg");
  const std::string section =
      "Software\\\\Enterbrain\\\\" + rgss_key + "\\\\RTP";
  const std::string value =
      "\"" + (name.empty() ? std::string(fallback) : name) + "\"";
  return reg2path(ini[section][value]);
}

fs::path xp_rtp_path(const fs::path& game_dir) {
  return rgss_rtp_path("RGSS", ini_rtp_name(game_dir), "Standard");
}

// RPG Maker VX / VX Ace projects look like XP ones from the outside — a
// Game.ini beside a Data/ folder — so they have to be recognised before the XP
// check below, which keys on Game.ini alone. Mirrors RPGVX::EDITIONS
// (mruby-rpgvx/mrblib/lib.rb): an unpacked project is identified by
// Data/System.rvdata(2), a packed release by its encrypted archive
// (Game.rgss2a / Game.rgss3a), since such a release ships no loose Data/ at
// all. The Ruby side re-detects which of the two editions it is.
bool is_rpgvx_game(const fs::path& gd) {
  return fs::exists(gd / "Data" / "System.rvdata2") ||
         fs::exists(gd / "Data" / "System.rvdata") ||
         fs::exists(gd / "Game.rgss3a") || fs::exists(gd / "Game.rgss2a");
}

// VX Ace (RGSS3) rather than VX (RGSS2); only meaningful for a VX-family
// project. The two editions install their RTPs under different keys.
bool is_rpgvxace_game(const fs::path& gd) {
  return fs::exists(gd / "Data" / "System.rvdata2") ||
         fs::exists(gd / "Game.rgss3a");
}

fs::path vx_rtp_path(const fs::path& gd) {
  const bool ace = is_rpgvxace_game(gd);
  return rgss_rtp_path(ace ? "RGSS3" : "RGSS2", ini_rtp_name(gd),
                       ace ? "RPGVXAce" : "RPGVX");
}

// A WOLF RPG Editor (ウディタ / Woditor) project: either a loose
// Data/BasicData/Game.dat (the one file every unpacked project has
// regardless of editor version, 2.x through 3.5+ all write it under the same
// name), or a released game's packed Data.wolf (a DxLib DXA archive,
// Wolf::DataWolf). Mirrors Wolf::Project.project?
// (mruby-wolf/mrblib/data.rb), which the Ruby side re-checks once it has a
// directory to build a Wolf::Project from, the same "loose tree or the
// maker's own packed archive" shape is_xp_game below already has for
// Game.rgssad.
bool is_wolf_game(const fs::path& game_dir) {
  return fs::exists(game_dir / "Data" / "BasicData" / "Game.dat") ||
         fs::exists(game_dir / "Data.wolf");
}

// An RPG Maker XP project: Game.ini plus either a loose Data/System.rxdata or
// XP's own encrypted archive (a packed release ships no loose Data/ folder),
// and not a VX / VX Ace project, whose archives are its own. Mirrors the
// game-class dispatch in main(), and decides both the screen size and which RTP
// registry key the assets are looked up under.
bool is_xp_game(const fs::path& game_dir) {
  if (is_rpgvx_game(game_dir))
    return false;
  const bool xp_data = fs::exists(game_dir / "Data" / "System.rxdata") ||
                       fs::exists(game_dir / "Game.rgssad");
  return fs::exists(game_dir / "Game.ini") && xp_data;
}

// Read the [RPG_RT] FullPackageFlag from RPG_RT.ini in the game directory. When
// set to 1 the game bundles every asset it needs ("full package") and must not
// fall back to the RTP, so the runtime disables RTP lookups entirely.
bool full_package_flag(const fs::path& game_dir) {
  const fs::path ini_path = game_dir / "RPG_RT.ini";
  if (!fs::exists(ini_path))
    return false;
  return inicpp::IniManager(ini_path.string())["RPG_RT"].toInt(
             "FullPackageFlag") == 1;
}

#ifdef __EMSCRIPTEN__
// Trampoline for emscripten_set_main_loop, which takes a plain function
// pointer.
std::function<void()> main_loop_;

// Feeds the frame-rate label's CPU% (sdl_display_show_perf) a reading that
// reflects the whole frame, not just the render step: everything mrb_funcall
// drives below (Ruby game logic, input poll, Graphics.update, the render)
// counts as busy, and the gap between one call finishing and the next starting
// -- genuine browser idle time, since emscripten_set_main_loop paces calls
// non-blockingly below -- counts as idle.
uint32_t g_frame_busy_ms = 0;
uint32_t g_frame_idle_ms = 0;
uint32_t g_frame_prev_end = 0;
uint32_t g_frame_idle_pct = 100;

void main_loop() {
  const uint32_t call_start = SDL_GetTicks();
  if (g_frame_prev_end != 0)
    g_frame_idle_ms += call_start - g_frame_prev_end;

  main_loop_();

  const uint32_t call_end = SDL_GetTicks();
  g_frame_busy_ms += call_end - call_start;
  g_frame_prev_end = call_end;

  // The label's own 300ms window, so the two numbers age at a comparable
  // rate.
  const uint32_t total = g_frame_busy_ms + g_frame_idle_ms;
  if (total >= 300) {
    g_frame_idle_pct = static_cast<uint32_t>(100ULL * g_frame_idle_ms / total);
    g_frame_busy_ms = 0;
    g_frame_idle_ms = 0;
  }
}

// The interpreter, the display's resize and constructor args must outlive
// main() so a game can be constructed later, once the page's loader has
// unzipped a project into /game at runtime (see rpg_start_game). EXIT_RUNTIME=0
// keeps the module alive after main() returns, so these globals stay valid
// until the tab is closed.
std::shared_ptr<mrb_state> em_mrb;
// rpg_frame's answer: the game exited or raised (main_loop_)
bool em_frames_stopped = false;
void (*em_set_resolution)(int32_t, int32_t) = nullptr;
mrb_value em_args;
#endif

}  // namespace

#ifdef __EMSCRIPTEN__
uint32_t wasm_frame_get_idle(void) {
  return g_frame_idle_pct;
}

// Toggled by the F3 key (src/sdl_input.cxx) so the frame-rate label can be
// turned off during normal play rather than always covering a corner of the
// canvas. Starts shown.
extern "C" void rgss_wasm_toggle_perf_monitor(void) {
  sdl_display_show_perf(!sdl_display_perf_shown(), wasm_frame_get_idle);
}
#endif

#ifndef __EMSCRIPTEN__
// mruby 4.0 has no per-state allocator hook; a program overrides the global
// mrb_basic_alloc_func to supply its own allocator. Defining it here means the
// linker never pulls mruby's default from libmruby.a. Route mruby's heap
// through heap_allocf, optionally counting through the profiler. The
// Emscripten build keeps mruby's own (see the mrb_open() note in main).
extern "C" void* mrb_basic_alloc_func(void* p, size_t size) {
  return g_alloc_through_profiler ? profiler_allocf(p, size)
                                  : heap_allocf(p, size);
}
#endif

// Tell the text renderer where this build keeps the bundled default UI font —
// the font used when a project ships none of its own, which is most of what the
// XP/VX/MV/MZ runtimes are handed (see assets/fonts/README.md). The gem that
// rasterises text cannot know these paths: it is also built for the
// terminal-only and Emscripten variants, so it stays free of build-system
// wiring and takes them from here.
//
// Probed at run time, never at configure time, matching the MIDI patch set: the
// download is independent of the configure, so an EXISTS check would freeze
// whichever order the two happened to run in.
void init_default_font(const std::string& launch_dir) {
  // Installed layout first, then the source tree, the same order sdl_audio.cxx
  // probes for the patch set.
  rgss::add_default_font_dir(RGSS_DEFAULT_FONT_INSTALL_DIR);
  rgss::add_default_font_dir(RGSS_DEFAULT_FONT_SOURCE_DIR);
  // The font search's last resort is the *relative* "assets/fonts", for a run
  // from the source tree or from beside an unpacked build. An RGSS boot has
  // since moved into the game's own directory (see the chdir in main), where
  // that would look for the game's fonts instead, so the launch directory is
  // added here as an absolute path -- after the configure-time ones, which keep
  // their priority.
  if (!launch_dir.empty())
    rgss::add_default_font_dir(
        (fs::path(launch_dir) / "assets" / "fonts").string());

  const std::string& path = rgss::default_font_path();
  if (path.empty()) {
    LOG(INFO)
        << "Text: no default font installed; a project that ships none of "
           "its own draws with the built-in shinonome bitmap font at its "
           "fixed 12px. Run scripts/download/default-font.bash to add one.";
  } else {
    LOG(INFO) << "Text: default font from '" << path << "'";
  }
}

// Installs the SDL keyboard watch that feeds RGSS::Input (src/sdl_input.cxx).
// Only meaningful for the SDL window backend.
extern "C" void rgss_sdl_input_init(void);
extern "C" void rgss_sdl_input_zoom(int zoom);

#ifdef __ANDROID__
// Draws the visible virtual gamepad (src/android_vpad_ui.cxx) over the game
// picture, which the window centres in its phone shape. Android-only:
// desktop windows have keyboards and the browser page draws its own keypad in
// HTML (src/shell.html). Takes the game's own resolution, which the window is
// not (Android's is the phone screen), so the overlay knows the letterbox.
extern "C" void rgss_vpad_overlay_init(int game_w, int game_h);
#endif

// Opens the audio device and installs the SDL_mixer backend for RGSS::Audio
// (src/sdl_audio.cxx). A no-op if audio cannot be initialised. rgss_audio_
// shutdown tears it down on the native exit path.
extern "C" void rgss_audio_init(void);
extern "C" void rgss_audio_shutdown(void);

// Loads the VOICEVOX CORE synthesis stack and installs the RGSS::Tts backend
// for Zundamon message-window narration (src/voicevox_tts.cxx). Only called
// when --zundamon_tts is passed; a no-op (RGSS::Tts.available? stays false)
// if the assets are missing or this build has no backend at all. Always safe
// to call rgss_tts_shutdown, even when init was never called. style_id
// chooses among Zundamon's bundled styles; the four scales tune speed,
// pitch, intonation and volume (VOICEVOX's own neutral values: 1.0, 0.0,
// 1.0, 1.0) -- see --zundamon_tts_style/_speed/_pitch/_intonation/_volume.
extern "C" void rgss_tts_init(int style_id,
                              double speed_scale,
                              double pitch_scale,
                              double intonation_scale,
                              double volume_scale);
extern "C" void rgss_tts_shutdown(void);

// Deferred per-maker gem init:
// mrb_open() would otherwise define every class and method mruby-rpg2k,
// mruby-rpgxp, mruby-rpgvx and mruby-mvjs carry on every run, regardless of
// which single one the detected game directory actually needs. main() opens
// mruby with mrb_open_core() instead (core classes only, no gems), calls
// rpg_maker_init_shared_gems for the gems every maker needs, and then only
// the one maker-specific function the detected GameKind calls for --
// rpg_maker_init_rpgvx_gem brings up mruby-rpgxp itself too, since RGSS2/3
// extends RGSS. Loading only the detected maker keeps the live heap free of
// the makers a run never uses.
extern "C" void rpg_maker_init_shared_gems(mrb_state* M);
extern "C" void rpg_maker_init_rpg2k_gem(mrb_state* M);
extern "C" void rpg_maker_init_rpgxp_gem(mrb_state* M);
extern "C" void rpg_maker_init_rpgvx_gem(mrb_state* M);
extern "C" void rpg_maker_init_wolf_gem(mrb_state* M);
extern "C" void rpg_maker_init_rpgu2u_gem(mrb_state* M);
extern "C" void rpg_maker_init_mvjs_gem(mrb_state* M);
extern "C" void rpg_maker_init_renpy_gem(mrb_state* M);
extern "C" void rpg_maker_init_nscr_gem(mrb_state* M);
extern "C" void rpg_maker_init_dante98_gem(mrb_state* M);

// Which RPG Maker generation a game directory holds, decided by the same
// markers the game-class dispatch in main() and (on Emscripten)
// rpg_start_game already check individually. Factored out so both can share
// one detection pass: main() now needs the answer *before* it opens mruby,
// to init only the matching maker gem (see "Deferred per-maker gem init"
// above), where it previously only needed it at dispatch time.
enum class GameKind {
  kUnknown,
  kRpg2k,
  kMz,
  kMv,
  kRpgVx,
  kRpgXp,
  kWolf,
  kRpgU2u,
  kRenpy,
  kNscr,
  kTyrano,
  kDante98
};

// Keep discovery in sync with Renpy::Project.each_script. Archives alone
// don't identify a project.
bool is_renpy_game(const fs::path& game_dir) {
  const fs::path game = game_dir / "game";
  std::error_code ec;
  if (!fs::is_directory(game, ec))
    return false;
  for (fs::recursive_directory_iterator it(game, ec), end; !ec && it != end;
       it.increment(ec)) {
    const auto& path = it->path();
    const auto name = path.filename().string();
    if (name.front() == '.' || path == game / "saves" ||
        path == game / "cache" ||
        (path.parent_path() == game / "tl" && name != "None")) {
      it.disable_recursion_pending();
      continue;
    }
    if ((path.extension() == ".rpy" || path.extension() == ".rpyc") &&
        it->is_regular_file(ec))
      return true;
  }
  if (ec)
    LOG(WARNING) << "Ren'Py: scanning " << game << ": " << ec.message();
  return false;
}

// TyranoScript project markers, mirroring Tyrano::REQUIRED_MARKERS in
// mruby-mvjs/mrblib/tyrano.rb.
bool is_tyrano_game(const fs::path& game_dir) {
  return fs::exists(game_dir / "tyrano" / "tyrano.js") &&
         fs::exists(game_dir / "index.html");
}

// An NScripter game: its script at the root, as text, nscript.dat,
// nscr_sec.dat or nscript.___, under any letter case. Mirrors
// NScr::Script.source_paths (mruby-nscr).
bool is_nscr_game(const fs::path& game_dir) {
  std::error_code ec;
  for (fs::directory_iterator it(game_dir, ec), end; !ec && it != end;
       it.increment(ec)) {
    std::string name = it->path().filename().string();
    std::transform(name.begin(), name.end(), name.begin(), [](unsigned char c) {
      return static_cast<char>(std::tolower(c));
    });
    if ((name == "nscript.dat" || name == "nscr_sec.dat" ||
         name == "nscript.___" || name == "0.txt" || name == "00.txt" ||
         name == "0.utf" || name == "pscript.dat") &&
        it->is_regular_file(ec))
      return true;
  }
  return false;
}

GameKind detect_game_kind(const fs::path& game_dir) {
  if (fs::exists(game_dir / "RPG_RT.ldb"))
    return GameKind::kRpg2k;
  if (fs::exists(game_dir / "js" / "rmmz_core.js") &&
      fs::exists(game_dir / "data" / "System.json"))
    return GameKind::kMz;
  if (fs::exists(game_dir / "js" / "rpg_core.js") &&
      fs::exists(game_dir / "data" / "System.json"))
    return GameKind::kMv;
  if (is_tyrano_game(game_dir))
    return GameKind::kTyrano;
  if (is_rpgvx_game(game_dir))
    return GameKind::kRpgVx;
  if (fs::exists(game_dir / "Game.ini"))
    return GameKind::kRpgXp;
  if (is_wolf_game(game_dir))
    return GameKind::kWolf;
  if (fs::exists(game_dir / "game.rmu2uproject"))
    return GameKind::kRpgU2u;
  if (is_renpy_game(game_dir))
    return GameKind::kRenpy;
  if (is_nscr_game(game_dir))
    return GameKind::kNscr;
  if (app::detectGame(game_dir.string()) != core::EngineKind::None)
    return GameKind::kDante98;
  return GameKind::kUnknown;
}

#ifdef RPG_GAME_MENU
// Game projects directly inside `root`, as (folder name, path), sorted by name.
std::vector<std::pair<std::string, fs::path>> list_games(const fs::path& root) {
  std::vector<std::pair<std::string, fs::path>> games;
  std::error_code ec;
  for (fs::directory_iterator it(root, ec), end; !ec && it != end;
       it.increment(ec)) {
    std::error_code dir_ec;
    if (it->is_directory(dir_ec) &&
        detect_game_kind(it->path()) != GameKind::kUnknown)
      games.emplace_back(it->path().filename().string(), it->path());
  }
  std::sort(games.begin(), games.end());
  return games;
}

// Runs one game as a child process: this command line plus --game_dir, so
// every game starts from a fresh runtime. Returns once the game has ended.
void run_game_child(int argc, char** argv, const fs::path& game) {
  std::vector<std::string> args(argv, argv + argc);
  args.push_back("--game_dir=" + game.string());
  std::vector<char*> child_argv;
  for (std::string& arg : args)
    child_argv.push_back(arg.data());
  child_argv.push_back(nullptr);

  std::cout << "\nStarting " << game.filename().string() << "...\n"
            << std::flush;
  const pid_t pid = fork();
  if (pid < 0) {
    std::perror("fork");
    return;
  }
  if (pid == 0) {
    // The menu ignores SIGINT while a game runs, and an ignored disposition
    // survives exec, so the game gets the default back first.
    std::signal(SIGINT, SIG_DFL);
    execvp(child_argv[0], child_argv.data());
    std::perror(child_argv[0]);
    _exit(127);
  }
  // Ctrl-C goes to the game and to the menu alike; the menu waits the game out.
  void (*const previous)(int) = std::signal(SIGINT, SIG_IGN);
  int status = 0;
  while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
  }
  std::signal(SIGINT, previous);
  if (WIFSIGNALED(status))
    std::cerr << "[menu] game ended by signal " << WTERMSIG(status) << "\n";
  else if (WIFEXITED(status) && WEXITSTATUS(status) != 0)
    std::cerr << "[menu] game exited with status " << WEXITSTATUS(status)
              << "\n";
}

// The terminal game menu: lists the games under `root`, runs the one picked and
// lists them again when it ends. `q` or end of input quits.
int run_game_menu(int argc, char** argv, const fs::path& root) {
  for (;;) {
    const auto games = list_games(root);
    if (games.empty()) {
      std::cerr << "No games found in " << root.string() << "\n";
      return EXIT_FAILURE;
    }
    std::cout << "\nGames in " << root.string() << ":\n";
    for (size_t i = 0; i < games.size(); ++i)
      std::cout << "  " << i + 1 << ") " << games[i].first << "\n";
    std::cout << "  q) Quit\nSelect a game: " << std::flush;

    std::string line;
    if (!std::getline(std::cin, line))
      return EXIT_SUCCESS;
    const auto first = line.find_first_not_of(" \t\r");
    const auto last = line.find_last_not_of(" \t\r");
    line = first == std::string::npos ? std::string()
                                      : line.substr(first, last - first + 1);
    if (line == "q" || line == "Q")
      return EXIT_SUCCESS;

    size_t choice = 0;
    const char* const end = line.data() + line.size();
    const auto [ptr, parse_ec] = std::from_chars(line.data(), end, choice);
    if (parse_ec != std::errc() || ptr != end || choice < 1 ||
        choice > games.size()) {
      std::cout << "Enter a number from 1 to " << games.size() << ", or q.\n";
      continue;
    }
    run_game_child(argc, argv, games[choice - 1].second);
  }
}
#endif

// Body shims for mrb_protect_error (mruby/error.h): each just calls the
// matching rpg_maker_init_*_gem extern declared above.
mrb_value protect_body_shared(mrb_state* M, void*) {
  rpg_maker_init_shared_gems(M);
  return mrb_nil_value();
}
mrb_value protect_body_rpg2k(mrb_state* M, void*) {
  rpg_maker_init_rpg2k_gem(M);
  return mrb_nil_value();
}
mrb_value protect_body_rpgxp(mrb_state* M, void*) {
  rpg_maker_init_rpgxp_gem(M);
  return mrb_nil_value();
}
mrb_value protect_body_rpgvx(mrb_state* M, void*) {
  rpg_maker_init_rpgvx_gem(M);
  return mrb_nil_value();
}
mrb_value protect_body_wolf(mrb_state* M, void*) {
  rpg_maker_init_wolf_gem(M);
  return mrb_nil_value();
}
mrb_value protect_body_rpgu2u(mrb_state* M, void*) {
  rpg_maker_init_rpgu2u_gem(M);
  return mrb_nil_value();
}
mrb_value protect_body_mvjs(mrb_state* M, void*) {
  rpg_maker_init_mvjs_gem(M);
  return mrb_nil_value();
}
mrb_value protect_body_renpy(mrb_state* M, void*) {
  rpg_maker_init_renpy_gem(M);
  return mrb_nil_value();
}

mrb_value protect_body_nscr(mrb_state* M, void*) {
  rpg_maker_init_nscr_gem(M);
  return mrb_nil_value();
}

mrb_value protect_body_dante98(mrb_state* M, void*) {
  rpg_maker_init_dante98_gem(M);
  return mrb_nil_value();
}

// Runs one of the shims above the same way mrb_open() itself runs mruby's
// own generated mrb_init_mrbgems(): guarded by a fresh jmp target, so a
// raise partway through a gem's mrblib load reports through the normal
// M->exc / CHECK_NO_EXC path below instead of longjmp-ing into whatever
// happened to be on the C stack. mrb_protect_error clears M->exc into its
// return value on the way out (so nested protected calls compose); restore
// it so the CHECK_NO_EXC right after main()'s call site still sees it.
void protect_gem_init(mrb_state* M, mrb_protect_error_func* body) {
  mrb_bool failed = false;
  const mrb_value result = mrb_protect_error(M, body, nullptr, &failed);
  if (failed)
    M->exc = mrb_obj_ptr(result);
}

// Calls the one rpg_maker_init_*_gem function `kind` needs. A no-op for
// kUnknown: the caller reports "no recognisable project" on its own (see the
// game-class dispatch below and rpg_start_game's).
void init_maker_gem(mrb_state* M, GameKind kind) {
  switch (kind) {
    case GameKind::kRpg2k:
      protect_gem_init(M, protect_body_rpg2k);
      break;
    case GameKind::kRpgXp:
      protect_gem_init(M, protect_body_rpgxp);
      break;
    case GameKind::kRpgVx:
      protect_gem_init(M, protect_body_rpgvx);
      break;
    case GameKind::kWolf:
      protect_gem_init(M, protect_body_wolf);
      break;
    case GameKind::kRpgU2u:
      protect_gem_init(M, protect_body_rpgu2u);
      break;
    case GameKind::kMv:
    case GameKind::kMz:
    case GameKind::kTyrano:
      protect_gem_init(M, protect_body_mvjs);
      break;
    case GameKind::kRenpy:
      protect_gem_init(M, protect_body_renpy);
      break;
    case GameKind::kNscr:
      protect_gem_init(M, protect_body_nscr);
      break;
    case GameKind::kDante98:
      protect_gem_init(M, protect_body_dante98);
      break;
    case GameKind::kUnknown:
      break;
  }
  // The compiled world defines RGSS::ErrorReport when the maker's init runs, so
  // the tee goes in after it (a second call is a no-op).
  error_dump_install(M);
}

// Whether the pending mruby exception is the game ending on purpose rather than
// failing: `exit` raises SystemExit, which mruby tags with MRB_EXC_EXIT. Both
// built-in title screens offer a Shutdown entry that calls it, and RMXP's own
// Interpreter uses it to abort a runaway common event.
//
// It is checked before every report because SystemExit is an Exception, not a
// StandardError, so none of the runtime's own `rescue` clauses stop it: picking
// Shutdown reached the top of the frame loop and printed a full crash report,
// telling a player who had just quit that the engine had died and asking them
// to file a bug (which is how this was found).
//
// True when that is what is pending, with the status `exit` was given written
// to *status (EXIT_SUCCESS for a plain `exit`); false for a real error, and for
// no exception at all.
static bool pending_exit(mrb_state* M, int* status) {
  if (M->exc == nullptr || !MRB_EXC_EXIT_P(M->exc))
    return false;
  // `exit` stores the status it was given in the exception's @status ivar
  // (mruby-exit's mrb_iv_set with MRB_IVSYM(status), i.e. "@status"). Read it
  // directly rather than through MRB_EXC_EXIT_STATUS, whose mrb_as_int would
  // raise on a hand-raised SystemExit carrying something else -- while an
  // exception is already pending.
  const mrb_value v =
      mrb_iv_get(M, mrb_obj_value(M->exc), mrb_intern_lit(M, "@status"));
  *status = mrb_integer_p(v) ? static_cast<int>(mrb_integer(v)) : EXIT_SUCCESS;
  return true;
}

// Report an mruby exception and bail out of main(). Preferred over ng-log's
// CHECK: it reports the actual mruby error detail, and under Emscripten
// ng-log's fatal path traps anyway (it formats through std::ios callbacks that
// don't survive the wasm function-pointer table), while error_dump_report goes
// through plain stdio, which also reaches the browser console.
//
// The report is the copy-pasteable block described in include/error_dump.hxx --
// the exception, its backtrace, this build and the runtime log leading up to it
// -- so a player can hand a bug report over without a terminal. `where` is
// stringised from the failing line, since these sites are otherwise
// indistinguishable in a report.
#define CHECK_NO_EXC_STR2(x) #x
#define CHECK_NO_EXC_STR(x) CHECK_NO_EXC_STR2(x)
#define CHECK_NO_EXC(M)                                                 \
  do {                                                                  \
    if ((M)->exc) {                                                     \
      error_dump_report(M, "src/main.cxx:" CHECK_NO_EXC_STR(__LINE__)); \
      return EXIT_FAILURE;                                              \
    }                                                                   \
  } while (0)

#ifdef __EMSCRIPTEN__
// Makes the canvas the size a project's own files gave RGSS::Graphics while its
// boot class was constructed (nothing after an exception).
static void em_size_to_project(mrb_state* M, const char* name) {
  if (M->exc || !em_set_resolution)
    return;
  const mrb_value graphics = mrb_obj_value(
      mrb_module_get_under(M, mrb_module_get(M, "RGSS"), "Graphics"));
  const mrb_int w = mrb_fixnum(mrb_funcall(M, graphics, "width", 0));
  const mrb_int h = mrb_fixnum(mrb_funcall(M, graphics, "height", 0));
  if (w <= 0 || h <= 0)
    return;
  em_set_resolution(static_cast<int32_t>(w), static_cast<int32_t>(h));
  LOG(INFO) << name << ": display sized to " << w << "x" << h;
}

// Construct the game object from whatever now lives under /game and hand a
// per-frame callback to the browser. Exported so the shell page's loader can
// call it (via Module.ccall) after unzipping an RPG2k/XP project into the
// virtual filesystem. Returns 0 on success, 1 when no recognisable game is
// present or its construction raised a Ruby exception. Safe to call only once:
// once a game is running the browser owns the frame loop.
static int rpg_start_game_impl(void) {
  mrb_state* M = em_mrb.get();
  if (M == nullptr)
    return 1;
  // What the construction leaves in the GC arena is kept by the registered
  // game_obj; the arena entries would hold the rest for the whole session.
  const int boot_ai = mrb_gc_arena_save(M);

  const fs::path game_dir_path = "/game";
  const GameKind kind = detect_game_kind(game_dir_path);
  // Deferred per-maker gem init (see that section above): the browser only
  // learns which maker a project is once its loader unzips one in here, well
  // after main() already opened mruby with just the shared gems.
  init_maker_gem(M, kind);
  mrb_value game_obj = mrb_nil_value();
  // Which maker was detected is recorded for the crash report before the
  // runtime is built, so a report from a failed construction still says what
  // the engine thought it was loading.
  switch (kind) {
    case GameKind::kRpg2k:
      error_dump_set_context("project", "RPG Maker 2000/2003 (RPG_RT.ldb)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "RPG2k"), 1, &em_args);
      break;
    case GameKind::kRpgVx:
      error_dump_set_context("project", "RPG Maker VX / VX Ace");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "RPGVX"), 1, &em_args);
      break;
    case GameKind::kRpgXp:
      // RPG Maker XP renders at 640x480. Native main() sizes the display from
      // --game_dir before creating it, but in the browser no project exists
      // yet at that point (the page's loader mounts one here, later), so the
      // display was created at the 320x240 default. Resize it now, before the
      // runtime builds any screen-sized object: with a 320x240 canvas the XP
      // scenes draw off the edge -- the title's command window lands past the
      // bottom and its centred text past the right. The canvas
      // follows the new resolution (the SDL window is resized with it) and
      // the page rescales it from there; the browser display is never zoomed,
      // see main() below.
      if (em_set_resolution) {
        em_set_resolution(RPGXP_WIDTH, RPGXP_HEIGHT);
        LOG(INFO) << "RPGXP: display sized to " << RPGXP_WIDTH << "x"
                  << RPGXP_HEIGHT;
      }
      error_dump_set_context("project", "RPG Maker XP (Game.ini)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "RPGXP"), 1, &em_args);
      break;
    case GameKind::kMz:
      // RPG Maker MZ: a JavaScript project (js/rmmz_core.js +
      // data/System.json). Mirrors MZ::REQUIRED_MARKERS. MZ shares MV's
      // embedded JS host but ships PIXI v5 (WebGL-only); the WebGL backend it
      // needs is not built yet, so this reports the pending state instead of
      // the "no project found" error below (see mruby-mvjs/mrblib/mz.rb).
      error_dump_set_context("project", "RPG Maker MZ (js/rmmz_core.js)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "MZ"), 1, &em_args);
      break;
    case GameKind::kMv:
      // RPG Maker MV: a JavaScript project (js/rpg_core.js + data/System.json).
      // Mirrors MV::REQUIRED_MARKERS; the embedded JS host runs the game's own
      // scripts (see mruby-mvjs). Lets the shell loader run MV projects too.
      error_dump_set_context("project", "RPG Maker MV (js/rpg_core.js)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "MV"), 1, &em_args);
      break;
    case GameKind::kTyrano: {
      // TyranoScript: a JavaScript visual novel (tyrano/tyrano.js +
      // index.html). Shares MV's embedded JavaScript host (jQuery/DOM shim,
      // frame pump, presentation and input/audio bridge); game/plugin
      // compatibility is still being brought up.
      error_dump_set_context("project", "TyranoScript (tyrano/tyrano.js)");
      const mrb_value dir = mrb_str_new_cstr(M, game_dir_path.string().c_str());
      game_obj = mrb_obj_new(M, mrb_class_get(M, "Tyrano"), 1, &dir);
      em_size_to_project(M, "Tyrano");
      break;
    }
    case GameKind::kWolf:
      // WOLF RPG Editor: unlike XP/VX above, its screen size is a per-project
      // Game.dat setting rather than a fixed constant, so it cannot be sized
      // before construction the way those are; resize the canvas after
      // WolfRPG#initialize has read it, once construction has not raised.
      error_dump_set_context("project",
                             "WOLF RPG Editor (Data/BasicData/Game.dat)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "WolfRPG"), 1, &em_args);
      em_size_to_project(M, "WolfRPG");
      break;
    case GameKind::kRpgU2u:
      // RPG Maker U2U: like Wolf above, the screen size comes from the
      // project's own System.json, so resize after construction.
      error_dump_set_context("project", "RPG Maker U2U (game.rmu2uproject)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "RPGU2U"), 1, &em_args);
      em_size_to_project(M, "RPGU2U");
      break;
    case GameKind::kRenpy:
      // Ren'Py: the screen size comes from the project's own options.rpy
      // (config.screen_width/height), so resize after construction the way
      // the Wolf/U2U branches do.
      error_dump_set_context("project", "Ren'Py (game/*.rpy)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "RenpyVN"), 1, &em_args);
      em_size_to_project(M, "RenpyVN");
      break;
    case GameKind::kNscr:
      // NScripter: the screen size comes from the script's first line.
      error_dump_set_context("project", "NScripter (0.txt / nscript.dat)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "NScripter"), 1, &em_args);
      em_size_to_project(M, "NScripter");
      break;
    case GameKind::kDante98:
      error_dump_set_context("project", "RPG Tsukuru Dante98 / Dante98 II");
      if (em_set_resolution)
        em_set_resolution(core::kScreenW, core::kScreenH);
      game_obj = mrb_obj_new(M, mrb_class_get(M, "Dante98"), 1, &em_args);
      break;
    case GameKind::kUnknown:
      LOG(ERROR)
          << "No RPG2k (RPG_RT.ldb), RPG XP (Game.ini), RPG Maker VX / VX "
             "Ace (Data/System.rvdata[2]), RPG Maker MV "
             "(js/rpg_core.js + data/System.json), RPG Maker MZ "
             "(js/rmmz_core.js + data/System.json), WOLF RPG Editor "
             "(Data/BasicData/Game.dat), RPG Maker U2U "
             "(game.rmu2uproject), Ren'Py (game/*.rpy), NScripter (0.txt / "
             "nscript.dat), TyranoScript "
             "(tyrano/tyrano.js + index.html) or RPG Tsukuru Dante98 "
             "(PLAYER.DAT) project found under /game";
      return 1;
  }
  if (M->exc) {
    error_dump_report(M, "loading the project");
    return 1;
  }

  // Keep the game reachable from the GC and capture handles by value so the
  // callback stays valid after this function returns. simulate_infinite_loop=0
  // so control returns cleanly to the JS caller instead of unwinding the stack.
  mrb_gc_register(M, game_obj);
  mrb_gc_arena_restore(M, boot_ai);
  // The mrbbc collector runs only inside a run (see main() below), so each
  // frame is one; an error or exit comes out of it rather than in M->exc.
  static mrb_state* frame_state;
  static mrb_value frame_game;
  frame_state = M;
  frame_game = game_obj;
  em_frames_stopped = false;
  main_loop_ = []() {
    MrbbcCallError run_error{};
    mrb_value run_value = mrb_nil_value();
    const int run = mrbbc_run_status(
        [](mrb_value* ret) {
          // mrb_funcall leaves its result in the GC arena (HOST_ARENA).
          const int ai = mrb_gc_arena_save(frame_state);
          mrb_funcall(frame_state, frame_game, "main_loop", 0);
          mrb_gc_arena_restore(frame_state, ai);
          *ret = mrb_nil_value();
        },
        &run_value, &run_error);
    if (run == MRBBC_RUN_OK)
      return;
    if (run == MRBBC_RUN_EXIT)
      LOG(INFO) << "The game exited (status " << mrbbc_run_exit_status()
                << ").";
    else
      LOG(ERROR) << "mrbbc: " << run_error.message << " (" << run_error.kind
                 << ")";
    em_frames_stopped = true;
  };
  // fps=60 (rather than 0/vsync) makes Emscripten pace calls itself via a
  // non-blocking setTimeout-style schedule instead of requestAnimationFrame.
  // On a >60Hz display, rAF would call main_loop more often than the game
  // logic wants to run, and mruby-rgss/src/lib.cxx's frame-pacing block would
  // then have to eat the difference -- which it does by *not* blocking under
  // Emscripten (see there), so those extra calls would otherwise do nothing
  // but burn CPU well past the point of feeling wasteful. Throttling the
  // calls themselves keeps the loop at the intended 60fps either way, and
  // setTimeout yields back to the browser between calls, which is what keeps
  // the single JS thread free to service the Web Audio callback and avoid
  // audio glitches/delay.
  // The page runs the frames (src/mrbbc_page.js): each through a promising
  // export, so a fiber the frame resumes can suspend (mrbrt_jspi.js).
  EM_ASM({ Module['rpgStartFrames'](); });
  return 0;
}

// The status of the last start, also an export of its own: an Asyncify
// build's fiber switch leaves the call that started it with no value.
static int em_start_status = 1;
extern "C" EMSCRIPTEN_KEEPALIVE int rpg_start_game(void) {
  em_start_status = rpg_start_game_impl();
  return em_start_status;
}
extern "C" EMSCRIPTEN_KEEPALIVE int rpg_start_status(void) {
  return em_start_status;
}

// One frame for the page's loop, and whether the game has stopped since. The
// answers are exports of their own: an Asyncify build's switch unwinds the
// call that started it, which then returns no value to the page.
extern "C" EMSCRIPTEN_KEEPALIVE void rpg_frame(void) {
  if (!em_frames_stopped)
    main_loop();
}
extern "C" EMSCRIPTEN_KEEPALIVE int rpg_frame_stopped(void) {
  return em_frames_stopped ? 1 : 0;
}
#endif

// The value RGSS_SCRIPT_HOST asks for. The script host is on by default, so the
// variable is an opt-out and only these spellings mean "off" -- the same list
// RPGXP::ScriptHost::DISABLED_VALUES holds on the Ruby side (empty, unset or
// anything else leaves the host on).
static bool script_host_env_enabled(const std::string& value) {
  return !(value == "0" || value == "false" || value == "off" || value == "no");
}

// Every flag below is debugging or CI-automation tooling: a profiler, a
// terminal log/stats overlay, headless input-injection ("drive the game as if
// testing it") and the render/audio/error-report self-probes. None of it
// should be reachable against a released game -- one launched with neither
// Game.ini's own Test=1 nor an explicit --test_play -- no matter what is on
// its command line, so this resets each one to its default and says why
// whenever the run asked for it anyway. --rgss_script_host is deliberately
// not touched: it is not a debug feature but the only way an RGSS game runs
// at all.
//
// --rpg2k_map_editor/--rpg2k_chipset_editor/--rpg2k_preview_animation are
// ALSO deliberately not touched, unlike every other flag here: a released
// game exposes them to nobody regardless (they only run once *some* CLI flag
// already launched them, same as --test_play itself would have to be), so
// the redundant --test_play a developer would otherwise have to keep retyping
// alongside them protects against nothing --test_play doesn't already cover
// on its own. The interactive path into the same tools -- pressing F9 during
// a normal play session -- stays fully gated on Scene::Map#try_open_debug_menu
// reading RPG2k#test_play, unaffected by this.
static void disable_non_test_play_flags() {
  auto reset_bool = [](bool& flag, const char* name) {
    if (flag) {
      LOG(ERROR) << "--" << name
                 << " is test-play-only tooling; ignoring outside test play "
                    "(no Game.ini [Game] Test=1 and no --test_play)";
      flag = false;
    }
  };
  auto reset_int = [](auto& flag, const char* name) {
    if (flag != 0) {
      LOG(ERROR) << "--" << name
                 << " is test-play-only tooling; ignoring outside test play "
                    "(no Game.ini [Game] Test=1 and no --test_play)";
      flag = 0;
    }
  };
  auto reset_string = [](std::string& flag, const char* name) {
    if (!flag.empty()) {
      LOG(ERROR) << "--" << name
                 << " is test-play-only tooling; ignoring outside test play "
                    "(no Game.ini [Game] Test=1 and no --test_play)";
      flag.clear();
    }
  };

  reset_bool(FLAGS_rpg2k_new_game, "rpg2k_new_game");
  reset_bool(FLAGS_rpg2k_continue, "rpg2k_continue");
  reset_int(FLAGS_rpg2k_preview_map, "rpg2k_preview_map");
  reset_int(FLAGS_rpg2k_battle_troop, "rpg2k_battle_troop");
  reset_bool(FLAGS_rpg2k_battle_play, "rpg2k_battle_play");
  reset_bool(FLAGS_rpg2k_release_map_view, "rpg2k_release_map_view");
  reset_string(FLAGS_rpg2k_view_test, "rpg2k_view_test");
  reset_int(FLAGS_rpg2k_walk_test, "rpg2k_walk_test");
  reset_bool(FLAGS_rgss_host_new_game, "rgss_host_new_game");
  reset_bool(FLAGS_rgss_host_move_test, "rgss_host_move_test");
  reset_bool(FLAGS_rgss_host_menu_test, "rgss_host_menu_test");
  reset_bool(FLAGS_rgss_host_battle_test, "rgss_host_battle_test");
  reset_bool(FLAGS_rgss_host_save_test, "rgss_host_save_test");
  reset_int(FLAGS_rgss_random_seed, "rgss_random_seed");
  reset_bool(FLAGS_renpy_start, "renpy_start");
  reset_bool(FLAGS_renpy_choice_test, "renpy_choice_test");
  reset_bool(FLAGS_renpy_continue_test, "renpy_continue_test");
  reset_bool(FLAGS_nscr_auto_test, "nscr_auto_test");
  reset_bool(FLAGS_mv_new_game, "mv_new_game");
  reset_int(FLAGS_mv_battle_test, "mv_battle_test");
  reset_bool(FLAGS_mv_move_test, "mv_move_test");
  reset_int(FLAGS_move_settle_max_frames, "move_settle_max_frames");
  reset_bool(FLAGS_mv_message_test, "mv_message_test");
  reset_bool(FLAGS_mv_menu_test, "mv_menu_test");
  reset_bool(FLAGS_mv_save_test, "mv_save_test");
  reset_bool(FLAGS_mv_audio_test, "mv_audio_test");
  reset_string(FLAGS_mv_screenshot, "mv_screenshot");
  reset_string(FLAGS_dante98_screenshot, "dante98_screenshot");
  reset_string(FLAGS_dante98_keys, "dante98_keys");
  reset_bool(FLAGS_no_render_wait, "no_render_wait");
  reset_bool(FLAGS_mz_new_game, "mz_new_game");
  reset_bool(FLAGS_mz_move_test, "mz_move_test");
  reset_bool(FLAGS_mz_audio_test, "mz_audio_test");
  reset_bool(FLAGS_mz_message_test, "mz_message_test");
  reset_bool(FLAGS_mz_animation_test, "mz_animation_test");
  reset_bool(FLAGS_mz_equip_test, "mz_equip_test");
  reset_bool(FLAGS_mz_message_play, "mz_message_play");
  reset_bool(FLAGS_mz_shop_test, "mz_shop_test");
  reset_bool(FLAGS_mz_encounter_test, "mz_encounter_test");
  reset_bool(FLAGS_mz_common_event_test, "mz_common_event_test");
  reset_bool(FLAGS_mz_transfer_test, "mz_transfer_test");
  reset_bool(FLAGS_mz_menu_test, "mz_menu_test");
  reset_bool(FLAGS_mz_menu_play, "mz_menu_play");
  reset_bool(FLAGS_mz_save_test, "mz_save_test");
  reset_int(FLAGS_mz_battle_test, "mz_battle_test");
  reset_bool(FLAGS_mz_battle_play, "mz_battle_play");
  reset_string(FLAGS_mz_screenshot, "mz_screenshot");
  reset_bool(FLAGS_rgss_effect_probe, "rgss_effect_probe");
  reset_bool(FLAGS_rgss_audio_probe, "rgss_audio_probe");
  reset_bool(FLAGS_error_dump_probe, "error_dump_probe");
  reset_bool(FLAGS_profile, "profile");
  reset_string(FLAGS_profile_trace, "profile_trace");

  // --term_console/--term_stats default to *on*, but only have any effect
  // once a terminal backend (--sixel/--iterm) is active; only warn when that
  // is actually the case, so an ordinary SDL-window launch stays quiet.
  if ((FLAGS_sixel || FLAGS_iterm) && (FLAGS_term_console || FLAGS_term_stats))
    LOG(ERROR) << "--term_console/--term_stats are test-play-only tooling; "
                  "disabled outside test play (no Game.ini [Game] Test=1 and "
                  "no --test_play)";
  FLAGS_term_console = false;
  FLAGS_term_stats = false;
}

#ifdef __ANDROID__
static void* android_stderr_bridge_thread(void* arg) {
  const int read_fd = *static_cast<int*>(arg);
  delete static_cast<int*>(arg);
  FILE* in = fdopen(read_fd, "r");
  if (!in)
    return nullptr;
  char* line = nullptr;
  size_t cap = 0;
  while (getline(&line, &cap, in) != -1) {
    const size_t len = strlen(line);
    if (len && line[len - 1] == '\n')
      line[len - 1] = '\0';
    __android_log_write(ANDROID_LOG_INFO, "RPG2K", line);
  }
  free(line);
  fclose(in);
  return nullptr;
}

static void android_stderr_bridge_install() {
  int fds[2];
  if (pipe(fds) != 0)
    return;
  auto* read_fd = new int(fds[0]);
  pthread_t thread;
  if (pthread_create(&thread, nullptr, android_stderr_bridge_thread, read_fd) !=
      0) {
    delete read_fd;
    close(fds[0]);
    close(fds[1]);
    return;
  }
  pthread_detach(thread);
  dup2(fds[1], STDERR_FILENO);
  close(fds[1]);
}
#endif

int main(int argc, char** argv) {
  // The menu relaunches this command line per game, so keep it as given: the
  // gflags parse below works on a copy.
  [[maybe_unused]] const int original_argc = argc;
  [[maybe_unused]] char** const original_argv = argv;
#ifdef __ANDROID__
  android_stderr_bridge_install();
#endif
  // Seed the script-host flag from the environment *before* parsing, so an
  // explicit --rgss_script_host on the command line still wins. The variable is
  // the documented opt-out and this mruby build has no ENV for the Ruby side to
  // read, so the native runtime resolves it and hands Ruby the answer as the
  // RGSS_SCRIPT_HOST constant below.
  if (const char* host_env = std::getenv("RGSS_SCRIPT_HOST"))
    if (*host_env != '\0')
      FLAGS_rgss_script_host = script_host_env_enabled(host_env);

  // Parse a copy, not argv itself. ParseCommandLineFlags's remove_flags=true
  // fixup (3rd/gflags/src/gflags.cc) does `(*argv)[first_nonopt-1] =
  // (*argv)[0]` to compact flags out of the array in place -- duplicating
  // argv[0]'s pointer into a later slot rather than shifting every element.
  // Harmless wherever argv came from the OS/libc, which never frees it, but
  // fatal on Android: SDL's own JNI glue synthesizes this argv from Java
  // (nativeRunMain, 3rd/SDL/src/core/android/SDL_android.c) and frees every
  // element itself once main() returns, still counting up to its own
  // original (larger) argc -- so it frees that duplicated pointer twice.
  // Confirmed with AddressSanitizer on a real device (double-free, both
  // stacks landing on this exact SDL_strdup/SDL_free pair) after
  // the android-smoke investigation had chased
  // Scudo's downstream, much-later abort through several false leads
  // (an audio backend race, a report-file write) that never survived
  // testing. The copy's backing storage outlives this function (a local
  // std::vector, not touched again after this block), so nothing downstream
  // needs to change.
  std::vector<char*> argv_copy(argv,
                               argv + argc + 1);  // + argv[argc] == nullptr
  int parse_argc = argc;
  char** parse_argv = argv_copy.data();
  gflags::ParseCommandLineFlags(&parse_argc, &parse_argv, true);
  argc = parse_argc;
  argv = parse_argv;
#ifdef RPG_GAME_MENU
  // No game named: a terminal user gets the game menu, unless the current
  // directory is a game itself, which starts as before. Without a terminal
  // (a script, CI) the run keeps its old behaviour.
  if (FLAGS_game_dir.empty() && isatty(STDIN_FILENO)) {
    std::error_code ec;
    const fs::path cwd = fs::current_path(ec);
    if (!FLAGS_games_dir.empty() || detect_game_kind(cwd) == GameKind::kUnknown)
      return run_game_menu(
          original_argc, original_argv,
          FLAGS_games_dir.empty() ? cwd : fs::absolute(FLAGS_games_dir));
  }
#endif
  if (FLAGS_game_dir.empty()) {
#ifdef __EMSCRIPTEN__
    // A game directory is baked into the virtual filesystem at /game (see the
    // WASM_GAME_DIR option in CMakeLists.txt).
    FLAGS_game_dir = "/game";
#else
    FLAGS_game_dir = fs::current_path();
#endif
  }
  // Resolve it to an absolute path before anything reads it. Everything
  // downstream treats the game directory as a base -- the data loaders, the
  // asset search, the archive, the GAME_DIR constant handed to Ruby -- and the
  // chdir below would otherwise pull a relative one out from under them.
  {
    std::error_code ec;
    const fs::path absolute = fs::absolute(FLAGS_game_dir, ec);
    if (!ec)
      FLAGS_game_dir = absolute.lexically_normal().string();
  }
  nglog::InitializeLogging(argv[0]);
  // Before error_dump_install below tees $stderr through RGSS::ErrorReport,
  // so the very first buffered line already reaches ng-log too. See
  // include/terminal.hxx's "Stderr log bridge" section.
  log_bridge_install();

  // Whether this run is a Test Play launch: either the project's own
  // Game.ini says so (the RPG Maker editors' own signal, for 2000/2003, XP
  // and VX/VX Ace projects) or --test_play was passed explicitly (the only
  // signal available for MV/MZ projects, which carry no Game.ini, and for CI).
  // A released game launched plainly has neither, so the debugging and
  // CI-automation flags below all stay off for it regardless of what else is
  // on the command line.
  const bool is_test_mode =
      FLAGS_test_play || game_ini_test_flag(FLAGS_game_dir);
  if (!is_test_mode)
    disable_non_test_play_flags();

#ifdef __EMSCRIPTEN__
  // The page has no terminal and no log file anyone can reach: ng-log's files
  // land in the in-memory filesystem and vanish with the tab. Its on-screen log
  // panel mirrors stdout/stderr (Module.print / printErr in src/shell.html),
  // and ng-log only writes ERROR and above there by default -- which hid the
  // warnings that explain a *silent* failure, a page built without the MIDI
  // patch set being the one that cost the most to diagnose. Mirror warnings
  // too, so the page says why rather than just going quiet.
  nglog::SetStderrLogging(nglog::NGLOG_WARNING);
#endif

  // RPG Maker XP projects render at 640x480 and VX / VX Ace ones at 544x416
  // (RPG2000/MV use 320x240). When the window size was not overridden on the
  // command line, size the canvas to the detected maker's resolution so its
  // title and maps fill the screen. Detection mirrors the game-class dispatch
  // below: VX first (its archives, .rgss2a / .rgss3a, are *not* XP markers),
  // then Game.ini plus either a loose Data/System.rxdata or an XP archive,
  // since a packed release ships no loose Data/ folder.
  const bool xp_game = is_xp_game(FLAGS_game_dir);
  const bool vx_game = is_rpgvx_game(FLAGS_game_dir);
  // Left true only when neither --width nor --height was given: a WOLF RPG
  // Editor project's screen size is a per-project Game.dat setting, not one
  // of the fixed constants XP/VX use above, so it cannot be known this early
  // (before mruby has parsed anything) -- the game_obj construction below
  // resizes the display for real once WolfRPG#initialize has read Game.dat,
  // gated on this same flag so an explicit --width/--height still wins.
  bool size_flags_default = false;
  {
    gflags::CommandLineFlagInfo w_info, h_info;
    gflags::GetCommandLineFlagInfo("width", &w_info);
    gflags::GetCommandLineFlagInfo("height", &h_info);
    size_flags_default = w_info.is_default && h_info.is_default;
    if (size_flags_default) {
      if (xp_game) {
        FLAGS_width = RPGXP_WIDTH;
        FLAGS_height = RPGXP_HEIGHT;
      } else if (vx_game) {
        FLAGS_width = RPGVX_WIDTH;
        FLAGS_height = RPGVX_HEIGHT;
      }
    }
    // The PC-98's screen, whatever the flags say: the engine fills it.
    if (detect_game_kind(FLAGS_game_dir) == GameKind::kDante98) {
      if (!size_flags_default)
        LOG(WARNING) << "Dante98 games run at " << core::kScreenW << "x"
                     << core::kScreenH << "; --width/--height ignored";
      FLAGS_width = core::kScreenW;
      FLAGS_height = core::kScreenH;
    }
  }

  // Where the engine was launched from, captured before the chdir below: the
  // font search's relative fallback is resolved against it (init_default_font).
  std::string launch_dir;
  {
    std::error_code ec;
    const fs::path cwd = fs::current_path(ec);
    if (!ec)
      launch_dir = cwd.string();
  }

  // Run an RGSS game from its own directory, as the runtime it imitates does.
  //
  // A game's own scripts do relative file I/O and nothing tells them where they
  // are: the stock Scene_Save writes `File.open("Save1.rxdata", "wb")` and the
  // stock Scene_Title asks `FileTest.exist?("Save1.rxdata")` -- bare names,
  // resolved against the working directory. RGSS104E.dll never has to think
  // about it because Game.exe is launched from the game's folder, so that
  // directory *is* the game's. This engine is launched from anywhere with
  // --game_dir pointing elsewhere, so without this every game's saves land in
  // one shared place; scripts/rpgxp/boot_check.bash caught the consequence when
  // Pray for You's own title screen offered Continue on the strength of the
  // editor test bed's save file, read it as its own and died on the mismatch
  // (docs/rpgxp-rgss-api-gap.md, gap 0j). Two games overwriting each other's
  // progress is the same bug with a player in the chair.
  //
  // The RGSS makers only. The MV/MZ smokes write screenshots to paths relative
  // to wherever they were invoked, and an LCF game's saves are written by this
  // engine's own code against the game directory already, so neither needs it
  // and both would be disturbed by it.
  if (xp_game || vx_game) {
    std::error_code ec;
    fs::current_path(fs::path(FLAGS_game_dir), ec);
    if (ec)
      LOG(WARNING) << "could not run from the game directory '"
                   << FLAGS_game_dir << "': " << ec.message()
                   << "; the game's saves will land in the working directory "
                      "instead, where another game may find them";
  }

  // Everything a crash report should say about this run but cannot work out
  // for itself. Recorded before anything can fail, so even a failure during
  // start-up carries it (see include/error_dump.hxx).
  error_dump_set_context("game dir", FLAGS_game_dir);
  // Where relative paths in this run resolve — the game's own directory for an
  // RGSS boot (see the chdir above), which is also where its saves and this
  // report land, so a report can be found rather than guessed at.
  {
    std::error_code ec;
    const fs::path cwd = fs::current_path(ec);
    if (!ec)
      error_dump_set_context("working dir", cwd.string());
  }
  error_dump_set_context("screen", std::to_string(FLAGS_width) + "x" +
                                       std::to_string(FLAGS_height));
  error_dump_set_context("display backend", FLAGS_sixel   ? "sixel terminal"
                                            : FLAGS_iterm ? "iTerm2 terminal"
                                                          : "SDL window");

  // Configure profiling before mruby is opened so the allocator hook, if it is
  // installed below, sees the right enabled state from its first call. A
  // requested trace implies profiling.
  const bool profiling = FLAGS_profile || !FLAGS_profile_trace.empty();
  profiler_configure(profiling, FLAGS_profile_interval_ms);
  if (!FLAGS_profile_trace.empty())
    profiler_trace_start(FLAGS_profile_trace.c_str());

  CHECK(!(FLAGS_sixel && FLAGS_iterm))
      << "--sixel and --iterm are mutually exclusive; pick one terminal "
         "backend";

  terminal_set_stats(FLAGS_term_stats);

  // The log console mirrors ng-log output on the alternate screen while a
  // terminal backend paints the game there; without it, ng-log's stderr writes
  // would scribble over the image.  Configure it always (harmless for the SDL
  // path, whose encoder never runs), but only install the sink and stop routing
  // messages to stderr when such a backend is actually active and the console
  // is enabled.
  const bool terminal_backend = FLAGS_sixel || FLAGS_iterm;
  terminal_set_console(FLAGS_term_console, FLAGS_term_console_lines);
  if (terminal_backend && FLAGS_term_console) {
    log_console_install();
    // Keep stderr clean so messages land only in the on-screen console; FATAL
    // still prints (it aborts and restores the terminal anyway).
    nglog::SetStderrLogging(nglog::NGLOG_FATAL);
  }

  RgssOwnDisplay* display = nullptr;
  // The backend's own way to change the game's resolution, which a maker may
  // ask for once its project is read (XP, WOLF).
  void (*set_resolution)(int32_t, int32_t) = nullptr;
  if (FLAGS_sixel) {
    display =
        sixel_display_create(FLAGS_width, FLAGS_height, FLAGS_sixel_scale);
    CHECK(display);
    set_resolution = terminal_display_set_resolution;
  } else if (FLAGS_iterm) {
    display =
        iterm_display_create(FLAGS_width, FLAGS_height, FLAGS_iterm_scale);
    CHECK(display);
    set_resolution = terminal_display_set_resolution;
  } else {
    // RPG2000/2003, XP, VX(Ace) and MV all draw through the own compositor
    // into a texture the SDL software renderer presents (SDL_RENDERER_SOFTWARE,
    // except on Android, which wants the GPU present path, see below); only
    // MZ's WebGL backend needs a real GL context, and that is a wholly separate
    // off-screen EGL context in mruby-mvjs/src/mvgl.cxx, never this window.
    // SDL_HINT_RENDER_DRIVER alone is not enough on SDL3 (reached here via
    // sdl2-compat): the software renderer still calls SDL_GetWindowSurface()
    // to present, and that call spins up its own *second*, GPU-accelerated
    // companion renderer via SDL_CreateWindowTexture -- ignoring the driver
    // hint above -- which tries "opengl" first and crashed with a fatal
    // X_GLXMakeCurrent (GLXBadContext) error on an X server with no working
    // GLX. SDL_HINT_FRAMEBUFFER_ACCELERATION=0 turns that companion renderer
    // off, so SDL_GetWindowSurface() falls back to a plain CPU blit instead --
    // see issue #449.
    //
    // That "plain CPU blit" only exists where the video backend implements a
    // window framebuffer of its own (X11 has the XImage/MIT-SHM path, Wayland
    // the wl_shm one, and Emscripten its canvas one). SDL3's Cocoa backend has
    // none: SDL_GetWindowSurface() there can *only* go through
    // SDL_CreateWindowTexture, so switching the companion renderer off leaves
    // it with nothing and the software renderer fails to come up at all
    // ("Window framebuffer support not available"), taking the CHECK below and
    // the whole process with it. Keep the #449 workaround off macOS.
    //
    // Android has the identical gap (confirmed on-device, arm64-v8a):
    // src/video/android/ never implements CreateWindowFramebuffer, so
    // SDL_CreateWindowTexture is the *only* window-framebuffer path there too
    // -- there is no XImage/wl_shm-style native one to fall back to. Keep the
    // #449 workaround off Android for the same reason it is already off
    // macOS.
    //
    // Android also skips the software-driver hint: its window asks for the
    // accelerated renderer (src/sdl_display.cxx; the software present path
    // measured ~63ms a frame on-device), and that request must not be steered
    // back to the software driver by this hint.
#ifndef __ANDROID__
    SDL_SetHint(SDL_HINT_RENDER_DRIVER, "software");
#endif
#if !defined(__APPLE__) && !defined(__ANDROID__)
    SDL_SetHint(SDL_HINT_FRAMEBUFFER_ACCELERATION, "0");
#endif
    // A 640x480 (XP) window is already large, so present it 1:1; the smaller
    // 320x240 (RPG2000/MV) one is doubled to a comfortable size.
    //
    // Not in the browser: there the page does the zooming (src/shell.html sizes
    // the canvas in CSS, with image-rendering: pixelated for the same
    // nearest-neighbour look), so the canvas keeps the game's own resolution.
    // A zoomed window leaves the software renderer to stretch every frame on
    // the CPU and to hand the canvas four times the pixels at 2x -- work the
    // browser does for free.
#ifdef __EMSCRIPTEN__
    const int zoom = 1;
#else
    const int zoom = FLAGS_width >= 640 ? 1 : 2;
#endif
    display = sdl_display_create(FLAGS_width, FLAGS_height, zoom);
    CHECK(display);
    set_resolution = sdl_display_set_resolution;
    // Name the window: this one titles it for the run, and every maker's boot
    // replaces that with the loaded game's own title through
    // RGSS.window_title= (see include/terminal.hxx's "Window title bridge").
    window_title_install(sdl_display_window());
    // SDL is initialised by sdl_display_create above; install the keyboard
    // watch now so key events reach RGSS::Input.
    rgss_sdl_input_init();
    rgss_sdl_input_zoom(zoom);
#if defined(__ANDROID__) || defined(__EMSCRIPTEN__)
    // A phone and a browser tab have no other way to see the frame rate (the
    // engine's own --profile output goes to stderr). The browser measures its
    // CPU over the whole frame (wasm_frame_get_idle).
#ifdef __EMSCRIPTEN__
    sdl_display_show_perf(true, wasm_frame_get_idle);
#else
    sdl_display_show_perf(true, nullptr);
#endif
#endif
#ifdef __ANDROID__
    // The display exists now, so the pad can size itself off the resolution.
    rgss_vpad_overlay_init(FLAGS_width, FLAGS_height);
#endif
  }

  // Bring up audio for every backend (SDL_mixer initialises the SDL audio
  // subsystem itself, so this works under the terminal backends too).
  rgss_audio_init();

  // The video decoder behind RGSS.video_*: the browser's <video>, else FFmpeg
  // (a no-op in a build without it).
#ifdef __EMSCRIPTEN__
  wasm_video_install();
#else
  ffmpeg_video_install();
#endif
  gl_shader_install();

  // Zundamon message-window narration, opt-in: loading the VOICEVOX CORE
  // stack costs real disk IO and an ONNX Runtime session, so it only happens
  // when actually asked for. Needs rgss_audio_init above to have opened the
  // SDL_mixer device first -- src/voicevox_tts.cxx plays through it.
  if (FLAGS_zundamon_tts)
    rgss_tts_init(FLAGS_zundamon_tts_style, FLAGS_zundamon_tts_speed,
                  FLAGS_zundamon_tts_pitch, FLAGS_zundamon_tts_intonation,
                  FLAGS_zundamon_tts_volume);

  // Before any game runs, so the first window drawn already has its font.
  init_default_font(launch_dir);

#ifdef __EMSCRIPTEN__
  std::shared_ptr<mrb_state> mrb(mrb_open_core(), [](mrb_state*) {});
#else
  // mruby's allocator is the global mrb_basic_alloc_func override above. With
  // profiling on, register heap_allocf as the profiler's downstream and have
  // the override count through it; this must happen before mrb_open_core()
  // takes the first allocation.
  if (profiling)
    profiler_set_downstream_allocf(heap_allocf);
  g_alloc_through_profiler = profiling;
  // the mrbbc runtime's state lives as long as the process: nothing to close
  std::shared_ptr<mrb_state> mrb(mrb_open_core(), [](mrb_state*) {});
#endif
  mrb_state* M = mrb.get();
  CHECK_NO_EXC(M);
  // mrb_open_core() brings up mruby's own core classes only, none of this
  // project's gems: see "Deferred per-maker gem init" above for why. Every
  // maker still needs this shared set (RGSS, LCF, IO, ...); only the one
  // maker gem the detected game directory calls for is deferred further,
  // to just before that maker's class is actually looked up below.
  protect_gem_init(M, protect_body_shared);
  CHECK_NO_EXC(M);

  // Start tailing the runtime log now, so anything the game reports on its way
  // down is in the crash report — including whatever the boot itself logs.
  error_dump_install(M);

  rgss_set_display(M, display);

  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "GAME_DIR"),
                mrb_str_new_cstr(M, FLAGS_game_dir.c_str()));
#ifdef __EMSCRIPTEN__
  // The wine registry (used to locate the RTP) does not exist in the browser
  // filesystem, so leave RTP_DIR empty; games are expected to be self-contained
  // in the preloaded game directory.
  mrb_const_set(M, mrb_obj_value(M->object_class), mrb_intern_lit(M, "RTP_DIR"),
                mrb_str_new_cstr(M, ""));
#else
  // RPG_RT.ini's FullPackageFlag=1 marks a self-contained game; honour it by
  // clearing RTP_DIR so bitmap lookups never reach into the installed RTP.
  //
  // Each maker registers its RTP under its own key and lays it out differently,
  // so pick by project type: RPG Maker XP resolves
  // Software\Enterbrain\RGSS\RTP (whose tree is rooted at Graphics/ and Audio/,
  // matching the "Graphics/Titles/..." paths XP data stores), VX and VX Ace the
  // same shape under RGSS2 / RGSS3, and RPG2000/2003 under their own
  // Software\ASCII\RPG2000 / Software\Enterbrain\RPG2003
  // RuntimePackagePath keys, picked by the database's chunk 30 (see
  // rtp_path). Only the RPG2000 key was wired up before, so an XP project
  // could never find its RTP art and every asset fell back to a placeholder
  // (found while bringing up scripts/compare/rpgxp-wine.bash, which needs
  // both runtimes to draw the same pictures to be worth anything) -- and a
  // VX project still resolved the RPG2000 path, which can never hold its
  // assets.
  const fs::path game_dir = FLAGS_game_dir;
  const std::string rtp_dir =
      full_package_flag(game_dir) ? std::string()
      : is_xp_game(game_dir)      ? xp_rtp_path(game_dir).string()
      : is_rpgvx_game(game_dir)   ? vx_rtp_path(game_dir).string()
                                  : rtp_path(game_dir).string();
  mrb_const_set(M, mrb_obj_value(M->object_class), mrb_intern_lit(M, "RTP_DIR"),
                mrb_str_new_cstr(M, rtp_dir.c_str()));
#endif
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "TIMEOUT_MS"),
                mrb_fixnum_value(FLAGS_timeout_ms));
  // Whether this run is a Test Play launch (Game.ini's own Test=1, or
  // --test_play): the one native-side signal every maker's Ruby can consult,
  // the same way RPG2000/2003's own `TestPlay` launch word or MV/MZ's
  // `Utils.isOptionValid('test')` would.
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "TEST_PLAY"), mrb_bool_value(is_test_mode));
  // See --no_render_wait above: read once here, the same way TIMEOUT_MS is,
  // by RGSS::Graphics.update (mruby-rgss/src/lib.cxx) to skip its real-time
  // frame-pacing sleep.
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "NO_RENDER_WAIT"),
                mrb_bool_value(FLAGS_no_render_wait));
  // See --render_fps above: read once here, the same way NO_RENDER_WAIT is,
  // by RGSS::Graphics.update (mruby-rgss/src/lib.cxx) to decide which frames
  // actually reach the redraw.
  if (FLAGS_render_fps < 1 || FLAGS_render_fps > 60) {
    LOG(ERROR) << "--render_fps=" << FLAGS_render_fps
               << " is out of range; clamping to 1..60";
    FLAGS_render_fps = std::clamp(FLAGS_render_fps, 1, 60);
  }
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RENDER_FPS"),
                mrb_fixnum_value(FLAGS_render_fps));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RPG2K_NEW_GAME"),
                mrb_bool_value(FLAGS_rpg2k_new_game));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RPG2K_CONTINUE"),
                mrb_bool_value(FLAGS_rpg2k_continue));
  // --rpg2k_preview_map: the map id RPG2k#start_new_game (mruby-rpg2k) should
  // jump New Game to instead of the database's configured start position, or 0
  // when unset. See the flag's own definition above for the map-preview use
  // case.
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RPG2K_PREVIEW_MAP"),
                mrb_fixnum_value(FLAGS_rpg2k_preview_map));
  // --rpg2k_battle_troop: the troop id RPG2k#start_new_game (mruby-rpg2k)
  // should open a headless battle against once the map is up, or 0 when
  // unset. See the flag's own definition above.
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RPG2K_BATTLE_TROOP"),
                mrb_fixnum_value(FLAGS_rpg2k_battle_troop));
  // --rpg2k_battle_play: whether RPG2k#maybe_battle_play_test (mruby-rpg2k)
  // should tap confirm through the fight --rpg2k_battle_troop opened until it
  // resolves, logging the outcome as [RPG2k-BTLPLAY]. See the flag's own
  // definition above.
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RPG2K_BATTLE_PLAY"),
                mrb_bool_value(FLAGS_rpg2k_battle_play));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RPG2K_VIEW_TEST"),
                mrb_str_new_cstr(M, FLAGS_rpg2k_view_test.c_str()));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RPG2K_WALK_TEST"),
                mrb_fixnum_value(FLAGS_rpg2k_walk_test));
  if (FLAGS_rpg2k_release_map_view)
    mrb_const_set(M, mrb_obj_value(M->object_class),
                  mrb_intern_lit(M, "RPG2K_RELEASE_MAP_VIEW"),
                  mrb_true_value());
  // --rpg2k_map_editor / --rpg2k_chipset_editor / --rpg2k_preview_animation:
  // RPG2k#start_new_game opens the named debug tool once the map is up. See
  // each flag's own definition above.
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RPG2K_MAP_EDITOR"),
                mrb_bool_value(FLAGS_rpg2k_map_editor));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RPG2K_CHIPSET_EDITOR"),
                mrb_bool_value(FLAGS_rpg2k_chipset_editor));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RPG2K_PREVIEW_ANIMATION"),
                mrb_fixnum_value(FLAGS_rpg2k_preview_animation));
  // The screen size actually configured for this run -- FLAGS_width/height,
  // already finalized above (the XP/VX auto-detect override, if the command
  // line didn't set either flag itself). Scene::MapViewer reads this to fill
  // whatever window the user asked for rather than sitting in a fixed
  // 320x240 corner of it; see Scene::Base#screen_width's own comment for why
  // that's safe for a debug-only tool where real gameplay scenes can't do
  // the same.
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RPG2K_SCREEN_WIDTH"),
                mrb_fixnum_value(FLAGS_width));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RPG2K_SCREEN_HEIGHT"),
                mrb_fixnum_value(FLAGS_height));
  // Whether the RGSS script host runs the project's own scripts (the default)
  // or the built-in flow does. Resolved from --rgss_script_host and the
  // RGSS_SCRIPT_HOST environment variable above, because the Ruby side cannot
  // read the environment in this build (RPGXP::ScriptHost.enabled?).
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RGSS_SCRIPT_HOST"),
                mrb_bool_value(FLAGS_rgss_script_host));
  // Whether the script host taps confirm on the game's own title screen (see
  // RPGXP::ScriptHost.watch_frame).
  // The move and menu probes imply the confirm tap: both have to get onto a map
  // first, which means getting off the game's own title screen.
  mrb_const_set(
      M, mrb_obj_value(M->object_class),
      mrb_intern_lit(M, "RGSS_HOST_NEW_GAME"),
      mrb_bool_value(FLAGS_rgss_host_new_game || FLAGS_rgss_host_move_test ||
                     FLAGS_rgss_host_menu_test || FLAGS_rgss_host_battle_test ||
                     FLAGS_rgss_host_save_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RGSS_HOST_MOVE_TEST"),
                mrb_bool_value(FLAGS_rgss_host_move_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RGSS_HOST_MENU_TEST"),
                mrb_bool_value(FLAGS_rgss_host_menu_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RGSS_HOST_BATTLE_TEST"),
                mrb_bool_value(FLAGS_rgss_host_battle_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RGSS_HOST_SAVE_TEST"),
                mrb_bool_value(FLAGS_rgss_host_save_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RGSS_RANDOM_SEED"),
                mrb_fixnum_value(FLAGS_rgss_random_seed));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MV_SCREENSHOT"),
                mrb_str_new_cstr(M, FLAGS_mv_screenshot.c_str()));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "DANTE98_SCREENSHOT"),
                mrb_str_new_cstr(M, FLAGS_dante98_screenshot.c_str()));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "DANTE98_KEYS"),
                mrb_str_new_cstr(M, FLAGS_dante98_keys.c_str()));
  // --renpy_start: RenpyVN#initialize skips the title menu into `start`
  // when set, so a headless run reaches the first dialogue. See the flag's
  // own definition above.
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RENPY_START"),
                mrb_bool_value(FLAGS_renpy_start || FLAGS_renpy_choice_test));
  // --renpy_choice_test: RenpyVN::PlayScene taps confirm through dialogue
  // and picks the second menu entry, logging [RENPY-CHOICE-PLAY]. Implies
  // --renpy_start above. See the flag's own definition above.
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RENPY_CHOICE_TEST"),
                mrb_bool_value(FLAGS_renpy_choice_test));
  // --renpy_continue_test: RenpyVN#initialize boots straight into Continue,
  // restoring the save slot the last run wrote. See the flag's own
  // definition above.
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "RENPY_CONTINUE_TEST"),
                mrb_bool_value(FLAGS_renpy_continue_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "NSCR_AUTO_TEST"),
                mrb_bool_value(FLAGS_nscr_auto_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MV_NEW_GAME"),
                mrb_bool_value(FLAGS_mv_new_game));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MV_BATTLE_TEST"),
                mrb_fixnum_value(FLAGS_mv_battle_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MV_MOVE_TEST"),
                mrb_bool_value(FLAGS_mv_move_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MOVE_SETTLE_MAX_FRAMES_OVERRIDE"),
                mrb_fixnum_value(FLAGS_move_settle_max_frames));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MV_MESSAGE_TEST"),
                mrb_bool_value(FLAGS_mv_message_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MV_MENU_TEST"),
                mrb_bool_value(FLAGS_mv_menu_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MV_SAVE_TEST"),
                mrb_bool_value(FLAGS_mv_save_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MV_AUDIO_TEST"),
                mrb_bool_value(FLAGS_mv_audio_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_NEW_GAME"),
                mrb_bool_value(FLAGS_mz_new_game));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_MOVE_TEST"),
                mrb_bool_value(FLAGS_mz_move_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_AUDIO_TEST"),
                mrb_bool_value(FLAGS_mz_audio_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_MESSAGE_TEST"),
                mrb_bool_value(FLAGS_mz_message_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_ANIMATION_TEST"),
                mrb_bool_value(FLAGS_mz_animation_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_EQUIP_TEST"),
                mrb_bool_value(FLAGS_mz_equip_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_MESSAGE_PLAY"),
                mrb_bool_value(FLAGS_mz_message_play));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_SHOP_TEST"),
                mrb_bool_value(FLAGS_mz_shop_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_ENCOUNTER_TEST"),
                mrb_bool_value(FLAGS_mz_encounter_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_COMMON_EVENT_TEST"),
                mrb_bool_value(FLAGS_mz_common_event_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_TRANSFER_TEST"),
                mrb_bool_value(FLAGS_mz_transfer_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_MENU_TEST"),
                mrb_bool_value(FLAGS_mz_menu_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_MENU_PLAY"),
                mrb_bool_value(FLAGS_mz_menu_play));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_SAVE_TEST"),
                mrb_bool_value(FLAGS_mz_save_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_BATTLE_TEST"),
                mrb_fixnum_value(FLAGS_mz_battle_test));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_BATTLE_PLAY"),
                mrb_bool_value(FLAGS_mz_battle_play));
  mrb_const_set(M, mrb_obj_value(M->object_class),
                mrb_intern_lit(M, "MZ_SCREENSHOT"),
                mrb_str_new_cstr(M, FLAGS_mz_screenshot.c_str()));
  CHECK_NO_EXC(M);

  const mrb_value args = mrb_ary_new_capa(M, argc - 1);
  for (int i = 1; i < argc; ++i)
    mrb_ary_push(M, args, mrb_str_new_cstr(M, argv[i]));

  const fs::path game_dir_path = FLAGS_game_dir;

#ifdef __EMSCRIPTEN__
  // The browser owns the event loop and a project may not be present yet:
  // main() sets up the interpreter and display, then returns to the browser.
  // The shell page's loader unzips an RPG2k/XP project into /game at runtime
  // and calls rpg_start_game() to construct the game and start the frame loop.
  // A project baked in at build time (WASM_GAME_DIR) is auto-started here so
  // that build still "just runs" with no interaction.
  //
  // These handles must outlive main(); EXIT_RUNTIME=0 keeps the module alive.
  CHECK(FLAGS_script.empty()) << "--script not supported on emscripten";
  em_mrb = mrb;
  em_set_resolution = set_resolution;
  em_args = args;
  mrb_gc_register(M, em_args);
  if (detect_game_kind(game_dir_path) != GameKind::kUnknown) {
    // through the page, as a promising call (src/mrbbc_page.js)
    EM_ASM({ setTimeout(function() { Module['rpgStartGame'](); }); });
  } else {
    LOG(INFO) << "No project baked in; waiting for the page to load one "
                 "into /game.";
  }
  return EXIT_SUCCESS;
#else
  // The probes' Ruby (RGSS.effect_probe, RGSS::ErrorReport) is part of the
  // compiled world, which the RPG2000/2003 init runs; no game is needed.
  if (FLAGS_error_dump_probe || FLAGS_rgss_effect_probe ||
      FLAGS_rgss_audio_probe) {
    init_maker_gem(M, GameKind::kRpg2k);
    CHECK_NO_EXC(M);
  }

  // The crash-report probe is the odd one out: it *wants* an exception, so it
  // cannot go through the "call it and CHECK_NO_EXC" shape below. It raises
  // through the real reporting path and reads the report back itself.
  if (FLAGS_error_dump_probe) {
    const int rc = error_dump_run_probe(M);
    rgss_tts_shutdown();
    rgss_audio_shutdown();
    gflags::ShutDownCommandLineFlags();
    return rc;
  }

  // The probes need the display, the audio backend and mruby, but no game: each
  // builds what it measures. Run them here, before the game-class dispatch, and
  // report through the exit code.
  const char* probe = FLAGS_rgss_effect_probe  ? "effect_probe"
                      : FLAGS_rgss_audio_probe ? "audio_probe"
                                               : nullptr;
  if (probe) {
    const mrb_value ok =
        mrb_funcall(M, mrb_obj_value(mrb_module_get(M, "RGSS")), probe, 0);
    CHECK_NO_EXC(M);
    rgss_tts_shutdown();
    rgss_audio_shutdown();
    gflags::ShutDownCommandLineFlags();
    return mrb_test(ok) ? EXIT_SUCCESS : EXIT_FAILURE;
  }

  mrb_value game_obj = mrb_nil_value();
  // Record the detected maker for the crash report before the runtime is built
  // (see the same dispatch in rpg_start_game above).
  // Sealed hosts initialize their fixed native program without runtime Ruby
  // compilation.
  CHECK(FLAGS_script.empty())
      << "--script loads arbitrary Ruby; this build is sealed";

  const GameKind kind = detect_game_kind(game_dir_path);
  init_maker_gem(M, kind);
  CHECK_NO_EXC(M);
  // The construction's arena entries would live as long as #start; only
  // game_obj needs a root past it.
  const int boot_ai = mrb_gc_arena_save(M);
  switch (kind) {
    case GameKind::kRpg2k:
      error_dump_set_context("project", "RPG Maker 2000/2003 (RPG_RT.ldb)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "RPG2k"), 1, &args);
      break;
    case GameKind::kMz:
      // RPG Maker MZ: a JavaScript game (js/rmmz_core.js) with a JSON database.
      // Shares MV's JS host but needs a WebGL backend (not built yet), so it
      // reports the pending state. See mruby-mvjs/mrblib/mz.rb.
      error_dump_set_context("project", "RPG Maker MZ (js/rmmz_core.js)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "MZ"), 1, &args);
      break;
    case GameKind::kMv:
      // RPG Maker MV: a JavaScript game (js/rpg_core.js) with a JSON database.
      error_dump_set_context("project", "RPG Maker MV (js/rpg_core.js)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "MV"), 1, &args);
      break;
    case GameKind::kTyrano: {
      // TyranoScript: a JavaScript visual novel (tyrano/tyrano.js +
      // index.html). Shares MV's embedded JavaScript host (jQuery/DOM shim,
      // frame pump, presentation and input/audio bridge); game/plugin
      // compatibility is still being brought up.
      error_dump_set_context("project", "TyranoScript (tyrano/tyrano.js)");
      const mrb_value dir = mrb_str_new_cstr(M, game_dir_path.string().c_str());
      game_obj = mrb_obj_new(M, mrb_class_get(M, "Tyrano"), 1, &dir);
      break;
    }
    case GameKind::kRpgVx:
      // RPG Maker VX / VX Ace: a Marshal database like XP's under a different
      // extension (Data/*.rvdata[2]) and schema. Checked before the XP branch,
      // which only looks for Game.ini — a VX project has one too. The database
      // loads and the RGSS script host (the default path) runs the project's
      // own scripts; the built-in title/map flow is still to come, so a project
      // that ships no scripts — or a boot with RGSS_SCRIPT_HOST=0 — reports
      // that. See mruby-rpgvx.
      error_dump_set_context("project", "RPG Maker VX / VX Ace");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "RPGVX"), 1, &args);
      break;
    case GameKind::kRpgXp:
      error_dump_set_context("project", "RPG Maker XP (Game.ini)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "RPGXP"), 1, &args);
      break;
    case GameKind::kWolf:
      error_dump_set_context("project",
                             "WOLF RPG Editor (Data/BasicData/Game.dat)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "WolfRPG"), 1, &args);
      break;
    case GameKind::kRpgU2u:
      // RPG Maker U2U: a JSON project (game.rmu2uproject + data/P2dMap*.json).
      // Screen size comes from the project's own data/System.json, so it
      // is resized after construction the way the Wolf branch is.
      error_dump_set_context("project", "RPG Maker U2U (game.rmu2uproject)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "RPGU2U"), 1, &args);
      break;
    case GameKind::kRenpy:
      // Ren'Py: a visual-novel project (game/*.rpy). Screen size comes from
      // the project's own game/options.rpy, so it is resized after
      // construction the way the Wolf/U2U branches are. See mruby-renpy.
      error_dump_set_context("project", "Ren'Py (game/*.rpy)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "RenpyVN"), 1, &args);
      break;
    case GameKind::kNscr:
      error_dump_set_context("project", "NScripter (0.txt / nscript.dat)");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "NScripter"), 1, &args);
      break;
    case GameKind::kDante98:
      error_dump_set_context("project", "RPG Tsukuru Dante98 / Dante98 II");
      game_obj = mrb_obj_new(M, mrb_class_get(M, "Dante98"), 1, &args);
      break;
    case GameKind::kUnknown:
      CHECK(false) << "Unknown game directory: " << game_dir_path;
  }
  CHECK_NO_EXC(M);
  mrb_gc_arena_restore(M, boot_ai);
  mrb_gc_protect(M, game_obj);

  // WolfRPG#initialize (unlike XP/VX, above) reads its screen size from the
  // project's own Game.dat rather than a fixed per-maker constant, so it
  // could not be known before mruby parsed anything; resize the real display
  // now that RGSS::Graphics carries the true value, unless --width/--height
  // were given explicitly on the command line. RPGU2U is the same shape,
  // with the size coming from data/System.json instead, and RenpyVN with the
  // size coming from game/options.rpy instead, and Tyrano with
  // data/system/Config.tjs.
  if ((kind == GameKind::kWolf || kind == GameKind::kRpgU2u ||
       kind == GameKind::kRenpy || kind == GameKind::kNscr ||
       kind == GameKind::kTyrano) &&
      size_flags_default && display) {
    RClass* graphics =
        mrb_module_get_under(M, mrb_module_get(M, "RGSS"), "Graphics");
    const mrb_int w =
        mrb_fixnum(mrb_funcall(M, mrb_obj_value(graphics), "width", 0));
    const mrb_int h =
        mrb_fixnum(mrb_funcall(M, mrb_obj_value(graphics), "height", 0));
    if (w > 0 && h > 0 && (w != FLAGS_width || h != FLAGS_height)) {
      set_resolution(static_cast<int32_t>(w), static_cast<int32_t>(h));
      LOG(INFO) << (kind == GameKind::kWolf     ? "WolfRPG"
                    : kind == GameKind::kRpgU2u ? "RPGU2U"
                    : kind == GameKind::kTyrano ? "Tyrano"
                    : kind == GameKind::kNscr   ? "NScripter"
                                                : "RenpyVN")
                << ": display sized to " << w << "x" << h;
    }
  }

  // The mrbbc collector runs only inside a run, and scans the C stack up to
  // where the run started: outside one the game never frees anything, so its
  // loop is a run of its own. game_obj sits above that, hence the registration.
  mrb_gc_register(M, game_obj);
  static mrb_state* loop_state;
  static mrb_value loop_game;
  loop_state = M;
  loop_game = game_obj;
  MrbbcCallError run_error{};
  mrb_value run_value = mrb_nil_value();
  const int run = mrbbc_run_status(
      [](mrb_value* ret) {
        mrb_funcall(loop_state, loop_game, "start", 0);
        *ret = mrb_nil_value();
      },
      &run_value, &run_error);
  if (run != MRBBC_RUN_OK) {
    rgss_tts_shutdown();
    rgss_audio_shutdown();
    gflags::ShutDownCommandLineFlags();
    if (run == MRBBC_RUN_EXIT)
      return mrbbc_run_exit_status();
    LOG(ERROR) << "mrbbc: " << run_error.message << " (" << run_error.kind
               << ")";
    return EXIT_FAILURE;
  }
  // The game ran to its end or died in it; either way this is the last chance
  // to report, so the exception goes out as a full report rather than as a
  // backtrace plus an ng-log abort. A SystemExit is the exception: the player
  // chose Shutdown, so the process ends with the status `exit` was given.
  if (M->exc) {
    int status = EXIT_SUCCESS;
    if (pending_exit(M, &status)) {
      M->exc = nullptr;
      rgss_tts_shutdown();
      rgss_audio_shutdown();
      gflags::ShutDownCommandLineFlags();
      return status;
    }
    error_dump_report(M, "the running game");
    rgss_tts_shutdown();
    rgss_audio_shutdown();
    gflags::ShutDownCommandLineFlags();
    return EXIT_FAILURE;
  }

  rgss_tts_shutdown();
  rgss_audio_shutdown();
  gflags::ShutDownCommandLineFlags();

  return EXIT_SUCCESS;
#endif
}
