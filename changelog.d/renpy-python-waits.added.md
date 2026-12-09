- **Ren'Py: waits anywhere in Python.** `renpy.pause`/`renpy.say` read a
  function's locals, return a value inside an expression (`renpy.pause` is
  True when the player ended it), and wait inside a generator or a
  `sorted`/`min`/`max`/`map`/`filter` key. Generators take `(yield)` in
  expressions and `total += yield`, `throw()`, and a `close()` that runs
  their `finally` blocks.
