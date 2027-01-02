# The page a TyranoScript game runs in: elements, HTML, selectors, events. The game's own jQuery runs on it unchanged,
# as do its plugins. What it looks like is LAYOUT_JS's part (tyrano_layout.rb), which must be there first.
class Tyrano
  DOM_JS = <<-'JS'
(function (g) {
  var doc = g.document, L = g.__tyranoLayout, touch = L.touch;
  var hostElement = doc.__hostElement || doc.createElement;
  var VOID = { area: 1, base: 1, br: 1, col: 1, embed: 1, hr: 1, img: 1, input: 1, link: 1, meta: 1, param: 1, source: 1, track: 1, wbr: 1 };
  var RAW = { script: 1, style: 1, textarea: 1, title: 1 };
  function has(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
  // jQuery's selector engine asks a method's text whether the browser wrote it.
  function native(fn, name) { fn.toString = function () { return 'function ' + name + '() { [native code] }'; }; return fn; }
  function methods(proto, map) {
    Object.keys(map).forEach(function (k) { Object.defineProperty(proto, k, { value: native(map[k], k), writable: true, configurable: true, enumerable: false }); });
  }
  function getters(proto, map) {
    Object.keys(map).forEach(function (k) {
      var pair = typeof map[k] === 'function' ? [map[k], undefined] : map[k];
      Object.defineProperty(proto, k, { get: pair[0], set: pair[1] || function () {}, configurable: true, enumerable: false });
    });
  }
  function report(what, e) { g.console.error('[Tyrano] ' + what + ': ' + (e && e.message !== undefined ? e.name + ': ' + e.message + '\n' + (e.stack || '') : e)); }

  // ---- events -------------------------------------------------------------
  function Event(type, init) {
    this.type = String(type); this.bubbles = false; this.cancelable = false; this.defaultPrevented = false;
    this.target = this.currentTarget = null; this.eventPhase = 0; this.isTrusted = false;
    this.timeStamp = g.performance ? g.performance.now() : Date.now();
    for (var k in init || {}) this[k] = init[k];
  }
  methods(Event.prototype, {
    preventDefault: function () { if (this.cancelable) this.defaultPrevented = true; },
    stopPropagation: function () { this.__stop = Math.max(this.__stop || 0, 1); },
    stopImmediatePropagation: function () { this.__stop = 2; },
    composedPath: function () { return path(this.target); },
    initEvent: function (type, bubbles, cancelable) { this.type = String(type); this.bubbles = !!bubbles; this.cancelable = !!cancelable; },
    getModifierState: function (k) { return !!this[{ Shift: 'shiftKey', Control: 'ctrlKey', Alt: 'altKey' }[k]]; }
  });
  g.Event = Event;
  ['CustomEvent', 'UIEvent', 'KeyboardEvent', 'MouseEvent', 'WheelEvent', 'PointerEvent', 'TouchEvent', 'FocusEvent', 'InputEvent',
   'AnimationEvent', 'TransitionEvent', 'ErrorEvent'].forEach(function (name) {
    var C = g[name] = function (type, init) { Event.call(this, type, init); };
    C.prototype = Object.create(Event.prototype);
    C.prototype.constructor = C;
  });
  function EventTarget() {}
  methods(EventTarget.prototype, {
    addEventListener: function (type, fn, options) {
      if (!fn) return;
      var all = this.__listeners || hide(this, '__listeners', {}), list = has(all, type) ? all[type] : (all[type] = []);
      var capture = options === true || !!(options && options.capture);
      if (!list.some(function (l) { return l.fn === fn && l.capture === capture; })) list.push({ fn: fn, capture: capture, once: !!(options && options.once) });
    },
    removeEventListener: function (type, fn, options) {
      var all = this.__listeners, capture = options === true || !!(options && options.capture);
      if (all && has(all, type)) all[type] = all[type].filter(function (l) { return l.fn !== fn || l.capture !== capture; });
    },
    dispatchEvent: function (ev) {
      ev.target = ev.srcElement = this; ev.__stop = 0;
      var chain = path(this), i;
      for (i = chain.length - 1; i > 0 && !ev.__stop; i--) deliver(chain[i], ev, true);
      if (!ev.__stop) { deliver(this, ev, true); if (ev.__stop !== 2) deliver(this, ev, false); }
      if (ev.bubbles) for (i = 1; i < chain.length && !ev.__stop; i++) deliver(chain[i], ev, false);
      ev.currentTarget = null;
      return !ev.defaultPrevented;
    }
  });
  function hide(o, k, v) { Object.defineProperty(o, k, { value: v, writable: true, configurable: true, enumerable: false }); return v; }
  function path(node) {
    var out = [];
    for (; node; node = node.parentNode) out.push(node);
    if (out[out.length - 1] === doc) out.push(g);
    return out;
  }
  var OLDER = { animationstart: 'webkitAnimationStart', animationend: 'webkitAnimationEnd', transitionend: 'webkitTransitionEnd' };
  function deliver(node, ev, capture) {
    ev.currentTarget = node;
    var all = node.__listeners, list = all && has(all, ev.type) ? all[ev.type].slice() : [], old = OLDER[ev.type];
    if (old && !list.length && all && has(all, old)) list = all[old].slice();
    var own = capture ? null : node['on' + ev.type];
    if (typeof own === 'function') list.push({ fn: function (e) { if (own.call(node, e) === false) e.preventDefault(); }, capture: false });
    for (var i = 0; i < list.length && ev.__stop !== 2; i++) {
      if (list[i].capture !== capture) continue;
      if (list[i].once) node.removeEventListener(ev.type, list[i].fn, list[i].capture);
      try { if (typeof list[i].fn === 'function') list[i].fn.call(node, ev); else list[i].fn.handleEvent(ev); }
      catch (e) { report(ev.type + ' listener', e); }
    }
  }
  function fire(node, type, init, Kind) {
    init = init || {};
    if (init.cancelable === undefined) init.cancelable = true;
    return node.dispatchEvent(new (Kind || Event)(type, init));
  }

  // ---- nodes --------------------------------------------------------------
  function Node() {}
  Node.prototype = Object.create(EventTarget.prototype);
  ['ELEMENT', 'ATTRIBUTE', 'TEXT', 'CDATA_SECTION', '', '', 'PROCESSING_INSTRUCTION', 'COMMENT', 'DOCUMENT', 'DOCUMENT_TYPE', 'DOCUMENT_FRAGMENT'].forEach(function (n, i) {
    if (n) Node[n + '_NODE'] = Node.prototype[n + '_NODE'] = i + 1;
  });
  function make(proto, type, name) {
    var n = Object.create(proto);
    n.nodeType = type; n.nodeName = name; n.parentNode = null; n.childNodes = list([]);
    return n;
  }
  function list(a) { hide(a, 'item', function (i) { return this[i] || null; }); return a; }
  function sibling(n, step) { var p = n.parentNode; if (!p) return null; return p.childNodes[p.childNodes.indexOf(n) + step] || null; }
  function elementSibling(n, step) { do n = sibling(n, step); while (n && n.nodeType !== 1); return n; }
  function isElement(n) { return n.nodeType === 1; }
  function connected(n) { while (n.parentNode) n = n.parentNode; return n === doc; }
  function insert(parent, node, before) {
    if (!node || typeof node !== 'object' || !node.nodeType) throw new TypeError('not a node');
    if (node.nodeType === 11) { node.childNodes.slice().forEach(function (c) { insert(parent, c, before); }); return node; }
    if (node === before) return node;
    if (node.contains && node.contains(parent)) throw new Error('HierarchyRequestError');
    if (node.parentNode) take(node.parentNode, node);
    var at = before ? parent.childNodes.indexOf(before) : -1;
    if (at < 0) parent.childNodes.push(node); else parent.childNodes.splice(at, 0, node);
    node.parentNode = parent;
    touch();
    if (connected(parent)) arrived(node);
    return node;
  }
  function take(parent, node) {
    var at = parent.childNodes.indexOf(node);
    if (at < 0) throw new Error('NotFoundError');
    parent.childNodes.splice(at, 1);
    node.parentNode = null;
    touch();
    return node;
  }
  function empty(n) { n.childNodes.forEach(function (c) { c.parentNode = null; }); n.childNodes = list([]); touch(); }
  // What a page does when an element comes into it: load style sheets, run scripts.
  function arrived(n) {
    if (n.nodeType !== 1) return;
    var tag = n.localName;
    if (tag === 'link') loadSheet(n);
    else if (tag === 'style') L.addCSS(n.textContent, '');
    else if (tag === 'script') runScript(n);
    else for (var i = 0; i < n.childNodes.length; i++) arrived(n.childNodes[i]);
  }
  function walk(n, fn) { for (var i = 0; i < n.childNodes.length; i++) { var c = n.childNodes[i]; if (c.nodeType === 1) { fn(c); walk(c, fn); } } }
  function all(root, test) { var out = []; walk(root, function (n) { if (test(n)) out.push(n); }); return list(out); }

  methods(Node.prototype, {
    appendChild: function (n) { return insert(this, n, null); },
    insertBefore: function (n, before) { return insert(this, n, before); },
    removeChild: function (n) { return take(this, n); },
    replaceChild: function (n, old) { insert(this, n, old); take(this, old); return old; },
    hasChildNodes: function () { return this.childNodes.length > 0; },
    contains: function (n) { for (; n; n = n.parentNode) if (n === this) return true; return false; },
    getRootNode: function () { var n = this; while (n.parentNode) n = n.parentNode; return n; },
    isSameNode: function (n) { return n === this; },
    normalize: function () {},
    compareDocumentPosition: function (o) {
      if (o === this) return 0;
      if (this.contains(o)) return 20;
      if (o.contains(this)) return 10;
      var a = path(this).reverse(), b = path(o).reverse(), i = 0;
      if (a[0] !== b[0]) return 1;
      while (a[i] === b[i]) i++;
      var kids = a[i - 1].childNodes;
      return kids.indexOf(a[i]) < kids.indexOf(b[i]) ? 4 : 2;
    },
    cloneNode: function (deep) {
      var c;
      if (this.nodeType === 3) return makeText(this.data);
      if (this.nodeType === 8) return makeComment(this.data);
      if (this.nodeType === 11) c = makeFragment();
      else {
        c = makeElement(this.localName);
        for (var k in this._attrs) c._attrs[k] = this._attrs[k];
        for (k in this.__st) c.__st[k] = this.__st[k];
        if (this.localName === 'img' && this._attrs.src) loadImage(c);
        if (this.__value !== undefined) c.__value = this.__value;
        if (this.checked !== undefined && this.localName === 'input') c.__checked = this.checked;
      }
      if (deep) this.childNodes.forEach(function (n) { n = n.cloneNode(true); c.childNodes.push(n); n.parentNode = c; });
      return c;
    }
  });
  getters(Node.prototype, {
    ownerDocument: function () { return this === doc ? null : doc; },
    firstChild: function () { return this.childNodes[0] || null; },
    lastChild: function () { return this.childNodes[this.childNodes.length - 1] || null; },
    nextSibling: function () { return sibling(this, 1); },
    previousSibling: function () { return sibling(this, -1); },
    parentElement: function () { return this.parentNode && this.parentNode.nodeType === 1 ? this.parentNode : null; },
    isConnected: function () { return connected(this); },
    nodeValue: [function () { return null; }],
    textContent: [function () { return this.childNodes.map(function (c) { return c.nodeType === 8 ? '' : c.textContent; }).join(''); },
                  function (v) { empty(this); if (v !== null && v !== undefined && v !== '') insert(this, makeText(v), null); }]
  });
  var Text = function () {}, Comment = function () {};
  Text.prototype = Object.create(Node.prototype); Comment.prototype = Object.create(Node.prototype);
  [Text.prototype, Comment.prototype].forEach(function (p) {
    var both = [function () { return this.__data; }, function (v) { this.__data = v === null || v === undefined ? '' : String(v); touch(); }];
    getters(p, { data: both, nodeValue: both, textContent: both, length: function () { return this.__data.length; } });
  });
  methods(Text.prototype, { remove: function () { if (this.parentNode) take(this.parentNode, this); } });
  methods(Comment.prototype, { remove: Text.prototype.remove });
  function makeText(t) { var n = make(Text.prototype, 3, '#text'); hide(n, '__data', String(t)); return n; }
  function makeComment(t) { var n = make(Comment.prototype, 8, '#comment'); hide(n, '__data', String(t)); return n; }

  // ---- parents: documents, fragments, elements ----------------------------
  function pick(root, selector, one) {
    var groups = L.selectors(selector);
    var out = [];
    (function down(n) {
      for (var i = 0; i < n.childNodes.length; i++) {
        var c = n.childNodes[i];
        if (c.nodeType !== 1) continue;
        if (L.matches(c, groups)) { out.push(c); if (one) return true; }
        if (down(c)) return true;
      }
      return false;
    })(root);
    return one ? out[0] || null : list(out);
  }
  function toNode(n) { return typeof n === 'object' && n ? n : makeText(n); }
  var parentMethods = {
    querySelector: function (s) { return pick(this, s, true); },
    querySelectorAll: function (s) { return pick(this, s, false); },
    getElementsByTagName: function (t) { t = String(t).toLowerCase(); return all(this, function (n) { return t === '*' || n.localName === t; }); },
    getElementsByClassName: function (c) {
      var want = String(c).trim().split(/\s+/);
      return all(this, function (n) { return want.every(function (w) { return n.classList.contains(w); }); });
    },
    append: function () { for (var i = 0; i < arguments.length; i++) insert(this, toNode(arguments[i]), null); },
    prepend: function () { var first = this.firstChild; for (var i = 0; i < arguments.length; i++) insert(this, toNode(arguments[i]), first); },
    replaceChildren: function () { empty(this); this.append.apply(this, arguments); }
  };
  var parentGetters = {
    children: function () { return list(this.childNodes.filter(isElement)); },
    childElementCount: function () { return this.childNodes.filter(isElement).length; },
    firstElementChild: function () { return this.childNodes.filter(isElement)[0] || null; },
    lastElementChild: function () { var c = this.childNodes.filter(isElement); return c[c.length - 1] || null; }
  };
  function Fragment() {}
  Fragment.prototype = Object.create(Node.prototype);
  methods(Fragment.prototype, parentMethods); getters(Fragment.prototype, parentGetters);
  function makeFragment() { return make(Fragment.prototype, 11, '#document-fragment'); }

  // ---- inline style -------------------------------------------------------
  var STYLE = {
    setProperty: function (k, v, strong) { if (v === '' || v === null) delete this.__st[L.camel(k)]; else this.__st[L.camel(k)] = String(v); changed(this.__el, k); },
    removeProperty: function (k) { k = L.camel(k); var old = this.__st[k] || ''; delete this.__st[k]; L.restyle(this.__el); return old; },
    getPropertyValue: function (k) { var v = this.__st[L.camel(k)]; return v === undefined ? '' : v; },
    getPropertyPriority: function () { return ''; },
    item: function (i) { return Object.keys(this.__st)[i] || ''; }
  };
  function dashed(k) { return k.charAt(0) === '-' ? k : k.replace(/[A-Z]/g, function (c) { return '-' + c.toLowerCase(); }); }
  function setCss(el, text) {
    for (var k in el.__st) delete el.__st[k];
    String(text).replace(/\/\*[\s\S]*?\*\//g, '').split(/;(?![^(]*\))/).forEach(function (d) {
      var at = d.indexOf(':');
      if (at > 0 && d.slice(at + 1).trim()) el.__st[L.camel(d.slice(0, at).trim())] = d.slice(at + 1).trim();
    });
    changed(el, 'animation');
  }
  function cssText(el) { return Object.keys(el.__st).map(function (k) { return dashed(k) + ': ' + el.__st[k] + ';'; }).join(' '); }
  function changed(el, k) { L.restyle(el); if (/^animation/.test(L.camel(k))) L.watch(el); }
  var styleTraps = {
    get: function (st, k) {
      if (typeof k !== 'string') return undefined;
      if (has(st, k)) return st[k];
      if (k === 'cssText') return cssText(st.__el);
      if (k === 'length') return Object.keys(st).length;
      if (STYLE[k]) return STYLE[k].bind({ __st: st, __el: st.__el });
      if (/^\d+$/.test(k)) return dashed(Object.keys(st)[k] || '');
      if (/^(toString|valueOf|constructor|hasOwnProperty)$/.test(k)) return Object.prototype[k];
      var v = st[L.camel(k)];
      return v === undefined || typeof v === 'function' ? '' : v;
    },
    set: function (st, k, v) {
      if (k === 'cssText') { setCss(st.__el, v); return true; }
      k = L.camel(k);
      if (v === '' || v === null || v === undefined) delete st[k]; else st[k] = String(v);
      changed(st.__el, k);
      return true;
    },
    // jQuery looks for a property here to know how the browser spells it.
    has: function (st, k) { return typeof k === 'string' && !/^(webkit|Webkit|Moz|moz|ms|O)[A-Z]/.test(k); },
    deleteProperty: function (st, k) { delete st[k]; L.restyle(st.__el); return true; }
  };

  // ---- elements -----------------------------------------------------------
  function Element() {}
  Element.prototype = Object.create(Node.prototype);
  methods(Element.prototype, parentMethods); getters(Element.prototype, parentGetters);
  function setAttr(el, k, v) {
    k = String(k).toLowerCase(); v = String(v);
    if (k === 'style') { setCss(el, v); return; }
    el._attrs[k] = v;
    if (k === 'hidden') el.__cs = null;
    if (k === 'src' && el.localName === 'img') loadImage(el);
    else if (k === 'href' && el.localName === 'link' && connected(el)) loadSheet(el);
    else if (k === 'class') L.watch(el);
    if (k === 'value' && el.__value === undefined) hide(el, '__value', undefined);
    if (/^on[a-z]+$/.test(k)) { try { el[k] = new Function('event', v); } catch (e) { report(k, e); } }
    touch();
  }
  methods(Element.prototype, {
    getAttribute: function (k) {
      k = String(k).toLowerCase();
      if (k === 'style') { var t = cssText(this); return t || null; }
      return has(this._attrs, k) ? this._attrs[k] : null;
    },
    setAttribute: function (k, v) { setAttr(this, k, v); },
    removeAttribute: function (k) { k = String(k).toLowerCase(); if (k === 'style') setCss(this, ''); delete this._attrs[k]; touch(); },
    hasAttribute: function (k) { return this.getAttribute(k) !== null; },
    toggleAttribute: function (k, on) { if (on === undefined) on = !this.hasAttribute(k); if (on) setAttr(this, k, ''); else this.removeAttribute(k); return on; },
    getAttributeNames: function () { return Object.keys(this._attrs); },
    getAttributeNode: function (k) { var v = this.getAttribute(k); return v === null ? null : { name: k, value: v, specified: true }; },
    setAttributeNS: function (ns, k, v) { setAttr(this, k, v); },
    getAttributeNS: function (ns, k) { return this.getAttribute(k); },
    hasAttributes: function () { return Object.keys(this._attrs).length > 0; },
    matches: function (s) { return L.matches(this, L.selectors(s)); },
    closest: function (s) { var q = L.selectors(s); for (var n = this; n && n.nodeType === 1; n = n.parentNode) if (L.matches(n, q)) return n; return null; },
    remove: function () { if (this.parentNode) take(this.parentNode, this); },
    before: function () { for (var i = 0; i < arguments.length; i++) insert(this.parentNode, toNode(arguments[i]), this); },
    after: function () { var next = this.nextSibling; for (var i = 0; i < arguments.length; i++) insert(this.parentNode, toNode(arguments[i]), next); },
    replaceWith: function () { this.before.apply(this, arguments); this.remove(); },
    insertAdjacentElement: function (where, n) {
      where = where.toLowerCase();
      if (where === 'beforebegin') insert(this.parentNode, n, this);
      else if (where === 'afterbegin') insert(this, n, this.firstChild);
      else if (where === 'beforeend') insert(this, n, null);
      else insert(this.parentNode, n, this.nextSibling);
      return n;
    },
    insertAdjacentHTML: function (where, html) { this.insertAdjacentElement(where, parseFragment(html)); },
    insertAdjacentText: function (where, text) { this.insertAdjacentElement(where, makeText(text)); },
    getBoundingClientRect: function () { return L.rect(this); },
    getClientRects: function () { var r = L.rect(this); return list(r.width || r.height ? [r] : []); },
    focus: function () { if (doc.activeElement === this) return; if (doc.activeElement && doc.activeElement !== doc.body) doc.activeElement.blur(); doc.activeElement = this; touch(); fire(this, 'focus', {}, g.FocusEvent); fire(this, 'focusin', { bubbles: true }, g.FocusEvent); },
    blur: function () { if (doc.activeElement !== this) return; doc.activeElement = doc.body; touch(); fire(this, 'blur', {}, g.FocusEvent); fire(this, 'focusout', { bubbles: true }, g.FocusEvent); },
    click: function () { click(this, { button: 0 }); },
    scrollIntoView: function () {}, scrollTo: function (x, y) { if (typeof x === 'object') { y = x.top; x = x.left; } if (y !== undefined) this.scrollTop = y; if (x !== undefined) this.scrollLeft = x; },
    requestFullscreen: function () { return Promise.resolve(); },
    select: function () {}, setSelectionRange: function () {},
    animate: function () { return { finished: Promise.resolve(), cancel: function () {}, finish: function () {}, play: function () {}, pause: function () {}, addEventListener: function () {} }; },
    getContext: function (type) {
      if (type !== '2d' || this.localName !== 'canvas') return null;
      if (this.__ctx2d) return this.__ctx2d;
      if (typeof g.__mv_canvasCreate !== 'function') return null;
      var self = this;
      if (!this.__h) {
        var w = parseInt(this._attrs.width, 10) || 300;
        var h = parseInt(this._attrs.height, 10) || 150;
        this.__h = g.__mv_canvasCreate(w, h);
        hide(this, '__canvasW', w);
        hide(this, '__canvasH', h);
      }
      function ensureSize() {
        var w = parseInt(self._attrs.width, 10) || self.__canvasW || 300;
        var h = parseInt(self._attrs.height, 10) || self.__canvasH || 150;
        if (self.__canvasW !== w || self.__canvasH !== h) {
          if (typeof g.__mv_canvasResize === 'function') g.__mv_canvasResize(self.__h, w, h);
          hide(self, '__canvasW', w); hide(self, '__canvasH', h);
        }
        return { w: w, h: h };
      }
      function srcHandle(img) {
        if (!img) return 0;
        if (img.__h) return img.__h;
        if (img._canvas && img._canvas.__h) return img._canvas.__h;
        return 0;
      }
      this.__ctx2d = {
        canvas: self,
        drawImage: function (img) {
          ensureSize();
          var h = srcHandle(img);
          if (!h) return;
          var iw = img.naturalWidth || img.width || (g.__mv_canvasWidth ? g.__mv_canvasWidth(h) : 0) || 0;
          var ih = img.naturalHeight || img.height || (g.__mv_canvasHeight ? g.__mv_canvasHeight(h) : 0) || 0;
          var sx = 0, sy = 0, sw = iw, sh = ih, dx, dy, dw, dh;
          if (arguments.length <= 3) { dx = arguments[1]|0; dy = arguments[2]|0; dw = iw; dh = ih; }
          else if (arguments.length <= 5) { dx = arguments[1]|0; dy = arguments[2]|0; dw = arguments[3]|0; dh = arguments[4]|0; }
          else { sx = arguments[1]; sy = arguments[2]; sw = arguments[3]; sh = arguments[4]; dx = arguments[5]; dy = arguments[6]; dw = arguments[7]; dh = arguments[8]; }
          if (typeof g.__mv_canvasDrawImage === 'function') {
            g.__mv_canvasDrawImage(self.__h, h, sx, sy, sw, sh, dx, dy, dw, dh, 255, 1,0,0,1,0,0, 0);
          }
        },
        clearRect: function (x, y, w, h) {
          ensureSize();
          if (typeof g.__mv_canvasClearRect === 'function') g.__mv_canvasClearRect(self.__h, x|0, y|0, w|0, h|0);
        },
        getImageData: function (x, y, w, h) {
          ensureSize();
          w = w|0; h = h|0;
          var data = new Uint8ClampedArray(w * h * 4);
          if (typeof g.__mv_canvasGetData === 'function') g.__mv_canvasGetData(self.__h, x|0, y|0, w, h, data);
          return { width: w, height: h, data: data };
        }
      };
      return this.__ctx2d;
    },
    attachShadow: function () { return makeFragment(); }
  });
  function size(vertical, edge) { return function () { return Math.round(L.size(this, vertical, edge)); }; }
  function reflect(name) { return [function () { return this._attrs[name] === undefined ? '' : this._attrs[name]; }, function (v) { setAttr(this, name, v); }]; }
  function flag(name) { return [function () { return has(this._attrs, name); }, function (v) { if (v) setAttr(this, name, ''); else this.removeAttribute(name); }]; }
  getters(Element.prototype, {
    id: reflect('id'), className: reflect('class'), title: reflect('title'), type: [function () { return this._attrs.type || (this.localName === 'input' ? 'text' : ''); }, reflect('type')[1]],
    name: reflect('name'), href: reflect('href'), rel: reflect('rel'), alt: reflect('alt'), lang: reflect('lang'), htmlFor: reflect('for'),
    placeholder: reflect('placeholder'), src: reflect('src'), text: [function () { return this.textContent; }, function (v) { this.textContent = v; }],
    disabled: flag('disabled'), hidden: flag('hidden'), readOnly: flag('readonly'), multiple: flag('multiple'),
    tabIndex: [function () { return parseInt(this._attrs.tabindex || '-1', 10); }, function (v) { setAttr(this, 'tabindex', v); }],
    checked: [function () { return this.__checked === undefined ? has(this._attrs, 'checked') : this.__checked; }, function (v) { hide(this, '__checked', !!v); touch(); }],
    selected: [function () { return this.__checked === undefined ? has(this._attrs, 'selected') : this.__checked; }, function (v) { hide(this, '__checked', !!v); touch(); }],
    value: [function () {
      if (this.localName === 'select') { var o = this.options, on = o.filter(function (x) { return x.selected; }); o = on[on.length - 1] || o[0]; return o ? o.value : ''; }
      if (this.localName === 'option') return has(this._attrs, 'value') ? this._attrs.value : this.textContent;
      if (this.__value !== undefined) return this.__value;
      if (this.localName === 'textarea') return this.textContent;
      return has(this._attrs, 'value') ? this._attrs.value : this.type === 'checkbox' || this.type === 'radio' ? 'on' : '';
    }, function (v) {
      if (this.localName === 'select') { this.options.forEach(function (o) { o.selected = o.value === String(v); }); return; }
      hide(this, '__value', v === null || v === undefined ? '' : String(v)); touch();
    }],
    options: function () { return this.getElementsByTagName('option'); },
    selectedIndex: function () { var v = this.value; return this.options.findIndex(function (o) { return o.value === v; }); },
    attributes: function () { var a = this._attrs; return list(Object.keys(a).map(function (k) { return { name: k, value: a[k], nodeName: k, nodeValue: a[k], nodeType: 2, specified: true }; })); },
    nextElementSibling: function () { return elementSibling(this, 1); },
    previousElementSibling: function () { return elementSibling(this, -1); },
    style: [function () { return this.__style || hide(this, '__style', new Proxy(this.__st, styleTraps)); }, function (v) { setCss(this, v); }],
    innerHTML: [function () { return this.childNodes.map(serialize).join(''); }, function (v) { empty(this); var f = parseFragment(v, this); insert(this, f, null); }],
    outerHTML: [function () { return serialize(this); }, function (v) { insert(this.parentNode, parseFragment(v), this); this.remove(); }],
    innerText: [function () { return this.textContent; }, function (v) { this.textContent = v; }],
    content: [function () { return this.localName === 'template' ? this : this._attrs.content || ''; }, reflect('content')[1]],
    offsetWidth: size(false, 'border'), offsetHeight: size(true, 'border'), clientWidth: size(false, 'padding'), clientHeight: size(true, 'padding'),
    scrollWidth: function () { return L.scrollSize(this, false); }, scrollHeight: function () { return L.scrollSize(this, true); },
    offsetLeft: function () { return L.offset(this, false); }, offsetTop: function () { return L.offset(this, true); },
    offsetParent: function () { for (var p = this.parentNode; p && p.nodeType === 1; p = p.parentNode) if (p === doc.body || L.styleOf(p).position) return p; return null; },
    min: reflect('min'), max: reflect('max'), step: reflect('step'),
    scrollTop: [function () { L.rect(this); return this.__top || 0; }, function (v) { hide(this, '__top', Math.max(0, parseFloat(v) || 0)); touch(); fire(this, 'scroll'); }],
    scrollLeft: [function () { return this.__left || 0; }, function (v) { hide(this, '__left', Math.max(0, parseFloat(v) || 0)); touch(); }],
    width: [function () {
      if (this.localName === 'img') return (this.isConnected && L.size(this, false, 'content')) || parseInt(this._attrs.width, 10) || this.naturalWidth || 0;
      if (this.localName === 'canvas') return parseInt(this._attrs.width, 10) || this.__canvasW || 300;
      return undefined;
    }, function (v) {
      setAttr(this, 'width', v);
      if (this.localName === 'canvas' && this.__h && typeof g.__mv_canvasResize === 'function') {
        var w = parseInt(v, 10) || 0; var h = parseInt(this._attrs.height, 10) || this.__canvasH || 150;
        g.__mv_canvasResize(this.__h, w, h); hide(this, '__canvasW', w); hide(this, '__canvasH', h);
      }
    }],
    height: [function () {
      if (this.localName === 'img') return (this.isConnected && L.size(this, true, 'content')) || parseInt(this._attrs.height, 10) || this.naturalHeight || 0;
      if (this.localName === 'canvas') return parseInt(this._attrs.height, 10) || this.__canvasH || 150;
      return undefined;
    }, function (v) {
      setAttr(this, 'height', v);
      if (this.localName === 'canvas' && this.__h && typeof g.__mv_canvasResize === 'function') {
        var h = parseInt(v, 10) || 0; var w = parseInt(this._attrs.width, 10) || this.__canvasW || 300;
        g.__mv_canvasResize(this.__h, w, h); hide(this, '__canvasW', w); hide(this, '__canvasH', h);
      }
    }],
    classList: function () { return this.__classes || hide(this, '__classes', new ClassList(this)); },
    dataset: function () {
      var el = this;
      function attr(k) { return 'data-' + dashed(String(k)); }
      return new Proxy({}, {
        get: function (_, k) { return typeof k === 'string' && has(el._attrs, attr(k)) ? el._attrs[attr(k)] : undefined; },
        set: function (_, k, v) { setAttr(el, attr(k), v); return true; },
        has: function (_, k) { return has(el._attrs, attr(k)); },
        deleteProperty: function (_, k) { el.removeAttribute(attr(k)); return true; },
        ownKeys: function () { return Object.keys(el._attrs).filter(function (k) { return k.indexOf('data-') === 0; }).map(function (k) { return L.camel(k.slice(5)); }); },
        getOwnPropertyDescriptor: function (_, k) { return { value: el._attrs[attr(k)], writable: true, enumerable: true, configurable: true }; }
      });
    },
    protocol: function () { var m = /^([a-z][\w+.-]*:)/i.exec(this.href); return m ? m[1] : g.location.protocol; },
    host: function () { var m = /^(?:[a-z][\w+.-]*:)?\/\/([^\/?#]*)/i.exec(this.href); return m ? m[1] : g.location.host || ''; },
    hostname: function () { return this.host.replace(/:\d+$/, ''); },
    pathname: function () { return this.href.replace(/^(?:[a-z][\w+.-]*:)?\/\/[^\/?#]*/i, '').replace(/[?#].*$/, ''); },
    sheet: function () { return this.localName === 'style' || this.localName === 'link' ? this.__sheet || hide(this, '__sheet', new Sheet(this)) : null; }
  });
  function ClassList(el) { hide(this, 'el', el); }
  function classes(el) { return (el._attrs['class'] || '').split(/\s+/).filter(Boolean); }
  methods(ClassList.prototype, {
    contains: function (c) { return (' ' + (this.el._attrs['class'] || '').replace(/\s+/g, ' ') + ' ').indexOf(' ' + c + ' ') >= 0; },
    add: function () { var c = classes(this.el); for (var i = 0; i < arguments.length; i++) if (c.indexOf(arguments[i]) < 0) c.push(arguments[i]); setAttr(this.el, 'class', c.join(' ')); },
    remove: function () { var gone = Array.prototype.slice.call(arguments); setAttr(this.el, 'class', classes(this.el).filter(function (c) { return gone.indexOf(c) < 0; }).join(' ')); },
    toggle: function (c, on) { if (on === undefined) on = !this.contains(c); if (on) this.add(c); else this.remove(c); return on; },
    replace: function (a, b) { if (!this.contains(a)) return false; this.remove(a); this.add(b); return true; },
    item: function (i) { return classes(this.el)[i] || null; }, toString: function () { return this.el.className; },
    forEach: function (fn, self) { classes(this.el).forEach(fn, self); }
  });
  getters(ClassList.prototype, { length: function () { return classes(this.el).length; }, value: function () { return this.el.className; } });
  function Sheet(owner) { this.ownerNode = owner; this.href = owner._attrs.href || null; this.disabled = false; this.type = 'text/css'; this.cssRules = list([]); this.rules = this.cssRules; this.media = { mediaText: '' }; }
  methods(Sheet.prototype, {
    insertRule: function (r, at) { at = at === undefined ? 0 : at; this.cssRules.splice(at, 0, { cssText: String(r), selectorText: String(r).split('{')[0].trim(), type: /^@/.test(r) ? 7 : 1, style: {} }); L.addCSS(r, ''); return at; },
    addRule: function (sel, body) { this.insertRule(sel + '{' + body + '}', this.cssRules.length); return -1; },
    deleteRule: function (i) { this.cssRules.splice(i, 1); }
  });

  function makeElement(tag) {
    tag = String(tag).toLowerCase();
    var el;
    if (tag === 'canvas') {
      // The host's own canvas, which knows how to draw, given an element's surface.
      el = hostElement.call(doc, 'canvas');
      for (var p = Element.prototype; p && p !== Object.prototype; p = Object.getPrototypeOf(p)) Object.getOwnPropertyNames(p).forEach(function (k) {
        if (k !== 'constructor' && k !== 'width' && k !== 'height' && k !== 'getContext' && !(k in el && /^(toDataURL|toBlob)$/.test(k))) {
          if (!has(el, k) || !el.__grafted || !el.__grafted[k]) { try { Object.defineProperty(el, k, Object.getOwnPropertyDescriptor(p, k)); (el.__grafted || hide(el, '__grafted', {}))[k] = true; } catch (e) {} }
        }
      });
      el.nodeType = 1; el.nodeName = 'CANVAS'; el.parentNode = null; el.childNodes = list([]);
      delete el.style;
      Object.defineProperty(el, 'style', Object.getOwnPropertyDescriptor(Element.prototype, 'style'));
      // The native host canvas may expose a 2D/WebGL context; keep it when it
      // works. Fall back to the DOM-side 2D shim (used by Tyrano plugins for
      // offscreen hit tests) when the host element has no usable 2D context.
      var _hostGetContext = typeof el.getContext === 'function' ? el.getContext.bind(el) : null;
      el.getContext = function (type) {
        var ctx = _hostGetContext ? _hostGetContext(type) : null;
        if (ctx) return ctx;
        return Element.prototype.getContext.call(this, type);
      };
    } else el = make(Element.prototype, 1, tag.toUpperCase());
    el.localName = tag;
    try { el.tagName = tag.toUpperCase(); } catch (e) {}
    hide(el, '_attrs', {}); hide(el, '__st', {}); hide(el.__st, '__el', el);
    if (tag === 'video' || tag === 'audio') media(el);
    if (tag === 'iframe') el.contentWindow = null;
    return el;
  }
  // No decoder on this host: a video ends as soon as it is played, so that a scene that waits for it goes on.
  function media(el) {
    el.paused = true; el.ended = false; el.volume = 1; el.muted = false; el.currentTime = 0; el.duration = 0; el.readyState = 4; el.playbackRate = 1;
    el.play = function () { el.paused = false; g.setTimeout(function () { fire(el, 'playing'); if (!el.loop) { el.ended = true; el.paused = true; fire(el, 'ended'); } }, 0); return Promise.resolve(); };
    el.pause = function () { el.paused = true; fire(el, 'pause'); };
    el.load = function () { g.setTimeout(function () { fire(el, 'loadeddata'); fire(el, 'canplay'); fire(el, 'canplaythrough'); }, 0); };
    el.canPlayType = function () { return ''; };
  }
  function local(url) { return /^(data:|blob:|\w+:\/\/)/.test(url) ? url : String(url).replace(/[?#].*$/, ''); }
  function loadImage(el) {
    var turn = (el.__turn || 0) + 1, url = el._attrs.src;
    hide(el, '__turn', turn); hide(el, '__h', 0); el.complete = false; el.naturalWidth = el.naturalHeight = 0;
    if (!url) return;
    g.setTimeout(function () {
      if (el.__turn !== turn) return;
      var i = L.image(local(url));
      el.complete = true; el.__h = i.__h; el.naturalWidth = i.width; el.naturalHeight = i.height;
      touch();
      if (!i.__h) g.console.warn('[Tyrano] no image: ' + url.slice(0, 120));
      fire(el, i.__h ? 'load' : 'error');
    }, 0);
  }
  methods(Element.prototype, { decode: function () { return Promise.resolve(); } });
  function readText(path) { return L.read(path); }
  function loadSheet(el) {
    var href = el._attrs.href;
    if (!href || !/stylesheet/i.test(el._attrs.rel || '') || el.__loaded === href) return;
    hide(el, '__loaded', href);
    href = local(href);
    var text = readText(href);
    if (text !== null) L.addCSS(text, href.replace(/[^/]*$/, ''));
    g.setTimeout(function () { fire(el, text === null ? 'error' : 'load'); }, 0);
  }
  function runScript(el) {
    var type = el._attrs.type || '';
    if (el.__ran || !(type === '' || /javascript|ecmascript/i.test(type)) || (!el._attrs.src && !el.textContent)) return;
    hide(el, '__ran', true);
    function run(code, name) {
      var before = doc.currentScript;
      doc.currentScript = el;
      try { (0, eval)(code + (name ? '\n//# sourceURL=' + name : '')); } catch (e) { report(name || 'inline script', e); }
      doc.currentScript = before;
    }
    if (!el._attrs.src) { run(el.textContent); return; }
    g.setTimeout(function () {
      var code = readText(local(el._attrs.src));
      if (code === null) { fire(el, 'error'); return; }
      run(code, el._attrs.src);
      fire(el, 'load');
    }, 0);
  }

  // ---- HTML ---------------------------------------------------------------
  var ENTITIES = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: '\u00a0', copy: '\u00a9', reg: '\u00ae', hellip: '\u2026', mdash: '\u2014', ndash: '\u2013',
                   times: '\u00d7', laquo: '\u00ab', raquo: '\u00bb', larr: '\u2190', rarr: '\u2192', uarr: '\u2191', darr: '\u2193', hearts: '\u2665' };
  function decode(s) {
    if (s.indexOf('&') < 0) return s;
    return s.replace(/&(?:#x([\da-f]+)|#(\d+)|(\w+));/gi, function (whole, hex, dec, name) {
      if (hex) return String.fromCodePoint(parseInt(hex, 16));
      if (dec) return String.fromCodePoint(parseInt(dec, 10));
      return has(ENTITIES, name) ? ENTITIES[name] : whole;
    });
  }
  function escape(s, quote) { s = String(s).replace(/&/g, '&amp;').replace(/\u00a0/g, '&nbsp;'); return quote ? s.replace(/"/g, '&quot;') : s.replace(/</g, '&lt;').replace(/>/g, '&gt;'); }
  function serialize(n) {
    if (n.nodeType === 3) return n.parentNode && /^(script|style)$/.test(n.parentNode.localName) ? n.data : escape(n.data);
    if (n.nodeType === 8) return '<!--' + n.data + '-->';
    var s = '<' + n.localName, css = cssText(n);
    for (var k in n._attrs) s += ' ' + k + '="' + escape(n._attrs[k], true) + '"';
    if (css) s += ' style="' + escape(css, true) + '"';
    s += '>';
    return VOID[n.localName] ? s : s + n.childNodes.map(serialize).join('') + '</' + n.localName + '>';
  }
  // Tags whose start closes an open one of the same kind.
  var CLOSES = { li: /^li$/, option: /^option$/, tr: /^(tr|td|th)$/, td: /^(td|th)$/, th: /^(td|th)$/, dt: /^(dt|dd)$/, dd: /^(dt|dd)$/, p: /^p$/, div: /^p$/, ul: /^p$/, ol: /^p$/ };
  function parseFragment(html, scriptsStay) {
    var f = makeFragment(), stack = [f], i = 0;
    html = html === null || html === undefined ? '' : String(html);
    function top() { return stack[stack.length - 1]; }
    function add(n) { n.parentNode = top(); top().childNodes.push(n); }
    while (i < html.length) {
      var lt = html.indexOf('<', i);
      while (lt >= 0 && !/^<[a-z!?/]/i.test(html.substr(lt, 2))) lt = html.indexOf('<', lt + 1);
      if (lt < 0) lt = html.length;
      if (lt > i) { add(makeText(decode(html.slice(i, lt)))); i = lt; continue; }
      if (html.substr(i, 4) === '<!--') { var end = html.indexOf('-->', i + 4); if (end < 0) end = html.length; add(makeComment(html.slice(i + 4, end))); i = end + 3; continue; }
      if (/[!?]/.test(html.charAt(i + 1))) { i = html.indexOf('>', i) + 1 || html.length; continue; }
      if (html.charAt(i + 1) === '/') {
        var gt = html.indexOf('>', i); if (gt < 0) gt = html.length;
        var name = html.slice(i + 2, gt).trim().toLowerCase();
        i = gt + 1;
        for (var s = stack.length - 1; s > 0; s--) if (stack[s].localName === name) { stack.length = s; break; }
        if (s === 0 && name === 'br') add(makeElement('br'));
        continue;
      }
      var m = /^<([a-z][^\s/>]*)/i.exec(html.slice(i, i + 80)), el = makeElement(m[1]), tag = el.localName, at = i + m[0].length;
      var attr = /[\s/]*(?:(>)|([^\s=>/]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]*)))?)/g, a;
      attr.lastIndex = at;
      var pending = [];
      while ((a = attr.exec(html))) {
        at = attr.lastIndex;
        if (a[1]) break;
        pending.push([a[2], decode(a[3] !== undefined ? a[3] : a[4] !== undefined ? a[4] : a[5] || '')]);
      }
      if (!a) at = html.length;
      pending.forEach(function (p) { if (!has(el._attrs, p[0].toLowerCase())) setAttr(el, p[0], p[1]); });
      if (CLOSES[tag] && stack.length > 1 && CLOSES[tag].test(top().localName)) stack.pop();
      add(el);
      i = at;
      if (VOID[tag]) continue;
      if (RAW[tag]) {
        var close = html.toLowerCase().indexOf('</' + tag, i);
        if (close < 0) close = html.length;
        var raw = html.slice(i, close);
        if (raw) { var t = makeText(tag === 'script' || tag === 'style' ? raw : decode(raw)); t.parentNode = el; el.childNodes.push(t); }
        if (tag === 'script' && scriptsStay) hide(el, '__ran', true); // as with innerHTML
        i = html.indexOf('>', close) + 1 || html.length;
        continue;
      }
      if (!(/\/>$/.test(html.slice(Math.max(0, at - 2), at)) && /^(path|rect|circle|line|polygon|use|g|stop)$/.test(tag))) stack.push(el);
    }
    return f;
  }

  // ---- the document -------------------------------------------------------
  Object.setPrototypeOf(doc, Object.create(Node.prototype, {}));
  var fresh = { nodeType: 9, nodeName: '#document', parentNode: null, childNodes: list([]), defaultView: g, readyState: 'loading', currentScript: null, hidden: false,
                visibilityState: 'visible', title: '', cookie: '', characterSet: 'UTF-8', compatMode: 'CSS1Compat', referrer: '', fullscreenElement: null, fullscreenEnabled: false };
  Object.getOwnPropertyNames(doc).forEach(function (k) { if (k !== 'location') try { delete doc[k]; } catch (e) {} });
  for (var k in fresh) doc[k] = fresh[k];
  hide(doc, '__hostElement', hostElement);
  methods(doc, parentMethods); getters(doc, parentGetters);
  methods(doc, {
    createElement: function (t) { return makeElement(t); }, createElementNS: function (ns, t) { return makeElement(t); },
    createTextNode: function (t) { return makeText(t); }, createComment: function (t) { return makeComment(t); }, createDocumentFragment: function () { return makeFragment(); },
    createEvent: function () { return new Event(''); }, createRange: function () { return { createContextualFragment: function (h) { return parseFragment(h); }, selectNodeContents: function () {}, setStart: function () {}, setEnd: function () {}, getBoundingClientRect: function () { return L.rect(doc.body); } }; },
    getElementById: function (id) { id = String(id); return (function find(n) { for (var i = 0; i < n.childNodes.length; i++) { var c = n.childNodes[i]; if (c.nodeType !== 1) continue; if (c._attrs.id === id) return c; c = find(c); if (c) return c; } return null; })(doc); },
    getElementsByName: function (n) { return all(doc, function (e) { return e._attrs.name === String(n); }); },
    elementsFromPoint: function (x, y) { return L.elementsAt(x, y); }, elementFromPoint: function (x, y) { return L.elementsAt(x, y)[0] || null; },
    adoptNode: function (n) { return n; }, importNode: function (n, deep) { return n.cloneNode(deep); }, hasFocus: function () { return true; }, execCommand: function () { return false; },
    write: function (h) { doc.body.insertAdjacentHTML('beforeend', h); }, open: function () {}, close: function () {}, exitFullscreen: function () { return Promise.resolve(); }, getSelection: function () { return { removeAllRanges: function () {}, toString: function () { return ''; } }; }
  });
  getters(doc, {
    documentElement: function () { return doc.childNodes[0] || null; },
    styleSheets: function () { return list(all(doc, function (e) { return e.localName === 'style' || e.localName === 'link'; }).map(function (e) { return e.sheet; })); },
    images: function () { return doc.getElementsByTagName('img'); }, scripts: function () { return doc.getElementsByTagName('script'); }, forms: function () { return doc.getElementsByTagName('form'); },
    scrollingElement: function () { return doc.documentElement; }
  });
  if (!doc.location) doc.location = g.location;
  doc.implementation = { hasFeature: function () { return true; }, createHTMLDocument: function () { var d = makeFragment(); d.body = makeElement('body'); d.head = makeElement('head'); d.documentElement = d.body; d.createElement = doc.createElement; d.createTextNode = doc.createTextNode; d.createDocumentFragment = doc.createDocumentFragment; return d; } };
  doc.fonts = { ready: Promise.resolve(), load: function () { return Promise.resolve([]); }, check: function () { return true; }, add: function () {}, addEventListener: function () {}, forEach: function () {} };
  var html = makeElement('html'), head = makeElement('head'), body = makeElement('body');
  html.childNodes.push(head, body); head.parentNode = body.parentNode = html; doc.childNodes.push(html); html.parentNode = doc;
  doc.head = head; doc.body = doc.activeElement = body;

  // What the engine and its libraries know the browser by.
  var agent = 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';
  g.navigator.userAgent = agent; g.navigator.appVersion = agent.slice(8); g.navigator.vendor = 'Google Inc.'; g.navigator.platform = 'Linux x86_64'; g.navigator.appName = 'Netscape';
  g.navigator.language = 'ja'; g.navigator.languages = ['ja'];

  // ---- the window ---------------------------------------------------------
  ['addEventListener', 'removeEventListener', 'dispatchEvent'].forEach(function (k) { g[k] = EventTarget.prototype[k]; });
  g.window = g.self = g.top = g.parent = g; g.frames = g; g.frameElement = null; g.opener = null; g.closed = false; g.name = '';
  g.EventTarget = EventTarget; g.Node = Node; g.Element = g.HTMLElement = Element; g.Text = Text; g.Comment = Comment; g.DocumentFragment = Fragment;
  ['HTMLImageElement', 'HTMLDivElement', 'HTMLVideoElement', 'HTMLInputElement', 'HTMLScriptElement', 'SVGElement', 'NodeList', 'HTMLCollection', 'CSSRule', 'CSSImportRule', 'CSSStyleRule', 'CSSKeyframesRule', 'CSSStyleSheet', 'DOMTokenList'].forEach(function (n) { if (typeof g[n] !== 'function') g[n] = function () {}; });
  g.Image = function (w, h) { var i = makeElement('img'); if (w) i._attrs.width = String(w); if (h) i._attrs.height = String(h); return i; };
  if (!g.Audio) g.Audio = function (src) { var a = makeElement('audio'); if (src) a.src = src; return a; };
  g.scrollX = g.scrollY = g.pageXOffset = g.pageYOffset = 0; g.scrollTo = g.scroll = g.scrollBy = function () {};
  g.outerWidth = g.innerWidth; g.outerHeight = g.innerHeight;
  g.screen = { width: g.innerWidth, height: g.innerHeight, availWidth: g.innerWidth, availHeight: g.innerHeight, orientation: { angle: 0, type: 'landscape-primary', lock: function () { return Promise.resolve(); } } };
  ['MutationObserver', 'ResizeObserver', 'IntersectionObserver'].forEach(function (n) { g[n] = function () {}; methods(g[n].prototype, { observe: function () {}, unobserve: function () {}, disconnect: function () {}, takeRecords: function () { return []; } }); });
  g.matchMedia = function (q) { return { matches: L.media(q), media: q, addListener: function () {}, removeListener: function () {}, addEventListener: function () {}, removeEventListener: function () {} }; };
  g.getSelection = doc.getSelection;
  g.open = function (url) { g.console.log('[Tyrano] not opened: ' + url); return null; };
  g.close = g.focus = g.blur = g.print = g.postMessage = function () {};
  if (g.location.pathname === undefined) { g.location.pathname = '/index.html'; g.location.origin = 'app://'; g.location.host = g.location.hostname = ''; }
  if (typeof g.location.toString !== 'function' || !has(g.location, 'toString')) hide(g.location, 'toString', function () { return this.href; });
  if (typeof g.alert !== 'function') g.alert = function (m) { g.console.log('[alert] ' + m); };
  if (typeof g.confirm !== 'function') g.confirm = function (m) { g.console.log('[confirm] ' + m); return true; };
  if (typeof g.prompt !== 'function') g.prompt = function () { return null; };
  if (typeof g.navigator.vibrate !== 'function') g.navigator.vibrate = function () { return false; };
  if (!g.navigator.maxTouchPoints) g.navigator.maxTouchPoints = 0;
  // Requests read the game's files. The engine adds "?<time>" to a name to get around caches.
  function Request() {
    this.readyState = 0; this.status = 0; this.statusText = ''; this.response = this.responseText = ''; this.responseXML = null;
    this.responseType = ''; this.responseURL = ''; this.timeout = 0; this.withCredentials = false; this.upload = new EventTarget();
  }
  Request.prototype = Object.create(EventTarget.prototype);
  methods(Request.prototype, {
    open: function (method, url, async) { hide(this, '__url', String(url)); hide(this, '__async', async !== false); hide(this, '__head', /^head$/i.test(method)); this.status = 0; this.state(1); },
    state: function (n) { this.readyState = n; fire(this, 'readystatechange'); },
    setRequestHeader: function () {}, overrideMimeType: function () {}, getResponseHeader: function () { return null; }, getAllResponseHeaders: function () { return ''; },
    abort: function () { hide(this, '__turn', (this.__turn || 0) + 1); if (this.readyState > 0 && this.readyState < 4) { this.status = 0; this.state(4); fire(this, 'abort'); fire(this, 'loadend'); } this.readyState = 0; },
    send: function () {
      var self = this, turn = (this.__turn || 0) + 1;
      hide(this, '__turn', turn);
      function finish() {
        if (self.__turn !== turn) return;
        var url = local(self.__url), data = null, web = /^(https?:)?\/\//.test(url);
        if (!web) try {
          if (url.indexOf('data:') === 0) data = decodeURIComponent(url.slice(url.indexOf(',') + 1));
          else if (g.__mv_existsSync(url)) data = self.__head ? '' : /^(arraybuffer|blob)$/.test(self.responseType) ? g.__mv_readFileBytes(url) : g.__mv_readFileSync(url);
        } catch (e) {}
        if (web) { g.console.warn('[Tyrano] not requested: ' + url); self.state(4); fire(self, 'error'); fire(self, 'loadend'); return; }
        self.status = data === null ? 404 : 200; self.statusText = data === null ? 'Not Found' : 'OK'; self.responseURL = url;
        if (data !== null) {
          if (self.responseType === 'arraybuffer') self.response = data;
          else if (self.responseType === 'blob') self.response = new g.Blob([data]);
          else {
            if (data.charCodeAt(0) === 0xFEFF) data = data.slice(1);
            self.responseText = data;
            if (self.responseType === 'json') { try { self.response = JSON.parse(data); } catch (e) { self.response = null; } } else self.response = data;
          }
        }
        self.state(4); fire(self, 'load'); fire(self, 'loadend');
      }
      if (this.__async) g.setTimeout(finish, 0); else finish();
    }
  });
  ['UNSENT', 'OPENED', 'HEADERS_RECEIVED', 'LOADING', 'DONE'].forEach(function (n, i) { Request[n] = Request.prototype[n] = i; });
  g.XMLHttpRequest = Request;

  // ---- the mouse and keyboard ---------------------------------------------
  var over = null, pressed = null;
  function chain(n) { var out = []; for (; n && n.nodeType === 1; n = n.parentNode) out.push(n); return out; }
  function mouse(x, y, extra) { var o = { bubbles: true, cancelable: true, button: 0, buttons: 0, clientX: x, clientY: y, pageX: x, pageY: y, screenX: x, screenY: y, offsetX: x, offsetY: y, detail: 1, view: g, pointerType: 'mouse', pointerId: 1 }; for (var k in extra) o[k] = extra[k]; return o; }
  function click(el, init) {
    if (el.disabled) return;
    var box = el.localName === 'input' && /^(checkbox|radio)$/.test(el.type), old = el.checked;
    if (box) {
      if (el.type === 'radio') all(doc, function (o) { return o.localName === 'input' && o.type === 'radio' && o.name === el.name; }).forEach(function (o) { o.checked = o === el; });
      else el.checked = !old;
    }
    var o = mouse(0, 0, init);
    if (!el.dispatchEvent(new g.MouseEvent('click', o))) { if (box) el.checked = old; return; }
    if (box && el.checked !== old) { fire(el, 'input', { bubbles: true }); fire(el, 'change', { bubbles: true }); }
    var label = el.closest('label');
    if (label && label !== el && !box) el = label;
    if (el.localName === 'label') { var to = el.htmlFor ? doc.getElementById(el.htmlFor) : el.querySelector('input'); if (to) click(to, init); }
  }
  // type: move, down or up. button as in a MouseEvent.
  g.__tyranoMouse = function (type, x, y, button) {
    var el = doc.elementFromPoint(x, y) || doc.body, o = mouse(x, y, { button: button || 0, buttons: type === 'up' ? 0 : pressed ? 1 : 0 });
    if (el !== over && !(over && !over.isConnected && over === el)) {
      var was = over, from = chain(was), to = chain(el), init;
      over = el;
      L.hover(to);
      if (was && was.isConnected) {
        init = mouse(x, y, { relatedTarget: el });
        ['pointerout', 'mouseout'].forEach(function (t) { was.dispatchEvent(new g.MouseEvent(t, init)); });
        from.forEach(function (n) { if (to.indexOf(n) < 0) n.dispatchEvent(new g.MouseEvent('mouseleave', mouse(x, y, { bubbles: false, relatedTarget: el }))); });
      }
      init = mouse(x, y, { relatedTarget: was });
      ['pointerover', 'mouseover'].forEach(function (t) { el.dispatchEvent(new g.MouseEvent(t, init)); });
      to.reverse().forEach(function (n) { if (from.indexOf(n) < 0) n.dispatchEvent(new g.MouseEvent('mouseenter', mouse(x, y, { bubbles: false, relatedTarget: was }))); });
    }
    if (type === 'wheel') { el.dispatchEvent(new g.WheelEvent('wheel', mouse(x, y, { deltaY: button, wheelDelta: -button, deltaX: 0, deltaMode: 0 }))); return; }
    el.dispatchEvent(new g.PointerEvent('pointer' + type, o));
    var go = el.dispatchEvent(new g.MouseEvent('mouse' + type, o));
    if (type === 'down') {
      pressed = el;
      if (go) { var f = el.closest('input,textarea,select,button,a,[tabindex]'); if (f) f.focus(); else if (doc.activeElement && doc.activeElement !== doc.body) doc.activeElement.blur(); }
    } else if (type === 'up') {
      var at = pressed;
      pressed = null;
      while (at && !at.contains(el)) at = at.parentElement;
      if (!at || !at.isConnected) return;
      if (button === 2) at.dispatchEvent(new g.MouseEvent('contextmenu', o)); else if (!button) click(at, o);
    }
  };
  g.__tyranoKey = function (type, key, code, number) {
    var o = { bubbles: true, cancelable: true, key: key, code: code, keyCode: number, which: number, ctrlKey: key === 'Control', shiftKey: key === 'Shift', altKey: false, metaKey: false, repeat: false };
    var el = doc.activeElement && doc.activeElement.isConnected ? doc.activeElement : doc.body;
    if (el.dispatchEvent(new g.KeyboardEvent(type, o)) && type === 'keydown' && key === 'Enter' && /^(button|a)$/.test(el.localName)) click(el, {});
  };

  // Typed characters, with "\b" for Backspace and "\n" for Enter, go to the text box that has the focus.
  g.__tyranoType = function (text) {
    var el = doc.activeElement;
    if (!el || !el.isConnected || el.readOnly || el.disabled || !(el.localName === 'textarea' || (el.localName === 'input' && /^(text|search|password|number|email|tel|url)$/.test(el.type)))) return;
    var most = parseInt(el._attrs.maxlength, 10);
    Array.from(text).forEach(function (ch) {
      var v = Array.from(el.value);
      if (ch === '\b') { if (!v.length) return; v.pop(); }
      else if (ch === '\n' && el.localName === 'input') { fire(el, 'change', { bubbles: true }); return; }
      else if (v.length >= most) return;
      else v.push(ch);
      el.value = v.join('');
      fire(el, 'input', { bubbles: true, data: ch }, g.InputEvent);
    });
  };

  // ---- index.html ---------------------------------------------------------
  // Its head and body; the scripts in them are run one by one from outside (Tyrano#boot).
  g.__tyranoOpenPage = function () {
    var page = readText('index.html');
    if (page === null) return;
    var h = /<head[^>]*>([\s\S]*?)<\/head>/i.exec(page), b = /<body([^>]*)>([\s\S]*?)<\/body>/i.exec(page);
    if (h) head.innerHTML = h[1];
    if (b) { var probe = parseFragment('<div' + b[1] + '></div>').firstChild; for (var k in probe._attrs) setAttr(body, k, probe._attrs[k]); for (k in probe.__st) body.__st[k] = probe.__st[k]; body.innerHTML = b[2]; }
    var t = head.querySelector('title');
    if (t) doc.title = t.textContent;
  };
  g.__tyranoPageLoaded = function () {
    doc.readyState = 'interactive'; fire(doc, 'DOMContentLoaded', { bubbles: true });
    doc.readyState = 'complete'; fire(doc, 'readystatechange'); fire(g, 'load');
  };
})(typeof globalThis !== 'undefined' ? globalThis : this);
  JS
end
