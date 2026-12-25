- A Ren'Py `Dissolve` or `Fade` of the master layer alone (`with {"master":
  dissolve}`, `renpy.transition(t, layer="master")`) no longer blends the say
  window and the screens, and `SubTransition(rect, t)` cuts one to its rectangle.
