# TyranoScript

`mruby-mvjs` runs TyranoScript games: the game's own `index.html`, engine, jQuery and plugins, on nfcast-js. TyranoScript
draws with HTML and CSS, so what the engine needs is a small browser page:

- `mrblib/tyrano_dom.rb`: elements, events, the HTML parser, style and script elements, images, requests for the game's files.
- `mrblib/tyrano_layout.rb`: the cascade, computed styles, layout, CSS animations and drawing on a canvas. A frame in which
  nothing changed draws nothing, and otherwise only what changed is drawn.
- `mrblib/tyrano.rb`: starts the page and joins it to the window, the input and the audio.

The window takes the size of `scWidth` and `scHeight` in `data/system/Config.tjs`.

## What the page lays out

Blocks, lines (on a common baseline, with ruby), floats, tables, flex boxes, positioned boxes, `overflow`, transforms, opacity,
borders and round corners, linear gradients, background images, outlined and shadowed text, text boxes and buttons,
`@keyframes`, `@font-face`, `@media`, `@import`, custom properties. Vendor-prefixed declarations count as they do in Chromium.

## What it does not

- All text is in one font: the first of the game's fonts that can be read, or the engine's own. There are no true bold or
  italic faces; bold is drawn twice.
- Vertical writing, `filter` and `backdrop-filter`, `clip-path`, radial gradients (their first colour is used), CSS grid.
- CSS transitions end at once. Animations by jQuery and `@keyframes` run.
- Videos end at once, and a GIF shows its first picture.
- Requests reach only the game's files.
