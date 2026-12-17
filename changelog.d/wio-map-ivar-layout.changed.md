- **Wio build**: `Scene::Map` sets every instance variable it uses later in
  `initialize`, and `LCF::Array2D#read_rows` sets `@data` before `@buf`, so
  their objects keep every variable in the class's inline slots instead of
  spilling the rest into a list. A map has about 2.4 KB more free heap. A
  common event record no longer has an unused `guarded` field.
