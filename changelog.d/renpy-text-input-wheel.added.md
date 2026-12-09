- **Ren'Py text entry and mouse wheel**: `renpy.input()` opens an entry box and
  the screen `input` displayable edits its value from typed text (Backspace,
  Enter, `length`/`allow`/`exclude`/`default`); the wheel rolls back (up),
  advances (down) and scrolls `mousewheel` viewports. The SDL backend
  (desktop and browser) feeds the new `RGSS::Input.text` / `scroll_y`.
