# rgss-dll-host

Calls functions of Windows DLLs for the engine's `Win32API` ([docs/rgss-dll.md](../../docs/rgss-dll.md)): RPG Maker
XP, VX and VX Ace games' own DLLs, which the engine cannot load, and the plugins of NScripter ([docs/nscr-dll.md](../../docs/nscr-dll.md)). `--serve <a.dll>...` keeps the DLLs loaded and
answers on stdin/stdout (the protocol is described in `protocol.hpp`). There are two builds:

- `rgss-dll-host.exe` (`host.cpp`), a 32-bit Windows program for Wine. Needs g++-mingw-w64-i686:
  `i686-w64-mingw32-g++ -std=c++17 -O1 -static -o rgss-dll-host.exe tools/rgss-dll-host/host.cpp -lgdi32`
- `rgss-dll-emu` (`emu.cpp`), a native program that runs the DLLs on [dynrpg-emu](../dynrpg-emu/README.md)'s x86
  emulator, with its limits (the imports of `runtime.cpp`, files under the working directory only, incomplete
  floating point). DLLs given to the build are translated ahead of time:
  `EMU_MAIN=tools/rgss-dll-host/emu.cpp EMU_NAME=rgss-dll-emu tools/dynrpg-emu/build.bash build/rgss-dll-emu [a.dll...]`

`rgss-dll-emu` also runs Ruby extensions, standing in for Ruby 1.9's DLL (`ruby_api.hpp`): the engine is the
interpreter, and the extension sees mirrors of its objects laid out as MRI lays them out.

```bash
tools/rgss-dll-host/test.bash build/rgss-dll-host                        # the emulator; needs ruby
RGSS_DLL_TEST_WINE=1 tools/rgss-dll-host/test.bash build/rgss-dll-host   # and Wine
```

A function is called with its arguments pushed right to left and may be stdcall or cdecl. A call that faults is
abandoned and reported; under Wine the DLL may be left in a broken state. Loading a DLL runs its native code:
with your permissions under Wine, inside the emulator otherwise. Only load DLLs you trust.
