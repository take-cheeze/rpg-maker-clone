- **Tyrano (mvjs)**: detect TyranoScript projects (`tyrano/tyrano.js` +
  `index.html`) and construct the `Tyrano` maker from the binary, wired to the
  shared `MV::JS` QuickJS host (`js_available?`, boot, `start`, and the
  `main_loop` pump seam). Host shims and the frame pump remain pending (M3/M4).
