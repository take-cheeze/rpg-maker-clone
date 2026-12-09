- **Ren'Py**: Python generators run lazily, so endless ones work with `next`,
  `zip`, `break` and `itertools.islice`/`count`; `send`, `yield from` and a
  generator's return value on `StopIteration` work too. `renpy.pause` and
  `renpy.say` now wait for the player when nested in `if`/`for`/`while` or a
  function inside a `python:` block, which resumes where it paused.
