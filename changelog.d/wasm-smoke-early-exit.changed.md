- **CI wasm browser smokes** now exit early once all `--expect` patterns match
  and `--min-frames` is reached (keeping `--seconds` as the timeout and the full
  wait when `--shot` is requested), and start `--keys` earlier on Nepheshel, XP,
  Dante98, and Ren'Py.
