- **Ren'Py** `style` statements (with `is` inheritance and Ren'Py's
  name-derived parents), `style_prefix`, `style "name"` and `define gui.*`
  values now place screen displayables, so games built from the standard
  project template use their own `say`, `choice` and `main_menu` screens.
  `Frame`/`Image`/`Solid` backgrounds draw, `gui.init(w, h)` sets the screen
  size; a property the subset does not apply is logged once.
