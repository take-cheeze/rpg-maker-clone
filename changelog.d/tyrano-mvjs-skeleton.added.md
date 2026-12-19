- **Tyrano (mvjs)**: add a skeleton `Tyrano` maker class to `mruby-mvjs/mrblib/`
  (`tyrano.rb`) mirroring the MV/MZ host-adapter pattern: TyranoScript project
  recognition (`index.html` + `tyrano/tyrano.js`), the bundled engine script
  inventory, and `js_available?`/`runtime_available?` seams (M0). No JS execution
  yet — host globals, IO, input, storage, audio and the boot/pump loop are
  M2/M3/M4 work. Adds `mruby-mvjs/test/tyrano_test.rb`.
