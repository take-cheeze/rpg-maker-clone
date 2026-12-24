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
- Not supported: the C++ callbacks (`onDrawScreen`, `onEventCommand`, ...) and the `RPG::*` game objects.

## Running a DLL plugin (experimental, Linux and macOS)

[`tools/dynrpg-host`](../tools/dynrpg-host/README.md) runs the DLL under Wine, or
[`tools/dynrpg-emu`](../tools/dynrpg-emu/README.md) in an x86 emulator, and the engine talks to it. Nothing runs
unless you set both variables yourself (for the emulator, `DYNRPG_HOST=/path/to/dynrpg-emu`):

```bash
DYNRPG_HOST="wine /path/to/dynrpg-host.exe" DYNRPG_PLUGINS=/path/a.dll:/path/b.dll <the game command>
```

`DYNRPG_DIR` is the host's working directory, where plugins look for `DynRPG.ini`. Exchanged are variables, switches,
new game, save, load, `@commands`, `onFrame`, what a plugin draws on the screen in it, and the heroes: name, conditions, level, experience,
HP, MP, stats and equipment. Text is CP932 (Japanese). What a plugin changes of these takes effect, except a hero's
name and the two weapons, equipment lock, AI and guard flags. Plugin data is saved as `SaveNN.dyn` in `DYNRPG_DIR`. A DLL is native code with your
permissions, so only name ones you trust.

## In the browser

The web page runs the DLLs of a game's `DynPlugins` folder by itself, in the emulator (`dll-host.js`, 1.2 MB, fetched
only for such a game). They see the game's files and nothing else, and their `SaveNN.dyn` data is kept with the saves. One
that does not load is named in the page's log and left out. A page built without `3rd/tiny386` runs none.
