# dynrpg-host

An experiment, separate from the engine: loads a [DynRPG](https://github.com/CherryDT/DynRPG) plugin DLL without
`RPG_RT.exe`, runs `onStartup` and `onInitFinished`, and reports each access to RPG_RT. Further arguments run in
order, after which the non-zero variables and switches are printed:

- `--set ID=VALUE` sets a variable.
- `--actor ID=NAME` adds a database hero and its actor; the first four join the party.
- `--sound SLOT=FILE` names a database system sound (`cursor`, `decision`, `cancel`, `buzzer`, ...). Sounds the plugin
  plays are printed.
- `--new-game` calls `onNewGame`.
- `--comment '@name p1, p2'` calls `onComment` with the parsed comment.

Variables, switches and Delphi strings work. A plugin's patches to RPG_RT's code are reported and otherwise have no
effect.

```bash
tools/dynrpg-host/test.bash build/dynrpg-host
```

```bash
cd build/dynrpg-host && env -i HOME="$HOME" PATH="$PATH" wine ./dynrpg-host.exe /path/to/plugin.dll
```

Exit status: 0 ran cleanly, 1 could not load, 2 the plugin refused to start, 3 a callback faulted.

`--serve <plugin.dll>...` instead keeps several plugins loaded and answers the engine on stdin/stdout
([docs/dynrpg.md](../../docs/dynrpg.md); the protocol is described in `serve.hpp`).

Limits:

- Actors have only an ID and a name. RPG_RT's other objects (items, monsters, map, screen, ...) are zeroed memory,
  and its other functions return 0. A callback that depends on them faults and is abandoned.
- A fault during the DLL's own load (static initialisation) still ends the process.
- No frame, drawing, battle, save or load callbacks run, and only `--serve` is connected to the engine.
- Loading a plugin runs its native code with your permissions. Only load DLLs you trust.
