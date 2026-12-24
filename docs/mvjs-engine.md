# The JavaScript engine of the MV / MZ host

`mruby-mvjs` runs RPG Maker MV / MZ (and TyranoScript) games' JavaScript on nfcxx's **nfcast-js**
(`3rd/nfcxx/lib/ast/js`).

- The host sources are written to QuickJS's C API; `mruby-mvjs/src/nfcast/quickjs.h` gives nfcast-js the part of it
  they use.
- nfcast-js's sources (or those in `-DRPGMAKER_NFCAST_JS_DIR=...`) are compiled into the mrbbc archive, so there is no
  library to link.
- `\p{...}` in regular expressions needs nfcxx's `3rd/naraku` submodule, which `scripts/checkout-submodules.bash` fetches.

The `nfcast_quickjs` ctest checks the API layer by itself.
