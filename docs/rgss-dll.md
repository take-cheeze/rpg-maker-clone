# DLL plugins (RPG Maker XP, VX and VX Ace)

A game calls its Windows DLLs through `Win32API.new(dll, function, import, export).call(...)`. The runtime cannot
load those itself, so by default every call logs once and returns 0. A function is answered either by Ruby or, on
desktop, by the DLL in a separate host (below).

`Win32API.register('Input.dll', 'GetState') { |key| ... }` makes the block the function: it gets the call's
arguments and returns its result. The DLL name is matched without its directory, case and `.dll`. This works on
every platform.

## Running a DLL (experimental, Linux and macOS)

[`tools/rgss-dll-host`](../tools/rgss-dll-host/README.md) runs the DLLs under Wine, or in an x86 emulator, and the
engine sends it each call. Nothing runs unless you set both variables yourself (for the emulator,
`RGSS_DLL_HOST=/path/to/rgss-dll-emu`):

```bash
RGSS_DLL_HOST="wine /path/to/rgss-dll-host.exe" RGSS_DLLS=/path/a.dll:/path/b.dll <the game command>
```

`RGSS_DLL_DIR` is the host's working directory, where a DLL looks for its files. Only the DLLs named are called;
`user32`, `kernel32` and the rest stay stubs. A DLL is native code with your permissions, so only name ones you trust.

- Integers and strings are passed. A string is a buffer the function may fill, as bytes, with no conversion.
- A pointer packed inside a string (`[buffer].pack('p')`) and a callback do not reach the DLL.
- The DLL is in another process: it has no game window, and `RGSS10xE.dll`'s exports are not there.
- A call that takes over 30 seconds stops the host; calls then return 0.

## Ruby extensions (emulator only)

Some VX Ace games load DLLs that use Ruby's C API. Two ways of doing that work in `rgss-dll-emu`, with the files
named in `RGSS_DLLS`:

- [LoadSo](https://github.com/wanabe/LoadSo): the game's `load_so.rb` calls `Init_LoadSo` in `msvcrt-ruby191.dll`
  and then `require_so "name"`. Name the `.so` files; `msvcrt-ruby191.dll` itself is not loaded, the emulator takes
  its place.
- DLLs that get `object_id * 2` for objects and call Ruby at fixed offsets inside `RGSS301.dll`, such as
  [RGSS-Ext](https://github.com/ken1882/RGSS-Ext). The script's `GetModuleHandle("RGSS301")` gets an address
  where the emulator answers; `ObjectSpace._id2ref` reads results back.

The extension's classes, methods, allocators, constants, calls, blocks and exceptions work, over about 230 functions
of the API (`tools/rgss-dll-host/ruby_api.hpp`); one it lacks ends the call that needs it, and is named in the log.

- Strings, arrays and floats are copied to the extension. What a method changes in a String or Array argument comes
  back when it returns; one it keeps and changes later does not.
- Objects the extension has seen, and its own data, are never freed.
- Inside `RGSS301.dll`, only the 19 offsets those projects use are known, of one build of it.
- An extension that needs Windows itself (Direct3D, a window, as DXRuby and ExtRgss do) does not run.
