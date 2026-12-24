# RPG Maker MV / MZ plugins

A game's own `js/plugins.js` decides which plugins run, as in the editor's player. They are ordinary scripts, so most
need nothing from the host; `mruby-mvjs/src/mvpage.cxx` gives them the page around the game:

- **Scripts:** `PluginManager`'s `<script>` elements run in order, with `document.currentScript`. A plugin that throws
  is named in the log (`[page] js/plugins/Name.js: ...`) and the game goes on, as in a browser.
- **Page:** elements with children, `querySelector` by id, class and tag, events with bubbling, and the keyboard,
  mouse and wheel events a plugin listens for. Elements are not drawn: a plugin whose window is made of HTML runs
  without showing it.
- **NW.js:** `require` gives `fs`, `path`, `os`, `events`, `util` and the like, and the game's own modules. `process`,
  `Buffer` and `nw` exist while plugins run. `Utils.isNwjs()` stays false.

## What a plugin can reach

A plugin sees the game's folder as `/game` and nothing else. A path outside it fails with `EACCES`, and
`child_process` never starts a program. A request to open a link or a folder does nothing. A plugin that needs a native
module, such as Steam's `greenworks`, does not find it.

## Checking plugins

`mruby-mvjs/test/page_test.rb` covers the page. To try a plugin, put it in a game's `js/plugins`, list it in
`js/plugins.js` and look for `[page]` in the log.
