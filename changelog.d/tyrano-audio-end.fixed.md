- **Tyrano (mvjs)**: the Howl audio bridge now reports completion (`end`) for
  non-loop sounds on the next host pump tick, so the engine's `once("end")`
  wait paths (`[wse]`/`[wbgm]`, voice/SE playback state) advance instead of
  hanging on the no-decoder host. Looped BGM and engine-initiated
  stop/unload do not emit `end`.
