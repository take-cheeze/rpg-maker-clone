// The page side of the mrbbc build (--pre-js): rpg_start_game and the frames run as promising exports where the fibers
// switch with JSPI (mrbrt_jspi_pre.js's mrbbcJspiPromising), so a fiber a game resumes can suspend; in the Asyncify build
// (and without JSPI) they are plain calls, which Asyncify's instrumented exports run fibers through.
const rpgCall = (name) => Module['mrbbcJspiPromising'] ? Module['mrbbcJspiPromising'](name) : async () => wasmExports[name]();
// An XP or VX game's scripts are compiled as they load (scripts/mrbbc/xp_world.cxx): the compiler (xp-tools.js, from
// scripts/mrbbc/xp_tools.rb) is loaded first, from the page's directory (one for both builds).
const xpGame = () => ['/game/Game.ini', '/game/Data/System.rvdata', '/game/Data/System.rvdata2'].some(
  (p) => FS.analyzePath(p).exists);
const nscrGame = () => FS.readdir('/game').some(
  (name) => /^(0?0\.txt|nscript\.(dat|___)|nscr_sec\.dat)$/i.test(name));
const loadXpTools = async () => {
  if (Module['xpTools']) return;
  if (typeof createXpTools != 'function') {
    await new Promise((resolve, reject) => {
      const s = document.createElement('script');
      s.src = 'xp-tools.js';
      s.onload = resolve;
      s.onerror = () => reject(new Error('could not load the XP / VX script compiler (xp-tools.js)'));
      document.body.appendChild(s);
    });
  }
  Module['xpTools'] = await createXpTools();
};
Module['rpgStartGame'] = async () => {
  if (xpGame()) await loadXpTools();
  if (xpGame() || nscrGame() || FS.analyzePath('/game/RPG_RT.ldb').exists) await Module['loadDllHost']();
  await rpgCall('rpg_start_game')();
  return wasmExports['rpg_start_status']();
};
// The frames at 60 a second, as emscripten_set_main_loop(fps=60) paces them: each starts once the last has ended.
// Module.rpgFrames counts them since Module.rpgFramesSince and Module.rpgFrameMs adds up their time, for the page's
// smoke tests.
Module['rpgFrames'] = 0;
Module['rpgFrameMs'] = 0;
Module['rpgStartFrames'] = () => {
  const frame = rpgCall('rpg_frame');
  Module['rpgFramesSince'] = performance.now();
  const tick = async () => {
    const start = performance.now();
    await frame();
    Module['rpgFrames']++;
    Module['rpgFrameMs'] += performance.now() - start;
    if (wasmExports['rpg_frame_stopped']()) return;
    setTimeout(tick, Math.max(0, 1000 / 60 - (performance.now() - start)));
  };
  setTimeout(tick, 0);
};
