- **Ren'Py games use their own screens**: the screen language lays out
  `hbox`/`vbox`/`frame`/`grid`/`side`/`fixed` with position and size
  properties and runs `for`, `use`, `$`, `default`, `imagebutton`, `key` and
  `timer`. A game's `main_menu` and `choice` screens replace the built-in
  title and menu window, and its `say` screen places the dialogue window;
  anything the subset cannot draw falls back to the built-in window with a
  `[RENPY-SCREEN]` log line.
