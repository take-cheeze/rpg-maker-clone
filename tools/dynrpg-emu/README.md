# dynrpg-emu

[`dynrpg-host --serve`](../dynrpg-host/README.md) without Wine: a native program that runs
[DynRPG](https://github.com/CherryDT/DynRPG) plugin DLLs on the [tiny386](https://github.com/hchunhui/tiny386)
x86 interpreter (BSD-3-Clause, `3rd/tiny386`) and speaks the same protocol, so the engine uses it unchanged ([docs/dynrpg.md](../../docs/dynrpg.md)).
It needs gcc and g++; the test also needs the i686 MinGW compiler for its plugin.

```bash
tools/dynrpg-emu/test.bash build/dynrpg-emu
```

A plugin's code can be translated to C ahead of time and built in, which needs ruby and objdump. What is not
translated, floating point included, still runs on the interpreter, as do DLLs the build was not given:

```bash
tools/dynrpg-emu/build.bash build/dynrpg-emu path/to/plugin.dll
```

`DYNRPG_AOT_STATS=1` prints how much ran translated; `DYNRPG_AOT_CHECK=1` runs every translated block on the
interpreter too and stops where they differ.

It also builds as WebAssembly (needs Emscripten), without translated code, checked under Node only; the engine cannot call it in a browser yet:

```bash
tools/dynrpg-emu/wasm.bash build/dynrpg-emu
```

The plugin's code runs only inside the emulator. It reaches the host through the imports in `runtime.cpp`: files
under the working directory, no processes, no network. A callback running over 10 seconds is abandoned. This
narrows what a DLL can do but is not an audited sandbox; still load only DLLs you trust.

Limits, beyond those of `dynrpg-host`:

- Only the `--serve` mode.
- Of a plugin's patches to RPG_RT's code, reads and writes of the bytes already there go unreported.
- The interpreter's floating point is incomplete (double precision, no exceptions), and it was not written for
  hostile code: an instruction it cannot handle may end the whole host.
- An import that `runtime.cpp` lacks abandons the callback that calls it, and is named in the output. A plugin
  needing another DLL (such as `libcurl.dll`) does not load.
- No window or keyboard: keys read as up.
- Text conversion passes bytes through, which is exact for ASCII only.
