// The embedded JavaScript engine and host environment for RPG Maker MV support.
//
// This is the seam through which the rest of approach #2 plugs in: it embeds
// nfcast-js and builds up the browser/host environment MV's own JavaScript
// expects.
//
//   M2: `MV::JS.eval` proves the engine runs.
//   M3: a *persistent* host (one runtime/context reused across evals) plus the
//       browser/host globals MV boots against — console, the window/globalThis
//       aliases, a synchronous XMLHttpRequest (how MV loads data/*.json), the
//       timer/requestAnimationFrame event loop driven by `MV::JS.pump`, passive
//       navigator/location/localStorage, and the NW.js `require('fs'|'path')`
//       used for saves. `MV::JS.eval_file` loads a script file into the host.
//   M4: the Canvas2D -> mruby-rgss::Bitmap bridge (document/canvas/Image).
//
// The mruby state is named `mrb` throughout because the exception-class macros
// (E_RUNTIME_ERROR, ...) expand to code that references a variable of that
// name. The JS host itself is independent of mruby (console/file IO go through
// C stdio), so it can live for the whole process.

#include <dirent.h>
#include <strings.h>
#include <sys/stat.h>

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include <mruby.h>
#include <mruby/array.h>
#include <mruby/string.h>

#include <quickjs.h>

// stb_image_write's implementation is compiled by mruby-rgss (iterm.cxx) with
// STBI_WRITE_NO_STDIO, so only the in-memory *_to_func API exists (the FILE*
// helpers like stbi_write_png are dropped). Include the declarations here and
// encode via stbi_write_png_to_func, writing the bytes to the file ourselves.
#include <stb_image_write.h>

#include "mvefk.hxx"
#include "mvgl.hxx"
#include "mvhost.hxx"
#include "rgss_bitmap.hxx"

namespace {

// The game's base directory (see mv_resolve_path). Empty until Ruby sets it via
// `MV::JS.base_dir=` at boot; while empty, paths pass through untouched (so the
// host specs, which read fixtures by their own paths, are unaffected).
std::string g_base_dir;
int g_base_dir_version = 0;

// Read a whole file into `out`. Returns false if it cannot be opened.
bool read_file(const char* path, std::string& out) {
  std::FILE* f = std::fopen(path, "rb");
  if (!f)
    return false;
  char buf[4096];
  size_t n;
  while ((n = std::fread(buf, 1, sizeof(buf), f)) > 0)
    out.append(buf, n);
  std::fclose(f);
  return true;
}

// -- native host functions ---------------------------------------------------

// console.log / warn / error / info: join the arguments with spaces and print.
JSValue js_console_log(JSContext* ctx,
                       JSValueConst,
                       int argc,
                       JSValueConst* argv) {
  std::string line;
  for (int i = 0; i < argc; ++i) {
    if (i)
      line += ' ';
    const char* s = JS_ToCString(ctx, argv[i]);
    if (s) {
      line += s;
      JS_FreeCString(ctx, s);
    }
  }
  std::fprintf(stdout, "%s\n", line.c_str());
  return JS_UNDEFINED;
}

// __mv_readFileSync(path) -> the file's contents as a string. Throws a
// ReferenceError when the file cannot be opened. Backs XMLHttpRequest and the
// require('fs') shim; MV resolves data/asset paths relative to the game dir.
JSValue js_read_file(JSContext* ctx,
                     JSValueConst,
                     int argc,
                     JSValueConst* argv) {
  if (argc < 1)
    return JS_ThrowTypeError(ctx, "__mv_readFileSync: a path is required");
  const char* path = JS_ToCString(ctx, argv[0]);
  if (!path)
    return JS_EXCEPTION;
  const std::string resolved = mv_resolve_path(path);
  JS_FreeCString(ctx, path);
  std::string data;
  if (!read_file(resolved.c_str(), data)) {
    return JS_ThrowReferenceError(ctx, "__mv_readFileSync: cannot open '%s'",
                                  resolved.c_str());
  }
  return JS_NewStringLen(ctx, data.data(), data.size());
}

// __mv_readFileBytes(path) -> the file's bytes as an ArrayBuffer.
//
// The binary twin of __mv_readFileSync, which hands back a JS *string*: that is
// right for `data/*.json` and the save store, and wrong for anything else,
// because a string carries the bytes through UTF-8 and mangles the ones that
// are not valid text. An encrypted asset is exactly that case — the engine
// XHRs it with `responseType = "arraybuffer"`, decrypts it and hands the
// plaintext to an Image, so every byte has to survive the trip.
JSValue js_read_file_bytes(JSContext* ctx,
                           JSValueConst,
                           int argc,
                           JSValueConst* argv) {
  if (argc < 1)
    return JS_ThrowTypeError(ctx, "__mv_readFileBytes: a path is required");
  const char* path = JS_ToCString(ctx, argv[0]);
  if (!path)
    return JS_EXCEPTION;
  const std::string resolved = mv_resolve_path(path);
  JS_FreeCString(ctx, path);
  std::string data;
  if (!read_file(resolved.c_str(), data)) {
    return JS_ThrowReferenceError(ctx, "__mv_readFileBytes: cannot open '%s'",
                                  resolved.c_str());
  }
  return JS_NewArrayBufferCopy(
      ctx, reinterpret_cast<const uint8_t*>(data.data()), data.size());
}

// Create every parent directory of `path` (mkdir -p of its dirname). Best
// effort: existing directories and races are ignored. MV's save code expects
// the save/ folder to be created on demand, so writes root their own dir.
void make_parent_dirs(const std::string& path) {
  std::string::size_type slash = path.find('/', 1);
  while (slash != std::string::npos) {
    const std::string dir = path.substr(0, slash);
    if (!dir.empty())
      ::mkdir(dir.c_str(), 0755);  // ignore errors (already exists, etc.)
    slash = path.find('/', slash + 1);
  }
}

// __mv_writeFileSync(path, data) -> write a string to a file (used by saves).
JSValue js_write_file(JSContext* ctx,
                      JSValueConst,
                      int argc,
                      JSValueConst* argv) {
  if (argc < 2)
    return JS_ThrowTypeError(ctx, "__mv_writeFileSync: path and data required");
  const char* path = JS_ToCString(ctx, argv[0]);
  if (!path)
    return JS_EXCEPTION;
  const std::string resolved = mv_resolve_path(path);
  JS_FreeCString(ctx, path);
  make_parent_dirs(resolved);
  size_t dlen = 0;
  const char* data = JS_ToCStringLen(ctx, &dlen, argv[1]);
  if (!data)
    return JS_EXCEPTION;
  std::FILE* f = std::fopen(resolved.c_str(), "wb");
  if (!f) {
    JS_FreeCString(ctx, data);
    return JS_ThrowReferenceError(ctx, "__mv_writeFileSync: cannot write '%s'",
                                  resolved.c_str());
  }
  std::fwrite(data, 1, dlen, f);
  std::fclose(f);
  JS_FreeCString(ctx, data);
  return JS_UNDEFINED;
}

// __mv_existsSync(path) -> whether the path can be opened for reading.
JSValue js_file_exists(JSContext* ctx,
                       JSValueConst,
                       int argc,
                       JSValueConst* argv) {
  if (argc < 1)
    return JS_NewBool(ctx, 0);
  const char* path = JS_ToCString(ctx, argv[0]);
  if (!path)
    return JS_EXCEPTION;
  const std::string resolved = mv_resolve_path(path);
  JS_FreeCString(ctx, path);
  std::FILE* f = std::fopen(resolved.c_str(), "rb");
  const bool exists = f != nullptr;
  if (f)
    std::fclose(f);
  return JS_NewBool(ctx, exists);
}

// MV::JS.base_dir=(path) -> set the game root that game-relative asset paths
// (data/*.json, img/*.png, saves) are resolved against. Set once at boot.
mrb_value js_set_base_dir(mrb_state* mrb, mrb_value self) {
  const char* p;
  mrb_int len;
  mrb_get_args(mrb, "s", &p, &len);
  g_base_dir.assign(p, static_cast<size_t>(len));
  while (!g_base_dir.empty() && g_base_dir.back() == '/')
    g_base_dir.pop_back();
  ++g_base_dir_version;
  return mrb_nil_value();
}

// __mv_baseDirVersion() -> base-dir generation, or -1 when game-relative writes
// are not rooted at a game dir. Tests that exercise the host without booting a
// game leave the base dir empty; in that mode localStorage should stay in
// memory instead of creating save/ artifacts in the test working directory.
JSValue js_base_dir_version(JSContext* ctx, JSValueConst, int, JSValueConst*) {
  return JS_NewInt32(ctx, g_base_dir.empty() ? -1 : g_base_dir_version);
}

// The host-global bootstrap, evaluated once when the context is created. Kept
// close to the small surface MV's DataManager/StorageManager/SceneManager use.
const char* kHostPreamble = R"MVJS(
(function (g) {
  g.window = g;
  g.self = g;
  g.top = g;  // not in a frame: MZ asks window.top.document.hasFocus() each frame
  g.parent = g;
  g.global = g;
  if (typeof g.globalThis === 'undefined') g.globalThis = g;

  // Events, close() and require() come from mvpage.cxx.
  g.focus = function () {};
  g.blur = function () {};
  g.scrollTo = function () {};

  // --- XMLHttpRequest (synchronous, local-file backed) ---------------------
  function XMLHttpRequest() {
    this.readyState = 0;
    this.status = 0;
    this.responseText = '';
    this.response = '';
    this.responseType = '';
    this.onload = null;
    this.onerror = null;
    this._path = '';
  }
  XMLHttpRequest.prototype.open = function (method, url) {
    this._path = url;
    this.readyState = 1;
  };
  XMLHttpRequest.prototype.setRequestHeader = function () {};
  XMLHttpRequest.prototype.overrideMimeType = function () {};
  XMLHttpRequest.prototype.send = function () {
    try {
      // `responseType = 'arraybuffer'` has to come back as real bytes, not as
      // text: this is how the engine reads an *encrypted* asset before
      // decrypting it in JavaScript, and routing those through a string would
      // corrupt every byte that is not valid UTF-8.
      if (this.responseType === 'arraybuffer') {
        this.response = g.__mv_readFileBytes(this._path);
        this.responseText = '';
      } else {
        this.responseText = g.__mv_readFileSync(this._path);
        this.response = this.responseText;
      }
    } catch (e) {
      this.status = 404;
      this.readyState = 4;
      this._dispatch('onerror', e);
      return;
    }
    this.status = 200;
    this.readyState = 4;
    // An error in the handler is not one of the request's: a browser names it
    // on the console and the page goes on.
    try {
      this._dispatch('onload');
    } catch (e) {
      g.console.error('[page] ' + this._path + ' onload: ' + e + '\n' + ((e && e.stack) || ''));
    }
  };
  // Callback dispatch, which has to satisfy two opposite habits in the same
  // engines.
  //
  // Our XHR reads the file synchronously, so a handler attached *before*
  // send() has always been called inline, and MZ's `DataManager.loadDataFile`
  // depends on that timing: it nulls `window[name]` before sending and refills
  // it in onload, so any extra delay widens the window in which the rest of the
  // engine can see a null `$dataMap` — which is exactly what a first attempt at
  // a blanket rAF deferral did, throwing `$dataMap.width` out of
  // `Game_Map.width()` mid-save.
  //
  // But MV's `Decrypter.decryptImg` does the opposite:
  //
  //     requestFile.send();
  //     requestFile.onload = function () { ...decrypt... };
  //
  // The handler is attached *after* send returns, so an inline-only dispatch
  // called nothing at all and every encrypted image silently never arrived —
  // the boot then sat in Scene_Boot forever waiting for art.
  //
  // So: fire inline when a handler is already there (timing unchanged for
  // everyone who had one), and otherwise look again on the next frame for a
  // handler that was attached in the meantime. Never twice. See ADR 0004
  // M6.3r.
  XMLHttpRequest.prototype._dispatch = function (which, arg) {
    var self = this;
    self._fired = false;
    var fire = function () {
      if (self._fired) return;
      var fn = self[which];
      if (typeof fn !== 'function') return;
      self._fired = true;
      fn.call(self, arg);
    };
    fire();
    if (!self._fired && typeof g.requestAnimationFrame === 'function') {
      g.requestAnimationFrame(fire);
    }
  };
  g.XMLHttpRequest = XMLHttpRequest;

  // --- Blob + object URLs --------------------------------------------------
  //
  // The pair an encrypted project cannot boot without. RPG Maker's deployment
  // can encrypt every image, and the engine's own code is what undoes it:
  // `Bitmap._startDecrypting` (MZ) / `Decrypter.decryptImg` (MV) XHRs the file
  // as an ArrayBuffer, decrypts it in JavaScript, then does
  //
  //     const blob = new Blob([arrayBuffer]);
  //     image.src = URL.createObjectURL(blob);
  //
  // Neither global existed here, so the first encrypted image threw and the
  // boot stopped at Scene_Boot — a black screen for any game shipped with
  // "Encrypt Images" ticked. Both are kept deliberately small: a Blob holds
  // its bytes and nothing else, and an object URL is a key into a registry the
  // Image loader knows how to read (see the canvas preamble's ImageEl). No
  // slicing, typing or streaming, because nothing in either engine asks for it.
  //
  // `revokeObjectURL` really does drop the bytes — MZ revokes as soon as the
  // image has decoded, and a registry that ignored it would hold every asset a
  // long session ever loaded.
  (function () {
    var blobs = {};
    var next = 1;

    function concat(parts) {
      var total = 0;
      var i;
      var views = [];
      for (i = 0; i < parts.length; i++) {
        var p = parts[i];
        var v = null;
        if (p instanceof ArrayBuffer) v = new Uint8Array(p);
        else if (p && p.buffer instanceof ArrayBuffer) {
          v = new Uint8Array(p.buffer, p.byteOffset || 0, p.byteLength);
        } else if (p && p.__mvBlobBytes) v = p.__mvBlobBytes;
        else if (typeof p === 'string') {
          // Only ASCII shows up here (the engines never build a text Blob on
          // the asset path); anything else would need a real encoder.
          v = new Uint8Array(p.length);
          for (var k = 0; k < p.length; k++) v[k] = p.charCodeAt(k) & 0xff;
        }
        if (!v) continue;
        views.push(v);
        total += v.length;
      }
      var out = new Uint8Array(total);
      var off = 0;
      for (i = 0; i < views.length; i++) {
        out.set(views[i], off);
        off += views[i].length;
      }
      return out;
    }

    function Blob(parts, options) {
      this.__mvBlobBytes = concat(parts || []);
      this.size = this.__mvBlobBytes.length;
      this.type = (options && options.type) || '';
    }
    g.Blob = Blob;

    g.URL = g.URL || {};
    g.URL.createObjectURL = function (blob) {
      var id = 'blob:mv/' + next++;
      blobs[id] = blob && blob.__mvBlobBytes ? blob.__mvBlobBytes
                                             : new Uint8Array(0);
      return id;
    };
    g.URL.revokeObjectURL = function (url) { delete blobs[url]; };
    // How the Image loader gets from an object URL back to the bytes.
    g.__mv_blobBytes = function (url) {
      var b = blobs[url];
      return b ? b : null;
    };
  })();

  // --- passive globals MV touches at boot ----------------------------------
  g.navigator = {
    userAgent: 'RPGMakerClone',
    language: 'en',
    platform: 'rpgmakerclone',
    appVersion: '',
  };
  g.location = {
    href: 'app://index.html',
    protocol: 'app:',
    search: '',
    hash: '',
    reload: function () {},
  };
  // Viewport metrics MV reads for its stretch scaling (Graphics._updateRealScale
  // divides by these); default to the classic MV screen size.
  g.innerWidth = 816;
  g.innerHeight = 624;
  g.devicePixelRatio = 1;
  // localStorage persisted to disk so saves survive across runs. MV (in
  // web-storage mode, since we deliberately keep Utils.isNwjs() false to avoid
  // its nwjs-only code paths) stores saves via localStorage; back the whole
  // store with a single JSON file under the game's save/ dir. Loaded lazily on
  // first use — the base dir is configured after this preamble runs — and
  // rewritten on every mutation.
  (function () {
    var FILE = 'save/websave.json';
    var store = null;
    var loadedVersion = null;
    function storageVersion() {
      return typeof g.__mv_baseDirVersion === 'function'
        ? g.__mv_baseDirVersion() : -1;
    }
    function persistent() { return storageVersion() >= 0; }
    function load() {
      var version = storageVersion();
      if (store && loadedVersion === version) return;
      loadedVersion = version;
      store = {};
      if (!persistent()) return;
      try {
        if (g.__mv_existsSync(FILE)) {
          var txt = g.__mv_readFileSync(FILE);
          if (txt) store = JSON.parse(txt) || {};
        }
      } catch (e) { store = {}; }
    }
    function persist() {
      if (!persistent()) return;
      try { g.__mv_writeFileSync(FILE, JSON.stringify(store)); } catch (e) {}
    }
    g.localStorage = {
      getItem: function (k) {
        load();
        return Object.prototype.hasOwnProperty.call(store, k) ? store[k] : null;
      },
      setItem: function (k, v) { load(); store[k] = String(v); persist(); },
      removeItem: function (k) { load(); delete store[k]; persist(); },
      clear: function () { store = {}; persist(); },
      key: function (i) { load(); return Object.keys(store)[i] || null; },
      get length() { load(); return Object.keys(store).length; },
    };
  })();

  // --- Web Audio (silent stub) ---------------------------------------------
  // MV's SceneManager.initAudio requires WebAudio.initialize to succeed, which
  // needs an AudioContext; without one it throws and the boot never reaches the
  // run loop. Provide a no-op context so audio is silently disabled (real audio
  // via RGSS::Audio is a later milestone). The surface is what MV's WebAudio and
  // Html5Audio touch: gain/buffer-source graph nodes, decodeAudioData, resume.
  (function () {
    function node() {
      return {
        gain: { value: 1, setValueAtTime: function () {},
                linearRampToValueAtTime: function () {} },
        buffer: null, loop: false, loopStart: 0, loopEnd: 0,
        playbackRate: { value: 1, setValueAtTime: function () {} },
        onended: null,
        connect: function () {}, disconnect: function () {},
        start: function () {}, stop: function () {},
      };
    }
    function AudioContextStub() {
      this.state = 'running';
      this.currentTime = 0;
      this.sampleRate = 44100;
      this.destination = node();
      this.listener = {};
    }
    AudioContextStub.prototype.createGain = node;
    AudioContextStub.prototype.createBufferSource = node;
    AudioContextStub.prototype.createDynamicsCompressor = node;
    AudioContextStub.prototype.createBiquadFilter = node;
    AudioContextStub.prototype.createPanner = node;
    AudioContextStub.prototype.createBuffer = function () {
      return { getChannelData: function () { return []; } };
    };
    AudioContextStub.prototype.decodeAudioData = function (data, ok) {
      // No decoding on this host; leave the sound perpetually "loading".
      return typeof Promise !== 'undefined' ? Promise.resolve() : undefined;
    };
    AudioContextStub.prototype.resume = function () {
      return typeof Promise !== 'undefined' ? Promise.resolve() : undefined;
    };
    AudioContextStub.prototype.suspend = AudioContextStub.prototype.resume;
    AudioContextStub.prototype.close = AudioContextStub.prototype.resume;
    g.AudioContext = AudioContextStub;
    g.webkitAudioContext = AudioContextStub;
  })();

  // --- timers, requestAnimationFrame and the per-frame pump ----------------
  // The MV game drives itself with requestAnimationFrame; the host owns the
  // loop and advances this queue once per frame from MV::JS.pump(nowMs), so the
  // JS game shares the engine's fixed cadence instead of blocking the process.
  var timers = [];
  var raf = [];
  var nextId = 1;
  var clock = 0;
  g.performance = {
    now: function () {
      return typeof Date !== 'undefined' && Date.now ? Date.now() : clock;
    },
  };
  // A delay may be text ("500"), as in a browser; an interval is at least 1 ms.
  function start(cb, ms, args, repeats) {
    var t = { id: nextId++, cb: cb, args: Array.prototype.slice.call(args, 2),
              interval: repeats ? Math.max(1, +ms || 0) : 0, live: true };
    t.due = clock + (repeats ? t.interval : +ms || 0);
    timers.push(t);
    return t.id;
  }
  g.setTimeout = function (cb, ms) { return start(cb, ms, arguments, false); };
  g.setInterval = function (cb, ms) { return start(cb, ms, arguments, true); };
  var running = [];
  g.clearTimeout = function (id) {
    timers = timers.filter(function (t) { return t.id !== id; });
    // One that is due in this very frame, perhaps the caller itself.
    running.forEach(function (t) { if (t.id === id) t.live = false; });
  };
  g.clearInterval = g.clearTimeout;
  g.requestAnimationFrame = function (cb) {
    var id = nextId++;
    raf.push({ id: id, cb: cb });
    return id;
  };
  g.cancelAnimationFrame = function (id) {
    raf = raf.filter(function (r) { return r.id !== id; });
  };
  // Advance one frame: fire due timers (re-queuing intervals), then run the
  // animation-frame callbacks queued so far exactly once.
  g.__mv_runFrame = function (now) {
    clock = now || 0;
    var due = [];
    var keep = [];
    for (var i = 0; i < timers.length; i++) {
      if (timers[i].due <= clock) due.push(timers[i]);
      else keep.push(timers[i]);
    }
    timers = keep;
    due.sort(function (a, b) { return a.due - b.due || a.id - b.id; });
    running = due;
    for (var i = 0; i < due.length; i++) {
      var t = due[i];
      if (!t.live) continue;
      try {
        if (typeof t.cb === 'function') t.cb.apply(g, t.args);
        else (0, eval)(String(t.cb));
      } catch (e) { if (g.console) console.error(e); }
      if (t.interval > 0 && t.live) { t.due = clock + t.interval; timers.push(t); }
    }
    running = [];
    var frame = raf;
    raf = [];
    for (var i = 0; i < frame.length; i++) {
      try { frame[i].cb(clock); } catch (e) { if (g.console) console.error(e); }
    }
  };
})(this);
)MVJS";

// Install the native functions and evaluate the host preamble into a context.
void install_host_globals(JSContext* ctx) {
  JSValue global = JS_GetGlobalObject(ctx);

  JSValue console = JS_NewObject(ctx);
  JS_SetPropertyStr(ctx, console, "log",
                    JS_NewCFunction(ctx, js_console_log, "log", 1));
  JS_SetPropertyStr(ctx, console, "info",
                    JS_NewCFunction(ctx, js_console_log, "info", 1));
  JS_SetPropertyStr(ctx, console, "warn",
                    JS_NewCFunction(ctx, js_console_log, "warn", 1));
  JS_SetPropertyStr(ctx, console, "error",
                    JS_NewCFunction(ctx, js_console_log, "error", 1));
  JS_SetPropertyStr(ctx, global, "console", console);

  JS_SetPropertyStr(ctx, global, "__mv_readFileSync",
                    JS_NewCFunction(ctx, js_read_file, "__mv_readFileSync", 1));
  JS_SetPropertyStr(
      ctx, global, "__mv_readFileBytes",
      JS_NewCFunction(ctx, js_read_file_bytes, "__mv_readFileBytes", 1));
  JS_SetPropertyStr(
      ctx, global, "__mv_writeFileSync",
      JS_NewCFunction(ctx, js_write_file, "__mv_writeFileSync", 2));
  JS_SetPropertyStr(ctx, global, "__mv_existsSync",
                    JS_NewCFunction(ctx, js_file_exists, "__mv_existsSync", 1));
  JS_SetPropertyStr(
      ctx, global, "__mv_baseDirVersion",
      JS_NewCFunction(ctx, js_base_dir_version, "__mv_baseDirVersion", 0));
  JS_FreeValue(ctx, global);

  JSValue r = JS_Eval(ctx, kHostPreamble, std::strlen(kHostPreamble),
                      "<mv-host-preamble>", JS_EVAL_TYPE_GLOBAL);
  JS_FreeValue(ctx, r);

  // The Canvas2D bridge (document/canvas/context), defined in mvcanvas.cxx.
  mv_install_canvas(ctx);
  // The WebGL bridge (getContext('webgl') -> native GLES2), defined in
  // mvwebgl.cxx. After the canvas bridge, since it extends getContext.
  mv_install_webgl(ctx);
  // The Effekseer simulation bridge (__mv_efk* natives), defined in
  // mvefk.cxx. MZ::EFFEKSEER_SHIM_JS (mz.rb) is evaluated later, per-game,
  // and calls into these; independent of the canvas/WebGL bridges above.
  mv_install_effekseer(ctx);
  // Elements, events, scripts and require() (mvpage.cxx), over all of these.
  mv_install_page(ctx);
}

// -- the persistent host -----------------------------------------------------

// One JavaScript host per process: the MV game is single-threaded and one game
// runs at a time, so the runtime/context are created lazily and live for the
// process (freed at exit). Being independent of any mrb_state, the host is
// safe to share.
JSRuntime* g_rt = nullptr;
JSContext* g_ctx = nullptr;

static std::string normalize_path(const std::string& path) {
  std::vector<std::string> parts;
  const bool abs = !path.empty() && path[0] == '/';
  std::string cur;
  for (size_t i = 0; i <= path.size(); ++i) {
    const char c = (i == path.size()) ? '/' : path[i];
    if (c == '/') {
      if (cur.empty() || cur == ".") {
        // skip
      } else if (cur == "..") {
        if (!parts.empty() && parts.back() != "..")
          parts.pop_back();
        else if (!abs)
          parts.push_back(cur);
      } else {
        parts.push_back(cur);
      }
      cur.clear();
    } else {
      cur += c;
    }
  }
  std::string out = abs ? "/" : "";
  for (size_t i = 0; i < parts.size(); ++i) {
    if (i)
      out += "/";
    out += parts[i];
  }
  return out.empty() ? path : out;
}

static JSModuleDef* mv_module_loader(JSContext* ctx,
                                     const char* module_name,
                                     void* /*opaque*/) {
  std::string name = module_name ? module_name : "";
  const size_t q = name.find_first_of("?#");
  if (q != std::string::npos)
    name.resize(q);
  const std::string resolved = normalize_path(mv_resolve_path(name));
  std::string src;
  if (!read_file(resolved.c_str(), src)) {
    JS_ThrowReferenceError(ctx, "could not load module filename '%s'",
                           module_name ? module_name : "");
    return nullptr;
  }
  JSValue func_val = JS_Eval(ctx, src.data(), src.size(), module_name,
                             JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
  if (JS_IsException(func_val))
    return nullptr;
  auto* m = static_cast<JSModuleDef*>(JS_VALUE_GET_PTR(func_val));
  JS_FreeValue(ctx, func_val);
  return m;
}

JSContext* host() {
  if (!g_ctx) {
    g_rt = JS_NewRuntime();
    if (!g_rt)
      return nullptr;
    JS_SetModuleLoaderFunc(g_rt, nullptr, mv_module_loader, nullptr);
    g_ctx = JS_NewContext(g_rt);
    if (!g_ctx) {
      JS_FreeRuntime(g_rt);
      g_rt = nullptr;
      return nullptr;
    }
    install_host_globals(g_ctx);
  }
  return g_ctx;
}

// Convert a QuickJS scalar result into an mruby value. null/undefined become
// nil, booleans and numbers map directly, and everything else (objects,
// arrays, ...) is returned as its String coercion — richer marshalling arrives
// as the host grows.
mrb_value js_to_mrb(mrb_state* mrb, JSContext* ctx, JSValueConst v) {
  if (JS_IsNull(v) || JS_IsUndefined(v))
    return mrb_nil_value();
  if (JS_IsBool(v))
    return mrb_bool_value(JS_ToBool(ctx, v) != 0);
  if (JS_IsNumber(v)) {
    double d = 0;
    JS_ToFloat64(ctx, &d, v);
    const mrb_int i = static_cast<mrb_int>(d);
    if (static_cast<double>(i) == d)
      return mrb_fixnum_value(i);
    return mrb_float_value(mrb, d);
  }
  const char* s = JS_ToCString(ctx, v);
  const mrb_value r = s ? mrb_str_new_cstr(mrb, s) : mrb_nil_value();
  if (s)
    JS_FreeCString(ctx, s);
  return r;
}

// Read the current JS exception as "message\n<stack>" (the stack pinpoints the
// file:line in the game's scripts, which is what makes iteration tractable).
std::string exception_detail(JSContext* ctx) {
  JSValue exc = JS_GetException(ctx);
  const char* msg = JS_ToCString(ctx, exc);
  std::string out = msg ? msg : "JavaScript exception";
  if (msg)
    JS_FreeCString(ctx, msg);
  JSValue stack = JS_GetPropertyStr(ctx, exc, "stack");
  if (!JS_IsUndefined(stack) && !JS_IsException(stack)) {
    const char* s = JS_ToCString(ctx, stack);
    if (s && *s) {
      out += '\n';
      out += s;
    }
    if (s)
      JS_FreeCString(ctx, s);
  }
  JS_FreeValue(ctx, stack);
  JS_FreeValue(ctx, exc);
  return out;
}

// Handle a JS_Eval/JS_Call result: raise RuntimeError (tagged with `what`) on a
// JS exception, otherwise marshal the value. Consumes `result`.
mrb_value complete_eval(mrb_state* mrb,
                        JSContext* ctx,
                        JSValue result,
                        const char* what) {
  if (JS_IsException(result)) {
    const std::string detail =
        std::string(what) + " failed: " + exception_detail(ctx);
    JS_FreeValue(ctx, result);
    mrb_raise(mrb, E_RUNTIME_ERROR, detail.c_str());
  }
  const mrb_value ret = js_to_mrb(mrb, ctx, result);
  JS_FreeValue(ctx, result);
  return ret;
}

// MV::JS.eval(source) -> evaluate JavaScript in the persistent host context and
// return its (scalar) result. State (globals, defined vars) persists across
// calls, as the MV engine expects.
mrb_value js_eval(mrb_state* mrb, mrb_value self) {
  const char* src;
  mrb_int len;
  mrb_get_args(mrb, "s", &src, &len);

  JSContext* ctx = host();
  if (!ctx)
    mrb_raise(mrb, E_RUNTIME_ERROR, "MV::JS: failed to create the JS host");

  JSValue result = JS_Eval(ctx, src, static_cast<size_t>(len), "<eval>",
                           JS_EVAL_TYPE_GLOBAL);
  return complete_eval(mrb, ctx, result, "MV::JS.eval");
}

// MV::JS.eval_file(path) -> read a script file and evaluate it in the host,
// using the path as the source name (so exceptions carry a useful location).
mrb_value js_eval_file(mrb_state* mrb, mrb_value self) {
  const char* path;
  mrb_int len;
  mrb_get_args(mrb, "s", &path, &len);
  const std::string p(path, len);

  std::string src;
  if (!read_file(p.c_str(), src))
    mrb_raise(
        mrb, E_RUNTIME_ERROR,
        (std::string("MV::JS.eval_file: cannot open '") + p + "'").c_str());

  JSContext* ctx = host();
  if (!ctx)
    mrb_raise(mrb, E_RUNTIME_ERROR, "MV::JS: failed to create the JS host");

  JSValue result =
      JS_Eval(ctx, src.data(), src.size(), p.c_str(), JS_EVAL_TYPE_GLOBAL);
  return complete_eval(mrb, ctx, result, "MV::JS.eval_file");
}

// MV::JS.pump(now_ms = 0) -> advance the host by one frame: fire due timers and
// the queued requestAnimationFrame callbacks (via __mv_runFrame), then drain
// the JS job queue (promise microtasks). Raises RuntimeError if a callback
// throws.
mrb_value js_pump(mrb_state* mrb, mrb_value self) {
  mrb_float now = 0;
  mrb_get_args(mrb, "|f", &now);

  JSContext* ctx = host();
  if (!ctx)
    mrb_raise(mrb, E_RUNTIME_ERROR, "MV::JS: failed to create the JS host");

  JSValue global = JS_GetGlobalObject(ctx);
  JSValue fn = JS_GetPropertyStr(ctx, global, "__mv_runFrame");
  JSValue arg = JS_NewFloat64(ctx, now);
  JSValue r = JS_Call(ctx, fn, global, 1, &arg);
  JS_FreeValue(ctx, arg);
  JS_FreeValue(ctx, fn);
  JS_FreeValue(ctx, global);

  std::string error;
  if (JS_IsException(r))
    error = "MV::JS.pump failed: " + exception_detail(ctx);
  JS_FreeValue(ctx, r);

  // Drain promise microtasks, unless a frame callback already errored.
  if (error.empty()) {
    JSContext* job_ctx;
    int status;
    while ((status = JS_ExecutePendingJob(g_rt, &job_ctx)) > 0) {
    }
    if (status < 0)
      error = "MV::JS.pump job failed: " + exception_detail(ctx);
  }

  if (!error.empty())
    mrb_raise(mrb, E_RUNTIME_ERROR, error.c_str());
  return mrb_nil_value();
}

// The handle of MV's on-screen canvas. PIXI's canvas renderer draws into its
// view (== Graphics._canvas); prefer the renderer's view and fall back to
// Graphics._canvas. Returns 0 before the renderer exists.
const char* kMainCanvasHandleExpr = R"MVJS(
(function () {
  try {
    if (typeof Graphics === 'undefined') return 0;
    var c = (Graphics._renderer && Graphics._renderer.view) || Graphics._canvas;
    return (c && c.__h) ? c.__h : 0;
  } catch (e) { return 0; }
})()
)MVJS";

// Copy an RGBA8 source (`src`, cw x ch; its last row first if `bottom_up`) onto
// an RGSS::Bitmap's ARGB8888 (B,G,R,A) buffer (`dst`, bw x bh), swapping R/B
// and clamping to the overlapping region, then mark the Bitmap dirty so the
// next Graphics.update repaints it. Shared by the MV Canvas2D present and the
// MZ WebGL present.
mrb_value present_rgba_onto_bitmap(mrb_state* mrb,
                                   mrb_value bmp,
                                   uint8_t* dst,
                                   int bw,
                                   int bh,
                                   const uint8_t* src,
                                   int cw,
                                   int ch,
                                   bool bottom_up) {
  const int w = std::min(bw, cw);
  const int h = std::min(bh, ch);
  for (int y = 0; y < h; ++y) {
    const int row = bottom_up ? ch - 1 - y : y;
    const uint8_t* s = src + static_cast<size_t>(row) * cw * 4;
    uint8_t* d = dst + static_cast<size_t>(y) * bw * 4;
    // Two pixels to a word: GCC's -O2 does not vectorize a loop by the pixel.
    const uint64_t low = 0x000000ff000000ffull;
    int x = 0;
    for (; x + 2 <= w; x += 2) {
      uint64_t p;
      std::memcpy(&p, s + static_cast<size_t>(x) * 4, 8);
      p = (p & ~(low | low << 16)) | (p >> 16 & low) | (p & low) << 16;
      std::memcpy(d + static_cast<size_t>(x) * 4, &p, 8);
    }
    if (x < w) {
      s += static_cast<size_t>(x) * 4;
      d += static_cast<size_t>(x) * 4;
      d[0] = s[2];  // B
      d[1] = s[1];  // G
      d[2] = s[0];  // R
      d[3] = s[3];  // A
    }
  }
  rgss::bitmap_mark_dirty(mrb, bmp);
  return mrb_true_value();
}

// MV::JS.present(bitmap, handle = nil) -> copy the MV canvas onto `bitmap`.
// With no handle, the on-screen canvas (Graphics' view) is resolved from the
// running game; an explicit handle is used as-is (for tests). Returns true if
// pixels were copied.
mrb_value js_present(mrb_state* mrb, mrb_value self) {
  mrb_value bmp;
  mrb_int handle = -1;
  mrb_get_args(mrb, "o|i", &bmp, &handle);

  int bw = 0, bh = 0;
  uint8_t* dst = rgss::bitmap_pixels(mrb, bmp, &bw, &bh);
  if (!dst)
    return mrb_false_value();

  JSContext* ctx = host();
  if (!ctx)
    return mrb_false_value();

  if (handle < 0) {
    JSValue r =
        JS_Eval(ctx, kMainCanvasHandleExpr, std::strlen(kMainCanvasHandleExpr),
                "<mv-present>", JS_EVAL_TYPE_GLOBAL);
    int32_t v = 0;
    if (!JS_IsException(r))
      JS_ToInt32(ctx, &v, r);
    JS_FreeValue(ctx, r);
    handle = v;
  }
  if (handle <= 0)
    return mrb_false_value();

  int cw = 0, ch = 0;
  const uint8_t* src = mv_canvas_pixels(static_cast<int>(handle), &cw, &ch);
  if (!src)
    return mrb_false_value();

  return present_rgba_onto_bitmap(mrb, bmp, dst, bw, bh, src, cw, ch, false);
}

// MV::JS.present_gl(bitmap, handle) -> copy the WebGL context `handle`'s frame
// (its FBO, read back top-down RGBA8) onto `bitmap`. The MZ path uses this to
// present PIXI v5's rendered frame on-screen, the way #present uses the
// Canvas2D canvas for MV. The handle is the WebGLRenderingContext's `.__gl` id.
mrb_value js_present_gl(mrb_state* mrb, mrb_value self) {
  mrb_value bmp;
  mrb_int handle = 0;
  mrb_get_args(mrb, "oi", &bmp, &handle);
  if (handle <= 0)
    return mrb_false_value();

  int bw = 0, bh = 0;
  uint8_t* dst = rgss::bitmap_pixels(mrb, bmp, &bw, &bh);
  if (!dst)
    return mrb_false_value();

  int cw = 0, ch = 0;
  const uint8_t* src =
      mv_webgl_pixels_bottom_up(static_cast<int>(handle), &cw, &ch);
  if (!src)
    return mrb_false_value();

  return present_rgba_onto_bitmap(mrb, bmp, dst, bw, bh, src, cw, ch, true);
}

// Standard base64 of a byte string (used for the log thumbnail below).
std::string base64_encode(const std::string& in) {
  static const char* t =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  out.reserve(((in.size() + 2) / 3) * 4);
  size_t i = 0;
  for (; i + 3 <= in.size(); i += 3) {
    const unsigned v = (static_cast<unsigned char>(in[i]) << 16) |
                       (static_cast<unsigned char>(in[i + 1]) << 8) |
                       static_cast<unsigned char>(in[i + 2]);
    out += t[(v >> 18) & 63];
    out += t[(v >> 12) & 63];
    out += t[(v >> 6) & 63];
    out += t[v & 63];
  }
  if (i < in.size()) {
    unsigned v = static_cast<unsigned char>(in[i]) << 16;
    if (i + 1 < in.size())
      v |= static_cast<unsigned char>(in[i + 1]) << 8;
    out += t[(v >> 18) & 63];
    out += t[(v >> 12) & 63];
    out += (i + 1 < in.size()) ? t[(v >> 6) & 63] : '=';
    out += '=';
  }
  return out;
}

// Append a std::string via the stb write callback.
void png_string_sink(void* ctx, void* data, int size) {
  static_cast<std::string*>(ctx)->append(static_cast<const char*>(data),
                                         static_cast<size_t>(size));
}

// Emit a small base64 PNG thumbnail of the frame to stderr, wrapped in markers,
// so the rendered output can be inspected straight from the CI log when the
// artifact host is blocked by egress policy. Only reached on the screenshot
// (CI/debug) path, so it never spams normal play.
void emit_log_thumbnail(const uint8_t* px, int w, int h) {
  const int tw = w > 128 ? 128 : w;
  const int th = w > 0 ? h * tw / w : h;
  if (tw <= 0 || th <= 0)
    return;
  std::vector<uint8_t> rgb(static_cast<size_t>(tw) * static_cast<size_t>(th) *
                           3);
  for (int y = 0; y < th; ++y) {
    const int sy = y * h / th;
    for (int x = 0; x < tw; ++x) {
      const int sx = x * w / tw;
      const uint8_t* s = px + (static_cast<size_t>(sy) * w + sx) * 4;
      uint8_t* d = rgb.data() + (static_cast<size_t>(y) * tw + x) * 3;
      d[0] = s[0];
      d[1] = s[1];
      d[2] = s[2];
    }
  }
  std::string png;
  if (!stbi_write_png_to_func(png_string_sink, &png, tw, th, 3, rgb.data(),
                              tw * 3))
    return;
  const std::string b64 = base64_encode(png);
  std::fprintf(stderr, "[MV-THUMB %dx%d]%s[/MV-THUMB]\n", tw, th, b64.c_str());
}

// Encode a straight RGBA8 frame (`px`, w x h) to a PNG at `path` and emit the
// log thumbnail beside it. Shared by the MV (canvas) and MZ (WebGL) screenshot
// entry points below. Returns false if the frame is empty or the file cannot be
// encoded/written.
bool write_frame_png(const std::string& path, const uint8_t* px, int w, int h) {
  if (!px || w <= 0 || h <= 0)
    return false;

  // Encode to memory (the only stb-write API available here), then write it
  // out. The sink appends each chunk to the string passed as its context.
  std::string png;
  if (!stbi_write_png_to_func(png_string_sink, &png, w, h, 4, px, w * 4))
    return false;

  std::FILE* f = std::fopen(path.c_str(), "wb");
  if (!f)
    return false;
  std::fwrite(png.data(), 1, png.size(), f);
  std::fclose(f);

  // Also emit a small base64 thumbnail to the log so the rendered frame can be
  // inspected from CI output alone — the uploaded artifact lives on a storage
  // host our egress policy blocks, so the log line is the only way to see it.
  emit_log_thumbnail(px, w, h);
  return true;
}

// MV::JS.screenshot(path) -> bool: encode the main canvas' current frame out
// to a PNG at `path`. Used to capture the rendered frame in CI so the visual
// output can be inspected. The canvas is straight RGBA8, which is exactly what
// stbi_write_png expects. Returns true on success.
mrb_value js_screenshot(mrb_state* mrb, mrb_value self) {
  const char* path;
  mrb_int len;
  mrb_get_args(mrb, "s", &path, &len);
  const std::string p(path, static_cast<size_t>(len));

  JSContext* ctx = host();
  if (!ctx)
    return mrb_false_value();

  JSValue r =
      JS_Eval(ctx, kMainCanvasHandleExpr, std::strlen(kMainCanvasHandleExpr),
              "<mv-screenshot>", JS_EVAL_TYPE_GLOBAL);
  int32_t handle = 0;
  if (!JS_IsException(r))
    JS_ToInt32(ctx, &handle, r);
  JS_FreeValue(ctx, r);
  if (handle <= 0)
    return mrb_false_value();

  int w = 0, h = 0;
  const uint8_t* px = mv_canvas_pixels(handle, &w, &h);
  return mrb_bool_value(write_frame_png(p, px, w, h));
}

// MV::JS.screenshot_gl(path, handle) -> bool: the same capture for a WebGL
// frame — MZ renders through PIXI v5 into the GLES2 backend's FBO rather than a
// 2D canvas, so its frame is read back from the context `handle` (a
// WebGLRenderingContext's `.__gl` id, as MV::JS.present_gl takes) instead of
// resolved from the canvas registry.
mrb_value js_screenshot_gl(mrb_state* mrb, mrb_value self) {
  const char* path;
  mrb_int len;
  mrb_int handle = 0;
  mrb_get_args(mrb, "si", &path, &len, &handle);
  if (handle <= 0)
    return mrb_false_value();

  int w = 0, h = 0;
  const uint8_t* px = mv_webgl_pixels(static_cast<int>(handle), &w, &h);
  return mrb_bool_value(
      write_frame_png(std::string(path, static_cast<size_t>(len)), px, w, h));
}

// Decode %XX percent-escapes. MV builds asset URLs with
// encodeURIComponent(filename) (see ImageManager.loadBitmap / AudioManager), so
// a "$Hero" character sheet is requested as "%24Hero.png", "!Door" as
// "%21Door.png", and a space as "%20" — none of which match the file on disk
// until decoded. Only well-formed %HH triples are decoded; a lone '%' or bad
// hex is passed through unchanged, so already-decoded paths are untouched.
std::string url_decode(const std::string& s) {
  auto hex = [](char c) -> int {
    if (c >= '0' && c <= '9')
      return c - '0';
    if (c >= 'a' && c <= 'f')
      return c - 'a' + 10;
    if (c >= 'A' && c <= 'F')
      return c - 'A' + 10;
    return -1;
  };
  std::string out;
  out.reserve(s.size());
  for (size_t i = 0; i < s.size(); ++i) {
    if (s[i] == '%' && i + 2 < s.size()) {
      const int h = hex(s[i + 1]), l = hex(s[i + 2]);
      if (h >= 0 && l >= 0) {
        out.push_back(static_cast<char>((h << 4) | l));
        i += 2;
        continue;
      }
    }
    out.push_back(s[i]);
  }
  return out;
}

// `dir`/`rest`, or when there is no such file the one that differs from it only
// in ASCII case, if there is one.
std::string existing_name(const std::string& dir, const std::string& rest) {
  const std::string exact = dir + "/" + rest;
  struct stat st;
  if (::stat(exact.c_str(), &st) == 0)
    return exact;
  std::string at = dir;
  size_t begin = 0;
  while (begin <= rest.size()) {
    const size_t end = std::min(rest.find('/', begin), rest.size());
    const std::string part = rest.substr(begin, end - begin);
    begin = end + 1;
    if (part.empty() || part == ".")
      continue;
    std::string next = at + "/" + part;
    if (::stat(next.c_str(), &st) != 0) {
      DIR* listing = ::opendir(at.c_str());
      if (!listing)
        return exact;
      bool found = false;
      while (const dirent* entry = ::readdir(listing)) {
        if (::strcasecmp(entry->d_name, part.c_str()) == 0) {
          next = at + "/" + entry->d_name;
          found = true;
          break;
        }
      }
      ::closedir(listing);
      if (!found)
        return exact;
    }
    at = next;
  }
  return at;
}

}  // namespace

// Root a game-relative path at the configured base dir. Declared in mvhost.hxx
// and shared with the Canvas2D image loader (mvcanvas.cxx). Kept at file scope
// (external linkage) so it can reach the anonymous-namespace `g_base_dir`.
std::string mv_resolve_path(const std::string& raw) {
  // MV percent-encodes asset filenames; decode before touching the filesystem.
  std::string p = url_decode(raw);
  if (!g_base_dir.empty() && p.compare(0, 6, "/game/") == 0)
    p.erase(0, 6);
  if (p.empty() || p[0] == '/' || g_base_dir.empty())
    return p;
  // Already rooted at the base dir (e.g. a path the Ruby side pre-joined)?
  if (p.size() > g_base_dir.size() &&
      p.compare(0, g_base_dir.size(), g_base_dir) == 0 &&
      p[g_base_dir.size()] == '/')
    return p;
  return existing_name(g_base_dir, p);
}

// MV::GL.smoke_test -> [r, g, b, a] (the rendered centre pixel) on success, or
// nil on failure. Drives the EGL GLES2 pipeline end to end (create context,
// compile PIXI-style ES 1.00 shaders, draw, read back) without any game engine,
// so CI can prove the WebGL backend (M6.3a) works on its runners.
mrb_value gl_smoke_test(mrb_state* mrb, mrb_value /*self*/) {
  uint8_t px[4] = {0, 0, 0, 0};
  if (!mvgl::smoke_test(px))
    return mrb_nil_value();
  mrb_value ary = mrb_ary_new_capa(mrb, 4);
  for (int i = 0; i < 4; ++i)
    mrb_ary_push(mrb, ary, mrb_fixnum_value(px[i]));
  return ary;
}

// MV::GL.available? -> whether the EGL/GLES2 backend was compiled in. False
// on Emscripten and where the EGL headers were absent at build time (e.g.
// darwin), where MV::GL.smoke_test is inert. True on the apt and nix builds.
mrb_value gl_available(mrb_state* mrb, mrb_value /*self*/) {
  return mrb_bool_value(mvgl::available());
}

// MV::Effekseer.smoke_test(path, width = 64, height = 64, warmup_frames = 20)
// -> the count of rendered pixels that differ from the clear colour (an
// Integer, possibly 0), or nil on failure (load error, GL context failure).
// See mvefk.hxx's own comment for exactly what this proves and does not.
mrb_value efk_smoke_test(mrb_state* mrb, mrb_value /*self*/) {
  const char* path;
  mrb_int len;
  mrb_int width = 64;
  mrb_int height = 64;
  mrb_int warmup_frames = 20;
  mrb_get_args(mrb, "s|iii", &path, &len, &width, &height, &warmup_frames);
  std::uint32_t lit = 0;
  if (!mvefk::smoke_test(std::string(path, static_cast<size_t>(len)).c_str(),
                         static_cast<int>(width), static_cast<int>(height),
                         static_cast<int>(warmup_frames), &lit))
    return mrb_nil_value();
  return mrb_fixnum_value(static_cast<mrb_int>(lit));
}

// MV::Effekseer.available? -> whether the native Effekseer backend was
// compiled in. False wherever MV::GL.available? is (Emscripten, a build
// missing the EGL/GLES headers) or GLES3 specifically is absent — see
// mvefk.hxx's own comment for why ES3, not just ES2, is required.
mrb_value efk_available(mrb_state* mrb, mrb_value /*self*/) {
  return mrb_bool_value(mvefk::available());
}

// MV::Font.unpack_woff(bytes) -> the bare sfnt bytes, or nil if `bytes` is a
// WOFF the unpacker (mvcanvas.cxx) rejects as malformed. A non-WOFF input is
// returned unchanged. See mv_font_unpack's comment (mvhost.hxx) for why this
// exists as its own binding rather than relying on the font loader MZ/MV
// projects boot through.
mrb_value font_unpack_woff(mrb_state* mrb, mrb_value /*self*/) {
  const char* p;
  mrb_int len;
  mrb_get_args(mrb, "s", &p, &len);
  std::string out;
  if (!mv_font_unpack(std::string(p, static_cast<size_t>(len)), out))
    return mrb_nil_value();
  return mrb_str_new(mrb, out.data(), out.size());
}

// MV::Font.smoke_test(bytes, codepoint, pixel) -> [width, height, ink] on
// success (a real stb_truetype rasterisation of `codepoint`, `ink` its count
// of non-zero coverage pixels), or nil if `bytes` does not parse as a font.
// `bytes` may be WOFF or a bare sfnt. See mv_font_smoke_test's comment.
mrb_value font_smoke_test(mrb_state* mrb, mrb_value /*self*/) {
  const char* p;
  mrb_int len;
  mrb_int codepoint = 'A';
  mrb_float pixel = 24;
  mrb_get_args(mrb, "s|if", &p, &len, &codepoint, &pixel);
  int gw = 0, gh = 0, ink = 0;
  if (!mv_font_smoke_test(std::string(p, static_cast<size_t>(len)),
                          static_cast<int>(codepoint), pixel, &gw, &gh, &ink))
    return mrb_nil_value();
  mrb_value ary = mrb_ary_new_capa(mrb, 3);
  mrb_ary_push(mrb, ary, mrb_fixnum_value(gw));
  mrb_ary_push(mrb, ary, mrb_fixnum_value(gh));
  mrb_ary_push(mrb, ary, mrb_fixnum_value(ink));
  return ary;
}

// MV::Font.preferred_filename=(name) -> name the exact file under the game's
// fonts/ dir that game_font() should load, ahead of the pre-existing
// first-.woff-seen fallback. See mv_font_set_preferred_filename's own comment
// (mvhost.hxx) for why this exists.
mrb_value font_set_preferred_filename(mrb_state* mrb, mrb_value /*self*/) {
  const char* p;
  mrb_int len;
  mrb_get_args(mrb, "s", &p, &len);
  mv_font_set_preferred_filename(std::string(p, static_cast<size_t>(len)));
  return mrb_nil_value();
}

// MV::Font.pick(dir, preferred = "") -> the path picked out of `dir` by the
// same selection logic font_dir_first_font uses (mv_font_pick_from_dir,
// mvcanvas.cxx), or nil if `dir` has nothing usable. Independent of both
// MV::Font.preferred_filename= and the game_font() cache, so tests can build
// a scratch directory of real files and check exactly which one wins.
mrb_value font_pick(mrb_state* mrb, mrb_value /*self*/) {
  const char* dir;
  mrb_int dir_len;
  const char* preferred = "";
  mrb_int preferred_len = 0;
  mrb_get_args(mrb, "s|s", &dir, &dir_len, &preferred, &preferred_len);
  const std::string picked = mv_font_pick_from_dir(
      std::string(dir, static_cast<size_t>(dir_len)),
      std::string(preferred, static_cast<size_t>(preferred_len)));
  if (picked.empty())
    return mrb_nil_value();
  return mrb_str_new(mrb, picked.data(), picked.size());
}

extern "C" void mrb_mruby_mvjs_gem_init(mrb_state* mrb) {
  RClass* mv = mrb_define_class(mrb, "MV", mrb->object_class);
  RClass* js = mrb_define_class_under(mrb, mv, "JS", mrb->object_class);
  mrb_define_class_method(mrb, js, "eval", js_eval, MRB_ARGS_REQ(1));
  mrb_define_class_method(mrb, js, "eval_file", js_eval_file, MRB_ARGS_REQ(1));
  mrb_define_class_method(mrb, js, "pump", js_pump, MRB_ARGS_OPT(1));
  mrb_define_class_method(mrb, js, "base_dir=", js_set_base_dir,
                          MRB_ARGS_REQ(1));
  mrb_define_class_method(mrb, js, "present", js_present, MRB_ARGS_ARG(1, 1));
  mrb_define_class_method(mrb, js, "present_gl", js_present_gl,
                          MRB_ARGS_REQ(2));
  mrb_define_class_method(mrb, js, "screenshot", js_screenshot,
                          MRB_ARGS_REQ(1));
  mrb_define_class_method(mrb, js, "screenshot_gl", js_screenshot_gl,
                          MRB_ARGS_REQ(2));

  // MV::GL — the off-screen GLES2 backend for the MZ WebGL path (M6.3a).
  RClass* gl = mrb_define_class_under(mrb, mv, "GL", mrb->object_class);
  mrb_define_class_method(mrb, gl, "smoke_test", gl_smoke_test,
                          MRB_ARGS_NONE());
  mrb_define_class_method(mrb, gl, "available?", gl_available, MRB_ARGS_NONE());

  // MV::Effekseer — the native particle renderer (see mvefk.hxx).
  RClass* efk = mrb_define_class_under(mrb, mv, "Effekseer", mrb->object_class);
  mrb_define_class_method(mrb, efk, "smoke_test", efk_smoke_test,
                          MRB_ARGS_ARG(1, 3));
  mrb_define_class_method(mrb, efk, "available?", efk_available,
                          MRB_ARGS_NONE());

  // MV::Font — CI coverage for the WOFF unpacker (mvcanvas.cxx) behind the
  // process-cached GameFont singleton.
  RClass* font = mrb_define_class_under(mrb, mv, "Font", mrb->object_class);
  mrb_define_class_method(mrb, font, "unpack_woff", font_unpack_woff,
                          MRB_ARGS_REQ(1));
  mrb_define_class_method(mrb, font, "smoke_test", font_smoke_test,
                          MRB_ARGS_ARG(1, 2));
  mrb_define_class_method(mrb, font,
                          "preferred_filename=", font_set_preferred_filename,
                          MRB_ARGS_REQ(1));
  mrb_define_class_method(mrb, font, "pick", font_pick, MRB_ARGS_ARG(1, 1));
}

extern "C" void mrb_mruby_mvjs_gem_final(mrb_state* mrb) {}
