- **Ruby extension DLLs for RPG Maker XP / VX / VX Ace** (experimental, desktop, opt-in): `tools/rgss-dll-host`'s
  emulator provides Ruby's C API, with Ruby 1.8's object layout for RGSS1 and RGSS2 and 1.9's for RGSS3. `load_so`
  runs an extension (LoadSo's `require_so` works as shipped), and DLLs that call into the RGSS DLL by address
  (RGSS-Ext) run, with `RGSS_DLL_OFFSETS` for builds whose offsets are not built in. See `docs/rgss-dll.md`.
