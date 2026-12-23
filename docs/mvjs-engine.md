# The JavaScript engine of the MV / MZ host

`mruby-mvjs` runs RPG Maker MV / MZ (and TyranoScript) games' JavaScript on **quickjs-ng** (`3rd/quickjs`). It can be
built on nfcxx's **nfcast-js** instead:

```sh
cmake -S . -B build -GNinja -DRPGMAKER_MVJS_ENGINE=nfcast
```

- The host sources are the same for both engines: `mruby-mvjs/src/nfcast/quickjs.h` gives nfcast-js the part of
  QuickJS's API they use, and the build puts it on the include path in place of `3rd/quickjs`.
- nfcast-js's sources (`3rd/nfcxx/lib/ast/js`, or `-DRPGMAKER_NFCAST_JS_DIR=...`) are compiled into the mrbbc archive;
  QuickJS is not linked.
- `\p{...}` in regular expressions works when nfcxx's `3rd/naraku` submodule is checked out.

The default is `quickjs`. The `nfcast_quickjs` ctest checks the API layer by itself whenever the nfcxx checkout has
nfcast-js.
