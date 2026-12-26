// The game's own Windows DLLs (--pre-js). They run in an x86 emulator, a second WebAssembly module with no way out of the
// page (dll-host.js, from tools/dynrpg-emu/page.bash), loaded only for a game that has some.
// Module.dllHosts[NAME] is what mruby-rgss/src/plugin_host.hxx gives its requests to.
const dllHostFiles = (dir, wanted) => {
  const found = [];
  const walk = (at) => {
    for (const name of FS.readdir('/game/' + at)) {
      if (name === '.' || name === '..') continue;
      const path = at + name;
      if (FS.isDir(FS.stat('/game/' + path).mode)) walk(path + '/');
      else if (wanted.test(name)) found.push(path);
    }
  };
  walk(dir);
  return found.sort();
};
// RGSS itself, Ruby, and the DLLs the engine has its own version of (docs/rgss-dll.md, docs/nscr-dll.md): theirs need
// parts of Windows that the emulator lacks. nslua.dll works only inside NScripter.
const builtInDll = /(^|\/)(rgss\d.*|msvcrt-ruby.*|trgssx|tcap|tktk_bitmap|rubyscreen|screenshot|nspng|nsogg2?|nbzplgin|nslua)\.dll$/i;
Module['loadDllHost'] = async () => {
  if (Module['dllHosts']) return;
  const dynrpg = FS.analyzePath('/game/RPG_RT.ldb').exists;
  let files;
  if (dynrpg) {
    const dir = FS.readdir('/game').find((name) => /^dynplugins$/i.test(name));
    files = dir && FS.isDir(FS.stat('/game/' + dir).mode) ? dllHostFiles(dir + '/', /\.dll$/i) : [];
  } else {
    files = dllHostFiles('', /\.(dll|so)$/i).filter((path) => !builtInDll.test(path));
  }
  if (!files.length) return;
  try {
    if (typeof createDllHost != 'function') {
      await new Promise((resolve, reject) => {
        const s = document.createElement('script');
        s.src = 'dll-host.js';
        s.onload = resolve;
        s.onerror = () => reject(new Error('this page has no dll-host.js'));
        document.body.appendChild(s);
      });
    }
    const host = await createDllHost({ print: out, printErr: err });
    Module['dllHosts'] = { [dynrpg ? 'DYNRPG_PLUGINS' : 'RGSS_DLLS']: host.start(dynrpg, files, FS) };
    out('DLL host: ready for ' + files.join(', '));
  } catch (e) {
    err('DLL host: ' + (e.message || e) + "; the game's DLLs do nothing");
  }
};
