- **Ren'Py** `$` lines and `python:` blocks now run `def` (defaults, keyword
  arguments, `return`, a local scope per call), `for` over lists, ranges,
  dict keys and strings, `while`, `break`/`continue`, `d[k] = v`,
  `l[i] += 1` and `a, b = b, a`, plus `import random` / `from random import
  ...`. `persistent.*` fields are saved to `save/persistent` and read back
  at boot. `class` and unknown modules are still skipped with a log line.
