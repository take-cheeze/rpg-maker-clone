- The desktop build links with GNU ld (no mold): `libmruby.a` is now followed by the
  libraries it calls into (QuickJS, uni-algo, Effekseer, GL), so the link no longer
  fails with undefined `JS_*`, `una::` and GL symbols.
