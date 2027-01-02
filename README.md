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

### Game menu
- Starting the binary from a terminal without `--game_dir` lists the game
  folders in the current directory (or in `--games_dir=DIR`) and asks which to
  run. Type the number and Enter; `q` quits
- A game that ends (including End Game / Shutdown) returns to the list. Each
  game runs as its own process with the same options
- A current directory that is itself a game starts that game directly, as before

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
  `# frozen_string_literal: true` gets CRuby's frozen string literals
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
  nfcxx's nfcast-js interpreter ([`docs/mvjs-engine.md`](docs/mvjs-engine.md))
  and provides the browser host the game expects — `window`/`document`/`XMLHttpRequest`/`Image`,
  `requestAnimationFrame` and timers, `localStorage` and NW.js `require('fs')`
  saves — so the corescript, PIXI and any plugins execute unmodified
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
  cannot run (its JavaScript engine has no WebAssembly). Rather than staying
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

### NScripter

- An **NScripter** visual novel (a folder with `0.txt` .. `9999.txt`,
  `nscr_sec.dat`, `nscript.dat`, or `nscript.___` beside its EXE) plays its script (`mruby-nscr`): text with click waits and
  page breaks, `bg` / `ld` / `cl` / `print`, `select` / `selgosub` / `selnum`,
  the script's own choices (`csel`),
  variables, arrays and aliases, `if` / `for` / `goto` / `gosub` / `defsub`,
  picture and text sprites (`lsp` / `csp` / `msp` / `vsp` / `cell`), scaled and turned ones (`lsp2` ..), buttons
  (`spbtn` / `btn` / `btnwait`, `bsp` / `bexec`), the script's own click
  waits (`textgosub`), `trap`, music and sound, and files from `arc.sar` /
  `arc.nsa` (stored, LZSS, SPB and NBZ) and `00.ns2` .. . Confirm or a click
  advances; holding Ctrl skips.
- A right click (or Cancel) opens the game's `rmenu`: save and load slots,
  the pages already read, the picture without its text window, skip and
  reset. `savegame` / `loadgame` / `systemcall` use the same saves, written
  to the game folder as `nscr_save<N>.sav`, with the global variables in
  `nscr_global.sav`. NScripter's own `save*.dat` are neither read nor
  overwritten.
- In a button wait the wheel, the keys a script asks for (`getenter`,
  `getcursor`, ..) and its time limit (`btntime`) answer too; at a click wait
  the wheel turned up opens the pages already read.
- `textfield` and `input` take typed text; Enter ends them.
- A game's `system.lua` (NSLua) runs, with its direct drawing functions
  (`NSD...`).
- Auto mode (`automode`) starts from the game's menu; any input ends it.
- Plugin DLLs (`exec_dll`, `setlayer`, DLL effects) run in an external host that
  you turn on, or are answered from a `dll.txt` ([docs/nscr-dll.md](docs/nscr-dll.md)).
  Without either, `getret` gives 0 and a DLL effect cross-fades. A command the engine does
  not know is logged once as `[NSCR] line N: ...` and skipped.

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
  `class` with methods, several bases and `super()`, `try`/`except`/`finally` and
  `raise`, `import random [as r]`), `if`/`elif`/`else`, `while`,
  conditional menu choices and `[expr]` in dialogue, captions, screen text
  and names (nested brackets, `!r!s!t!i!q!u!l!c`, `:format`, `[[`); a say's
  speaker may be an expression (`store.e`, `cast[0] happy "..."`);
  `persistent.*` fields
  are kept in `save/persistent`. Expressions take lists, dicts, subscripts
  and slices, `x if c else y`, `lambda`, list/dict/set comprehensions and
  generator expressions, bit and set operators, `|` on dicts, `store.x`, the
  builtins `len str int float abs min max round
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
  (`None` marks a caption; `screen=` names the screen that draws it and
  other keywords are passed to that screen, as for `menu (screen="x"):`).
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
  game folder and archives; `os.environ` reads empty) are provided, and the
  game's own `.py` modules (`game/`, `game/python-packages/`) import;
  `renpy.open_file` and `open` read the game's files. Classes
  may subclass `Action`, `BarValue`, `InputValue` and `renpy.Displayable`:
  a screen runs such an action, draws the bar's `ui.adjustment`, edits the
  input value, and renders the displayable, sending it mouse, key and
  `renpy.timeout` events. Such a displayable also shows as an image (`image x =
  MyWidget()`, `show`, `show expression`, `scene`) or a transition;
  `renpy.Render` has `blit`, `place`, `fill`, `zoom`, `subsurface` and
  `canvas()` (rectangles, polygons, circles, ellipses, lines), and Python can
  make `Text`, `Transform`, `Composite`, `Fixed`, `HBox`/`VBox`, `Crop`,
  `Tile`, `Frame`, `Model` and `DynamicDisplayable`; pygame surfaces are not
  supported. Class instances are saved by class name and
  attributes, shared references and cycles kept (a class gone at load gives
  None, logged). `with` runs only over a class with
  `__enter__`/`__exit__`; other Python (other modules and calls) is skipped
  with a log line. Compiled `.rpyc` scripts (loose or inside `.rpa`
  archives) run when there is no `.rpy` of the same name, their `transform`,
  `show ...:` ATL and `screen` blocks included (checked against files built by
  Ren'Py 7.4 and 8.5); a tree where no script loads is refused.
  `init N`, `init offset` and `define N x` order the definitions as Ren'Py
  does.
  `ruby scripts/renpy/testbed_check.rb path/to/Project` parses every
  script and reports what the subset skips;
  `ruby scripts/renpy/sdk_games_check.rb path/to/renpy-sdk` plays the SDK's
  own `the_question` and `tutorial` headless and lists what they hit.
  In `.rpy`, `renpy.register_statement` supports `parse` and `execute` for
  single lines and inline `block="script"` bodies. The lexer supports `word`,
  `keyword`, `integer`, `string`, `rest`, `require`, `eol` and `expect_eol`.
  A `block="atl"` statement's block is handed to `execute` as `atl=`.
  `renpy.show(name, at_list=, tag=, zorder=, behind=, what=, atl=)`,
  `renpy.hide(name)` and `renpy.scene()` work from Python (`layer=` is not
  read).
- Saves go to `save/<n>.rpysave` in the project: slot 1 is an autosave at
  every line (title **Continue**), cancel at a line saves to slots 2–4, and
  title **Load** resumes any slot.
- Player controls: L (Q/PageUp) rolls back a line (64 steps, vars, sprites,
  music, shown screens and call scopes included), R (W/PageDown) opens the history of shown lines, held
  Ctrl skips (all text, not only seen) and A (C key) toggles auto-forward.
  The mouse wheel rolls back (up) and advances (down) in the SDL builds (desktop and browser).
- `with dissolve` / `fade` / `flash`, `Dissolve(t)` and `Fade(out, hold, in)`
  blend the screen change; `move`/`ease`/`movein*`/`moveout*`, wipes, slides,
  pushes, irises, zooms, `blinds`, `squares`, `swing`, `vpunch`/`hpunch`,
  `pixellate`, custom `CropMove`s, `ImageDissolve`, `AlphaDissolve`,
  `ComposeTransition` (moves only under a wipe, dissolve or move),
  `MultipleTransition`, time warps and transitions written as Python
  displayables (not ATL ones) animate it, also from `renpy.transition` /
  `renpy.with_statement`, `nvl show/hide <t>` and
  `config.adv_nvl_transition`/`nvl_adv_transition`. A transform taking
  `old_widget` and `new_widget` runs as a transition for its `delay`, over
  black. A `Dissolve` or `Fade` of the master layer alone (`with {"master":
  dissolve}`, `renpy.transition(t, layer="master")`) leaves the say window
  and the screens out, and `SubTransition(rect, t)` cuts one to its
  rectangle; other layer and sub-transitions run on the whole screen.
  Confirm skips; other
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
- Audio: `play`/`queue`/`stop` and `renpy.music`/`renpy.sound` for `music`,
  `sound`, `voice`, `audio` (sounds overlap) and channels made by
  `renpy.music.register_channel`, each with its own playlist, `loop`,
  `fadein`/`fadeout`, `volume`, pause and `<from 1 to 2 loop 1.5>` specs;
  `audio.name`s, `game/audio` files by base name and files inside `.rpa`
  archives play too. A fade between two music tracks is not a crossfade.
  Builds without SDL have the music channel only.
  Rollback and saves keep the playlists; the music track resumes near where
  it was.
- A voice stops at the next line unless `voice sustain`, is named through
  `config.voice_filename_format` and muted for a `Character(voice_tag=)`
  listed in `persistent._voice_mute`.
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
  `null`, `if`/`for`/`use`/`$`/`default`, `key` and `timer`, with `modal`,
  `zorder`, `tag` and `renpy.call_screen`. Buttons and keys of a `show
  screen` screen work over the running game. Ren'Py's standard actions run
  (`Return`, `Jump`, `Call`, `Show`, `ShowTransient`, `Function`, `Notify`,
  `Confirm`, `If`, `Set*`/`Toggle*`/`Cycle*`/`Increment*`, `Play`, `SetMixer`
  ..), singly, in lists or returned by a function.
  `drag`/`draggroup`, `areapicker`, `mousearea`, `showif`, `nearrect` and `dismiss` work;
  `viewport`/`vpgrid` clip and scroll both ways (arrow keys, the wheel with `mousewheel`,
  dragging non-interactive content with `draggable True`, or hovering near an edge
  with `edgescroll (distance, speed)` in pixels and pixels per second). `bar`/`vbar`
  draw their value (`AnimatedValue` moves to it over its delay; a `VariableValue`/`FieldValue`/`Preference` bar moves with left/right
  and the mouse, also in a `show screen` HUD over running dialogue), `button:`
  blocks, `imagemap` (`hotspot`s pick like buttons, `hotbar`s like bars, cut
  from the state images or `auto`), `on "show"`/`"hide"` and `at` (ATL plays) work,
  and screen text wraps to its container. `input` and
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
  advances dialogue. A game's own `save`/`load` screens (`FileAction`,
  `FilePage`, `FileTime`, `FileScreenshot`, ...) open from `ShowMenu` and on
  cancel at a line, with rotating quick and automatic slots.
  `Gallery`, `MusicRoom`, `Replay` (from the title's menus) and tooltips
  (`tooltip`/`GetTooltip()`, `Tooltip`, `hovered`) work, unlocked by the
  images, sounds and labels the player has met.
  The game's own `main_menu` (`Start()`/`Start("label")`, `ShowMenu("load")`,
  `Continue()`/`FileLoad(name)`, `Quit()`) and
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
- Images go on any layer (`onlayer`, `config.tag_layer`, `renpy.add_layer`).
- Labels take parameters (`label greet(name, polite=True):`, bound for the
  call and restored at its return, also after a rollback or a load); `call`/`jump expression`, `call ... from`,
  menu captions, `menu name:` and local labels (`label .x:`, `jump .x`) work.
  Translations in `game/tl/<language>` apply once a language is chosen
  (`Language()`, `renpy.change_language()`, `config.language`,
  `config.default_language`; kept in `save/persistent`): `translate x
  strings`, dialogue blocks (matched by Ren'Py's identifiers; a line whose
  identifier differs stays untranslated), `translate x python`, `translate x
  style`, `__()` and `[v!t]`. The line on screen is said again in the new
  language. `image` takes colours /
  `Solid`, `Composite`, `Transform` (zoom, alpha, align, crop, rotate),
  `im.Scale` and `im.Flip`, `image x:` ATL (frames and steps) and `layeredimage`
  (`always`, groups, `default`, `auto`, `if_*`/`when`, `if` layers; a layer's
  `pos`/`xpos`/`ypos`, offsets, `zoom`/`xzoom`/`yzoom` and `alpha` apply, its
  other properties are logged); `Character(image=)` shows its `side`
  image. Say attributes (`e happy "..."`, `e @ sad "..."`, `-attr`) and `show`
  swap a shown image's attributes as Ren'Py does, and a say takes `with`.
  A say's attributes on a hidden tag pick its side image and the next `show`;
  an ambiguous `show` is logged and skipped. `show x as tag`, `zorder N`
  and `behind tag` set the image's tag and stacking.
  `transform t(x=0.5):` takes arguments (`at t(0.2)`); ATL also sets `rotate`
  (adding to a rotated image's own; `rotate_pad`, `transform_anchor`),
  `xoffset`/`yoffset`/`offset`, `crop` and `xzoom`/`yzoom` (a negative one
  flips the image); `time` waits on the block's clock. `around`, `angle`,
  `radius` and `alignaround` place by polar coordinates, `function` calls a
  Python function with the transform, and `contains` blocks draw as children
  of their own (the parent's position and alpha apply to them, its zoom and
  rotation do not). `matrixcolor` recolours the image through `TintMatrix`,
  `SaturationMatrix`, `BrightnessMatrix`, `ContrastMatrix`, `HueMatrix`,
  `InvertMatrix`, `OpacityMatrix`, `ColorizeMatrix`, `SepiaMatrix` or
  `Matrix([...])`, joined by `*` and interpolated by ATL; it is also read on
  `Transform(...)`, and `im.Grayscale` / `im.Sepia` work. `blur` softens the image (three
  box passes, close to Ren'Py's Gaussian but not the same pixels). Both apply
  to a `Movie` too. `shader` draws the image through parts registered with
  `renpy.register_shader` (GLSL ES 1.00 or 3.00), with `u_...` uniforms set
  and interpolated by ATL; it needs GL (ES 3 or WebGL 2 for a 3.00 part), so the desktop
  program and the browser run it and the other builds draw the image
  unshaded. A sampler uniform takes an image or a displayable, `mesh (x, y)`
  a grid for vertex shaders, and `Model` and a Python `Render`'s
  `add_shader`, `add_uniform` and `add_property` work too. The result is cut
  to the picture's own box. Of the `gl_` properties only
  `gl_texture_wrap`, `gl_texture_scaling` and `gl_color_mask` are applied there.
  A `Render`'s `mesh` takes the rectangles `renpy.gl2.gl2mesh2.Mesh2` makes. The 3D stage works in ATL: `perspective` on a `camera`,
  `zpos`, `zzoom`, `xrotate`/`yrotate`/`zrotate`, `orientation`, `point_to`,
  `matrixanchor` and `matrixtransform` (`OffsetMatrix`, `RotateMatrix`,
  `ScaleMatrix`, eased by `SplineMatrix`). `gl_depth True` on the camera leaves
  out what lies behind something drawn before, pixel by pixel, so images and
  models cut through each other (as in Ren'Py, the clear parts of a nearer
  picture hide too); `gl_cull_face` hides the side turned away.
  `GLTFModel` shows a glTF 2.0 model (`.glb`, or `.gltf` with its files) on that
  stage: `renpy.texture` shows its textures, and the game's own shaders run on
  its meshes with the matrices, material values, textures, normals and tangents
  Ren'Py gives them. Those need GL as above; without it a plain light stands
  in. As in Ren'Py, animations and skins do not play; morph targets, sparse
  accessors and Draco or meshopt compression are not supported. A
  `Transform(...)` object used as an image takes the 3D
  properties and `nearest` too, seen by the layer's camera; as in Ren'Py, one tilted with no
  `perspective` around it shows only where it meets the screen's plane. Inside
  another picture `additive` and `blend` work on what that picture shows there
  and cover where it is clear.
  ATL also takes `xysize`, `maxsize`, `fit`, `corner1`/`corner2`,
  `xtile`/`ytile`, `xpan`/`ypan`, `fps`, `additive`, `blend` ("normal", "add",
  "multiply", "min", "max") and `nearest`.
  Splines (`knot`) and circular motion (`clockwise`, `counterclockwise`,
  `circles`, `anchorangle`/`anchorradius` around `anchoraround`) work. Several
  transforms in one `at` clause wrap each other.
  In a screen, `at` takes any of this on a displayable or the whole screen,
  also as an `at transform:` block, with `on show`/`hide`/`hover`/`idle`; the
  mouse hits a button where it is drawn. A transform with `perspective` is a
  camera for what is inside it: without one a tilted picture shows only the line
  where it crosses the screen, as in Ren'Py, and a model nothing.
  `show layer master at t` and `camera at t` (or an ATL block) move, zoom,
  turn, fade, colour, shade, blur and blend the background and sprites, `show layer screens` the drawn
  screens (pointer hits stay put); they are kept in saves and rollback.
  Other layers take them too.
  The desktop program built with FFmpeg plays video (RPG Maker 2000/2003's
  Play Movie too, over the map with its sound): a `Movie(play=...)`
  image (looping unless `loop=False`, at `size=` or its own size, its sound
  on the SE channel, its alpha from `mask=`, `side_mask=True` or the WebM's own alpha plane) and
  `renpy.movie_cutscene(file, delay, loops)`, full screen with its sound,
  ended by confirm. A file inside an archive is copied under `save/` first;
  its sound follows the volume of its `channel=`'s mixer. The browser page plays WebM, MP4 and Ogg Theora
  through the browser's own `<video>`, with its sound. Every other build,
  and a file that does not decode, shows the Movie's `image` or
  `start_image`, or logs it. A shown
  displayable object (`show
  expression Widget()`) comes back from a save or rollback with its
  attributes.

### RPG Tsukuru Dante98 / Dante98 II (PC-9801)

- A **Dante98** (`PLAYER.DAT`, `MAPCHIP.DAT` and `PALET.DAT`) or **Dante98 II**
  (`DAT_RPG/PLAYER.DAT` and a `DAT_MAP` folder) game folder is recognised and
  played by [OpenDT](https://github.com/MaxSignal/OpenDT)'s engines
  (`3rd/opendt`, MIT), at the PC-98's 640x400 and with its FM music, in a
  window, a terminal (`--sixel` / `--iterm`) or the browser. It reads
  the unpacked game folder, not a disk image, and saves into that folder
- Keys: arrows or numpad move, Z / Enter / Space confirm, X / Esc cancel,
  Shift hurries messages, A fast-forwards. `--test_play` skips Dante98's
  opening and enables Dante98 II's debug menu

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

- Every engine runs as Ruby lowered to C by [nfcxx](https://github.com/take-cheeze/nfcxx)'s `mrbbc` and compiled
  with the rest of the program; there is no bytecode interpreter in any build. See [docs/mrbbc.md](docs/mrbbc.md).

### Build natively without Nix

- The supported build is the Nix flake (`nix develop`), which pins every
  dependency. On a plain Debian/Ubuntu box that has a C++ toolchain but no Nix —
  an agent container, a bare CI image — `scripts/native/build-without-nix.bash`
  gets to the same place:

  ```sh
  scripts/native/build-without-nix.bash            # -> ./build/rpg_maker_clone
  VERIFY=0 scripts/native/build-without-nix.bash   # build only, skip the checks
  ```

  It installs the SDL2 and libuv headers, initialises the `3rd/` submodules
  (empty in a plain clone), checks for Ruby 3.4 and the bundle's prism (the
  engines are lowered by nfcxx's `mrbc_rb`) and copies the two Unicode mapping tables the flake supplies through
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
- CI preserves full build, fetch and successful check output, including compiler warnings and
  generator diagnostics, alongside timing tables. See [CI output](docs/ci.md#full-output).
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
  gflags, ng-log, uni-algo and nfcast-js all cross-compiled and linked), but
  has not been run on real Android hardware or an emulator yet — see the
  app's own README for exactly what that does and doesn't cover.
- There is no in-app project picker yet: `adb push` an RPG Maker project's
  files to the app's external-files directory (the Android equivalent of the
  PSP port's fixed Memory Stick path), matching the PSP port's own
  "one install, one game" scope for its first slice.
- RPG Maker MV/MZ (the WebGL/nfcast-js maker) does not render on Android in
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
  an explicit `flush`, with no `method_missing` fallbacks. See
  [`docs/adr/0027-copyable-error-report.md`](docs/adr/0027-copyable-error-report.md).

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

Repository utilities are grouped by purpose under `scripts/`; see the
[script directory guide](docs/scripts.md) for locations and example commands.
