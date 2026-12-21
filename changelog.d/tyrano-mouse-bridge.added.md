- **Tyrano (mvjs)**: bridge `RGSS::Input`'s pointer to Tyrano's DOM mouse
  events — a fresh left press sends `mousedown` and clicks the event layer
  (click-to-advance), release sends `mouseup`, and pointer moves send
  `mousemove` with `pageX`/`pageY`.
