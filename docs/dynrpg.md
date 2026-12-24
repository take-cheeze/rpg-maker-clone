# DynRPG plugins (RPG Maker 2003)

[DynRPG](https://github.com/CherryDT/DynRPG) patches `RPG_RT.exe` to load native x86 DLL plugins. The runtime
cannot load those itself. A plugin is either ported to Ruby or run in a separate host (below). For a
ported plugin, a Comment of the form
`@command p1, p2, ...` calls a Ruby handler registered with `Game::DynRPG.register('command') { |params, interp| }`.

- Parameters follow DynRPG's event-comment rules: numbers (integers; a fraction is dropped), `"strings"` (`""` is a
  quote), tokens, `V12` / `VV12` variable references and `N3` / `NV3` actor names.
- `Game::DynRPG.on_new_game { |state| }` and `on_frame { |state| }` register blocks for DynRPG's `onNewGame` and
  `onFrame`.
- An `@command` that nothing claims is logged once and skipped.
- The C++ callbacks and the `RPG::*` game objects are for DLL plugins only (next section).

## Running a DLL plugin (experimental, Linux and macOS)

[`tools/dynrpg-host`](../tools/dynrpg-host/README.md) runs the DLL under Wine, or
[`tools/dynrpg-emu`](../tools/dynrpg-emu/README.md) in an x86 emulator, and the engine talks to it. Nothing runs
unless you set both variables yourself (for the emulator, `DYNRPG_HOST=/path/to/dynrpg-emu`):

```bash
DYNRPG_HOST="wine /path/to/dynrpg-host.exe" DYNRPG_PLUGINS=/path/a.dll:/path/b.dll <the game command>
```

`DYNRPG_DIR` is the host's working directory, where plugins look for `DynRPG.ini`. Text is CP932 (Japanese). A DLL
is native code with your permissions, so only name ones you trust.

What a plugin gets, and what it may change:

| Callback | Notes |
| --- | --- |
| `onStartup`, `onInitFinished`, `onInitTitleScreen`, `onExit` | The host starts with the title screen. |
| `onNewGame`, `onSaveGame`, `onLoadGame` | Plugin data is saved as `SaveNN.dyn` in `DYNRPG_DIR`. |
| `onFrame`, `onDrawScreen` | It can draw images, and text in RPG_RT's font with the System graphic's colours. |
| `onComment` | `@commands`. |
| `onEventCommand` | Before each command: a plugin can skip it, change its numbers or text, or go on with another line. |
| `onSetVariable`, `onSetSwitch` | After each command that changed one; a refused change is taken back. |
| `onDoBattlerAction`, `onBattlerActionDone` | A plugin can change a turn's action and target, but not which item is used. |

- **Shared:** variables, switches, the heroes (name, conditions, level, experience, HP, MP, stats, equipment), the
  monsters of a fight (HP, MP, conditions, place, stats) and the keyboard. Changes to these take effect, except to a
  hero's name and to the two weapons, equipment lock, AI and guard flags, and to a monster's place and stats.
- **Not called:** the other callbacks, among them `onDrawEvent`, `onDrawBattler` and `onCheckEquippable`.
- **Without effect:** what a plugin writes to the battle settings, the battle speed or the active-time mode.

## In the browser

The web page runs the DLLs of a game's `DynPlugins` folder by itself, in the emulator (`dll-host.js`, 1.2 MB, fetched
only for such a game). They see the game's files and nothing else, and their `SaveNN.dyn` data is kept with the saves. One
that does not load is named in the page's log and left out. A page built without `3rd/tiny386` runs none.
