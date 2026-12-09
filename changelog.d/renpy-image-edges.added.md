- **Ren'Py**: `show layer master at t` and `camera at t` (or an ATL block)
  transform the background and sprites, and are cleared without `at`; a say's
  attributes on a hidden tag choose its side image and the next `show`; an
  ambiguous `show` is logged with its candidates and skipped; a rotated image
  is placed by its rotate box; ATL takes `xoffset`/`yoffset`.
