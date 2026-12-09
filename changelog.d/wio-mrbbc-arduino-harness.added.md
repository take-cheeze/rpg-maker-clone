- **Wio mrbbc Arduino binding** now lives in `app/wio/mrbbc/` (moved from nfcxx's
  `tests/mrbbc/wio/`): `build.sh` lowers a Ruby program for the Wio Terminal, with the
  Arduino API and `Serial` under `--arduino`, and `arduino_test.sh` runs it on
  `qemu-system-arm` in `mrbbc.yml`'s new `wio-arduino` job. See `docs/mrbbc.md`.
