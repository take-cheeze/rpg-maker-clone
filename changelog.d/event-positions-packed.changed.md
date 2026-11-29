- **Map event positions** recorded for saving (and the last tile of a hidden
  event) are kept as one packed Integer per event instead of a three-element
  Array, so a map with many events holds no Array per event for them and a
  walking event allocates none per step. Saves are unchanged.
