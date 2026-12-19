- **New Game** no longer fails with `undefined method '*' for NilClass` on a
  project whose start position has a zero coordinate: `RPG_RT.lmt` omits a zero
  `initial_x`/`initial_y`, and the schema now defaults those fields to 0.
