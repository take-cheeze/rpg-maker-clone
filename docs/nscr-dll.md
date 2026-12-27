# Plugin DLLs (NScripter)

The engine cannot load a game's Windows DLLs itself. PNG, OGG and NBZ need none: `nspng.dll`, `nsogg2.dll` and
`nbzplgin.dll` are never called. For the others there are two ways.

## `dll.txt`

A `dll.txt` (Shift_JIS) in the game folder says what `getret` answers after `exec_dll`, in ONScripter's format. It works
everywhere and goes before the DLL itself:

```
[name.dll]
ret = 1
str = "text"
```

## Running the DLL (experimental, Linux and macOS)

[`tools/rgss-dll-host`](../tools/rgss-dll-host/README.md), the host of RPG Maker's DLLs, runs them under Wine or in an
x86 emulator. Nothing runs unless you name the host and the DLLs yourself:

```bash
RGSS_DLL_HOST="wine /path/to/rgss-dll-host.exe" RGSS_DLLS=/path/a.dll:/path/b.dll RGSS_DLL_DIR=/path/to/game <the game command>
```

A DLL is native code with your permissions under Wine, so only name ones you trust.
If Wine stops at once, start it with a clean environment:
`RGSS_DLL_HOST="env -i HOME=$HOME PATH=$PATH WINEDEBUG=-all wine /path/to/rgss-dll-host.exe"`.

| Script | The DLL's functions | Wine | Emulator |
|---|---|---|---|
| `exec_dll` / `getret` | `NScrPlugInMain` | yes | yes |
| `setlayer`, `lsp n,"*layer"`, `layermessage` | `Initialize`, `Timer`, `Draw`, `Message` | yes | yes |
| `NSDDLL` / `NSDCall` of Lua | the one it names; the sample `deffont.dll` needs no host | untested | untested |
| `effect n,99,ms,"name.dll/args"` | `Effect` | yes | no (needs GDI): cross-fades |

- The DLL is in another process: it gets no game window, and cannot reach NScripter's own.
- A layer's `Finalize` is not called.
- An effect that runs 10 seconds over its time is stopped.
- `nslua.dll` is never called: the engine runs `system.lua` itself.
- The web page runs a game's own DLLs in the emulator by itself, as for [RPG Maker](rgss-dll.md#in-the-browser).
