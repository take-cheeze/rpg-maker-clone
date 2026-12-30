- **RPG2k `Scene::Map` empty upper tile layer skip**: track elevated upper
  tile count in `@tile_cells` (`@tiles_uses_upper`) and skip
  `@upper_bmp.tile_grid` in `draw_layers` when no above-hero upper tiles are
  in view.
