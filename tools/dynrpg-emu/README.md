# dynrpg-emu

[`dynrpg-host --serve`](../dynrpg-host/README.md) without Wine: a native program that runs
[DynRPG](https://github.com/CherryDT/DynRPG) plugin DLLs on the [tiny386](https://github.com/hchunhui/tiny386)
x86 interpreter (BSD-3-Clause, `3rd/tiny386`) and speaks the same protocol, so the engine uses it unchanged ([docs/dynrpg.md](../../docs/dynrpg.md)).
It needs gcc and g++; the test also needs the i686 MinGW compiler for its plugin.

```bash
tools/dynrpg-emu/test.bash build/dynrpg-emu
```

A plugin's code can be translated to C ahead of time and built in, which needs ruby and objdump. It covers the common
integer instructions, most of x87 and string instructions; the rest (MMX, SSE) still runs on the interpreter, as do
DLLs the build was not given:

```bash
tools/dynrpg-emu/build.bash build/dynrpg-emu path/to/plugin.dll
```

`DYNRPG_AOT_STATS=1` prints how much ran translated; `DYNRPG_AOT_CHECK=1` runs every translated block on the
interpreter too and stops where they differ.

Loops over pixels and x87 arithmetic ran 30 to 100 times as fast translated as interpreted in WebAssembly (Node, a DLL
made for measuring). Blocks that jump to each other become one C function (`Region` in `translate.rb`), so a loop
keeps the CPU's registers in local variables. The time a plugin spends in imports, or the engine in moving its
picture, stays.

Translated code is used only for the very file it was made from. Its pages are write-protected in the machine: a DLL
that changes its own code goes on interpreted there. It is large, about 1 MB of WebAssembly (280 KB compressed) for the
60 KB `TCap.dll`, as every memory access is checked and can hand over to the interpreter.

For the browser page, `page.bash` (needs Emscripten) builds it and `rgss-dll-emu` as one WebAssembly module, `dll-host.js`.
It too takes DLLs to translate; the page's build gives it none and runs it when `3rd/tiny386` is there. To check that it answers like the native
hosts, after both hosts' `test.bash`:

```bash
tools/dynrpg-emu/page.bash build/page
tools/dynrpg-emu/page_test.bash build/page/dll-host.js build/dynrpg-emu build/rgss-dll-emu
```

The module needs the engine's next request in the middle of its own code, and the engine needs the reply at once.
Asyncify saves the module's stack when it waits and goes on from there when the request comes (`page.cpp`).

The plugin's code runs only inside the emulator. It reaches the host through the imports in `runtime.cpp`, `runtime_more.cpp` and
`runtime_win32.cpp` (what DLLs made with Visual C++ need to start, memory, files by handle): files under the working
directory, no processes, no network. A callback running over 10 seconds is abandoned. This
narrows what a DLL can do but is not an audited sandbox; still load only DLLs you trust.

Of 41 plugin DLLs released on GitHub, 40 load and 37 run through a new game, frames, a save and a load without a fault.
That does not say each does its job: see the limits below. `runtime_fixture.c` compares the C runtime with Wine's.

Limits, beyond those of `dynrpg-host`:

- Only the `--serve` mode.
- Of a plugin's patches to RPG_RT's code, reads and writes of the bytes already there go unreported.
- The interpreter's floating point is incomplete (double precision, no exceptions), and it was not written for
  hostile code: an instruction it cannot handle may end the whole host.
- An import the emulator lacks abandons the callback that calls it, and is named in the output. A plugin that needs
  another DLL's code does not get it; `libcurl.dll` answers as if there were no connection.
- No window or keyboard: keys read as up.
- Text conversion is exact for UTF-8; for other code pages it passes bytes through, which is exact for ASCII only.
