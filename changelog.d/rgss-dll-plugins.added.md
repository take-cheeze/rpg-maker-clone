- **DLL plugins for RPG Maker XP / VX / VX Ace** (`Win32API`): `Win32API.register(dll, function) { |*args| }` answers
  a game's DLL function in Ruby, and on desktop (experimental, opt-in) `RGSS_DLL_HOST` and `RGSS_DLLS` run the real
  DLLs in `tools/rgss-dll-host`, under Wine or in the x86 emulator. See `docs/rgss-dll.md`.
