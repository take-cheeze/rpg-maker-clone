- **Ren'Py** dialogue pacing: `pause`, `pause N` and `renpy.pause()` now hold
  the script (confirm skips), `window show/hide/auto` show or hide the empty
  say window, and the `{w}`, `{w=N}`, `{p}`, `{nw}` and `{fast}` text tags pace
  a say line. `{i}`, `{u}` and `{s}` are drawn; unknown text tags are dropped
  with a log line instead of shown.
