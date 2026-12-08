- `3rd/nfcxx` moves to nfcxx `main` (abcb0d76) and `3rd/mruby` to the fork's `b6bc16a6`: bc2cpp narrows its symbol and
  label tables, drops redundant heap-Integer arms, shares wrapper argument and entry glue, and `Integer#round(-n)` no
  longer needs soft-float doubles, which shrinks the Wio firmware.
