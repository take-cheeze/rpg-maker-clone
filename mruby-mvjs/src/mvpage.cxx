// The page around an MV / MZ game, as far as its plugins see it: <script>
// elements that run, events that reach their listeners, and the NW.js modules
// behind require(). Installed after the canvas bridge, whose document it
// extends.
//
// The files a plugin may touch are the game's own: they appear under /game, and
// nothing outside it can be named.

#include <dirent.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include "mvhost.hxx"

// From mruby-rgss's input_bridge.cxx: a Windows virtual key's bits, 1 held, 2
// hit since last taken; -1 without a keyboard.
extern "C" int rgss_vkey(int vk, bool take);

namespace {

std::string path_argument(JSContext* ctx, JSValueConst value) {
  const char* s = JS_ToCString(ctx, value);
  if (!s)
    return {};
  std::string out = mv_resolve_path(s);
  JS_FreeCString(ctx, s);
  return out;
}

// __mv_runScript(path) -> run a script file as a <script> element would.
// Undefined when there is no such file, true otherwise; what the script throws
// is thrown.
JSValue js_run_script(JSContext* ctx,
                      JSValueConst,
                      int argc,
                      JSValueConst* argv) {
  if (argc < 1)
    return JS_UNDEFINED;
  const std::string path = path_argument(ctx, argv[0]);
  struct stat st;
  if (path.empty() || ::stat(path.c_str(), &st) != 0 || S_ISDIR(st.st_mode))
    return JS_UNDEFINED;
  std::FILE* f = std::fopen(path.c_str(), "rb");
  if (!f)
    return JS_UNDEFINED;
  std::string source;
  char buffer[4096];
  size_t n;
  while ((n = std::fread(buffer, 1, sizeof(buffer), f)) > 0)
    source.append(buffer, n);
  std::fclose(f);
  // A byte order mark is no part of the script.
  const size_t skip = source.compare(0, 3, "\xEF\xBB\xBF") == 0 ? 3 : 0;
  JSValue result = JS_Eval(ctx, source.c_str() + skip, source.size() - skip,
                           path.c_str(), JS_EVAL_TYPE_GLOBAL);
  if (JS_IsException(result))
    return result;
  JS_FreeValue(ctx, result);
  return JS_NewBool(ctx, 1);
}

// __mv_stat(path) -> [kind, size, mtime in ms], kind 1 for a file and 2 for a
// directory; undefined for neither.
JSValue js_stat(JSContext* ctx, JSValueConst, int argc, JSValueConst* argv) {
  struct stat st;
  if (argc < 1 || ::stat(path_argument(ctx, argv[0]).c_str(), &st) != 0)
    return JS_UNDEFINED;
  JSValue out = JS_NewArray(ctx);
  JS_SetPropertyUint32(ctx, out, 0,
                       JS_NewInt32(ctx, S_ISDIR(st.st_mode) ? 2 : 1));
  JS_SetPropertyUint32(ctx, out, 1,
                       JS_NewFloat64(ctx, static_cast<double>(st.st_size)));
  JS_SetPropertyUint32(
      ctx, out, 2, JS_NewFloat64(ctx, static_cast<double>(st.st_mtime) * 1000));
  return out;
}

// __mv_readDir(path) -> the names in it, sorted; undefined when it cannot be
// read.
JSValue js_read_dir(JSContext* ctx,
                    JSValueConst,
                    int argc,
                    JSValueConst* argv) {
  DIR* dir =
      argc < 1 ? nullptr : ::opendir(path_argument(ctx, argv[0]).c_str());
  if (!dir)
    return JS_UNDEFINED;
  std::vector<std::string> names;
  while (const dirent* entry = ::readdir(dir)) {
    const std::string name = entry->d_name;
    if (name != "." && name != "..")
      names.push_back(name);
  }
  ::closedir(dir);
  std::sort(names.begin(), names.end());
  JSValue out = JS_NewArray(ctx);
  for (size_t i = 0; i < names.size(); ++i)
    JS_SetPropertyUint32(
        ctx, out, static_cast<uint32_t>(i),
        JS_NewStringLen(ctx, names[i].data(), names[i].size()));
  return out;
}

// __mv_fileOp(op, path[, to]) -> true when it worked: "mkdir", "unlink",
// "rmdir" or "rename".
JSValue js_file_op(JSContext* ctx, JSValueConst, int argc, JSValueConst* argv) {
  if (argc < 2)
    return JS_NewBool(ctx, 0);
  const char* op_text = JS_ToCString(ctx, argv[0]);
  const std::string op = op_text ? op_text : "";
  if (op_text)
    JS_FreeCString(ctx, op_text);
  const std::string path = path_argument(ctx, argv[1]);
  int result = -1;
  if (op == "mkdir")
    result = ::mkdir(path.c_str(), 0755);
  else if (op == "unlink")
    result = ::unlink(path.c_str());
  else if (op == "rmdir")
    result = ::rmdir(path.c_str());
  else if (op == "rename" && argc > 2)
    result = ::rename(path.c_str(), path_argument(ctx, argv[2]).c_str());
  return JS_NewBool(ctx, result == 0);
}

// __mv_writeBytes(path, buffer, append) -> true when an ArrayBuffer's bytes
// were written.
JSValue js_write_bytes(JSContext* ctx,
                       JSValueConst,
                       int argc,
                       JSValueConst* argv) {
  if (argc < 3)
    return JS_NewBool(ctx, 0);
  size_t size = 0;
  const uint8_t* data = JS_GetArrayBuffer(ctx, &size, argv[1]);
  if (!data && size)
    return JS_NewBool(ctx, 0);
  std::FILE* f = std::fopen(path_argument(ctx, argv[0]).c_str(),
                            JS_ToBool(ctx, argv[2]) ? "ab" : "wb");
  if (!f)
    return JS_NewBool(ctx, 0);
  const bool ok = !size || std::fwrite(data, 1, size, f) == size;
  return JS_NewBool(ctx, (std::fclose(f) == 0) && ok);
}

// __mv_keys() -> [virtual key, bits, ...] for each key held or hit since the
// last call; undefined without a keyboard.
JSValue js_keys(JSContext* ctx, JSValueConst, int, JSValueConst*) {
  if (rgss_vkey(8, false) < 0)
    return JS_UNDEFINED;
  JSValue out = JS_NewArray(ctx);
  uint32_t n = 0;
  // From 160 on they are the left and right halves of Shift, Control and Alt,
  // which 16 to 18 already are.
  for (int vk = 1; vk < 256; ++vk) {
    if (vk >= 160 && vk <= 165)
      continue;
    const int bits = rgss_vkey(vk, true) & 3;
    if (!bits)
      continue;
    JS_SetPropertyUint32(ctx, out, n++, JS_NewInt32(ctx, vk));
    JS_SetPropertyUint32(ctx, out, n++, JS_NewInt32(ctx, bits));
  }
  return out;
}

const char* kEventsJs = R"MVJS(
(function (g) {
  'use strict';
  // QuickJS's own: read-only on every function, so a class with such a static field could not set it.
  ['fileName', 'lineNumber', 'columnNumber'].forEach(function (name) { delete Function.prototype[name]; });
  var doc = g.document;

  // --- events --------------------------------------------------------------
  function Event(type, init) {
    this.type = String(type);
    this.bubbles = false;
    this.cancelable = false;
    this.defaultPrevented = false;
    this.target = null;
    this.currentTarget = null;
    this.isTrusted = false;
    this.timeStamp = Date.now();
    for (var k in init || {}) this[k] = init[k];
  }
  Event.prototype.preventDefault = function () { this.defaultPrevented = true; };
  Event.prototype.stopPropagation = function () { this.__stopped = 1; };
  Event.prototype.stopImmediatePropagation = function () { this.__stopped = 2; };
  Event.prototype.initEvent = function (type, bubbles, cancelable) {
    this.type = String(type);
    this.bubbles = !!bubbles;
    this.cancelable = !!cancelable;
  };
  Event.prototype.initCustomEvent = function (type, bubbles, cancelable, detail) {
    this.initEvent(type, bubbles, cancelable);
    this.detail = detail;
  };
  Event.prototype.getModifierState = function (key) {
    return !!this[{ Shift: 'shiftKey', Control: 'ctrlKey', Alt: 'altKey' }[key]];
  };
  g.Event = Event;
  ['CustomEvent', 'UIEvent', 'KeyboardEvent', 'MouseEvent', 'WheelEvent', 'PointerEvent', 'TouchEvent', 'FocusEvent',
   'ErrorEvent', 'InputEvent'].forEach(function (name) {
    g[name] = function (type, init) { Event.call(this, type, init); };
    g[name].prototype = Object.create(Event.prototype);
    g[name].prototype.constructor = g[name];
  });

  function add(type, listener, options) {
    if (!listener) return;
    var all = this.__listeners || (this.__listeners = {});
    var list = all[type] || (all[type] = []);
    for (var i = 0; i < list.length; i++) if (list[i].call === listener) return;
    list.push({ call: listener, once: !!(options && options.once) });
  }
  function remove(type, listener) {
    var list = this.__listeners && this.__listeners[type];
    if (!list) return;
    this.__listeners[type] = list.filter(function (l) { return l.call !== listener; });
  }
  function deliver(target, event) {
    event.currentTarget = target;
    var list = ((target.__listeners && target.__listeners[event.type]) || []).slice();
    var own = target['on' + event.type];
    if (typeof own === 'function') list.push({ call: own });
    for (var i = 0; i < list.length && event.__stopped !== 2; i++) {
      if (list[i].once) remove.call(target, event.type, list[i].call);
      // A listener that throws is reported and the others still run, as in a browser.
      try {
        if (typeof list[i].call === 'function') list[i].call.call(target, event);
        else list[i].call.handleEvent(event);
      } catch (e) {
        g.console.error('[page] ' + event.type + ' listener: ' + (e && e.message) + '\n' + ((e && e.stack) || ''));
      }
    }
  }
  function dispatch(event) {
    event.target = event.srcElement = this;
    event.__stopped = 0;
    for (var at = this; at; at = event.bubbles ? at.parentNode || (at === doc ? g : null) : null) {
      deliver(at, event);
      if (event.__stopped) break;
    }
    return !event.defaultPrevented;
  }
  function listens(target, type) {
    return !!(target.__listeners && target.__listeners[type] && target.__listeners[type].length);
  }
  g.addEventListener = add;
  g.removeEventListener = remove;
  g.dispatchEvent = dispatch;
  doc.addEventListener = add;
  doc.removeEventListener = remove;
  doc.dispatchEvent = dispatch;
  doc.createEvent = function () { return new Event(''); };

  // --- elements ------------------------------------------------------------
  function attach(parent, child, before) {
    if (!child || typeof child !== 'object') throw new TypeError('appendChild: not a node');
    if (child.parentNode && child.parentNode.childNodes) detach(child.parentNode, child);
    var at = before ? parent.childNodes.indexOf(before) : -1;
    parent.childNodes.splice(at < 0 ? parent.childNodes.length : at, 0, child);
    child.parentNode = parent;
    if (child.__script && !child.__started) queueScript(child);
    return child;
  }
  function detach(parent, child) {
    var at = parent.childNodes.indexOf(child);
    if (at >= 0) parent.childNodes.splice(at, 1);
    child.parentNode = null;
    return child;
  }
  function walk(node, visit) {
    for (var i = 0; i < node.childNodes.length; i++) {
      visit(node.childNodes[i]);
      if (node.childNodes[i].childNodes) walk(node.childNodes[i], visit);
    }
  }
  function matches(el, selector) {
    // #id, .class, tag, and a tag with either; what a plugin asks its own elements by.
    var m = /^([\w-]*|\*)(?:#([\w-]+))?((?:\.[\w-]+)*)$/.exec(selector.trim());
    if (!m || !m[0]) return false;
    if (m[1] && m[1] !== '*' && el.tagName !== m[1].toUpperCase()) return false;
    if (m[2] && el.id !== m[2]) return false;
    var classes = ' ' + (el.className || '') + ' ';
    return m[3].split('.').every(function (c) { return !c || classes.indexOf(' ' + c + ' ') >= 0; });
  }
  function find(root, test) {
    var out = [];
    walk(root, function (el) { if (el.tagName && test(el)) out.push(el); });
    return out;
  }
  function select(root, selector) {
    var parts = String(selector).split(',');
    return find(root, function (el) { return parts.some(function (s) { return matches(el, s); }); });
  }
  var methods = {
    addEventListener: add,
    removeEventListener: remove,
    dispatchEvent: dispatch,
    appendChild: function (c) { return attach(this, c); },
    insertBefore: function (c, before) { return attach(this, c, before); },
    removeChild: function (c) { return detach(this, c); },
    append: function () { for (var i = 0; i < arguments.length; i++) attach(this, arguments[i]); },
    prepend: function (c) { attach(this, c, this.childNodes[0]); },
    remove: function () { if (this.parentNode) detach(this.parentNode, this); },
    contains: function (el) { for (; el; el = el.parentNode) if (el === this) return true; return false; },
    setAttribute: function (k, v) {
      (this.__attributes || (this.__attributes = {}))[k] = String(v);
      if (k === 'class') this.className = String(v);
      else if (k === 'id' || k === 'src' || k === 'type') this[k] = String(v);
    },
    getAttribute: function (k) {
      if (this.__attributes && k in this.__attributes) return this.__attributes[k];
      if ((k === 'id' || k === 'src') && this[k]) return this[k];
      return null;
    },
    hasAttribute: function (k) { return this.getAttribute(k) !== null; },
    removeAttribute: function (k) { if (this.__attributes) delete this.__attributes[k]; },
    querySelector: function (s) { return select(this, s)[0] || null; },
    querySelectorAll: function (s) { return select(this, s); },
    getElementsByTagName: function (t) { return select(this, t); },
    getElementsByClassName: function (c) { return select(this, '.' + c); },
    click: function () { this.dispatchEvent(new g.MouseEvent('click', { bubbles: true, button: 0 })); },
  };
  var media = {
    play: function () { return Promise.resolve(); },
    pause: function () {},
    load: function () {},
    canPlayType: function () { return ''; },
  };
  function upgrade(el, tag) {
    el.childNodes = [];
    el.children = el.childNodes;
    el.parentNode = null;
    el.tagName = el.nodeName = tag.toUpperCase();
    el.nodeType = 1;
    el.ownerDocument = doc;
    el.offsetLeft = el.offsetTop = el.scrollLeft = el.scrollTop = 0;
    for (var k in methods) el[k] = methods[k];
    if (tag === 'video' || tag === 'audio') {
      for (var m in media) el[m] = media[m];
      el.paused = true;
      el.volume = 1;
      el.duration = el.currentTime = 0;
    }
    if (tag === 'script') el.__script = true;
    return el;
  }
  var createElement = doc.createElement;
  doc.createElement = function (tag) {
    tag = String(tag).toLowerCase();
    if (tag === 'img') return new g.Image();
    return upgrade(createElement.call(doc, tag), tag);
  };
  doc.createElementNS = function (ns, tag) { return doc.createElement(tag); };
  doc.createDocumentFragment = function () { return doc.createElement('fragment'); };
  upgrade(doc.documentElement, 'html');
  upgrade(doc.head, 'head');
  upgrade(doc.body, 'body');
  doc.childNodes = [doc.documentElement];
  doc.documentElement.parentNode = doc;
  attach(doc.documentElement, doc.head);
  attach(doc.documentElement, doc.body);
  doc.getElementById = function (id) { return find(doc, function (el) { return el.id === String(id); })[0] || null; };
  doc.querySelector = function (s) { return select(doc, s)[0] || null; };
  doc.querySelectorAll = function (s) { return select(doc, s); };
  doc.getElementsByName = function (n) { return find(doc, function (el) { return el.name === n; }); };
  doc.getElementsByClassName = function (c) { return select(doc, '.' + c); };
  // The engines read the last <script>'s src to test that files can be read; the canvas bridge's answer names one that is
  // always there.
  var tagged = doc.getElementsByTagName;
  doc.getElementsByTagName = function (tag) {
    var list = select(doc, tag);
    return String(tag).toLowerCase() === 'script' ? list.concat(tagged.call(doc, tag)) : list;
  };
  doc.write = doc.writeln = function () {};
  doc.hasFocus = function () { return true; };
  doc.execCommand = function () { return false; };
  doc.readyState = 'loading';
  doc.hidden = false;
  doc.visibilityState = 'visible';
  doc.nodeType = 9;
  doc.defaultView = g;
  doc.currentScript = null;
  doc.fullscreenElement = null;
  ['clientWidth', 'scrollWidth', 'offsetWidth'].forEach(function (k) {
    doc.body[k] = doc.documentElement[k] = g.innerWidth;
  });
  ['clientHeight', 'scrollHeight', 'offsetHeight'].forEach(function (k) {
    doc.body[k] = doc.documentElement[k] = g.innerHeight;
  });

  // --- scripts -------------------------------------------------------------
  // An inserted <script src> runs after the script that inserted it, in order of insertion; one with text runs at once.
  var queue = [];
  function report(what, e) {
    g.console.error('[page] ' + what + ': ' + (e && e.message !== undefined ? e.name + ': ' + e.message : e) + '\n' +
                    ((e && e.stack) || ''));
  }
  function queueScript(el) {
    var type = el.type || '';
    if (type && !/javascript|ecmascript/i.test(type)) return;
    if (el.src) {
      el.__started = true;
      queue.push(el);
      return;
    }
    var text = el.text || el.textContent || el.innerHTML;
    if (!text) return;
    el.__started = true;
    run(el, function () { (0, eval)(text); });
  }
  function run(el, body) {
    var before = doc.currentScript;
    doc.currentScript = el;
    try { body(); } catch (e) { report(el.src || 'inline script', e); }
    doc.currentScript = before;
  }
  g.__mv_scriptsPending = function () { return queue.length > 0; };
  g.__mv_runScripts = function () {
    while (queue.length) {
      var el = queue.shift();
      var found = false;
      run(el, function () {
        found = true;
        found = g.__mv_runScript(el.src) !== undefined;
      });
      if (!found) g.console.error('[page] no such script: ' + el.src);
      deliver(el, Object.assign(new Event(found ? 'load' : 'error'), { target: el }));
    }
  };
  // Every script is in: what a page announces then.
  g.__mv_pageLoaded = function () {
    doc.readyState = 'interactive';
    doc.dispatchEvent(new Event('DOMContentLoaded', { bubbles: true }));
    doc.readyState = 'complete';
    g.dispatchEvent(new Event('load'));
  };
  var runFrame = g.__mv_runFrame;
  g.__mv_runFrame = function (now) {
    if (queue.length) g.__mv_runScripts();
    return runFrame(now);
  };

  // --- keyboard and pointer --------------------------------------------------
  var KEYS = { 8: 'Backspace', 9: 'Tab', 13: 'Enter', 16: 'Shift', 17: 'Control', 18: 'Alt', 19: 'Pause',
               20: 'CapsLock', 27: 'Escape', 32: ' ', 33: 'PageUp', 34: 'PageDown', 35: 'End', 36: 'Home',
               37: 'ArrowLeft', 38: 'ArrowUp', 39: 'ArrowRight', 40: 'ArrowDown', 44: 'PrintScreen', 45: 'Insert',
               46: 'Delete', 91: 'Meta', 92: 'Meta', 93: 'ContextMenu', 144: 'NumLock', 145: 'ScrollLock' };
  var CODES = { 16: 'ShiftLeft', 17: 'ControlLeft', 18: 'AltLeft', 32: 'Space', 91: 'MetaLeft', 92: 'MetaRight' };
  var SIGNS = { 186: [';', ':', 'Semicolon'], 187: ['=', '+', 'Equal'], 188: [',', '<', 'Comma'],
                189: ['-', '_', 'Minus'], 190: ['.', '>', 'Period'], 191: ['/', '?', 'Slash'],
                192: ['`', '~', 'Backquote'], 219: ['[', '{', 'BracketLeft'], 220: ['\\', '|', 'Backslash'],
                221: [']', '}', 'BracketRight'], 222: ["'", '"', 'Quote'] };
  var PAD = { 106: ['*', 'Multiply'], 107: ['+', 'Add'], 109: ['-', 'Subtract'], 110: ['.', 'Decimal'],
              111: ['/', 'Divide'] };
  // A key's name and place on a US keyboard, which is all a virtual key says.
  function keyOf(vk, shift) {
    if (vk >= 65 && vk <= 90) {
      var letter = String.fromCharCode(vk);
      return [shift ? letter : letter.toLowerCase(), 'Key' + letter];
    }
    if (vk >= 48 && vk <= 57) return [(shift ? ')!@#$%^&*(' : '0123456789')[vk - 48], 'Digit' + (vk - 48)];
    if (vk >= 96 && vk <= 105) return [String(vk - 96), 'Numpad' + (vk - 96)];
    if (vk >= 112 && vk <= 135) return ['F' + (vk - 111), 'F' + (vk - 111)];
    if (PAD[vk]) return [PAD[vk][0], 'Numpad' + PAD[vk][1]];
    if (SIGNS[vk]) return [SIGNS[vk][shift ? 1 : 0], SIGNS[vk][2]];
    return [KEYS[vk] || 'Unidentified', CODES[vk] || KEYS[vk] || ''];
  }
  var held = {};
  var mouse = { x: -1, y: -1, buttons: {} };
  function modifiers(init) {
    init.shiftKey = !!held[16];
    init.ctrlKey = !!held[17];
    init.altKey = !!held[18];
    init.metaKey = !!(held[91] || held[92]);
    init.bubbles = init.cancelable = init.isTrusted = true;
    init.view = g;
    return init;
  }
  function focus() {
    var at = doc.activeElement;
    return at && at.parentNode ? at : doc.body;
  }
  function keyEvent(type, vk) {
    var name = keyOf(vk, held[16]);
    focus().dispatchEvent(new g.KeyboardEvent(type, modifiers({
      keyCode: vk, which: vk, charCode: 0, key: name[0], code: name[1], repeat: false, location: 0 })));
  }
  function mouseEvent(type, button, more) {
    // The pointer comes in the game's own pixels; the page's are those the engine scales back.
    var scale = (typeof Graphics !== 'undefined' && Graphics._realScale) || 1;
    var x = mouse.x * scale, y = mouse.y * scale;
    var buttons = (mouse.buttons[0] ? 1 : 0) | (mouse.buttons[2] ? 2 : 0) | (mouse.buttons[1] ? 4 : 0);
    var init = { button: button, which: button + 1, buttons: buttons, pageX: x, pageY: y, clientX: x, clientY: y,
                 screenX: x, screenY: y, offsetX: x, offsetY: y, x: x, y: y, movementX: 0, movementY: 0 };
    for (var k in more || {}) init[k] = more[k];
    var on = (typeof Graphics !== 'undefined' && Graphics._canvas) || null;
    if (!on || !on.parentNode) on = doc.body;
    on.dispatchEvent(new (type === 'wheel' ? g.WheelEvent : g.MouseEvent)(type, modifiers(init)));
  }
  // The names of the buttons the engine itself holds (a pad, touch), and whether they are to be ignored because they
  // only repeat keys the game has just been told of.
  var pad = [];
  var echo = false;
  g.__mv_input = function (buttons, x, y, left, wheel) {
    var state = typeof Input !== 'undefined' && Input._currentState;
    var i, vk;
    if (state) for (i = 0; i < pad.length; i++) state[pad[i]] = false;
    pad = [];
    var keys = g.__mv_keys() || [];
    var now = {};
    var clicks = { 1: left, 2: false, 4: false };
    for (i = 0; i < keys.length; i += 2) {
      vk = keys[i];
      if (vk <= 6) {
        if (vk === 2 || vk === 4) clicks[vk] = (keys[i + 1] & 1) !== 0;
        continue;
      }
      // A key hit and let go within one frame is still down for one.
      if ((keys[i + 1] & 1) || !held[vk]) now[vk] = true;
      if (!held[vk]) {
        held[vk] = true;
        keyEvent('keydown', vk);
      }
    }
    var any = false;
    for (vk in held) {
      if (now[vk]) { any = true; continue; }
      delete held[vk];
      keyEvent('keyup', Number(vk));
      echo = true;
    }
    if (any) echo = true;
    else if (echo && !buttons.length) echo = false;
    if (!echo && state) {
      for (var k in state) state[k] = false;
      for (i = 0; i < buttons.length; i++) state[buttons[i]] = true;
      pad = buttons;
    }
    if (!listens(doc, 'mousedown')) return false;
    if (x !== mouse.x || y !== mouse.y) {
      mouse.x = x;
      mouse.y = y;
      mouseEvent('mousemove', 0);
    }
    [[1, 0], [4, 1], [2, 2]].forEach(function (b) {
      var was = !!mouse.buttons[b[1]];
      var is = !!clicks[b[0]];
      if (was === is) return;
      mouse.buttons[b[1]] = is;
      mouseEvent(is ? 'mousedown' : 'mouseup', b[1]);
      if (!is) mouseEvent(b[1] === 0 ? 'click' : b[1] === 2 ? 'contextmenu' : 'auxclick', b[1]);
    });
    if (wheel) mouseEvent('wheel', 0, { deltaX: 0, deltaY: -100 * wheel, deltaZ: 0, deltaMode: 0 });
    return true;
  };

  // --- the rest of the window ------------------------------------------------
  g.close = function () { g.__mv_closed = true; };
  g.__mv_closed = false;
  ['open', 'moveBy', 'moveTo', 'resizeBy', 'resizeTo', 'scroll', 'scrollBy', 'stop', 'print'].forEach(function (name) {
    g[name] = g[name] || function () { return null; };
  });
  g.alert = g.alert || function (text) { g.console.log('[alert] ' + text); };
  g.confirm = g.confirm || function () { return false; };
  g.prompt = g.prompt || function () { return null; };
  g.outerWidth = g.innerWidth;
  g.outerHeight = g.innerHeight;
  g.screenX = g.screenY = g.screenLeft = g.screenTop = g.pageXOffset = g.pageYOffset = 0;
  g.screen = g.screen || { width: 1920, height: 1080, availWidth: 1920, availHeight: 1080, colorDepth: 24,
                           pixelDepth: 24 };
  g.location.pathname = g.location.pathname || '/game/index.html';
  g.location.host = g.location.hostname = g.location.port = '';
  g.location.origin = 'app://';
  // A plugin gives the game its options (?test&showfps) by loading the page
  // again with them. The game reads them after the plugins, so they just change.
  g.location.replace = g.location.assign = function (url) {
    if (/^\?/.test(url)) g.location.search = String(url);
  };
  g.history = g.history || { length: 1, pushState: function () {}, replaceState: function () {}, back: function () {} };
  g.navigator.onLine = false;
  g.navigator.languages = [g.navigator.language];
  g.navigator.vibrate = function () { return false; };
  g.navigator.getGamepads = g.navigator.getGamepads || function () { return []; };
  g.getComputedStyle = g.getComputedStyle || function (el) {
    var style = Object.create((el && el.style) || {});
    style.getPropertyValue = function (k) { return style[k] || ''; };
    return style;
  };
  g.matchMedia = g.matchMedia || function (query) {
    return { matches: false, media: query, addListener: function () {}, removeListener: function () {},
             addEventListener: function () {}, removeEventListener: function () {} };
  };
  g.sessionStorage = g.sessionStorage || (function () {
    var all = {};
    return { getItem: function (k) { return k in all ? all[k] : null; }, setItem: function (k, v) { all[k] = String(v); },
             removeItem: function (k) { delete all[k]; }, clear: function () { all = {}; } };
  })();
  function Observer() {}
  Observer.prototype.observe = Observer.prototype.disconnect = Observer.prototype.unobserve = function () {};
  Observer.prototype.takeRecords = function () { return []; };
  ['MutationObserver', 'ResizeObserver', 'IntersectionObserver'].forEach(function (n) { g[n] = g[n] || Observer; });
  g.HTMLElement = g.HTMLElement || function HTMLElement() {};
  g.Audio = g.Audio || function (src) {
    var el = doc.createElement('audio');
    el.src = src || '';
    return el;
  };

  // --- text and bytes --------------------------------------------------------
  function encode(text) {
    text = unescape(encodeURIComponent(String(text)));
    var out = new Uint8Array(text.length);
    for (var i = 0; i < text.length; i++) out[i] = text.charCodeAt(i);
    return out;
  }
  function decode(bytes) {
    var out = '';
    for (var i = 0; i < bytes.length;) {
      var b = bytes[i++];
      var more = b < 0x80 ? 0 : b >= 0xc2 && b < 0xe0 ? 1 : b >= 0xe0 && b < 0xf0 ? 2 : b >= 0xf0 && b < 0xf5 ? 3 : -1;
      var c = more < 0 ? 0xfffd : more ? b & (0x3f >> more) : b;
      for (; more > 0; more--) {
        if ((bytes[i] & 0xc0) !== 0x80) { c = 0xfffd; break; }
        c = (c << 6) | (bytes[i++] & 0x3f);
      }
      out += String.fromCodePoint(c > 0x10ffff ? 0xfffd : c);
    }
    return out;
  }
  function view(data) {
    if (data instanceof ArrayBuffer) return new Uint8Array(data);
    if (data && data.buffer instanceof ArrayBuffer) return new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
    if (data && data.__mvBlobBytes) return data.__mvBlobBytes;
    return encode(data);
  }
  if (!g.TextEncoder) {
    g.TextEncoder = function () { this.encoding = 'utf-8'; };
    g.TextEncoder.prototype.encode = function (s) { return encode(s === undefined ? '' : s); };
  }
  if (!g.TextDecoder) {
    g.TextDecoder = function () { this.encoding = 'utf-8'; };
    g.TextDecoder.prototype.decode = function (b) {
      var bytes = b === undefined ? new Uint8Array(0) : view(b);
      return decode(bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf ? bytes.subarray(3) : bytes);
    };
  }
  var DIGITS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  function toBase64(bytes) {
    var out = '';
    for (var i = 0; i < bytes.length; i += 3) {
      var n = (bytes[i] << 16) | ((bytes[i + 1] || 0) << 8) | (bytes[i + 2] || 0);
      out += DIGITS[n >> 18] + DIGITS[(n >> 12) & 63] + (i + 1 < bytes.length ? DIGITS[(n >> 6) & 63] : '=') +
             (i + 2 < bytes.length ? DIGITS[n & 63] : '=');
    }
    return out;
  }
  function fromBase64(text) {
    text = String(text).replace(/-/g, '+').replace(/_/g, '/').replace(/[^A-Za-z0-9+\/]/g, '');
    var out = new Uint8Array((text.length * 3) >> 2);
    for (var i = 0, n = 0, bits = 0, at = 0; i < text.length; i++) {
      n = ((n << 6) | DIGITS.indexOf(text[i])) & 0xffffff;
      bits += 6;
      if (bits >= 8) { bits -= 8; out[at++] = (n >> bits) & 255; }
    }
    return out;
  }
  function latin1(bytes) {
    var out = '';
    for (var i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
    return out;
  }
  g.btoa = g.btoa || function (s) {
    s = String(s);
    var bytes = new Uint8Array(s.length);
    for (var i = 0; i < s.length; i++) bytes[i] = s.charCodeAt(i);
    return toBase64(bytes);
  };
  g.atob = g.atob || function (s) { return latin1(fromBase64(s)); };
  g.FileReader = g.FileReader || (function () {
    function FileReader() { this.result = null; this.onload = this.onloadend = this.onerror = null; }
    function reads(as) {
      return function (blob) {
        var self = this;
        g.setTimeout(function () {
          self.result = as(view(blob), blob);
          deliver(self, Object.assign(new Event('load'), { target: self }));
          deliver(self, Object.assign(new Event('loadend'), { target: self }));
        }, 0);
      };
    }
    FileReader.prototype.addEventListener = add;
    FileReader.prototype.removeEventListener = remove;
    FileReader.prototype.readAsText = reads(decode);
    FileReader.prototype.readAsArrayBuffer = reads(function (b) { return b.slice().buffer; });
    FileReader.prototype.readAsDataURL = reads(function (b, blob) {
      return 'data:' + (blob.type || 'application/octet-stream') + ';base64,' + toBase64(b);
    });
    return FileReader;
  })();
  // Files only: the network is not there.
  g.fetch = g.fetch || function (url) {
    return new Promise(function (resolve, reject) {
      var xhr = new g.XMLHttpRequest();
      xhr.open('GET', String((url && url.url) || url));
      xhr.responseType = 'arraybuffer';
      xhr.onload = function () {
        var buffer = xhr.response;
        resolve({ ok: true, status: 200, statusText: 'OK', url: String(url),
                  headers: { get: function () { return null; } },
                  text: function () { return Promise.resolve(decode(new Uint8Array(buffer))); },
                  json: function () { return Promise.resolve(JSON.parse(decode(new Uint8Array(buffer)))); },
                  arrayBuffer: function () { return Promise.resolve(buffer); },
                  blob: function () { return Promise.resolve(new g.Blob([buffer])); } });
      };
      xhr.onerror = function () { reject(new TypeError('Failed to fetch ' + url)); };
      xhr.send();
    });
  };
  g.__mv_text = { encode: encode, decode: decode, view: view, toBase64: toBase64, fromBase64: fromBase64,
                  latin1: latin1 };
})(globalThis);
)MVJS";

const char* kNodeJs = R"MVJS(
(function (g) {
  'use strict';
  var text = g.__mv_text;
  delete g.__mv_text;
  var ROOT = '/game';

  function EventEmitter() {}
  EventEmitter.prototype.on = EventEmitter.prototype.addListener = function (type, fn) {
    this.__on = this.__on || {};
    (this.__on[type] = this.__on[type] || []).push(fn);
    return this;
  };
  EventEmitter.prototype.once = function (type, fn) {
    var self = this;
    return this.on(type, function once() { self.removeListener(type, once); fn.apply(self, arguments); });
  };
  EventEmitter.prototype.removeListener = EventEmitter.prototype.off = function (type, fn) {
    if (this.__on && this.__on[type]) this.__on[type] = this.__on[type].filter(function (f) { return f !== fn; });
    return this;
  };
  EventEmitter.prototype.removeAllListeners = function (type) {
    if (type === undefined) this.__on = {};
    else if (this.__on) delete this.__on[type];
    return this;
  };
  EventEmitter.prototype.emit = function (type) {
    var args = Array.prototype.slice.call(arguments, 1);
    var list = ((this.__on && this.__on[type]) || []).slice();
    for (var i = 0; i < list.length; i++) list[i].apply(this, args);
    return list.length > 0;
  };
  EventEmitter.EventEmitter = EventEmitter;

  // --- Buffer --------------------------------------------------------------
  class Buffer extends Uint8Array {
    static from(data, encoding) {
      var bytes;
      if (typeof data !== 'string') bytes = Array.isArray(data) ? data : text.view(data);
      else if (encoding === 'base64') bytes = text.fromBase64(data);
      else if (encoding === 'hex') bytes = (data.match(/../g) || []).map(function (h) { return parseInt(h, 16); });
      else if (encoding === 'binary' || encoding === 'latin1') {
        bytes = Array.prototype.map.call(data, function (c) { return c.charCodeAt(0) & 255; });
      } else bytes = text.encode(data);
      var out = new Buffer(bytes.length);
      out.set(bytes);
      return out;
    }
    static alloc(size, fill) { return new Buffer(size).fill(fill || 0); }
    static isBuffer(b) { return b instanceof Buffer; }
    static byteLength(s, encoding) { return Buffer.from(s, encoding).length; }
    static concat(list) {
      var out = new Buffer(list.reduce(function (n, b) { return n + b.length; }, 0));
      list.reduce(function (at, b) { out.set(b, at); return at + b.length; }, 0);
      return out;
    }
    toString(encoding) {
      if (encoding === 'base64') return text.toBase64(this);
      if (encoding === 'hex') {
        return Array.prototype.map.call(this, function (b) { return (b < 16 ? '0' : '') + b.toString(16); }).join('');
      }
      return encoding === 'binary' || encoding === 'latin1' ? text.latin1(this) : text.decode(this);
    }
  }
  Buffer.allocUnsafe = Buffer.alloc;

  // --- path ----------------------------------------------------------------
  function normalize(p) {
    p = String(p).replace(/\\/g, '/');
    var absolute = p[0] === '/';
    var out = [];
    p.split('/').forEach(function (part) {
      if (!part || part === '.') return;
      if (part !== '..') out.push(part);
      else if (out.length && out[out.length - 1] !== '..') out.pop();
      else if (!absolute) out.push('..');
    });
    var s = (absolute ? '/' : '') + out.join('/');
    return (s || '.') + (s && s !== '/' && /\/$/.test(p) ? '/' : '');
  }
  function trimmed(p) { p = String(p).replace(/\\/g, '/'); return p.length > 1 ? p.replace(/\/+$/, '') : p; }
  var path = {
    sep: '/',
    delimiter: ':',
    normalize: normalize,
    isAbsolute: function (p) { return String(p)[0] === '/'; },
    join: function () {
      return normalize(Array.prototype.filter.call(arguments, function (p) { return p !== ''; }).join('/'));
    },
    resolve: function () {
      var at = ROOT;
      for (var i = 0; i < arguments.length; i++) {
        var p = String(arguments[i]);
        if (p) at = p[0] === '/' ? p : at + '/' + p;
      }
      return trimmed(normalize(at));
    },
    dirname: function (p) {
      p = trimmed(p);
      var i = p.lastIndexOf('/');
      return i > 0 ? p.slice(0, i) : i === 0 ? '/' : '.';
    },
    basename: function (p, ext) {
      p = trimmed(p);
      p = p.slice(p.lastIndexOf('/') + 1);
      return ext && p !== ext && p.slice(-ext.length) === ext ? p.slice(0, -ext.length) : p;
    },
    extname: function (p) {
      p = path.basename(p);
      var i = p.lastIndexOf('.');
      return i > 0 ? p.slice(i) : '';
    },
    relative: function (from, to) {
      from = path.resolve(from).split('/');
      to = path.resolve(to).split('/');
      while (from.length && to.length && from[0] === to[0]) { from.shift(); to.shift(); }
      return from.map(function () { return '..'; }).concat(to).join('/');
    },
    parse: function (p) {
      var ext = path.extname(p), base = path.basename(p);
      return { root: p[0] === '/' ? '/' : '', dir: path.dirname(p), base: base, ext: ext, name: path.basename(p, ext) };
    },
    format: function (o) { return (o.dir ? o.dir + '/' : o.root || '') + (o.base || (o.name || '') + (o.ext || '')); },
  };
  path.posix = path.win32 = path;

  // --- fs ------------------------------------------------------------------
  function failure(code, call, p) {
    var words = { ENOENT: 'no such file or directory', EACCES: 'permission denied', EEXIST: 'file already exists',
                  ENOTEMPTY: 'directory not empty', EISDIR: 'illegal operation on a directory',
                  ENOTDIR: 'not a directory' };
    var e = new Error(code + ': ' + words[code] + ', ' + call + " '" + p + "'");
    e.code = code;
    e.syscall = call;
    e.path = p;
    return e;
  }
  // The file a plugin means, relative to the game. Percent signs are its own here, while the natives undo a URL's.
  function local(p, call) {
    var full = path.resolve(String(p).replace(/^file:\/\//, ''));
    if (full !== ROOT && full.lastIndexOf(ROOT + '/', 0) !== 0) throw failure('EACCES', call, p);
    return (full.slice(ROOT.length + 1) || '.').replace(/%/g, '%25');
  }
  function stats(p, call) {
    var s = g.__mv_stat(local(p, call));
    if (!s) throw failure('ENOENT', call, p);
    var time = new Date(s[2]);
    return { size: s[1], mtimeMs: s[2], mtime: time, ctime: time, atime: time, birthtime: time, mode: s[0] === 2 ? 16877 : 33188,
             isFile: function () { return s[0] === 1; }, isDirectory: function () { return s[0] === 2; },
             isSymbolicLink: function () { return false; } };
  }
  function encodingOf(options) { return typeof options === 'string' ? options : options && options.encoding; }
  function write(p, data, options, append) {
    var name = local(p, 'open');
    var bytes = typeof data === 'string' ? Buffer.from(data, encodingOf(options))
      : typeof data === 'object' && data !== null ? text.view(data) : text.encode(data);
    var flag = options && options.flag;
    if (!g.__mv_writeBytes(name, bytes.slice().buffer, append || (flag ? flag[0] === 'a' : false))) {
      throw failure('ENOENT', 'open', p);
    }
  }
  var fs = {
    constants: { F_OK: 0, X_OK: 1, W_OK: 2, R_OK: 4 },
    existsSync: function (p) { try { return !!g.__mv_stat(local(p, 'stat')); } catch (e) { return false; } },
    accessSync: function (p) { stats(p, 'access'); },
    statSync: function (p) { return stats(p, 'stat'); },
    lstatSync: function (p) { return stats(p, 'lstat'); },
    realpathSync: function (p) { stats(p, 'realpath'); return path.resolve(p); },
    readFileSync: function (p, options) {
      if (stats(p, 'open').isDirectory()) throw failure('EISDIR', 'read', p);
      var buffer = Buffer.from(g.__mv_readFileBytes(local(p, 'open')));
      return encodingOf(options) ? buffer.toString(encodingOf(options)) : buffer;
    },
    writeFileSync: function (p, data, options) { write(p, data, options, false); },
    appendFileSync: function (p, data, options) { write(p, data, options, true); },
    copyFileSync: function (from, to) { write(to, fs.readFileSync(from), null, false); },
    readdirSync: function (p, options) {
      var names = g.__mv_readDir(local(p, 'scandir'));
      if (!names) throw failure(fs.existsSync(p) ? 'ENOTDIR' : 'ENOENT', 'scandir', p);
      if (!options || !options.withFileTypes) return names;
      return names.map(function (n) { return Object.assign(stats(path.join(p, n), 'stat'), { name: n }); });
    },
    mkdirSync: function (p, options) {
      if (options && options.recursive) {
        if (fs.existsSync(p)) return;
        fs.mkdirSync(path.dirname(path.resolve(p)), options);
      }
      if (!g.__mv_fileOp('mkdir', local(p, 'mkdir'))) throw failure(fs.existsSync(p) ? 'EEXIST' : 'ENOENT', 'mkdir', p);
    },
    unlinkSync: function (p) {
      if (!g.__mv_fileOp('unlink', local(p, 'unlink'))) throw failure('ENOENT', 'unlink', p);
    },
    rmdirSync: function (p) {
      if (!g.__mv_fileOp('rmdir', local(p, 'rmdir'))) {
        throw failure(fs.existsSync(p) ? 'ENOTEMPTY' : 'ENOENT', 'rmdir', p);
      }
    },
    renameSync: function (from, to) {
      if (!g.__mv_fileOp('rename', local(from, 'rename'), local(to, 'rename'))) throw failure('ENOENT', 'rename', from);
    },
    watch: function () { return Object.assign(new EventEmitter(), { close: function () {} }); },
    watchFile: function () {},
    unwatchFile: function () {},
  };
  // Each with a callback too, called once the current code is done, and as a promise.
  fs.promises = {};
  Object.keys(fs).forEach(function (name) {
    var m = /^(\w+)Sync$/.exec(name);
    if (!m) return;
    var sync = fs[name];
    fs[m[1]] = function () {
      var args = Array.prototype.slice.call(arguments);
      var done = typeof args[args.length - 1] === 'function' ? args.pop() : function () {};
      var result, error = null;
      try { result = sync.apply(fs, args); } catch (e) { error = e; }
      g.setTimeout(function () {
        if (name === 'existsSync') done(result);
        else if (error) done(error);
        else done(null, result);
      }, 0);
    };
    fs.promises[m[1]] = function () {
      var args = arguments;
      return new Promise(function (resolve) { resolve(sync.apply(fs, args)); });
    };
  });

  // --- the others ------------------------------------------------------------
  var os = {
    EOL: '\n', platform: function () { return 'linux'; }, type: function () { return 'Linux'; },
    release: function () { return ''; }, arch: function () { return 'x64'; }, homedir: function () { return ROOT; },
    tmpdir: function () { return ROOT; }, hostname: function () { return 'localhost'; }, cpus: function () { return []; },
    totalmem: function () { return 4294967296; }, freemem: function () { return 2147483648; },
    userInfo: function () { return { username: 'player', homedir: ROOT }; },
  };
  function format() {
    return Array.prototype.map.call(arguments, function (a) {
      return typeof a === 'string' ? a : JSON.stringify(a) || String(a);
    }).join(' ');
  }
  var util = {
    format: format, inspect: format,
    inherits: function (c, s) { Object.setPrototypeOf(c.prototype, s.prototype); },
    isArray: Array.isArray,
    promisify: function (fn) {
      return function () {
        var self = this, args = Array.prototype.slice.call(arguments);
        return new Promise(function (resolve, reject) {
          fn.apply(self, args.concat(function (e, v) { if (e) reject(e); else resolve(v); }));
        });
      };
    },
  };
  // Programs are not run: the callback hears that there is none.
  function refuse(command) {
    g.console.error('[page] a plugin asked to run a program, which is not done: ' + command);
    var args = arguments;
    var child = Object.assign(new EventEmitter(), { stdout: new EventEmitter(), stderr: new EventEmitter(), pid: 0,
                                                    kill: function () {}, unref: function () {} });
    g.setTimeout(function () {
      var e = failure('ENOENT', 'spawn', command);
      var done = args[args.length - 1];
      if (typeof done === 'function') done(e, '', '');
      if (child.__on && child.__on.error) child.emit('error', e);
    }, 0);
    return child;
  }
  function refuseSync(command) { throw failure('ENOENT', 'spawn', command); }

  var win = Object.assign(new EventEmitter(), {
    window: g, title: '', x: 0, y: 0, width: g.innerWidth, height: g.innerHeight, zoomLevel: 0, isFullscreen: false,
    isAlwaysOnTop: false, menu: null, close: function () { g.close(); }, reload: function () { g.location.reload(); },
    enterFullscreen: function () { win.isFullscreen = true; }, leaveFullscreen: function () { win.isFullscreen = false; },
    toggleFullscreen: function () { win.isFullscreen = !win.isFullscreen; },
    isDevToolsOpen: function () { return false; },
    capturePage: function (done) { if (typeof done === 'function') done(''); },
  });
  ['show', 'hide', 'focus', 'blur', 'minimize', 'maximize', 'unmaximize', 'restore', 'moveTo', 'moveBy', 'resizeTo',
   'resizeBy', 'setPosition', 'setMaximumSize', 'setMinimumSize', 'setResizable', 'setAlwaysOnTop', 'showDevTools',
   'closeDevTools', 'requestAttention', 'setShowInTaskbar', 'setProgressBar', 'setBadgeLabel', 'enterKioskMode',
   'leaveKioskMode', 'reloadIgnoringCache', 'reloadDev'].forEach(function (name) { win[name] = function () {}; });
  function Menu(options) { Object.assign(this, options); this.items = []; }
  Menu.prototype = Object.create(EventEmitter.prototype);
  Menu.prototype.append = function (item) { this.items.push(item); };
  Menu.prototype.insert = function (item, at) { this.items.splice(at, 0, item); };
  Menu.prototype.remove = function (item) { this.items = this.items.filter(function (i) { return i !== item; }); };
  Menu.prototype.popup = Menu.prototype.createMacBuiltin = function () {};
  function MenuItem(options) { Object.assign(this, options); }
  MenuItem.prototype = Object.create(EventEmitter.prototype);
  var clip = '';
  var clipboard = { get: function () { return clip; }, set: function (t) { clip = String(t); },
                    clear: function () { clip = ''; } };
  function opens(what) { g.console.log('[page] a plugin asked to open ' + what); }
  var nw = {
    Window: { get: function () { return win; }, open: function (u) { opens(u); } },
    App: Object.assign(new EventEmitter(), {
      argv: [], fullArgv: [], filteredArgv: [], dataPath: ROOT, startPath: ROOT, manifest: {},
      quit: function () { g.close(); }, closeAllWindows: function () { g.close(); }, clearCache: function () {},
      registerGlobalHotKey: function () {}, unregisterGlobalHotKey: function () {} }),
    Shell: { openExternal: opens, openItem: opens, showItemInFolder: opens },
    Clipboard: { get: function () { return clipboard; } },
    Screen: Object.assign(new EventEmitter(), {
      Init: function () {}, screens: [{ id: 0, bounds: { x: 0, y: 0, width: 1920, height: 1080 },
                                        work_area: { x: 0, y: 0, width: 1920, height: 1080 }, scaleFactor: 1 }] }),
    Menu: Menu, MenuItem: MenuItem,
    Shortcut: function (o) { Object.assign(this, new EventEmitter(), o); },
    Tray: function (o) { Object.assign(this, o); this.on = this.remove = function () {}; },
  };

  var process = Object.assign(new EventEmitter(), {
    platform: 'linux', arch: 'x64', version: 'v16.0.0', title: 'nw', pid: 1, argv: [], argv0: 'nw', execArgv: [], env: {},
    execPath: ROOT + '/nw', exitCode: 0,
    versions: { node: '16.0.0', nw: '0.60.0', chromium: '97.0.0.0', 'node-webkit': '0.60.0' },
    mainModule: { filename: ROOT + '/index.html', id: '.', exports: {}, paths: [ROOT + '/node_modules'] },
    cwd: function () { return ROOT; }, chdir: function () {},
    exit: function () { g.close(); }, abort: function () { g.close(); },
    nextTick: function (fn) {
      var args = Array.prototype.slice.call(arguments, 1);
      Promise.resolve().then(function () { fn.apply(null, args); });
    },
    uptime: function () { return g.performance.now() / 1000; },
    memoryUsage: function () { return { rss: 0, heapTotal: 0, heapUsed: 0, external: 0 }; },
    hrtime: function (since) {
      var t = g.performance.now();
      var out = [Math.floor(t / 1000), Math.floor((t % 1000) * 1e6)];
      if (!since) return out;
      var ns = (out[0] - since[0]) * 1e9 + out[1] - since[1];
      return [Math.floor(ns / 1e9), ns % 1e9];
    },
  });
  ['stdout', 'stderr'].forEach(function (name) {
    process[name] = Object.assign(new EventEmitter(), {
      isTTY: false, write: function (s) { g.console.log(String(s).replace(/\n$/, '')); return true; } });
  });
  process.stdin = Object.assign(new EventEmitter(), { isTTY: false, read: function () { return null; },
                                                      setEncoding: function () {}, resume: function () {},
                                                      pause: function () {} });

  var modules = {
    fs: fs, path: path, os: os, util: util, events: EventEmitter, process: process, nw: nw, 'nw.gui': nw,
    'fs/promises': fs.promises, buffer: { Buffer: Buffer },
    child_process: { exec: refuse, execFile: refuse, spawn: refuse, fork: refuse, execSync: refuseSync,
                     execFileSync: refuseSync, spawnSync: refuseSync },
    timers: { setTimeout: g.setTimeout, setInterval: g.setInterval, setImmediate: g.setImmediate },
  };
  var loaded = {};
  function requireFrom(dir) {
    var require = function (name) {
      name = String(name).replace(/^node:/, '');
      if (Object.prototype.hasOwnProperty.call(modules, name)) return modules[name];
      var bases = /^[.\/]/.test(name) ? [path.resolve(dir, name)] : [path.resolve(ROOT, 'node_modules', name)];
      if (bases[0].indexOf('/node_modules/') > 0 && fs.existsSync(bases[0] + '/package.json')) {
        var main = JSON.parse(fs.readFileSync(bases[0] + '/package.json', 'utf8')).main;
        if (main) bases.unshift(path.resolve(bases[0], main));
      }
      for (var i = 0; i < bases.length * 5; i++) {
        var file = bases[Math.floor(i / 5)] + ['', '.js', '.json', '/index.js', '/index.json'][i % 5];
        if (fs.existsSync(file) && fs.statSync(file).isFile()) return load(file);
      }
      var e = new Error("Cannot find module '" + name + "'");
      e.code = 'MODULE_NOT_FOUND';
      throw e;
    };
    require.main = process.mainModule;
    require.cache = {};
    require.resolve = function (name) { return path.resolve(dir, name); };
    return require;
  }
  function load(file) {
    if (loaded[file]) return loaded[file].exports;
    var module = loaded[file] = { exports: {}, id: file, filename: file, loaded: false, parent: process.mainModule };
    try {
      var source = fs.readFileSync(file, 'utf8').replace(/^\ufeff/, '');
      if (/\.json$/i.test(file)) module.exports = JSON.parse(source);
      else {
        new Function('exports', 'require', 'module', '__filename', '__dirname', source.replace(/^#!.*/, '') + '\n')
          .call(module.exports, module.exports, requireFrom(path.dirname(file)), module, file, path.dirname(file));
      }
    } catch (e) {
      delete loaded[file];
      throw e;
    }
    module.loaded = true;
    return module.exports;
  }
  g.setImmediate = g.setImmediate || function (fn) {
    var args = Array.prototype.slice.call(arguments, 1);
    return g.setTimeout(function () { fn.apply(null, args); }, 0);
  };
  g.clearImmediate = g.clearImmediate || g.clearTimeout;
  g.require = requireFrom(ROOT);

  // The globals of NW.js, once the engine's own scripts are in: libraries look for `process` to tell Node from a
  // browser, and the engines to choose where saves go, which stays the browser's way.
  g.__mv_nodeGlobals = function () {
    if (g.process) return;
    if (typeof Utils !== 'undefined' && Utils.isNwjs) Utils.isNwjs = function () { return false; };
    g.process = process;
    g.nw = nw;
    g.Buffer = Buffer;
  };
})(globalThis);
)MVJS";

void define(JSContext* ctx,
            JSValue global,
            const char* name,
            JSCFunction* function,
            int argc) {
  JS_SetPropertyStr(ctx, global, name,
                    JS_NewCFunction(ctx, function, name, argc));
}

void run_preamble(JSContext* ctx, const char* source, const char* name) {
  JSValue result =
      JS_Eval(ctx, source, std::strlen(source), name, JS_EVAL_TYPE_GLOBAL);
  if (JS_IsException(result)) {
    JSValue error = JS_GetException(ctx);
    const char* text = JS_ToCString(ctx, error);
    std::fprintf(stderr, "[MV] %s: %s\n", name, text ? text : "failed");
    if (text)
      JS_FreeCString(ctx, text);
    JS_FreeValue(ctx, error);
  }
  JS_FreeValue(ctx, result);
}

}  // namespace

void mv_install_page(JSContext* ctx) {
  JSValue global = JS_GetGlobalObject(ctx);
  define(ctx, global, "__mv_runScript", js_run_script, 1);
  define(ctx, global, "__mv_stat", js_stat, 1);
  define(ctx, global, "__mv_readDir", js_read_dir, 1);
  define(ctx, global, "__mv_fileOp", js_file_op, 3);
  define(ctx, global, "__mv_writeBytes", js_write_bytes, 3);
  define(ctx, global, "__mv_keys", js_keys, 0);
  JS_FreeValue(ctx, global);
  run_preamble(ctx, kEventsJs, "<mv-page>");
  run_preamble(ctx, kNodeJs, "<mv-node>");
}
