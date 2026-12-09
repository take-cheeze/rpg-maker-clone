- **Ren'Py**: a generator a statement creates and drops closes as that
  statement ends (an `if`/`while` test before its body, a `yield`'s value
  before the pause), one a caught exception's traceback holds when the
  handler ends, as CPython 3 does. Generators held only by a shown or called
  screen, a pending `renpy.call` argument, a call's saved label scope or a
  rollback step stay open, and close once that holder lets go.
  `renpy.show_screen`/`renpy.hide_screen` run from Python. Characters made in
  Python keep their sharing through a save. Font size and line spacing now
  apply to the game's say and choice screens and `renpy.input`'s box, and
  redraw the line on screen the moment they change.
