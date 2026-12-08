- Add `WIO_MRBBC=1` build support (`scripts/wio/mrbbc_mruby.bash`,
  `scripts/wio/build.bash`, and `platformio.ini` include order) to build Wio's
  `libmruby.a` via `nfcxx`'s `mrbbc` C99 backend and `mruby_compat` runtime.
- Bump `3rd/nfcxx` submodule to `9e39e8252` (bringing in `--no-ic` /
  `--mrbbc-no-ic`, `E_*_ERROR` / `mrb_class_shrink` / `MRB_INT_MIN` /
  `mrb_method_search` / `mrb_protect_error` fixes).
