- **Tyrano (mvjs)**: the limited jQuery shim now provides headless
  `alert`/`confirm`/`prompt` and `navigator.vibrate` globals. Tyrano's
  validation/load error paths call the browser dialogs (and `[vibrate]` calls
  `navigator.vibrate`); on the modal-less embedded host those aborted the frame
  with a `ReferenceError`. They now log via `[alert]` and return non-blocking
  defaults (`confirm=false`, `prompt=null`, vibrate no-op).
