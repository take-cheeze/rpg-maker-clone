<p align="center">
  <img src="assets/logo/sapphire-chip.svg" width="128" height="128" alt="Sapphire Chip logo">
</p>

# RPG Maker Clone implemented with mruby

## Features

### Title Screen
- Displays the title image from the game's data
- Shows a menu with options for New Game, Continue, and Shutdown
- Supports keyboard navigation (up/down) and selection (enter/Z)
- Understands `RPG_RT.exe`'s own legacy CLI arguments — the bare `TestPlay`,
  `HideTitle` and `Window` words the RPG2000/2003 editor's Test Play button
  launches the game with. `HideTitle` skips the title picture and centres the
  command window, matching RPG_RT

### Map exploration
- "New Game" builds the initial party from the database, reads the start
  position from the map tree, loads the starting map and enters the map scene
- Walk the party leader around the map with the arrow keys / `WASD`: grid
  movement with smooth stepping, walk animation, tile/edge/event collision and a
  camera that follows the player
- Events move on their own: each event walks per its page's movement type
  (random, vertical/horizontal pacing, approaching or fleeing the hero) or runs a
  custom move route, paced by its move frequency and blocked by terrain, the
  player and other events. A route's **Begin Jump / End Jump** block hops to the
  destination its enclosed moves add up to, in one move and testing only where it
  lands — so a jump clears what it passes over, the way the real runtime's does
- Tiles are blitted from the map's real ChipSet graphic — lower/upper chips,
  water and terrain autotiles assembled from quarter-tiles, and animated tiles —
  falling back to colour blocks only when the chipset image is missing
- Rendering is checked against the **genuine RPG Maker 2000 runtime**:
  `scripts/compare/nepheshel-wine.bash` boots the real `RPG_RT.exe` under wine
  and this engine on the same game, drives both headlessly with the same key
  script and diffs the frames. Windows, the selection cursor, window text and
  the message panel now land on RPG_RT's pixels; the residual difference is the
  font (RPG_RT uses Windows' MS Gothic, we use Shinonome, with matching
  metrics). See `docs/adr/0021-nepheshel-render-parity-under-wine.md`
- An **in-game map** is diffed the same way, by resuming both runtimes from one
  save (`scripts/compare/nepheshel-save-wine.bash`, with
  `scripts/gen/rpg2k-save.rb --clear-scene --map <id>` placing the party and the
  camera). Nepheshel's town, an interior and an open-water map now render
  **pixel-identical** to RPG_RT — tile layers, autotiles, upper/lower layering
  and event sprites all on its exact pixels
- Native LSD fields for weather, hero boarding, camera pan and encounter
  accumulation are exposed by the save schema. Genuine `RPG_RT.exe` captures
  also verify active flash, fractional picture transparency and common-event
  cursors. `scripts/lcf/native_schema_probe.rb` prepares isolated probe games;
  [ADR 0400](docs/adr/0400-native-lsd-extension-field-slots.md) records the
  commands, wire values and remaining compatibility limits. New saves use these
  native fields without extension chunk 200; existing extended saves still load
  and migrate on their next save. [ADR 0401](docs/adr/0401-native-lsd-without-extension.md)
  explains native precision limits and foreground-event layout. The read-only
  `Game::LegacyLsd` adapter handles old extension payloads separately from native
  serialization ([ADR 0402](docs/adr/0402-isolate-legacy-lsd-migration.md)).
- RPG_RT's own **Test Play debug keys** work, gated on `--test_play`/`Game.ini`
  `[Game] Test=1` the same way every other debug tool in this engine is (see
  "Profiling" below) — a released game never sees any of them do anything:
  hold **Ctrl** to ignore collision and turn off random encounters; hold
  **Shift** to fast-forward the current message (same effect a C/B press
  already has, held down instead of tapped); press **F9** to open a debug
  menu listing every switch and variable, ten at a time, with a signed number
  editor for variables. A third page (Left/Right past Switch/Variable), Map —
  this engine's own addition, not part of genuine RPG_RT's F9 menu — steps a
  selected map id (Up/Down by one, L/R by ten, the same convention the
  Animation page below uses for its own id) and opens a whole-map viewer for
  it with C: every tile of the selected map at one pixel per tile (green
  passable, dark red blocked), with a marker for the player and every active
  map event when it's the player's own current map (a different id opens a
  fresh, read-only-until-edited view of that map instead — no player marker,
  since the player isn't standing on it), panned with the arrow keys and
  recentred with C. **R** enters Select mode, a single-tile cursor (arrow keys move it,
  the viewport auto-scrolling to keep it in view) that reports the tile
  underneath — coordinates, passable/blocked, and any map event standing
  there — and warps the player onto it with C, through the same queued-warp
  mechanism a Teleport field skill uses rather than editing position by hand.
  **L** instead enters Edit mode — this engine's own in-game Map Editor:
  **Ctrl** picks up the tile under the cursor as the brush, **Shift** swaps
  which layer (lower/upper) is active, **C** stamps the brush onto the
  cursor's tile (rewriting that one cell — unlike Tile Substitution's
  map-wide "every tile with this id" rewrite), and **R** writes the edited
  map back to its `.lmu` file. A brush only ever comes from the eyedropper,
  never a typed id, so a painted tile is always one that already validly
  exists somewhere on the map. A fourth page, Chipset, opens a passability
  editor for the current map's chipset: a coloured grid (green passable, dark
  red blocked) over its 162 lower / 144 upper cells — **L** switches between
  them, arrow keys move the cell cursor, **C** toggles passability on the
  selected cell (all four direction bits at once, leaving an upper cell's
  own "star"/counter flags untouched), and **R** writes the database back to
  its `.ldb` file and refreshes the live map's chipset so the edit is visible
  immediately. A fifth page, Animation, previews a battle animation: Up/Down
  steps the id by one and L/R by ten, and **C** plays it back on the field
  map through the same animation player a real battle round uses, closing
  the debug menu so it's what's on screen
- **F8 dumps a bug report** — unlike the Test Play keys above this works in a
  released game too, from any scene (map, menu, battle, ...): a Markdown block
  with the current map id, the hero's x/y/direction, each party member's
  HP/MP/level, the foreground interpreter's own state (running/waiting-on-what/
  command index), every live event on the map (id, position, facing, graphic,
  active page number, and its own running interpreter's position when a
  Parallel Process or the foreground interpreter is driving it) and the recent
  runtime log, printed to stderr between fence markers (so it can be copied
  straight out of a terminal) and saved to a timestamped `bugreport_<stamp>.md`
  next to the save data
- `--rpg2k_preview_map=<id>` starts New Game on a chosen map, centred on its
  middle tile, instead of the database's configured start position — a quick
  way to inspect one map's rendering without a save file positioned there.
  Combine with the terminal backends below and `--timeout_ms` to preview a map
  straight from the command line:

  ```sh
  ./rpg_maker_clone --iterm --game_dir path/to/game --rpg2k_preview_map=5 \
      --timeout_ms=2000
  ```
- `--rpg2k_battle_troop=<id>` starts New Game and then opens a battle against
  the named database troop (the 2003 test beds ship no encounters, so a bare
  boot never reaches a fight on its own) — a headless way to drive a real
  project into the battle scene, logging the fight as `[RPG2k-BATTLE]`
- `--rpg2k_map_editor`, `--rpg2k_chipset_editor` and
  `--rpg2k_preview_animation=<id>` each start New Game and immediately push
  the F9 debug menu's Map Editor, Chipset editor or Animation preview
  (see "Map exploration" above) straight onto the screen, skipping opening F9
  and paging to them by hand. Closing the Map Editor or Chipset editor (B)
  exits the process instead of falling back to the ordinary playable map
  underneath — the flag skipped past F9 to get there, so an unqualified pop
  would land in a live, controllable game rather than ending the run; opening
  either editor from F9 itself still just pops back to the debug menu.
  Combine with `--rpg2k_preview_map` to choose
  which map (and so which chipset) is open, and with the terminal backends
  below and `--timeout_ms` for a headless screenshot. Unlike every other flag
  on this page, these three do **not** need `--test_play`/`Game.ini`
  `[Game] Test=1` alongside them — passing one is already the same kind of
  deliberate, explicit opt-in `--test_play` itself is, so requiring both
  would only be redundant typing. Interactive F9 access still requires
  `--test_play` as always; this only affects launching straight into a tool
  from the command line. The Map Editor also fills whatever screen size
  `--width`/`--height` asks for (RPG2000/2003's own fixed 320x240 only binds
  real gameplay, not this debug-only tool), and its own **+**/**-** keys zoom
  each tile from the original 1px up to 8px — useful on a bigger screen,
  where 1px/tile would otherwise be too fine-grained to paint precisely (not
  **Y**/**X**: the SDL desktop backend's own default layout already binds the
  physical X key to Cancel and leaves Y unbound, so +/- — already wired to
  the same keys on every backend for RPG2003's Key Input Processing — avoids
  that collision):

  ```sh
  ./rpg_maker_clone --iterm --game_dir path/to/game --rpg2k_preview_map=5 \
      --rpg2k_map_editor --timeout_ms=2000
  ```

### Events, menu & saving
- Map events run through an event-command interpreter: messages and choices,
  switches/variables (set from constants, other variables, random rolls, actor
  stats or gold/timer), party/gold/item changes, actor HP/MP and base-stat
  changes and full heal, actor name / title / sprite changes, conditional
  branches, teleport, waits, numeric input (Input Number), BGM/SE playback,
  Call Event (run a common event / another event's page), Move Event (force a
  move route onto an event or the player), Halt All Movement (cancel every forced
  route), Change / Trade Event Location (snap or swap event/player tiles), Change
  Map Tileset (swap the map's chipset), Tile Substitution (rewrite a tile id on a
  map layer, drawing and passability both), Weather Effects (set rain/snow type
  and strength), Set
  Transparent Flag (hide/show the hero), Flash Sprite (pulse a character with a
  decaying colour), Enter/Exit Vehicle, Open Save Menu / Open Main Menu, Fade Out
  BGM, Return to Title, Game Over (the database's `GameOver/` picture over its
  game-over music, dismissed back to the title) and Erase
  Event (remove an event from
  the map) — **every RPG2000 event command now has a handler**. An event that
  **wipes the party** ends the game the same way, without needing a Game Over
  command: every command that can knock the last member out re-checks, as the
  real runtime does, so a damage floor that kills you is fatal. Events start on the action button, on
  player touch (walking into them),
  on event touch (either they walk into the party or the party walks into them —
  which is how a game's roaming monsters start a fight), auto-start, or run continuously as
  a parallel background process, gated by their page/switch conditions;
  auto-start and parallel common events run too. Pages are re-selected **while
  the map runs**, so setting the switch an event's page 2 waits on turns it into
  that page there and then — keeping where it stands — rather than only on the
  next visit to the map
- A command that names **"this event"** rather than an event id resolves to the
  event running it, on both sides: the scene already steered Move Event and
  friends that way, and the interpreter now answers the reads too — the
  orientation conditional branch, the Control Variables character operand and a
  Call Event onto another of this event's pages. **Show Choices** honours its
  cancel setting as well: the cancel key picks the choice the command names, or
  runs its dedicated **[Cancel]** branch, and a block that forbids cancelling
  swallows the key
- **Erase / Show Screen** run the transition style the command asks for, each at
  its own RPG2000 length — including "use the configured transition", which
  reads the Change Screen Transitions setting seeded from the game's database.
  The blinds, the vertical / horizontal stripes and the border-to-centre /
  centre-to-border windows are drawn as a mask over the map; the styles that need
  the scene itself moved or resampled (scrolls, zoom, mosaic, wave, random
  blocks) still run as a fade of the correct length
- **Random ("wandering monster") encounters** start a fight on their own while
  the party walks around, not just from a scripted Enemy Encounter event
  command: the map tree's own encounter list and step count drive the same
  probability curve RPG_RT uses (the longer a walk goes without a fight, the
  likelier the next step is to have one), a hit picks a troop from the map's
  list (honouring each troop's own terrain restriction), and the party can be
  ambushed by RPG2000's 1-in-32 first-strike roll. Flying past it on the
  airship, or being marched by a forced move route, never rolls
- A troop's **battle-event pages** run during a fight: their conditions (switch,
  variable, turn, enemy/actor HP, plus RPG2003's per-battler turn counters, the
  chosen battle command and party fatigue) are re-checked each turn, and a
  matching page runs the ordinary
  command set plus the battle-only commands — Change Monster HP / MP / Condition,
  Show Hidden Monster, Change Battle Background, the battle Show Battle
  Animation, the battle Conditional Branch and Terminate Battle. A page whose
  condition box is entirely unticked never fires, which is how RPG_RT reads it
- The **Battle/Auto Battle/Escape options window** shows automatically once at
  the start of every fight, and reopens on B/Cancel landing on the first
  commandable actor's command list. Battle opens the ordinary per-actor
  command menu; Auto Battle hands every commandable living ally to the same
  AI pick (`Game::Battle#choose_auto_battle_command`) a 強制AI-flagged actor
  already used, so the round plays out with no further input; Escape rolls
  the same agility-based escape chance either way. A party that is entirely
  asleep/paralysed/forced or already Forced-AI'd skips the window, matching
  real RPG_RT
- **Status conditions show on the battle screen**, where until now they were only
  simulated — a poisoned hero and a healthy one looked identical. The status
  panel gained a condition column carrying the *significant* state (death first,
  then the highest `priority`, ties to the later id, as RPG_RT resolves it),
  drawn in the state's own palette colour, or the database's "normal" term when
  the battler is clear. That tie rule decides the answer more often than it
  sounds: 22 of Nepheshel's 25 states share priority 50. The action banner
  announces each condition an action lands or lifts using the state row's own
  sentences (`message_actor` / `message_enemy` / `message_recovery`), which are
  worded from the speaker's side — Nepheshel's 恐怖 reads 「ゼロは恐怖に陥った！」
  of a party member but 「スライムは恐れおののいた！」 of an enemy. Being downed
  goes through the same path, so it reads 「スライムを倒した！」 rather than an
  invented English string. And a battle page's **Change Monster Condition** now
  redraws the panel: it writes straight to the live combatant, so nothing had
  told the screen it was out of date
- The **battle background is on screen**, not merely resolved. Which
  `Backdrop/<name>` a fight uses already came from the game's own data (the map
  tree's `backdrop_type` walked for inheritance, falling back to the terrain
  the encounter started on), but the map kept drawing over it: RPG_RT swaps
  `Scene_Map` out for `Scene_Battle`, while this port runs the fight inline on
  the map scene, whose tile layers sit above the backdrop and are opaque. The
  map view is hidden — and stops compositing — for the fight's duration, and is
  back the frame it ends
- A fight in an **RPG2003 project** runs through the 2003 battle scene
  (`RPG2k3::Scene::Battle`, selected by the database's edition): a gauge
  (`battle_type` 2) presentation runs on the active-time turn cycle — every
  combatant's charge gauge fills each frame, the first one full opens the
  command menu for a controllable party member or fires the action of anyone
  else (enemy AI included) automatically, and acting resets it — draws the
  party as face/bars gauge cards from the project's System2 graphic, seats
  each member's battle sprite on the automatic placement grid the project
  configures (`battlecommands.placement` 1, keyed by the encounter terrain),
  and applies RPG2003's front/back row mechanic (a back-row defender is harder
  to hit and takes less damage, a front-row actor deals more — ported from
  EasyRPG's `Algo` row adjustments), while the traditional and
  alternative presentations inherit the unchanged turn-based machine. The 2003
  test beds ship no encounters, so a `--rpg2k_battle_troop=<id>` flag drives a
  real project straight into a fight against a chosen database troop after New
  Game — the boot check uses it to exercise the 2003 battle path end to end
  against real data
- The **field windows show a condition too** — the menu party list, the item and
  skill target lists, and the status screen, which are the three RPG_RT draws one
  in. The target lists are the point: they are where you pick who to use an
  antidote on, and a downed actor used to read only as `HP 0/120`. All of them
  and the battle panel resolve it through one place, so the menu and the fight
  cannot disagree about which state a battler is showing
- The **RPG2003-only event commands** run too — the low opcodes the 2003 editor
  emits for the features RPG2000 never had. **Change Class** (1008) moves an
  actor to a database class, re-reading its growth curve, learn table and EXP
  curve from the class row and honouring the command's skill and parameter modes
  (keep / reset / add, keep / halve / reset); **Change Battle Commands** (1009)
  edits an actor's battle-command list; **Force Flee** (1006), **Enable Combo**
  (1007) — an armed combo now multiplies the hits of the named battle command
  when the actor uses it (attack and skill commands; an Item or Defend is
  never combo'd, matching RPG_RT) — and **Call Common Event** (1005) act
  inside a battle-event page; and the
  English-release **Open Load Menu** (5001) opens the same save/load
  file-select screen the field menu's Save command and the title's Continue
  use, and **Exit Game** (5002) quits
- Message text reveals gradually (a typewriter effect; a button press completes
  it, then dismisses), expands the common control codes (`\v[n]` variable,
  `\n[n]` actor name, `\\`) and draws `\c[n]` colour changes
- Windows unroll open and shut from their horizontal centre line instead of
  popping in, matching RPG_RT: the title command window and the message
  window (with its `\$` gold window) animate; battle messages appear instantly
- Countdown timers can be set/started/stopped from events — RPG2000's one and
  RPG2003's second, each with its own on-screen window, read back by Control
  Variables and Conditional Branch, and pausing for a battle unless the start
  command said otherwise
- Press the cancel button to open a menu (party status, Save, End Game); Save,
  the title's "Continue", and the RPG2003 Open Save Menu / Open Load Menu
  event commands all open the same real save/load file-select screen listing
  all 15 slots — each showing the leader, level, HP, gold and current map, or
  "No Data" for an empty one — instead of acting on a single hardcoded slot

### RPG Maker XP

- An **RPG Maker XP** project (a folder with `Game.ini` and a `Data/*.rxdata`
  database) runs **its own engine**: the ~90 Ruby sections inside
  `Data/Scripts.rxdata` are evaluated the way `RGSS104E.dll` evaluates them, so
  the game's own title screen, map, menus, battle system and any community
  scripts are what you play. There is no second, reimplemented engine — a
  reimplementation can only ever reproduce the *default* scripts, and every game
  worth running customises them (see
  [`docs/adr/0030-rgss-only-the-games-own-engine.md`](docs/adr/0030-rgss-only-the-games-own-engine.md))
- A script section (or any Ruby file the engine loads) that starts with
  `# frozen_string_literal: true` gets CRuby's frozen string literals, on the
  interpreter and in bc2cpp-compiled code alike; see
  [`docs/frozen-string-literals.md`](docs/frozen-string-literals.md)
- [Direct Array sort-key comparisons](docs/bc2cpp-direct-array-sort-comparison.md) avoid by-name dispatch for proven builtin keys.
- Optional [method-lookup tracing](docs/bc2cpp-method-lookup-hook.md) observes by-name dispatch in the mruby fork, including startup and gameplay surveys.
- XP stores its whole database as Ruby `Marshal` dumps, which load straight
  through the bundled marshal reader into a typed `RPG::*` schema
  (`mruby-rpgxp`); the RGSS value types (`Table`, `Color`, `Tone`, `Rect`) are
  the same native classes the rest of the engine already uses
- The **RGSS class library** those scripts run against is this engine: `Bitmap`,
  `Sprite`, `Viewport`, `Window`, `Plane`, `Tilemap`, `Graphics`, `Input`,
  `Audio` and the value types are native (`mruby-rgss`), and the Ruby classes the
  player supplies rather than the project — **`RPG::Sprite`** (the battler and
  character sprite base: whiten / appear / escape / collapse, the floating damage
  pop-up, blinking, and `RPG::Animation` playback with each frame's sound and
  flash), **`RPG::Weather`** and **`RPG::Cache`** — are supplied too
  (`mruby-rpgxp/mrblib/rgss_library.rb`). The gap between what a game calls and
  what exists is tracked in
  [`docs/rpgxp-rgss-api-gap.md`](docs/rpgxp-rgss-api-gap.md)
- The scripts own their whole blocking main loop (`$scene.main while $scene`),
  which is driven one frame per callback through an mruby `Fiber`, so the
  browser build keeps its frame budget without Asyncify
  ([`docs/adr/0023-rpgxp-script-host-frame-driver.md`](docs/adr/0023-rpgxp-script-host-frame-driver.md))
- Both an **unpacked** project (a loose `Data/` folder) and an **encrypted
  archive** load: a packed release that ships only a `Game.rgssad` (RPG Maker XP;
  RPG Maker VX's same-format `Game.rgss2a` too) or a VX Ace `Game.rgss3a` is
  decrypted transparently, so the database *and* the graphics and audio a game
  asks for load with no loose files present. Loose files, when present, shadow
  the archive (as in RGSS)
- The window is sized to XP's native 640×480 automatically
- **CI plays both beds, headlessly**: `scripts/rpgxp/boot_check.bash` boots the
  editor-shaped OpenGame test bed and the *released* **Pray for You**
  (`Game.ini` + `Game.rgssad`, nothing loose — 69 maps, 1107 event pages, 15,797
  event commands), taps the confirm key on each game's own title screen, and logs
  every scene the game reaches as `[RPGXP-HOST-SCENE]`. Pray for You walks its
  own `Scene_logo → Scene_Title → Scene_Map`; the test bed is then made to walk
  its party (`[RPGXP-HOST-MOVE]`), which is what proves a game's own
  `Game_Player` is reading input and stepping across its own passability, and to
  open its own menu (`[RPGXP-HOST-MENU]`) — the first thing a game draws out of
  its own `Window` subclasses, windowskin and font — and, in a second pass, to
  fight in its own battle scene (`[RPGXP-HOST-BATTLE]`), where every enemy is one
  of its own `Sprite_Battler`s on top of `RPG::Sprite`, and to open its own save
  screen (`[RPGXP-HOST-SAVE]`), the one place a game reads a file's timestamp
  back and writes a file of its own.
  `scripts/rpgxp/script_host_check.rb` covers the same ground under CRuby —
  every section of both bundles evaluates, and the RGSS standard library behaves
- `scripts/compare/rpgxp-wine.bash` diffs our frames against the **genuine RGSS
  runtime**, booting the project's own `Game.exe`/`RGSS104E.dll` under wine on
  the same key script (install the RTP into that prefix with
  `scripts/rtp/xp_install.bash` so both runtimes read the same assets). It found
  four bugs that had kept an XP project from drawing its RTP art at all: the XP
  RTP registry key was never read, `.jpg` was missing from the asset search,
  truecolour images came out with red and blue exchanged, and an RGBA image
  loaded opaque drew garbage. See
  [`docs/adr/0025-rpgxp-cross-runtime-testing.md`](docs/adr/0025-rpgxp-cross-runtime-testing.md)
  and [`docs/adr/0027-rpgxp-released-game-parity.md`](docs/adr/0027-rpgxp-released-game-parity.md)

### RPG Maker VX / VX Ace

- An **RPG Maker VX** (RGSS2) or **VX Ace** (RGSS3) project is recognised as
  itself instead of being mistaken for XP, and its whole **database loads**: the
  `Data/*.rvdata` / `*.rvdata2` files are Ruby `Marshal` dumps like XP's, read
  through a typed RGSS2/RGSS3 `RPG::*` schema (`mruby-rpgvx`) — VX Ace's feature
  system, `damage`/`effects` usables, per-map tilesets and region layer; VX's
  per-actor `parameters` tables, areas and game-wide `System#passages`
- Which edition a folder holds is detected from `Data/System.rvdata[2]` or, for
  a **packed release** (which ships no loose `Data/` at all), from its encrypted
  archive: VX's `Game.rgss2a` and VX Ace's `Game.rgss3a` both decrypt through the
  same reader the XP side uses, so a single-archive release loads too
- The window is sized to VX's native 544×416 automatically
- A VX/VX Ace game's engine *is* its script bundle, so a project that ships
  `Data/Scripts.rvdata[2]` is driven by the same **RGSS script host** as XP, on
  by default here too; there is no built-in title/map flow to fall back to, so a
  project without scripts (or a boot with `RGSS_SCRIPT_HOST=0`) says so rather
  than opening a blank window. See
  [`docs/adr/0024-rpgvx-rgss2-rgss3-data-layer.md`](docs/adr/0024-rpgvx-rgss2-rgss3-data-layer.md)
- The **RGSS2/RGSS3 built-ins** those scripts call on their way to a first frame
  are in place: keys named as symbols (`Input.trigger?(:C)`, which VX and VX Ace
  use exclusively), `Graphics.width`/`height`/`wait`/`fadeout`, the `Window`
  open/close and padding surface with VX's `Window.new(x, y, w, h)` shape, the
  `RPG::BGM`/`BGS`/`ME`/`SE` records **playing themselves**
  (`$game_system.battle_bgm.play`), and RGSS3's `rgss_main` wrapper. What is
  still missing before a VX game *draws* — the nine-sheet VX tilemap, viewport
  tone/flash and scene transitions — is measured against the stock VX Ace script
  set in
  [`docs/rpgvx-rgss-api-gap.md`](docs/rpgvx-rgss-api-gap.md)
- Have a VX / VX Ace project? `ruby scripts/rpgvx/testbed_check.rb path/to/Game`
  loads its whole database and reports any field the schema is missing — the
  editors are commercial and no open-source test bed exists, so that check is
  how the schema gets validated against genuine editor output

### RPG Maker MV / MZ (the JavaScript makers)

- An **MV** (`js/rpg_core.js`) or **MZ** (`js/rmmz_core.js`) project runs its
  *own* JavaScript: rather than reimplement the engine, the binary embeds
  [quickjs-ng](https://github.com/quickjs-ng/quickjs) and provides the browser
  host the game expects — `window`/`document`/`XMLHttpRequest`/`Image`,
  `requestAnimationFrame` and timers, `localStorage` and NW.js `require('fs')`
  saves — so the corescript, PIXI and any plugins execute unmodified. See
  [`docs/adr/0004-javascript-maker-mv-quickjs.md`](docs/adr/0004-javascript-maker-mv-quickjs.md)
- **MV** draws through PIXI's Canvas2D renderer, mapped onto native RGBA
  surfaces (`fillRect`/`drawImage`/`getImageData`, the full 2D transform, PNG
  decoding and stb_truetype text), presented on-screen each frame. It boots to
  the title, starts a New Game, walks the map, opens the menu, shows messages,
  reaches `Scene_Battle`, and round-trips a save — all exercised headlessly in CI
  against a real downloaded MV game
- **MZ** ships PIXI v5, which is **WebGL-only**, so it renders through a native
  **surfaceless-EGL GLES2** backend instead: `canvas.getContext("webgl")` returns
  a real context (`mruby-mvjs/src/mvwebgl.cxx`), PIXI renders the scene into its
  FBO, and the frame is read back onto the screen sprite. MZ **boots through the
  title screen into its start map, with a held key walking the player** — the
  game is advanced by pumping the host once per frame, which is what drives
  rmmz's own `requestAnimationFrame` loop (PIXI's ticker updates *and* renders
  the scene) and delivers the asynchronous loads `Scene_Boot` waits on. Keyboard
  and pointer input are fed into rmmz's `Input`/`TouchInput`. This is younger
  than the MV path and is still being brought up against real games — the
  headless CI smoke is what the claim rests on, and it is not yet a blocking
  check
- MZ **plays animations** too — with a caveat worth knowing, because MZ has two
  animation systems and only one of them draws. `isMVAnimation` routes by data
  shape: an animation carrying a `frames` array draws as sprite cells
  (`Sprite_AnimationMV`) and works end to end here, including the per-cell blend
  modes; anything else goes to Effekseer, whose real WASM runtime this host
  cannot run (quickjs-ng has no WebAssembly support). Rather than staying
  silent about it, `window.effekseer` is a diagnostic stub: it reads the real
  `.efkefc` file off disk, confirms it looks like a real effect container, and
  logs exactly what was skipped and why. The animation still runs its sound and
  flash timings on schedule and still draws **no visuals** — nothing hangs and
  nothing errors, and now nothing is silent either
- MZ also **shows messages, opens the party menu, saves and fights**, each
  exercised headlessly the way the MV path is: a message queued through
  `$gameMessage` opens `Window_Message` over the map, `Scene_Map`'s own
  `callMenu` reaches `Scene_Menu`, a save round-trips through the real
  `DataManager` and a Battle Processing command run through the map interpreter
  lands in `Scene_Battle` — and, in `battle_play` mode, that fight is **played
  out**: confirm is tapped through the party, actor and target windows until the
  enemy's HP reaches zero and the victory sequence hands back to the map. That
  mode was written because reaching `Scene_Battle` is true the moment the scene
  is pushed, before its first update, and it immediately showed that MZ's
  battles had never actually run — the test bed's enemy had an empty
  `battlerName`, which is the one value `Sprite_Enemy` treats as "nothing
  changed", so its bitmap stayed undefined and `updateFrame` threw on every
  frame inside `Scene_Battle.update`, freezing the fight before the first
  window opened. MZ's save path is a **promise chain** (JsonEx → pako
  → localforage) rather than MV's synchronous call, so the probe starts it and
  polls until it settles, then re-enters the map the way `Scene_Load` does —
  and the state is **checked back**: six fields (gold, a switch, a variable, an
  actor's HP, the inventory, the player's position) are moved off their defaults
  before the save, overwritten between the save and the load, and compared after
  it, because a settled promise chain is also what a load that restores nothing
  looks like
- **Equipment changes what an actor is**: `equip` mode hands the party a weapon
  through an event command, walks the menu to Equip and puts it on, then asserts
  the actor's *attack* rose — not merely that the slot filled, since a slot can
  hold an object while the number the player sees never moves. `Scene_Equip` was
  the last major scene nothing entered: the bed declared five equip types, a
  weapon type and an armor type while shipping no weapons or armors at all
- Messages are **operated**, not just opened: `message_play` mode shows a
  message and a two-way choice, pages the text through, moves the cursor to the
  *second* entry and confirms it, then checks which branch of the event ran —
  each branch writes a different value, so the value names the branch. Moving
  the cursor is the point: the first entry is the default, so a probe that only
  tapped confirm would see a choice window, a closed message and a branch having
  run without a choice ever being made. Show Choices had never run at all before
  this, so the interpreter's branching was untested
- **Encrypted projects run.** Most released MV/MZ games tick "Encrypt Images" at
  deployment, which changes the loading path entirely: nothing is opened by
  name, and the engine XHRs each asset, decrypts it in its own JavaScript and
  hands a `Blob` object URL to an `Image`. The host now provides the three
  things that needs — `Blob`, `URL.createObjectURL`/`revokeObjectURL` and an
  `arraybuffer` XHR — so real games boot; before, the first encrypted asset
  threw and the boot died in `Scene_Boot` with a black screen. `MZ_MODE` has no
  `encrypted` mode: `scripts/mz/encrypted_check.bash` *derives* an encrypted
  copy of the bed and runs `play` against it, so the plain bed stays the single
  source of truth for what the bed contains
- MZ **buys things**: `shop` mode opens a shop with a Shop Processing command,
  taps confirm through Buy, the goods list and the quantity window, and asserts
  both that the gold left the purse and that the item arrived — either alone
  passes on a broken shop. It found a crash rather than a shop bug: the sample
  font's cmap search header was malformed, so the first character outside ASCII
  anything asked for (`Window_ShopNumber`'s `×`) tripped an assertion inside
  stb_truetype instead of resolving to "no glyph"
- A battle can also start **because the engine decided to**: `encounter` mode
  walks on the second map until a random encounter fires, and asserts the troop
  came from that map's encounter list. Every other battle here is started by a
  Battle Processing command, so this is the one path where no event is involved
  — `Game_Player.updateEncounterCount` counting steps down and `executeEncounter`
  pushing the scene. The encounters live on the second map on purpose: the move
  probe walks on the first, and a fight breaking out mid-probe would derail it
- **Common events** run too, and they are two separate things: a *parallel*
  common event is not a map event — it exists only while its switch is on and
  carries its own interpreter — while *Call Common Event* nests a child
  interpreter inside the calling one. `common` mode drives both from one command
  list and reports them separately, since driving one proves nothing about the
  other. Neither had ever executed: the bed's `CommonEvents.json` was empty
- MZ also **leaves the start map**: `transfer` mode runs a Transfer Player
  command through the map interpreter to the bed's second map and asserts the
  map id changed, the player landed on the requested tile, and the destination
  map's *own* parallel event ran — the last being what separates the id moving
  from the map actually being fetched, built and set running. Nothing before it
  had ever loaded a second map, so `DataManager.loadMapData` and `Scene_Map`
  re-creating itself were uncovered. It also caught the bed writing an
  undeclared variable, which `Game_Variables.setValue` ignores in silence
- The menu is **used**, not just opened, for the same reason: `menu_play` mode
  hands the party a Potion and wounds the actor through event commands, then
  taps confirm through the command window, the item category, the item list and
  the actor window until the item heals and is spent, and cancel back out to the
  map. It asserts the HP rose, the inventory paid for it and the map came back.
  That walk worked first time — but it found the bed had shipped **no items at
  all**, so `Scene_Item` had been opening onto an empty list, and `menu` mode
  reported the same `reached_menu=true` either way
- All of that is **on screen**, not just in the scene graph: the title and its
  command window, the map with the player sprite and the touch UI, message
  windows with their text, and the party menu over a blurred map background. It
  used to draw only the tilemap, because two calls in the native WebGL wrapper
  quietly dropped their data — `texSubImage2D` (a no-op, so every bitmap
  redrawn after its first upload was lost: window contents, text, the tile
  atlas) and `bufferData` with a bare `ArrayBuffer`, which is what PIXI's sprite
  batcher uploads, so every batched sprite drew from an empty vertex buffer.
  Overlapping **windows clip each other** properly too: MZ draws every scene
  inside a filter render texture (each scene carries a `ColorFilter`), and the
  wrapper's renderbuffer calls were stubs, so the stencil `WindowLayer` masks
  with had nothing to write to and every window overpainted its neighbours. All
  three are covered at the pixel level on the real EGL backend by
  `mruby-mvjs/test/gl_test.rb`
- The MZ engine is not redistributable (unlike MV's MIT corescript), so
  `data/mz-sample` commits only an authored database and art —
  `scripts/gen/mz-sample.rb` writes both — and
  `scripts/download/mz-corescript.bash` fetches the engine at build time.
  `scripts/mz/boot_check.bash` boots that bed headlessly and asserts what the
  requested `MZ_MODE` claims — `play` (the default: the map is reached and a held
  key moves the player), `message`, `message_play`, `transfer`, `common`,
  `encounter`, `shop`, `equip`, `menu`, `menu_play`, `animation`, `save`,
  `battle` or `battle_play`, each with its own success line so a probe that
  merely ran cannot pass. A run ends as soon as its probes have reported rather
  than idling out its `--timeout_ms`, so the budget is a ceiling for the slowest
  host instead of the time every run takes — a cut-off run reports nothing at
  all, which had made a battle that was still swinging look like one that never
  landed a hit; `ruby
  scripts/mz/testbed_check.rb path/to/Game` validates any MZ project's
  boot-critical data and system art without a build
- Those assertions all read the engine's **log**, which is how the empty frames
  above went unnoticed for a milestone. `scripts/mz/frame_check.rb` reads the
  **captured PNGs** instead: that each frame kept its art (a map frame that lost
  its tiles is 99.5% a single colour; a message window whose contents never
  uploaded has 18 distinct colours in its band where text puts 105), and that
  each mode's frame differs from the plain map frame the way that mode claims —
  the message window changes the bottom band and nothing above it, the menu and
  battle scenes replace the screen, the animation's burst changes the middle of
  the frame and nothing at its edges, and the save round-trip lands back on the
  map. Reverting the `texSubImage2D` fix leaves every boot-check mode reporting
  OK and fails the frame check, which is the point of it — as does renaming the
  animation's sheet away, which the log reports as `played=true` because the
  cell sprite is there, holding a placeholder bitmap

### WOLF RPG Editor

- A **WOLF RPG Editor** (ウディタ/Woditor) project — a `Data/BasicData/Game.dat`
  folder — is recognised and its whole database loads: `Game.dat` (screen size,
  tile size, fonts), `MapTree.dat`, `TileSetData.dat` (every tileset's base and
  autotile sheets plus per-chip passability/priority/counter flags),
  `CommonEvent.dat` and the three databases (user/changeable/system), across
  both the Shift_JIS 2.2x format and the UTF-8, LZ4-block-compressed 3.5+ one
  current releases write (`mruby-wolf`). Unlike every other maker here, WOLF RPG
  Editor has no scripting language to host — a game's whole logic is the
  editor's own fixed, numbered event-command set, run by its **Common
  Events** (the "RPG Basic System" that ships with the editor and that every
  real game customises) — so a reimplemented data layer is the only route in,
  the same one `mruby-rpg2k` took against LCF. See
  [`docs/adr/0064-wolf-rpg-editor-data-layer.md`](docs/adr/0064-wolf-rpg-editor-data-layer.md)
- The event-command decoder already understands the shared command set map
  events and common events both use — including the trailing move-route block
  a "動作指定" (movement) command carries — validated against the editor's own
  bundled sample game: all four of its maps, 36 events and the full 27,000+
  commands of its Common Events (the entire RPG Basic System) parse with no
  bytes left unaccounted for
- **Map exploration** works the way `mruby-rpg2k`'s own history did: New Game
  opens the start map (read from the system database's position list) at its
  real size — WOLF RPG Editor's screen size is a per-project setting, not one
  fixed resolution per maker, so the window is sized from the project's own
  `Game.dat` — with the hero walking the arrow keys, blocked by each tile's
  **real per-tile passability** from its tileset (not a placeholder grid)
- **Real ChipSet-image tile rendering.** Map tiles draw from the tileset's
  own real PNG — plain base chips read straight off its 8-column sheet,
  autotiles quarter-tile-assembled from each autotile's own 5-row sheet per
  its packed layer value's per-corner shape code (`Wolf::Map.autotile_slot`/
  `.autotile_shape`, `Wolf::ChipLayout`), the same corner-quarter-tile
  convention this engine's own RPG2000 renderer already uses for its
  terrain/water autotiles. Falls back to the same colour blocks keyed by
  `TileSetData`'s passability flags (green passable, dark red blocked,
  yellow "always above characters", blue autotile) wherever a tileset, or
  one particular chip/autotile slot, has no real image to draw from —
  mirroring the colour-block fallback this engine's own RPG2000 renderer
  falls back to when its own `ChipSet` image is unavailable
- **Common Events run.** `Wolf::Interpreter` drives every auto-start and
  parallel-process Common Event each frame, one `Fiber`-backed run per live
  event so a `Wait` command suspends only that event. Implemented so far:
  variable/string assignment and its common operators (`SetVariable`/
  `SetString`), multi-case branches (`VariableCondition`), loops
  (`StartLoop`/`BreakLoop`/`LoopEnd`/`GotoLoopStart`), labels (`SetLabel`/
  `JumpLabel`), `Wait`, and calling other Common Events (`CommonEvent`/
  `CommonEventReserve`/`CommonEventByName`) with their self-variable
  arguments and return values — backed by `Wolf::VarStore`, which
  implements the manual's documented variable/switch/string/self-var/
  database-field addressing scheme. Several commands (real message
  windows, choices, pictures, sound, `StringCondition`, database writes)
  are still explicit no-ops — see `docs/TODO.md` and
  [`docs/adr/0065-wolf-rpg-editor-event-interpreter.md`](docs/adr/0065-wolf-rpg-editor-event-interpreter.md)
  for exactly what is cross-confirmed versus best-effort
- **Map events run too**, stationary ones at least: page selection (the
  last page whose every enabled condition holds, mirroring
  `mruby-rpg2k`'s own convention), Auto/Parallel pages stepped every
  frame, and Confirm/Player-Touch/Event-Touch pages started on a
  decision-key press or a movement bump — the hero freezes while any of
  these (or an auto-run Common Event) is still executing, so bumping into
  an NPC or opening a chest actually blocks the way and runs its
  commands. See
  [`docs/adr/0066-wolf-rpg-editor-map-events.md`](docs/adr/0066-wolf-rpg-editor-map-events.md)
  for three real bugs this uncovered against the sample game's own data
  (a condition-enabled-bit heuristic, a trigger that froze after its
  first `Wait`, and a soak-check safety net that missed a loop stuck
  inside one frame)
- **Pictures show, move and erase** — `Picture`(150), the single command
  the RPG Basic System uses to draw everything visible (message windows,
  choices, its whole menu), since WOLF RPG Editor has no native widget
  for any of that. The mode bitmask (show/move/erase, five display
  kinds, blend, anchor, zoom mode) is fully decoded. Rendering works for
  "string as picture" text pictures, real **file** pictures (every real
  filename already carries its own `Data/`-relative subfolder, e.g.
  `"SystemFile/TitleGraphic.png"`, so no separate convention was needed
  — with sprite-sheet division/pattern cropping for animated character
  graphics), and the manual's own documented "hidden feature" procedural
  shapes (`<SQUARE>`, `<GRADX-.../<GRADY-...>` gradients, `<LINE>`) a
  window-type picture's string can name instead of a real file —
  confirmed to be exactly what the sample game's own entirely
  custom-drawn menus use for their boxes/gradients/dividers. A real
  window-skin file is still an explicit no-op pending 9-slice stretching.
  See
  [`docs/adr/0067-wolf-rpg-editor-picture-command.md`](docs/adr/0067-wolf-rpg-editor-picture-command.md)/[`0068`](docs/adr/0068-wolf-rpg-editor-picture-files-and-shapes.md)
  for why this command's own argument layout — unlike everything
  implemented before it — rests on a single independent source, and the
  real Move call this reader found whose different mode bits meant a
  different, unconfirmed argument count (now an explicit no-op rather
  than a guess, the same as every other unconfirmed shape)
- **Events move.** `Page#move_type` (None/Custom/Random/TowardHero) and the
  explicit `SetMoveRoute`(201) "■動作指定" command both run, against a
  runtime position kept separate from the parsed map data (mirroring
  `mruby-rpg2k`'s own `Game::Character` wrapper). A Custom page plays its
  own route once, on activation, then loops it forever on a move_frequency-
  paced cadence if its own "動作を繰り返す" repeat option is set; Random/
  TowardHero tick a step on the same cadence; `SetMoveRoute` can retarget
  any event or the hero. Only the RouteCommand ids this reader could
  cross-check one by one against the editor's own "動作指定" window
  (help/Ev_routeset.png) are implemented — real command dumps from the
  sample game itself carry ids no independent source could place, logged
  and skipped rather than guessed, the same discipline as everywhere else
  in this maker. See
  [`docs/adr/0069-wolf-rpg-editor-event-movement.md`](docs/adr/0069-wolf-rpg-editor-event-movement.md)
  and
  [`docs/adr/0097-wolf-rpg-editor-repeating-custom-route.md`](docs/adr/0097-wolf-rpg-editor-repeating-custom-route.md)
- **Choices really wait for the player.** `Choices`(102) now blocks (once a
  frame, exactly like `Wait`) on real up/down/confirm/cancel input and
  dispatches to the chosen branch — the sample game's own real title-screen
  choice (Start/Continue/Exit) is reachable and correctly stops there against
  the compiled binary. No native choice window is drawn yet, the same scope
  `Message`(101) already keeps. See
  [`docs/adr/0070-wolf-rpg-editor-choices.md`](docs/adr/0070-wolf-rpg-editor-choices.md)
- **Sound effects and music play.** `Sound`(140)'s "play an SE by filename"
  and "play/stop BGM or BGS by a system-database selection" combinations —
  cross-confirmed byte by byte against the wolfrpg-map-parser crate's own
  structs and every real `Sound` command in the sample game's own data —
  actually play, through `RGSS::Audio`. The sample game's own end-credits
  event starts and stops its real staff-roll BGM, resolved straight off the
  system database's own BGM list. A variable-named sound source, Filename-
  mode BGM/BGS, and a string-interpolated SE filename are logged and
  skipped rather than guessed. See
  [`docs/adr/0071-wolf-rpg-editor-sound.md`](docs/adr/0071-wolf-rpg-editor-sound.md)/[`0072`](docs/adr/0072-wolf-rpg-editor-bgm-bgs.md)
- **Real key input.** `InputKey`(123)'s "Basic" key kind (direction keys/
  confirm/cancel/sub) now checks or blocks on real player input — the same
  `Wait`/`Choices`-shaped `Fiber.yield` loop — and returns the editor's own
  documented key codes, read straight off its event-command window rather
  than reverse-engineered. Keyboard/mouse/gamepad key kinds and a few
  unconfirmed direction modes are logged and skipped. See
  [`docs/adr/0073-wolf-rpg-editor-input-key.md`](docs/adr/0073-wolf-rpg-editor-input-key.md)
- **Character-state queries.** `SetVariableEx`(124) reads a character's own
  standard/precise position, numpad direction, and event id — any map
  event, "this event", or the hero, the same target convention
  `SetMoveRoute`(201) already uses. Its map-tile, Picture-number and
  "other" (map id/BGM-BGS/mouse) query kinds remain unimplemented. See
  [`docs/adr/0074-wolf-rpg-editor-set-variable-ex.md`](docs/adr/0074-wolf-rpg-editor-set-variable-ex.md)
- **Database read/write.** `Database`(250) — by far the most common
  unimplemented command left, 2544 real occurrences — reads and writes a
  single field of the changeable/system/user database, sharing the same
  assignment-operator logic as `SetVariable`(121)/`SetVariableEx`(124).
  Its much larger documented surface (a separate XY-array target,
  name↔index lookups, data reset/insert/extract/copy/sort, and CSV
  import/export via `ImportDatabase`(251)) remains unimplemented. See
  [`docs/adr/0075-wolf-rpg-editor-database-command.md`](docs/adr/0075-wolf-rpg-editor-database-command.md)
- **Blank/LoopTimes.** `Blank`(0) — the single most common command code in
  the sample game (3468 real occurrences) — is a deliberate no-op.
  `LoopTimes`(179) repeats its body a real, possibly variable-held number
  of times, sharing `StartLoop`(170)'s own `LoopEnd`(498) terminator;
  `BreakLoop`/`GotoLoopStart` both work inside it, and two manual-documented
  edge cases (0-or-fewer iterations; a label jump landing inside the loop
  from outside it) are handled exactly. See
  [`docs/adr/0076-wolf-rpg-editor-blank-and-loop-times.md`](docs/adr/0076-wolf-rpg-editor-blank-and-loop-times.md)
- **Picture effects.** `Effect`(290) shifts a picture's draw position
  (`DrawPositionShift`, 123 of 279 real occurrences) or adds to its color
  (`ColorCorrect`, 14) — both instant, applied across a real contiguous
  range of picture numbers. The Character/Map targets and every other
  Picture effect kind (Flash, Shake, Zoom, the blink/auto-pattern-switch
  family) remain unimplemented. See
  [`docs/adr/0077-wolf-rpg-editor-effect-command.md`](docs/adr/0077-wolf-rpg-editor-effect-command.md)
- **Checkpoint.** `Checkpoint`(99) — a pure event-editor bookmark with no
  runtime effect — is a no-op alongside `Blank`(0). See
  [`docs/adr/0078-wolf-rpg-editor-checkpoint.md`](docs/adr/0078-wolf-rpg-editor-checkpoint.md)
- **Screen tone/flash.** `ChangeColor`(151) tints the whole screen (an
  absolute 0-200 RGB scale, 100 neutral) — animated over a real number of
  frames via native RGSS `Viewport#tone`, or a one-shot overlay via
  `Viewport#flash` when its own "flash" flag is set. See
  [`docs/adr/0079-wolf-rpg-editor-change-color.md`](docs/adr/0079-wolf-rpg-editor-change-color.md)
- **Teleport.** `Teleport`(130) moves the hero to a new map/position,
  rebuilding the entire running map scene. Moving another event (or a
  party member) instead of the hero remains unimplemented — it needs
  persistent per-map event state this reader does not have at all. See
  [`docs/adr/0080-wolf-rpg-editor-teleport.md`](docs/adr/0080-wolf-rpg-editor-teleport.md)
- **WaitForMove.** `WaitForMove`(202) is a no-op, since `SetMoveRoute`
  (201) already applies every step instantly — there is nothing left to
  wait for. See
  [`docs/adr/0081-wolf-rpg-editor-wait-for-move.md`](docs/adr/0081-wolf-rpg-editor-wait-for-move.md)
- **Per-variable save/load.** `LoadVariable`(221)/`SaveVariable`(222) read
  and write a single variable or string into a small per-save-slot blob at
  `Save/SaveDataNN.sav` (or a name given directly by a string variable) —
  independent of the full whole-game save/load (`220`, still
  unimplemented, since it needs a real save-file format serializing the
  entire engine state). See
  [`docs/adr/0082-wolf-rpg-editor-save-variable.md`](docs/adr/0082-wolf-rpg-editor-save-variable.md)
- **Picture flicker.** `Effect`(290)'s Picture-target `SwitchFlicker`
  ("点滅A[明滅]") persistently alternates a picture's color between its
  base state and base+RGB every N frames, until stopped by an all-zero
  RGB delta or a zero frame count — the same per-frame-ticked animation
  shape `ChangeColor`'s own screen tone transition already established,
  just keyed per picture. See
  [`docs/adr/0083-wolf-rpg-editor-effect-switch-flicker.md`](docs/adr/0083-wolf-rpg-editor-effect-switch-flicker.md)
- **Picture flash.** `Effect`(290)'s Picture-target `Flash` reuses native
  RGSS `Sprite#flash` for a one-shot decaying colour overlay. Wiring it up
  found a pre-existing gap: `ChangeColor`(151)'s own "flash" case never
  called `Viewport#update`, so it would freeze at full intensity forever
  instead of fading — fixed alongside. See
  [`docs/adr/0084-wolf-rpg-editor-effect-flash.md`](docs/adr/0084-wolf-rpg-editor-effect-flash.md)
- **Picture shake.** `Effect`(290)'s Picture-target `Shake` nudges a
  picture by (dx, dy) a given number of times, toggling every N frames and
  always settling back to center before stopping. See
  [`docs/adr/0085-wolf-rpg-editor-effect-picture-shake.md`](docs/adr/0085-wolf-rpg-editor-effect-picture-shake.md)
- **Character flash/shake.** `Effect`(290)'s Character-target `Flash`/
  `Shake` reuse the same Picture-target mechanics, resolved to the hero's
  or an event's own live sprite instead of a picture number, via
  `SetMoveRoute`(201)'s own target convention. See
  [`docs/adr/0086-wolf-rpg-editor-effect-character.md`](docs/adr/0086-wolf-rpg-editor-effect-character.md)
- **Save/load.** `SaveLoad`(220) saves and loads a deliberately partial
  snapshot — regular/system variables and strings, plus the current map
  and hero position — reusing `Teleport`(130)'s own scene-rebuild request
  and dropping every active Common Event/map event Run outright so
  nothing keeps running past a Load, the manual's own documented
  guarantee. Self-variables, the database, and party state are not
  captured. See
  [`docs/adr/0087-wolf-rpg-editor-save-load.md`](docs/adr/0087-wolf-rpg-editor-save-load.md)
- **A basic party roster and formation-following.** `Party`(270)'s
  `Remove`/`Insert`/`Replace`/`RemoveGraphic` edit a real roster of up to
  5 companions; `EraseAllCharacters`/`WarpPartyToHero` act on it instead
  of a trivially-empty one; `TurnOnPartyFollowing`/`TurnOffPartyFollowing`
  toggle real formation-following — each companion walks one tile behind
  the hero, or the companion ahead of it, matching the manual's own
  documented default. Party-member graphics are still colour blocks, the
  hero's own current fidelity. Formation-synchro, transparency, and
  memorize/recall stay unimplemented — 0 real calls, each needing a new
  rendering/snapshot concept nothing real confirms a design against. See
  [`docs/adr/0088-wolf-rpg-editor-party.md`](docs/adr/0088-wolf-rpg-editor-party.md)
  and
  [`docs/adr/0099-wolf-rpg-editor-party-system.md`](docs/adr/0099-wolf-rpg-editor-party-system.md)
- **Variable-reference position addressing.** The `9100000`/`9180000`/
  `9190000` ranges (a map event's, the hero's/a party member's, or "this
  event"'s own position/facing, get or set through the ordinary variable
  mechanism) now read/write plain tile X/Y, precise X/Y, and
  numpad-convention facing; pixel height, shadow number, pixel offset and
  character-chip image stay unimplemented. See
  [`docs/adr/0100-wolf-rpg-editor-position-addressing.md`](docs/adr/0100-wolf-rpg-editor-position-addressing.md)
- **SetMoveRoute/Effect(290)'s own party-member target.** `SetMoveRoute`
  (201)/`SetVariableEx`(124)'s `-3..-7` target band now resolves to a real
  companion's own position instead of a no-op; `Effect`(290)'s Character
  target resolves one too, but still cannot flash/shake it — the renderer
  has no sprite lookup for a party member yet. See
  [`docs/adr/0101-wolf-rpg-editor-move-route-party-target.md`](docs/adr/0101-wolf-rpg-editor-move-route-party-target.md)
- **Per-map event position keying.** A revisited map (`Teleport`(130) or
  `SaveLoad`(220)'s own Load) now correctly finds its own events exactly
  where they were left, instead of colliding with a different map's
  identically-numbered event. See
  [`docs/adr/0089-wolf-rpg-editor-event-position-per-map.md`](docs/adr/0089-wolf-rpg-editor-event-position-per-map.md)
- **Per-map map-event self-variable keying.** A map event's own
  self-variables are now also keyed per map, closing the one gap the
  event-position fix above left open. See
  [`docs/adr/0090-wolf-rpg-editor-map-event-self-var-per-map.md`](docs/adr/0090-wolf-rpg-editor-map-event-self-var-per-map.md)
- **StringCondition(112).** `VariableCondition`(111)'s string-comparison
  counterpart — `Equals`/`NotEquals`/`Includes`/`StartsWith` against a
  literal or another string variable. See
  [`docs/adr/0091-wolf-rpg-editor-string-condition.md`](docs/adr/0091-wolf-rpg-editor-string-condition.md)
- **BreakEvent(172).** Ends the currently running event immediately,
  ignoring every command after it — 303 real calls in the sample game, the
  largest remaining gap a fresh command-frequency census turned up. See
  [`docs/adr/0092-wolf-rpg-editor-break-event.md`](docs/adr/0092-wolf-rpg-editor-break-event.md)
- **Packed releases (`Data.wolf`) load too**, not just a loose editor project
  tree — `Wolf::DataWolf` reads the DxLib DXA archive a released game packs
  its whole `Data/` tree into, XOR-encrypted with a key that differs per
  editor version (auto-detected the same way WolfDec's own tool does),
  transparently through the same `Wolf::Project` a loose tree uses, including
  a Huffman+LZ-compressed header table (found to be a real, not just
  theoretical, path via three real, independent, freely-distributable WOLF
  games this session tried). All three still cannot be opened, for an
  unrelated reason: a newer, WOLF-RPG-Editor-specific modified DxArchive
  (`DxArchive_WOLF_MOD_security`, per debug strings in their shipped
  `Game.exe`s) scrambles four of `DARC_HEAD`'s own fields in a way no public
  reference implementation — including
  [UberWolf](https://github.com/Sinflower/UberWolf)'s own actively-maintained
  fork — explains. See
  [`docs/adr/0093-wolf-rpg-editor-data-wolf.md`](docs/adr/0093-wolf-rpg-editor-data-wolf.md)
  and
  [`docs/adr/0096-wolf-rpg-editor-data-wolf-compressed-header.md`](docs/adr/0096-wolf-rpg-editor-data-wolf-compressed-header.md)
- **Pro-protected data is detected and refused, by name — not decrypted.**
  A real AES-128 decryptor for this was briefly built (the key/IV genuinely
  are derivable entirely from bytes the protected file's own header
  carries, no external secret needed), then removed once the official WOLF
  RPG Editor terms of use were read directly from the primary source: §9.2
  explicitly prohibits analysis/decryption of encrypted ".wolf" data, and
  §9.1's own permission for `Game.dat`/`CommonEvent.dat`/`TileSetData`/the
  database/`MapTree` families/`.mps` maps explicitly excludes any
  Pro-protected copy of those same files. `Wolf::Crypt.protected?` still
  detects the byte-1-`0x50` marker; every Pro-protected file (any
  protection version) is refused with a clear error the instant it's seen.
  See
  [`docs/adr/0095-wolf-rpg-editor-pro-protected.md`](docs/adr/0095-wolf-rpg-editor-pro-protected.md)
  and
  [`docs/adr/0098-wolf-rpg-editor-remove-pro-protected-decryption.md`](docs/adr/0098-wolf-rpg-editor-remove-pro-protected-decryption.md)
- `ruby scripts/wolf/testbed_check.rb path/to/Project` validates any project's
  whole database and every map, and `ruby scripts/wolf/interpreter_check.rb
  path/to/Project` soak-tests the interpreter itself — every Common Event
  and, for every real map, every event's active page — against a project's
  real data (nothing raises or hangs across a bounded run of frames) —
  `scripts/download/wolfrpg-sample.bash` fetches the editor's own official
  sample game (SmokingWOLF's freely redistributable GitHub release) as the
   test bed CI runs both against

### RPG Maker U2U

- An **RPG Maker U2U** demo project (a folder with `game.rmu2uproject`) is
  recognised and its data loads: `data/MapInfos.json` (map list),
  `data/System.json` (MZ-shaped database header), `data/P2dMap*.json` (one
  map's part tree with double-encoded ground layers) and tileset
  `settings.json` (`mruby-rpgu2u`). The demo writes no events or database
  content, so this is map exploration only: the start map opens at
  `System.json`'s start position, sized from its screen settings, with the
  hero walking the ground grids — drawn from the tilesets' own real PNGs
  (flat cells, plus MV-style autotile quarters for A1 water and A3/A4
  walls), with part roofs composited over the ground the same way (grid
  tiles and stretched UV faces, z-ordered), falling back to occupancy
  colour blocks only where art is missing. Roofs read as floors and A1
  water blocks without one, so the castle is walkable and the moat is
   not. `ruby scripts/rpgu2u/testbed_check.rb path/to/Project` validates
   a project against the real format.

### Ren'Py

- A **Ren'Py** visual-novel project (a folder with `game/**/*.rpy`) is
  recognised and boots into its title menu: the script subset (labels, say,
  menus, scene/show/hide, jumps) runs as a small interpreter rendering
  dialogue and choices through the RGSS stack, sized from the project's own
  `game/options.rpy` (`mruby-renpy`). Game state runs on a Python
  expression subset: `default`/`define`, `$` lines, `python:` / `init
  python:` blocks (assignments to names, attributes, subscripts, slices and
  tuples, chained `a = b = 0`, calls, `if`, `for`/`while` with `else`,
  `break`/`continue`, `def` with defaults, `*args`/`**kwargs` and `return`,
  `class` with methods and single inheritance, `try`/`except`/`finally` and
  `raise`, `import random [as r]`), `if`/`elif`/`else`, `while`,
  conditional menu choices and `[expr]` in dialogue, captions, screen text
  and names (nested brackets, `!r!s!t!i!q!u!l!c`, `:format`, `[[`); a say's
  speaker may be an expression (`store.e`, `cast[0] happy "..."`);
  `persistent.*` fields
  are kept in `save/persistent`. Expressions take lists, dicts, subscripts
  and slices, `x if c else y`, `lambda`, list/dict/set comprehensions and
  generator expressions, the builtins `len str int float abs min max round
  bool range list tuple set dict enumerate sum any all sorted reversed zip
  map filter isinstance issubclass type iter next hash getattr divmod chr ord
  hex repr pow callable print` (`round` rounds halves to even, as Ren'Py 8's Python 3),
  `renpy.random.randint/choice/random/shuffle/sample/uniform/randrange`,
  `math.floor/ceil/sqrt`, `dict.fromkeys`, common list/str/dict methods,
  `str.format`, `%` formatting, f-strings and `[a:b:step]` slices; `del`,
  `assert`, `nonlocal`, one-line bodies and class dunder methods
  (comparisons, operators, `__contains__`, `__iter__`/`__next__`,
  `__hash__`/`__eq__` for dict keys, `__getitem__`, `__call__`, `__bool__`,
  property setters) work. Generators (`yield`, `yield from`, `(yield)` in
  an expression, `send`, `throw`, `close` running `finally`, a
  `return` value on `StopIteration`) run lazily, so endless ones work with
  `next`, `zip`, `break` and `itertools.islice`/`count` (a full drain stops
  at 100000 values, logged); `renpy.pause`/`renpy.say` wait for the player
  anywhere in a `python:` block, inside `if`/`for`/`while`/`def`, a
  generator or a `sorted`/`min`/`max`/`map`/`filter` key too, and work
  as values (`clicked = renpy.pause(2)` is True when the player ended it);
  `renpy.display_menu(items)` waits for a choice and returns its value
  (`None` marks a caption; optional menu arguments are unsupported).
  Characters and transitions are values too, so a speaker or `with_=` held
  in a local works and `who(what, interact=False)` can be called;
  `Character(...)` works in Python, a say's speaker may be a variable
  holding one (saved and rolled back), and `dynamic=True` / `[var]` names
  read the store at each line; `renpy.call`, `renpy.full_restart`,
  `MainMenu`, `renpy.jump`, rollback and load drop a waiting block, running its
  `finally` blocks and closing the generators it left paused (as CPython
  does: after the `finally` blocks, innermost frame first; a generator a
  statement, a returning call or a finished block drops is closed then, one
  a caught exception's traceback holds when its handler ends; one the store,
  a screen, a pending call or a rollback step holds, even inside a
  `zip`/`map`, is kept); `renpy.show_screen`/`hide_screen` work from Python;
  exception classes are values (`isinstance(e, ValueError)`). Subsets of
  `re` (Python syntax over Onigmo; `\w`/`\d` are ASCII-only), `datetime`
  (date/datetime/timedelta, `strftime`) and `os.path` (`exists` against the
  game folder and archives; `os.environ` reads empty) are provided. Classes
  may subclass `Action`, `BarValue`, `InputValue` and `renpy.Displayable`:
  a screen runs such an action, draws the bar's `ui.adjustment`, edits the
  input value, and renders the displayable (`renpy.Render`, `Solid`), sending
  it mouse and `renpy.timeout` events. Sets support `add`, `discard`,
  `remove`, `update`, `clear`, `copy` and `pop`. Class instances are saved by class name and
  attributes, shared references and cycles kept (a class gone at load gives
  None, logged). `with` runs only over a class with
  `__enter__`/`__exit__`; other Python (other modules and calls) is skipped
  with a log line. Compiled `.rpyc` scripts (loose or inside `.rpa`
  archives) run when there is no `.rpy` of the same name, their `transform`,
  `show ...:` ATL and `screen` blocks included (checked against files built by
  Ren'Py 7.4 and 8.5); a tree where no script loads is refused.
  `ruby scripts/renpy/testbed_check.rb path/to/Project` parses every
  script and reports what the subset skips;
  `ruby scripts/renpy/sdk_games_check.rb path/to/renpy-sdk` plays the SDK's
  own `the_question` and `tutorial` headless and lists what they hit.
  In `.rpy`, `renpy.register_statement` supports `parse` and `execute` for
  single lines and inline `block="script"` bodies. The lexer supports `word`,
  `keyword`, `integer`, `string`, `rest`, `require`, `eol` and `expect_eol`.
  Custom block parsers and `next` callbacks are unsupported.
- Saves go to `save/<n>.rpysave` in the project: slot 1 is an autosave at
  every line (title **Continue**), cancel at a line saves to slots 2–4, and
  title **Load** resumes any slot.
- Player controls: L (Q/PageUp) rolls back a line (64 steps, vars, sprites,
  music, shown screens and call scopes included), R (W/PageDown) opens the history of shown lines, held
  Ctrl skips (all text, not only seen) and A (C key) toggles auto-forward.
  The mouse wheel rolls back (up) and advances (down) in the SDL builds (desktop and browser).
- `with dissolve` / `fade` / `flash`, `Dissolve(t)` and `Fade(out, hold, in)`
  blend the screen change; `move`/`ease`/`movein*`/`moveout*`, wipes, slides,
  pushes, irises, `vpunch`/`hpunch`, `pixellate`, `ImageDissolve`,
  `ComposeTransition` (move/dissolve sides; moves under a wipe or move),
  `MultipleTransition` (a nested one runs its last phase) and `AlphaDissolve`
  (its control as a still mask) animate it, also from `renpy.transition` /
  `renpy.with_statement`, `nvl show/hide <t>` and
  `config.adv_nvl_transition`/`nvl_adv_transition`. Confirm skips; other
  transitions cut instantly.
- `pause` / `renpy.pause()` wait for confirm, `pause N` for N seconds (confirm
  skips unless `hard`), also inside `python:` blocks; `window show/hide/auto`
  keep or drop the empty say window. In a say or NVL
  line `{w}`/`{w=N}` and `{p}` wait mid-line, `{nw}` runs on, `{fast}` skips
  the earlier waits, `{i}`/`{u}`/`{s}` are drawn and `{space=N}`/`{vspace=N}`
  leave gaps; unknown tags are
  dropped with a log line. Text types out at `preferences.text_cps` /
  `config.default_text_cps` (0, instant, by default), `{cps=N}` / `{cps=*N}`
  and `Character(what_slow_cps=)`, in the say window, on the NVL page and
  for `centered`; confirm shows the rest at once, and a typing menu caption
  finishes before a choice can be picked. `menu (nvl=True):` and `define menu
  = nvl_menu` put the choices on the NVL page.
- Audio: `play`/`queue`/`stop` for `music` (the BGM channel; playlists loop,
  `queue` follows the current track, `noloop`, `fadein`, `stop ... fadeout`,
  `volume`), `sound`/`audio` (SE; `loop` uses BGS) and `voice`, the `voice`
  statement, `renpy.music.play/queue/stop/set_volume`, `renpy.sound.play` and
  `config.main_menu_music`. Overlapping sounds, fades between tracks and
  other channels are logged, not played. Rollback and saves keep the
  playlist, its current track, the loop flag and the queue; the track
  resumes near where it was (where the backend reports a position).
- Voice plays on the BGS channel, stopped at the next line unless `voice
  sustain`, named through `config.voice_filename_format` and muted for a
  `Character(voice_tag=)` listed in `persistent._voice_mute`. BGS is the
  only spare channel: a looping sound and a voice cut each other off, and a
  voice whose length the file does not give (not WAV, Ogg Vorbis or Opus)
  plays on SE instead, where stopping it stops sounds too.
- `show ... at` places sprites with the built-in position transforms
  (`left`, `right`, `center`, `truecenter`, `top`, `topleft`, `topright`,
  `offscreenleft`, `offscreenright`; bottom-centred by default). `transform`
  and `show ...:` ATL blocks animate position, alignment, alpha and zoom with
  `linear`/`ease`/`easein`/`easeout` (crop too), `pause`, `repeat`,
  `parallel`, weighted `choice`, `on` handlers and `event` (`on hide` and
  `on replaced` keep the outgoing image until the handler ends); other ATL lines
  and transforms are skipped with a log. Dialogue and NVL text
  word-wrap to the window (CJK breaks between characters); a say line too
  long for half the screen pages on confirm, and a full NVL page clears.
- `call screen` / `show screen` / `hide screen` run a screen-language subset:
  `vbox`/`hbox`/`frame`/`window`/`fixed`/`grid`/`side` laid out with their
  position and size properties, `text`, `textbutton`, `imagebutton`, `add`,
  `null`, `if`/`for`/`use`/`$`/`default`, `key` (Escape) and `timer`;
  actions `Return`, `Jump`, `SetVariable`, `SetScreenVariable`, `Show`/`Hide`.
  `viewport`/`vpgrid` clip and scroll vertically (up/down, the wheel with `mousewheel`,
  dragging non-interactive content with `draggable True`, or hovering near an edge
  with `edgescroll (distance, speed)` in pixels and pixels per second). `bar`/`vbar`
  draw their value (`AnimatedValue` moves to it over its delay; a `VariableValue`/`FieldValue`/`Preference` bar moves with left/right
  and the mouse, also in a `show screen` HUD over running dialogue), `button:`
  blocks, `imagemap` (`hotspot`s pick like buttons, `hotbar`s like bars, cut
  from the state images or `auto`), `on "show"`/`"hide"` and `at` (static position and alpha; ATL is
  drawn at its end) work, and screen text wraps to its container. `input` and
  `renpy.input()` take typed text (Backspace, Enter, a blinking caret moved by
  Left/Right/Home/End, Ctrl+Left/Right for word jumps, Delete, Shift+Enter for `multiline`,
  `length`/`allow`/`exclude`/`mask`/`pixel_width`,
  Variable/ScreenVariable/Field/Dict `InputValue`s, `changed`; no clipboard) in the SDL builds; elsewhere (Wio, PSP, the terminal)
  `renpy.input()` returns its default, as does the headless choice probe;
  its `with_none` (else `config.implicit_with_none`) runs the `with None` after it,
  and its `screen=` (else the game's `input`) is used when the game defines it.
  `MainMenu()`/`Quit()` ask yes/no (`layout.MAIN_MENU`/`QUIT`) through the
  game's `confirm` screen or a built-in prompt unless `confirm=False`. A
  Character's `ctc`/`ctc_pause`/`ctc_timedpause` (an image name or `Text()`,
  `ctc_position` nestled/nestled-close/fixed) or the game's `ctc` screen
  shows once a line waits for a click. The mouse
  hovers and clicks screen buttons, menu rows and save slots, and a click
  advances dialogue.
  The game's own `main_menu` (`Start()`/`Start("label")`, `ShowMenu("load")`,
  `Continue()`/`FileLoad(slot)`, `Quit()`) and
  `choice` screens replace the built-in title and menu window when every
  statement in them is supported; a `say` screen whose `what` text is placed
  draws the window background, namebox and name, and the dialogue at its
  own places (otherwise it only moves and sizes the built-in window).
  `style` statements (`is` inheritance, `style_prefix`, `style "name"`,
  `properties gui.*_properties(...)`) and `define gui.*` values place them
  and style labels, bars/sliders, scrollbars and inputs, so the standard
  project template's screens work; `Frame` backgrounds are 9-sliced,
  `Image()` ones keep their size. `font`, `gui.text_font` and `{font=}` load
  a TTF from `game/`. `config.overlay_screens` (the template's
  `quick_menu`) show with the say window; their Back, History, Skip, Auto,
  Save, Q.Save, Q.Load and Prefs buttons work with the mouse (hover uses
  `hover_color`), or with left/right and confirm at a line.
- Preferences: `ShowMenu("preferences")` (the quick menu, the title, or the
  Preferences row after the save slots that cancel at a line opens) shows the
  game's `screen preferences` when it is supported, else a built-in one:
  display (no fullscreen; logged), unseen-text and after-choices skipping,
  and bars for text speed, auto-forward time and music/sound/voice volume.
  Values (also `preferences.x = ...` and `preferences.set_volume()`) are kept
  in `save/persistent`, are not rolled back, and apply at once. Skipping stops
  at lines never seen (`save/seen`) unless unseen text is skipped too.
  `Preference()` also runs transitions (none cuts every blend), mixer mutes
  and main volume, rollback side, auto-forward after click, wait for voice,
  voice sustain, begin skipping, emphasize audio (music ducks under a voice),
  show empty window, high contrast text, and font size / line spacing (dialogue,
  history, menus, the game's screens and the input box, redrawn at once).
  Self/clipboard voicing,
  `gl *`, system cursor and the other host settings are kept but have no effect
  (logged); fullscreen, `display` scales and the joystick/renderer/accessibility
  menus are logged as not supported. Bars follow a mouse drag. `SetVoiceMute`,
  `ToggleVoiceMute`, `VoiceReplay` and `PlayCharacterVoice` work, and the
  built-in title has a Preferences row.
- Labels take parameters (`label greet(name, polite=True):`, bound for the
  call and restored at its return, also after a rollback or a load); `call`/`jump expression`, `call ... from`,
  menu captions, `menu name:` and local labels (`label .x:`, `jump .x`) work.
  `translate` blocks for other languages are skipped. `image` takes colours /
  `Solid`, `Composite`, `Transform` (zoom, alpha, align, crop, rotate),
  `im.Scale` and `im.Flip`, `image x:` frame animations and `layeredimage`
  (`always`, groups, `default`, `auto`, `if_*`/`when`, `if` layers; layer
  properties are logged, not applied); `Character(image=)` shows its `side`
  image. Say attributes (`e happy "..."`, `e @ sad "..."`, `-attr`) and `show`
  swap a shown image's attributes as Ren'Py does, and a say takes `with`.
  A say's attributes on a hidden tag pick its side image and the next `show`;
  an ambiguous `show` is logged and skipped.
  `transform t(x=0.5):` takes arguments (`at t(0.2)`); ATL also sets `rotate`
  (adding to a rotated image's own; `rotate_pad`, `transform_anchor`),
  `xoffset`/`yoffset` and `crop`.
  `show layer master at t` and `camera at t` (or an ATL block) move, zoom,
  turn and fade the background and sprites, `show layer screens` the drawn
  screens (pointer hits stay put); they are kept in saves and rollback.
  Other layers are logged.
  `Movie` is logged, not drawn.
- Experimental: built with `-DRENPY_NATIVE_PY=ON` and run with
  `RENPY_NATIVE_PY=1`, `python:` blocks and `$` lines run on nfcxx's
  nfcast-py instead (`renpy.pause`/`say`/`jump`, Characters and the other
  `renpy.*` calls reach the game; a block it cannot compile falls back).
  Functions and classes a block defines stay in that engine.

### Window title
- The window is named after the game that is running, so the desktop (and the
  browser tab, in the WebAssembly build) says which project is loaded. Each
  maker's boot reads it from where that maker keeps it: RPG2000/2003 from
  `RPG_RT.ini`'s `GameTitle` (decoded from CP932, like the rest of a 2000/2003
  project), XP from `Game.ini`'s `Title`, VX / VX Ace from the database's
  `System#game_title`, and MV / MZ from their own `Scene_Boot`, which assigns
  `$dataSystem.gameTitle` to `document.title`
- A project with no title of its own is named after the folder it was loaded
  from; before any game is loaded — and for a boot that never gets far enough to
  read one — the window says **RPG Maker Clone**
- A running game can rename the window: `RGSS.window_title = "..."` from Ruby,
  or (for the JavaScript makers) any `document.title` assignment, the way an MV
  plugin retitles the page. The terminal backends below have no window to name,
  so there the title is simply recorded and readable back through
  `RGSS.window_title`

### Terminal gaming
- Render the game to a terminal instead of an SDL window, using either the DEC
  **sixel** protocol or **iTerm2's inline-image** protocol
- Run with `--sixel` (optionally `--sixel_scale=N` to upscale the picture):

  ```sh
  ./rpg_maker_clone --sixel --sixel_scale=2 --game_dir path/to/game
  ```

- Or with `--iterm` (optionally `--iterm_scale=N`), which encodes each frame as
  a PNG and works in terminals that don't speak sixel — including **VS Code's
  integrated terminal**:

  ```sh
  ./rpg_maker_clone --iterm --iterm_scale=2 --game_dir path/to/game
  ```

- Controls: arrow keys or `WASD` to move, `Z`/`Enter`/`Space` to confirm (C),
  `X`/`Esc` to cancel (B), `C` for the A button, `L`/`R` for the shoulder
  buttons (DebugMenu page/block jumps, the debug editors' layer/mode
  switches, shop and formation-change scrolling, ...), `Q` or `Ctrl-C` to
  quit. The same reference is drawn as a one-line legend on the top row
  above the game image
- The Test Play debug keys (see "Map exploration" above) work here too, held
  the same hold-to-repeat way the movement keys are: `T` stands in for Ctrl
  and `F` for Shift, since a raw terminal cannot tell a genuine Ctrl/Shift
  modifier apart from an ordinary keypress (and Ctrl-C is already bound to
  quit). `F9` opens the debug menu directly — most terminal emulators forward
  it as a real function-key escape sequence, the same way `F12`'s
  return-to-title already works here
- `F8` (bug report, see "Map exploration" above) works here too, the same
  function-key escape sequence as `F9`/`F12` — terminal key handling matches
  the SDL desktop backend for the whole F5-F9/F12 set
- `--sixel` works in terminals such as `xterm -ti vt340`, mlterm, foot, WezTerm
  and Windows Terminal; `--iterm` works in iTerm2, WezTerm and VS Code
- Either backend draws its emit rate (frame size, MB/s, fps) on-screen just
  under the control legend, refreshed about once a second; this is on by default
  and can be turned off with `--noterm_stats`
- Both backends also show a **log console** above the game image that mirrors
  the engine's `ng-log` output on-screen — otherwise those messages would land
  on `stderr` and scribble over the terminal picture. The last few messages are
  tailed (newest at the bottom, coloured by severity: dim info, yellow warnings,
  red errors). On by default; turn it off with `--noterm_console` or change how
  many rows it reserves with `--term_console_lines=N` (default 5). Like the
  profiler below, the log console and the stats overlay (`--term_stats`) are
  test-play-only: they need either the project's own `Game.ini` `[Game]
  Test=1` or an explicit `--test_play`, and are silently disabled otherwise:

  ```sh
  ./rpg_maker_clone --sixel --test_play --term_console_lines=8 --game_dir path/to/game
  ```

### Editing project data as text

- `scripts/lcf/text_convert.rb` converts a project's `.ldb` (database),
  `.lmu` (map unit) or `.lsd` (save) between the original binary format and a
  human-editable YAML text form, schema-checked against `mruby-lcf/mrblib/
  schema.rb` in both directions — the map itself stays a visual, in-engine
  edit (see the F9 debug menu's Map viewer above; tile painting has no good
  text form), but everything else — actor/item/skill tables, map dimensions,
  event pages, system settings — round-trips through text:

  ```sh
  ruby scripts/lcf/text_convert.rb to_text   RPG_RT.ldb database.yml
  # edit database.yml in any text editor
  ruby scripts/lcf/text_convert.rb check     database.yml   # validate without writing
  ruby scripts/lcf/text_convert.rb to_binary database.yml   RPG_RT.ldb
  ```

  An unedited file round-trips byte-exact; an edited one is validated first
  (unknown fields, wrong types, malformed event/move-command entries — every
  problem found is reported, not just the first) and only written once it's
  clean. This is still the *original* RPG Maker 2000/2003 LCF format on
  disk — the text form is a local editing convenience, never a competing
  project format. `.lmt` (the map tree) is text-exportable but not yet
  binary-writable (see `docs/adr/0055-lcf-text-convert.md`). Covered end to
  end, with no test-bed project required, by `scripts/
  lcf_text_convert_check.rb`.

### Profiling

- Debugging tooling, so it only runs during test play: either the project's
  own `Game.ini` `[Game] Test=1` or an explicit `--test_play` is required, or
  the flags below are ignored
- Measure where frame time goes with the built-in CPU/memory profiler, enabled
  with `--profile`:

  ```sh
  ./rpg_maker_clone --test_play --profile --game_dir path/to/game
  ```

- About once a second (tune with `--profile_interval_ms=N`) it prints a summary
  line to stderr, e.g.:

  ```
  [profiler] fps=60.0 frame(work) avg=3.21ms max=8.40ms n=60 | mem rss=45.20MB heap_used=1.83MB live_blocks=48213 allocs/s=91234 | types: String=18234 Array=9021 Object=4110 Hash=812 | sections: scene.update avg=1.90ms max=6.10ms n=60 (59%) gfx.draw avg=0.80ms max=1.20ms n=60 (25%) gfx.zorder avg=0.20ms max=0.90ms n=17 (6%)
  ```

- `frame(work)` is per-frame CPU time (the frame span minus the fps-cap sleep);
  the `sections` list is the bottleneck breakdown — `scene.update`,
  `input.update`, the `gfx.*` phases of `Graphics.update`, the `map.*` phases
  of the RPG2000 map scene and the `audio.*` asset-load/poll path — sorted
  hottest first, each with its average/max time and share of the frame. Only
  the **top eight** sections fit on the line, so use the Chrome trace below to
  see the cheap ones. The memory
  fields cover process RSS, the heap and mruby allocation churn (live
  blocks and allocations/sec; the allocation counters need the native build).
  `types` is the mruby heap broken down by object type (Ruby class), most-live
  first and also capped at eight — a live population count straight off the
  GC's own per-type counters (`the pinned fork commit (mruby-gc-type-live-counts, docs/patch-fork-tracking.md)`), not
  a sampled walk: no extra GC pass and no extra heap scan, so it costs nothing
  beyond the existing `--profile` overhead. `RGSS::Profiler.stats` exposes the
  uncapped breakdown as `:object_types` (a Hash of class name to `:live` and
  cumulative `:allocs`), and a Chrome trace mirrors it as a `mruby_types`
  counter series
- Game/engine Ruby code can time its own hot spots with
  `RGSS::Profiler.section("name") { ... }`, and read the live numbers back as a
  Hash with `RGSS::Profiler.stats`
- For a visual timeline, export a **Chrome trace** with `--profile_trace=FILE`
  (implies `--profile`):

  ```sh
  ./rpg_maker_clone --test_play --profile_trace=trace.json --game_dir path/to/game
  ```

  Every frame and section is streamed as a Chrome Trace Event and the memory
  samples as counters. Open the file in `chrome://tracing` or
  [ui.perfetto.dev](https://ui.perfetto.dev) to see the frames and their
  sections as a flame chart with memory graphs underneath. Ruby code can trace a
  specific window (e.g. one battle) with
  `RGSS::Profiler.trace_start("trace.json")` / `RGSS::Profiler.trace_stop`. The
  stream stays loadable even if the process is killed mid-run, so it is safe to
  trace a long session and stop it with `Ctrl-C`. Alongside `mruby_types`
  (live counts, which rise and fall with GC) each sample also writes
  `mruby_type_allocs`: the same per-type breakdown as **cumulative**,
  never-reset allocation counts, so diffing two samples' values by their
  timestamps gives a real per-second (or per-frame, dividing by the frame
  count over the same span) allocation *rate* — exactly what
  `scripts/rpg2k/alloc_regression_check.rb` checks
- [`docs/profiling.md`](docs/profiling.md) records a measured baseline for the
  RPG2000 map scene — what the sections above currently say, which one is the
  bottleneck, and why moving audio to another thread does not help the frame
  rate (SDL_mixer already mixes on its own thread; only asset load blocks the
  game loop)
- `scripts/rpg2k/alloc_regression_check.rb` boots the engine against a real
  game, samples `mruby_type_allocs` at two points in a steady window and fails
  if the measured per-second Array/Proc/env allocation rate exceeds a ceiling
  set from the RPG2000 map scene's own measured baseline — a regression guard
  for the per-frame object-churn fixes documented in `changelog.d/`, so a
  reverted one (or a new per-frame `.each { }`/throwaway-Array pattern) shows
  up as a failing check instead of just a quieter frame budget nobody notices

### Performance

- Symbol and factory value walks reuse immutable instruction read-register lists; see [symbol flow](docs/bc2cpp-ir-symbol-flow.md).
- Closed-build method pruning includes fixed-owner, fixed-name native registrations backed by lambdas and templates; see the [unified method-table inventory](docs/bc2cpp-method-table-inventory.md).
- Core method pruning also removes unreachable native aliases after initialization while preserving their source methods; see the [reachability rules](docs/bc2cpp-unregistered-methods.md#core-rom-entries).
- Core reachability reads both Ruby alias operands from the RITE binary, so an alias no longer retains unrelated method definitions in the same class body.
- Closed builds also prune unreachable compiled core Ruby methods, while retaining explicit public calls, direct compiled calls and keys shared with ROM tables.
- Verified Math domain-error labels no longer retain otherwise-unused methods in closed builds; changed or ambiguous helper implementations keep the conservative scan.
- RPG2k-only builds omit unused Marshal, Struct, Kernel-extension and random gems; multi-format builds retain their game-script dependencies. See the [dependency matrix and checks](docs/rpg2k-dependencies.md).
- Further compiler Array-allocation candidates, sequencing and validation gates are documented in the [optimization plan](docs/bc2cpp-array-allocation-plan.md). These changes are proposed.

- LCF schema-kind membership checks use bit positions to avoid temporary large Integer intersections; see [LCF masks](docs/bc2cpp-lcf-mask-performance.md).

- Inline-loop scope checks scan brace bytes without temporary character Strings; see [register output](docs/bc2cpp-register-output.md).

- Constant analysis shares frozen builtin class sets to avoid repeated singleton allocations; see [constant facts](docs/bc2cpp-ir-constant-facts.md).

- Compiler name operands share frozen String storage, and operand lookup indexes are shared by schema to reduce heap allocations; see [name storage](docs/bc2cpp-name-storage.md).

- Compiler opcode dispatch uses a shared Symbol vocabulary; name operands and reports keep their String format. See [opcode representation](docs/bc2cpp-opcode-symbols.md).
- Host-rooted generation can write per-registration retention reasons with `BC2CPP_MAIN_REPORT`; see [named registration reports](docs/bc2cpp-main-roots.md#explain-named-registrations).
- Closed builds can [prove initializer slots unnecessary](docs/bc2cpp-initializer-tables.md); host reachability also accepts [target-preprocessed native inputs](docs/bc2cpp-main-roots.md#use-the-targets-preprocessed-native-inventory).
- Compiler argument counts stay numeric through analysis and dispatch, with explicit keyword/splat flags; see [typed call counts](docs/bc2cpp-typed-argc.md). Argument-register span queries use primitive Integer readers to avoid temporary shape objects.

- Pooled and interpolated Symbols retain their register types, and keyword presence tracks both boolean classes; see [Symbol class proofs](docs/bc2cpp-symbol-class.md).

- Immediate operand analyses use decoded Integers without temporary numeric Strings; see [typed immediates](docs/bc2cpp-typed-immediates.md).
- Static owner dispatch recognizes boxed literal arguments as well as locals; see [dynamic dispatch proofs](docs/bc2cpp-dynamic-site-census.md).
- Proven Ruby receivers bypass incompatible native drawing and setter guards; see [dynamic dispatch proofs](docs/bc2cpp-dynamic-site-census.md).
- Record-hash reads propagate proven object classes through downstream class pools; see [dynamic dispatch proofs](docs/bc2cpp-dynamic-site-census.md).
- Proven native receivers bypass incompatible Ruby dispatch arms; see [dynamic dispatch proofs](docs/bc2cpp-dynamic-site-census.md).
- Monomorphic embedded-object calls reuse exact receiver proofs to remove class guards; see [dynamic dispatch proofs](docs/bc2cpp-dynamic-site-census.md).
- Audited core calls reuse Fixnum argument proofs to remove redundant guards; see [dynamic dispatch proofs](docs/bc2cpp-dynamic-site-census.md).
- Stable class/module arguments remove redundant guards in `is_a?` and `kind_of?`; see [dynamic dispatch proofs](docs/bc2cpp-dynamic-site-census.md).
- Proven Symbol names remove redundant guards and dispatch in `respond_to?`; see [dynamic dispatch proofs](docs/bc2cpp-dynamic-site-census.md).
- Nested block iterator calls use proven literal receivers to remove redundant class tests; see [dynamic dispatch proofs](docs/bc2cpp-dynamic-site-census.md).
- The bc2cpp CI check queue starts longer checks first to reduce idle time at
  the end of its four-worker group; all checks keep their existing assertions.

- [Type checking](docs/bc2cpp-type-check.md) reuses context class decoding and skips
  discarded C++ assembly while retaining method compilation and report diagnostics.
  Reusable leaf evaluations avoid repeated context dataflow without sharing root
  graph admission or round budgets. Prepared RBS indexes share signature lookup
  across methods while keeping their inference state separate. Context argument layouts
  and call-site keyword layouts are indexed per bytecode body while argument
  values remain context-specific. Settled method lookup also shares ancestor paths,
  simple names and Ruby owner sets to reduce allocation pressure.
  IR-to-RBS class-name lookups reuse the Symbol's frozen spelling instead of
  allocating temporary Strings; see [class-name boundaries](docs/bc2cpp-class-name-boundaries.md).
  [Derived identifier caches](docs/bc2cpp-derived-name-reuse.md) also reuse C++ method,
  field and storage names and lexical scope paths while preserving probe rollback and embedding context.

- [Native signature markers](docs/bc2cpp-native-marker-cache.md) reuse parsed comment
  contents in a bounded cache while preserving member overrides and mutable fixture inputs.

- Context typing reuses evaluations while callee states and return masks remain
  unchanged within one root graph, retaining the original solver budgets.

- Constant-typing fixture variants reuse the report renderer while running each
  compiler in its own process; the positive case still exercises the report CLI.

- Enumerator call indexing follows finite Symbol name sets through branches, moves, loops and handlers; see [enumerator target flow](docs/bc2cpp-enum-target-flow.md).
- Legacy bc2cpp method definitions follow the actual method register through control flow; see [definition value flow](docs/bc2cpp-def-value-flow.md).
- [IR instruction checks](docs/bc2cpp-ir-instruction-checks.md) share explicit
  bytecode construction and assertion reporting across exact-class, container
  shape and control-flow soundness checks. Compiler fixtures remain isolated.

- Block capture metadata reuses immutable upvar and block-level indexes across
  compilation probes while keeping embedding eligibility and emitted registrations
  specific to each compilation. See [ADR 0528](docs/adr/0528-block-capture-index.md).

- A literal Array of one to eight immediates that never leaves its method is kept in
  a C++ buffer instead of a heap Array, when escape analysis and the element and use
  checks prove it. `BC2CPP_STACK_TUPLES=0` disables it. See
  [ADR 0545](docs/adr/0545-bc2cpp-stack-tuple-arrays.md).

- Mask diagnostics reuse immutable class-bit positions and primitive name tables
  while preserving registration order and private shape names; see [type checking](docs/bc2cpp-type-check.md).

- Numeric dataflow shares read-only first incoming states, avoiding redundant
  state-array copies while retaining independent updates; see [numeric class facts](docs/bc2cpp-ir-numeric-classes.md).

- Receiver unions reuse indexed class-bit members instead of scanning every
  registered class, with bounded decoding caches that follow lazy registration.

- The [host IR fact suite](docs/bc2cpp-ir-instruction-checks.md) shares library
  loading across exact-class, container, numeric, return-site and origin-transfer
  checks with isolated case namespaces and no compiler requirement.

- The [IR block check suite](docs/ci.md#ir-block-fixtures) shares one Ruby
  process across capture, callback, yield and block-operand checks while keeping
  each fixture program isolated. Host checks run even without `MRBC`.
- [CI proof reuse](docs/ci.md#reusing-the-static-dispatch-proof) restores older
  lists as seeds for a fresh proof and emits retention summaries and entry rows
  from one analysis. All bc2cpp jobs enable YJIT for their host Ruby work.
- The [bc2cpp CI gate](docs/ci.md#bc2cpp-job-setup-and-check-scheduling) uses a
  dedicated host tools shell, generates base RBS once, and runs checks with two
  workers sharing a prepared fixture library. Per-command timings appear in the
  job summary. Related constant-typing fixtures share compatible whole-program
  analyses in one [suite](docs/ci.md#constant-typing-fixtures). The
  [constant-proof suite](docs/ci.md#constant-proof-fixtures) groups declared and
  lexical constant checks with isolated source fixtures. Small MRBC checks use a
  [shared fixture harness](docs/bc2cpp-fixture-checks.md) for compiler discovery,
  temporary programs and assertion summaries, including symbol flow, upvar walks
  and bytecode constant resolution. Argument, ivar and context-result checks use
  a shared [type-check JSON runner](docs/bc2cpp-fixture-checks.md#type-check-report-fixtures)
  with independent programs and feature-toggle comparisons.
- [Base RBS generation](docs/bc2cpp-base-rbs.md) scans native sources with up to
  two worker processes by default. Both base generators accept `--jobs N`,
  including `--jobs 1` for serial generation. Clang AST extraction runs only
  for files with registered function bodies that need return analysis.

- The [check-registration audit](docs/ci.md#check-registration-audit) detects
  missing or duplicate bc2cpp registrations and distinguishes host checks from
  required compiler fixtures. Existing deferred audits have explicit reasons.

- bc2cpp shares foreign Ruby method-name scans across closed-world proof queries,
  avoiding a repeated AST walk for every queried name. Its name visitors dispatch
  on Prism's existing Symbols to avoid temporary Strings for ordinary calls. See
  [foreign method scanning](docs/bc2cpp-foreign-method-scanning.md) for measurements.

- [Native-result proofs](docs/bc2cpp-native-result-performance.md) reuse immutable
  receiver-class snapshots and avoid temporary bignum membership tests.

- [Native base RBS scanning](docs/bc2cpp-native-scanning.md) jumps between braces
  during body extraction and avoids redundant owner-pattern matches.

- [Behavioral installer checks](docs/ci.md#behavioral-installer-fixtures) share
  registry setup and full-core code-shape/runtime analysis while preserving
  separate fixture worlds, owner selections and settle policies.
- The [block iterator fixture](docs/ci.md#block-iterator-fixtures) reuses its
  baseline generation for C++ shape checks and interpreted/compiled comparison.
- The opt-in RPG2k compiled-Ruby backend (`RPGMAKER_BC2CPP=1`) is closed-world
  only: it compiles the RPG2000/2003-only psp/wio/maix builds, whose only Ruby
  is the engine's own, and every other build (desktop, wasm, Android) stays the
  plain mruby build ([ADR 0466](docs/adr/0466-bc2cpp-closed-world-only.md)). The closed
  world that CI's `bc2cpp-build` job checks is the sealed RPG2000/2003 desktop host
  (`build_config.rb`'s `closed` build); the device builds are single-format too but are
  not that closed world. It generates
  guarded native call paths from recognized mruby core C methods. It uses
  exact built-in class checks and keeps ordinary Ruby dispatch for subclasses,
  overrides and C bodies the generator cannot prove safe. Single-argument
  paths substitute the compiled call argument, and public frame-independent
  C method implementations can be called directly when their declarations are
  present in mruby headers. The Hash `__delete` path preserves the core
  wrapper's call-info side effect while calling mruby's public deletion
  helper. A one-argument Array `push` send follows the exact fast branch in
  mruby's wrapper; a one-argument `concat` send uses its public Array
  conversion and concatenation helpers. Other arities keep ordinary dispatch.
  Closed-world typed calls can also resolve public methods inherited through
  proven included or prepended modules, with an exact receiver-class guard and
  dispatch fallback. Class construction lookup also follows the innermost
  matching class constant in Ruby lexical scope, then a proven top-level
  binding. See
  [`docs/adr/0177-bc2cpp-native-expression-devirtualization.md`](docs/adr/0177-bc2cpp-native-expression-devirtualization.md),
  [`docs/adr/0178-bc2cpp-generated-argument-expressions.md`](docs/adr/0178-bc2cpp-generated-argument-expressions.md),
  [`docs/adr/0179-bc2cpp-generated-hash-delete.md`](docs/adr/0179-bc2cpp-generated-hash-delete.md),
  [`docs/adr/0180-bc2cpp-generated-array-push.md`](docs/adr/0180-bc2cpp-generated-array-push.md),
  [`docs/adr/0181-bc2cpp-generated-public-c-methods.md`](docs/adr/0181-bc2cpp-generated-public-c-methods.md),
  and [`docs/adr/0203-bc2cpp-unique-class-names.md`](docs/adr/0203-bc2cpp-unique-class-names.md).
  On closed-world (psp, wio, maix) builds the else arm of a guard on a stable class
  constant (`Klass.new`, `is_a?(Klass)`, `Klass === x`) logs a `[RPG2k]` guard violation
  and raises instead of dispatching; see
  [`docs/adr/0290-bc2cpp-guard-violation.md`](docs/adr/0290-bc2cpp-guard-violation.md).
  The [soundness contract](docs/bc2cpp-soundness.md) limits which runtime errors compiled code may raise:
  the error mruby would raise, or a named proof-violation error that is never silent.
  A literal-block send (`rows.each { }`) to an exact `Array`, `Hash`, `Range` or `Integer` calls the compiled
  core iterator directly, also when the block sits inside an inlined loop body, and drops its by-name fallback
  when the receiver class is proven and the block cannot reach a Fiber yield; see
  [`docs/adr/0270-bc2cpp-block-core-direct-arms.md`](docs/adr/0270-bc2cpp-block-core-direct-arms.md) and
  [`docs/adr/0310-bc2cpp-block-arm-reach.md`](docs/adr/0310-bc2cpp-block-arm-reach.md).
  A send with no block to a receiver proven an exact `Array` or `Hash` (the else of the inline `[a, b].max`,
  `uniq`, `fetch`, ...) calls the compiled core body directly when that body cannot suspend a Fiber, with no
  by-name send left; `BC2CPP_CORE_EXTEND=0` returns the earlier output; see
  [`docs/adr/0314-bc2cpp-core-exact-direct.md`](docs/adr/0314-bc2cpp-core-exact-direct.md).
  The pooled `Hash#delete` flow-core path (ADR 0323) is covered by the core-exact check; see
  [`docs/adr/0327-bc2cpp-flow-core-hash-delete-checks.md`](docs/adr/0327-bc2cpp-flow-core-hash-delete-checks.md).
  `BC2CPP_INTERFACE_TABLES=1` enables shared, automatically generated dispatch tables for five or more
  eligible exact classes, with adapters for Ruby methods, accessors and audited native entries. Short chains
  retain their existing form; table misses retain the checked fallback. See
  [generated interface tables](docs/bc2cpp-interface-tables.md) for usage and measurements.
  Core collection bytecode can also prove results independent of the receiver
  class, and exhaustive exact class sets select audited native bodies without
  a dynamic fallback; see [core Ruby returns](docs/bc2cpp-core-ruby-returns.md).
  Exhaustive core receiver sets also preserve collection chains: Array/Hash
  `map` results join to Array; see
  [ADR 0348](docs/adr/0348-bc2cpp-core-receiver-union-results.md).
  Fixed positional core calls also preserve memo classes through
  `each_with_object` and Array results through `drop`; see
  [ADR 0349](docs/adr/0349-bc2cpp-core-positional-results.md).
  Calls that return their block's value or their receiver (`RGSS::Profiler.section`, `tap`, `then`) retain their
  result classes through checked RBS declarations; captured slots use a separate helper frame and nonlocal returns
  keep the method-return fallback. See [Block return declarations](docs/bc2cpp-block-returns.md).
  Sends that pass the block as an expression (`reject(&:dead?)`, `each(&block)`) call compiled callees and the core
  block arms directly, with the block converted by `#to_proc` as `OP_SENDB` does; see
  [`&expr` block sends](docs/bc2cpp-explicit-block-args.md).
  A literal block passed to a core body that only calls it (`Array#each`, `each_with_index`, `times`) is built in
  the caller's frame instead of on the heap; see [frame-local blocks](docs/bc2cpp-stack-blocks.md).
  `(a..b).map { |i| ... }` over Integer literals is an inlined counted loop, also inside a nested block's compiled
  body; see [Range#map loops](docs/bc2cpp-range-map-inline.md).
  A literal-block `map`/`each` on any other exact Range with Integer bounds (computed bounds, or one nested in an
  inlined loop body) runs a counted loop into the compiled block instead of Enumerable#collect and Range#each; see
  [Range map/each](docs/bc2cpp-collect-direct.md#range-map-and-each).
  A shared escape analysis (`tools/bc2cpp/escape_analysis.rb`) answers whether the value a creation site makes
  leaves its frame, with callee summaries over a closed world; its first consumer lets a literal block that captures
  locals go to a callee outside the by-name allowlist when the callee provably keeps neither the block nor anything
  that reaches it. `BC2CPP_ESCAPE_ANALYSIS=0` restores the earlier output.
  The [Optcarrot benchmark](tools/optcarrot_probe/README.md) measures optimized
  mruby and bc2cpp builds by default; `OPTCARROT_DEBUG=1` selects the diagnostic
  build, with separate build directories for each mode.
  Benchmark bundles retain upstream CPU dispatch, Fiber PPU, and table
  initialization; workload-specific source rewrites and compiler matchers have
  been removed.
  Native probe builds use a 16,384-pointer GC gray stack;
  `OPTCARROT_GRAY_STACK_SIZE=1024` restores the upstream capacity.
  The benchmark always runs on the validated sealed host (bc2cpp is closed-world only, ADR 0466).
  See [generic IR optimization](docs/bc2cpp-generic-ir-optimization.md) for
  the replacement strategy and measured performance limitations.
  [Compiler profiling](docs/bc2cpp-compiler-data-profile.md) reports host allocations,
  GC, timing and peak RSS; NumericFlow uses integer DFS markers to reduce traversal allocations.
  [Cheap allocations](docs/bc2cpp-cheap-allocations.md) index ENTER fields in place, skip native files that never spell `BasicObject`, and hoist Set-splatted op lists (2.4% fewer allocations).
  [NumericFlow state deltas](docs/bc2cpp-numeric-flow-state.md) keep straight-line states as logged entry changes over two scratch buffers instead of one Array per instruction (2.5% fewer allocations, 12 MB lower peak RSS, same C++).
  [Per-file devirt scans](docs/bc2cpp-devirt-cache-allocations.md) cache `NativeExpressionDevirt`'s native-source scans per file and test LOADI ops without a Regexp (3.4% fewer allocations in a warm temp-world compile).
  [Line passes](docs/bc2cpp-line-pass-allocations.md) drop dead statements and rewrite owner calls by byte offset, without a String per line (4.4% fewer allocations).
  [Cache-load allocations](docs/bc2cpp-cache-load-allocations.md): the outside-token Set is read from the scan cache once per compile, not three times (0.58% fewer warm allocations); the page also explains why NumericFlow's state copies stay `dup`.
  [Prism reader caching](docs/bc2cpp-prism-reader-cache.md) keeps the class-world, initializer and rgss-constructor facts in the scan cache, so a warm compile does not parse `mruby-rpg2k` (8.5% fewer warm allocations).
  [Emitter allocations](docs/bc2cpp-emitter-allocations.md) pass `compile_send`'s options through its layers as one Hash and drop per-instruction temporaries (8.5% fewer allocations).
  [Parse caching](docs/bc2cpp-parse-cache-allocations.md) keeps foreign-Ruby tokens and native RBS table texts in the scan cache (4.9% fewer warm allocations).
  [Small allocation fixes](docs/bc2cpp-small-allocations.md) stat sources once per compile and name registers from a frozen table.
  [Text emission](docs/bc2cpp-text-allocations.md) skips per-line and captured temporary Strings (4.5% fewer allocations).
  [Collection intermediates](docs/bc2cpp-collection-allocations.md) are no longer built only to be iterated or tested.
  [IR query allocations](docs/bc2cpp-ir-query-allocations.md) trims per-call Hashes, keys and copies in the bytecode IR and decoder.
  [Trace and loader allocations](docs/bc2cpp-trace-loader-allocations.md) drop splat forwarding and lexical-name rebuilding from the receiver trace and memoize operand parsing (5.9% fewer allocations).
  [Native-source scans](docs/bc2cpp-devirt-scan-allocations.md) read C text by byte, without per-character Strings.
  Receiver-trace walks run [without per-call closures](docs/bc2cpp-trace-walk-allocations.md).
  [Checked-send emission](docs/bc2cpp-send-emission-allocations.md) rewrites call heads without per-site Regexps.
  [Owner-call formatting](docs/bc2cpp-owner-call-formatting.md) reuses immutable owner lists
  within a bounded generator-local cache and appends arguments without temporary mapping arrays.
  [Native token scans](docs/bc2cpp-native-token-allocations.md) cache each file's identifiers, so a new file rescans only itself (5.1% fewer allocations).
  Generated C++ is [compact](docs/bc2cpp-compact-output.md) by default: its
  `//` proof comments are stripped; `bc2cpp.rb --annotated` keeps them.
  It is [split into translation units](docs/bc2cpp-shards.md) that compile in
  parallel (`BC2CPP_SHARDS`, 4 for the compiled gems and the probe).
  Exception target caches use direct integer lists and small kind masks to reduce
  temporary analysis allocations (see [IR checks](docs/bc2cpp-ir-instruction-checks.md)).
  [Instruction disassembly](docs/bc2cpp-lazy-disassembly.md) is rendered on demand;
  typed IR queries avoid constructing diagnostic operand strings.
  Reaching-definition queries use [bounded integer cache keys](docs/bc2cpp-query-key-layout.md)
  to avoid temporary Arrays on common cache lookups.
  bc2cpp compiles from a typed bytecode IR: instructions are decoded from the
  RITE binary into schema-typed operands, and control flow and register
  definitions are answered by shared `BytecodeIR`/`Irep` queries instead of
  per-pass text scraping, with [binary fixtures that forbid text access](docs/bc2cpp-ir-instruction-checks.md)
  checking the shared queries, including a reaching-definitions query
  (`BytecodeIR.reaching_definitions`) that answers through joins and loops.
  [Method-name flow](docs/bc2cpp-name-argument-flow.md) keeps visibility and
  removal effects precise through local aliases, branches, loops and handlers.
  [Factory analysis](docs/bc2cpp-ir-factories.md) follows Class/Struct factory
  aliases across control flow, recording all possible superclass and member names
  while refusing unknown uses or escapes. Named Struct layouts preserve ordered
  positional Symbol arguments through moves and joins; differing names retain
  conservative accessor definitions without claiming a fixed storage layout.
  [Class-body scope flow](docs/bc2cpp-class-scope-flow.md) requires every reaching
  outer scope to agree before assigning a qualified class or module name.
  The return and receiver class proofs read a body's exits and returned-value
  definitions from the same IR ([return sites](docs/bc2cpp-ir-return-sites.md)).
  [IR value-class inference](docs/bc2cpp-ir-types.md) builds on these definitions
  to union literal and ENTER-created types conservatively across those paths.
  Declaration-aware queries also track required RBS arguments, including nullable,
  union and boolean types, while marking their reliance on signature contracts.
  Report-only checks skip cleanup of discarded C++ text; context-check variants
  reuse the report renderer. A guarded shared setup forks private inference
  variants sequentially before constructing any compiler instance. See
  [CI report work](docs/bc2cpp-type-check.md#report-only-ci-work).
  [IR feedback](docs/bc2cpp-ir-feedback.md) extends contracts to ivars and implicit
  self-call returns, ranks unknown reasons by the files they hit, reports mismatches,
  and exports reviewable inferred return candidates, each method with a provenance
  comment, with `type_check.rb --emit-rbs-suggestions DIR`; `--iterate N` feeds
  accepted returns back for up to N rounds and writes them only once they converge.
  [Call-result propagation](docs/bc2cpp-ir-call-results.md) supplies audited compiler
  results and ordinary typed-receiver RBS return bounds through joins and call chains.
  `BC2CPP_IR_CALL_RESULTS=0` disables that reporting extension for comparison.
  [Receiver source proofs](docs/bc2cpp-ir-source-types.md) also feed independently
  proven ivar reads, constants and incoming arguments into IR feedback.
  `BC2CPP_IR_SOURCE_TYPES=0` disables this source bridge for comparison.
  Reporting also joins [receiver-specific caller arguments](docs/bc2cpp-ir-arguments.md),
  retains [nullable ivar unions](docs/bc2cpp-ir-ivars.md), and propagates
  [container elements](docs/bc2cpp-ir-elements.md) with contract provenance.
  A base class and subclasses that each have ivars share the base's
  [embedded struct](docs/bc2cpp-embed-families.md) (`BC2CPP_EMBED_FAMILIES=0` compares).
  A read of an embedded ivar that every constructor assigns skips its unset-slot test outside the
  [construction reach](docs/bc2cpp-slot-assured.md) (`BC2CPP_SLOT_ASSURED=0` compares).
  Array push, element and same-length slice stores, `rotate!`, Integer `!=` and
  Integer `[]` arms take [inline fast paths](docs/bc2cpp-array-write-inline.md).
  `==` and `%` by a constant power of two take
  [inline Integer arms](docs/bc2cpp-integer-fast-arms.md) ahead of their generic paths.
  `n[i]` on a Fixnum is an [inline bit read](docs/bc2cpp-integer-bit-aref.md) when
  the program's only `Integer#[]` is `(self >> i) & 1`.
  The compiler's own type, class and bounds guards carry
  [branch hints](docs/bc2cpp-branch-hints.md) (`BC2CPP_BRANCH_HINTS=0` compares).
  `hash` on an exact Array of Fixnums (an Array Hash key) is
  [computed natively](docs/bc2cpp-array-hash.md) with the interpreter's value.
  The per-element Array helpers are [always inlined](docs/bc2cpp-hot-inline.md) outside `-Os` builds,
  and their bound test is [one unsigned compare](docs/bc2cpp-unsigned-index.md).
  Fixnum `+ - * & | ^` and the compares work on the
  [tagged word](docs/bc2cpp-tagged-fixnum.md) under word boxing (`-DBC2CPP_TAGGED_FIXNUM=0` compares).
  A `freeze` of a core iterator's result on a literal keeps embedded ivar stores free of the
  [frozen test](docs/bc2cpp-fresh-freeze.md) (`BC2CPP_FRESH_FREEZE=0` compares).
  A store over an existing slot [roots the value it replaces](docs/bc2cpp-gc-roots.md), as the interpreter's
  register would (`BC2CPP_GC_KEEP_OVERWRITTEN=0` compares).
  A guarded `send(*table[i])` [remembers each row's arm](docs/bc2cpp-splat-row-memo.md) while the row
  stays bit-identical (`BC2CPP_SPLAT_ROW_MEMO=0` compares).
  A devirtualized call to an embedded ivar's `attr_reader` [reads the field in place](docs/bc2cpp-attr-reader-inline.md)
  behind a class-pointer test (`BC2CPP_ATTR_READER_INLINE=0` compares).
  Every exact-class guard [reads the receiver's class inline](docs/bc2cpp-class-read-inline.md) instead of calling
  `mrb_obj_class` (`BC2CPP_CLASS_READ_INLINE=0` compares).
  A resumable (Fiber-yielding) method's step function keeps its registers in
  [C++ locals between yields](docs/bc2cpp-resumable-locals.md) (`BC2CPP_RESUMABLE_LOCALS=0` compares).
  The [container shape analyses](docs/bc2cpp-ir-containers.md) (Hash records,
  element layouts, sealed Hash ivars) read the IR's producers and literals.
  [RBS self returns and mixin lookup](docs/bc2cpp-ir-rbs-features.md) extend nominal
  call chains while refusing unsigned overrides and unknown lookup paths.
  The type check reports untyped engine constants (TC1017,
  [docs/bc2cpp-type-check.md](docs/bc2cpp-type-check.md), ADR 0491); no review gate fails the build on them (ADR 0522).
  [Call-graph propagation](docs/bc2cpp-ir-call-graph.md) carries complete independent
  argument summaries through receiver-specific forwarding chains; disable it with
  `BC2CPP_IR_CALL_GRAPH_TYPES=0` for comparison.
  [Contextual result summaries](docs/bc2cpp-ir-context-results.md) specialize
  callee returns by arguments, solve bounded recursive contexts, preserve ivars
  across read-only calls, and report frozen builder elements and audited native
  direct-form results. Frozen builder proofs follow aliases through branch joins
  and pure loops, refusing mutation, calls, capture and handlers. RBS feedback
  retains optional and keyword contracts, and
  candidate RBS types rest, required keyword and block parameters from complete
  call-site joins (`BC2CPP_IR_ARGUMENT_TYPES=0` restores `untyped`).
  [Generic iterator block feedback](docs/bc2cpp-ir-block-types.md) carries Array
  element bounds through literal block bodies and reports conditional map results.
  It also analyzes bounded custom yield protocols, stable immediate captures,
  and method-generic RBS callback contracts while retaining their provenance.
  [Dispatch-table name sets](docs/bc2cpp-ir-symbol-flow.md) for `send(*TABLE[i])`
  propagate Symbol values along the same reaching definitions.
  See
  [`docs/adr/0236-bc2cpp-bytecode-ir.md`](docs/adr/0236-bc2cpp-bytecode-ir.md),
  [`docs/adr/0249-bc2cpp-binary-loader.md`](docs/adr/0249-bc2cpp-binary-loader.md)
  and [`docs/adr/0250-bc2cpp-typed-operands-and-shared-ir-queries.md`](docs/adr/0250-bc2cpp-typed-operands-and-shared-ir-queries.md).
  RGSS `Sprite#bitmap=` and the five-argument `Bitmap#fill_rect` form also use
  frame-independent native entry points when the receiver's exact native class
  is proven, including inlined calls with a receiver proof; other shapes keep
  normal Ruby dispatch. Exact-class guards also cover Bitmap `width`/`height`,
  Bitmap `clear`/`rect`, Viewport `rect`, data objects' `disposed?`, display
  objects' `visible` queries, and Sprite/Viewport/Window per-frame `update`
  calls without requiring a static receiver type. Rect coordinate/dimension
  reads and Color/Tone component getters use their native bodies behind exact
  class checks too. See
  [`docs/adr/0236-bc2cpp-rgss-drawing-entrypoints.md`](docs/adr/0236-bc2cpp-rgss-drawing-entrypoints.md).
  The frame-independent wrapper rules and supported methods are recorded in
  [`docs/adr/0242-native-wrapper-direct-calls.md`](docs/adr/0242-native-wrapper-direct-calls.md).
  In a closed world a send to a receiver of proven class that nothing answers
  (`PROVEN_MISS`, listed on stderr; no review gate judges it, ADR 0522) is a build error, and `BC2CPP_NOMETHOD_VERIFY=1` builds
  make a dead `bc2cpp_nomethod` site abort for smoke runs; see
  [`docs/adr/0275-bc2cpp-proven-class-miss-and-nomethod-verify.md`](docs/adr/0275-bc2cpp-proven-class-miss-and-nomethod-verify.md)
  and [`docs/bc2cpp-nomethod-verify.md`](docs/bc2cpp-nomethod-verify.md).
  The remaining RGSS setters (`x=`/`y=`/`z=`/`visible=`/`color=`, Window
  `contents=`/`windowskin=`/`cursor_rect=`/`active=`/`pause=`, `flash`, Rect
  writers ...) are shared entry points too: each binding forwards to the same
  `rgss::*_direct` function the generated exact-class arms call, and in a
  closed world those arms let the chain's by-name fallback become a proven
  NoMethodError. See
  [`docs/adr/0253-bc2cpp-native-direct-entry-points.md`](docs/adr/0253-bc2cpp-native-direct-entry-points.md).
  mruby's own natives get the same treatment where the body needs no caller
  frame: `Array#join`/`#shift`/`#compact`/`#index`, `String#bytes` and
  `Integer#inspect` are called directly behind exact-class guards, each row
  re-audited against the mruby sources on every compile. See
  [`docs/adr/0257-bc2cpp-native-core-direct-arms.md`](docs/adr/0257-bc2cpp-native-core-direct-arms.md).
  `String#size`/`#length` had an exact-String direct arm too, which was removed on
  2026-10-21 with the library method-name tables (ordinary dispatch again); see
  [`docs/adr/0291-bc2cpp-string-size-arm.md`](docs/adr/0291-bc2cpp-string-size-arm.md).
  Three more families of sends whose receiver is fixed by construction are replaced
  outright, again from audited rows: implicit-self `raise` (one or two arguments) and
  `__id__`, `blk.call(...)` on a compiled core method's own `&blk` (a Proc arm, and a
  NoMethodError for nil), and `Array` natives such as `__svalue` on a `*rest` parameter. See
  [`docs/adr/0274-bc2cpp-direct-kernel-and-parameter-natives.md`](docs/adr/0274-bc2cpp-direct-kernel-and-parameter-natives.md).
  Those entry points are no longer written by hand: clang tooling
  (`scripts/native/binding_split.rb report|write|check`) classifies every RGSS
  native binding, splits the frame-independent ones into a body plus an
  `mrb_get_args` wrapper, and generates the compiler's table; see
  [`docs/adr/0263-native-binding-split-tooling.md`](docs/adr/0263-native-binding-split-tooling.md).
  Where the receiver is proven rather than guessed -- a stable class or module
  constant (`RGSS.mouse_x`, `Bitmap._decoder_ran?`), or `self` of an exact class
  or of a class or module object's own method (the `Audio._bgm_*` primitives,
  `Bitmap#_init_size`) -- those entry points are called with no receiver guard
  and no dispatch fallback, and a constant load that follows a `break` inside a
  `begin`/`rescue` loop no longer hides its constant from that proof. The audio
  and tts bindings are split too. See
  [`docs/adr/0281-bc2cpp-constant-singleton-and-native-exact-direct.md`](docs/adr/0281-bc2cpp-constant-singleton-and-native-exact-direct.md).
  Load compilation can install compiled methods before class-body statements
  copy them by name, removing their residual bytecode when every copy site is
  covered. See [Stubbed mrblib bodies](docs/bc2cpp-mrblib-stubs.md).
  mruby's own Ruby (core mrblib, the core gems' mrblib, mruby-stringio and
  mruby-onig-regexp) is compiled too, by `mruby-core-compiled`: every method that
  neither names the Fiber class, builds a lambda, nor comes from an unaudited mruby-enumerator body is
  registered over its bytecode for the RPG2000/2003 maker, and the ones whose name no
  native method shares (and that take no block) also become direct call targets.
  The block-taking ones (`Array#each`, `Integer#times`, `Kernel#loop`, `Hash#each`,
  most of `Enumerable`, ...) are compiled bodies too. The closed build has no Fiber
  guard any more and no bytecode fallback: a block call made under a non-root Fiber
  (a game script, `Enumerator#next`) is the one runtime check still to be added (see
  [`docs/bc2cpp-resumable-block-calls.md`](docs/bc2cpp-resumable-block-calls.md)). Flash-limited builds
  (wio, psp, maix) compile none of it. See
  [`docs/adr/0264-bc2cpp-compiled-core-mrblib.md`](docs/adr/0264-bc2cpp-compiled-core-mrblib.md)
  and
  [`docs/adr/0269-bc2cpp-core-block-methods-fiber-guard.md`](docs/adr/0269-bc2cpp-core-block-methods-fiber-guard.md).
  Seven Enumerator wrappers (`inspect`, `size`, `rewind`, `feed`, `next`, `peek`,
  `peek_values`) also compile, with an unconditional root-context guard and saved
  bytecode inside Fibers. See [Enumerator wrappers](docs/bc2cpp-enumerator-wrappers.md).
  A literal-block send from compiled engine code to one of them (`list.each { ... }`,
  `h.select { ... }`, `xs.map { ... }`) tries exact-class Array, Hash and Range arms first and
  calls the compiled body directly at the root context, keeping the ordinary send as its else; see
  [`docs/adr/0270-bc2cpp-block-core-direct-arms.md`](docs/adr/0270-bc2cpp-block-core-direct-arms.md).
  When the receiver of such an arm (or of a verified core native or RGSS native entry point) is
  provably exact without a run-time check (a literal, a `*rest` array or a fresh `Klass.new`, in a
  world where no object can gain a singleton class) the class test goes, and for the
  frame-independent native arms the dynamic send with it; block arms keep their else for Fibers. See
  [`docs/adr/0280-bc2cpp-exact-receiver-arms.md`](docs/adr/0280-bc2cpp-exact-receiver-arms.md).
  A return-class table (`x = foo(...); x.bar`, including recursion, `rescue` paths and block
  `return`s) and a flow over ivar slots extend that proof, and a class-guarded `TYPED` call whose
  receiver is proven exactly its guard class becomes a guard-free direct call; see
  [`docs/adr/0289-bc2cpp-return-class-table.md`](docs/adr/0289-bc2cpp-return-class-table.md) and
  `scripts/bc2cpp/return_class_check.rb`.
  `[x] * n` with an Integer `n` [is an exact Array to that flow](docs/bc2cpp-array-times-result.md)
  (`BC2CPP_ARRAY_TIMES_RESULT=0` compares).
  Class pools carry the same exact classes across methods: an ivar every writer of the closed world
  gives one class, and an argument every visible call site passes one class to. A receiver proven
  nil-or-one-class (`@ui = nil` then `@ui = {}`) takes one `nil?` test and the exact path, and
  `x[i]`/`x[i] = v` on an exact Array or Hash drops its class test. `BC2CPP_CLASS_POOLS=0` turns
  them off; see
  [`docs/adr/0296-bc2cpp-class-pools.md`](docs/adr/0296-bc2cpp-class-pools.md),
  `scripts/bc2cpp/class_pools_check.rb` and `scripts/bc2cpp/guard_hint_report.rb`.
  An `eval` no definition answers, and a computed `instance_variable_set` on the implicit self, no longer
  turn that ivar proof off for the whole program; see [ivar proof scope](docs/bc2cpp-numeric-ivar-scope.md).
  A method whose `while` ends in `break`/`next` and has no `rescue`/`ensure` is now
  [modelled by that proof](docs/bc2cpp-numeric-jmpuw.md) too (`BC2CPP_NUMERIC_JMPUW=0` compares).
  A may-be-nil `@x += 1` proves "nil raises" from the owner of each native registration on nil's lookup path,
  not from every file that mentions `nil_class`; see [nil native answers](docs/bc2cpp-nil-native-answers.md).
  The same exact-receiver proof now reaches every arm wrapper of a send (the registered-expression chains
  of `size`/`empty?`/`first`, the tail of a POLY chain, the `core_or_native` fallbacks), and constants
  join the pools (`LIST = [...].freeze` is exactly an Array wherever it is read, unless a `const_missing`
  or a Ruby `freeze` on instances exists): 176 fewer by-name-reachable sites on the wio build; see
  [`docs/adr/0301-bc2cpp-exact-receiver-consumers-and-constant-pools.md`](docs/adr/0301-bc2cpp-exact-receiver-consumers-and-constant-pools.md)
  and `scripts/bc2cpp/exact_receiver_flow_check.rb`.
  A local a block only reads or mutates (`h = {}; 3.times { |i| h[i] = h.size }`) keeps the exact class
  its method gave it inside the block, so the block's `h[i] = v` and `h.size` need no class test;
  `BC2CPP_CAPTURED_LOCAL_CLASS=0` turns it off (see
  [`docs/adr/0308-bc2cpp-captured-local-classes.md`](docs/adr/0308-bc2cpp-captured-local-classes.md) and
  `scripts/bc2cpp/captured_local_class_check.rb`).
  The arguments of an `initialize` are joined over every `Klass.new`, `super(...)`, implicit-self `new` and
  `self.class.new` of the closed world (`BC2CPP_CONSTRUCTOR_POOLS=0` turns it off; 25 fewer index-helper callers on
  the wio build, see
  [`docs/adr/0313-bc2cpp-constructor-pools.md`](docs/adr/0313-bc2cpp-constructor-pools.md) and
  `scripts/bc2cpp/constructor_pools_check.rb`). When a module or singleton defines `initialize`,
  the refusal diagnostic names its owner so the unavailable constructor proof can be traced.
  A `klass.new` whose receiver is a parameter every caller fills with class constants (the typed save records'
  generic `table`/`rows` helpers) no longer withdraws every two-argument constructor from those pools;
  `BC2CPP_CLASS_OBJECT_ARGS=0` turns it off (see
  [`docs/adr/0416-bc2cpp-class-object-arguments.md`](docs/adr/0416-bc2cpp-class-object-arguments.md) and
  `scripts/bc2cpp/class_object_args_check.rb`).
  The arguments of every call of a setter (`x=`) are joined into a class pool for the ivar an `attr_writer` or an audited
  native writes and for the parameter of a setter with several definitions; a receiver those pools prove nil or one
  class takes a class test whose else is `bc2cpp_guard_violation` (`BC2CPP_SETTER_POOLS=0` turns it off; 11 fewer
  by-name sends on the wio build, 27 before the singleton-definer arms, see
  [`docs/adr/0370-bc2cpp-setter-pools-checked-receivers.md`](docs/adr/0370-bc2cpp-setter-pools-checked-receivers.md) and
  `scripts/bc2cpp/setter_pools_check.rb`).
  `BC2CPP_SPECIALIZE=<file>` (lines `Owner#name param=Class`, off by default) compiles a second body of a hot
  method under the assumption that its listed parameters are exactly those classes and puts one entry check in front of
  the unchanged original, so the by-name sends on those parameters resolve statically and any other argument runs the
  generic body (see
  [`docs/adr/0380-bc2cpp-entry-guarded-specialization.md`](docs/adr/0380-bc2cpp-entry-guarded-specialization.md) and
  `scripts/bc2cpp/entry_specialize_check.rb`).
  A computed-name `__send__` whose name is provably one of a finite Symbol set (a frozen constant table,
  a `case` or `?:` over Symbol literals) becomes direct per-name arms with a logged violation arm instead
  of a by-name lookup; `BC2CPP_COMPUTED_SEND=0` turns it off (see
  [`docs/adr/0303-bc2cpp-computed-send-expansion.md`](docs/adr/0303-bc2cpp-computed-send-expansion.md) and
  `scripts/bc2cpp/computed_send_check.rb`).
  An `attr_reader` returns the class set of the ivar slot it reads (the class pools), so `holder.thing.tag`
  is an exact call when every definition of `thing` is modelled, and an Array the flow proves exact takes
  `push`/`<<` and the TYPED call of a core class's body with no class test; `BC2CPP_RETURN_ACCESSORS=0` and
  `BC2CPP_EXACT_CORE_ARMS=0` turn them off (63 fewer rpg2k by-name sites, all removals). With
  `BC2CPP_SEND_ROOT_REPORT=FILE` a build also tags every by-name line, and
  `scripts/bc2cpp/send_root_report.rb` ranks which producer left each receiver unproven. See
  [`docs/adr/0309-bc2cpp-accessor-result-classes-and-exact-core-arms.md`](docs/adr/0309-bc2cpp-accessor-result-classes-and-exact-core-arms.md)
  and `scripts/bc2cpp/call_results_check.rb`.
  A by-name send whose receiver is not proven exact gets, ahead of its by-name else, one exact-class arm per Ruby
  definition of the name, when the native owner map (`tools/bc2cpp/native_owner_map.rb`) proves that no native
  registration lands on that class; core forwarders are trusted by default, `BC2CPP_NATIVE_OWNER_MAP=strict` refuses
  them and `BC2CPP_NATIVE_OWNER_MAP=0` turns the arms off. See
  [`docs/adr/0397-bc2cpp-native-owner-map.md`](docs/adr/0397-bc2cpp-native-owner-map.md) and
  `scripts/bc2cpp-rpg/native_owner_map_check.rb`. The owner scope scan searches between
  braces to reduce temporary allocations; see
  [native-owner scan performance](docs/bc2cpp-native-owner-scan-performance.md).
  After `x.m` returned normally, `x` is an instance of a class that answers `m`: a later `x.n` on the same value
  (a copy of the register, a local, no rewrite and no handler edge between) is judged against those declared
  classes, which drops 63 by-name else arms of the wio build; `BC2CPP_CALL_FACTS=0` turns it off. Provable errors
  (no class answers, nil receiver, wrong argument count) were measured at 0 engine hits and are not a build error;
  `BC2CPP_REFINE_REPORT=FILE` and `BC2CPP_PROVABLE_ERROR_REPORT=FILE` write the reports that
  `scripts/bc2cpp/refine_report.rb` aggregates; see `scripts/bc2cpp/call_facts_check.rb`.
  `BC2CPP_BLOCK_SEND_REPORT=FILE` writes one row per block send (what keeps its dynamic `mrb_funcall_with_block`: an
  unproven receiver, no compiled callee, no direct entry) for `scripts/bc2cpp/block_send_report.rb`; the four levers it
  measured (SENDB call facts, `Array.new { }`, break/return direct entries, `delete`) reach 29 engine sends in all, below
  the cutoff, so none was built. See
  [`docs/adr/0325-bc2cpp-block-send-measurement.md`](docs/adr/0325-bc2cpp-block-send-measurement.md).
  `BC2CPP_DEAD_ARM_REPORT=FILE` writes one row per `bc2cpp_nomethod` / `bc2cpp_nil_receiver` arm (shape of its send, whether
  its method can be called, rescue / probe / branch guards, receiver origin) for `scripts/bc2cpp/dead_arm_report.rb`: no
  send is a sole arm, 822 nil paths are live and unguarded (scene-lifecycle ivars and database chunks, none a bug when read),
  and making the provable errors compile errors would remove nothing. See
  [`docs/adr/0330-bc2cpp-dead-arm-measurement.md`](docs/adr/0330-bc2cpp-dead-arm-measurement.md).
  `BC2CPP_RECEIVER_PROOF_REPORT=FILE` writes one row per engine send whose unproven receiver keeps a by-name line (where
  the receiver comes from, and what the line becomes when the receiver is forced to a class set, by a forked recompile
  that leaves the output byte-identical) for `scripts/bc2cpp/receiver_proof_report.rb`; 1,783 sends are unproven, the best
  sound slice measured (an audited native result class plus dropping the placeholder of a native no linked source defines)
  removes 22 by-name sends against the cutoff of 30, so none was built. Floor probes include every answering class,
  including sets larger than 40 classes. See
  [`docs/adr/0331-bc2cpp-receiver-class-proofs-measured-not-built.md`](docs/adr/0331-bc2cpp-receiver-class-proofs-measured-not-built.md).
  An audited native call graph scopes `@contents` and `@cursor_rect` poisoning to RGSS::Window, and `@viewport`
  poisoning to RGSS::Sprite/Plane/Tilemap/Window, allowing unrelated Ruby classes to prove their own slots.
  It removes 43 cached by-name engine sends in the Wio
  census (39 gain nil-receiver helper calls). Source changes or new outside callers withdraw the audit;
  `BC2CPP_NATIVE_IVAR_SCOPES=0` disables it. See
  [`docs/adr/0332-bc2cpp-native-window-ivar-families.md`](docs/adr/0332-bc2cpp-native-window-ivar-families.md).
  Pinned native Array-returning methods and nullable `Graphics.snap_to_bitmap` results join compiled Ruby
  returns. Proven absent native placeholders no longer spoil return tables. This removes another 16 cached sends
  (2,881 to 2,865); `BC2CPP_NATIVE_CLASS_RESULTS=0` and `BC2CPP_ABSENT_NATIVE_RETURNS=0` disable the two proofs.
  See [`docs/adr/0333-bc2cpp-native-class-results.md`](docs/adr/0333-bc2cpp-native-class-results.md).
  Native `to_s` results also join Ruby returns after auditing linked implementations, the core Struct alias
  and String subclass freedom. This removes another 20 cached sends (2,865 to 2,845);
  `BC2CPP_NATIVE_STRING_RESULTS=0` disables it. Regexp nil results remain possible. See
  [`docs/adr/0334-bc2cpp-native-string-results.md`](docs/adr/0334-bc2cpp-native-string-results.md).
  Audited native `dup` preserves the receiver class; exact Array `compact` and `join` return
  Array and String. This removes one more cached send (2,845 to 2,844), without copying element
  or immutability metadata. `BC2CPP_NATIVE_COLLECTION_RESULTS=0` disables these facts. See
  [`docs/adr/0335-bc2cpp-native-collection-results.md`](docs/adr/0335-bc2cpp-native-collection-results.md).
  Native `compact`, `flatten`, `__uniq` and `join` contracts also join compiled Ruby returns
  when every linked implementation and helper is audited. `File.join` requires String subclass freedom;
  uncompiled Hash transformations remain unknown. `BC2CPP_NATIVE_ARRAY_TRANSFORMS=0` withdraws these
  name-wide facts. The current shipped Wio output remains unchanged. See [`docs/adr/0336-bc2cpp-native-array-transforms.md`](docs/adr/0336-bc2cpp-native-array-transforms.md).
  Native `bitmap=` writes are scoped to Sprite/Plane families, allowing unrelated Ruby `@bitmap`
  fields to prove their own stores. Native setter values remain unconstrained.
  `BC2CPP_NATIVE_SETTER_REPORT=path` reports named `contents=`/`bitmap=` input classes and blockers;
  it never enables native-family pooling. Current Wio output remains unchanged. See
  [`docs/bc2cpp-native-setter-inputs.md`](docs/bc2cpp-native-setter-inputs.md) and
  [`ADR 0337`](docs/adr/0337-bc2cpp-native-setter-input-audit.md).
  User-method identity and forwarding calls can retain exact receiver classes
  using call-specific self and positional argument facts, including methods
  containing blocks with conservatively joined nonlocal returns; see
  [call-context receiver results](docs/bc2cpp-call-context-results.md).
  Small exact receiver unions and inherited self families can join agreeing
  user-method results and call shared bodies directly; see
  [user receiver unions](docs/bc2cpp-user-receiver-unions.md).
  Proven Integer receivers can call audited zero-argument `to_s` and `to_i`
  bodies directly, including bigints; see
  [numeric native conversions](docs/bc2cpp-numeric-native-direct.md).
  Immediate in-bounds fresh array reads can prove primitive element receivers
  through a bounded literal corridor; see
  [literal element proofs](docs/bc2cpp-literal-elements.md).
  A native arm whose receiver is already proven exact no longer needs a runtime
  Integer tag test on an argument the Fixnum proof covers, which removes the
  arm's only remaining by-name dispatch; see
  [native arm Integer guards](docs/bc2cpp-native-int-guards.md).
  Compiler opacity queries reuse finalized outside-source touch results while
  retaining live declaration and rebinding guards; see
  [ADR 0534](docs/adr/0534-bc2cpp-opacity-touch-cache.md).
  Reaching-definition walks store a single visited register directly and promote
  only when needed; see [visitation](docs/bc2cpp-type-check.md#reaching-definition-visitation).
  Reaching-definition queries reuse immutable opaque-register key snapshots and
  preserve caller-owned strings; see [query keys](docs/bc2cpp-type-check.md#reaching-definition-query-keys).
  Empty opaque-register Sets share one frozen key snapshot and the snapshot
  memo admits Set subclasses; see [empty snapshots](docs/bc2cpp-type-check.md#shared-empty-opaque-snapshots).
  Symbol-read memo lookups avoid per-query tuple keys with instruction-indexed
  register entries; see [read memo](docs/bc2cpp-ir-symbol-flow.md#instruction-indexed-read-memo).
  Factory and fragment forward-use walks share one flat work-stack core;
  see [forward-use walk](docs/bc2cpp-ir-symbol-flow.md#shared-forward-use-walk).
  The Fixnum proof walk borrows shared definitions instead of copying results;
  see [shared definitions](docs/bc2cpp-type-check.md#shared-reaching-definitions-in-the-fixnum-proof).
  Embedding compile probes reuse a fixed state-key list and restore caller state
  without temporary pairs. Eligibility probes also skip error-free register-text
  optimization while final emission retains it; see [probe state](docs/bc2cpp-type-check.md#embedding-compile-probe-state).
  LCF and frozen-table mask diagnostics avoid temporary wide integer intersections;
  see [mask diagnostics](docs/bc2cpp-type-check.md#mask-diagnostic-allocations).
  Context call frames share frozen empty argument/keyword containers and allocate
  nonempty positional arrays directly; inferred masks remain fresh per call. See
  [context frames](docs/bc2cpp-type-check.md).
  Type-check context binding avoids temporary argument assembly for fixed positional
  methods while retaining fresh masks; see [context binding](docs/bc2cpp-type-check.md).
  Compiler call-arity predicates read decoded operands without formatting argument counts.
  Numeric-flow branch walks avoid temporary truthiness pairs while retaining oracle queries.
  Numeric flow shares unchanged load states while preserving metadata
  invalidation and write tracking; see
  [ADR 0536](docs/adr/0536-bc2cpp-unchanged-load-states.md).
  Numeric flow also shares unchanged scalar result states, including constants,
  arithmetic and index results, while retaining silent-call invalidation; see
  [ADR 0541](docs/adr/0541-bc2cpp-unchanged-result-states.md).
  Numeric flow reuses each ivar slot's last widened mask during a run, avoiding
  repeated wide-mask unions while preserving call invalidation; see
  [ADR 0538](docs/adr/0538-bc2cpp-slot-union-fixed-points.md).
  Selected core Ruby collection bodies now retain exact return classes across zero-argument calls,
  including literal blocks without `break`. This proves results of `map`, `select`, `reject`,
  `partition`, `tally` and `Hash#to_h` from their actual bytecode, while overrides and unknown blocks
  withdraw the proof. The same-tree Wio comparison removes five cached sites (2,858 to 2,853).
  Check-phase queries share frozen empty inputs and a constant core receiver mask;
  `BC2CPP_CORE_RUBY_QUERY_SCRATCH=0` restores temporary input allocation for comparisons.
  `BC2CPP_CORE_RUBY_RESULTS=0` disables it. See
  [`docs/bc2cpp-core-ruby-returns.md`](docs/bc2cpp-core-ruby-returns.md) and
  [`ADR 0338`](docs/adr/0338-bc2cpp-core-ruby-return-classes.md).
  The same analysis follows zero-argument literal-block calls between known core
  receiver classes, including Array's `sort_by` to `collect!` result. Recursive
  specializations and unsafe blocks retain unknown results.
  Range's audited Array-or-nil numeric helper and actual superclass fallback
  also prove its `to_a` result, preserving the fallback for String ranges.
  `BC2CPP_CORE_RUBY_NESTED_RESULTS=0` disables nested analysis. See
  [`ADR 0343`](docs/adr/0343-bc2cpp-nested-core-ruby-results.md).
  A constant defined by `+ - * /` of other constants (`HEADER_H = LINE_H + Window::BORDER * 2`) has a proven Fixnum
  interval, and an `RGSS::Bitmap.new(w, h)` whose arguments are such constants, literals or arithmetic of them keeps
  neither its `mrb_integer_p` test nor its by-name `new` else (65 of the 115 sites, 69 fewer `bc2cpp_send` of the wio
  build, all removals); `BC2CPP_NUMERIC_CONSTANTS=0` turns it off and `BC2CPP_NUMERIC_CONSTANTS_REPORT=FILE` /
  `BC2CPP_NATIVE_INT_ARGS=FILE` write why a constant or an argument is unproven. See
  [`docs/adr/0318-bc2cpp-numeric-constant-ranges-and-native-int-arguments.md`](docs/adr/0318-bc2cpp-numeric-constant-ranges-and-native-int-arguments.md)
  and `scripts/bc2cpp/numeric_constants_check.rb`.
  A proven receiver set is judged per class (ADR 0323): a `def`/`alias_method` directly in `class << <constant>`
  lands on that object, so it is no unknown definer or installed name for instances; a name natives or outside Ruby
  also spell is resolved per class along its lookup path; and a flow-proven exact `Hash` calls the compiled
  `Hash#delete` instead of a chain over user classes. 50 fewer by-name sends in the wio engine gems (`update` on
  `RPG2k::Window`/`Game::Interpreter`, `delete`); `BC2CPP_NATIVE_CLASS_ARMS=0` turns it off and
  `BC2CPP_NATIVE_ARMS_REPORT=FILE` (`scripts/bc2cpp/native_arms_report.rb`) measures the levers. See
  [`docs/adr/0323-bc2cpp-native-class-arms.md`](docs/adr/0323-bc2cpp-native-class-arms.md) and
  `scripts/bc2cpp/native_class_arms_check.rb`.
  A compiled block without `break`/`return` also has a direct entry, and yields from compiled code
  call it without pushing a VM frame; see
  [`docs/adr/0271-bc2cpp-block-direct-entry.md`](docs/adr/0271-bc2cpp-block-direct-entry.md).
  `Integer#step`, `#upto` and `#downto` loops over literal or proven-Integer bounds are inlined
  like `#times`; [loop literals](docs/bc2cpp-ir-numeric-classes.md) follow aliases
  and agreeing branch values through the shared exact-value proof, retaining the
  fixnum limit for every target. A bound that may be a bignum (`n.upto(n + 2)`) is inlined
  behind one Fixnum test per loop, with the original call as the else branch
  ([`docs/adr/0287-bc2cpp-step-loop-fixnum-guard.md`](docs/adr/0287-bc2cpp-step-loop-fixnum-guard.md)).
  A method that a `Fiber.new { root; :done }` block calls and that reaches
  `Fiber.yield` (through `while` loops, those inlined loops and tiny yielding helpers expanded at
  their call sites) is compiled as a resumable step function over a GC-marked heap frame
  with numeric receiver tracing through inlined helper register offsets and slots only for actual register identifiers (diagnostic and literal text cannot inflate
  the frame), driven by a shared native continuation so `Fiber.yield` never has a compiled frame
  beneath it. A root that does not qualify for that optimized step uses the native frame backend,
  and bc2cpp logs why the step was refused. See
  [`docs/adr/0273-bc2cpp-step-loops-and-resumable-fiber-roots.md`](docs/adr/0273-bc2cpp-step-loops-and-resumable-fiber-roots.md)
  and [`docs/adr/0414-bc2cpp-compact-resumable-registers.md`](docs/adr/0414-bc2cpp-compact-resumable-registers.md).
  Closed bc2cpp builds use [native Fiber continuations](docs/bc2cpp-native-fibers.md) for every
  retained body and support driver, including nested iterators and Enumerator. No instruction-byte
  arrays are retained for those paths, and the runtime rejects any bytecode execution inside a Fiber.
  An optional [host-rooted emission profile](docs/bc2cpp-main-roots.md) follows the target's native
  `main` and omits unreachable method bodies already proven invisible to named calls before C++ generation.
  Its [headless validation](docs/bc2cpp-profile-validation.md) covers Nepheshel's 543 maps;
  the host honors `CXX`, and game sweeps retain successful map logs for inspection.
  Iterator support drivers retain rooted Procs instead of permanent method-table entries;
  the shared resumable driver also executes its saved Proc without a method-name lookup.
  Seventeen core iterators also have [resumable variants](docs/bc2cpp-resumable-block-calls.md),
  replacing their per-method bytecode drivers. Optional arguments with `&block` are supported for
  `Array#fetch`, `Hash#fetch` and `String#upto`, including omitted defaults and exclusive string ends.
  Every explicit-receiver `puts` (`$stderr.puts`, `io.puts`) is one call to a shared helper that
  runs mruby-io's `IO#puts` body while the receiver still resolves to it and dispatches by name
  otherwise, so a redirected `$stdout`/`$stderr` or an `IO#puts` override behaves as in the
  interpreter; the reasons the guard cannot be dropped are in
  [`docs/adr/0284-bc2cpp-shared-io-puts.md`](docs/adr/0284-bc2cpp-shared-io-puts.md).
  In a closed world a whole-program, by-name analysis (`tools/bc2cpp/yield_reach.rb`) proves which
  blocks, and which core iterator bodies, cannot reach a `Fiber.yield`: such a block carries a flag in
  its env, the guarded core iterators stay compiled under a Fiber while they run it, and its
  BLOCK_CORE_DIRECT arms drop the root-context test; the build prints how many methods, blocks and arm sites
  it proved. Every method a `Fiber.new` body can reach through any call (explicit receivers, other classes,
  blocks) that may yield beneath it uses the native frame backend unless it qualifies for an optimized resumable step.
  Literal Proc calls follow their own block when its creation dominates the call; unknown Proc values
  still follow all escaped blocks. See
  [`docs/adr/0283-bc2cpp-yield-free-blocks.md`](docs/adr/0283-bc2cpp-yield-free-blocks.md).
  That analysis, the block-self world scan and the block-return check read block operands, receivers and
  captured registers through the bytecode IR's reaching definitions
  ([`docs/bc2cpp-ir-block-operands.md`](docs/bc2cpp-ir-block-operands.md)).
  Embedding eligibility probes skip GC-root liveness and final text cleanup when those passes cannot
  change their clean/refused result; final emission retains them. See [probe text cleanup](docs/bc2cpp-probe-text-cleanup.md).
  RGSS captures its native sort and window-initializer delegates during native
  initialization, removing their residual Ruby alias statements. See
  [class-body bytecode remainder](docs/bc2cpp-class-bodies.md#what-stays-bytecode).
  The closed RPG2k runtime omits bytecode decoding, the source compiler and
  binary loaders/dumpers; native continuations retain frames, exceptions and
  Fibers. Injected bytecode is rejected in every context. See
  [native-only closed runtime](docs/bc2cpp-native-fibers.md#native-only-closed-runtime).
  Class-body initializers can also hold zero-argument lambdas returning literal
  data: native decoding keeps allocation lazy and resolves captured lexical
  constants when called. Engine class bodies run in the VM as bytecode.
  Class-body unit constant folds share content-checked source parses across candidates and owners;
  rewritten files are parsed again. See [class-body source parsing](docs/bc2cpp-class-bodies.md#source-parsing-for-unit-constant-folds).
  A class-body `define_method(:name) { |a| ... }` with a `def`-like block is registered as an ordinary
  definition, so calls to it are devirtualized; any other way of installing a method by name keeps poisoning
  that name. See [`docs/adr/0288-bc2cpp-define-method-sites.md`](docs/adr/0288-bc2cpp-define-method-sites.md).
  In a closed world `===` and `is_a?`/`kind_of?` are direct C calls: a receiver the bytecode proves (a
  class constant, an Integer constant or literal, a String/nil/true/false literal) skips dispatch, every
  other `case/when` site calls one shared tag-switch helper, and a non-class `is_a?` argument raises its
  TypeError in place; an alias, undef, Ruby definition or computed installer of the name keeps the send. See
  [`docs/adr/0293-bc2cpp-direct-eqq-and-kind-of.md`](docs/adr/0293-bc2cpp-direct-eqq-and-kind-of.md).
  The exact-class arm for a definer class a guard chain cannot list resolves its own lookup: an
  `attr_reader`/`attr_writer` is a direct ivar access, a private def reached by an implicit receiver a direct
  call and by an explicit one the `NoMethodError` the VM raises, a class whose chain defines nothing the
  `NoMethodError` of the final `else`, and a name the RGSS natives also register is judged on the class's own
  chain; protected defs and names under `private :x` keep the send. See
  [`docs/adr/0297-bc2cpp-unlisted-class-arms.md`](docs/adr/0297-bc2cpp-unlisted-class-arms.md).
  The RGSS getters carry audited result facts (`Bitmap#width`/`height` and `Rect#x`/`y`/`width`/`height` are
  small Integers, `Color`/`Tone` components Floats, `Bitmap#rect`/`text_size` an exact `RGSS::Rect`) that
  the numeric and Fixnum proofs read for a receiver proven exactly its class, so `x += c.text_size(s).width`
  loses its slow path; a zero-argument native wrapper on such a receiver is a direct call without the class-guard
  chain; and a send whose receiver is proven to hold only instances (and `nil`) ignores a `def self.x` definer
  of the same name. See
  [`docs/adr/0302-bc2cpp-native-result-facts.md`](docs/adr/0302-bc2cpp-native-result-facts.md) and
  `scripts/bc2cpp-rpg/native_result_facts_check.rb`.
  A record-like Hash held in an ivar (`Scene::Battle#@ui`: Symbol-literal keys, read and written
  only as `h[:key]`) gives each key a whole-program class: a key that only ever holds fresh
  instances of one class makes `@ui[:battle].step_action` an unguarded exact-class call, and a
  non-nil Array key feeds the inlined Array loops. Any other use of the Hash (passing it on, `merge!`,
  `dup`, `send`, `Marshal`, a computed key) refuses the ivar. See
  [`docs/adr/0285-bc2cpp-record-hash-typing.md`](docs/adr/0285-bc2cpp-record-hash-typing.md). Record-hash alias scans keep register IDs numeric and reuse operand register arrays.
  The LCF schema table (`tools/bc2cpp/lcf_schema_oracle.rb`) now drives a whole-program class flow
  (`LCF_ROW_FLOW`): a value proven to be a `LCF::Database`, a table or a row makes `db[:x][i][:y]` exact-class,
  guard-free direct calls, and a field read gets its schema class. `LCF::Array2D#[]=` keeps only nil, bytes
  or a row over the table's own schema so that a table read is always such a row. The build prints whether
  the proof is on (`== LCF row flow ==`). See
  [`docs/adr/0294-bc2cpp-lcf-row-flow.md`](docs/adr/0294-bc2cpp-lcf-row-flow.md).
  Constructor analysis follows source indexes through inlined calls and can
  directly build RGSS `Table` values when the native class and standard
  constructor chain are proven. Qualified class paths such as
  `Namespace::Record.new` retain their root when resolved from nested lexical
  scopes, allowing compiled initializers to use direct construction too.
  `Array.new`, `Hash.new` and `Range.new` use guarded `mrb_obj_new` while
  preserving their normal initializer dispatch. See
  [`docs/adr/0237-bc2cpp-inlined-constant-construction.md`](docs/adr/0237-bc2cpp-inlined-constant-construction.md)
  and [`docs/adr/0247-bc2cpp-qualified-construction.md`](docs/adr/0247-bc2cpp-qualified-construction.md).
  Constructor proofs ignore unresolved instance mixins while still checking
  singleton mixins that can replace class-object `new` or `allocate`; see
  [`docs/adr/0248-bc2cpp-constructor-instance-mixins.md`](docs/adr/0248-bc2cpp-constructor-instance-mixins.md).
  A call to `Exception#message` on a recognized rescued exception reads the
  same stored message and applies the same default conversion as mruby's
  `exc_to_s`; calls with unproven receivers or Ruby overrides keep dispatch.
  Explicit `IO#puts` calls use mruby-io's argv-based model only when runtime
  lookup still resolves to its original C body; other receivers and overrides
  retain normal dispatch. Division lowering has dedicated checks for integer
  floor division, mixed numeric operands, literal-Float receivers and fallback
  behavior.
  Bare `new` in a closed-world class method uses the class object's singleton
  owner as receiver proof, with the same constructor lookup checks.
  Runtime-selected LCF root types and battle scene classes now use explicit
  class branches for their closed-world class sets.
  Zero-argument `to_i` calls use guarded native Integer, Float and String
  conversions, with ordinary dispatch for other receiver types. See
  [`docs/adr/0240-bc2cpp-to-i-type-dispatch.md`](docs/adr/0240-bc2cpp-to-i-type-dispatch.md).
  Compiled `module_function` bodies also resolve their bare self-calls against
  the same module's emitted singleton copies.
  [Symbol-cache scanning](docs/bc2cpp-symbol-scanning.md) uses byte offsets and preserves
  Unicode text and slot order while avoiding repeated suffix scans.
  [Lexical constant lookup](docs/bc2cpp-constant-lookup.md) shares one uncached
  scope helper per owner to reduce generated source size.
  The generator is `tools/bc2cpp/bc2cpp.rb`, which loads its part files in
  order; `ruby scripts/bc2cpp/split.rb --verify REF` proves that layout is a
  mechanical split of REF's single-file `bc2cpp.rb`. Statically named ivars
  on RData-backed classes use GC-traced `mrb_value` slots, while dynamic names
  retain the normal ivar table; see
  [`docs/adr/0232-bc2cpp-rdata-instance-variable-slots.md`](docs/adr/0232-bc2cpp-rdata-instance-variable-slots.md).
  Typed slots (Integer, Symbol, boolean, Integer-or-nil) are listed in the same
  descriptor with a kind, so `instance_variable_get/set`, `inspect`, `Marshal`
  and `dup` see them, and a backward register walk only feeds an unguarded
  optimization when the write it finds dominates the read (a join such as
  `x = h[k] || []` no longer counts). bc2cpp also knows `include Enumerable`
  and inlines `Numeric#positive?`/`#negative?` and `Enumerable#min`/`#max` on
  exact Arrays and numbers, verified against the build's own core sources; see
  [`docs/adr/0261-bc2cpp-join-dominance-core-mixins-typed-reflection.md`](docs/adr/0261-bc2cpp-join-dominance-core-mixins-typed-reflection.md).
  A class-set dataflow (`tools/bc2cpp/numeric_flow.rb`) then proves operands of
  `+ - * / < <= > >=` to be Integer and/or Float from ivars, pooled call
  arguments, return values, constants and captured locals, and those guarded
  arms call mruby's own overflow-aware numeric helpers instead of a dynamic
  send (bigints included); see
  [`docs/adr/0276-bc2cpp-numeric-operand-proof.md`](docs/adr/0276-bc2cpp-numeric-operand-proof.md)
  and `scripts/bc2cpp/numeric_operand_check.rb`.
  The flow avoids rebuilding equal wide masks at joins and skips register-name
  allocation when no captured registers are opaque; see
  [ADR 0467](docs/adr/0467-bc2cpp-numeric-flow-speed.md).
  Numeric flow shares unchanged ivar-read and rescue-result states while preserving slot provenance,
  alias invalidation and write summaries; see [numeric read copies](docs/bc2cpp-numeric-read-copies.md).
  The Fixnum tier of those arms is overflow-exact (a result past the Fixnum range is a
  bignum, as in the interpreter, on the 64-bit and the 32-bit `mrb_int` targets), and the
  call-site proofs refuse method names a computed-name `send` could reach and ivars a
  foreign write could store a non-typed value into; see
  [`docs/adr/0279-bc2cpp-overflow-exact-fixnum-tier.md`](docs/adr/0279-bc2cpp-overflow-exact-fixnum-tier.md).
  [Return-hint probes](docs/bc2cpp-return-probes.md) skip embedding checks when a missing
  outside-method scan already forces the Fixnum proof to stay empty.
  The else of the guarded numeric arms (`+ - * / % & | ^ << >> < <= > >= -@`) is one typed
  helper per operator that calls mruby's own bigint/numeric C function for a bigint, heap
  Integer or Float operand and dispatches by name only for the classes it does not own,
  where each site used to carry its own send; see
  [`docs/adr/0292-bc2cpp-numeric-slow-path-helpers.md`](docs/adr/0292-bc2cpp-numeric-slow-path-helpers.md)
  and `scripts/bc2cpp/numeric_slow_check.rb`.
  In a closed world where only core classes answer an operator, the helper's by-name else is a
  proven NoMethodError instead (`/ + * < <= > >= ^ >> round % -@`; ADR 0360-0364 and
  [`docs/adr/0367-bc2cpp-expose-misc-core-bodies.md`](docs/adr/0367-bc2cpp-expose-misc-core-bodies.md),
  whose `the pinned fork commit (mruby-expose-misc-bodies, docs/patch-fork-tracking.md)` exports the static `Float#%`, `String#-@` and
  sprintf bodies the `%` and `-@` helpers call). A closed world that compiles mruby's own Ruby
  also closes `zero?`: a Numeric runs the compiled `Numeric#zero?`, `File`/`FileTest` raise the
  `File.zero?` argument error, the rest is a NoMethodError (`BC2CPP_CORE_COMPILED_ZERO=0` turns it
  off; not in the hot-only firmware builds; see
  [`docs/adr/0374-bc2cpp-zero-helper-compiled-numeric.md`](docs/adr/0374-bc2cpp-zero-helper-compiled-numeric.md)).
  A runtime class test narrows the tested variable inside the region it dominates: after
  `x.is_a?(C)`, `kind_of?`, `instance_of?`, `C === x` (so `case x when C`, several `when`s and the else
  complement), `x.nil?`, `!x`, `x.respond_to?(:m)` and `x.class == C`, on the then edge, an early
  `return`/`raise`/`next`, or either side of `&&`, `||` and `?:`, the receivers of `x` see the smaller class set and
  lose their guard arms or their by-name else. The narrowing stops at a rewrite of the variable, a captured variable,
  a call that may write an ivar, a handler edge and a loop back-edge, and is off for any Ruby definition, alias or
  computed install of the tested name, a singleton, a BasicObject subclass and a dynamic or outside subclass; each
  narrowed test checks its claim at run time and raises a guard violation when the closed world was wrong.
  `BC2CPP_CLASS_NARROWING=0` turns it off (byte-identical to the tree without it); see
  [`docs/adr/0375-bc2cpp-class-narrowing.md`](docs/adr/0375-bc2cpp-class-narrowing.md) and
  `scripts/bc2cpp/class_narrowing_check.rb`.
  Class-test caches use per-IREP Integer-indexed tables to avoid allocating a
  tuple key on each query; see [site cache storage](docs/bc2cpp-site-cache-storage.md).

- On the flash-limited builds (psp, wio and maix), the compiled-Ruby backend
  compiles only the profiled hot methods listed in
  `tools/bc2cpp/hot_methods.txt`. Every other method stays mruby bytecode.
  The generated C++ shrinks from about 4.1 MB to 0.56 MB of `-Os` text.
  Desktop, wasm and android still compile everything. `BC2CPP_HOT_ONLY=1`
  builds the desktop binary in the same mode, and `docs/profiling.md` shows
  how to regenerate the list. See
  [`docs/adr/0214-bc2cpp-profile-guided-hot-only.md`](docs/adr/0214-bc2cpp-profile-guided-hot-only.md).

- A proven Hash receiver's clean `each_value` block is lowered to a native
  values-snapshot loop, removing its cfunc/RProc and dynamic block dispatch;
  unproven receivers retain the existing fallback, while a proven receiver that
  changes class trips the native inliner's guard. See
  [`docs/adr/0230-bc2cpp-hash-each-value-inlining.md`](docs/adr/0230-bc2cpp-hash-each-value-inlining.md).

- Direct module-body ivar assignments feed the existing receiver proofs, so
  module singleton methods such as `RGSS::Input#update` can use native
  `Array#each_index` loops instead of cfunc/RProc block fallbacks. Class-body
  and `class << module` ivars remain on the conservative fallback path. See
  [`docs/adr/0231-bc2cpp-module-body-ivar-layout.md`](docs/adr/0231-bc2cpp-module-body-ivar-layout.md).

- A zero-argument `Range#each` block now uses the same native counter loop as
  the one-argument form, removing one hot-only LCF cfunc/RProc fallback. See
  [`docs/adr/0157-bc2cpp-interpreter-unlock.md`](docs/adr/0157-bc2cpp-interpreter-unlock.md).

- A mandatory-arity method can now inline a one-level literal `times` block
  that forwards its own `yield`, removing the `LCF::Array2D#each` fallback
  while preserving break, return, exception, and missing-block behavior. See
  [`docs/adr/0157-bc2cpp-interpreter-unlock.md`](docs/adr/0157-bc2cpp-interpreter-unlock.md).

- The LCF chunk-scanning `loop` bodies now use direct EOF/terminator
  loops, removing two hot-only cfunc/RProc fallbacks while preserving
  `StopIteration#result` behavior. The measured Wio LCF object text shrinks by
  4,686 bytes. See
  [`docs/adr/0157-bc2cpp-interpreter-unlock.md`](docs/adr/0157-bc2cpp-interpreter-unlock.md).

- The remaining LCF schema and field-index builders now use direct index loops
  for their fixed `Array`/`Hash` receivers, removing the last two hot-only
  cfunc/RProc fallbacks. A same-flags Wio-style object comparison measures
  208 bytes less `.text` and 2,904 bytes less total object size. See
  [`docs/adr/0157-bc2cpp-interpreter-unlock.md`](docs/adr/0157-bc2cpp-interpreter-unlock.md).

- `RGSS::Profiler.section("name") { ... }` and `Profiler.frame { ... }` are
  compiled to a direct call around the native profiling primitives instead of an
  RProc and a by-name block dispatch, removing 21 of the 26 hot-only profiler
  block fallbacks in `mruby-rpg2k`. A same-flags Wio-style object comparison
  measures 5,901 bytes less `.text`. A computed section name, or a body
  containing `break`, keeps the existing fallback. See
  [`docs/adr/0232-bc2cpp-profiler-section-inlining.md`](docs/adr/0232-bc2cpp-profiler-section-inlining.md).

- A polymorphic call with more compiled definitions than the 16 an inline
  class-check chain allows (`update`, with 19 classes on the full build)
  finds its compiled method in one lookup table that every call site of the
  name shares. Any other class keeps ordinary Ruby dispatch. See
  [`docs/adr/0227-bc2cpp-poly-table-dispatch.md`](docs/adr/0227-bc2cpp-poly-table-dispatch.md).

- `--render_fps=N` caps how many of every 60 `Graphics.update` calls actually
  repaint the screen — `30`, `15` or `10` redraw the screen that many times a
  second instead of 60, to cut rendering CPU/GPU work and the memory
  bandwidth it costs on constrained hardware (handhelds, older phones, the
  PSP/Wio Terminal ports). Game logic, `Graphics.frame_count`, animation
  timers, message speed and `Wait` all keep running every call at the normal
  rate — the game plays and times identically at every setting, it just
  visibly updates less often:

  ```sh
  ./rpg_maker_clone --render_fps=30 --game_dir path/to/game
  ```

  Defaults to `60` (every frame renders); values outside `1..60` are clamped
  with a warning.

- For RPG Maker 2000/2003, a low `--render_fps` also shrinks the map scene's
  decoded-bitmap cache budgets (named graphics and toned-picture variants) by
  roughly the same ratio, evicting the least-recently-used entry sooner in
  exchange for real RAM saved on a constrained device — see
  [`docs/adr/0063-render-fps-scaled-bitmap-caches.md`](docs/adr/0063-render-fps-scaled-bitmap-caches.md).
  No effect at the default `60`.

- Read-only IR consumers borrow frozen reaching-definition cache entries while
  public callers retain independent mutable results.

### Build natively without Nix

- The supported build is the Nix flake (`nix develop`), which pins every
  dependency. On a plain Debian/Ubuntu box that has a C++ toolchain but no Nix —
  an agent container, a bare CI image — `scripts/native/build-without-nix.bash`
  gets to the same place:

  ```sh
  scripts/native/build-without-nix.bash            # -> ./build/rpg_maker_clone
  VERIFY=0 scripts/native/build-without-nix.bash   # build only, skip the checks
  ```

  It installs the SDL2 headers, initialises the `3rd/` submodules (empty in a
  plain clone), puts `rake` where `/bin/sh` can find it — mruby builds itself
  with it — and copies the two Unicode mapping tables the flake supplies through
  `$cp932_table` / `$jis0208_table` from `data/unicode-mappings/`, checking each
  against flake.nix's own sha256 so the build consumes the bytes Nix would hand it. It then proves the
  result works rather than just linking: `--rgss_effect_probe` under Xvfb, which
  measures real pixels, followed by both game boot checks on real project data.

- Linux CTest window, renderer, audio and error-dump probes select SDL's X11
  backend explicitly under Xvfb, including when launched from a Wayland session.

- Native CI cache restores run sequentially after checkout so their file hashes
  exist and JavaScript actions read a complete event payload; shell downloads
  and validation still overlap. See [CI scheduling](docs/ci.md#native-cache-restore-scheduling).

- **Formatting is checked by `build`, not by a lint job** — pre-commit runs there
  as a background step, so a formatting slip fails `build` with no compile error
  in the log. Locally, `pre-commit run clang-format --files <file>`: the hook
  installs its own pinned clang-format from PyPI, so it matches CI whatever the
  host has on PATH. Reaching for a `clang-format` binary directly works too, as
  `clang-format --dry-run --Werror <file>` run **from inside the repository** —
  clang-format finds `.clang-format` by walking up from the file's own directory,
  so checking a copy under `/tmp` quietly falls back to LLVM defaults and invents
  a diff of hundreds of unrelated lines. `scripts/native/build-without-nix.bash`
  notes the smaller traps as well, including why a line-length grep is not a
  substitute.

### Code coverage

- Nearly all of the runtime is Ruby (`mruby-*/mrblib`, ~39k lines against ~3k
  lines of C++ glue), and the `scripts/**/*_check.rb` harnesses load those exact
  sources under CRuby. `scripts/coverage/report.rb` runs the harnesses with
  CRuby's `Coverage` stdlib switched on and reports what they reached:

  ```sh
  ruby scripts/coverage/report.rb              # -> coverage/lcov.info + .json
  ruby scripts/coverage/report.rb --per-file   # every file, not just the tail
  genhtml coverage/lcov.info -o coverage/html  # browsable per-line report
  ```

  ```
  mruby-lcf      #####################...   89.3%     352 / 394
  mruby-rgss     #############...........   53.8%     420 / 780
  mruby-rpg2k    ######################..   93.2%   12366 / 13273
  total          ####################....   84.2%   14259 / 16936
  ```

- CI's `ruby-checks` job publishes the same table in its job summary and the
  files as the `ruby-coverage` artifact. It is report-only; `--min-line-rate`
  turns it into a gate when a floor is wanted.

- The total is a **floor**: `mruby_test` and the native smoke tests exercise the
  same sources inside mruby, where no `Coverage` module exists, so what only
  they reach counts as uncovered here (which is why the MV/MZ runtime files read
  0%). The RGSS runtime no longer does: the `rgss-cruby-test` check runs the
  real mruby-rgss test suite under CRuby through a compatibility layer
  (`scripts/rgss/cruby_compat.rb` + `scripts/rgss/cruby_test_check.rb`), lifting
  `mruby-rgss` to ~52%. `docs/coverage.md` and
  `docs/adr/0049-ruby-line-coverage-from-the-host-side-checks.md` cover the
  details and the trade-off.

- The [bc2cpp check policy](docs/bc2cpp-check-tiers.md) audits execution tiers,
  prerequisites and host versus full fixture registrations without scheduling extra work.

- Native bc2cpp scope and registration checks share a host suite; native return
  kinds and signature contracts share another. See [native check suites](docs/bc2cpp-native-checks.md)
  for commands and CI prerequisites.

- [Adding bc2cpp checks](docs/bc2cpp-adding-checks.md) covers fixture isolation,
  execution requirements, CI registration and validation when reorganizing suites.

- Constant typing shares compatible positive and unknown-receiver fixtures while
  retaining separate worlds for method redefinitions; see [CI fixtures](docs/ci.md#constant-typing-fixtures).

### Play in the browser (WebAssembly)

- The runtime cross-compiles to WebAssembly with Emscripten and ships a page
  (`index.html` + `index.js` + `index.wasm`) that **loads an RPG Maker project at
  runtime** — one build plays any game, nothing has to be baked in at compile
  time.

  ```sh
  ./scripts/download/freepats.bash                  # MIDI instruments, once
  emcmake cmake -S . -B wasm-build -GNinja
  cmake --build wasm-build
  ruby scripts/serve.rb wasm-build --port 8000   # then open localhost:8000
  ```

  The first line is what makes an RPG2000 project's `.mid` BGM audible in the
  page; it is picked up automatically by the configure that follows (see the
  audio section below). Skip it for a page ~32 MiB lighter and silent on MIDI.

- The page's loader accepts three sources for an RPG Maker 2000/2003 (RPG2k) or
  XP project:
  - **a local `.zip`** — always works, no network;
  - **a direct `.zip` URL** — the host must allow cross-origin fetches (CORS);
  - **a GitHub repository** — `owner/repo`, `owner/repo@ref`, or a
    `github.com/owner/repo` URL, resolved to its `codeload` zip archive.
- The zip is unpacked in the browser with the native `DecompressionStream` API
  (no third-party JavaScript), the folder containing `RPG_RT.ldb` (RPG2k) or
  `Game.ini` (XP) is located and mounted at `/game` in the virtual filesystem,
  and the game starts. A zip wrapped in a top-level folder (as GitHub archives
  always are) is handled automatically.
- Because browsers block cross-origin downloads unless the host opts in, GitHub
  and most arbitrary `.zip` URLs need a **CORS proxy**: enter its prefix in the
  loader's optional field, or simply download the zip and use the local-file
  path, which needs no network. You can self-host the proxy as a free Cloudflare
  Worker (code in [`scripts/cors-proxy/`](scripts/cors-proxy/)) — see
  [`docs/cors-proxy.md`](docs/cors-proxy.md) for the one-command deploy.
- Downloaded archives are **cached** (via the Cache Storage API, keyed by the
  resolved URL), so re-loading the same URL or repo skips the network. Tick
  *Re-download (ignore cache)* to force a fresh copy (e.g. to pick up new commits
  on a GitHub `HEAD` archive), or *Clear cached archives* to drop the whole
  cache.
- The URL and proxy fields are **remembered across reloads** and mirrored into
  the address bar as a `?url=…&proxy=…` query, so the page is bookmarkable and
  shareable — opening a link with a `?url=` auto-loads that project. (Values are
  also kept in `localStorage`, so a plain reload restores whatever was last
  typed even without a query string.)
- **Save data survives a reload.** Every maker's save file is mirrored into the
  browser's IndexedDB (via Emscripten's `IDBFS`), keyed by the loaded project,
  and copied back before that project next starts — Continue/Load sees the
  previous session's progress even though `/game` itself is rebuilt from
  scratch on every page load. See [docs/adr/0064](docs/adr/0064-wasm-save-persistence-idbfs.md).
- A project can still be **baked into the page** at build time with
  `-DWASM_GAME_DIR=/abs/path/to/game`; that page auto-starts the game with no
  interaction (and the loader is skipped).
- The page draws an **on-screen keypad** (D-pad plus OK/Cancel/Dash, the L/R
  shoulders and the A/X/Y/Z buttons) beneath the canvas, so the game is playable
  by touch or mouse without a physical keyboard; the keyboard keeps working too.
- The canvas shows a live **FPS/CPU overlay** in the top-right corner, the
  same one the Android build draws — a browser tab has no title bar or
  terminal to show `--profile`'s output (see "Profiling" above), so this is the
  only on-screen way to see frame rate here. Its CPU% covers the whole frame,
  Ruby game logic and input included (`src/main.cxx`). Press **F3** to hide or
  show it, so it does not have to sit over the picture during normal play;
  the key is not bound to anything else in the browser build.
- **Scaling is the page's job, not the engine's.** The canvas holds one pixel
  per game pixel (320x240 for RPG2000/MV, 640x480 for XP) and the page sizes the
  element in CSS — the whole-number zoom the screen has room for (2x for a
  320-wide game on a desktop), filling the width on a screen too narrow for it,
  with `image-rendering: pixelated` to keep it crisp. The frame is therefore
  presented 1:1 and the browser does the upscale, instead of the software
  renderer stretching every frame into a doubled window.
- CI publishes this page: pushes to `master` deploy it to **GitHub Pages**, and
  commenting `/preview` on a pull request builds that PR and posts a
  **Cloudflare Pages** preview URL back on it. See
  [`docs/deploy.md`](docs/deploy.md) for the one-time repo setup (Pages source +
  Cloudflare secrets).
- bc2cpp CI enables CRuby's YJIT for host analysis and code generation,
  including nightly fixture and mutation checks. Mutation workers flush Ruby
  failure output so the pool can stop caught mutants promptly. See [the CI guide](docs/ci.md)
  for verification and local comparisons.
- bc2cpp initializes argument registers directly and removes unreferenced
  nil-only register declarations from ordinary compiled methods and blocks
  (see [generated register declarations](docs/bc2cpp-register-output.md)). The
  declaration scan streams canonical register matches without allocating a
  string for each occurrence.
  A liveness pass over the emitted instruction texts also drops dead register
  copies and constant loads and propagates plain copies (`BC2CPP_REGISTER_FLOW=0`
  turns it off; see [the same page](docs/bc2cpp-register-output.md)).
  Register-read masks accumulate during text scanning without intermediate
  register lists.
- bc2cpp binary decoding shares source-file lookups between filename and line
  metadata and avoids per-instruction enumerator allocations. The binary-loader
  check compares source locations and instructions with mrbc (see
  [CI documentation](docs/ci.md)).
- Manual bc2cpp nightly runs can compare decoded-tree reuse for repeated worlds,
  restoring private objects before each analysis. It defaults off because cold
  population can slow a parallel build. See
  [ADR 0411](docs/adr/0411-bc2cpp-decoded-tree-cache.md).
- bc2cpp test builders run mruby prerequisite tasks concurrently with bounded
  Rake workers, reducing cold fixture and width-build setup time. See
  [the CI guide](docs/ci.md).
- bc2cpp reuses repeated bytecode dataflow queries during analysis and code
  generation; bounded caches also reduce repeated work in fixture tests. See
  [ADR 0409](docs/adr/0409-bc2cpp-dataflow-query-cache.md).
  Its independent test oracle shares immutable definition sets and avoids duplicate
  queued instructions; see [the CI guide](docs/ci.md).
- The bc2cpp CI gate runs 197 fixture checks in three independent shards alongside the
  closed-engine build and game sweep. All shards remain required through the `bc2cpp`
  status check; see [CI scheduling](docs/ci.md#bc2cpp-job-setup-and-check-scheduling).
- CI preserves full build, fetch and successful check output, including compiler warnings and
  generator diagnostics, alongside timing tables. See [CI output](docs/ci.md#full-output).
- Fresh bc2cpp processes reuse source-only gem-owner and lint facts, and source readers share
  unchanged Prism syntax within each process. Content and parser-version keys keep source
  edits visible; see [source parsing](docs/ci.md#source-parsing-and-source-only-facts).
- CI also runs the width-sensitive bc2cpp checks on a 32-bit-`mrb_int` and a
  no-bigint mruby (the Emscripten/Wio/PSP widths) and listens for merge-queue
  runs; [`docs/ci.md`](docs/ci.md) lists the repository settings the owner has
  to enable for the queue.

### Android

- A Gradle/CMake project under [`app/android`](app/android) builds the runtime
  into an Android APK via SDL2's Java `Activity` glue — additive to and
  independent of the desktop/wasm build, using the same root
  [`CMakeLists.txt`](CMakeLists.txt) rather than a separate copy of it. See
  [`app/android/README.md`](app/android/README.md) for build instructions and
  [`docs/adr/0058-android-port.md`](docs/adr/0058-android-port.md) for the
  design.
- **Status: native build bring-up, untested on a device or emulator.** It
  produces a real, installable debug APK (mruby, SDL2/SDL2_mixer,
  gflags, ng-log, uni-algo and quickjs-ng all cross-compiled and linked), but
  has not been run on real Android hardware or an emulator yet — see the
  app's own README for exactly what that does and doesn't cover.
- There is no in-app project picker yet: `adb push` an RPG Maker project's
  files to the app's external-files directory (the Android equivalent of the
  PSP port's fixed Memory Stick path), matching the PSP port's own
  "one install, one game" scope for its first slice.
- RPG Maker MV/MZ (the WebGL/quickjs-ng maker) does not render on Android in
  this first slice, for a real, documented reason (an EGL symbol Android's
  `libEGL.so` doesn't export) — RPG2000/2003, XP and VX/VX Ace are
  unaffected. See the ADR.

### iPod nano 7th generation (homebrew)

- [`app/nano7/rpg2k_walk`](app/nano7/rpg2k_walk) walks a real RPG Maker
  2000/2003 map on a jailbroken iPod nano 7th generation via the
  [NanoApps](https://github.com/nfzerox/NanoApps) homebrew SDK. Unlike every
  other port above, this is **not** the mruby/RGSS engine on a new display
  backend — NanoApps caps a compiled app image at roughly 500 KB, far under
  what this repo's mruby + RGSS/RPG2k gem stack needs, so it is instead a
  small from-scratch C engine. A new host-side exporter
  (`scripts/export_nano7_map.rb`) does the real LCF parsing and chipset/
  autotile compositing once, on this repo's own pure-Ruby tooling, and writes
  a compact binary the on-device app reads directly. See
  [`docs/adr/0061-ipod-nano-7-homebrew-map-walk.md`](docs/adr/0061-ipod-nano-7-homebrew-map-walk.md)
  for why, and the app's own README for build/install instructions.
- **Scope: map walking, not the game.** Tile rendering (including autotiles)
  and grid movement with real collision, for one static map, drawn as the
  project's own initial party leader with map events as static sprites
  alongside it — no event commands, battle or menus.
- **The water animates, and so does the hero**, on RPG2000's own clocks
  ([`docs/adr/0094`](docs/adr/0094-walk-map-tile-animation.md),
  [`0096`](docs/adr/0096-walk-map-hero-sprite.md)). The export asks
  `Game::ChipsetLayout.anim_ab` / `.anim_c` and `Game::CharSet` what those
  clocks and frames are rather than restating their rules, ships the frames
  each tile or the hero's own walk cycle draws, and the device advances a
  counter and redraws only what moved. A blocked step still turns the player
  to face it, the same bump-turn the genuine renderer does. 480 bytes of
  device code for the tile clocks, and a map that animates nothing costs the
  frame loop nothing.
- **Map events draw too, as static sprites**
  ([`docs/adr/0102`](docs/adr/0102-walk-map-event-sprites.md)): whichever
  page a fresh save's own page-selection rules would pick, if that page
  carries a CharSet graphic, drawn before or after the player by the same
  below/same/above-characters layering the genuine renderer uses — no live
  facing, walk cycle, or event command, just the one resting frame a
  brand-new save would see. Verified against Nepheshel's own 543 maps: the
  worst carries 256 sprited events reducing to 12 distinct pictures, well
  inside each target's cap.
- Verified on real hardware: `.hbapp` image ~4.5 KB (well under the ~500 KB
  ceiling), installed via NanoApps on a jailbroken nano 7G, walking a real
  exported map with working collision. Chipset transparency is honoured: the
  export keys on palette index 0 exactly as the real renderer does, the app
  composites a cell's two layers before blitting, and a map's parallax
  background is reduced to a single backdrop colour behind it — an island
  map's sea comes out as sea rather than as holes. See the ADR.
- **A tile pixel is one byte** and **a map cell 2.5**
  ([`docs/adr/0092`](docs/adr/0092-walk-map-indexed-atlas.md),
  [`0093`](docs/adr/0093-walk-map-packed-cells.md)): a pixel indexes the
  map's own palette — which is what an RPG Maker chipset is to begin with —
  and a cell is a byte of lower-layer index, a byte of upper, and a nibble of
  passability. Both are lossless, byte-for-byte the same picture and the same
  collision. This is what the port's RAM budget turns on: the nano app's
  `.bss` is **~171 KB** (108 KB of map/atlas, a fixed ~9 KB for the hero's
  own frames, and a fixed ~54 KB for the event-sprite atlas and table —
  [`docs/adr/0102`](docs/adr/0102-walk-map-event-sprites.md)) where the
  first slice needed 336 KB, and the Wio Terminal now takes the same
  128×128 maps the nano does, in less SRAM than 64×64 cost it two revisions
  ago.
- **The same engine also runs on the Wio Terminal.** The device-independent
  half — the file format, the movement rule, the camera, the layer
  compositing — is
  [`app/shared/rpg2k_walk`](app/shared/rpg2k_walk), plain C with no I/O; each
  device supplies only its own buffers, screen and buttons. The Wio Terminal
  walk firmware (`env:wio_walk`) was removed; the Wio build is now the
  closed-world game only ([`app/wio/README.md`](app/wio/README.md)). The shared
  core is covered by the `walk_core` ctest and the nano 7G host emulator. See
  [`docs/adr/0091-shared-minimal-walk-engine.md`](docs/adr/0091-shared-minimal-walk-engine.md).
- **A host-side emulator for the nano 7G app itself.**
  [`app/nano7/host`](app/nano7/host) implements the small
  `hb_raw_surface`/`hb_sdk` API surface `rpg2k_walk.c` calls (on top of this
  repo's own SDL2 dependency, no new one added) and links that device source
  file *unmodified* into a native `nano7_walk_host` executable — an
  interactive window with the mouse as touch, or a headless
  `--frames N --screenshot out.bmp` mode that needs no display at all. Unlike
  the Wio Terminal's Renode platform ([`docs/adr/0094`](docs/adr/0094-wio-terminal-renode-emulator.md)),
  this does not emulate the nano 7G's Cortex-A8 SoC or its proprietary OS —
  `rpg2k_walk.c` never touches either directly, only this six-function API,
  which is the right thing to reimplement instead. The `nano7_host_smoke`
  ctest exports a real Nepheshel map and asserts the rendered frame actually
  shows real map content, not a blank fill. See
  [`docs/adr/0102-ipod-nano-7-host-emulator.md`](docs/adr/0102-ipod-nano-7-host-emulator.md).
- **A real ARM Cortex-A8 build too, for CPU cost.** The host build above
  runs natively on the build machine's own CPU, so it has nothing to say
  about device timing. [`app/nano7/qemu`](app/nano7/qemu) cross-compiles
  `rpg2k_walk.c` with the same `arm-none-eabi-gcc -mcpu=cortex-a8` NanoApps'
  own SDK uses and boots it under `qemu-system-arm`'s real `cortex-a8` core
  on the `realview-pb-a8` machine — a real PL110 display controller QEMU
  already ships (verified pixel-correct against a hand-drawn test pattern,
  no new peripheral code needed, unlike the Wio Terminal's Renode work
  below), and the Cortex-A8 PMU's real cycle counter, giving a genuine (if
  approximate — see the ADR) per-frame CPU cost signal the host build
  cannot. The `nano7-qemu` CI job boots a real exported map through it on
  every push. See
  [`docs/adr/0103-ipod-nano-7-qemu-cortex-a8-emulation.md`](docs/adr/0103-ipod-nano-7-qemu-cortex-a8-emulation.md).

### Reporting an error

When the engine dies on a Ruby exception it no longer just prints a backtrace
and quits — it assembles **one copy-pasteable report** so a bug can be reported
without a terminal, a build tree or a rebuild. The report holds the exception
and its backtrace, the revision and build type it came from, the platform, the
project that was loaded, where the engine caught the failure, and the tail of
the runtime log (the `[RPG2k]` / `[RGSS]` lines that led up to it — usually the
part that explains it). Nothing else is collected.

- **In the browser**, a crash replaces the frozen canvas with an error panel
  holding the report and a **Copy error report** button (or **Download** for a
  `.md` file). The page adds what only it knows: the address, the browser, which
  project was loaded and its own log tail. A problem that does *not* crash the
  game — a wrong picture, silence where there should be music — has the same
  report a click away under *Runtime log → Copy diagnostics*. Errors thrown by
  the page or the wasm runtime itself are reported the same way.
- **On the desktop**, the report is printed to stderr between
  `----- BEGIN RPG MAKER CLONE ERROR REPORT -----` / `----- END ... -----`
  markers and written to `error-report.md` in the working directory. Point it
  somewhere else with `--error_dump=path/to/report.md`, or pass an empty value
  to write no file.
- The log tail comes from `RGSS::ErrorReport`, which tees `$stderr` through a
  bounded ring buffer (`mruby-rgss/mrblib/error_report.rb`); nothing about the
  existing logging changes. The report path is itself tested end to end —
  `--error_dump_probe` raises a real exception and checks the resulting report
  still carries the exception, the backtrace, the captured log and the run
  context (the `error_dump` ctest), and `scripts/error_report_check.rb` checks
  the capture on CRuby. The wrapper exposes the runtime's write methods plus
  an explicit `flush`; bc2cpp can therefore remove its closed-world
  `method_missing` fallbacks. See
  [`docs/adr/0027-copyable-error-report.md`](docs/adr/0027-copyable-error-report.md)
  and [`docs/adr/0229-bc2cpp-tee-explicit-delegation.md`](docs/adr/0229-bc2cpp-tee-explicit-delegation.md).

### Text and fonts

- Window and menu text is rasterised with **stb_truetype** from the project's
  own font: RPG Maker XP/VX pick a family name out of the project's `Fonts/`
  folder (`RGSS::Font#name`, matched leniently against the file names), MV/MZ
  load the first font under `fonts/` — `.ttf`/`.otf`, or the `.woff` that MZ
  projects actually ship, unpacked to the sfnt inside it. Size, bold, italic,
  outline, shadow and the colours all come from the `Font`
- **Projects that ship no font get one once you fetch it.** On Windows the
  maker's default resolves to a system font (`MS PGothic`) that is not ours to
  redistribute, so a project can easily ship none — and then every window drew
  with the built-in 12px **shinonome** bitmap font whatever size it asked for
  (MV/MZ, whose text is all TrueType, drew nothing at all). Run
  `./scripts/download/default-font.bash` to install
  [M PLUS 1p](assets/fonts/README.md) into `assets/fonts/` (~1.7 MiB,
  git-ignored, SIL Open Font License); the engine finds it at startup and the
  XP/VX/MV/MZ runtimes fall back to it. A font the project *does* ship still
  wins, `RPG_DEFAULT_FONT` overrides the choice, and `-DWASM_DEFAULT_FONT=ON`
  bakes it into the web page. See
  [`docs/adr/0028-bundled-default-ui-font.md`](docs/adr/0028-bundled-default-ui-font.md)
- **RPG2000/2003 keeps shinonome deliberately.** Its metrics match RPG_RT's MS
  Gothic, which is what the render-parity comparisons above are measured
  against, so the fallback is opt-in per maker (`RGSS::Font.default_path`) and
  RPG2000 does not opt in

### Audio

- `RGSS::Audio` plays real music and sound through an
  [SDL_mixer](https://github.com/libsdl-org/SDL_mixer) back-end: looping **BGM**
  and **BGS**, one-shot **ME** (music effects that interrupt the BGM and then let
  it resume) and overlapping **SE** sound effects, with per-channel volume
- Filenames from the game data are resolved the same way graphics are — under
  `GAME_DIR`/`RTP_DIR`, in the `Music/`, `Sound/` and `Audio/*` sub-folders, and
  with the usual extensions (`.ogg`, `.wav`, `.mid`, `.mp3`, `.flac`) — so the
  event interpreter's *Play BGM* / *Play SE* commands are audible
- **MIDI plays once you fetch the instruments.** RPG2000 projects ship most of
  their music as `.mid`, which carries note events but no audio, so SDL_mixer's
  built-in TiMidity synthesiser needs a patch set to make any sound. Run
  `./scripts/download/freepats.bash` to install
  [FreePats](assets/timidity/README.md) into `assets/timidity/` (~32 MiB,
  git-ignored); the engine finds it at startup. Without it, MIDI loads and plays
  silence — `RGSS::Audio.midi_available?` and a startup warning report that.
  `TIMIDITY_CFG` points the engine at a different (e.g. fuller) patch set
- MIDI is synthesised for **BGM and ME** only — SE and BGS play as mixer
  samples, which SDL_mixer never synthesises MIDI for. Pitch/tempo is accepted
  for API compatibility but not applied (SDL_mixer has no pitch control)
- **MIDI works in the browser too.** Emscripten's SDL2_mixer port compiles one
  decoder per requested format and defaults to OGG-only, so the build asks for
  `-sSDL2_MIXER_FORMATS=ogg,mid` to get the TiMidity decoder, and the page
  carries the patch set as ~32 MiB of packaged data. That happens on its own:
  `-DWASM_MIDI_PATCHES` defaults to `AUTO`, which packages the patches whenever
  `scripts/download/freepats.bash` has already run — so download first, then
  configure. Pass `ON` to require them regardless (what CI does, because its
  download runs alongside the configure), or `OFF` for a slimmer page whose
  `.mid` playback is silent. A page without them says so in its on-screen log
  rather than just going quiet
- The patches ride in their own `timidity*.data` packages rather than the
  runtime's `index.data`, split to keep every published file under Cloudflare
  Pages' 25 MiB per-file limit so PR previews can deploy
  (`scripts/pack-timidity-data.rb`, ADR 0031). Serving the page means serving
  `timidity.js` and those packages alongside `index.*`
- **More resilient audio timing in the browser.** Unlike the desktop build,
  where SDL_mixer mixes on a real OS audio thread (see "Profiling" above and
  `docs/profiling.md`), the Emscripten build has no such thread — there is no
  `-pthread`/`-sUSE_PTHREADS` or `-sAUDIO_WORKLET` here, so the browser's
  ScriptProcessorNode-based audio callback runs on the same single JS thread
  as the game loop. The frame-pacing wait `Graphics.update` does every frame to
  hold 60fps used to be a blocking OS sleep, which starved that thread and
  showed up as delayed/glitchy audio; it is now left to
  `emscripten_set_main_loop`'s own non-blocking scheduling instead
  (`src/main.cxx`, `mruby-rgss/src/lib.cxx`). Separately, the mixer's output
  buffer is now *larger* in the browser build (`src/sdl_audio.cxx`): a
  ScriptProcessorNode callback that fires late does not resync to the clock,
  it just stays that late and compounds on every further stall — sustained
  input like holding a direction key is exactly the case likeliest to
  trigger it — so more buffer headroom trades a little fixed latency for
  much better resistance to that failure mode. See `docs/profiling.md` for
  why this needs a bigger buffer rather than a smaller one, and what a more
  complete fix (AUDIO_WORKLET) would take.
- **RPG2000/2003's message window can read itself aloud**, in Zundamon's
  (ずんだもん) voice, opt-in via `--zundamon_tts`: each Show Text/Show Choices
  page's plain text (control codes already expanded — actor names, variables)
  is spoken as the page opens, through a bundled offline [VOICEVOX
  CORE](https://github.com/VOICEVOX/voicevox_core) synthesis stack
  (`RGSS::Tts`) rather than a separate VOICEVOX Engine process or any network
  access at play time. The stack (~90 MiB: VOICEVOX CORE, its ONNX Runtime,
  the Open JTalk dictionary and Zundamon's voice model) is downloaded rather
  than committed:

  ```sh
  ./scripts/download/voicevox-zundamon.bash
  ./rpg_maker_clone --zundamon_tts --game_dir path/to/game
  ```

  `--zundamon_tts_style` picks among Zundamon's four bundled styles (3
  ノーマル/normal — the default, 1 あまあま/sweet, 7 ツンツン/curt, 5
  セクシー/sultry); `--zundamon_tts_speed`/`_pitch`/`_intonation`/`_volume`
  tune the AudioQuery scale factors VOICEVOX itself exposes, each defaulting
  to VOICEVOX's own neutral value. Reaching an entirely different VOICEVOX
  character needs its own downloaded voice model, which the download script
  above does not fetch. With nothing downloaded (or on a build this feature
  does not cover —
  desktop native only; see `docs/adr/0046-zundamon-message-narration.md`) the
  flag logs why and the game runs exactly as it would without it
  (`RGSS::Tts.available?`). Audio generated this way must be credited
  "VOICEVOX:ずんだもん" — see `assets/voicevox/README.md`

## TODO

See [`docs/TODO.md`](docs/TODO.md) for the detailed, per-maker TODO list.

Receiver flow also models [readonly Ruby call effects](docs/bc2cpp-readonly-call-effects.md) for proven zero-argument getter bodies.

Receiver analysis positional binding is described in [call-context arguments](docs/bc2cpp-context-arguments.md).

Repository utilities are grouped by purpose under `scripts/`; see the
[script directory guide](docs/scripts.md) for locations and example commands.
