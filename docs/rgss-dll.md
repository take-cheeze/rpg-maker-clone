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
- A pointer packed inside a string (`[buffer].pack('p')`), a callback, and the address of a Ruby object
  (`object_id`, as DLLs that draw into a `Bitmap` use) do not reach the DLL.
- The DLL is in another process: it has no game window, and `RGSS10xE.dll`'s functions are not there.
- A call that takes over 30 seconds stops the host; calls then return 0.
