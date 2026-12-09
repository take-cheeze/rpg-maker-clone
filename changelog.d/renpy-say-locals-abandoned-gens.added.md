- **Ren'Py**: Characters and transitions are Python values, so `renpy.say`
  reads its speaker and `with_=` from a function's, loop's or generator's
  locals, a Character in a local can be called (`interact=False` shows the
  line without waiting), and `renpy.jump` works from a `python:` block.
  A block dropped at a wait (`renpy.jump`, rollback, load) runs its `finally`
  blocks and closes the generators it left paused.
