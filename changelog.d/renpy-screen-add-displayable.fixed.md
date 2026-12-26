- Ren'Py screens draw a displayable written directly in `add`
  (`add Transform(...)`, `Composite(...)`, `Image(...)`, `im.Scale(...)` and
  the like), and an added displayable's own position is used where the `add`
  line sets none.
