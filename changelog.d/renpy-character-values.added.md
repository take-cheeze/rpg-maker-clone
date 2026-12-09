- **Ren'Py**: `Character(...)` / `NVLCharacter(...)` work in Python
  (`kind=`, `who_color`, `what_prefix`/`what_suffix`, `image=`, `dynamic=True`),
  with `name`, `who_args`, `what_args`, `str()` and `==`. A say statement
  whose speaker is a variable holding a Character speaks as it, such
  variables are saved and rolled back, and `dynamic=True` and `[var]` names
  read the store at each line. `renpy.call` works from a `python:` block,
  and `renpy.full_restart()` or the `MainMenu` action drop a waiting block.
