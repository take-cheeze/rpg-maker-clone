# DynRPG plugins (RPG Maker 2003)

[DynRPG](https://github.com/CherryDT/DynRPG) patches `RPG_RT.exe` to load native x86 DLL plugins. Those DLLs
cannot run in this runtime, so only the plugin-facing protocol is supported: a Comment of the form
`@command p1, p2, ...` calls a Ruby handler registered with `Game::DynRPG.register('command') { |params, interp| }`.

- Parameters follow DynRPG's event-comment rules: numbers (integers; a fraction is dropped), `"strings"` (`""` is a
  quote), tokens, `V12` / `VV12` variable references and `N3` / `NV3` actor names.
- `Game::DynRPG.add_plugin(obj)` adds a plugin object; `on_new_game(state)` and `on_frame(state)` (DynRPG's
  `onNewGame` / `onFrame`) are called if it defines them.
- An `@command` with no handler is logged once and skipped.
- Not supported: the C++ callbacks (`onDrawScreen`, `onEventCommand`, ...) and the `RPG::*` game objects.
