- **Ren'Py**: `pixellate`/`Pixellate` pixellates the old screen up and the new
  one down; `MultipleTransition` runs each phase through its intermediate
  scenes; `ComposeTransition` applies move/dissolve `before`/`after` sides;
  `ImageDissolve` dissolves in the shape of its control image; transitions
  inside them resolve through `define`; `renpy.transition()` and
  `renpy.with_statement()` start transitions from Python; slides and pushes
  keep ATL sprites animating.
