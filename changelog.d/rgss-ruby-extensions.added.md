- **Ruby extension DLLs for RPG Maker VX Ace** (experimental, desktop, opt-in): `tools/rgss-dll-host`'s emulator
  provides Ruby's C API, so extensions loaded with LoadSo's `require_so` and DLLs that call into `RGSS301.dll` by
  address (RGSS-Ext) run. See `docs/rgss-dll.md`.
