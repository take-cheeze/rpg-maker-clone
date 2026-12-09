- **Ren'Py text entry and mouse wheel**: `renpy.input()` and the screen `input`
  displayable edit typed text (Backspace, Enter, `length`/`allow`/`exclude`/
  `default`), and the wheel rolls back, advances and scrolls `mousewheel`
  viewports, reading the new `RGSS::Input.text` / `scroll_y`. No backend feeds
  them yet, so `renpy.input()` still returns its default.
