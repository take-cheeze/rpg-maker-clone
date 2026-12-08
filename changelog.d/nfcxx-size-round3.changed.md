- `3rd/nfcxx` moves to nfcxx `main` (c9042b36): bc2cpp skips the GC arena exit of bodies whose arena growth is bounded,
  compares against folded Integer constants like literals, converts literal Integer arguments inline and knows that
  `Rect#set` returns its receiver, which shrinks the Wio firmware.
