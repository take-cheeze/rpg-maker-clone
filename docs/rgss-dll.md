# DLL plugins (RPG Maker XP, VX and VX Ace)

A game calls its Windows DLLs through `Win32API.new(dll, function, import, export).call(...)`. The runtime cannot
load those itself, so by default every call logs once and returns 0. A function is answered either by Ruby or
by the DLL in a separate host (below).

`Win32API.register('Input.dll', 'GetState') { |key| ... }` makes the block the function: it gets the call's
arguments and returns its result. The DLL name is matched without its directory, case and `.dll`. This works on
every platform.

Some Windows functions and DLLs that many games ship are built in (`mruby-rpgxp/mrblib/user32.rb`, `trgssx.rb`,
`tktk_bitmap.rb`, `gdi32_region.rb`, `gdi32.rb`, `win32_system.rb`, `win32_user.rb`,
`rs_input.rb`). A registered block replaces them, as does a host that has the function.

- Keyboard and mouse: `GetAsyncKeyState`, `GetKeyState`, `GetKeyboardState`, `GetCursorPos`, `ScreenToClient`,
  `ClientToScreen`, `ShowCursor`. Keys are those of a US keyboard. Without a keyboard, an RGSS button stands for its
  key (C for Enter, B for Escape). The pointer is in game pixels: the window's top left is the screen's.
- Windows: `FindWindow`, `FindWindowEx`, `GetActiveWindow`, `GetForegroundWindow` and `GetFocus` give one made-up
  window, always in front; `GetClientRect` and `GetWindowRect` give the game's size.
- The window: `SetWindowPos` and `MoveWindow` size it (its place is always the middle of the screen), and Alt+Enter sent
  with `keybd_event` turns full screen on and off, both in the SDL desktop program only. `GetWindowText`,
  `GetWindowTextLength` and `SetWindowText` are its title. It has no frame: of `GetSystemMetrics` only the screen's size
  is not 0. `SystemParametersInfo` knows the work area, which is the whole screen.
- Typed text: `ToUnicode`, `ToAscii`, `MapVirtualKey` and `GetKeyboardLayout`, for a US keyboard.
- INI files: `GetPrivateProfileString`, `GetPrivateProfileInt`, `WritePrivateProfileString`, in the file's own bytes,
  and whole sections with `GetPrivateProfileSectionNames`, `GetPrivateProfileSection` and `WritePrivateProfileSection`.
- File searches: `FindFirstFile`, `FindNextFile`, `FindClose`, with the error of the last one from `GetLastError`.
- `MultiByteToWideChar` and `WideCharToMultiByte` for Shift_JIS and UTF-8, `GetTickCount` and `timeGetTime`.
- `TRGSSX.dll` (KGC's bitmap extension): all of its functions except the wide-character ones (`...W`). Text uses the
  bitmap's own font, without the colour gradation. Blending, raster operations, polygons and slanted copies give the
  DLL's pixels, as recorded under Wine; thick lines, polygons drawn with a smoothing mode and curved clipping regions
  are close but not the same at the edges. A copy that reaches past the source stops there, where the DLL reads other
  memory.
- `gdi32.dll`'s regions for `ClipBlt`: `CreateRectRgn`, `CreateRoundRectRgn`, `CreateEllipticRgn`, `CreatePolygonRgn`,
  `CombineRgn`, `DeleteObject`.
- A `Bitmap`'s memory: a script that starts at `object_id * 2` or `__id__ * 2` and follows the pointers to the pixels
  with `RtlMoveMemory` can read and write them. The last 16 bitmaps it asked keep their address.
- Drawing with `gdi32.dll`: `GetDC` of the window gives the game's picture; `CreateCompatibleDC`,
  `CreateCompatibleBitmap`, `SelectObject`, `BitBlt`, `StretchBlt`, `GetDIBits`, `SetDIBits` and `StretchDIBits` work on
  bitmaps of 24 and 32 bits. Mirrored copies are not done. What a script draws on the window itself is left out: the next
  frame would cover it. GDI leaves the fourth byte of a pixel undefined; here it is 255.
- Image files: what scripts call of `gdiplus.dll` to save a bitmap or the screen as PNG, JPEG or BMP (not GIF or TIFF),
  `Screenshot` of `screenshot.dll`, `TakeScreenshot` of `rubyscreen.dll`, and `CaptureA` of `TCap.dll` (BMP). The PSP
  and Maix builds write BMP only.
- `InvertColor` and `BlendBlt` of `tktk_bitmap.dll`, which light dark maps.
- `MessageBox` shows a box in the SDL desktop program and gives the player's answer. Elsewhere the text goes to the log,
  and the answer is OK for a box with only that button, else 0: Windows' own for a box it could not show.
- The user's language: `GetUserDefaultLangID`, `GetUserDefaultLCID`, `GetUserDefaultUILanguage`,
  `GetUserDefaultLocaleName` and the system's ones, from `LC_ALL`, `LC_MESSAGES` or `LANG`; English without them.
- The registry, read only: `RegOpenKeyEx`, `RegQueryValueEx` and `RegCloseKey` know where the RTP is, the language, and
  that music and sounds are on. Every other key is missing. The computer's own registry is never looked at.
- `RS-InputCore.dll` (biud436's RS_Input): wheel, mouse, keys and typed text, which arrives in `$input_char`. The DLL
  listens to the messages of the game's window, so a host could not run it. An input method's unfinished letters are not
  shown.

The answers for keys, INI sections, file searches, GDI and missing registry keys are compared with Wine's
(`tools/rgss-dll-host/win32_reference.c`, `scripts/rpgxp/win32_check.rb`).

Of what 3,800 released scripts call, these still log once and return 0, because the game runs without them or there is
nothing here to act on: consoles (`AllocConsole`, `SetConsoleTitle`), window styles and new windows (`SetWindowLong`,
`ShowWindow`, `CreateWindowEx`), hot keys, `SendMessage`, video by `mciSendString`, downloads, processes, the clipboard
(only used to hand events to the RPG Maker editor), fonts (`AddFontResource`; the engine finds a game's `Fonts` folder
by itself) and OpenGL (`kgl2.klib`).

## Ruby's libraries

VX Ace scripts can use these without a `require`, as in the original player; so can XP and VX scripts here.

- `Zlib`: `Deflate`, `Inflate`, `crc32` and `adler32`, for scripts that write PNG files (`zlib.rb`). Compressed bytes
  are not those of the real zlib, but any zlib reads them. A stream gives everything at its end. The gzip classes are
  missing. The PSP and Maix builds store data without compressing it.
- `DL`: `CPtr`, `CFunc`, `dlopen` and `malloc`, on the functions above (`dl.rb`). A pointer leads to strings and
  bitmaps that a script asked the address of, and to nothing else. `DL::Importer` and `Fiddle` are missing.
- `String#encode` to and from UTF-16 and Shift_JIS, and `Encoding::Converter` for whole texts (`encoding.rb`). A string
  does not know that it is in one of these; the last 16 made are remembered, others need the encoding named.

## Running a DLL (experimental, Linux and macOS)

[`tools/rgss-dll-host`](../tools/rgss-dll-host/README.md) runs the DLLs under Wine, or in an x86 emulator, and the
engine sends it each call. Nothing runs unless you set both variables yourself (for the emulator,
`RGSS_DLL_HOST=/path/to/rgss-dll-emu`):

```bash
RGSS_DLL_HOST="wine /path/to/rgss-dll-host.exe" RGSS_DLLS=/path/a.dll:/path/b.dll <the game command>
```

`RGSS_DLL_DIR` is the host's working directory, where a DLL looks for its files. Only the DLLs named are called;
`user32`, `kernel32` and the rest stay as above. A DLL is native code with your permissions, so only name ones you trust.

- Integers and strings are passed. A string is a buffer the function may fill, as bytes, with no conversion.
- A DLL that draws on a bitmap is handed `bitmap.object_id` and reads RGSS's own memory behind it
  (`tktk_bitmap.dll`, `TRGSSX.dll`). The host gives it the pixels laid out as RGSS1 keeps them, and what it drew
  comes back when the call returns. Every such call copies the whole bitmap both ways. `TRGSSX.dll` needs GDI+, so
  the Wine host and a display.
- Text such a DLL draws comes from Wine's fonts. A game that asks for a font without its script's characters (Arial
  for Japanese text) shows boxes unless the prefix links one that has them:
  `wine reg add 'HKLM\Software\Microsoft\Windows NT\CurrentVersion\FontLink\SystemLink' /v Arial /t REG_MULTI_SZ /d 'file.ttc,Font Name'`.
- The regions a script makes with `gdi32` for `ClipBlt` are the engine's own and mean nothing to a hosted `TRGSSX.dll`.
- `[buffer].pack('p')` is an address where the DLL finds the string: what either side writes there reaches the other at
  the next call. `unpack('p')` reads the text at any address, also one the DLL returned. The latest 256 strings keep
  their address. `unpack` takes a `p` only by itself, not among other directives.
- A callback is an address too: `GetProcAddress` of a hosted DLL, or machine code in a string for `CallWindowProc`.
  Ruby 1.8 and 1.9 have no way to give a block an address, so a DLL cannot call one.
- With a host, `RtlMoveMemory`, `RtlZeroMemory`, `RtlFillMemory`, `LoadLibrary`, `GetModuleHandle`, `GetProcAddress`,
  `FreeLibrary` and `CallWindowProc` act on its memory. Under Wine, `LoadLibrary` loads any DLL a script names. In the
  emulator, `GetProcAddress` finds only the hosted DLLs' functions. Without a host, `RtlMoveMemory` copies between
  strings and addresses from `pack`.
- The DLL is in another process: it has no game window, and `RGSS10xE.dll`'s exports are not there.
- A call that takes over 30 seconds stops the host; calls then return 0.

### In the browser

The web page runs the `.dll` and `.so` files a game ships by itself, in the emulator (`dll-host.js`, 1.7 MB, fetched
only for such a game). Each loads when the game first calls it, sees the game's files and nothing else, and has the
emulator's limits. `TRGSSX.dll`, `TCap.dll`, `tktk_bitmap.dll`,
`rubyscreen.dll` and `screenshot.dll` stay the engine's own versions, and `RGSS*.dll` is
never loaded. A page built without `3rd/tiny386` runs none.

## Ruby extensions (emulator only)

Some games load DLLs that use Ruby's C API. `rgss-dll-emu` runs them, with the files named in `RGSS_DLLS`, for
Ruby 1.9 (VX Ace's RGSS3) and for Ruby 1.8 (XP's RGSS1, VX's RGSS2). One host runs extensions of one Ruby only.

- `load_so "path/name.so", "Init_name"` runs an extension's Init function. [LoadSo](https://github.com/wanabe/LoadSo)
  works as shipped: the game's `load_so.rb` calls `Init_LoadSo` in `msvcrt-ruby191.dll`, then `require_so "name"`.
  Name the `.so` files; Ruby's own DLL (`msvcrt-ruby191.dll`, `msvcrt-ruby18.dll`) is not loaded, the emulator takes
  its place. No loader script is known for XP: there a script calls `load_so` itself.
- DLLs that get `object_id * 2` for objects and call Ruby at fixed offsets inside the RGSS DLL, such as
  [RGSS-Ext](https://github.com/ken1882/RGSS-Ext). The script's `GetModuleHandle("RGSS301")` gets an address
  where the emulator answers; `ObjectSpace._id2ref` reads results back. The offsets are known for one build of
  `RGSS301.dll` (19 of them). For any other DLL, XP's included, give them yourself:
  `RGSS_DLL_OFFSETS=341F0=rb_obj_ivar_get,89CC0=rb_ary_entry,...` (hex offset, then the function there).

The extension's classes, methods, allocators, constants, calls, blocks and exceptions work, over about 240 functions
of the API (`tools/rgss-dll-host/ruby_api.hpp`); one it lacks ends the call that needs it, and is named in the log.

- Strings, arrays and floats are copied to the extension. What a method changes in a String or Array argument comes
  back when it returns; one it keeps and changes later does not.
- Objects the extension has seen, and its own data, are never freed.
- An extension that needs Windows itself (Direct3D, a window, as DXRuby and ExtRgss do) does not run.
