- CI: the `wasm` job runs its browser smokes three chains at once (about 5 minutes in place of 14;
  `scripts/wasm/browser_smoke.mjs` takes a free port and a profile directory of its own), and builds the Asyncify
  fallback and runs its smokes only outside pull requests (a push to `master`, a `/preview`, the merge queue, a manual
  dispatch). `flake` runs on a pull request only when the flake, the CMake files, a submodule pin, the bundle or the
  build's scripts changed.
