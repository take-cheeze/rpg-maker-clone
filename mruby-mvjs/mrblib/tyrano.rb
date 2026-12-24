# TyranoScript support (milestone M0/M2 skeleton).
#
# TyranoScript is a *JavaScript* visual-novel engine: its logic lives in
# `tyrano/tyrano.js` and it drives `.ks` scenarios (KAG-like tag syntax) under
# a browser host. Like MV/MZ, rather than reimplement that logic in mruby we
# embed a real JavaScript engine (quickjs-ng, via mruby-mvjs) and run the
# game's own script unmodified, providing the browser/host environment it
# expects.
#
# This class is the thin Ruby orchestration layer, mirroring MV/MZ. Milestone
# M0 lands project recognition and the script inventory so the pure-Ruby logic
# is testable in the host harness without the embedded runtime. M2 (below)
# adds the boot handshake and per-frame pump against the shared QuickJS host;
# the heavy lifting (host-global shims, Canvas2D/WebGL bridge, IO, input,
# storage, audio) reuses the mvjs C++ side and is marked `# M2/M3/M4:` below.
class Tyrano
  # TyranoScript games render at 960x640 by default (the classic Tyrano canvas).
  # M2 may revisit this once a real bed is measured.
  WIDTH = 960
  HEIGHT = 640

  # The files that unambiguously mark a directory as a TyranoScript project:
  # the engine entry script and the page entry. (A minimal deployed bed may
  # omit sources, so scripts/tyrano/tyrano_probe.rb also accepts an index.html
  # alone; here we require the engine script for the maker layer.)
  REQUIRED_MARKERS = ["tyrano/tyrano.js", "index.html"].freeze

  # The TyranoScript engine is a single bundled file (unlike MV's modular
  # rpg_*.js). It is loaded once; the game's scenarios are `.ks` files under
  # data/scenario/, parsed by the shared KAG lexer (scripts/kag/kag_scenario.rb).
  CORE_SCRIPTS = ["tyrano/tyrano.js"].freeze

  # Limited jQuery-compatible DOM layer installed before the engine scripts.
  # Tyrano is a jQuery/DOM application; the fetched jQuery 3.6 cannot boot on
  # the host's stub DOM (its load-time feature detection needs nodeType,
  # createDocumentFragment and cloneNode/lastChild), so this provides the
  # subset Tyrano's core calls: a small DOM tree with HTML parsing and simple
  # selectors, the $.fn methods, events, $.ajax/getScript backed by the host's
  # local-file XHR, and $.extend/trim/each. It also loads index.html's
  # head/body into the DOM, since the host does not parse the page.
  JQUERY_SHIM_JS = <<-'JS'
// Limited jQuery-compatible layer for TyranoScript on the mruby-mvjs host.
// Replaces the fetched jQuery 3.6: jQuery's load-time feature detection needs a
// real browser DOM (nodeType/createDocumentFragment/cloneNode/lastChild), while
// Tyrano's core only uses a bounded DOM/event/ajax surface.
(function (g) {
  var doc = g.document;

  // ---- mini DOM -----------------------------------------------------------
  var VOID = { img:1, input:1, br:1, hr:1, meta:1, link:1, source:1, embed:1,
               area:1, base:1, col:1, param:1, track:1, wbr:1 };

  function camel(name) {
    return String(name).replace(/-([a-z])/g, function (_, c) { return c.toUpperCase(); });
  }

  function upgradeNode(el, tag) {
    if (el.__jq) return el;
    el.__jq = true;
    el.nodeType = el.nodeType || 1;
    el.nodeName = el.nodeName || String(tag).toUpperCase();
    el.tagName = el.tagName || String(tag).toUpperCase();
    el.ownerDocument = doc;
    el.parentNode = el.parentNode || null;
    el.childNodes = el.childNodes || [];
    el._attrs = el._attrs || {};
    el._listeners = el._listeners || {};
    if (!el.style) el.style = {};
    if (!el.style.setProperty) {
      var addStyleApi = function (style, name, fn) {
        try { Object.defineProperty(style, name, { value: fn, configurable: true, enumerable: false }); } catch (e) { style[name] = fn; }
      };
      addStyleApi(el.style, '_el', el);
      addStyleApi(el.style, 'setProperty', function (k, v) {
        this[camel(k)] = v;
        if (/animation(-duration)?$/i.test(String(k))) scheduleAnimationEnd(this._el);
      });
      addStyleApi(el.style, 'removeProperty', function (k) { var old = this[camel(k)]; delete this[camel(k)]; return old || ''; });
      addStyleApi(el.style, 'getPropertyValue', function (k) { return this[camel(k)] === undefined ? '' : this[camel(k)]; });
    }
    if (!el.sheet) el.sheet = { cssRules: [], insertRule: function (r) { this.cssRules.push(r); try { if (g.__tyranoAddCSS) g.__tyranoAddCSS(r); } catch (e) {} return this.cssRules.length; }, deleteRule: function () {} };
    if (!el.classList) {
      el.classList = {
        add: function () { for (var i=0;i<arguments.length;i++) addClass(el, arguments[i]); },
        remove: function () { for (var i=0;i<arguments.length;i++) removeClass(el, arguments[i]); },
        toggle: function (c, force) {
          var has = hasClass(el, c);
          var want = force === undefined ? !has : !!force;
          if (want) addClass(el, c); else removeClass(el, c);
          return want;
        },
        contains: function (c) { return hasClass(el, c); }
      };
    }
    installNodeMethods(el);
    return el;
  }

  function elemChildren(el) {
    var out = [];
    for (var i = 0; i < el.childNodes.length; i++)
      if (el.childNodes[i].nodeType === 1) out.push(el.childNodes[i]);
    return out;
  }

  function addChild(parent, node) {
    if (node.parentNode) removeChild(node.parentNode, node);
    node.parentNode = parent;
    parent.childNodes.push(node);
    syncChildren(parent);
    return node;
  }

  function syncChildren(el) {
    el.children = elemChildren(el);
    el.firstChild = el.childNodes[0] || null;
    el.lastChild = el.childNodes[el.childNodes.length - 1] || null;
    for (var i = 0; i < el.childNodes.length; i++) {
      el.childNodes[i].previousSibling = i > 0 ? el.childNodes[i - 1] : null;
      el.childNodes[i].nextSibling = i + 1 < el.childNodes.length ? el.childNodes[i + 1] : null;
    }
  }

  function removeChild(parent, node) {
    var i = parent.childNodes.indexOf(node);
    if (i >= 0) parent.childNodes.splice(i, 1);
    node.parentNode = null;
    syncChildren(parent);
    return node;
  }

  function installNodeMethods(el) {
    el.appendChild = function (c) { return addChild(this, c); };
    el.insertBefore = function (c, ref) {
      if (c.parentNode) removeChild(c.parentNode, c);
      var i = ref ? this.childNodes.indexOf(ref) : -1;
      if (i < 0) { this.childNodes.push(c); }
      else { this.childNodes.splice(i, 0, c); }
      c.parentNode = this;
      syncChildren(this);
      return c;
    };
    el.removeChild = function (c) { return removeChild(this, c); };
    el.replaceChild = function (n, o) {
      var i = this.childNodes.indexOf(o);
      if (i >= 0) { this.childNodes[i] = n; n.parentNode = this; o.parentNode = null; }
      syncChildren(this);
      return o;
    };
    el.setAttribute = function (k, v) {
      var key = String(k).toLowerCase();
      this._attrs[key] = String(v);
      if (key === 'style') parseStyle(this, v);
      if (key === 'src' && String(this.tagName).toUpperCase() === 'IMG') loadElementImage(this, String(v));
    };
    el.getAttribute = function (k) {
      var key = String(k).toLowerCase();
      return Object.prototype.hasOwnProperty.call(this._attrs, key) ? this._attrs[key] : null;
    };
    el.removeAttribute = function (k) { delete this._attrs[String(k).toLowerCase()]; };
    el.hasAttribute = function (k) { return Object.prototype.hasOwnProperty.call(this._attrs, String(k).toLowerCase()); };
    el.addEventListener = function (t, fn) {
      if (!this._listeners[t]) this._listeners[t] = [];
      this._listeners[t].push(fn);
    };
    el.removeEventListener = function (t, fn) {
      var a = this._listeners[t] || [];
      var i = a.indexOf(fn);
      if (i >= 0) a.splice(i, 1);
    };
    el.dispatchEvent = function (ev) { return jqTrigger(this, ev && ev.type || '', ev); };
    el.cloneNode = function (deep) {
      var c = upgradeNode(makeElement(String(this.tagName || '').toLowerCase()), String(this.tagName || '').toLowerCase());
      if (this.nodeType !== 1) { c.nodeType = this.nodeType; c.nodeValue = this.nodeValue; c.textContent = this.textContent; return c; }
      c._attrs = cloneObj(this._attrs);
      c.style = cloneObj(this.style);
      if (this.className !== undefined) c.className = this.className;
      c.id = this.id || '';
      if (deep) for (var i = 0; i < this.childNodes.length; i++) {
        var ch = this.childNodes[i];
        if (ch && typeof ch.cloneNode === 'function') addChild(c, ch.cloneNode(true));
        else addChild(c, makeText(ch && ch.nodeValue != null ? ch.nodeValue : (ch ? ch.textContent : '')));
      }
      return c;
    };
    el.getElementsByTagName = function (t) {
      var out = [];
      var lower = String(t).toLowerCase();
      walk(this, function (n) {
        if (n.nodeType === 1 && (lower === '*' || String(n.tagName).toLowerCase() === lower)) out.push(n);
      });
      return out;
    };
    el.getElementsByClassName = function (c) {
      var out = [];
      walk(this, function (n) { if (n.nodeType === 1 && hasClass(n, c)) out.push(n); });
      return out;
    };
    el.querySelectorAll = function (s) { return query(this, s); };
    el.querySelector = function (s) { return query(this, s)[0] || null; };
    el.focus = function () {};
    el.blur = function () {};
    el.click = function () { return jqTrigger(this, 'click'); };
    function _mvPx(v) {
      if (v === undefined || v === null || v === '') return 0;
      var n = parseFloat(String(v).replace('px', ''));
      return isFinite(n) ? n : 0;
    }
    function _mvSize(self, prop, cssProp) {
      if (self.style && self.style[cssProp] && self.style[cssProp] !== 'auto') return _mvPx(self.style[cssProp]);
      if (prop === 'width' && typeof self.width === 'number') return self.width || 0;
      if (prop === 'height' && typeof self.height === 'number') return self.height || 0;
      return 0;
    }
    function _mvBaseRect(el) {
      // Walk up ancestors to find a positioned/sized box without recursing
      // into text-rect estimation.
      var cur = el;
      var left = 0;
      var top = 0;
      while (cur && cur.nodeType === 1) {
        var st = cur.style || {};
        var w = _mvSize(cur, 'width', 'width');
        var h = _mvSize(cur, 'height', 'height');
        if (w > 0 || h > 0) {
          left += _mvPx(st.left);
          top += _mvPx(st.top);
          return { left: left, top: top, width: w, height: h };
        }
        left += _mvPx(st.left);
        top += _mvPx(st.top);
        cur = cur.parentNode;
      }
      return { left: left, top: top, width: 0, height: 0 };
    }
    function _mvCharWidth(ch, fs) {
      if (!ch) return 0;
      var c = ch.charCodeAt(0);
      // Rough wide/fullwidth heuristic (CJK, kana, hangul, fullwidth forms).
      if ((c >= 0x2E80 && c <= 0x9FFF) || (c >= 0xAC00 && c <= 0xD7AF) ||
          (c >= 0xF900 && c <= 0xFAFF) || (c >= 0xFE10 && c <= 0xFE6F) ||
          (c >= 0xFF01 && c <= 0xFF60) || (c >= 0xFFE0 && c <= 0xFFE6) ||
          (c >= 0x3000 && c <= 0x303F) || (c >= 0x3040 && c <= 0x30FF)) {
        return fs;
      }
      return fs * 0.6;
    }
    function _mvTextWidth(txt, fs) {
      var w = 0;
      var s = String(txt || '');
      for (var i = 0; i < s.length; i++) w += _mvCharWidth(s.charAt(i), fs);
      return w;
    }
    function _mvTextRect(self) {
      var st = self.style || {};
      var txt = '';
      try { txt = String(self.textContent || ''); } catch (e) { txt = ''; }
      if (!txt) return null;
      var fs = _mvPx(st.fontSize);
      if (!fs) fs = 16;
      var lh = _mvPx(st.lineHeight);
      if (!lh) lh = fs * 1.2;
      // Estimate horizontal position by walking preceding siblings in the
      // same parent and accumulating their rendered text widths. This gives
      // distinct rects to inline choice links ([link]... [link]) that have no
      // explicit layout in the mini-DOM.
      var parent = self.parentNode;
      var baseLeft = 0;
      var baseTop = 0;
      var x = 0;
      if (parent && parent.nodeType === 1) {
        var br = _mvBaseRect(parent);
        baseLeft = br.left;
        baseTop = br.top;
        var kids = parent.childNodes || [];
        for (var i = 0; i < kids.length; i++) {
          var c = kids[i];
          if (c === self) break;
          if (!c) continue;
          var tag = c.tagName ? String(c.tagName).toUpperCase() : '';
          var brs = 0;
          if (tag === 'BR') {
            brs = 1;
          } else if (c.querySelectorAll) {
            try { brs = c.querySelectorAll('br').length; } catch (e3) { brs = 0; }
          }
          if (brs > 0) {
            x = 0;
            baseTop += lh * brs;
            var ctBr = '';
            try { ctBr = String(c.textContent || ''); } catch (e4) { ctBr = ''; }
            if (ctBr) {
              var cfsBr = (c.style && _mvPx(c.style.fontSize)) || fs;
              x += ctBr.length * cfsBr * 0.6;
            }
            continue;
          }
          var ct = '';
          try { ct = String(c.textContent || ''); } catch (e2) { ct = ''; }
          if (!ct) continue;
          var cfs = (c.style && _mvPx(c.style.fontSize)) || fs;
          x += _mvTextWidth(ct, cfs);
        }
      }
      var width = Math.max(1, _mvTextWidth(txt, fs));
      var height = Math.max(1, lh);
      return { left: baseLeft + x, top: baseTop, right: baseLeft + x + width, bottom: baseTop + height, width: width, height: height };
    }
    el.getBoundingClientRect = function () {
      var st = this.style || {};
      var left = _mvPx(st.left);
      var top = _mvPx(st.top);
      var width = _mvSize(this, 'width', 'width');
      var height = _mvSize(this, 'height', 'height');
      if (width <= 0 && height <= 0) {
        var cls = (this._attrs && this._attrs['class']) || '';
        if (cls.indexOf('event-setting-element') >= 0) {
          var est = _mvTextRect(this);
          if (est) return est;
        }
      }
      var right = (st.right !== undefined && st.right !== '' && st.right !== 'auto' && (!st.left || st.left === 'auto'))
        ? (0 - _mvPx(st.right) - width) : (left + width);
      var bottom = (st.bottom !== undefined && st.bottom !== '' && st.bottom !== 'auto' && (!st.top || st.top === 'auto'))
        ? (0 - _mvPx(st.bottom) - height) : (top + height);
      return { left: left, top: top, right: left + width, bottom: top + height, width: width, height: height };
    };
    try {
      Object.defineProperty(el, 'offsetWidth', { configurable: true, get: function () { return _mvSize(this, 'width', 'width'); } });
      Object.defineProperty(el, 'offsetHeight', { configurable: true, get: function () { return _mvSize(this, 'height', 'height'); } });
      Object.defineProperty(el, 'clientWidth', { configurable: true, get: function () { return _mvSize(this, 'width', 'width'); } });
      Object.defineProperty(el, 'clientHeight', { configurable: true, get: function () { return _mvSize(this, 'height', 'height'); } });
      Object.defineProperty(el, 'scrollWidth', { configurable: true, get: function () { return _mvSize(this, 'width', 'width'); } });
      Object.defineProperty(el, 'scrollHeight', { configurable: true, get: function () { return _mvSize(this, 'height', 'height'); } });
      Object.defineProperty(el, 'offsetLeft', { configurable: true, get: function () { return _mvPx((this.style || {}).left); } });
      Object.defineProperty(el, 'offsetTop', { configurable: true, get: function () { return _mvPx((this.style || {}).top); } });
    } catch (e) {}
    el.remove = function () { if (this.parentNode) removeChild(this.parentNode, this); };
    Object.defineProperty(el, 'src', {
      configurable: true,
      get: function () { return this._attrs['src'] || ''; },
      set: function (v) {
        this._attrs['src'] = String(v);
        if (String(this.tagName).toUpperCase() === 'IMG') loadElementImage(this, String(v));
      }
    });
    Object.defineProperty(el, 'className', {
      configurable: true,
      get: function () { return this._attrs['class'] || ''; },
      set: function (v) { this._attrs['class'] = String(v); }
    });
    Object.defineProperty(el, 'id', {
      configurable: true,
      get: function () { return this._attrs['id'] || ''; },
      set: function (v) { this._attrs['id'] = String(v); }
    });
    Object.defineProperty(el, 'textContent', {
      configurable: true,
      get: function () {
        if (this.nodeType === 3 || this.nodeType === 8) return this.nodeValue || '';
        var s = '';
        for (var i = 0; i < this.childNodes.length; i++) s += this.childNodes[i].textContent;
        return s;
      },
      set: function (v) {
        this.childNodes = [];
        var t = makeText(String(v));
        addChild(this, t);
      }
    });
    Object.defineProperty(el, 'innerText', {
      configurable: true,
      get: function () { return this.textContent; },
      set: function (v) { this.textContent = v; }
    });
    Object.defineProperty(el, 'innerHTML', {
      configurable: true,
      get: function () { return serializeChildren(this); },
      set: function (v) {
        this.childNodes = [];
        parseHTMLInto(this, String(v));
        syncChildren(this);
      }
    });
    Object.defineProperty(el, 'outerHTML', {
      configurable: true,
      get: function () {
        if (this.nodeType === 3) return escapeText(this.nodeValue || '');
        return '<' + String(this.tagName || '').toLowerCase() + attrsToString(this) + '>' +
          serializeChildren(this) + '</' + String(this.tagName || '').toLowerCase() + '>';
      },
      set: function (v) {
        if (!this.parentNode) return;
        var holder = makeElement('div');
        holder.innerHTML = String(v);
        var frag = holder.childNodes.slice();
        for (var i = 0; i < frag.length; i++) this.parentNode.insertBefore(frag[i], this);
        removeChild(this.parentNode, this);
      }
    });
    syncChildren(el);
    return el;
  }

  function makeText(t) {
    var n = { nodeType: 3, nodeName: '#text', nodeValue: String(t), textContent: String(t), parentNode: null, childNodes: [] };
    return n;
  }
  function makeComment(t) {
    var n = { nodeType: 8, nodeName: '#comment', nodeValue: String(t), textContent: '', parentNode: null, childNodes: [] };
    return n;
  }
  function makeFragment() {
    var n = { nodeType: 11, nodeName: '#fragment', parentNode: null, childNodes: [] };
    return n;
  }
  function makeElement(tag) {
    var el = { nodeType: 1, nodeName: String(tag).toUpperCase(), tagName: String(tag).toUpperCase(),
               parentNode: null, childNodes: [], style: {}, _attrs: {}, _listeners: {}, _data: {} };
    return upgradeNode(el, tag);
  }

  function cloneObj(o) {
    var r = {};
    for (var k in o) if (Object.prototype.hasOwnProperty.call(o, k)) r[k] = o[k];
    return r;
  }
  function escapeText(s) {
    return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }
  function attrsToString(el) {
    var s = '';
    for (var k in el._attrs) if (Object.prototype.hasOwnProperty.call(el._attrs, k)) {
      s += ' ' + k + '="' + String(el._attrs[k]).replace(/"/g, '&quot;') + '"';
    }
    return s;
  }
  function serializeChildren(el) {
    var s = '';
    for (var i = 0; i < el.childNodes.length; i++) {
      var c = el.childNodes[i];
      if (c.nodeType === 3) s += escapeText(c.nodeValue || '');
      else if (c.nodeType === 8) s += '<!--' + (c.nodeValue || '') + '-->';
      else s += c.outerHTML;
    }
    return s;
  }
  // <img> src assignment: decode through the host's image loader (the same
  // __mv_imageLoad bitmap path the host Image uses) and fire jQuery's "load"
  // on the next animation frame. A missing/undecodable file resolves as a 1x1
  // transparent bitmap, matching the host Image, so preload waits don't stall.
  function loadElementImage(el, src) {
    var gen = (el._imgGen || 0) + 1;
    el._imgGen = gen;
    var h = 0;
    if (src && g.__mv_imageLoad) {
      try { h = g.__mv_imageLoad(src); } catch (e) { h = 0; }
    }
    var fire = function () {
      if (el._imgGen !== gen) return;
      if (!h && g.__mv_canvasCreate) {
        try { h = g.__mv_canvasCreate(1, 1); } catch (e) {}
      }
      el.__h = h;
      el.width = g.__mv_canvasWidth ? g.__mv_canvasWidth(h) : 0;
      el.height = g.__mv_canvasHeight ? g.__mv_canvasHeight(h) : 0;
      el.naturalWidth = el.width;
      el.naturalHeight = el.height;
      el.complete = true;
      jqTrigger(el, 'load');
    };
    if (typeof g.requestAnimationFrame === 'function') g.requestAnimationFrame(fire);
    else g.setTimeout(fire, 0);
  }

  function parseStyle(el, cssText) {
    var parts = String(cssText).split(';');
    for (var i = 0; i < parts.length; i++) {
      var idx = parts[i].indexOf(':');
      if (idx < 0) continue;
      var k = parts[i].slice(0, idx).trim();
      var v = parts[i].slice(idx + 1).trim();
      if (k) el.style[camel(k)] = v;
    }
  }
  function decodeEntities(s) {
    return s.replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>')
            .replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&#x27;/g, "'")
            .replace(/&nbsp;/g, ' ');
  }
  function parseHTMLInto(root, html) {
    var i = 0, n = html.length;
    var stack = [root];
    while (i < n) {
      if (html.charAt(i) === '<') {
        if (html.substr(i, 4) === '<!--') {
          var ce = html.indexOf('-->', i + 4);
          if (ce < 0) ce = n;
          addChild(stack[stack.length - 1], makeComment(html.slice(i + 4, ce)));
          i = ce + 3;
          continue;
        }
        if (html.charAt(i + 1) === '!' || html.charAt(i + 1) === '?') {
          var de = html.indexOf('>', i);
          i = de < 0 ? n : de + 1;
          continue;
        }
        if (html.charAt(i + 1) === '/') {
          var le = html.indexOf('>', i);
          var name = html.slice(i + 2, le).trim().toLowerCase();
          i = le < 0 ? n : le + 1;
          for (var s = stack.length - 1; s > 0; s--) {
            if (String(stack[s].tagName || '').toLowerCase() === name) { stack.length = s; break; }
          }
          continue;
        }
        // opening tag
        var gt = i + 1, quote = null;
        while (gt < n) {
          var ch = html.charAt(gt);
          if (quote) { if (ch === quote) quote = null; }
          else if (ch === '"' || ch === "'") quote = ch;
          else if (ch === '>') break;
          gt++;
        }
        var raw = html.slice(i + 1, gt);
        i = gt + 1;
        var selfClose = /\/\s*$/.test(raw);
        if (selfClose) raw = raw.replace(/\/\s*$/, '');
        var m = raw.match(/^\s*([A-Za-z0-9:_-]+)/);
        if (!m) continue;
        var tag = m[1].toLowerCase();
        var rest = raw.slice(m[0].length);
        var el = makeElement(tag);
        var attrRe = /([^\s=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?/g;
        var am;
        while ((am = attrRe.exec(rest))) {
          var an = am[1].toLowerCase();
          var av = am[2] !== undefined ? am[2] : am[3] !== undefined ? am[3] : am[4] !== undefined ? am[4] : '';
          av = decodeEntities(av);
          if (an === 'style') parseStyle(el, av);
          else el._attrs[an] = av;
        }
        addChild(stack[stack.length - 1], el);
        if (tag === 'img' && el._attrs['src']) loadElementImage(el, el._attrs['src']);
        if (!selfClose && !VOID[tag]) stack.push(el);
      } else {
        var lt = html.indexOf('<', i);
        if (lt < 0) lt = n;
        var text = decodeEntities(html.slice(i, lt));
        if (text) addChild(stack[stack.length - 1], makeText(text));
        i = lt;
      }
    }
  }
  function walk(root, fn, includeSelf) {
    if (includeSelf) fn(root);
    for (var i = 0; i < (root.childNodes || []).length; i++) {
      var c = root.childNodes[i];
      if (c.nodeType === 1) {
        fn(c);
        walk(c, fn);
      }
    }
  }

  // ---- selectors ----------------------------------------------------------
  function hasClass(el, c) {
    return (' ' + (el._attrs ? el._attrs['class'] || '' : '') + ' ').indexOf(' ' + c + ' ') >= 0;
  }
  function addClass(el, c) {
    if (!c || hasClass(el, c)) return;
    el._attrs['class'] = ((el._attrs['class'] || '') + ' ' + c).trim();
  }
  function removeClass(el, c) {
    var out = (el._attrs['class'] || '').split(/\s+/).filter(function (x) { return x && x !== c; }).join(' ');
    el._attrs['class'] = out;
  }
  function isHiddenEl(el) {
    var d = el.style && el.style.display;
    return d === 'none';
  }
  function matchesCompound(el, comp, root) {
    if (!el || el.nodeType !== 1 || !el._attrs) return false; // without: made before this shim
    var pseudo = null;
    var pm = comp.match(/:([a-z-]+)(?:\(([^)]*)\))?$/i);
    if (pm) { pseudo = [pm[1], pm[2]]; comp = comp.slice(0, pm.index); }
    var rest = comp;
    var tagM = rest.match(/^([A-Za-z0-9_-]+|\*)/);
    if (tagM) {
      if (tagM[1] !== '*' && String(el.tagName).toLowerCase() !== tagM[1].toLowerCase()) return false;
      rest = rest.slice(tagM[0].length);
    }
    var re = /#([A-Za-z0-9_-]+)|\.([A-Za-z0-9_-]+)|\[([A-Za-z0-9_-]+)(?:([*^$~]?=)("(?:[^"]*)"|'(?:[^']*)'|[^\]]*))?\]/g;
    var m;
    while ((m = re.exec(rest))) {
      if (m[1]) { if ((el._attrs['id'] || '') !== m[1]) return false; }
      else if (m[2]) { if (!hasClass(el, m[2])) return false; }
      else if (m[3]) {
        var an = m[3].toLowerCase();
        if (!Object.prototype.hasOwnProperty.call(el._attrs, an)) return false;
        if (m[4] !== undefined) {
          var op = m[4];
          var want = String(m[5]).replace(/^["']|["']$/g, '');
          var have = String(el._attrs[an]);
          if (op === '=') { if (have !== want) return false; }
          else if (op === '*=') { if (have.indexOf(want) < 0) return false; }
          else if (op === '^=') { if (have.indexOf(want) !== 0) return false; }
          else if (op === '$=') { if (have.length < want.length || have.slice(have.length - want.length) !== want) return false; }
          else if (op === '~=') { if ((' ' + have + ' ').indexOf(' ' + want + ' ') < 0) return false; }
        }
      }
    }
    if (pseudo) {
      var p = pseudo[0].toLowerCase();
      if (p === 'focus') return el === root.__focus || (root.activeElement === el);
      if (p === 'visible') return !isHiddenEl(el);
      if (p === 'hidden') return isHiddenEl(el);
      if (p === 'checked') return !!el.checked;
      if (p === 'disabled') return !!el.disabled;
      if (p === 'selected') return !!el.selected;
      if (p === 'first' || p === 'last' || p === 'eq') return true;
    }
    return true;
  }
  function matchComplex(el, selector, root) {
    // Resolve a single group (no commas): tokens separated by space or '>'
    var tokens = selector.trim().split(/\s+/);
    var idx = tokens.length - 1;
    var cur = el;
    if (!matchesCompound(cur, tokens[idx], root)) return false;
    var wantChild = false;
    for (var t = idx - 1; t >= 0; t--) {
      if (tokens[t] === '>') { wantChild = true; continue; }
      if (wantChild) {
        cur = cur.parentNode;
        wantChild = false;
        if (!cur || !matchesCompound(cur, tokens[t], root)) return false;
      } else {
        var p = cur.parentNode;
        var found = false;
        while (p && p.nodeType === 1) {
          if (matchesCompound(p, tokens[t], root)) { cur = p; found = true; break; }
          p = p.parentNode;
        }
        if (!found) return false;
      }
    }
    return true;
  }
  function query(root, selector) {
    var groups = String(selector).split(',');
    var out = [];
    for (var gi = 0; gi < groups.length; gi++) {
      var sel = groups[gi].trim();
      if (!sel) continue;
      var pos = null;
      var pm = sel.match(/:(first|last|eq)\((?:(-?\d+)\))?$/);
      if (pm) { pos = [pm[1], pm[2]]; sel = sel.slice(0, pm.index); }
      if (sel === ':focus') {
        var active = root.activeElement || g.document.activeElement;
        if (active) out.push(active);
        continue;
      }
      var cand = [];
      walk(root, function (n) {
        if (matchComplex(n, sel, root)) cand.push(n);
      });
      if (pos) {
        if (pos[0] === 'first') cand = cand.slice(0, 1);
        else if (pos[0] === 'last') cand = cand.slice(-1);
        else if (pos[0] === 'eq') {
          var i = parseInt(pos[1] || '0', 10);
          if (i < 0) i = cand.length + i;
          cand = (i >= 0 && i < cand.length) ? [cand[i]] : [];
        }
      }
      for (var k = 0; k < cand.length; k++) if (out.indexOf(cand[k]) < 0) out.push(cand[k]);
    }
    return out;
  }

  // ---- events -------------------------------------------------------------
  function eventObj(type, data, target) {
    var ev = {
      type: type, target: target, currentTarget: target, data: data,
      _stopped: false,
      preventDefault: function () { this.defaultPrevented = true; },
      stopPropagation: function () { this._stopped = true; },
      stopImmediatePropagation: function () { this._stopped = true; this._imm = true; },
      isDefaultPrevented: function () { return !!this.defaultPrevented; }
    };
    return ev;
  }
  function jqTrigger(node, type, data, spec) {
    var ev = eventObj(type, data, node);
    if (spec) {
      for (var sk in spec) if (sk !== 'type') ev[sk] = spec[sk];
    }
    ev.originalEvent = spec || ev;
    var bubbles = true;
    if (ev.bubbles === false) bubbles = false;
    if (type === 'mouseenter' || type === 'mouseleave' || type === 'focus' || type === 'blur' || type === 'load' || type === 'unload') bubbles = false;
    var cur = node;
    while (cur) {
      var handlers = (cur._jqEvents || {})[type] || [];
      var copy = handlers.slice();
      for (var i = 0; i < copy.length; i++) {
        if (copy[i].selector) {
          var sel = copy[i].selector;
          var t = node;
          while (t && t !== cur.parentNode) {
            if (t.nodeType === 1 && matchComplex(t, sel, cur)) {
              copy[i].fn.call(t, ev);
              break;
            }
            t = t.parentNode;
          }
        } else {
          copy[i].fn.call(cur, ev);
        }
        if (ev._imm) break;
      }
      if (ev._stopped || !bubbles) break;
      cur = cur.parentNode;
    }
    return true;
  }
  function jqOn(nodes, types, selector, data, fn) {
    if (typeof selector === 'function') { fn = selector; selector = null; data = null; }
    else if (typeof data === 'function') { fn = data; data = null; }
    if (typeof types !== 'string') return nodes;
    var parts = types.split(/\s+/);
    for (var i = 0; i < nodes.length; i++) {
      var n = nodes[i];
      if (!n._jqEvents) n._jqEvents = {};
      for (var p = 0; p < parts.length; p++) {
        if (!parts[p]) continue;
        var arr = n._jqEvents[parts[p]] || (n._jqEvents[parts[p]] = []);
        for (var f = 0; f < (fn ? 1 : 0); f++) {
          arr.push({ selector: selector || null, fn: fn, data: data });
        }
      }
    }
    return nodes;
  }
  function jqOff(nodes, types, selector, fn) {
    if (typeof selector === 'function') { fn = selector; selector = null; }
    for (var i = 0; i < nodes.length; i++) {
      var n = nodes[i];
      if (!n._jqEvents) continue;
      var tps = types ? types.split(/\s+/) : Object.keys(n._jqEvents);
      for (var t = 0; t < tps.length; t++) {
        var type = tps[t];
        if (!n._jqEvents[type]) continue;
        if (!selector && !fn) { delete n._jqEvents[type]; continue; }
        n._jqEvents[type] = n._jqEvents[type].filter(function (h) {
          if (selector && h.selector !== selector) return true;
          if (fn && h.fn !== fn) return true;
          return false;
        });
      }
    }
    return nodes;
  }

  // ---- jQuery collection --------------------------------------------------
  function JQ(nodes) {
    this.length = 0;
    if (nodes) {
      if (nodes.length !== undefined && typeof nodes !== 'string' && nodes.nodeType === undefined) {
        for (var i = 0; i < nodes.length; i++) this[this.length++] = nodes[i];
      } else {
        this[this.length++] = nodes;
      }
    }
  }
  function jq(nodes) { return new JQ(nodes); }
  function $(selector, context) {
    if (selector === undefined || selector === null) return new JQ([]);
    if (typeof selector === 'function') {
      g.setTimeout(function () { selector.call(doc); }, 0);
      return new JQ([]);
    }
    if (selector instanceof JQ) return selector;
    if (typeof selector === 'string') {
      var s = selector.trim();
      if (/^<([a-z]|!--)/i.test(s)) {
        var holder = makeElement('div');
        holder.innerHTML = s;
        return new JQ(holder.childNodes.filter(function (n) { return n.nodeType === 1 || n.nodeType === 3; }));
      }
      var root = context ? (context.nodeType ? context : (context instanceof JQ ? context[0] : doc)) : doc;
      if (root && root.nodeType === 1) return new JQ(query(root, s));
      if (root && root.nodeType === 9) return new JQ(query(doc.documentElement || doc.body || doc, s));
      return new JQ(query(doc.documentElement || doc.body || doc, s));
    }
    if (selector.nodeType || selector === g || selector === doc) return new JQ([selector]);
    if (selector.length !== undefined) return new JQ(selector);
    return new JQ([selector]);
  }
  $.fn = JQ.prototype;
  $.fn.jquery = '3.6.0';

  function toNodes(arg) {
    if (arg === undefined) return [];
    if (arg instanceof JQ) { var a = []; for (var i = 0; i < arg.length; i++) a.push(arg[i]); return a; }
    if (arg.nodeType || arg === g || arg === doc) return [arg];
    if (typeof arg === 'string') return toNodes($(arg));
    if (arg.length !== undefined) { var b = []; for (var j = 0; j < arg.length; j++) b.push(arg[j]); return b; }
    return [arg];
  }

  $.fn.each = function (fn) {
    for (var i = 0; i < this.length; i++) if (fn.call(this[i], i, this[i]) === false) break;
    return this;
  };
  $.fn.get = function (i) { return i === undefined ? Array.prototype.slice.call(this) : this[i]; };
  $.fn.toArray = function () { return Array.prototype.slice.call(this); };
  $.fn.eq = function (i) { i = +i < 0 ? this.length + +i : +i; return new JQ(i >= 0 && i < this.length ? [this[i]] : []); };
  $.fn.first = function () { return this.eq(0); };
  $.fn.last = function () { return this.eq(-1); };
  $.fn.end = function () { return this.prevObject || new JQ([]); };
  $.fn.pushStack = function (nodes) { var j = new JQ(nodes); j.prevObject = this; return j; };
  $.fn.find = function (sel) {
    var out = [];
    this.each(function () {
      var r = query(this, sel);
      for (var i = 0; i < r.length; i++) if (out.indexOf(r[i]) < 0) out.push(r[i]);
    });
    return new JQ(out);
  };
  $.fn.children = function (sel) {
    var out = [];
    this.each(function () {
      for (var i = 0; i < this.childNodes.length; i++) {
        var c = this.childNodes[i];
        if (c.nodeType !== 1) continue;
        if (sel && !matchComplex(c, sel, this)) continue;
        if (out.indexOf(c) < 0) out.push(c);
      }
    });
    return new JQ(out);
  };
  $.fn.parent = function (sel) {
    var out = [];
    this.each(function () {
      var p = this.parentNode;
      if (p && p.nodeType === 1 && (!sel || matchComplex(p, sel, p)) && out.indexOf(p) < 0) out.push(p);
    });
    return new JQ(out);
  };
  $.fn.siblings = function (sel) {
    var out = [];
    this.each(function () {
      var p = this.parentNode;
      if (!p) return;
      for (var i = 0; i < p.childNodes.length; i++) {
        var c = p.childNodes[i];
        if (c === this || c.nodeType !== 1) continue;
        if (sel && !matchComplex(c, sel, p)) continue;
        if (out.indexOf(c) < 0) out.push(c);
      }
    });
    return new JQ(out);
  };
  $.fn.closest = function (sel) {
    var out = [];
    this.each(function () {
      var cur = this;
      while (cur && cur.nodeType === 1) {
        if (matchComplex(cur, sel, cur)) { if (out.indexOf(cur) < 0) out.push(cur); break; }
        cur = cur.parentNode;
      }
    });
    return new JQ(out);
  };
  $.fn.next = function () { var out = []; this.each(function () { var n = this.nextSibling; while (n && n.nodeType !== 1) n = n.nextSibling; if (n) out.push(n); }); return new JQ(out); };
  $.fn.prev = function () { var out = []; this.each(function () { var n = this.previousSibling; while (n && n.nodeType !== 1) n = n.previousSibling; if (n) out.push(n); }); return new JQ(out); };
  $.fn.index = function (el) {
    if (el === undefined) {
      var p = this[0] && this[0].parentNode;
      return p ? elemChildren(p).indexOf(this[0]) : -1;
    }
    var target = (el instanceof JQ) ? el[0] : el;
    for (var i = 0; i < this.length; i++) if (this[i] === target) return i;
    return -1;
  };
  $.fn.filter = function (sel) {
    var out = [];
    this.each(function () {
      var ok;
      if (typeof sel === 'function') ok = sel.call(this, 0, this);
      else if (sel instanceof JQ) ok = toNodes(sel).indexOf(this) >= 0;
      else ok = matchComplex(this, sel, doc);
      if (ok) out.push(this);
    });
    return new JQ(out);
  };
  $.fn.is = function (sel) {
    for (var i = 0; i < this.length; i++) {
      if (typeof sel === 'function') { if (sel.call(this[i], 0, this[i])) return true; }
      else if (matchComplex(this[i], sel, doc)) return true;
    }
    return false;
  };
  $.fn.add = function (sel) {
    var out = toNodes(this).slice();
    var more = toNodes(sel);
    for (var i = 0; i < more.length; i++) if (out.indexOf(more[i]) < 0) out.push(more[i]);
    return new JQ(out);
  };
  $.fn.map = function (fn) {
    var out = [];
    this.each(function (i) {
      var r = fn.call(this, i, this);
      if (r !== null && r !== undefined) {
        if (r.length !== undefined && typeof r !== 'string') { for (var k = 0; k < r.length; k++) out.push(r[k]); }
        else out.push(r);
      }
    });
    return new JQ(out);
  };
  $.fn.not = function (sel) {
    var out = [];
    this.each(function () {
      if (!matchComplex(this, sel, doc)) out.push(this);
    });
    return new JQ(out);
  };

  // ---- DOM manipulation ---------------------------------------------------
  function htmlToNodes(html) {
    return toNodes($(html));
  }
  $.fn.append = function () {
    for (var a = 0; a < arguments.length; a++) {
      var content = typeof arguments[a] === 'string' ? htmlToNodes(arguments[a]) : toNodes(arguments[a]);
      for (var i = 0; i < this.length; i++) {
        for (var j = 0; j < content.length; j++) addChild(this[i], content[j]);
      }
    }
    return this;
  };
  $.fn.appendTo = function (target) {
    var t = $(target);
    t.append(this);
    return this;
  };
  $.fn.prepend = function () {
    for (var a = 0; a < arguments.length; a++) {
      var content = typeof arguments[a] === 'string' ? htmlToNodes(arguments[a]) : toNodes(arguments[a]);
      for (var i = 0; i < this.length; i++) {
        for (var j = content.length - 1; j >= 0; j--) this[i].insertBefore(content[j], this[i].childNodes[0] || null);
      }
    }
    return this;
  };
  $.fn.before = function (content) {
    var nodes = typeof content === 'string' ? htmlToNodes(content) : toNodes(content);
    this.each(function () {
      if (!this.parentNode) return;
      for (var i = 0; i < nodes.length; i++) this.parentNode.insertBefore(nodes[i], this);
    });
    return this;
  };
  $.fn.after = function (content) {
    var nodes = typeof content === 'string' ? htmlToNodes(content) : toNodes(content);
    this.each(function () {
      if (!this.parentNode) return;
      var next = this.nextSibling;
      for (var i = 0; i < nodes.length; i++) this.parentNode.insertBefore(nodes[i], next);
    });
    return this;
  };
  $.fn.insertBefore = function (target) {
    var t = $(target)[0];
    this.each(function () { if (t && t.parentNode) t.parentNode.insertBefore(this, t); });
    return this;
  };
  $.fn.insertAfter = function (target) {
    var t = $(target)[0];
    this.each(function () { if (t && t.parentNode) t.parentNode.insertBefore(this, t.nextSibling); });
    return this;
  };
  $.fn.remove = function () {
    this.each(function () { if (this.parentNode) removeChild(this.parentNode, this); });
    return this;
  };
  $.fn.detach = $.fn.remove;
  $.fn.empty = function () {
    this.each(function () { this.childNodes = []; syncChildren(this); });
    return this;
  };
  $.fn.clone = function () {
    var out = [];
    this.each(function () { out.push(this.cloneNode ? this.cloneNode(true) : this); });
    return new JQ(out);
  };
  $.fn.wrap = function (html) {
    var wrapper = $(html)[0];
    this.each(function () {
      if (!this.parentNode || !wrapper) return;
      var w = wrapper.cloneNode(true);
      this.parentNode.insertBefore(w, this);
      addChild(w, this);
    });
    return this;
  };

  $.fn.html = function (v) {
    if (v === undefined) return this[0] ? (this[0].innerHTML || '') : undefined;
    this.each(function () { this.innerHTML = v; });
    return this;
  };
  $.fn.text = function (v) {
    if (v === undefined) return this.length ? this.map(function () { return this.textContent || ''; }).get().join('') : '';
    this.each(function () { this.textContent = String(v); });
    return this;
  };
  $.fn.val = function (v) {
    if (v === undefined) return this[0] ? (this[0].value !== undefined ? this[0].value : (this[0].getAttribute('value') || '')) : '';
    this.each(function () { this.value = v; this._attrs.value = String(v); });
    return this;
  };

  $.fn.attr = function (name, v) {
    if (typeof name === 'object') {
      for (var k in name) if (Object.prototype.hasOwnProperty.call(name, k)) this.attr(k, name[k]);
      return this;
    }
    if (v === undefined) {
      if (!this[0] || !this[0].getAttribute) return undefined;
      var r = this[0].getAttribute(name);
      return r === null ? undefined : r;
    }
    this.each(function () { if (this.setAttribute) this.setAttribute(name, v); });
    return this;
  };
  $.fn.removeAttr = function (name) {
    this.each(function () { if (this.removeAttribute) this.removeAttribute(name); });
    return this;
  };
  $.fn.prop = function (name, v) {
    if (v === undefined) return this[0] ? this[0][name] : undefined;
    this.each(function () { this[name] = v; });
    return this;
  };
  $.fn.data = function (key, v) {
    var el = this[0];
    if (!el) return undefined;
    if (!el._data) el._data = {};
    if (key === undefined) return el._data;
    if (v === undefined) return el._data[key];
    this.each(function () { if (!this._data) this._data = {}; this._data[key] = v; });
    return this;
  };
  $.fn.removeData = function (key) { this.each(function () { if (this._data) delete this._data[key]; }); return this; };

  $.fn.css = function (name, v) {
    if (typeof name === 'object') {
      for (var k in name) if (Object.prototype.hasOwnProperty.call(name, k)) this.css(k, name[k]);
      return this;
    }
    if (v === undefined) {
      if (!this[0]) return undefined;
      var st = this[0].style || {};
      if (name === 'width' || name === 'height') {
        var val = st[camel(name)];
        if (val !== undefined && val !== '') return val;
        return this[0][name] !== undefined ? this[0][name] : 0;
      }
      var got = st[camel(name)];
      if (got === undefined || got === '') {
        var cs = computedStyle(this[0]);
        var ck = camel(name);
        if (cs[ck] !== undefined && cs[ck] !== '') got = cs[ck];
        else if (cs[name] !== undefined && cs[name] !== '') got = cs[name];
      }
      return got === undefined ? '' : got;
    }
    var cname = camel(name);
    this.each(function () {
      if (!this.style) this.style = {};
      this.style[cname] = v;
      try { this.style.setProperty && this.style.setProperty(name, v); } catch (e) {}
      if (cname === 'animation' || cname === 'animationDuration') scheduleAnimationEnd(this);
    });
    return this;
  };
  $.fn.addClass = function (cls) {
    var list = String(cls).split(/\s+/).filter(Boolean);
    var animated = list.indexOf('animated') >= 0 || list.indexOf('animchar') >= 0;
    this.each(function () {
      for (var i = 0; i < list.length; i++) addClass(this, list[i]);
      if (animated) scheduleAnimationEnd(this);
    });
    return this;
  };
  $.fn.removeClass = function (cls) {
    var list = cls === undefined ? null : String(cls).split(/\s+/).filter(Boolean);
    this.each(function () {
      if (!list) { this._attrs['class'] = ''; return; }
      for (var i = 0; i < list.length; i++) removeClass(this, list[i]);
    });
    return this;
  };
  $.fn.hasClass = function (cls) { return this[0] ? hasClass(this[0], cls) : false; };
  $.fn.toggleClass = function (cls, force) {
    this.each(function () {
      var has = hasClass(this, cls);
      var want = force === undefined ? !has : !!force;
      if (want) addClass(this, cls); else removeClass(this, cls);
    });
    return this;
  };

  $.fn.show = function () {
    this.each(function () {
      if (!this.style) this.style = {};
      var prev = this._display;
      if (this.style.display === 'none') this.style.display = prev || 'block';
    });
    return this;
  };
  $.fn.hide = function () {
    this.each(function () {
      if (!this.style) this.style = {};
      if (this.style.display !== 'none') this._display = this.style.display;
      this.style.display = 'none';
    });
    return this;
  };
  $.fn.toggle = function (state) {
    if (state === undefined) {
      this.each(function () { var hidden = this.style && this.style.display === 'none'; if (hidden) $(this).show(); else $(this).hide(); });
    } else if (state) this.show(); else this.hide();
    return this;
  };
  $.fn.width = function (v) {
    if (v === undefined) {
      if (!this[0]) return 0;
      var el = this[0];
      var r = el.getBoundingClientRect ? el.getBoundingClientRect() : null;
      if (r && r.width) return r.width;
      if (el.style && el.style.width) return parseFloat(el.style.width) || 0;
      return el.width !== undefined ? el.width : 0;
    }
    this.css('width', typeof v === 'number' ? v + 'px' : v);
    return this;
  };
  $.fn.height = function (v) {
    if (v === undefined) {
      if (!this[0]) return 0;
      var el = this[0];
      var r = el.getBoundingClientRect ? el.getBoundingClientRect() : null;
      if (r && r.height) return r.height;
      if (el.style && el.style.height) return parseFloat(el.style.height) || 0;
      return el.height !== undefined ? el.height : 0;
    }
    this.css('height', typeof v === 'number' ? v + 'px' : v);
    return this;
  };
  $.fn.innerWidth = function () { var el = this[0]; return el ? (el.clientWidth || $(el).width()) : 0; };
  $.fn.innerHeight = function () { var el = this[0]; return el ? (el.clientHeight || $(el).height()) : 0; };
  $.fn.outerWidth = function () { var el = this[0]; return el ? (el.offsetWidth || $(el).width()) : 0; };
  $.fn.outerHeight = function () { var el = this[0]; return el ? (el.offsetHeight || $(el).height()) : 0; };
  $.fn.offset = function () {
    if (!this[0]) return null;
    var el = this[0];
    if (el.getBoundingClientRect) {
      var r = el.getBoundingClientRect();
      return { top: r.top, left: r.left };
    }
    var st = el.style || {};
    return { top: parseFloat(st.top) || 0, left: parseFloat(st.left) || 0 };
  };
  $.fn.position = function () {
    if (!this[0]) return null;
    var st = this[0].style || {};
    return { top: parseFloat(st.top) || 0, left: parseFloat(st.left) || 0 };
  };
  $.fn.scrollTop = function (v) {
    if (v === undefined) return this[0] ? (this[0].scrollTop || 0) : 0;
    this.each(function () { this.scrollTop = v; });
    return this;
  };
  $.fn.scrollLeft = function (v) {
    if (v === undefined) return this[0] ? (this[0].scrollLeft || 0) : 0;
    this.each(function () { this.scrollLeft = v; });
    return this;
  };

  // ---- events -------------------------------------------------------------
  $.fn.on = function (types, selector, data, fn) {
    if (data === undefined && fn === undefined && typeof selector === 'function') { fn = selector; selector = null; }
    else if (typeof data === 'function') { fn = data; data = null; }
    jqOn(toNodes(this), types, selector || null, data, fn);
    return this;
  };
  $.fn.off = function (types, selector, fn) { jqOff(toNodes(this), types, selector, fn); return this; };
  $.fn.bind = function (type, fn) { return this.on(type, fn); };
  $.fn.unbind = function (type, fn) { return this.off(type, fn); };
  $.fn.one = function (type, fn) {
    var self = this;
    var wrapper = function (ev) { self.off(type, wrapper); return fn.call(this, ev); };
    return this.on(type, wrapper);
  };
  $.fn.trigger = function (type, data) {
    if (type && typeof type === 'object') {
      var spec = type;
      var evType = spec.type || '';
      this.each(function () { jqTrigger(this, evType, data, spec); });
      return this;
    }
    this.each(function () { jqTrigger(this, type, data); });
    return this;
  };
  $.fn.triggerHandler = function (type, data) {
    if (!this[0]) return this;
    if (type && typeof type === 'object') jqTrigger(this[0], type.type || '', data, type);
    else jqTrigger(this[0], type, data);
    return this;
  };
  $.fn.hover = function (over, out) {
    this.each(function () {
      $(this).on('mouseenter', over);
      if (out) $(this).on('mouseleave', out);
    });
    return this;
  };
  $.fn.focus = function (fn) {
    if (fn) return this.on('focus', fn);
    this.each(function () { doc.activeElement = this; });
    return this.trigger('focus');
  };
  $.fn.blur = function (fn) {
    if (fn) return this.on('blur', fn);
    this.each(function () { if (doc.activeElement === this) doc.activeElement = doc.body; });
    return this.trigger('blur');
  };
  ['click', 'keydown', 'keyup', 'keypress', 'mousedown', 'mouseup', 'mousemove',
   'mouseenter', 'mouseleave', 'change', 'input', 'submit', 'select', 'load',
   'resize', 'scroll', 'contextmenu'].forEach(function (ev) {
    $.fn[ev] = function (arg) {
      if (typeof arg === 'function') return this.on(ev, arg);
      return this.trigger(ev, arg);
    };
  });
  $.fn.ready = function (fn) {
    if (typeof fn === 'function') g.setTimeout(function () { fn.call(doc, $); }, 0);
    return this;
  };

  // ---- effects ------------------------------------------------------------
  // The host has no CSS engine, so animations apply their end state at once
  // and fire the completion callback after the requested duration on the
  // host's timer queue (pumped by MV::JS.pump); jQuery's options-object form
  // (fadeIn({duration, complete})) and fadeTo are what Tyrano uses.
  function animationComplete(el, duration, cb) {
    if (typeof cb !== 'function') return;
    var ms = (typeof duration === 'number' && duration > 0) ? duration : 0;
    g.setTimeout(function () { cb.call(el); }, ms);
  }
  // CSS animations do not run on this host (no CSS engine), and CSS events
  // such as animationend never fire on their own. Tyrano's transitions and
  // text effects wait on animationend, so synthesize it after the element's
  // animation-duration when an animated class or animation style is applied.
  function animationDurationMs(el) {
    var st = el && el.style;
    if (!st) return 0;
    var d = st.animationDuration;
    if (!d && typeof st.animation === 'string') {
      var m = String(st.animation).match(/([\d.]+)(ms|s)\b/);
      if (m) d = m[1] + m[2];
    }
    if (!d) return 0;
    var mm = String(d).trim().match(/^([\d.]+)(ms|s)?$/);
    if (!mm) return 0;
    return parseFloat(mm[1]) * (mm[2] === 's' ? 1000 : 1);
  }
  function scheduleAnimationEnd(el) {
    if (!el || el.nodeType !== 1) return;
    var gen = (el._animGen || 0) + 1;
    el._animGen = gen;
    var ms = animationDurationMs(el);
    g.setTimeout(function () {
      if (el._animGen !== gen) return;
      jqTrigger(el, 'animationend');
    }, ms > 0 ? ms : 10);
  }
  function parseAnimationArgs(arg, cb) {
    var out = { duration: 0, complete: cb };
    if (arg && typeof arg === 'object') {
      if (typeof arg.duration === 'number') out.duration = arg.duration;
      if (typeof arg.complete === 'function') out.complete = arg.complete;
    } else if (typeof arg === 'function') {
      out.complete = arg;
    } else if (typeof arg === 'number') {
      out.duration = arg;
    }
    return out;
  }
  $.fn.stop = function () { return this; };
  $.fn.finish = function () { return this; };
  $.fn.delay = function () { return this; };
  $.fn.animate = function (props, duration, easing, cb) {
    var a;
    if (typeof duration === 'function') {
      a = { duration: 0, complete: duration };
    } else if (typeof easing === 'function') {
      a = parseAnimationArgs(duration, easing);
    } else {
      a = parseAnimationArgs(duration, cb);
      if (duration && typeof duration === 'object') a.duration = 0;
    }
    this.css(props);
    animationComplete(this[0], a.duration, a.complete);
    return this;
  };
  $.fn.fadeIn = function (arg, cb) {
    var a = parseAnimationArgs(arg, cb);
    this.show();
    animationComplete(this[0], a.duration, a.complete);
    return this;
  };
  $.fn.fadeOut = function (arg, cb) {
    var a = parseAnimationArgs(arg, cb);
    this.hide();
    animationComplete(this[0], a.duration, a.complete);
    return this;
  };
  $.fn.fadeToggle = function (arg, cb) {
    this.each(function () { var h = this.style && this.style.display === 'none'; if (h) $(this).fadeIn(arg, cb); else $(this).fadeOut(arg, cb); });
    return this;
  };
  $.fn.fadeTo = function (duration, opacity, easing, cb) {
    if (typeof easing === 'function') { cb = easing; easing = undefined; }
    this.css('opacity', opacity);
    animationComplete(this[0], duration, cb);
    return this;
  };
  $.fn.slideUp = $.fn.fadeOut;
  $.fn.slideDown = $.fn.fadeIn;
  // jQuery UI's effect() is what [quake]/[shake] call; with no CSS engine the
  // visual shake is a no-op, but the completion callback still runs after the
  // duration so a waiting tag can advance.
  $.fn.effect = function (name, options, duration, cb) {
    if (typeof duration === 'function') { cb = duration; duration = 0; }
    var a = parseAnimationArgs(duration, cb);
    animationComplete(this[0], a.duration, a.complete);
    return this;
  };

  // ---- static jQuery API --------------------------------------------------
  $.extend = function () {
    var args = arguments;
    var deep = false, i = 1, target = args[0];
    if (typeof args[0] === 'boolean') { deep = args[0]; target = args[1]; i = 2; }
    if (!target || (typeof target !== 'object' && typeof target !== 'function')) target = {};
    if (args.length === i && args[0] === undefined) target = {};
    for (; i < args.length; i++) {
      var src = args[i];
      if (src === null || src === undefined) continue;
      for (var k in src) {
        if (!Object.prototype.hasOwnProperty.call(src, k)) continue;
        var v = src[k];
        if (k === '__proto__') continue;
        if (deep && v && (isPlainObj(v) || Array.isArray(v))) {
          var base = target[k];
          base = Array.isArray(v) ? (Array.isArray(base) ? base : []) : (base && isPlainObj(base) ? base : {});
          target[k] = $.extend(deep, base, v);
        } else if (v !== undefined) {
          target[k] = v;
        }
      }
    }
    return target;
  };
  function isPlainObj(o) {
    if (!o || Object.prototype.toString.call(o) !== '[object Object]') return false;
    var p = Object.getPrototypeOf(o);
    if (p === null) return true;
    return p === Object.prototype;
  }
  $.extend($, {
    noop: function () {},
    now: function () { return Date.now ? Date.now() : new Date().getTime(); },
    trim: function (s) { return s == null ? '' : String(s).replace(/^[\s\uFEFF\xA0]+|[\s\uFEFF\xA0]+$/g, ''); },
    each: function (obj, fn) {
      if (obj == null) return obj;
      if (obj.length !== undefined && typeof obj !== 'string' && typeof obj !== 'function') {
        for (var i = 0; i < obj.length; i++) if (fn.call(obj[i], i, obj[i]) === false) break;
      } else {
        for (var k in obj) if (Object.prototype.hasOwnProperty.call(obj, k)) if (fn.call(obj[k], k, obj[k]) === false) break;
      }
      return obj;
    },
    map: function (arr, fn) {
      var out = [];
      if (arr == null) return out;
      for (var i = 0; i < arr.length; i++) {
        var r = fn(arr[i], i);
        if (r != null) out.push(r);
      }
      return out;
    },
    grep: function (arr, fn, inv) {
      var out = [];
      for (var i = 0; i < arr.length; i++) if (!!fn(arr[i], i) !== !!inv) out.push(arr[i]);
      return out;
    },
    inArray: function (el, arr, from) {
      for (var i = from || 0; i < arr.length; i++) if (arr[i] === el) return i;
      return -1;
    },
    isArray: Array.isArray,
    isFunction: function (x) { return typeof x === 'function'; },
    isPlainObject: isPlainObj,
    isNumeric: function (x) { var t = typeof x; return (t === 'number' || t === 'string') && !isNaN(x - parseFloat(x)); },
    isWindow: function (x) { return x != null && x === x.window; },
    isEmptyObject: function (x) { for (var k in x) return false; return true; },
    parseJSON: function (s) { return typeof s === 'string' ? JSON.parse(s) : s; },
    type: function (o) { return o === null ? 'null' : o === undefined ? 'undefined' : Object.prototype.toString.call(o).slice(8, -1).toLowerCase(); },
    proxy: function (fn, ctx) {
      if (typeof ctx === 'string') { var tmp = fn[ctx]; ctx = fn; fn = tmp; }
      return function () { return fn.apply(ctx, arguments); };
    },
    makeArray: function (x) { return x == null ? [] : (x.length !== undefined && typeof x !== 'string' ? Array.prototype.slice.call(x) : [x]); },
    merge: function (a, b) { for (var i = 0; i < b.length; i++) a.push(b[i]); return a; },
    contains: function (a, b) { while (b) { if (b === a) return true; b = b.parentNode; } return false; },
    unique: function (a) { var out = []; for (var i = 0; i < a.length; i++) if (out.indexOf(a[i]) < 0) out.push(a[i]); return out; },
    globalEval: function (code) { (0, eval)(code); },
    parseHTML: function (s) { return toNodes($(String(s))); }
  });
  $.easing = {
    swing: function (x, t, b, c, d) { return 0.5 - Math.cos(t / d * Math.PI) / 2; },
    def: 'swing'
  };
  $.event = { special: {} };

  // ---- ajax / script loading (host XHR is a synchronous local-file reader) --
  // The host XHR reads local files; drop any cache-buster query/fragment
  // (Tyrano appends "?<timestamp>" to [loadjs] and loadTextSync URLs).
  function localUrl(url) {
    var s = String(url || '');
    var i = s.search(/[?#]/);
    return i < 0 ? s : s.slice(0, i);
  }
  function doAjax(opts) {
    var xhr = new g.XMLHttpRequest();
    var url = localUrl(opts.url);
    var method = (opts.type || opts.method || 'GET').toUpperCase();
    xhr.open(method, url, true);
    if (opts.dataType === 'json') xhr.responseType = '';
    if (opts.dataType === 'script') xhr.responseType = '';
    var status = 'success', data = null, err = null;
    try {
      xhr.send();
      if (xhr.status >= 200 && xhr.status < 300) {
        data = xhr.responseText;
        if (opts.dataType === 'json') {
          try { data = JSON.parse(data); } catch (e) { status = 'parsererror'; err = e; }
        }
      } else {
        status = 'error';
      }
    } catch (e) {
      status = 'error'; err = e;
    }
    if (status !== 'success') {
      if (typeof opts.error === 'function') opts.error(xhr, status, err);
    } else {
      if (typeof opts.success === 'function') opts.success(data, status, xhr);
    }
    if (typeof opts.complete === 'function') opts.complete(xhr, status);
    return {
      done: function (fn) { if (status === 'success') fn(data, status, xhr); return this; },
      fail: function (fn) { if (status !== 'success') fn(xhr, status, err); return this; },
      always: function (fn) { fn(xhr, status, err); return this; },
      then: function (ok, bad) { return status === 'success' ? ok(data) : bad(xhr, status, err); }
    };
  }
  $.ajax = function (opts) {
    var o = typeof opts === 'string' ? { url: opts } : $.extend(true, {}, opts);
    if (o.url && (o.url.charAt(0) !== '/' && !/^\w+:/.test(o.url))) {
      // game-relative path: leave as-is (host XHR roots it at base_dir)
    }
    return doAjax(o);
  };
  $.get = function (url, data, fn, dataType) {
    if (typeof data === 'function') { dataType = fn; fn = data; data = undefined; }
    return $.ajax({ url: url, type: 'GET', data: data, dataType: dataType, success: fn });
  };
  $.post = function (url, data, fn, dataType) {
    if (typeof data === 'function') { dataType = fn; fn = data; data = undefined; }
    return $.ajax({ url: url, type: 'POST', data: data, dataType: dataType, success: fn });
  };
  $.getJSON = function (url, data, fn) {
    if (typeof data === 'function') { fn = data; data = undefined; }
    return $.ajax({ url: url, dataType: 'json', data: data, success: fn });
  };
  $.getScript = function (url, fn) {
    return $.ajax({
      url: url,
      dataType: 'script',
      success: function (code) {
        try { (0, eval)(String(code)); if (typeof fn === 'function') fn(); }
        catch (e) { if (typeof fn === 'function') fn(); }
      },
      error: function () { if (typeof fn === 'function') fn(); }
    });
  };
  $.holdReady = function () {};
  $.ready = function (fn) { return $(doc).ready(fn); };

  // ---- Tyrano-scoped CSS: parse, cascade, computed style -----------------
  // The host has no browser CSS engine; Tyrano's own stylesheets are simple
  // (class/id/tag/descendant selectors, no media queries in tyrano.css), so
  // parse them into matched rules and compute a cascaded style map the shim's
  // .css() getter and getComputedStyle can read.
  var cssRules = [];
  var cssOrder = 0;
  // Selectors with pseudo-elements/interaction/structural pseudos the mini
  // matcher does not implement: skip those whole selector groups rather than
  // matching them unconditionally (e.g. :hover rules must not always apply).
  var CSS_UNSUPPORTED_PSEUDO = /::|:hover|:active|:focus|:before|:after|:not\(|:nth-|:first-child|:last-child|:first-of-type|:last-of-type|:only-child|:empty|:target|:lang\(|:root/i;

  function cssStripComments(text) {
    return String(text || '').replace(/\/\*[\s\S]*?\*\//g, '');
  }
  function cssSplitDecls(body) {
    var out = [];
    var depth = 0, quote = null, buf = '';
    for (var i = 0; i < body.length; i++) {
      var ch = body.charAt(i);
      if (quote) {
        buf += ch;
        // 92 = backslash: a literal "\\" would be decoded by the dash heredoc.
        if (ch === quote && body.charCodeAt(i - 1) !== 92) quote = null;
        continue;
      }
      if (ch === '"' || ch === "'") { quote = ch; buf += ch; continue; }
      if (ch === '(' || ch === '[') depth++;
      if (ch === ')' || ch === ']') depth--;
      if (ch === ';' && depth === 0) { out.push(buf); buf = ''; continue; }
      buf += ch;
    }
    if (buf.trim()) out.push(buf);
    return out;
  }
  function parseCSS(text) {
    text = cssStripComments(text);
    // statement at-rules have no block (@import/@charset/@namespace)
    text = text.replace(/@(import|charset|namespace)\b[^;]*;/gi, '');
    var i = 0, n = text.length;
    while (i < n) {
      var brace = text.indexOf('{', i);
      if (brace < 0) break;
      var prelude = text.slice(i, brace).trim();
      var depth = 1, j = brace + 1;
      while (j < n && depth > 0) {
        var ch = text.charAt(j);
        if (ch === '{') depth++;
        else if (ch === '}') depth--;
        j++;
      }
      var body = text.slice(brace + 1, j - 1);
      i = j;
      if (!prelude) continue;
      if (prelude.charAt(0) === '@') {
        // @media/@supports wrap normal rules; other block at-rules
        // (@keyframes/@font-face/@page) are skipped.
        if (/^@(media|supports)\b/i.test(prelude)) parseCSS(body);
        continue;
      }
      var selectors = prelude.split(',').map(function (s) { return s.replace(/\s+/g, ' ').trim(); }).filter(Boolean);
      var decls = [];
      cssSplitDecls(body).forEach(function (d) {
        var ci = d.indexOf(':');
        if (ci < 0) return;
        var prop = d.slice(0, ci).trim();
        var val = d.slice(ci + 1).trim();
        if (!prop || !val) return;
        var important = /!important\s*$/i.test(val);
        val = val.replace(/\s*!important\s*$/i, '').trim();
        decls.push({ prop: prop, value: val, important: important });
      });
      if (selectors.length && decls.length) {
        cssRules.push({ selectors: selectors, decls: decls, order: cssOrder++ });
      }
    }
  }
  function selectorSpecificity(sel) {
    var ids = (sel.match(/#[\w-]+/g) || []).length;
    var classes = (sel.match(/\.[\w-]+/g) || []).length +
                  (sel.match(/\[[^\]]+\]/g) || []).length +
                  (sel.match(/:[a-z-]+(\([^)]*\))?/gi) || []).length;
    var stripped = sel.replace(/#[\w-]+|\.[\w-]+|\[[^\]]+\]|:[a-z-]+(\([^)]*\))?/gi, ' ');
    var tags = (stripped.match(/(^|[\s>+~])[a-z][\w-]*/gi) || []).length;
    return [ids, classes, tags];
  }
  function specCmp(a, b) {
    for (var i = 0; i < 3; i++) { if (a[i] !== b[i]) return a[i] < b[i] ? -1 : 1; }
    return 0;
  }
  function computedStyle(el) {
    if (!el || el.nodeType !== 1) return {};
    var matched = [];
    for (var r = 0; r < cssRules.length; r++) {
      var rule = cssRules[r];
      for (var s = 0; s < rule.selectors.length; s++) {
        var sel = rule.selectors[s];
        if (CSS_UNSUPPORTED_PSEUDO.test(sel)) continue;
        var ok = false;
        try { ok = matchComplex(el, sel, doc); } catch (e) { ok = false; }
        if (ok) { matched.push({ rule: rule, spec: selectorSpecificity(sel) }); break; }
      }
    }
    matched.sort(function (a, b) {
      var c = specCmp(a.spec, b.spec);
      return c !== 0 ? c : (a.rule.order - b.rule.order);
    });
    var normal = {}, important = {};
    matched.forEach(function (m) {
      m.rule.decls.forEach(function (d) {
        (d.important ? important : normal)[d.prop] = d.value;
      });
    });
    var out = {};
    function put(map) { for (var k in map) out[camel(k)] = map[k]; }
    put(normal);
    // inline style (el.style is the inline declaration map)
    if (el.style) for (var ik in el.style) {
      if (ik === 'setProperty' || ik === 'removeProperty' || ik === 'getPropertyValue' || ik === '_el' || ik === 'cssText') continue;
      if (typeof el.style[ik] === 'function') continue;
      out[ik] = el.style[ik];
    }
    put(important); // author !important stylesheet beats inline normal
    return out;
  }
  function loadDocumentStylesheets() {
    try {
      var links = doc.querySelectorAll ? doc.querySelectorAll('link[href]') : [];
      for (var i = 0; i < links.length; i++) {
        var href = links[i].getAttribute && links[i].getAttribute('href');
        if (!href || !/\.css(\?|$)/i.test(href)) continue;
        var txt = g.__mv_readFileSync ? g.__mv_readFileSync(href) : null;
        if (txt) parseCSS(txt);
      }
      var styles = doc.querySelectorAll ? doc.querySelectorAll('style') : [];
      for (var j = 0; j < styles.length; j++) {
        var st = styles[j];
        if (st.textContent) parseCSS(st.textContent);
        if (st.sheet && st.sheet.cssRules) st.sheet.cssRules.forEach(function (r) { parseCSS(r); });
      }
    } catch (e) {
      if (g.console && g.console.error) g.console.error('[Tyrano] stylesheet load failed: ' + e);
    }
  }
  g.getComputedStyle = function (el) {
    var cs = computedStyle(el);
    return { getPropertyValue: function (n) { return cs[camel(n)] || cs[n] || ''; }, _map: cs };
  };
  g.__tyranoAddCSS = function (text) { parseCSS(text); };
  g.__tyranoRuleCount = function () { return cssRules.length; };

  // ---- hit testing --------------------------------------------------------
  function _mvVisible(el) {
    if (!el || el.nodeType !== 1) return false;
    var st = el.style || {};
    if (st.display === 'none' || st.visibility === 'hidden') return false;
    if (st.opacity !== undefined && st.opacity !== '' && parseFloat(st.opacity) === 0) return false;
    return true;
  }
  function _mvRect(el) {
    if (el && el.getBoundingClientRect) return el.getBoundingClientRect();
    return { left: 0, top: 0, right: 0, bottom: 0, width: 0, height: 0 };
  }
  function _mvPointInRect(x, y, r) {
    return r && r.width > 0 && r.height > 0 && x >= r.left && x <= r.right && y >= r.top && y <= r.bottom;
  }
  function _mvElementsFromPoint(root, x, y, out) {
    var kids = (root && root.childNodes) || [];
    for (var i = 0; i < kids.length; i++) {
      var c = kids[i];
      if (!c || c.nodeType !== 1 || !_mvVisible(c)) continue;
      var r = _mvRect(c);
      var inside = _mvPointInRect(x, y, r);
      if (inside) out.push(c);
      _mvElementsFromPoint(c, x, y, out);
    }
  }

  // ---- install into the host document ------------------------------------
  var origCreateElement = doc.createElement ? doc.createElement.bind(doc) : null;
  doc.createElement = function (tag) {
    tag = String(tag).toLowerCase();
    if (tag === 'canvas' && origCreateElement) {
      var c = origCreateElement('canvas');
      upgradeNode(c, tag);
      return c;
    }
    return makeElement(tag);
  };
  doc.createDocumentFragment = function () { return makeFragment(); };
  doc.createTextNode = function (t) { var n = makeText(t); return n; };
  doc.createComment = function (t) { return makeComment(t); };
  doc.nodeType = 9;
  doc.nodeName = '#document';
  doc.ownerDocument = null;
  doc.defaultView = g;
  doc.activeElement = doc.activeElement || null;
  if (doc.documentElement) upgradeNode(doc.documentElement, 'html');
  if (doc.head) upgradeNode(doc.head, 'head');
  if (doc.body) upgradeNode(doc.body, 'body');
  doc.documentElement = doc.documentElement || makeElement('html');
  if (doc.head && doc.head.parentNode !== doc.documentElement) addChild(doc.documentElement, doc.head);
  if (doc.body && doc.body.parentNode !== doc.documentElement) addChild(doc.documentElement, doc.body);
  doc.elementsFromPoint = function (x, y) {
    x = Number(x) || 0; y = Number(y) || 0;
    var root = doc.body || doc.documentElement || doc;
    var out = [];
    _mvElementsFromPoint(root, x, y, out);
    out.reverse();
    if (out.indexOf(root) < 0) out.push(root);
    return out;
  };
  doc.elementFromPoint = function (x, y) {
    var list = doc.elementsFromPoint(x, y);
    return list.length ? list[0] : (doc.body || doc.documentElement || null);
  };
  doc.getElementById = function (id) {
    var found = null;
    walk(doc.documentElement || doc.body || doc, function (n) {
      if (!found && n._attrs && n._attrs.id === id) found = n;
    });
    return found || (doc.body && doc.body._attrs && doc.body._attrs.id === id ? doc.body : null);
  };
  doc.getElementsByTagName = function (tag) {
    var out = [];
    var lower = String(tag).toLowerCase();
    walk(doc.documentElement || doc.body || doc, function (n) {
      if (n.nodeType === 1 && (lower === '*' || String(n.tagName).toLowerCase() === lower)) out.push(n);
    }, true);
    return out;
  };
  doc.getElementsByClassName = function (cls) {
    var out = [];
    walk(doc.documentElement || doc.body || doc, function (n) {
      if (n.nodeType === 1 && hasClass(n, cls)) out.push(n);
    });
    return out;
  };
  doc.querySelectorAll = function (s) { return query(doc.documentElement || doc.body || doc, s); };
  doc.querySelector = function (s) { return doc.querySelectorAll(s)[0] || null; };

  // Browser globals Tyrano's helpers read (screen, location.pathname).
  if (!g.screen) g.screen = { width: 960, height: 640, availWidth: 960, availHeight: 640, orientation: { angle: 0, type: 'landscape-primary' } };
  if (g.location) {
    if (g.location.pathname === undefined) g.location.pathname = '/index.html';
    if (g.location.origin === undefined) g.location.origin = 'app://';
  }
  if (!g.scrollTo) g.scrollTo = function () {};

  // Headless dialog/device globals: some Tyrano error/load paths call the
  // browser alert/confirm/prompt, and [vibrate] calls navigator.vibrate. The
  // embedded host has no modal UI/haptics, so log and return non-blocking
  // defaults instead of aborting the frame with a ReferenceError.
  if (typeof g.alert !== 'function') g.alert = function (msg) { if (g.console) console.log('[alert] ' + msg); };
  if (typeof g.confirm !== 'function') g.confirm = function () { return false; };
  if (typeof g.prompt !== 'function') g.prompt = function () { return null; };
  if (g.navigator && typeof g.navigator.vibrate !== 'function') g.navigator.vibrate = function () { return false; };

  // The host does not parse the page; load index.html's head/body into the DOM
  // so engine lookups (the tyrano.css <link>, #tyrano_base) find them.
  try {
    var hasPage = g.__mv_existsSync ? g.__mv_existsSync("index.html") : true;
    var pageHtml = (g.__mv_readFileSync && hasPage) ? g.__mv_readFileSync("index.html") : null;
    if (pageHtml) {
      var headMatch = String(pageHtml).match(/<head[^>]*>([\s\S]*?)<\/head>/i);
      var bodyMatch = String(pageHtml).match(/<body[^>]*>([\s\S]*?)<\/body>/i);
      if (headMatch) doc.head.innerHTML = headMatch[1];
      if (bodyMatch) doc.body.innerHTML = bodyMatch[1];
    }
  } catch (e) {
    if (g.console && g.console.error) g.console.error("[Tyrano] index.html load failed: " + e);
  }
  if (typeof g.CSSImportRule !== 'function') g.CSSImportRule = function CSSImportRule() {};
  if (typeof g.CSSStyleRule !== 'function') g.CSSStyleRule = function CSSStyleRule() {};
  if (typeof g.CSSStyleSheet !== 'function') g.CSSStyleSheet = function CSSStyleSheet() {};

  loadDocumentStylesheets();

  g.jQuery = $;
  g.$ = $;
})(globalThis);
  JS

  # Minimal Howl/Howler bridge installed after the engine scripts load. The
  # host has no audio device or decoder, so instead of howler.js's Web Audio
  # playback it queues plain ops ("bgm_play\t<path>\t<vol>\t<pitch>\t<pos_ms>\t<fadein_ms>",
  # "se_play\t<path>\t<vol>\t<pitch>", "bgm_stop", ...) that #pump_audio drains
  # into RGSS::Audio, mirroring MV's AUDIO_BRIDGE_JS.
  # Minimal DOM-to-canvas compositor for on-screen presentation. Tyrano
  # renders by mutating DOM/CSS (layers, images, message window, text). The host
  # has no browser compositor, so this walks the visible DOM and paints a
  # best-effort frame into a native canvas buffer that Ruby copies onto the
  # RGSS bitmap via MV::JS.present. It handles the common VN surface: positioned
  # elements with background color/opacity, <img> elements, and text nodes.
  PRESENT_BRIDGE_JS = <<-'JS'
(function (g) {
  function num(v, d) { var n = parseFloat(v); return isFinite(n) ? n : d; }
  function colorOf(s) {
    if (!s || typeof s !== 'string') return null;
    var m = s.trim().match(/^rgba?\(([^)]+)\)$/);
    if (m) {
      var p = m[1].split(',');
      var r = Math.max(0, Math.min(255, parseInt(p[0], 10) || 0));
      var gg = Math.max(0, Math.min(255, parseInt(p[1], 10) || 0));
      var b = Math.max(0, Math.min(255, parseInt(p[2], 10) || 0));
      var a = p.length > 3 ? Math.max(0, Math.min(1, parseFloat(p[3]))) : 1;
      return [r, gg, b, a];
    }
    var h = s.trim().match(/^#([0-9a-fA-F]{3,8})$/);
    if (h) {
      var v = h[1];
      if (v.length === 3) return [parseInt(v[0]+v[0],16), parseInt(v[1]+v[1],16), parseInt(v[2]+v[2],16), 1];
      if (v.length >= 6) return [parseInt(v.slice(0,2),16), parseInt(v.slice(2,4),16), parseInt(v.slice(4,6),16), v.length===8 ? parseInt(v.slice(6,8),16)/255 : 1];
    }
    if (s === 'transparent') return [0,0,0,0];
    if (s === 'black') return [0,0,0,1];
    if (s === 'white') return [255,255,255,1];
    return null;
  }
  function styleOf(el) {
    try { if (g.getComputedStyle) return g.getComputedStyle(el); } catch (e) {}
    return (el && el.style) || {};
  }
  function isHidden(el) {
    if (!el || !el.style) return false;
    var st = el.style;
    if (st.display === 'none' || st.visibility === 'hidden') return true;
    var op = st.opacity;
    if (op !== undefined && op !== '' && parseFloat(op) === 0) return true;
    try {
      if (g.getComputedStyle) {
        var cs = g.getComputedStyle(el);
        if (cs) {
          if (cs.display === 'none' || cs.visibility === 'hidden') return true;
          if (cs.opacity !== undefined && cs.opacity !== '' && parseFloat(cs.opacity) === 0) return true;
        }
      }
    } catch (e) {}
    return false;
  }
  function rectOf(el) {
    var st = (el && el.style) || {};
    var w = num(st.width, 0); var h = num(st.height, 0);
    if ((!w || !h) && el && el.getBoundingClientRect) {
      var r = el.getBoundingClientRect();
      if (!w) w = num(r.width, 0);
      if (!h) h = num(r.height, 0);
    }
    if (!w && el && el.width) w = num(el.width, 0);
    if (!h && el && el.height) h = num(el.height, 0);
    return { x: num(st.left, 0), y: num(st.top, 0), w: w, h: h };
  }
  function fontPx(st) {
    var fs = st && (st.fontSize || st['font-size']);
    var n = parseFloat(fs);
    return isFinite(n) && n > 0 ? n : 24;
  }
  function drawRect(ctx, x, y, w, h, col, alpha) {
    if (!col || w <= 0 || h <= 0) return;
    var a = col[3] * alpha;
    if (a <= 0) return;
    ctx.save();
    ctx.globalAlpha = a;
    ctx.fillStyle = 'rgb(' + col[0] + ',' + col[1] + ',' + col[2] + ')';
    ctx.fillRect(x, y, w, h);
    ctx.restore();
  }
  function drawImageEl(ctx, el, x, y, w, h, alpha) {
    if (!el || !el.__h || !g.__mv_canvasWidth) return;
    var iw = g.__mv_canvasWidth(el.__h) || 0;
    var ih = g.__mv_canvasHeight ? g.__mv_canvasHeight(el.__h) : 0;
    if (iw <= 0 || ih <= 0) return;
    var dw = w > 0 ? w : iw;
    var dh = h > 0 ? h : ih;
    ctx.save();
    ctx.globalAlpha = alpha;
    try { ctx.drawImage(el, 0, 0, iw, ih, x, y, dw, dh); } catch (e) {}
    ctx.restore();
  }
  function drawTextNode(ctx, el, x, y, w, alpha) {
    var text = '';
    if (!el) return y;
    // Gather direct text/span content.
    var parts = [];
    function collect(n) {
      if (!n) return;
      if (n.nodeType === 3) { parts.push(n.nodeValue || ''); return; }
      if (n.nodeType !== 1) return;
      var tag = String(n.tagName || '').toLowerCase();
      if (tag === 'br') { parts.push('\n'); return; }
      var kids = n.childNodes || [];
      for (var i = 0; i < kids.length; i++) collect(kids[i]);
    }
    collect(el);
    text = parts.join('');
    if (!text) return y;
    var st = (el.style) || {};
    var cs = styleOf(el);
    var px = fontPx(st.fontSize ? st : cs);
    ctx.save();
    ctx.globalAlpha = alpha;
    ctx.fillStyle = st.color || cs.color || 'white';
    ctx.font = px + 'px sans-serif';
    ctx.textBaseline = 'top';
    var maxW = w > 0 ? w : 900;
    var lineH = Math.max(px + 4, px * 1.4);
    var lines = text.split('\n');
    var cy = y;
    for (var li = 0; li < lines.length; li++) {
      var line = lines[li];
      if (line === '') { cy += lineH; continue; }
      // simple wrap by character measurement
      var cur = '';
      for (var ci = 0; ci < line.length; ci++) {
        var ch = line.charAt(ci);
        var test = cur + ch;
        var mw = (ctx.measureText(test).width || (test.length * px * 0.6));
        if (cur && mw > maxW) { ctx.fillText(cur, x, cy); cy += lineH; cur = ch; }
        else cur = test;
      }
      if (cur) { ctx.fillText(cur, x, cy); cy += lineH; }
    }
    ctx.restore();
    return cy;
  }
  function urlFromBg(v) {
    if (!v || typeof v !== 'string') return null;
    var m = v.match(/url\((['"]?)(.*?)\1\)/);
    return m ? m[2] : null;
  }
  function paintElement(ctx, el, ox, oy, alpha) {
    if (!el || el.nodeType !== 1) return;
    if (isHidden(el)) return;
    var st = el.style || {};
    var cs = styleOf(el);
    var r = rectOf(el);
    var x = ox + r.x;
    var y = oy + r.y;
    var opa = (st.opacity !== undefined && st.opacity !== '') ? st.opacity : (cs.opacity !== undefined ? cs.opacity : '');
    var a = alpha * ((opa !== undefined && opa !== '') ? Math.max(0, Math.min(1, parseFloat(opa))) : 1);
    if (a <= 0) return;
    var tag = String(el.tagName || '').toLowerCase();
    // background color
    var bg = colorOf(st.backgroundColor || st['background-color'] || cs.backgroundColor);
    if (bg && bg[3] > 0 && r.w > 0 && r.h > 0) drawRect(ctx, x, y, r.w, r.h, bg, a);
    // background image (best-effort: draw as a stretched image when loadable)
    var bgimg = urlFromBg(st.backgroundImage || st['background-image'] || cs.backgroundImage);
    if (bgimg && r.w > 0 && r.h > 0) {
      if (!el.__mvBg || el.__mvBgSrc !== bgimg) {
        el.__mvBgSrc = bgimg;
        el.__mvBg = { __h: 0, width: 0, height: 0 };
        if (g.__mv_imageLoad) {
          try {
            var bh = g.__mv_imageLoad(bgimg);
            el.__mvBg.__h = bh;
            el.__mvBg.width = g.__mv_canvasWidth ? g.__mv_canvasWidth(bh) : 0;
            el.__mvBg.height = g.__mv_canvasHeight ? g.__mv_canvasHeight(bh) : 0;
          } catch (e) {}
        }
      }
      if (el.__mvBg && el.__mvBg.__h) drawImageEl(ctx, el.__mvBg, x, y, r.w, r.h, a);
    }
    if (tag === 'img') {
      drawImageEl(ctx, el, x, y, r.w, r.h, a);
      return;
    }
    if (tag === 'canvas') {
      if (el.__h && g.__mv_canvasWidth) drawImageEl(ctx, el, x, y, r.w, r.h, a);
      return;
    }
    // text-bearing containers (message_inner / p / span)
    var hasText = false;
    var kids = el.childNodes || [];
    for (var i = 0; i < kids.length; i++) {
      var k = kids[i];
      if (k.nodeType === 3 && String(k.nodeValue || '').trim() !== '') { hasText = true; break; }
      if (k.nodeType === 1) { var kt = String(k.tagName||'').toLowerCase(); if (kt === 'p' || kt === 'span' || kt === 'b' || kt === 'i' || kt === 'font') { hasText = true; break; } }
    }
    if (hasText) {
      var padL = num(st.paddingLeft || st['padding-left'] || cs.paddingLeft, 0);
      var padT = num(st.paddingTop || st['padding-top'] || cs.paddingTop, 0);
      drawTextNode(ctx, el, x + padL, y + padT, (r.w > 0 ? r.w - padL : 0), a);
    }
    // recurse children
    for (var j = 0; j < kids.length; j++) paintElement(ctx, kids[j], x, y, a);
  }

  var screen = null;
  g.__tyranoScreenCreate = function (w, h) {
    screen = document.createElement('canvas');
    screen.width = w; screen.height = h;
    // ensure backing buffer sized
    if (screen.__h && g.__mv_canvasResize) g.__mv_canvasResize(screen.__h, w, h);
    return screen.__h || 0;
  };
  g.__tyranoPaintFrame = function () {
    if (!screen) return false;
    var ctx = screen.getContext('2d');
    if (!ctx) return false;
    var w = screen.width || 960;
    var h = screen.height || 640;
    ctx.save();
    ctx.setTransform(1,0,0,1,0,0);
    ctx.globalAlpha = 1;
    ctx.fillStyle = 'black';
    ctx.fillRect(0,0,w,h);
    ctx.restore();
    var root = document.getElementById('tyrano_base') || document.body || document.documentElement;
    if (root) paintElement(ctx, root, 0, 0, 1);
    return true;
  };
})(typeof globalThis !== 'undefined' ? globalThis : this);
  JS

  AUDIO_BRIDGE_JS = <<-'JS'
// Minimal Howl/Howler bridge for TyranoScript on the mruby-mvjs host.
// The host has no audio device/decoder, so instead of howler.js's Web Audio
// playback this queues plain ops for Ruby's pump_audio to dispatch to
// RGSS::Audio. Replaces the fetched howler.js globals after script load.
(function (g) {
  var q = g.__tyrano_audioQueue = [];
  g.__tyrano_drainAudio = function () { var s = q.join('\n'); q.length = 0; return s; };

  function normSrc(src) {
    if (Object.prototype.toString.call(src) === '[object Array]') src = src[0] || '';
    return String(src == null ? '' : src).replace(/^\.\//, '');
  }
  // Howler volumes are 0..1; RGSS::Audio takes 0..100.
  function pct(v) {
    v = Number(v);
    if (!(v >= 0)) v = 0;
    if (v > 1) v = 1;
    return Math.round(v * 100);
  }
  // Tyrano stores BGM under data/bgm and sound effects/voices under data/sound.
  function kindOf(id) { return /^data\/bgm\//.test(id) ? 'bgm' : 'se'; }

  function Howl(opts) {
    opts = opts || {};
    this._src = Object.prototype.toString.call(opts.src) === '[object Array]'
      ? (opts.src[0] || '') : String(opts.src == null ? '' : opts.src);
    this._id = normSrc(this._src);
    this._loop = !!opts.loop;
    this._volume = opts.volume === undefined ? 1 : Number(opts.volume);
    this._html5 = !!opts.html5;
    this._seek = 0;
    this._events = {};
    this._state = 'loading';
    this._loading = false;
    this._playing = false;
    // analyseAudioForLipSync reaches into howl._sounds[0]._node.connect(...).
    this._sounds = [{ _node: { connect: function () {}, disconnect: function () {} } }];
    Howler._howls.push(this);
    if (opts.preload !== false) this.load();
  }
  Howl.prototype.on = function (name, fn) {
    (this._events[name] || (this._events[name] = [])).push({ fn: fn, once: false });
    return this;
  };
  Howl.prototype.once = function (name, fn) {
    (this._events[name] || (this._events[name] = [])).push({ fn: fn, once: true });
    return this;
  };
  Howl.prototype.off = function (name, fn) {
    if (!name) { this._events = {}; return this; }
    if (!fn) { delete this._events[name]; return this; }
    this._events[name] = (this._events[name] || []).filter(function (h) { return h.fn !== fn; });
    return this;
  };
  Howl.prototype._emit = function (name, a, b) {
    var list = (this._events[name] || []).slice();
    this._events[name] = (this._events[name] || []).filter(function (h) { return !h.once; });
    for (var i = 0; i < list.length; i++) {
      try { list[i].fn.call(this, a, b); }
      catch (e) { if (g.console && g.console.error) g.console.error(e); }
    }
  };
  Howl.prototype.load = function () {
    if (this._loading || this._state === 'loaded') return this;
    this._loading = true;
    var self = this;
    g.setTimeout(function () {
      self._loading = false;
      if (self._state === 'unload') return;
      self._state = 'loaded';
      self._emit('load');
    }, 0);
    return this;
  };
  Howl.prototype.state = function () { return this._state; };
  Howl.prototype.playing = function () { return this._playing; };
  Howl.prototype.play = function (sprite) {
    var kind = kindOf(this._id);
    this._playing = true;
    if (kind === 'bgm') {
      q.push('bgm_play\t' + this._id + '\t' + pct(this._volume) + '\t100\t' +
             Math.round((this._seek || 0) * 1000) + '\t0');
    } else {
      q.push('se_play\t' + this._id + '\t' + pct(this._volume) + '\t100');
    }
    this._seek = 0;
    this._emit('play');
    // The host has no decoder/duration (RGSS::Audio plays the file itself), so
    // non-loop sounds report completion on the next pump tick; otherwise the
    // engine's once("end") wait tags ([wse]/[wbgm]/voice) never advance. A
    // stop()/unload() before the tick clears _playing and suppresses the event.
    if (!this._loop) {
      var self = this;
      g.setTimeout(function () {
        if (self._playing) { self._playing = false; self._emit('end'); }
      }, 0);
    }
    return this;
  };
  Howl.prototype.stop = function () {
    if (kindOf(this._id) === 'bgm') q.push('bgm_stop'); else q.push('se_stop');
    this._playing = false;
    return this;
  };
  Howl.prototype.pause = function () {
    this.stop();
    return this;
  };
  Howl.prototype.unload = function () {
    if (this._playing) this.stop();
    this._state = 'unload';
    var i = Howler._howls.indexOf(this);
    if (i >= 0) Howler._howls.splice(i, 1);
    return this;
  };
  Howl.prototype.volume = function (v) {
    if (v === undefined) return this._volume;
    this._volume = Number(v) || 0;
    if (this._playing && kindOf(this._id) === 'bgm') q.push('bgm_volume\t' + pct(this._volume));
    return this;
  };
  Howl.prototype.fade = function (from, to, ms) {
    this._volume = to;
    ms = Number(ms) || 0;
    var self = this;
    if (kindOf(this._id) === 'bgm') {
      if (to <= 0) {
        q.push('bgm_fade\t' + ms);
      } else {
        // Fade-in: RGSS::Audio.bgm_play's fadein restarts the track from 0.
        q.push('bgm_play\t' + this._id + '\t' + pct(to) + '\t100\t0\t' + ms);
      }
    }
    g.setTimeout(function () { self._emit('fade'); }, ms);
    return this;
  };
  Howl.prototype.seek = function (pos) {
    if (pos === undefined) return this._seek;
    this._seek = Number(pos) || 0;
    return this;
  };
  Howl.prototype.rate = function () { return 1; };

  var Howler = {
    _howls: [],
    ctx: {
      state: 'running',
      destination: {},
      currentTime: 0,
      sampleRate: 44100,
      resume: function () { return Promise.resolve(); },
      createAnalyser: function () {
        return {
          fftSize: 32, frequencyBinCount: 16,
          connect: function () {}, disconnect: function () {},
          getByteTimeDomainData: function (arr) { for (var i = 0; i < arr.length; i++) arr[i] = 128; }
        };
      }
    },
    volume: function () { return 1; },
    stop: function () {},
    mute: function () {},
    unload: function () {}
  };

  g.Howl = Howl;
  g.Howler = Howler;
})(globalThis);
  JS

  # Recognise a TyranoScript project layout from the list of paths it contains
  # (relative, as produced by a directory walk). Pure Ruby, no JS runtime.
  def self.satisfied?(paths)
    return false if paths.nil? || paths.empty?
    set = paths.to_set
    REQUIRED_MARKERS.all? { |m| set.include?(m) }
  end

  # The engine scripts, in load order. Tyrano ships one bundled file, but we
  # prefer the game's own index.html load list when present (mirrors MV).
  def self.core_scripts
    CORE_SCRIPTS
  end

  # Scripts to evaluate, in order. Prefer the game's own index.html — the
  # authoritative load list — and fall back to CORE_SCRIPTS.
  def boot_scripts(game_dir)
    index = "#{game_dir}/index.html"
    if File.exist?(index)
      html = File.open(index, "r") { |f| f.read }
      srcs = html.scan(/<script[^>]*\bsrc\s*=\s*["']([^"']+)["']/i).flatten
      return srcs unless srcs.empty?
    end
    self.class.core_scripts
  rescue StandardError
    self.class.core_scripts
  end

  # True once the quickjs-ng engine is compiled into this build. Tyrano reuses
  # the same embedded runtime as MV/MZ.
  def self.js_available?
    MV.js_available?
  end

  # True once a Tyrano game can boot on the shared JS host: the quickjs-ng
  # runtime plus the limited jQuery/DOM shim above is enough for the engine to
  # parse its config and first scenario. On-screen presentation and audio are
  # still being brought up (M3/M4), so a booted game may not yet draw.
  def self.runtime_available?
    js_available?
  end

  # Parse one op line from __tyrano_drainAudio (see AUDIO_BRIDGE_JS) into a
  # call tuple for .apply_audio_op. Paths are game-relative ("data/bgm/...").
  def self.parse_audio_op(line)
    p = line.split("\t")
    case p[0]
    when "bgm_play" then [:bgm_play, p[1], p[2].to_f, p[3].to_f, (p[4] || 0).to_i, (p[5] || 0).to_i]
    when "bgm_volume" then [:bgm_volume, p[1].to_f]
    when "bgm_fade" then [:bgm_fade, p[1].to_i]
    when "bgm_stop" then [:bgm_stop]
    when "se_play" then [:se_play, p[1], p[2].to_f, p[3].to_f]
    when "se_stop" then [:se_stop]
    end
  end

  # Dispatch a parsed op (see .parse_audio_op) to RGSS::Audio.
  def self.apply_audio_op(call)
    case call[0]
    when :bgm_play then RGSS::Audio.bgm_play(call[1], call[2], call[3], call[4], call[5])
    when :bgm_volume then RGSS::Audio.bgm_volume(call[1])
    when :bgm_fade then RGSS::Audio.bgm_fade(call[1])
    when :bgm_stop then RGSS::Audio.bgm_stop
    when :se_play then RGSS::Audio.se_play(call[1], call[2], call[3])
    when :se_stop then RGSS::Audio.se_stop
    end
  end

  # JS for one synthetic DOM mouse event (Tyrano's key_mouse plugin binds
  # mousedown/mousemove/mouseup on `document` and reads pageX/pageY/button).
  # Split out so the mapping is unit-testable without a live engine.
  def self.mouse_event_js(type, x, y, button = 0)
    "$(document).trigger({type:'#{type}',button:#{button},pageX:#{x.to_i}," \
      "pageY:#{y.to_i},clientX:#{x.to_i},clientY:#{y.to_i}});"
  end

  attr_reader :game_dir

  def initialize(game_dir)
    @game_dir = game_dir
    @booted = false
    @held_keys = []
    @mouse_pos = nil
    @mouse_down = false
    @screen_bitmap = nil
    @screen_sprite = nil
    @screen_handle = 0
  end

  # Native entry point (mirrors MV#start / MZ#start): boot the engine, then
  # drive the frame loop. Reports the pending state when the embedded JS
  # runtime is absent instead of failing hard.
  def start
    unless self.class.runtime_available?
      warn_runtime_pending
      return
    end
    boot
    loop { main_loop }
  rescue RGSS::Timeout
  end

  # Boot the game: point the host at the game dir, install the limited
  # jQuery/DOM shim, load the engine scripts, and fire the page's onload.
  def boot
    @booted = true
    return unless self.class.js_available?

    MV::JS.base_dir = @game_dir
    MV::JS.eval(JQUERY_SHIM_JS)
    MV::JS.eval(PRESENT_BRIDGE_JS)
    create_screen
    boot_scripts(@game_dir).each do |script|
      path = "#{@game_dir}/#{script}"
      next unless File.exist?(path)
      begin
        MV::JS.eval_file(path)
      rescue StandardError => e
        $stderr.puts "[Tyrano] error loading #{script}: #{e.message}"
      end
    end
    # Route the engine's Howler calls to RGSS::Audio (installed after howler.js
    # defined its globals; the bridge replaces them).
    MV::JS.eval(AUDIO_BRIDGE_JS)
    MV::JS.eval(PRESENT_BRIDGE_JS)

    # The engine's own bootstrap is jQuery's ready callback ($(function () {
    # TYRANO.init(); })) in tyrano.js, queued on the host timer. Fire onload,
    # then pump until the first scenario is loaded so start proceeds from an
    # actual loaded scenario rather than a half-booted engine.
    begin
      MV::JS.eval("if (typeof window.onload === 'function') { window.onload(); }")
    rescue StandardError => e
      $stderr.puts "[Tyrano] error in window.onload: #{e.message}"
    end
    wait_for_scenario_load
  end

  # Drive one frame: push RGSS input into the engine's DOM key events, pump the
  # shared JS timer/rAF queue (which runs the engine's frame work), and advance
  # RGSS. Under Emscripten the browser calls this once per frame; native runs
  # call it from #start's loop.
  def main_loop
    unless self.class.runtime_available?
      warn_runtime_pending
      return
    end
    # Under Emscripten main_loop is called without #start; boot lazily once.
    boot unless @booted
    sync_input
    sync_mouse
    pump_frame
    pump_audio
    log_boot_state
    present_frame
    RGSS::Input.update
    RGSS::Graphics.update
  rescue RGSS::Timeout
    raise
  rescue StandardError => e
    $stderr.puts "[Tyrano] frame error: #{e.message}"
  end

  def started?
    @booted == true
  end

  # RGSS::Input buttons mapped to the DOM key Tyrano's key_mouse plugin reads
  # on `document` (`event.key` / `event.code` / `event.keyCode`), per the
  # default KeyConfig.js: Enter = "ok -a" (advance), Escape = cancel, space =
  # hidemessage, arrows = focus/vmouse, PageUp/PageDown = backlog, Control =
  # holdskip, m = menu. Built at call time so it does not depend on RGSS being
  # loaded before this file.
  def key_map
    {
      RGSS::Input::C => ["Enter", "Enter", 13],
      RGSS::Input::B => ["Escape", "Escape", 27],
      RGSS::Input::A => [" ", "Space", 32],
      RGSS::Input::UP => ["ArrowUp", "ArrowUp", 38],
      RGSS::Input::DOWN => ["ArrowDown", "ArrowDown", 40],
      RGSS::Input::LEFT => ["ArrowLeft", "ArrowLeft", 37],
      RGSS::Input::RIGHT => ["ArrowRight", "ArrowRight", 39],
      RGSS::Input::L => ["PageUp", "PageUp", 33],
      RGSS::Input::R => ["PageDown", "PageDown", 34],
      RGSS::Input::CTRL => ["Control", "ControlLeft", 17],
      RGSS::Input::X => ["m", "KeyM", 77],
    }
  end

  # The RGSS buttons currently held, mapped through key_map (pure; unit-testable
  # without a booted game).
  def held_keys
    key_map.keys.select { |k| RGSS::Input.press?(k) }
  end

  private

  # Advance the host clock one frame and run its timer/rAF queue (the engine's
  # ready callback, typewriter timers, animations).
  def pump_frame
    @clock = (@clock || 0.0) + 1000.0 / 60.0
    MV::JS.pump(@clock)
  end

  # Drain the audio ops the Howl bridge queued into RGSS::Audio.
  def pump_audio
    data = MV::JS.eval(
      "(typeof __tyrano_drainAudio === 'function') ? __tyrano_drainAudio() : ''"
    )
    return unless data.is_a?(String) && !data.empty?
    data.split("\n").each do |line|
      next if line.empty?
      call = self.class.parse_audio_op(line)
      self.class.apply_audio_op(call) if call
    end
  rescue StandardError => e
    $stderr.puts "[Tyrano] audio error: #{e.message}"
  end

  def screen_size
    w = self.class::WIDTH
    h = self.class::HEIGHT
    return [w, h] unless self.class.js_available?
    begin
      sw = MV::JS.eval("(function(){try{var c=TYRANO&&TYRANO.kag&&TYRANO.kag.config; return c?parseInt(c.scWidth,10):0;}catch(e){return 0;}})()")
      sh = MV::JS.eval("(function(){try{var c=TYRANO&&TYRANO.kag&&TYRANO.kag.config; return c?parseInt(c.scHeight,10):0;}catch(e){return 0;}})()")
      sw = sw.to_i
      sh = sh.to_i
      w = sw if sw > 0
      h = sh if sh > 0
    rescue StandardError
    end
    [w, h]
  end

  def create_screen
    return unless self.class.js_available?
    w, h = screen_size
    @screen_w = w
    @screen_h = h
    @screen_bitmap = RGSS::Bitmap.new(w, h)
    @screen_sprite = RGSS::Sprite.new
    @screen_sprite.bitmap = @screen_bitmap
    @screen_sprite.z = 0
    handle = MV::JS.eval("(typeof __tyranoScreenCreate === 'function') ? __tyranoScreenCreate(#{w}, #{h}) : 0")
    @screen_handle = handle.to_i
  rescue StandardError => e
    $stderr.puts "[Tyrano] screen create error: #{e.message}"
  end

  def present_frame
    return unless @screen_bitmap && @screen_handle && @screen_handle > 0
    # Recreate screen if the engine reports a different configured size after boot.
    w, h = screen_size
    if (w != @screen_w || h != @screen_h) && w > 0 && h > 0
      create_screen
      return unless @screen_bitmap && @screen_handle && @screen_handle > 0
    end
    MV::JS.eval("(typeof __tyranoPaintFrame === 'function') ? __tyranoPaintFrame() : null")
    MV::JS.present(@screen_bitmap, @screen_handle)
  rescue StandardError => e
    $stderr.puts "[Tyrano] present error: #{e.message}"
  end

  # Pump frames until the engine has loaded its initial scenario, or a short
  # bound is reached. This gives the jQuery-ready bootstrap and the first
  # scenario XHR a chance to complete before the caller drives main_loop.
  def wait_for_scenario_load(frames = 120)
    return unless self.class.js_available?
    frames.times do
      pump_frame
      scenario = MV::JS.eval("(typeof TYRANO!=='undefined'&&TYRANO.kag&&TYRANO.kag.stat)?TYRANO.kag.stat.current_scenario:null")
      return scenario if scenario.is_a?(String) && !scenario.empty?
    end
    nil
  rescue StandardError => e
    $stderr.puts "[Tyrano] boot wait error: #{e.message}"
    nil
  end

  # Emit keydown/keyup edges on `document` for RGSS::Input changes. Tyrano's
  # keyboard handling is event-driven (it keeps its own held-key state), so
  # only the press and release edges are sent.
  def sync_input
    held = held_keys
    events = []
    (held - @held_keys).each { |k| events << [:keydown, k] }
    (@held_keys - held).each { |k| events << [:keyup, k] }
    @held_keys = held
    return if events.empty?
    js = events.map do |type, k|
      key, code, kc = key_map[k]
      "$(document).trigger({type:'#{type}',key:#{js_string(key)}," \
        "code:'#{code}',keyCode:#{kc},which:#{kc}});"
    end.join
    MV::JS.eval(js)
  rescue StandardError => e
    $stderr.puts "[Tyrano] input sync error: #{e.message}"
  end

  def js_string(s)
    s.to_s.gsub(/['\\]/) { |c| "\\#{c}" }
  end

  def hover_js(x, y)
    "(function(){var x=#{x.to_i},y=#{y.to_i};" +
      "var targets=(document.elementsFromPoint?document.elementsFromPoint(x,y):[]);" +
      "var t=null; for(var i=0;i<targets.length;i++){var el=targets[i]; if(!el) continue;" +
      "if(el.className && String(el.className).indexOf('event-setting-element')>=0){t=el; break;} }" +
      "var g=globalThis;var prev=g.__mvHoverEl||null;if(t===prev) return;" +
      "function ev(type,el,rel){return {type:type,pageX:x,pageY:y,clientX:x,clientY:y,target:el,relatedTarget:rel};}" +
      "if(prev){try{$(prev).trigger(ev('mouseleave',prev,t));}catch(_e){}}" +
      "g.__mvHoverEl=t;" +
      "if(t){try{$(t).trigger(ev('mouseenter',t,prev));}catch(_e){}} })();"
  end

  def click_js(x, y)
    "(function(){var x=#{x.to_i},y=#{y.to_i};var ev={type:'click',button:0,pageX:x,pageY:y,clientX:x,clientY:y};" +
      "var targets=(document.elementsFromPoint?document.elementsFromPoint(x,y):[]);" +
      "var hit=null; for(var i=0;i<targets.length;i++){var t=targets[i]; if(!t) continue;" +
      "if(t.className && String(t.className).indexOf('event-setting-element')>=0){hit=t; break;} }" +
      "if(!hit){ var all=document.querySelectorAll?document.querySelectorAll('.event-setting-element'):[];" +
      "var unlayouted=[];" +
      "for(var j=0;j<all.length;j++){var a=all[j]; if(!a) continue; var r=a.getBoundingClientRect?a.getBoundingClientRect():{width:0,height:0};" +
      "if(r && r.width>0 && r.height>0 && x>=r.left && x<=r.right && y>=r.top && y<=r.bottom){ hit=a; break; }" +
      "var noLayout=(a.offsetWidth===0 && a.offsetHeight===0 && !(r && r.width>0 && r.height>0));" +
      "if(noLayout){ unlayouted.push(a); } }" +
      "if(!hit && unlayouted.length===1 && all.length===1){ hit=unlayouted[0]; } }" +
      "if(hit){ $(hit).trigger(ev); $(document).trigger(ev); return; }" +
      "var lec=document.querySelector('.layer_event_click'); if(lec){ $(lec).trigger('click'); $(document).trigger(ev); } else { $(document).trigger(ev); } })();"
  end

  # Bridge RGSS::Input's pointer into Tyrano's DOM mouse events. A fresh left
  # press sends mousedown on `document` and clicks the event layer (the
  # engine's click-to-advance / tap path, the same one its virtual mouse
  # clicks); a release sends mouseup; pointer moves send mousemove carrying
  # pageX/pageY, which the engine tracks for its own mouse state.
  def sync_mouse
    x = RGSS::Input.mouse_x.to_i
    y = RGSS::Input.mouse_y.to_i
    down = RGSS::Input.mouse_pressed? ? true : false
    js = ""
    if @mouse_pos != [x, y]
      @mouse_pos = [x, y]
      js << self.class.mouse_event_js("mousemove", x, y)
      js << hover_js(x, y)
    end
    if down != @mouse_down
      @mouse_down = down
      if down
        js << "(function(){var x=#{x.to_i},y=#{y.to_i};" \
              "var targets=(document.elementsFromPoint?document.elementsFromPoint(x,y):[]);" \
              "var t=null; for(var i=0;i<targets.length;i++){var el=targets[i]; if(!el) continue;" \
              "if(el.className && String(el.className).indexOf('event-setting-element')>=0){t=el; break;} }" \
              "var ev={type:'mousedown',button:0,pageX:x,pageY:y,clientX:x,clientY:y};" \
              "if(t){ $(t).trigger(ev); } $(document).trigger(ev); })();"
        js << click_js(x, y)
      else
        js << "(function(){var x=#{x.to_i},y=#{y.to_i};" \
              "var targets=(document.elementsFromPoint?document.elementsFromPoint(x,y):[]);" \
              "var t=null; for(var i=0;i<targets.length;i++){var el=targets[i]; if(!el) continue;" \
              "if(el.className && String(el.className).indexOf('event-setting-element')>=0){t=el; break;} }" \
              "var ev={type:'mouseup',button:0,pageX:x,pageY:y,clientX:x,clientY:y};" \
              "if(t){ $(t).trigger(ev); } $(document).trigger(ev); })();"
      end
    end
    return if js.empty?
    MV::JS.eval(js)
  rescue StandardError => e
    $stderr.puts "[Tyrano] mouse sync error: #{e.message}"
  end

  # Log the first scenario the engine has loaded, as a boot heartbeat (the
  # engine's async config/scenario reads settle a frame or more after #boot).
  def log_boot_state
    return if @boot_logged
    scenario = MV::JS.eval(
      "(typeof TYRANO !== 'undefined' && TYRANO.kag && TYRANO.kag.stat) ? " \
      "TYRANO.kag.stat.current_scenario : null"
    )
    return if scenario.nil? || scenario == ""
    @boot_logged = true
    $stderr.puts "[Tyrano] scenario: #{scenario}"
  rescue StandardError
    nil
  end

  # Report the pending runtime once. Emscripten drives main_loop every frame, so
  # without the guard this would print on each one.
  def warn_runtime_pending
    return if @warned_runtime_pending
    @warned_runtime_pending = true
    $stderr.puts "[Tyrano] TyranoScript support is under construction: the " \
                 "embedded JavaScript runtime (quickjs-ng) is not built into " \
                 "this binary yet."
  end
end
