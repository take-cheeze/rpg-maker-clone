#!/usr/bin/env node
// A smoke test of the browser page in headless Chrome: serves PAGE_DIR, loads a project zip into it through the page's
// own loader (?url=), presses keys, and passes when the game ran frames, the page raised nothing, and its log has every
// expected line and no rejected one (a multiline pattern: ^ is a line's start). The mrbbc page counts its frames (src/mrbbc_page.js); a page without the counter is not checked on them.
//
//   node scripts/wasm/browser_smoke.mjs --page DIR --zip FILE [--seconds N] [--keys "T:KEY,..."] [--expect REGEXP]...
//        [--reject REGEXP]... [--min-frames N] [--no-jspi] [--shot FILE]
//
// --keys presses each KEY (Enter, Escape, ArrowUp/Down/Left/Right, or a letter) T seconds after the page loads; --no-jspi
// takes WebAssembly JSPI away first, so the page loads its Asyncify build. CHROME names the browser (default: google-chrome,
// else chromium). Node 22 or later (fetch and WebSocket).
import { spawn, spawnSync } from 'node:child_process';
import { createServer } from 'node:http';
import { createServer as createTcpServer } from 'node:net';
import { createReadStream, existsSync, mkdtempSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, extname, join, resolve } from 'node:path';

const args = process.argv.slice(2);
const opt = { seconds: 60, keys: '', expect: [], reject: [], minFrames: 30, jspi: true, shot: '' };
for (let i = 0; i < args.length; i++) {
  const a = args[i];
  const v = () => args[++i];
  if (a === '--page') opt.page = resolve(v());
  else if (a === '--zip') opt.zip = resolve(v());
  else if (a === '--seconds') opt.seconds = Number(v());
  else if (a === '--keys') opt.keys = v();
  else if (a === '--expect') opt.expect.push(new RegExp(v()));
  else if (a === '--reject') opt.reject.push(new RegExp(v(), 'm'));
  else if (a === '--min-frames') opt.minFrames = Number(v());
  else if (a === '--no-jspi') opt.jspi = false;
  else if (a === '--shot') opt.shot = v();
  else throw new Error(`unknown argument ${a}`);
}
if (!opt.page || !opt.zip) throw new Error('--page and --zip are required');

// the page and the zip, from one origin
const types = { '.html': 'text/html', '.js': 'text/javascript', '.wasm': 'application/wasm', '.data': 'application/octet-stream',
                '.zip': 'application/zip' };
const server = createServer((req, res) => {
  const path = decodeURIComponent(new URL(req.url, 'http://x').pathname);
  const file = path === '/game.zip' ? opt.zip : join(opt.page, path === '/' ? 'index.html' : path);
  if (!file.startsWith(opt.page) && file !== opt.zip || !existsSync(file) || !statSync(file).isFile()) {
    res.writeHead(404).end();
    return;
  }
  res.writeHead(200, { 'Content-Type': types[extname(file)] || 'application/octet-stream', 'Content-Length': statSync(file).size });
  if (req.method === 'HEAD') res.end();
  else createReadStream(file).pipe(res);
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const origin = `http://127.0.0.1:${server.address().port}`;

const chrome = process.env.CHROME ||
  ['google-chrome', 'chromium', 'chromium-browser'].find((c) => spawnSync('which', [c]).status === 0) || 'google-chrome';
// A port the system has free and a profile directory of this run's own, so that smokes can run side by side.
const debugPort = await new Promise((r) => {
  const probe = createTcpServer();
  probe.listen(0, '127.0.0.1', () => { const { port } = probe.address(); probe.close(() => r(port)); });
});
const profile = mkdtempSync(join(tmpdir(), 'browser-smoke-'));
const browser = spawn(chrome, ['--headless=new', `--remote-debugging-port=${debugPort}`, '--use-angle=swiftshader',
                               '--enable-unsafe-swiftshader', '--autoplay-policy=no-user-gesture-required',
                               '--no-first-run', '--no-default-browser-check', `--user-data-dir=${profile}`,
                               'about:blank'], { stdio: 'ignore' });
browser.on('error', (e) => { console.log(`browser-smoke: FAIL: cannot start ${chrome}: ${e.message}`); process.exit(1); });
const failures = [];
const timers = [];
// the profile goes once the browser has (it writes there until it exits), or after 5 s
const finish = (code) => {
  for (const t of timers) clearTimeout(t);
  const leave = () => {
    try { rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); } catch {}
    process.exit(code);
  };
  server.close();
  browser.once('exit', leave);
  setTimeout(leave, 5000);
  browser.kill();
};
timers.push(setTimeout(() => { console.log('browser-smoke: FAIL: the run did not finish'); finish(1); }, (opt.seconds + 120) * 1000));

let ws;
for (let i = 0; i < 100 && !ws; i++) {
  await new Promise((r) => setTimeout(r, 200));
  try {
    const page = (await (await fetch(`http://127.0.0.1:${debugPort}/json`)).json()).find((t) => t.type === 'page');
    if (page) ws = new WebSocket(page.webSocketDebuggerUrl);
  } catch {}
}
if (!ws) { console.log(`browser-smoke: FAIL: no browser (${chrome})`); finish(1); }
let id = 0;
const pending = new Map();
const send = (method, params = {}) => new Promise((res) => { pending.set(++id, res); ws.send(JSON.stringify({ id, method, params })); });
ws.onmessage = (ev) => {
  const m = JSON.parse(ev.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m.result || { error: m.error }); pending.delete(m.id); }
  if (m.method === 'Runtime.exceptionThrown') {
    const d = m.params.exceptionDetails;
    failures.push(`the page raised: ${d.exception?.description?.split('\n')[0] || d.text}`);
  }
  if (m.method === 'Inspector.targetCrashed') failures.push('the page crashed');
};
await new Promise((r) => { ws.onopen = r; });
await send('Runtime.enable');
await send('Inspector.enable');
await send('Page.enable');
if (!opt.jspi) await send('Page.addScriptToEvaluateOnNewDocument', { source: 'delete WebAssembly.Suspending; delete WebAssembly.promising;' });
await send('Page.navigate', { url: `${origin}/index.html?url=${encodeURIComponent(`${origin}/game.zip`)}` });

const codes = { Enter: 13, Escape: 27, ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40 };
for (const k of opt.keys.split(',').filter(Boolean)) {
  const [at, key] = k.split(':');
  timers.push(setTimeout(async () => {
    const code = codes[key] || key.toUpperCase().charCodeAt(0);
    const base = { key, code: key.length === 1 ? `Key${key.toUpperCase()}` : key, windowsVirtualKeyCode: code };
    await send('Input.dispatchKeyEvent', { type: 'keyDown', ...base });
    await new Promise((r) => setTimeout(r, 150));
    await send('Input.dispatchKeyEvent', { type: 'keyUp', ...base });
  }, Number(at) * 1000));
}

const evaluate = async (expression) => (await send('Runtime.evaluate', { expression, returnByValue: true })).result?.value;
const readState = async () => ({
  log: (await evaluate('document.getElementById("log").textContent')) || '',
  frames: await evaluate('typeof Module.rpgFrames == "number" ? [Module.rpgFrames, Module.rpgFrameMs, ' +
                         'performance.now() - Module.rpgFramesSince] : null'),
});

// Poll so a passing smoke exits once its target log line and min-frames are met
// instead of always sleeping the full timeout (keep full wait when --shot is set).
const deadline = Date.now() + opt.seconds * 1000;
let log = '';
let frames = null;
while (true) {
  const remaining = deadline - Date.now();
  if (remaining <= 0) {
    ({ log, frames } = await readState());
    break;
  }
  await new Promise((r) => setTimeout(r, Math.min(1000, remaining)));
  ({ log, frames } = await readState());
  if (!opt.shot && opt.expect.length > 0 && !failures.length &&
      opt.expect.every((re) => re.test(log)) &&
      !opt.reject.some((re) => re.test(log)) &&
      (!frames || frames[0] >= opt.minFrames)) {
    break;
  }
}
if (opt.shot) {
  const r = await send('Page.captureScreenshot', { format: 'png' });
  if (r.data) writeFileSync(opt.shot, Buffer.from(r.data, 'base64'));
}
for (const re of opt.expect) if (!re.test(log)) failures.push(`the log has no line matching ${re}`);
for (const re of opt.reject) if (re.test(log)) failures.push(`the log has a line matching ${re}`);
if (frames) {
  const [n, ms, since] = frames;
  console.log(`browser-smoke: ${basename(opt.zip)}: ${n} frames in ${(since / 1000).toFixed(1)} s ` +
              `(${(n / (since / 1000)).toFixed(1)} a second, ${(ms / Math.max(n, 1)).toFixed(2)} ms each)`);
  if (n < opt.minFrames) failures.push(`only ${n} frames ran (at least ${opt.minFrames} wanted)`);
}
if (failures.length) {
  console.log(`browser-smoke: FAIL ${basename(opt.zip)}:\n  ${failures.join('\n  ')}\n--- the page's log (tail) ---`);
  console.log(log.split('\n').slice(-40).join('\n'));
  finish(1);
} else {
  console.log(`browser-smoke: PASS ${basename(opt.zip)}`);
  finish(0);
}
