# dynrpg-emu

[`dynrpg-host --serve`](../dynrpg-host/README.md) without Wine: a native program that runs
[DynRPG](https://github.com/CherryDT/DynRPG) plugin DLLs in the [Unicorn](https://www.unicorn-engine.org/) x86
emulator and speaks the same protocol, so the engine uses it unchanged ([docs/dynrpg.md](../../docs/dynrpg.md)).
It needs g++ and libunicorn; the test also needs the i686 MinGW compiler for its plugin.

```bash
tools/dynrpg-emu/test.bash build/dynrpg-emu
```

The plugin's code runs only inside the emulator. It reaches the host through the imports in `runtime.cpp`: files
under the working directory, no processes, no network. A callback running over 10 seconds is abandoned. This
narrows what a DLL can do but is not an audited sandbox; still load only DLLs you trust.

Limits, beyond those of `dynrpg-host`:

- Only the `--serve` mode.
- An import that `runtime.cpp` lacks abandons the callback that calls it, and is named in the output. A plugin
  needing another DLL (such as `libcurl.dll`) does not load.
- No window or keyboard: keys read as up.
- Text conversion passes bytes through, which is exact for ASCII only.
