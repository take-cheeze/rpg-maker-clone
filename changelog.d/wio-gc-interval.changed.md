- **Wio Terminal** The firmware starts a garbage collection when the live
  object count grows 10% past the last collection's instead of 100%, so a
  map load leaves fewer half-empty object pages behind (Nepheshel's map 355:
  46 pages instead of 57, 14 KB less heap after the load on the 16 MB
  board).
