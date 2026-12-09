- **Ren'Py** `show layer` and `camera` transforms are kept in save slots and
  rollback (their ATL resumes at the saved frame), and `show layer screens`
  moves the drawn screens. ATL `rotate` adds to a rotated image's own angle,
  `rotate_pad False` and `transform_anchor True` place as Ren'Py does, and a
  rotated image loaded from a save is turned again.
