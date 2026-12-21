- **Tyrano (mvjs)**: fix the limited jQuery shim for the engine's richer KAG
  tags — `$.fn.on` returns the jQuery object again (chaining), `<img>` `src`
  assignments decode through the host image loader and fire a jQuery `load`
  event (so image preloads complete), and `fadeIn`/`fadeOut`/`fadeTo`/`animate`
  accept jQuery's options object and call `complete` after the requested
  duration.
