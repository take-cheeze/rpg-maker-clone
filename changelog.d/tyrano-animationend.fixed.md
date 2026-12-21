- **Tyrano (mvjs)**: synthesize CSS `animationend` after the element's
  animation duration (no CSS engine runs on the host), so `[trans]` and text
  effect tags that wait on `animationend` complete instead of stalling.
