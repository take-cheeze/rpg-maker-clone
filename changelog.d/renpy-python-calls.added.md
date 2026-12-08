- **Ren'Py** runs `python:` and `init python:` blocks (assignments,
  `+=`-style updates, calls and `if`/`elif`/`else`; `init python` runs once
  at start and its names are not saved) and `$` call lines. Expressions gain
  dicts, subscripts and slices, the builtins `len`, `str`, `int`, `float`,
  `abs`, `min`, `max`, `round`, `bool`, `renpy.random.randint`/`choice`/
  `random`, and list/str/dict methods such as `append`. Other Python is still
  logged as `[RENPY-PY] skipped`. Covered by `scripts/renpy/testbed_check.rb`.
