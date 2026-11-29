- **RPG2000/2003** An actor's base parameters are read from its parameter
  curve in place (`LCF::Array1D#int16_at`) instead of unpacking the whole
  curve into an Array, which needed a 4 KB block on the Wio Terminal each
  time a level or class change recomputed them.
