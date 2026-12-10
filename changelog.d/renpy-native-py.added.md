- **Ren'Py on nfcast-py (experimental)**: `-DRENPY_NATIVE_PY=ON` builds
  `Renpy::NativePy`, nfcxx's resumable Python interpreter, into `mruby-renpy`;
  with `RENPY_NATIVE_PY=1` at run time `python:` blocks and `$` lines run on it,
  waiting at `renpy.pause`/`renpy.say`/Character calls, with the store mirrored.
  `3rd/nfcxx` moves to nfcxx main.
