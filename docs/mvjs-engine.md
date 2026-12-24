# The JavaScript engine of the MV / MZ host

`mruby-mvjs` runs RPG Maker MV / MZ (and TyranoScript) games' JavaScript on nfcxx's **nfcast-js**
(`3rd/nfcxx/lib/ast/js`). It can be built on **quickjs-ng** (`3rd/quickjs`) instead:

```sh
cmake -S . -B build -GNinja -DRPGMAKER_MVJS_ENGINE=quickjs
```

- The host sources are the same for both engines: `mruby-mvjs/src/nfcast/quickjs.h` gives nfcast-js the part of
  QuickJS's API they use, and the build puts it on the include path in place of `3rd/quickjs`.
- nfcast-js's sources (or those in `-DRPGMAKER_NFCAST_JS_DIR=...`) are compiled into the mrbbc archive; QuickJS is not
  linked.
- `\p{...}` in regular expressions needs nfcxx's `3rd/naraku` submodule, which `scripts/checkout-submodules.bash` fetches.
- A build directory configured before the default changed keeps `quickjs` in its CMake cache.

The `nfcast_quickjs` ctest checks the API layer by itself.
