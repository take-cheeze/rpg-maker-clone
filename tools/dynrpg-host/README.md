# dynrpg-host

An experiment, separate from the engine: loads a [DynRPG](https://github.com/CherryDT/DynRPG) plugin DLL without
`RPG_RT.exe`, runs `onStartup` and `onInitFinished`, and reports each access to RPG_RT.

```bash
tools/dynrpg-host/test.bash build/dynrpg-host
```

```bash
cd build/dynrpg-host && env -i HOME="$HOME" PATH="$PATH" wine ./dynrpg-host.exe /path/to/plugin.dll
```

Exit status: 0 ran cleanly, 1 could not load, 2 the plugin refused to start, 3 a callback faulted.

Limits:

- RPG_RT's objects are zeroed memory, and calls into it return 0. A callback that depends on either faults and is
  abandoned; this includes anything that builds a Delphi string, such as playing a sound.
- A fault during the DLL's own load (static initialisation) still ends the process.
- No other callbacks run, and nothing is connected to the engine.
- Loading a plugin runs its native code with your permissions. Only load DLLs you trust.
