# What a browser would do with a TyranoScript game's page: the cascade of its style sheets, the layout of its elements,
# CSS animations, and drawing. TyranoScript draws nothing itself; it only builds elements. This covers the CSS that the
# engine and its plugins use: blocks, lines of text, positioned and flex boxes, z-index, transforms, backgrounds.
# DOM_JS (tyrano_dom.rb) has the elements themselves. Not covered: vertical writing, floats beside text, filters, transitions (they jump to their end).
class Tyrano
  # Evaluated before DOM_JS, whose elements call __tyranoLayout.touch() when they change.
  LAYOUT_JS = <<-'JS'
(function (g) {
  var doc = g.document;
  var version = 1; // counts every change that can alter what is seen
  var rulesVersion = 1; // and every one that can alter which rules an element matches
  var L = g.__tyranoLayout = {
    touch: function () { version++; rulesVersion++; },
    // Only the element's own style changed.
    restyle: function (el) { version++; el.__cs = null; }
  };

  // ---- style sheets -------------------------------------------------------
  var rules = { id: {}, cls: {}, tag: {}, any: [] };
  var ruleCount = 0, order = 0, positional = false, states = false, hovered = [], attrNames = {}, attrList = [];
  var keyframes = {};
  var memo = {}, memoSize = 0, nextToken = 1;

  function camel(name) {
    name = String(name);
    if (name.charAt(0) === '-' && name.charAt(1) === '-') return name;
    name = name.replace(/^-?(webkit|moz|ms|o)-/i, '').replace(/-([a-z])/g, function (_, c) { return c.toUpperCase(); });
    var m = /^(?:webkit|Webkit|Moz|ms|O)([A-Z])(.*)$/.exec(name);
    return m ? m[1].toLowerCase() + m[2] : name;
  }
  // Splits at +sep+ outside brackets and quotes. 92 = backslash.
  function splitOut(text, sep) {
    var out = [], depth = 0, quote = null, from = 0;
    for (var i = 0; i < text.length; i++) {
      var ch = text.charAt(i);
      if (quote) { if (ch === quote && text.charCodeAt(i - 1) !== 92) quote = null; continue; }
      if (ch === '"' || ch === "'") quote = ch;
      else if (ch === '(' || ch === '[') depth++;
      else if (ch === ')' || ch === ']') depth--;
      else if (ch === sep && depth === 0) { out.push(text.slice(from, i)); from = i + 1; }
    }
    out.push(text.slice(from));
    return out;
  }
  function words(value) { return splitOut(String(value).trim().replace(/\s+/g, ' '), ' ').filter(Boolean); }

  var SIDES = ['Top', 'Right', 'Bottom', 'Left'];
  var LINE_STYLES = /^(none|hidden|solid|dashed|dotted|double|groove|ridge|inset|outset)$/;
  var LENGTH = /^[-+]?[\d.]+(px|em|rem|%|vw|vh|pt)?$|^calc\(/;
  function box4(value, put) {
    var v = words(value);
    put(0, v[0]); put(1, v[1] || v[0]); put(2, v[2] || v[0]); put(3, v[3] || v[1] || v[0]);
  }
  function borderParts(value) {
    var b = { width: null, style: 'none', color: 'currentColor' };
    words(value).forEach(function (w) {
      if (LINE_STYLES.test(w)) b.style = w;
      else if (LENGTH.test(w) || w === 'thin' || w === 'medium' || w === 'thick') b.width = w;
      else b.color = w;
    });
    if (b.width === null) b.width = '3px';
    return b;
  }
  var SHORT = {
    margin: function (m, v) { box4(v, function (i, x) { m['margin' + SIDES[i]] = x; }); },
    padding: function (m, v) { box4(v, function (i, x) { m['padding' + SIDES[i]] = x; }); },
    inset: function (m, v) { box4(v, function (i, x) { m[SIDES[i].toLowerCase()] = x; }); },
    borderWidth: function (m, v) { box4(v, function (i, x) { m['border' + SIDES[i] + 'Width'] = x; }); },
    borderStyle: function (m, v) { box4(v, function (i, x) { m['border' + SIDES[i] + 'Style'] = x; }); },
    borderColor: function (m, v) { box4(v, function (i, x) { m['border' + SIDES[i] + 'Color'] = x; }); },
    border: function (m, v) { SIDES.forEach(function (s) { SHORT['border' + s](m, v); }); },
    background: function (m, v) {
      m.backgroundColor = 'transparent'; m.backgroundImage = 'none'; m.backgroundRepeat = 'repeat';
      m.backgroundPosition = '0% 0%'; m.backgroundSize = 'auto';
      var layers = splitOut(v, ','), rest = [];
      words(layers[0].replace('/', ' / ')).forEach(function (w) {
        if (/^(url|gradient|(repeating-)?(linear|radial|conic)-gradient)\(/.test(w.replace(/^-webkit-/, ''))) m.backgroundImage = w;
        else if (/repeat/.test(w)) m.backgroundRepeat = w;
        else if (/^(scroll|fixed|local|border-box|padding-box|content-box)$/.test(w)) return;
        else rest.push(w);
      });
      var at = [], size = null;
      rest.forEach(function (w) {
        if (w === '/') size = [];
        else if (LENGTH.test(w) || /^(left|right|top|bottom|center|cover|contain|auto)$/.test(w)) (size || at).push(w);
        else if (w !== 'none') m.backgroundColor = w;
      });
      if (at.length) m.backgroundPosition = at.join(' ');
      if (size && size.length) m.backgroundSize = size.join(' ');
    },
    font: function (m, v) {
      words(v).forEach(function (w, i, all) {
        var size = /^([\d.]+(?:px|em|rem|%|pt))(?:\/(.+))?$/.exec(w);
        if (size) {
          m.fontSize = size[1];
          if (size[2]) m.lineHeight = size[2];
          if (all[i + 1]) m.fontFamily = all.slice(i + 1).join(' ');
        } else if (w === 'bold' || /^[1-9]00$/.test(w)) m.fontWeight = w;
        else if (w === 'italic' || w === 'oblique') m.fontStyle = w;
      });
    },
    textStroke: function (m, v) {
      words(v).forEach(function (w) { if (LENGTH.test(w)) m.textStrokeWidth = w; else m.textStrokeColor = w; });
    },
    flexFlow: function (m, v) {
      words(v).forEach(function (w) { if (/wrap/.test(w)) m.flexWrap = w; else m.flexDirection = w; });
    },
    flex: function (m, v) { m.flexGrow = v === 'none' ? '0' : v === 'auto' ? '1' : words(v)[0]; },
    animation: function (m, v) {
      m.animationDuration = '0s'; m.animationDelay = '0s'; m.animationIterationCount = '1'; m.animationName = 'none';
      m.animationDirection = 'normal'; m.animationFillMode = 'none'; m.animationTimingFunction = 'ease';
      var times = 0;
      words(splitOut(v, ',')[0]).forEach(function (w) {
        if (/^-?[\d.]+m?s$/.test(w)) m[times++ ? 'animationDelay' : 'animationDuration'] = w;
        else if (/^(infinite|[\d.]+)$/.test(w)) m.animationIterationCount = w;
        else if (/^(normal|reverse|alternate|alternate-reverse)$/.test(w)) m.animationDirection = w;
        else if (/^(forwards|backwards|both)$/.test(w)) m.animationFillMode = w;
        else if (/^(linear|ease|ease-in|ease-out|ease-in-out|step-start|step-end|steps\(|cubic-bezier\()/.test(w)) m.animationTimingFunction = w;
        else if (!/^(running|paused|none)$/.test(w)) m.animationName = w;
      });
    }
  };
  SIDES.forEach(function (s) {
    SHORT['border' + s] = function (m, v) {
      var b = borderParts(v);
      m['border' + s + 'Width'] = b.width; m['border' + s + 'Style'] = b.style; m['border' + s + 'Color'] = b.color;
    };
  });
  function put(map, name, value) {
    if (SHORT[name]) SHORT[name](map, String(value)); else map[name] = value;
  }
  function parseDecls(body) {
    var normal = {}, important = {}, any = false;
    splitOut(body, ';').forEach(function (d) {
      var at = d.indexOf(':');
      if (at < 0) return;
      var name = d.slice(0, at).trim(), value = d.slice(at + 1).trim();
      var strong = /!\s*important\s*$/i.test(value);
      if (strong) value = value.replace(/\s*!\s*important\s*$/i, '');
      // As in Chromium, which TyranoScript games are made for: what only other browsers know does not count.
      if (!name || !value || /^-(moz|ms|o|khtml)-|^filter$/i.test(name) || /(^|[\s,(])-(moz|ms|o)-|^progid:/i.test(value)) return;
      any = true;
      put(strong ? important : normal, camel(name), value);
    });
    return any ? { normal: normal, important: important } : null;
  }

  // A compound selector: { tag, id, cls, attrs, first, last, nots }, or null when it can match nothing here.
  function parseCompound(text) {
    var c = { tag: null, id: null, cls: [], attrs: [], first: false, last: false, nots: [], state: null };
    var re = /^(?:([\w-]+|\*)|#((?:[\w-]|[^\x00-\x7F])+)|\.((?:[\w-]|[^\x00-\x7F])+)|\[\s*([\w-]+)\s*(?:([*^$~|]?=)\s*("[^"]*"|'[^']*'|[^\]]*?)\s*)?\]|:([\w-]+)(?:\(([^)]*)\))?)/;
    while (text) {
      var m = re.exec(text);
      if (!m) return null;
      text = text.slice(m[0].length);
      if (m[1]) { if (m[1] !== '*') c.tag = m[1].toLowerCase(); }
      else if (m[2]) c.id = m[2];
      else if (m[3]) c.cls.push(m[3]);
      else if (m[4]) {
        c.attrs.push([m[4].toLowerCase(), m[5] || null, m[6] === undefined ? '' : m[6].replace(/^["']|["']$/g, '')]);
        if (!attrNames[m[4].toLowerCase()]) { attrNames[m[4].toLowerCase()] = true; attrList.push(m[4].toLowerCase()); }
      }
      else if (m[7] === 'root') c.tag = 'html';
      else if (m[7] === 'first-child') c.first = positional = true;
      else if (m[7] === 'last-child') c.last = positional = true;
      else if (m[7] === 'not') { var n = parseCompound((m[8] || '').trim()); if (!n) return null; c.nots.push(n); }
      else if (/^(hover|focus|checked|disabled|enabled|empty)$/.test(m[7])) { states = true; (c.state || (c.state = [])).push(m[7]); }
      else return null;
    }
    return c;
  }
  function parseSelector(text) {
    if (text.indexOf('::') >= 0) return null;
    var steps = [], join = '', re = /\s*([>+~])\s*|\s+|((?:\[[^\]]*\]|\([^)]*\)|[^\s>+~\[(])+)/g, m;
    while ((m = re.exec(text))) {
      if (m[2]) {
        var c = parseCompound(m[2]);
        if (!c) return null;
        steps.push({ c: c, join: steps.length ? join || ' ' : '' });
        join = '';
      } else if (m[1]) { join = m[1]; if (join !== '>') positional = true; }
    }
    if (!steps.length) return null;
    var ids = 0, classes = 0, tags = 0;
    steps.forEach(function (s) {
      [s.c].concat(s.c.nots).forEach(function (c) {
        if (c.id) ids++;
        classes += c.cls.length + c.attrs.length + (c.first ? 1 : 0) + (c.last ? 1 : 0) + (c.state ? c.state.length : 0);
        if (c.tag) tags++;
      });
    });
    return { steps: steps, weight: ids * 1e4 + classes * 100 + tags };
  }
  function parseSheet(text) {
    var i = 0, n = text.length;
    while (i < n) {
      var brace = text.indexOf('{', i);
      if (brace < 0) break;
      var depth = 1, j = brace + 1;
      while (j < n && depth > 0) { var ch = text.charAt(j++); if (ch === '{') depth++; else if (ch === '}') depth--; }
      var prelude = text.slice(i, brace).trim(), body = text.slice(brace + 1, j - 1);
      i = j;
      if (prelude.charAt(0) === '@') {
        var frames = /^@(?:-\w+-)?keyframes\s+["']?([^\s"']+)/i.exec(prelude);
        if (frames) keyframes[frames[1]] = parseFrames(body);
        else if (/^@font-face\b/i.test(prelude)) fontFace(body);
        else if (/^@(supports|layer)\b/i.test(prelude) || (/^@media\b/i.test(prelude) && mediaMatches(prelude.slice(6)))) parseSheet(body);
        continue;
      }
      var decls = parseDecls(body);
      if (decls) splitOut(prelude, ',').forEach(function (one) { addRule(one.trim(), decls); });
    }
  }
  // The host draws all text with one font: the first of the game's own that it can read.
  var fontChosen = false;
  function fontFace(body) {
    if (fontChosen || !g.__mv_fontUse) return;
    body.replace(/url\(\s*["']?([^"')]+)["']?\s*\)/g, function (_, url) {
      url = url.replace(/[?#].*$/, '');
      if (!fontChosen && /\.(ttf|otf|woff)$/i.test(url) && g.__mv_existsSync(url) && g.__mv_fontUse(url)) { fontChosen = true; widths = {}; }
    });
  }
  function mediaMatches(query) {
    if (/\bprint\b|\bnot\b/.test(query)) return false;
    var ok = true;
    query.replace(/\((min|max)-(width|height)\s*:\s*([\d.]+)px\)/g, function (_, way, what, px) {
      var have = what === 'width' ? g.innerWidth : g.innerHeight;
      if (way === 'min' ? have < px : have > px) ok = false;
    });
    return ok;
  }
  function parseFrames(body) {
    var out = [];
    body.replace(/([^{}]+)\{([^{}]*)\}/g, function (_, at, decls) {
      var d = parseDecls(decls);
      if (d) at.split(',').forEach(function (p) {
        p = p.trim();
        out.push({ at: p === 'from' ? 0 : p === 'to' ? 1 : parseFloat(p) / 100, map: d.normal });
      });
    });
    return out.sort(function (a, b) { return a.at - b.at; });
  }
  function addRule(text, decls) {
    var sel = parseSelector(text);
    if (!sel) return;
    var last = sel.steps[sel.steps.length - 1].c;
    var rule = { steps: sel.steps, weight: sel.weight, order: order++, decls: decls };
    var group = last.id ? rules.id : last.cls.length ? rules.cls : last.tag ? rules.tag : null;
    if (!group) rules.any.push(rule);
    else { var key = last.id || last.cls[0] || last.tag; if (!Object.prototype.hasOwnProperty.call(group, key)) group[key] = []; group[key].push(rule); }
    ruleCount++;
  }
  L.addCSS = function (text, base) {
    text = String(text || '').replace(/\/\*[\s\S]*?\*\//g, '').replace(/@(import|charset|namespace)\b\s*([^;]*);/gi, function (_, what, rest) {
      var m = /^import$/i.test(what) && /^(?:url\(\s*)?["']?([^"')]+)["']?\s*\)?(.*)$/.exec(rest);
      // An imported sheet comes before the one that imports it.
      if (m && !/^\w+:\/\//.test(m[1]) && (!m[2].trim() || mediaMatches(m[2]))) {
        var path = join(base || '', m[1]), t = read(path);
        if (t !== null) L.addCSS(t, path.replace(/[^/]*$/, ''));
      }
      return '';
    });
    if (base) text = text.replace(/url\(\s*(["']?)(?!data:|\w+:\/\/|\/)([^)"']+)\1\s*\)/g, function (_, q, u) { return 'url("' + join(base, u) + '")'; });
    parseSheet(text);
    memo = {}; memoSize = 0; version++;
  };
  function join(base, rel) {
    var out = [];
    (base + rel.replace(/[?#].*$/, '')).split('/').forEach(function (p) { if (p === '..' && out.length && out[out.length - 1] !== '..') out.pop(); else if (p !== '.') out.push(p); });
    return out.join('/');
  }
  function read(path) { try { return g.__mv_existsSync(path) ? g.__mv_readFileSync(path) : null; } catch (e) { return null; } }
  L.read = read;
  L.camel = camel;
  L.media = mediaMatches;
  // The selectors of a query, for L.matches. Throws for one it does not know, so that jQuery reads it itself.
  var parsed = {};
  L.selectors = function (text) {
    text = String(text).trim();
    if (has(parsed, text)) return parsed[text];
    var keep = [positional, states, attrNames, attrList];
    attrNames = {}; attrList = [];
    var out = splitOut(text, ',').map(function (one) { return parseSelector(one.trim()); });
    positional = keep[0]; states = keep[1]; attrNames = keep[2]; attrList = keep[3];
    if (!text || out.indexOf(null) >= 0) { var e = new Error("'" + text + "' is not a valid selector"); e.name = 'SyntaxError'; throw e; }
    return (parsed[text] = out);
  };
  L.matches = function (el, groups) {
    for (var i = 0; i < groups.length; i++) if (matches(el, groups[i].steps, groups[i].steps.length - 1)) return true;
    return false;
  };
  function has(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
  L.hover = function (chain) { hovered = chain; if (states) L.touch(); };
  // An element whose animation may have started: what waits for its end hears of it.
  var watched = [];
  L.watch = function (el) { if (watched.indexOf(el) < 0) watched.push(el); };
  L.ruleCount = function () { return ruleCount; };

  // ---- cascade ------------------------------------------------------------
  function tagOf(el) { return el.__tag || (el.__tag = String(el.tagName || '').toLowerCase()); }
  function classesOf(el) { return ' ' + (el._attrs && el._attrs['class'] || '') + ' '; }
  function sibling(el, step) {
    var kids = el.parentNode ? el.parentNode.childNodes : [], i = kids.indexOf(el) + step;
    while (kids[i] && kids[i].nodeType !== 1) i += step;
    return kids[i] || null;
  }
  function matchesCompound(el, c) {
    if (c.tag && c.tag !== tagOf(el)) return false;
    var attrs = el._attrs || {}, i;
    if (c.id && attrs.id !== c.id) return false;
    if (c.cls.length) {
      var have = classesOf(el);
      for (i = 0; i < c.cls.length; i++) if (have.indexOf(' ' + c.cls[i] + ' ') < 0) return false;
    }
    for (i = 0; i < c.attrs.length; i++) {
      var a = c.attrs[i], v = attrs[a[0]];
      if (v === undefined) return false;
      if (a[1] === null) continue;
      var w = a[2];
      if (a[1] === '=' ? v !== w : a[1] === '*=' ? v.indexOf(w) < 0 : a[1] === '^=' ? v.indexOf(w) !== 0 :
          a[1] === '$=' ? v.slice(-w.length) !== w : (' ' + v + ' ').indexOf(' ' + w + ' ') < 0) return false;
    }
    if (c.first && sibling(el, -1)) return false;
    if (c.last && sibling(el, 1)) return false;
    if (c.state) for (i = 0; i < c.state.length; i++) if (!inState(el, c.state[i])) return false;
    for (i = 0; i < c.nots.length; i++) if (matchesCompound(el, c.nots[i])) return false;
    return true;
  }
  function inState(el, state) {
    switch (state) {
      case 'hover': return hovered.indexOf(el) >= 0;
      case 'focus': return doc.activeElement === el;
      case 'checked': return !!(el.localName === 'option' ? el.selected : el.checked);
      case 'disabled': return !!el.disabled;
      case 'enabled': return /^(input|button|select|textarea|option)$/.test(tagOf(el)) && !el.disabled;
      case 'empty': return !el.childNodes.some(function (c) { return c.nodeType === 1 || (c.nodeType === 3 && c.nodeValue); });
    }
    return false;
  }
  function matches(el, steps, i) {
    if (!matchesCompound(el, steps[i].c)) return false;
    if (i === 0) return true;
    var join = steps[i].join, p;
    if (join === '>') return !!(p = el.parentNode) && p.nodeType === 1 && matches(p, steps, i - 1);
    if (join === '+') return !!(p = sibling(el, -1)) && matches(p, steps, i - 1);
    if (join === '~') { for (p = sibling(el, -1); p; p = sibling(p, -1)) if (matches(p, steps, i - 1)) return true; return false; }
    for (p = el.parentNode; p && p.nodeType === 1; p = p.parentNode) if (matches(p, steps, i - 1)) return true;
    return false;
  }
  // What the style sheets give +el+: { token, normal, important }. Elements of the same kind under the same kind of
  // parent share one, so a line of text costs one search, not one a letter.
  function cascade(el) {
    if (el.__cv === rulesVersion && el.__cc.memo === memo) return el.__cc;
    var p = el.parentNode, up = p && p.nodeType === 1 ? cascade(p).token : 0;
    var attrs = el._attrs || {};
    var key = up + '|' + tagOf(el) + '|' + (attrs.id || '') + '|' + (attrs['class'] || '');
    for (var i = 0; i < attrList.length; i++) key += '|' + (attrs[attrList[i]] === undefined ? '' : '=' + attrs[attrList[i]]);
    if (positional) key += '|' + siblingsKey(el);
    if (states) key += '|' + (hovered.indexOf(el) >= 0 ? 'h' : '') + (doc.activeElement === el ? 'f' : '') + (el.checked ? 'c' : '') + (el.disabled ? 'd' : '') + (el.childNodes.length ? '' : 'e');
    el.__cv = rulesVersion;
    if (el.__ck === key && el.__cc && el.__cc.memo === memo) return el.__cc;
    var found = memo[key];
    if (!found) {
      if (memoSize++ > 4000) { memo = {}; memoSize = 0; return cascade(el); }
      found = memo[key] = search(el);
    }
    el.__ck = key; el.__cc = found;
    return found;
  }
  function siblingsKey(el) {
    var prev = sibling(el, -1);
    return (prev ? tagOf(prev) + classesOf(prev) : '^') + (sibling(el, 1) ? '' : '$');
  }
  function search(el) {
    var list = [], attrs = el._attrs || {};
    function tryAll(group) {
      if (group) for (var i = 0; i < group.length; i++) if (matches(el, group[i].steps, group[i].steps.length - 1)) list.push(group[i]);
    }
    function own(map, key) { return Object.prototype.hasOwnProperty.call(map, key) ? map[key] : null; }
    if (attrs.id) tryAll(own(rules.id, attrs.id));
    (attrs['class'] || '').split(/\s+/).forEach(function (c, i, all) { if (c && all.indexOf(c) === i) tryAll(own(rules.cls, c)); });
    tryAll(own(rules.tag, tagOf(el)));
    tryAll(rules.any);
    list.sort(function (a, b) { return a.weight - b.weight || a.order - b.order; });
    var normal = {}, important = {}, k;
    list.forEach(function (r) {
      for (k in r.decls.normal) normal[k] = r.decls.normal[k];
      for (k in r.decls.important) important[k] = r.decls.important[k];
    });
    return { token: nextToken++, normal: normal, important: important, memo: memo };
  }

  // ---- computed style -----------------------------------------------------
  var INHERITED = ['color', 'fontSize', 'fontFamily', 'fontWeight', 'fontStyle', 'lineHeight', 'textAlign', 'visibility',
                   'whiteSpace', 'letterSpacing', 'textShadow', 'textStrokeWidth', 'textStrokeColor', 'cursor',
                   'pointerEvents', 'wordBreak'];
  var HIDDEN = { head: 1, script: 1, style: 1, title: 1, link: 1, meta: 1, noscript: 1, template: 1, datalist: 1, rp: 1 };
  var INLINE = { span: 1, a: 1, b: 1, strong: 1, i: 1, em: 1, font: 1, small: 1, big: 1, u: 1, s: 1, br: 1, label: 1, sub: 1,
                 sup: 1, code: 1, mark: 1, rt: 1, rb: 1, abbr: 1, q: 1, cite: 1, time: 1 };
  var ATOMIC = { img: 1, canvas: 1, video: 1, button: 1, input: 1, textarea: 1, select: 1, ruby: 1, svg: 1, iframe: 1, audio: 1 };
  var UA = {
    b: { fontWeight: 'bold' }, strong: { fontWeight: 'bold' }, i: { fontStyle: 'italic' }, em: { fontStyle: 'italic' },
    p: { marginTop: '1em', marginBottom: '1em' }, center: { textAlign: 'center' }, rt: { fontSize: '50%' },
    h1: { fontSize: '2em', fontWeight: 'bold', marginTop: '0.67em', marginBottom: '0.67em' },
    h2: { fontSize: '1.5em', fontWeight: 'bold', marginTop: '0.83em', marginBottom: '0.83em' },
    h3: { fontSize: '1.17em', fontWeight: 'bold', marginTop: '1em', marginBottom: '1em' },
    ul: { marginTop: '1em', marginBottom: '1em', paddingLeft: '40px' }, ol: { marginTop: '1em', marginBottom: '1em', paddingLeft: '40px' },
    body: { marginTop: '8px', marginRight: '8px', marginBottom: '8px', marginLeft: '8px' },
    pre: { whiteSpace: 'pre' }, small: { fontSize: '0.83em' }, table: { display: 'table', borderSpacing: '2px' }, tr: { display: 'table-row' },
    thead: { display: 'table-row-group' }, tbody: { display: 'table-row-group' }, tfoot: { display: 'table-row-group' },
    td: { display: 'table-cell', verticalAlign: 'middle' }, th: { display: 'table-cell', verticalAlign: 'middle', fontWeight: 'bold', textAlign: 'center' },
    hr: { marginTop: '8px', marginBottom: '8px', borderTopWidth: '1px', borderTopStyle: 'solid', borderTopColor: 'gray' },
    select: { fontSize: '13.333px', color: 'black', backgroundColor: 'white' }
  };
  var FIELD = { fontSize: '13.333px', color: 'black', backgroundColor: 'white', textAlign: 'left', whiteSpace: 'pre' };
  var BUTTON = { fontSize: '13.333px', color: 'black', backgroundColor: '#efefef', textAlign: 'center', paddingLeft: '6px', paddingRight: '6px', paddingTop: '1px', paddingBottom: '1px', boxSizing: 'border-box' };
  SIDES.forEach(function (d) {
    FIELD['border' + d + 'Width'] = BUTTON['border' + d + 'Width'] = '2px'; FIELD['border' + d + 'Style'] = BUTTON['border' + d + 'Style'] = 'solid';
    FIELD['border' + d + 'Color'] = BUTTON['border' + d + 'Color'] = '#767676'; FIELD['padding' + d] = '2px';
  });
  function agentStyle(el, tag) {
    if (tag === 'button') return BUTTON;
    if (tag === 'textarea') return FIELD;
    if (tag !== 'input') return UA[tag];
    var type = el.type;
    return type === 'hidden' ? { display: 'none' } : /^(button|submit|reset)$/.test(type) ? BUTTON : /^(checkbox|radio|range|image|color)$/.test(type) ? null : FIELD;
  }
  var ROOT = { color: 'black', fontSize: '16px', px: 16, fontFamily: 'sans-serif', fontWeight: 'normal', fontStyle: 'normal',
               lineHeight: 'normal', textAlign: 'left', visibility: 'visible', whiteSpace: 'normal', letterSpacing: 'normal' };

  function px(v, base, em, none) {
    if (v === undefined || v === null || v === '' || v === 'auto' || v === 'none' || v === 'normal') return none;
    if (typeof v === 'number') return v;
    if (v === '0px' || v === '0') return 0;
    var m = /^\s*([-+]?[\d.]+(?:e-?\d+)?)\s*(px|em|rem|%|vw|vh|pt)?\s*$/.exec(v);
    if (m) {
      var n = parseFloat(m[1]);
      switch (m[2]) {
        case 'em': return n * em;
        case 'rem': return n * 16;
        case '%': return base === null ? none : n * base / 100;
        case 'vw': return n * g.innerWidth / 100;
        case 'vh': return n * g.innerHeight / 100;
        case 'pt': return n * 4 / 3;
      }
      return n;
    }
    m = /^\s*calc\((.*)\)\s*$/.exec(v);
    if (m) return calc(m[1], base, em, none);
    return none;
  }
  function calc(text, base, em, none) {
    var total = 0, sign = 1, ok = true;
    words(text.replace(/\*/g, ' * ').replace(/\//g, ' / ')).forEach(function (w, i, all) {
      if (w === '+') { sign = 1; return; }
      if (w === '-') { sign = -1; return; }
      if (w === '*' || w === '/' || all[i - 1] === '*' || all[i - 1] === '/') return;
      var n = px(w.charAt(0) === '(' ? 'calc' + w : w, base, em, null);
      if (n === null) { ok = false; return; }
      for (var j = i + 1; all[j] === '*' || all[j] === '/'; j += 2) n = all[j] === '*' ? n * parseFloat(all[j + 1]) : n / parseFloat(all[j + 1]);
      total += sign * n;
    });
    return ok ? total : none;
  }

  // The style of +el+ under a parent whose style is +up+.
  function compute(el, up) {
    var c = cascade(el), kept = el.__cs;
    if (kept && kept.up === up && kept.c === c) return kept.s;
    var tag = tagOf(el), s = {}, k, i;
    var ua = agentStyle(el, tag);
    if (ua) for (k in ua) s[k] = ua[k];
    for (k in c.normal) s[k] = c.normal[k];
    var inline = el.__st || el.style;
    if (inline) for (k in inline) {
      var v = inline[k];
      if (v === '' || v === undefined || v === null || typeof v === 'function' || k === '_el' || k === 'cssText') continue;
      put(s, camel(k), v);
    }
    if (el._attrs && el._attrs.hidden !== undefined && s.display === undefined) s.display = 'none';
    if (s.animationName && s.animationName !== 'none') animate(el, s, c.important, up); else el.__an = null;
    for (k in c.important) s[k] = c.important[k];
    for (k in s) if (typeof s[k] === 'string' && s[k].indexOf('var(') >= 0) s[k] = resolveVars(s[k], s, up);
    for (i = 0; i < INHERITED.length; i++) {
      k = INHERITED[i];
      if (s[k] === undefined || s[k] === 'inherit') s[k] = up[k];
      else if (s[k] === 'initial') s[k] = ROOT[k];
    }
    s.vars = up.vars;
    for (k in s) if (k.charCodeAt(0) === 45) { if (s.vars === up.vars) s.vars = Object.create(up.vars || null); s.vars[k] = s[k]; }
    s.px = fontPx(s.fontSize, up.px);
    s.fontSize = s.px + 'px'; // what the elements inside get is the size, not the 1.3em that made it
    if (el._attrs && el._attrs.align && s.textAlign === up.textAlign) s.textAlign = /^(center|middle)$/i.test(el._attrs.align) ? '-webkit-center' : el._attrs.align;
    if (typeof s.lineHeight === 'string' && /(em|%)$/.test(s.lineHeight) && s.lineHeight !== up.lineHeight) s.lineHeight = px(s.lineHeight, s.px, s.px, 0) + 'px';
    if (s.display === undefined) s.display = HIDDEN[tag] ? 'none' : INLINE[tag] ? 'inline' : ATOMIC[tag] ? 'inline-block' : 'block';
    else if (s.display === 'inline' && ATOMIC[tag]) s.display = 'inline-block';
    el.__cs = s.animationName && s.animationName !== 'none' ? null : { up: up, c: c, s: s };
    return s;
  }
  var FONT_NAMES = { 'xx-small': 9, 'x-small': 10, small: 13, medium: 16, large: 18, 'x-large': 24, 'xx-large': 32 };
  function fontPx(v, up) {
    if (v === undefined || v === null) return up;
    if (FONT_NAMES[v]) return FONT_NAMES[v];
    if (v === 'larger') return up * 1.2;
    if (v === 'smaller') return up / 1.2;
    return px(v, up, up, up);
  }
  function resolveVars(text, s, up) {
    return text.replace(/var\(\s*(--[\w-]+)\s*(?:,\s*([^)]*))?\)/g, function (_, name, other) {
      var v = s[name] !== undefined ? s[name] : up.vars && up.vars[name];
      return v !== undefined ? v : other || '';
    });
  }
  function styleOf(el) {
    var p = el.parentNode;
    return compute(el, p && p.nodeType === 1 ? styleOf(p) : ROOT);
  }

  // ---- CSS animations -----------------------------------------------------
  var animating = false;
  function now() { return g.performance && g.performance.now ? g.performance.now() : Date.now(); }
  function ms(v) { var n = parseFloat(v) || 0; return /ms\s*$/.test(v) ? n : n * 1000; }
  function ease(kind, t) {
    if (kind === 'linear') return t;
    if (/^step/.test(kind)) return kind === 'step-start' ? 1 : t >= 1 ? 1 : 0;
    var c = /cubic-bezier\(([^)]*)\)/.exec(kind);
    c = c ? c[1].split(',').map(Number) : kind === 'ease-in' ? [0.42, 0, 1, 1] : kind === 'ease-out' ? [0, 0, 0.58, 1] :
        kind === 'ease-in-out' ? [0.42, 0, 0.58, 1] : [0.25, 0.1, 0.25, 1];
    var lo = 0, hi = 1, u = t;
    for (var i = 0; i < 14; i++) {
      var x = 3 * (1 - u) * (1 - u) * u * c[0] + 3 * (1 - u) * u * u * c[2] + u * u * u;
      if (x < t) lo = u; else hi = u;
      u = (lo + hi) / 2;
    }
    return 3 * (1 - u) * (1 - u) * u * c[1] + 3 * (1 - u) * u * u * c[3] + u * u * u;
  }
  function mix(a, b, t) {
    if (a === b) return a;
    var ra = String(a).match(/[-+]?[\d.]+|[^-+\d.]+/g) || [], rb = String(b).match(/[-+]?[\d.]+|[^-+\d.]+/g) || [];
    if (ra.length !== rb.length) return t < 0.5 ? a : b;
    var out = '';
    for (var i = 0; i < ra.length; i++) {
      var x = parseFloat(ra[i]), y = parseFloat(rb[i]);
      if (isFinite(x) && isFinite(y)) out += +(x + (y - x) * t).toFixed(4);
      else if (ra[i] === rb[i]) out += ra[i];
      else return t < 0.5 ? a : b;
    }
    return out;
  }
  function animate(el, s, important, up) {
    var frames = keyframes[String(s.animationName).split(',')[0].trim()];
    if (!frames || !frames.length) return;
    var key = s.animationName + '|' + s.animationDuration + '|' + s.animationDelay;
    if (!el.__an || el.__an.key !== key) el.__an = { key: key, start: now() };
    var length = ms(s.animationDuration || '0s'), t = now() - el.__an.start - ms(s.animationDelay || '0s');
    var count = s.animationIterationCount === 'infinite' ? Infinity : parseFloat(s.animationIterationCount || '1');
    var fill = s.animationFillMode || 'none', turn, at;
    if (t < 0) { animating = true; if (fill !== 'both' && fill !== 'backwards') return; turn = 0; at = 0; }
    else if (length <= 0 || t >= length * count) {
      if (fill !== 'both' && fill !== 'forwards') return;
      turn = count === Infinity ? 0 : Math.max(0, Math.ceil(count) - 1); at = count === Infinity ? 1 : count - turn;
    } else { animating = true; turn = Math.floor(t / length); at = t / length - turn; }
    var way = s.animationDirection || 'normal';
    if (way === 'reverse' || (way === 'alternate' && turn % 2) || (way === 'alternate-reverse' && turn % 2 === 0)) at = 1 - at;
    var names = {}, k;
    frames.forEach(function (f) { for (var n in f.map) names[n] = true; });
    var timing = s.animationTimingFunction || 'ease';
    for (k in names) {
      var a = null, b = null;
      for (var i = 0; i < frames.length; i++) if (frames[i].map[k] !== undefined) {
        if (frames[i].at <= at) a = frames[i]; else if (!b) b = frames[i];
      }
      var from = a ? a.map[k] : s[k], to = b ? b.map[k] : a && a.at < 1 && at > a.at ? s[k] : a ? a.map[k] : s[k];
      if (from === undefined) from = k === 'opacity' ? '1' : k === 'transform' ? 'none' : to;
      if (to === undefined) to = k === 'opacity' ? '1' : k === 'transform' ? 'none' : from;
      if (k === 'transform' && from !== to) { if (from === 'none') from = neutral(to); if (to === 'none') to = neutral(from); }
      var x0 = a ? a.at : 0, x1 = b ? b.at : 1;
      s[k] = x1 > x0 && from !== to ? mix(from, to, ease(timing, (at - x0) / (x1 - x0))) : from;
    }
  }
  function neutral(transform) {
    return transform.replace(/(\w+)\(([^)]*)\)/g, function (_, f, args) {
      return f + '(' + args.replace(/[-+]?[\d.]+/g, /^scale/.test(f) ? '1' : '0') + ')';
    });
  }

  // ---- text ---------------------------------------------------------------
  var widths = {};
  function measure(font, ch) {
    var w = widths[font] || (widths[font] = {});
    if (w[ch] !== undefined) return w[ch];
    // Not the canvas's measureText, which only knows the width of text in MV's own font.
    return (w[ch] = g.__mv_fontMeasure(parseFloat(/([\d.]+)px/.exec(font)[1]), ch, 1));
  }
  function fontOf(s) {
    if (s.font_) return s.font_;
    var heavy = s.fontWeight === 'bold' || s.fontWeight === 'bolder' || parseInt(s.fontWeight, 10) >= 600;
    return (s.font_ = (s.fontStyle === 'italic' ? 'italic ' : '') + (heavy ? 'bold ' : '') + Math.round(s.px * 100) / 100 + 'px ' + (s.fontFamily || 'sans-serif'));
  }
  function textWidth(text, s) { var w = 0, font = fontOf(s); for (var i = 0; i < text.length; i++) w += measure(font, text.charAt(i)); return w; }
  // How far text reaches above and below its baseline.
  function above(s) { return Math.round(s.px * 0.905); }
  function below(s) { return Math.round(s.px * 0.212); }
  function lineHeight(s) {
    if (s.lineHeight === 'normal' || s.lineHeight === undefined || s.lineHeight === '') return above(s) + below(s) + Math.round(s.px * 0.033);
    if (/^[\d.]+$/.test(s.lineHeight)) return parseFloat(s.lineHeight) * s.px;
    return px(s.lineHeight, s.px, s.px, s.px * 1.15);
  }
  function breaksAround(ch) { return ch.charCodeAt(0) >= 0x2E80; }

  // ---- layout -------------------------------------------------------------
  // A box: x, y, w, h of its border edge on the page; in: its padding edge; items: boxes and pieces of text in their
  // order; out: positioned boxes.
  function Box(el, s) {
    this.el = el; this.s = s; this.x = this.y = this.w = this.h = 0;
    this.items = []; this.out = []; this.in = null; this.mt = this.mb = this.ml = this.mr = 0; this.m = null;
  }
  function shift(b, dx, dy) {
    if (!dx && !dy) return;
    b.x += dx; b.y += dy;
    if (b.in) { b.in.x += dx; b.in.y += dy; }
    if (b.baseline !== undefined) b.baseline += dy;
    b.items.forEach(function (i) { if (i.text !== undefined) { i.x += dx; i.y += dy; } else shift(i, dx, dy); });
    b.out.forEach(function (i) { shift(i, dx, dy); });
  }
  function isOut(s) { return s.position === 'absolute' || s.position === 'fixed'; }

  function natural(el) {
    var w = el.naturalWidth || (el.__h && g.__mv_canvasWidth ? g.__mv_canvasWidth(el.__h) : 0) || 0;
    var h = el.naturalHeight || (el.__h && g.__mv_canvasHeight ? g.__mv_canvasHeight(el.__h) : 0) || 0;
    return [w, h];
  }
  function sizes(b, cw) {
    var s = b.s, em = s.px, side = function (name) { return px(s[name], cw, em, 0) || 0; };
    b.mt = side('marginTop'); b.mr = side('marginRight'); b.mb = side('marginBottom'); b.ml = side('marginLeft');
    b.pt = side('paddingTop'); b.pr = side('paddingRight'); b.pb = side('paddingBottom'); b.pl = side('paddingLeft');
    ['Top', 'Right', 'Bottom', 'Left'].forEach(function (n, i) {
      var style = s['border' + n + 'Style'];
      b['b' + 'trbl'.charAt(i)] = style && style !== 'none' && style !== 'hidden' ? px(s['border' + n + 'Width'], null, em, 3) : 0;
    });
  }
  // Lays +el+ out with the corner of its margin at x, y, in a parent of width cw (height ch, or null when not known).
  // +shrink+: as wide as its content, unless a width is given. +given+: { w, h } of the border box from outside.
  function place(el, s, x, y, cw, ch, around, shrink, given) {
    var b = new Box(el, s), em = s.px, tag = tagOf(el);
    el.__n = b;
    sizes(b, cw);
    var across = b.pl + b.pr + b.bl + b.br, down = b.pt + b.pb + b.bt + b.bb;
    var inner = s.boxSizing === 'border-box' ? [across, down] : [0, 0];
    var w = px(s.width, cw, em, null), h = px(s.height, ch, em, null);
    if (w !== null) w = Math.max(0, w - inner[0]);
    if (h !== null) h = Math.max(0, h - inner[1]);
    if (given && given.w !== null && w === null) w = Math.max(0, given.w - across);
    if (given && given.h !== null && h === null) h = Math.max(0, given.h - down);
    if (tag === 'img' || tag === 'canvas' || tag === 'video') {
      var size = natural(el), aw = px(el._attrs && el._attrs.width, cw, em, null), ah = px(el._attrs && el._attrs.height, ch, em, null);
      if (tag === 'canvas') { aw = null; ah = null; }
      if (w === null) w = aw; if (h === null) h = ah;
      if (w === null) w = h !== null && size[1] ? h * size[0] / size[1] : size[0];
      if (h === null) h = size[0] ? w * size[1] / size[0] : size[1];
    } else if (tag === 'input' || tag === 'textarea') {
      var small = /^(checkbox|radio)$/.test(el.type), press = /^(button|submit|reset)$/.test(el.type);
      if (w === null) w = small ? 13 : press ? textWidth(String(el.value), s) : el.type === 'range' ? 129 : 160;
      if (h === null) h = small ? 13 : el.type === 'range' ? 16 : lineHeight(s) * (parseInt(el._attrs.rows, 10) || (tag === 'textarea' ? 2 : 1));
    }
    if (given && given.force) { w = Math.max(0, given.w - across); if (given.h !== null) h = Math.max(0, given.h - down); }
    var most = px(s.maxWidth, cw, em, null), least = px(s.minWidth, cw, em, null);
    var known = w !== null;
    if (w === null) w = Math.max(0, cw - b.ml - b.mr - across);
    if (most !== null) w = Math.min(w, Math.max(0, most - inner[0]));
    if (least !== null) w = Math.max(w, least - inner[0]);
    b.x = x + b.ml; b.y = y + b.mt;
    var got = null;
    if (!known && shrink) {
      got = fill(b, w, h, around, true);
      var need = Math.min(w, Math.ceil(got.w * 100) / 100);
      if (least !== null) need = Math.max(need, least - inner[0]);
      if (need !== w || (s.textAlign && s.textAlign !== 'left')) { w = need; b.items = []; b.out = []; got = null; }
    }
    if (!got) got = fill(b, w, h, around, false);
    var tall = h !== null ? h : got.h, mostH = px(s.maxHeight, ch, em, null), leastH = px(s.minHeight, ch, em, null);
    if (mostH !== null) tall = Math.min(tall, Math.max(0, mostH - inner[1]));
    if (leastH !== null) tall = Math.max(tall, leastH - inner[1]);
    b.w = w + across; b.h = tall + down;
    if (s.display === 'table-cell' && s.verticalAlign === 'middle' && got.h < tall)
      b.items.forEach(function (i) { if (i.text !== undefined) i.y += (tall - got.h) / 2; else shift(i, 0, (tall - got.h) / 2); });
    b.in = b.in || {};
    b.in.x = b.x + b.bl; b.in.y = b.y + b.bt; b.in.w = w + b.pl + b.pr; b.in.h = tall + b.pt + b.pb;
    if (!shrink && known && !isOut(s) && s.marginLeft === 'auto') {
      var room = cw - b.w - (s.marginRight === 'auto' ? 0 : b.mr);
      if (room > 0) shift(b, s.marginRight === 'auto' ? room / 2 : room, 0);
    }
    if (b.late) placeOut(b);
    if (el.__top || el.__left) scrolled(b);
    if (s.position === 'relative') {
      var dx = px(s.left, cw, em, null), dy = px(s.top, ch, em, null);
      if (dx === null) dx = -px(s.right, cw, em, 0);
      if (dy === null) dy = -px(s.bottom, ch, em, 0);
      shift(b, dx || 0, dy || 0);
    }
    return b;
  }
  function scrolled(b) {
    // No further than what there is, as a script that asks for the end of a long log expects.
    var right = 0, down = 0;
    b.items.concat(b.out).forEach(function (i) { right = Math.max(right, i.x + i.w - b.in.x + b.pr); down = Math.max(down, i.y + i.h - b.in.y + b.pb); });
    b.el.__left = Math.max(0, Math.min(b.el.__left || 0, right - b.in.w)); b.el.__top = Math.max(0, Math.min(b.el.__top || 0, down - b.in.h));
    var dx = -b.el.__left, dy = -b.el.__top;
    b.items.concat(b.out).forEach(function (i) { if (i.text !== undefined) { i.x += dx; i.y += dy; } else shift(i, dx, dy); });
  }
  // The positioned boxes that wait for +b+'s size. +around+ is the box a positioned one measures from.
  function placeOut(b) {
    var late = b.late, a = b.in;
    b.late = null;
    late.forEach(function (o) {
      var s = o.s, em = s.px;
      var left = px(s.left, a.w, em, null), right = px(s.right, a.w, em, null);
      var top = px(s.top, a.h, em, null), bottom = px(s.bottom, a.h, em, null);
      var given = { w: null, h: null }, probe = new Box(o.el, s);
      sizes(probe, a.w);
      var wide = left !== null && right !== null ? Math.max(0, a.w - left - right - probe.ml - probe.mr) : null;
      if (wide !== null) given.w = wide;
      if (top !== null && bottom !== null) given.h = Math.max(0, a.h - top - bottom - probe.mt - probe.mb);
      var c = place(o.el, s, 0, 0, a.w, a.h, null, true, given);
      var x = left !== null ? a.x + left : right !== null ? a.x + a.w - right - c.w - c.mr - c.ml : o.x;
      var y = top !== null ? a.y + top : bottom !== null ? a.y + a.h - bottom - c.h - c.mb - c.mt : o.y;
      if (wide !== null && c.w < wide && s.marginLeft === 'auto') x += s.marginRight === 'auto' ? (wide - c.w) / 2 : wide - c.w;
      shift(c, x, y);
      o.owner.out.push(c);
      c.base = b;
    });
  }

  // Lays out what is in +b+, whose content is +w+ wide; gives the size it takes.
  function fill(b, w, h, around, loose) {
    var s = b.s, el = b.el, tag = tagOf(el);
    var x = b.x + b.bl + b.pl, y = b.y + b.bt + b.pt;
    if (isOut(s) || (s.position && s.position !== 'static') || (s.transform && s.transform !== 'none') || !around) { around = b; b.late = []; }
    b.around = around;
    if (tag === 'img' || tag === 'canvas' || tag === 'video') return { w: w, h: h || 0 };
    if (tag === 'input' || tag === 'textarea') {
      if (/^(checkbox|radio|range|color|image)$/.test(el.type)) return { w: w, h: h || 0 };
      var value = String(el.value === undefined ? '' : el.value), faint = !value && el.placeholder && !/^(button|submit|reset)$/.test(el.type), shown = faint ? el.placeholder : value;
      if (el.type === 'password' && !faint) shown = shown.replace(/[\s\S]/g, '\u2022');
      if (doc.activeElement === el && !faint) shown += '|';
      if (shown) {
        var room = /^(button|submit|reset)$/.test(el.type) ? Math.max(0, (w - textWidth(shown, s)) / 2) : 0;
        shown.split('\n').forEach(function (t, n) {
          b.items.push({ text: t, s: faint ? Object.assign({}, s, { color: 'gray' }) : s, el: el, x: x + room, y: y + (tag === 'textarea' ? n * lineHeight(s) + (lineHeight(s) - above(s) - below(s)) / 2 : ((h || s.px) - above(s) - below(s)) / 2), w: textWidth(t, s), h: above(s) + below(s) });
        });
      }
      b.baseline = y + ((h || s.px) - above(s) - below(s)) / 2 + above(s);
      return { w: w, h: h || 0 };
    }
    if (tag === 'svg' || tag === 'iframe' || tag === 'audio' || tag === 'select') return { w: w === null ? 0 : w, h: h || 0 };
    if (s.display === 'flex' || s.display === 'inline-flex') return flex(b, x, y, w, h, around, loose);
    if (s.display === 'table' || s.display === 'inline-table') return table(b, x, y, w, h, around, loose);
    var lines = new Lines(b, x, y, w), top = y, before = 0, widest = 0, ruby = [], floats = lines.floats;
    function past(side) {
      return floats.reduce(function (low, f) { return side === 'both' || side === f.side ? Math.max(low, f.y + f.h) : low; }, lines.y + before);
    }
    function float(kid, ks) {
      var c = place(kid, ks, 0, 0, w, h, around, true), cw = c.w + c.ml + c.mr, ch = c.h + c.mt + c.mb, at = lines.y + before;
      if (ks.clear && ks.clear !== 'none') at = past(ks.clear);
      if (lines.line.length && lines.w + cw > lines.room(at)[1]) at += lineHeight(s);
      for (var r = lines.room(at); cw > r[1] && floats.some(function (f) { return f.y <= at && f.y + f.h > at; }); r = lines.room(at))
        at = Math.min.apply(null, floats.filter(function (f) { return f.y + f.h > at; }).map(function (f) { return f.y + f.h; }));
      shift(c, ks.float === 'right' ? r[0] + r[1] - cw : r[0], at);
      b.items.push(c);
      floats.push({ side: ks.float, x: c.x - c.ml, y: at, w: cw, h: ch });
      widest = Math.max(widest, floats.reduce(function (sum, f) { return f.y <= at && f.y + f.h > at ? sum + f.w : sum; }, 0));
    }
    function block(kid, ks) {
      lines.end();
      widest = Math.max(widest, lines.widest);
      if (ks.clear && ks.clear !== 'none' && past(ks.clear) > lines.y + before) { lines.y = past(ks.clear); before = 0; }
      var c = place(kid, ks, x, 0, w, h, around, loose && ks.width === undefined);
      var gap = before > 0 && c.mt > 0 ? Math.max(before, c.mt) : before + c.mt;
      var spare = s.textAlign === '-webkit-center' && ks.marginLeft !== 'auto' ? (w - c.w - c.ml - c.mr) / 2 : 0;
      shift(c, loose ? 0 : Math.max(0, spare), lines.y + gap - c.mt);
      if (c.baseline !== undefined) b.baseline = c.baseline;
      b.items.push(c);
      lines.y = c.y + c.h; before = c.mb;
      widest = Math.max(widest, c.w + c.ml + c.mr);
    }
    function inline(node, up) {
      for (var i = 0; i < node.childNodes.length; i++) {
        var kid = node.childNodes[i];
        if (kid.nodeType === 3) {
          if (kid.nodeValue) { if (before && /\S/.test(kid.nodeValue)) { lines.y += before; before = 0; } lines.text(kid.nodeValue, up, node); }
          continue;
        }
        if (kid.nodeType !== 1) continue;
        var ks = compute(kid, up);
        kid.__n = null;
        if (ks.display === 'none') continue;
        if (isOut(ks)) {
          around.late.push({ el: kid, s: ks, x: x + (ks.display === 'inline' ? lines.w : 0), y: lines.y + before, owner: b });
          continue;
        }
        if (tagOf(kid) === 'br') { if (before) { lines.y += before; before = 0; } lines.br(up); continue; }
        if (tagOf(kid) === 'rt') { ruby.push([kid, ks]); continue; }
        if (ks.float && ks.float !== 'none') { float(kid, ks); continue; }
        if (ks.display === 'inline') {
          kid.__n = { inline: true, s: ks, el: kid, x: 0, y: 0, w: 0, h: 0, seen: false };
          var pad = px(ks.paddingLeft, w, ks.px, 0) + px(ks.marginLeft, w, ks.px, 0);
          if (pad) lines.gap(pad);
          inline(kid, ks);
          pad = px(ks.paddingRight, w, ks.px, 0) + px(ks.marginRight, w, ks.px, 0);
          if (pad) lines.gap(pad);
        } else if (/^inline-/.test(ks.display) || ks.display === 'table-cell') {
          if (before) { lines.y += before; before = 0; }
          lines.atom(place(kid, ks, 0, 0, w, h, around, true));
        } else block(kid, ks);
      }
    }
    inline(el, s);
    lines.end();
    widest = Math.max(widest, lines.widest);
    if (ruby.length) {
      ruby.forEach(function (r) {
        var word = String(r[0].textContent || ''), font = fontOf(r[1]), rw = 0;
        for (var i = 0; i < word.length; i++) rw += measure(font, word.charAt(i));
        b.items.push({ text: word, s: r[1], el: r[0], x: x + (widest - rw) / 2, y: top + (lineHeight(s) - above(s) - below(s)) / 2 - r[1].px, w: rw, h: above(r[1]) + below(r[1]) });
      });
    }
    var end = lines.y + (b.pb || b.bb ? before : 0);
    // A box that keeps its floats to itself is as tall as they are.
    if (floats.length && (loose || isOut(s) || s.display !== 'block' || (s.overflow && s.overflow !== 'visible') || (s.float && s.float !== 'none'))) end = Math.max(end, past('both'));
    return { w: widest, h: Math.max(0, end - top) };
  }

  function table(b, x, y, w, h, around, loose) {
    var s = b.s, rows = [], loner = null, cols = [], fixed = [];
    var gaps = s.borderCollapse === 'collapse' ? [0, 0] : words(s.borderSpacing || '0').map(function (v) { return px(v, null, s.px, 0); });
    var gx = gaps[0], gy = gaps.length > 1 ? gaps[1] : gx;
    (function collect(node, up) {
      node.childNodes.forEach(function (kid) {
        if (kid.nodeType !== 1) return;
        var ks = compute(kid, up);
        kid.__n = null;
        if (ks.display === 'none') return;
        if (isOut(ks)) { around.late.push({ el: kid, s: ks, x: x, y: y, owner: b }); return; }
        if (/^table-(row|header|footer)-group$/.test(ks.display)) { loner = null; collect(kid, ks); return; }
        if (ks.display === 'table-row') { loner = null; rows.push({ el: kid, s: ks, cells: cells(kid, ks) }); return; }
        if (!loner) rows.push(loner = { el: null, s: s, cells: [] });
        loner.cells.push({ el: kid, s: ks, span: 1 });
      });
    })(b.el, s);
    function cells(row, up) {
      var out = [];
      row.childNodes.forEach(function (kid) {
        if (kid.nodeType !== 1) return;
        var ks = compute(kid, up);
        kid.__n = null;
        if (ks.display === 'none') return;
        if (isOut(ks)) { around.late.push({ el: kid, s: ks, x: x, y: y, owner: b }); return; }
        out.push({ el: kid, s: ks, span: Math.max(1, parseInt(kid._attrs.colspan, 10) || 1) });
      });
      return out;
    }
    rows.forEach(function (r) {
      var at = 0;
      r.cells.forEach(function (c) {
        c.at = at; at += c.span;
        while (cols.length < at) { cols.push(0); fixed.push(false); }
        if (c.span > 1) return;
        cols[c.at] = Math.max(cols[c.at], place(c.el, c.s, 0, 0, w, h, around, true).w);
        if (c.s.width && c.s.width !== 'auto') fixed[c.at] = true;
      });
    });
    var spare = w - gx * (cols.length + 1) - cols.reduce(function (a, c) { return a + c; }, 0);
    if ((!loose && s.width && s.width !== 'auto') || spare < 0) {
      var open = cols.filter(function (c, i) { return !fixed[i]; }).length, take = spare > 0 && open ? open : 0;
      var sum = cols.reduce(function (a, c) { return a + c; }, 0) || 1;
      cols = cols.map(function (c, i) { return take ? (fixed[i] ? c : c + spare / take) : c + spare * c / sum; });
    }
    var top = y + gy, wide = cols.reduce(function (a, c) { return a + c + gx; }, gx);
    rows.forEach(function (r) {
      var tall = r.el ? px(r.s.height, h, r.s.px, 0) || 0 : 0, left;
      r.cells.forEach(function (c) {
        c.w = gx * (c.span - 1);
        for (var i = c.at; i < c.at + c.span; i++) c.w += cols[i];
        tall = Math.max(tall, place(c.el, c.s, 0, 0, c.w, null, around, true, { w: c.w, h: null, force: true }).h);
      });
      var into = b;
      if (r.el) {
        into = new Box(r.el, r.s); r.el.__n = into; into.x = x + gx; into.y = top; into.w = wide - gx * 2; into.h = tall;
        into.bt = into.br = into.bb = into.bl = into.pt = into.pr = into.pb = into.pl = 0; into.in = { x: into.x, y: into.y, w: into.w, h: into.h };
        b.items.push(into);
      }
      r.cells.forEach(function (c) {
        left = x + gx;
        for (var i = 0; i < c.at; i++) left += cols[i] + gx;
        var box = place(c.el, c.s, 0, 0, c.w, tall, around, true, { w: c.w, h: tall, force: true });
        shift(box, left - box.x, top - box.y);
        into.items.push(box);
      });
      top += tall + gy;
    });
    return { w: wide, h: top - y };
  }

  function flex(b, x, y, w, h, around, loose) {
    var s = b.s, column = /^column/.test(s.flexDirection || ''), kids = [], grow = 0, gap = px(s.gap, w, s.px, 0) || 0;
    b.el.childNodes.forEach(function (kid) {
      if (kid.nodeType !== 1) return;
      var ks = compute(kid, s);
      kid.__n = null;
      if (ks.display === 'none') return;
      if (isOut(ks)) { around.late.push({ el: kid, s: ks, x: x, y: y, owner: b }); return; }
      if (ks.display === 'inline') ks.display = 'block';
      var c = place(kid, ks, x, y, w, h, around, !(column && !loose && (s.alignItems === undefined || s.alignItems === 'stretch')));
      kids.push(c); grow += parseFloat(ks.flexGrow) || 0;
    });
    if (/reverse$/.test(s.flexDirection || '')) kids.reverse();
    var used = gap * Math.max(0, kids.length - 1), cross = 0;
    kids.forEach(function (c) {
      used += column ? c.h + c.mt + c.mb : c.w + c.ml + c.mr;
      cross = Math.max(cross, column ? c.w + c.ml + c.mr : c.h + c.mt + c.mb);
    });
    var main = column ? h : loose ? null : w, free = main === null ? 0 : main - used, full = column ? (loose ? cross : w) : h === null ? cross : h;
    if (free > 0 && grow > 0) {
      kids = kids.map(function (c) {
        var part = free * (parseFloat(c.s.flexGrow) || 0) / grow;
        return part ? place(c.el, c.s, x, y, w, h, around, true, column ? { w: null, h: c.h + part } : { w: c.w + part, h: null }) : c;
      });
      free = 0;
    }
    var j = s.justifyContent || 'flex-start', at = 0, between = gap;
    if (j === 'center') at = free / 2;
    else if (j === 'flex-end' || j === 'end' || j === 'right') at = free;
    else if (free > 0 && j === 'space-between' && kids.length > 1) between += free / (kids.length - 1);
    else if (free > 0 && (j === 'space-around' || j === 'space-evenly') && kids.length) {
      var share = free / (kids.length + (j === 'space-evenly' ? 1 : 0));
      at = j === 'space-evenly' ? share : share / 2; between += share;
    }
    kids.forEach(function (c) {
      var align = c.s.alignSelf && c.s.alignSelf !== 'auto' ? c.s.alignSelf : s.alignItems || 'stretch';
      var spare = full - (column ? c.w + c.ml + c.mr : c.h + c.mt + c.mb);
      var side = align === 'center' ? spare / 2 : align === 'flex-end' || align === 'end' ? spare : 0;
      shift(c, column ? side : at, column ? at : side);
      at += (column ? c.h + c.mt + c.mb : c.w + c.ml + c.mr) + between;
      b.items.push(c);
    });
    return column ? { w: cross, h: used } : { w: used, h: cross };
  }

  // Lines of text and of boxes that stand in them.
  function Lines(b, x, y, width) {
    this.b = b; this.x = x; this.y = y; this.width = width; this.w = 0; this.widest = 0;
    this.line = []; this.word = []; this.wordW = 0; this.space = false; this.floats = [];
  }
  // [left, width] that the floats leave a line at +y+.
  Lines.prototype.room = function (y) {
    var l = this.x, r = this.x + this.width;
    this.floats.forEach(function (f) { if (f.y <= y && f.y + f.h > y) { if (f.side === 'right') r = Math.min(r, f.x); else l = Math.max(l, f.x + f.w); } });
    return [l, Math.max(0, r - l)];
  };
  Lines.prototype.text = function (text, s, el) {
    var font = fontOf(s), keep = /^(pre|pre-wrap|break-spaces)$/.test(s.whiteSpace || ''), nowrap = s.whiteSpace === 'nowrap' || s.whiteSpace === 'pre';
    var extra = px(s.letterSpacing, 0, s.px, 0) || 0;
    for (var i = 0; i < text.length; i++) {
      var ch = text.charAt(i), code = text.charCodeAt(i);
      if (code >= 0xD800 && code < 0xDC00) ch += text.charAt(++i);
      if (ch === '\n' && (keep || s.whiteSpace === 'pre-line')) { this.br(s); continue; }
      if (ch === ' ' || ch === '\n' || ch === '\t' || ch === '\r') {
        if (!keep && (this.space || (!this.line.length && !this.word.length))) continue;
        if (!nowrap) this.commit();
        var sp = measure(font, ' ') + extra;
        if (nowrap) this.push(' ', sp, s, el, font); else if (this.line.length || keep) { this.line.push({ text: ' ', s: s, el: el, w: sp, h: above(s) + below(s), blank: true }); this.w += sp; }
        this.space = !keep;
        continue;
      }
      this.space = false;
      var cjk = !nowrap && breaksAround(ch);
      // Closing marks and small kana stay with the letter before them.
      if (cjk && !/[、。，．・：；？！ー」』）】〉》ぁぃぅぇぉっゃゅょァィゥェォッャュョ…]/.test(ch)) this.commit();
      this.push(ch, measure(font, ch) + extra, s, el, font);
      if (nowrap) continue;
      if (s.wordBreak === 'break-all') this.commit();
    }
  };
  Lines.prototype.push = function (ch, w, s, el, font) {
    var last = this.word[this.word.length - 1];
    if (last && last.text !== undefined && last.s === s && last.el === el) { last.text += ch; last.w += w; }
    else this.word.push({ text: ch, s: s, el: el, w: w, h: above(s) + below(s) });
    this.wordW += w;
  };
  Lines.prototype.atom = function (box) {
    this.commit();
    this.word.push(box); this.wordW = box.w + box.ml + box.mr;
    this.commit(); this.space = false;
  };
  Lines.prototype.gap = function (w) { this.word.push({ text: '', s: this.b.s, el: this.b.el, w: w, h: 0 }); this.wordW += w; };
  Lines.prototype.commit = function () {
    if (!this.word.length) return;
    if (this.line.length && this.w + this.wordW > this.room(this.y)[1] + 0.01) this.flush();
    Array.prototype.push.apply(this.line, this.word);
    this.w += this.wordW;
    this.word = []; this.wordW = 0;
  };
  Lines.prototype.br = function (s) {
    this.commit();
    if (this.line.length) this.flush(); else this.y += lineHeight(s);
    this.space = false;
  };
  Lines.prototype.flush = function () {
    while (this.line.length && this.line[this.line.length - 1].blank) this.w -= this.line.pop().w;
    var self = this, room = this.room(this.y), own = this.b.s, up = 0, down = 0, tall = 0;
    // Each piece stands on the line's baseline: up and down are the furthest any of them, and the box's own font, reach.
    function reach(s) { var lead = (lineHeight(s) - above(s) - below(s)) / 2; up = Math.max(up, lead + above(s) + raised(s)); down = Math.max(down, lead + below(s) - raised(s)); }
    function raised(s) {
      var v = s.verticalAlign;
      return !v || s === own || v === 'baseline' ? 0 : v === 'super' ? own.px / 3 : v === 'sub' ? -own.px / 5 : /^[-+.\d]/.test(v) ? px(v, lineHeight(s), s.px, 0) : 0;
    }
    // How much of a box is above the baseline: down to its own last line, or all of it.
    function rise(i) {
      var v = i.s.verticalAlign, whole = i.h + i.mt + i.mb;
      if (v === 'middle') return whole / 2 + own.px * 0.26;
      if (v === 'text-top') return above(own);
      if (v === 'text-bottom') return whole - below(own);
      return (i.baseline !== undefined && !/^(hidden|auto|scroll)$/.test(i.s.overflow || '') ? i.baseline - i.y + i.mt : whole) + raised(i.s);
    }
    reach(own);
    this.line.forEach(function (i) {
      if (i.text !== undefined) { if (i.h) reach(i.s); return; }
      var v = i.s.verticalAlign, whole = i.h + i.mt + i.mb;
      if (v === 'top' || v === 'bottom') { tall = Math.max(tall, whole); return; }
      up = Math.max(up, rise(i)); down = Math.max(down, whole - rise(i));
    });
    tall = Math.max(tall, up + down);
    var base = this.y + up;
    this.b.baseline = base;
    var align = this.b.s.textAlign, x = room[0];
    if (align === 'center' || align === '-webkit-center') x += Math.max(0, (room[1] - this.w) / 2);
    else if (align === 'right' || align === 'end') x += Math.max(0, room[1] - this.w);
    this.line.forEach(function (i) {
      if (i.text !== undefined) {
        i.x = x; i.y = base - above(i.s) - raised(i.s);
        if (i.text) self.b.items.push(i);
        x += i.w;
      } else {
        var va = i.s.verticalAlign, dy = va === 'top' ? 0 : va === 'bottom' ? tall - i.h - i.mt - i.mb : up - rise(i);
        shift(i, x - (i.x - i.ml), self.y + dy - (i.y - i.mt));
        self.b.items.push(i);
        x += i.w + i.ml + i.mr;
      }
    });
    this.widest = Math.max(this.widest, this.w);
    this.y += tall; this.line = []; this.w = 0;
  };
  Lines.prototype.end = function () { this.commit(); if (this.line.length) this.flush(); this.space = false; };

  // ---- the laid out page --------------------------------------------------
  var root = null, laid = 0, serial = 0;
  function layout() {
    if (root && laid === version) return;
    laid = version; animating = false; serial++;
    var html = doc.documentElement;
    if (!html) { root = null; return; }
    var s = compute(html, ROOT);
    s.position = 'relative';
    root = place(html, s, 0, 0, g.innerWidth, g.innerHeight, null, false, { w: g.innerWidth, h: g.innerHeight });
    visit(root, [1, 0, 0, 1, 0, 0], function (b, m) {
      b.m = m; b.serial = serial;
      b.items.forEach(function (i) {
        if (i.text === undefined) return;
        for (var p = i.el; p && p.__n && p.__n.inline; p = p.parentNode) {
          var n = p.__n;
          if (!n.seen) { n.seen = true; n.x = i.x; n.y = i.y; n.w = i.w; n.h = i.h; n.m = m; n.serial = serial; continue; }
          var r = Math.max(n.x + n.w, i.x + i.w), d = Math.max(n.y + n.h, i.y + i.h);
          n.x = Math.min(n.x, i.x); n.y = Math.min(n.y, i.y); n.w = r - n.x; n.h = d - n.y;
        }
      });
    });
  }
  function mul(a, b) {
    return [a[0] * b[0] + a[2] * b[1], a[1] * b[0] + a[3] * b[1], a[0] * b[2] + a[2] * b[3], a[1] * b[2] + a[3] * b[3],
            a[0] * b[4] + a[2] * b[5] + a[4], a[1] * b[4] + a[3] * b[5] + a[5]];
  }
  function angle(v) { var n = parseFloat(v) || 0; return /rad$/.test(v) ? n : /turn$/.test(v) ? n * Math.PI * 2 : n * Math.PI / 180; }
  function transformOf(b) {
    var t = b.s.transform, m = [1, 0, 0, 1, 0, 0];
    String(t).replace(/([\w]+)\(([^)]*)\)/g, function (_, name, args) {
      var a = args.split(','), n = a.map(parseFloat), tx, ty;
      switch (name) {
        case 'translate': case 'translate3d': tx = px(a[0], b.w, b.s.px, 0); ty = px(a[1], b.h, b.s.px, 0); m = mul(m, [1, 0, 0, 1, tx, ty]); break;
        case 'translateX': m = mul(m, [1, 0, 0, 1, px(a[0], b.w, b.s.px, 0), 0]); break;
        case 'translateY': m = mul(m, [1, 0, 0, 1, 0, px(a[0], b.h, b.s.px, 0)]); break;
        case 'scale': case 'scale3d': m = mul(m, [n[0], 0, 0, a.length > 1 ? n[1] : n[0], 0, 0]); break;
        case 'scaleX': m = mul(m, [n[0], 0, 0, 1, 0, 0]); break;
        case 'scaleY': m = mul(m, [1, 0, 0, n[0], 0, 0]); break;
        case 'rotateY': m = mul(m, [Math.cos(angle(a[0])), 0, 0, 1, 0, 0]); break;
        case 'rotateX': m = mul(m, [1, 0, 0, Math.cos(angle(a[0])), 0, 0]); break;
        case 'rotate': case 'rotateZ': var r = angle(a[0]); m = mul(m, [Math.cos(r), Math.sin(r), -Math.sin(r), Math.cos(r), 0, 0]); break;
        case 'skewX': m = mul(m, [1, 0, Math.tan(angle(a[0])), 1, 0, 0]); break;
        case 'matrix': m = mul(m, n); break;
      }
    });
    var o = words(b.s.transformOrigin || '50% 50%').map(function (w) { return w === 'left' || w === 'top' ? '0%' : w === 'right' || w === 'bottom' ? '100%' : w === 'center' ? '50%' : w; });
    if (/^(top|bottom)/.test(b.s.transformOrigin || '')) o.reverse();
    var ox = b.x + px(o[0], b.w, b.s.px, b.w / 2), oy = b.y + px(o[1] || '50%', b.h, b.s.px, b.h / 2);
    return mul(mul([1, 0, 0, 1, ox, oy], m), [1, 0, 0, 1, -ox, -oy]);
  }
  function zOf(b) { var z = parseInt(b.s.zIndex, 10); return isFinite(z) && b.s.position && b.s.position !== 'static' ? z : 0; }
  // Boxes in the order they are drawn, with their matrix. +fn+ may give false: not what is in it.
  function visit(b, m, fn, extra) {
    if (b.s.transform && b.s.transform !== 'none') m = mul(m, transformOf(b));
    var next = fn(b, m, extra);
    if (next === false) return;
    if (next === undefined) next = extra;
    var over = b.out;
    b.items.forEach(function (i) { if (i.text === undefined && i.s.position === 'relative') { if (over === b.out) over = b.out.slice(); over.push(i); } });
    if (over.length > 1) over = over.map(function (o, i) { return [o, i]; }).sort(function (a, c) { return zOf(a[0]) - zOf(c[0]) || a[1] - c[1]; }).map(function (o) { return o[0]; });
    var i = 0;
    for (; i < over.length && zOf(over[i]) < 0; i++) visit(over[i], m, fn, next);
    b.items.forEach(function (k) { if (k.text === undefined && k.s.position !== 'relative') visit(k, m, fn, next); });
    if (fn.after) fn.after(b, m, next);
    for (; i < over.length; i++) visit(over[i], m, fn, next);
  }

  function boxOf(el) { layout(); var n = el.__n; return n && n.serial === serial ? n : null; }
  function bounds(n, x, y, w, h) {
    var m = n.m, xs = [], ys = [];
    [[x, y], [x + w, y], [x, y + h], [x + w, y + h]].forEach(function (p) { xs.push(m[0] * p[0] + m[2] * p[1] + m[4]); ys.push(m[1] * p[0] + m[3] * p[1] + m[5]); });
    var l = Math.min.apply(null, xs), t = Math.min.apply(null, ys), r = Math.max.apply(null, xs), d = Math.max.apply(null, ys);
    return { x: l, y: t, left: l, top: t, right: r, bottom: d, width: r - l, height: d - t };
  }
  L.rect = function (el) {
    var n = boxOf(el);
    return n ? bounds(n, n.x, n.y, n.w, n.h) : { x: 0, y: 0, left: 0, top: 0, right: 0, bottom: 0, width: 0, height: 0 };
  };
  // The size of an element: 'content', 'padding' or 'border' edge. One that is not shown has the size its style gives.
  L.size = function (el, vertical, edge) {
    var n = boxOf(el);
    if (!n) return px(styleOf(el)[vertical ? 'height' : 'width'], null, 16, 0) || 0;
    if (n.inline) return vertical ? n.h : n.w;
    var whole = vertical ? n.h : n.w;
    if (edge === 'border') return whole;
    whole -= vertical ? n.bt + n.bb : n.bl + n.br;
    return edge === 'padding' ? whole : whole - (vertical ? n.pt + n.pb : n.pl + n.pr);
  };
  L.scrollSize = function (el, vertical) {
    var n = boxOf(el), most = L.size(el, vertical, 'padding');
    if (n && !n.inline) n.items.concat(n.out).forEach(function (i) { most = Math.max(most, vertical ? i.y + i.h - n.in.y : i.x + i.w - n.in.x); });
    return Math.round(most);
  };
  L.offset = function (el, vertical) {
    var n = boxOf(el);
    if (!n) return 0;
    for (var p = el.parentNode; p && p.nodeType === 1; p = p.parentNode) {
      var o = p.__n;
      if (o && o.in && (tagOf(p) === 'body' || (o.s.position && o.s.position !== 'static'))) return Math.round(vertical ? n.y - o.in.y : n.x - o.in.x);
    }
    return Math.round(vertical ? n.y : n.x);
  };
  L.styleOf = styleOf;
  L.elementsAt = function (x, y) {
    layout();
    var out = [];
    if (!root) return out;
    visit(root, [1, 0, 0, 1, 0, 0], function (b, m) {
      if (b.s.visibility === 'hidden' || b.s.pointerEvents === 'none') return;
      if (inside(b, m, b.x, b.y, b.w, b.h, x, y)) out.push(b.el);
      b.items.forEach(function (i) {
        if (i.text === undefined || i.el === b.el || !inside(b, m, i.x, i.y, i.w, i.h, x, y)) return;
        var chain = [];
        for (var p = i.el; p && p !== b.el; p = p.parentNode) if (out.indexOf(p) < 0) chain.unshift(p);
        Array.prototype.push.apply(out, chain);
      });
    });
    return out.reverse();
  };
  function inside(b, m, x, y, w, h, px_, py_) {
    var d = m[0] * m[3] - m[1] * m[2];
    if (!d) return false;
    var u = px_ - m[4], v = py_ - m[5], lx = (m[3] * u - m[2] * v) / d, ly = (m[0] * v - m[1] * u) / d;
    return lx >= x && lx < x + w && ly >= y && ly < y + h;
  }
  // What a style reads as when nothing sets it, and in the browser's spelling: colours as rgb(), lengths in px.
  var UNSET = { backgroundColor: 'rgba(0, 0, 0, 0)', backgroundImage: 'none', opacity: '1', position: 'static', transform: 'none', float: 'none', clear: 'none', zIndex: 'auto', overflow: 'visible',
    left: 'auto', top: 'auto', right: 'auto', bottom: 'auto', letterSpacing: 'normal', borderRadius: '0px', boxSizing: 'content-box', verticalAlign: 'baseline', maxWidth: 'none', maxHeight: 'none', filter: 'none' };
  SIDES.forEach(function (d) { UNSET['margin' + d] = UNSET['padding' + d] = UNSET['border' + d + 'Width'] = '0px'; UNSET['border' + d + 'Style'] = 'none'; });
  function spelled(name, v, s) {
    if (/olor$/.test(name)) {
      var c = g.__mv_parseColor(colorOf(v, s));
      return c[3] === 255 ? 'rgb(' + c.slice(0, 3).join(', ') + ')' : 'rgba(' + c.slice(0, 3).join(', ') + ', ' + Math.round(c[3] / 2.55) / 100 + ')';
    }
    return UNSET[name] !== undefined && name !== 'opacity' && name !== 'zIndex' && /^[-+]?[\d.]+(em|rem|pt|vw|vh)?$/.test(v) ? px(v, null, s.px, 0) + 'px' : String(v);
  }
  g.getComputedStyle = function (el) {
    var s = {}, from = el && el.nodeType === 1 ? styleOf(el) : null, k;
    if (from) {
      for (k in UNSET) s[k] = UNSET[k];
      for (k in from) if (from[k] !== undefined && k !== 'width' && k !== 'height') s[k] = typeof from[k] === 'string' ? spelled(k, from[k], from) : from[k];
      ['width', 'height'].forEach(function (side) {
        Object.defineProperty(s, side, { enumerable: true, get: function () { return boxOf(el) ? L.size(el, side === 'height', 'content') + 'px' : from[side] || 'auto'; } });
      });
    }
    s.getPropertyValue = function (name) { name = camel(name); return s[name] === undefined ? '' : String(s[name]); };
    return s;
  };

  // ---- drawing ------------------------------------------------------------
  var images = {};
  L.image = imageOf;
  function imageOf(url) {
    if (!images[url]) {
      var h = 0;
      try { h = g.__mv_imageLoad ? g.__mv_imageLoad(url) : 0; } catch (e) {}
      images[url] = { __h: h, width: h ? g.__mv_canvasWidth(h) : 0, height: h ? g.__mv_canvasHeight(h) : 0 };
    }
    return images[url];
  }
  function clear(color) { return !color || color === 'transparent' || color === 'none' || color === 'initial' || /^rgba\([^)]*,\s*0(\.0*)?\s*\)$/.test(color); }
  function straight(m) { return Math.abs(m[1]) < 1e-9 && Math.abs(m[2]) < 1e-9; }
  // A rectangle cut to the part of +clip+ (in screen pixels) it shares, or null.
  function cut(m, x, y, w, h, clip) {
    if (!clip || !straight(m) || !m[0] || !m[3]) return [x, y, w, h];
    var x0 = Math.max(x, Math.min((clip[0] - m[4]) / m[0], (clip[2] - m[4]) / m[0])), x1 = Math.min(x + w, Math.max((clip[0] - m[4]) / m[0], (clip[2] - m[4]) / m[0]));
    var y0 = Math.max(y, Math.min((clip[1] - m[5]) / m[3], (clip[3] - m[5]) / m[3])), y1 = Math.min(y + h, Math.max((clip[1] - m[5]) / m[3], (clip[3] - m[5]) / m[3]));
    return x1 > x0 && y1 > y0 ? [x0, y0, x1 - x0, y1 - y0] : null;
  }
  function paintRect(ctx, m, x, y, w, h, clip) { var r = cut(m, x, y, w, h, clip); if (r) ctx.fillRect(r[0], r[1], r[2], r[3]); }
  // The canvas has no paths, so a round corner is drawn a row at a time.
  function paintRound(ctx, m, x, y, w, h, r, clip) {
    r = Math.min(r, w / 2, h / 2);
    if (r < 1) { paintRect(ctx, m, x, y, w, h, clip); return; }
    var rows = Math.round(r);
    for (var i = 0; i < rows; i++) {
      var d = r - i - 0.5, in_ = r - Math.sqrt(Math.max(0, r * r - d * d));
      paintRect(ctx, m, x + in_, y + i, w - in_ * 2, 1, clip);
      paintRect(ctx, m, x + in_, y + h - i - 1, w - in_ * 2, 1, clip);
    }
    paintRect(ctx, m, x, y + rows, w, h - rows * 2, clip);
  }
  function paintImage(ctx, m, image, iw, ih, x, y, w, h, clip) {
    if (!image.__h || iw <= 0 || ih <= 0 || w <= 0 || h <= 0) return;
    var r = cut(m, x, y, w, h, clip);
    if (r) ctx.drawImage(image, (r[0] - x) * iw / w, (r[1] - y) * ih / h, r[2] * iw / w, r[3] * ih / h, r[0], r[1], r[2], r[3]);
  }
  function spot(v, room, em) {
    return v === 'left' || v === 'top' ? 0 : v === 'right' || v === 'bottom' ? room : v === 'center' ? room / 2 : px(v, room, em, 0);
  }
  function radius(b) { var s = b.s, side = Math.min(b.w, b.h); return Math.min(side / 2, px(words(s.borderRadius || '0')[0], side, s.px, 0) || px(s.borderTopLeftRadius, side, s.px, 0) || 0); }
  function paintBackground(ctx, b, m, clip) {
    var s = b.s, x = b.x, y = b.y, w = b.w, h = b.h, r = radius(b);
    if (!clear(s.backgroundColor)) { ctx.fillStyle = s.backgroundColor === 'currentColor' ? s.color : s.backgroundColor; paintRound(ctx, m, x, y, w, h, r, clip); }
    var image = s.backgroundImage;
    if (image && image !== 'none') {
      var url = /url\(\s*(["']?)(.*?)\1\s*\)/.exec(image);
      if (url) paintTiles(ctx, b, m, imageOf(url[2]), clip);
      else if (/gradient\(/.test(image)) paintGradient(ctx, b, m, image, clip);
    }
    if (b.bt && !clear(s.borderTopColor)) { ctx.fillStyle = colorOf(s.borderTopColor, s); paintRect(ctx, m, x + r, y, w - r * 2, b.bt, clip); }
    if (b.bb && !clear(s.borderBottomColor)) { ctx.fillStyle = colorOf(s.borderBottomColor, s); paintRect(ctx, m, x + r, y + h - b.bb, w - r * 2, b.bb, clip); }
    if (b.bl && !clear(s.borderLeftColor)) { ctx.fillStyle = colorOf(s.borderLeftColor, s); paintRect(ctx, m, x, y + r, b.bl, h - r * 2, clip); }
    if (b.br && !clear(s.borderRightColor)) { ctx.fillStyle = colorOf(s.borderRightColor, s); paintRect(ctx, m, x + w - b.br, y + r, b.br, h - r * 2, clip); }
  }
  function colorOf(c, s) { return !c || c === 'currentColor' || c === 'currentcolor' ? s.color : c; }
  function paintTiles(ctx, b, m, image, clip) {
    var s = b.s, a = b.in, iw = image.width, ih = image.height;
    if (!iw || !ih) return;
    var size = s.backgroundSize || 'auto', w = iw, h = ih, part = words(size);
    if (size === 'cover' || size === 'contain') { var k = Math[size === 'cover' ? 'max' : 'min'](a.w / iw, a.h / ih); w = iw * k; h = ih * k; }
    else {
      var sw = px(part[0], a.w, s.px, null), sh = px(part[1], a.h, s.px, null);
      if (sw !== null) { w = sw; h = sh !== null ? sh : ih * sw / iw; } else if (sh !== null) { h = sh; w = iw * sh / ih; }
    }
    if (w < 1 || h < 1) return;
    var at = words(s.backgroundPosition || '0% 0%');
    if (at[0] === 'top' || at[0] === 'bottom') at = [at[1] || 'center', at[0]];
    var x = a.x + spot(s.backgroundPositionX || at[0], a.w - w, s.px), y = a.y + spot(s.backgroundPositionY || at[1] || 'center', a.h - h, s.px);
    var repeat = s.backgroundRepeat || 'repeat', across = repeat === 'repeat' || repeat === 'repeat-x', down = repeat === 'repeat' || repeat === 'repeat-y';
    var area = clipTo(m, a.x, a.y, a.w, a.h, clip);
    if (!area) return;
    var x0 = across ? x - Math.ceil((x - a.x) / w) * w : x, y0 = down ? y - Math.ceil((y - a.y) / h) * h : y;
    for (var ty = y0; ty < a.y + a.h; ty += h) {
      for (var tx = x0; tx < a.x + a.w; tx += w) { paintImage(ctx, m, image, iw, ih, tx, ty, w, h, area); if (!across) break; }
      if (!down) break;
    }
  }
  // The older spellings: -webkit-gradient(linear, left top, left bottom, from(a), to(b)) and -webkit-linear-gradient(top, a, b).
  function gradient(text) {
    var old = /^-webkit-gradient\((.*)\)\s*$/.exec(text);
    if (old) {
      var p = splitOut(old[1], ',').map(function (x) { return x.trim(); });
      if (p[0] !== 'linear') p.splice(1, 4, '', ''); // the circles
      var a = words(p[1]), z = words(p[2]), to = '';
      function n(v) { return v === 'left' || v === 'top' ? 0 : v === 'right' || v === 'bottom' ? 100 : v === 'center' ? 50 : parseFloat(v) || 0; }
      if (n(z[1]) !== n(a[1])) to += n(z[1]) > n(a[1]) ? ' bottom' : ' top';
      if (n(z[0]) !== n(a[0])) to += n(z[0]) > n(a[0]) ? ' right' : ' left';
      var stops = p.slice(3).map(function (x) {
        var c = /^(from|to|color-stop)\((.*)\)$/.exec(x), at = c ? splitOut(c[2], ',').map(function (y) { return y.trim(); }) : null;
        if (!at) return null;
        return at.length > 1 && c[1] === 'color-stop' ? [/%$/.test(at[0]) ? parseFloat(at[0]) : parseFloat(at[0]) * 100, at.slice(1).join(',')] : [c[1] === 'to' ? 100 : 0, at.join(',')];
      }).filter(Boolean).sort(function (x, y) { return x[0] - y[0]; });
      return (p[0] === 'linear' ? 'linear-gradient(to' + (to || ' bottom') : 'radial-gradient(circle') + stops.map(function (x) { return ', ' + x[1] + ' ' + x[0] + '%'; }).join('') + ')';
    }
    old = /^-webkit-((?:repeating-)?linear-gradient\()\s*((?:(?:left|right|top|bottom)\s*)+)(,.*)$/.exec(text);
    if (!old) return text.replace(/^-webkit-/, '');
    var back = { left: 'right', right: 'left', top: 'bottom', bottom: 'top' };
    return old[1] + 'to ' + words(old[2]).map(function (x) { return back[x]; }).join(' ') + old[3];
  }
  function paintGradient(ctx, b, m, text, clip) {
    text = gradient(text);
    var found = /(linear|radial)-gradient\((.*)\)\s*$/.exec(text);
    if (!found) return;
    var parts = splitOut(found[2], ',').map(function (p) { return p.trim(); }), turn = Math.PI;
    if (/^to |deg$|turn$|rad$/.test(parts[0])) {
      var to = parts.shift();
      turn = /^to /.test(to) ? { 'to top': 0, 'to right': Math.PI / 2, 'to bottom': Math.PI, 'to left': -Math.PI / 2, 'to top right': Math.PI / 4, 'to right top': Math.PI / 4,
        'to bottom right': Math.PI * 3 / 4, 'to right bottom': Math.PI * 3 / 4, 'to bottom left': -Math.PI * 3 / 4, 'to left bottom': -Math.PI * 3 / 4,
        'to top left': -Math.PI / 4, 'to left top': -Math.PI / 4 }[to] : angle(to);
      if (turn === undefined) turn = Math.PI;
    } else if (/^(circle|ellipse|top|left|right|bottom|center|closest|farthest)\b/.test(parts[0])) parts.shift();
    if (found[1] === 'radial' || parts.length < 2) { var c = words(parts[0] || '')[0]; if (!clear(c)) { ctx.fillStyle = c; paintRound(ctx, m, b.x, b.y, b.w, b.h, radius(b), clip); } return; }
    var dx = Math.sin(turn), dy = -Math.cos(turn), len = Math.abs(b.w * dx) + Math.abs(b.h * dy), cx = b.x + b.w / 2, cy = b.y + b.h / 2;
    var grad = ctx.createLinearGradient(cx - dx * len / 2, cy - dy * len / 2, cx + dx * len / 2, cy + dy * len / 2);
    parts.forEach(function (p, i) {
      var w = words(p), at = w.length > 1 ? px(w[w.length - 1], len, 16, null) : null;
      grad.addColorStop(at !== null ? Math.max(0, Math.min(1, at / len)) : i / (parts.length - 1), w[0]);
    });
    ctx.fillStyle = grad;
    paintRound(ctx, m, b.x, b.y, b.w, b.h, radius(b), clip);
  }
  function clipTo(m, x, y, w, h, clip) {
    if (!straight(m)) return clip;
    var x0 = m[0] * x + m[4], x1 = m[0] * (x + w) + m[4], y0 = m[3] * y + m[5], y1 = m[3] * (y + h) + m[5];
    var r = [Math.min(x0, x1), Math.min(y0, y1), Math.max(x0, x1), Math.max(y0, y1)];
    if (clip) r = [Math.max(r[0], clip[0]), Math.max(r[1], clip[1]), Math.min(r[2], clip[2]), Math.min(r[3], clip[3])];
    return r[2] > r[0] && r[3] > r[1] ? r : null;
  }
  function shadows(text) {
    if (!text || text === 'none') return [];
    return splitOut(text, ',').map(function (one) {
      var n = [], color = 'black';
      words(one).forEach(function (w) { if (LENGTH.test(w)) n.push(px(w, 0, 16, 0)); else color = w; });
      return { x: n[0] || 0, y: n[1] || 0, color: color };
    });
  }
  function paintText(ctx, i) {
    var s = i.s;
    var letters = s.letterSpacing && s.letterSpacing !== 'normal' ? px(s.letterSpacing, 0, s.px, 0) : 0;
    ctx.font = fontOf(s); ctx.textBaseline = 'alphabetic'; ctx.textAlign = 'left';
    // The host has no bold faces: a letter drawn twice, a little apart, is one.
    var heavy = /bold /.test(ctx.font) ? Math.max(1, s.px / 24) : 0, base = above(s);
    function write(draw, dx, dy) { dy += base; strike(draw, dx, dy); if (heavy) strike(draw, dx + heavy, dy); }
    function strike(draw, dx, dy) {
      if (!letters) { ctx[draw](i.text, i.x + dx, i.y + dy); return; }
      for (var c = 0, at = i.x; c < i.text.length; c++) { ctx[draw](i.text.charAt(c), at + dx, i.y + dy); at += measure(ctx.font, i.text.charAt(c)) + letters; }
    }
    shadows(s.textShadow).reverse().forEach(function (d) { ctx.fillStyle = d.color; write('fillText', d.x, d.y); });
    var stroke = px(s.textStrokeWidth, 0, s.px, 0);
    ctx.fillStyle = s.color;
    if (stroke && !/^stroke/.test(s.paintOrder || '')) write('fillText', 0, 0);
    if (stroke) { ctx.strokeStyle = colorOf(s.textStrokeColor, s); ctx.lineWidth = stroke; write('strokeText', 0, 0); }
    if (!stroke || /^stroke/.test(s.paintOrder || '')) write('fillText', 0, 0);
  }
  var painted = 0, screen = null;
  // What is drawn, in order: { key, at: [left, top, right, bottom] on the screen, cuts, m, alpha, clip, draw }. +cuts+: it
  // can be drawn in part; text and turned boxes cannot.
  function display() {
    var ops = [];
    function op(m, alpha, clip, x, y, w, h, cuts, key, draw) {
      var r = bounds({ m: m }, x, y, w, h), at = [Math.floor(r.left), Math.floor(r.top), Math.ceil(r.right), Math.ceil(r.bottom)];
      if (clip) at = [Math.max(at[0], Math.floor(clip[0])), Math.max(at[1], Math.floor(clip[1])), Math.min(at[2], Math.ceil(clip[2])), Math.min(at[3], Math.ceil(clip[3]))];
      if (at[0] >= at[2] || at[1] >= at[3] || at[0] >= screen.width || at[1] >= screen.height || at[2] <= 0 || at[3] <= 0) return;
      if (clip && clip[0] >= clip[2]) return;
      ops.push({ key: key + '|' + alpha + '|' + m.join() + '|' + x + ',' + y + ',' + w + ',' + h + '|' + (clip || ''), at: at, cuts: cuts && straight(m), m: m, alpha: alpha, clip: clip, draw: draw });
    }
    function enter(b, m, up) {
      var s = b.s, tag = tagOf(b.el), alpha = s.opacity === undefined || s.opacity === '' ? 1 : Math.max(0, Math.min(1, parseFloat(s.opacity)));
      if (!isFinite(alpha)) alpha = 1;
      alpha *= up.alpha;
      if (alpha <= 0) return false;
      // A positioned box is cut by the box it measures from, not by what lies between.
      var clip = b.base ? b.base.cut : up.clip;
      if (s.visibility !== 'hidden') {
        if (!clear(s.backgroundColor) || (s.backgroundImage && s.backgroundImage !== 'none') || b.bt || b.br || b.bb || b.bl)
          op(m, alpha, clip, b.x, b.y, b.w, b.h, true, [s.color, s.backgroundColor, s.backgroundImage, s.backgroundSize, s.backgroundPosition, s.backgroundPositionX, s.backgroundPositionY,
            s.backgroundRepeat, s.borderRadius, s.borderTopLeftRadius, b.bt, b.br, b.bb, b.bl, s.borderTopColor, s.borderRightColor, s.borderBottomColor, s.borderLeftColor].join('|'),
            function (ctx, cut_) { paintBackground(ctx, b, m, cut_); });
        if (tag === 'input' && /^(checkbox|radio|range)$/.test(b.el.type) && s.appearance !== 'none')
          op(m, alpha, clip, b.x, b.y, b.w, b.h, true, [b.el.type, b.el.checked, b.el.value, b.el.min, b.el.max].join('|'), function (ctx, cut_) { paintControl(ctx, b, m, cut_); });
        if (b.el.__h && (tag === 'img' || tag === 'canvas')) {
          var x = b.x + b.bl + b.pl, y = b.y + b.bt + b.pt, w = b.w - b.bl - b.br - b.pl - b.pr, h = b.h - b.bt - b.bb - b.pt - b.pb;
          // What a script draws on a canvas is not reported, so one that shows is drawn every time.
          if (tag === 'canvas') live = true;
          op(m, alpha, clip, x, y, w, h, true, b.el.__h + '|' + (tag === 'canvas' ? ++drawn : '') + '|' + s.objectFit, function (ctx, cut_) { paintPicture(ctx, b, m, x, y, w, h, cut_); });
        }
      }
      b.cut = clip;
      // On the page itself, overflow is the window's.
      if (tag !== 'body' && tag !== 'html' && (/^(hidden|clip|auto|scroll)$/.test(s.overflow || '') || /^(hidden|auto|scroll)$/.test(s.overflowY || ''))) {
        clip = clipTo(m, b.in.x, b.in.y, b.in.w, b.in.h, clip);
        if (!clip) clip = [0, 0, 0, 0];
        b.cut = clip;
      }
      return { alpha: alpha, clip: clip };
    }
    enter.after = function (b, m, now_) {
      b.items.forEach(function (i) {
        if (i.text === undefined || i.s.visibility === 'hidden' || !i.text.trim()) return;
        var fade = now_.alpha, clip = now_.clip, s = i.s;
        for (var p = i.el; p && p.__n && p.__n.inline; p = p.parentNode) {
          var o = p.__n.s.opacity;
          if (o !== undefined && o !== '') fade *= Math.max(0, Math.min(1, parseFloat(o)));
        }
        if (fade <= 0) return;
        if (clip && straight(m)) {
          var x = m[0] * (i.x + i.w / 2) + m[4], y = m[3] * (i.y + i.h / 2) + m[5];
          if (x < clip[0] || x > clip[2] || y < clip[1] || y > clip[3]) return;
        }
        // Room for what sticks out of a letter's box: slant, shadow, outline.
        var out = s.px * 0.35 + px(s.textStrokeWidth, 0, s.px, 0);
        shadows(s.textShadow).forEach(function (d) { out = Math.max(out, s.px * 0.35 + Math.abs(d.x), s.px * 0.35 + Math.abs(d.y)); });
        op(m, fade, null, i.x - out, i.y - out, i.w + out * 2, i.h + out * 2, false,
           [i.text, fontOf(s), s.color, s.textShadow, s.textStrokeWidth, s.textStrokeColor, s.paintOrder, s.letterSpacing].join('|'), function (ctx) { paintText(ctx, i); });
      });
    };
    visit(root, [1, 0, 0, 1, 0, 0], enter, { alpha: 1, clip: null });
    return ops;
  }
  function paintControl(ctx, b, m, clip) {
    var el = b.el, x = b.x, y = b.y, w = b.w, h = b.h, on = '#0075ff', off = '#767676';
    if (el.type === 'range') {
      var a = el._attrs, low = parseFloat(a.min) || 0, high = a.max === undefined ? 100 : parseFloat(a.max), v = el.value === '' ? (low + high) / 2 : parseFloat(el.value);
      var at = high > low ? Math.max(0, Math.min(1, (v - low) / (high - low))) * (w - 16) : 0;
      ctx.fillStyle = '#efefef'; paintRound(ctx, m, x, y + h / 2 - 4, w, 8, 4, clip);
      ctx.fillStyle = on; paintRound(ctx, m, x, y + h / 2 - 4, at + 8, 8, 4, clip); paintRound(ctx, m, x + at, y + h / 2 - 8, 16, 16, 8, clip);
      return;
    }
    var round = el.type === 'radio' ? Math.min(w, h) / 2 : 2;
    ctx.fillStyle = el.checked ? on : off; paintRound(ctx, m, x, y, w, h, round, clip);
    ctx.fillStyle = 'white';
    if (!el.checked || el.type === 'radio') paintRound(ctx, m, x + 1, y + 1, w - 2, h - 2, round - 1, clip);
    if (el.checked && el.type === 'radio') { ctx.fillStyle = on; paintRound(ctx, m, x + w / 4, y + h / 4, w / 2, h / 2, w / 4, clip); }
    else if (el.checked) for (var i = 0; i < 7; i++) paintRect(ctx, m, x + w * (i + 3) / 13, y + h * (i < 3 ? i + 6 : 11 - i) / 13, w * 1.5 / 13, h * 2 / 13, clip);
  }
  function paintPicture(ctx, b, m, x, y, w, h, clip) {
    var size = natural(b.el), fit = b.s.objectFit;
    if ((fit === 'contain' || fit === 'cover') && size[0] && size[1]) {
      var k = Math[fit === 'cover' ? 'max' : 'min'](w / size[0], h / size[1]), area = clipTo(m, x, y, w, h, clip);
      if (area) paintImage(ctx, m, b.el, size[0], size[1], x + (w - size[0] * k) / 2, y + (h - size[1] * k) / 2, size[0] * k, size[1] * k, area);
    } else paintImage(ctx, m, b.el, size[0], size[1], x, y, w, h, clip);
  }
  var shown = null, live = false, drawn = 0;
  // The part of the screen where +ops+ differ from what is shown, or null.
  function damage(ops) {
    if (!shown) return [0, 0, screen.width, screen.height];
    var a = 0, b = shown.length, c = ops.length, r = null;
    while (a < b && a < c && shown[a].key === ops[a].key) a++;
    while (b > a && c > a && shown[b - 1].key === ops[c - 1].key) { b--; c--; }
    function add(o) { r = r ? [Math.min(r[0], o.at[0]), Math.min(r[1], o.at[1]), Math.max(r[2], o.at[2]), Math.max(r[3], o.at[3])] : o.at.slice(); }
    // What stands in both stretches, in the same order, did not change either.
    var had = {}, i;
    for (i = a; i < b; i++) had[shown[i].key] = i;
    var last = -1, kept = {};
    for (i = a; i < c; i++) {
      var k = ops[i].key, was = has(had, k) ? had[k] : -1;
      if (was > last && !kept[was]) { last = was; kept[was] = true; } else add(ops[i]);
    }
    for (i = a; i < b; i++) if (!kept[i]) add(shown[i]);
    if (!r) return null;
    for (var grown = true; grown;) {
      grown = false;
      ops.forEach(function (o) {
        if (!o.cuts && meets(o.at, r) && (o.at[0] < r[0] || o.at[1] < r[1] || o.at[2] > r[2] || o.at[3] > r[3])) { add(o); grown = true; }
      });
    }
    r = [Math.max(0, r[0]), Math.max(0, r[1]), Math.min(screen.width, r[2]), Math.min(screen.height, r[3])];
    return r[0] < r[2] && r[1] < r[3] ? r : null;
  }
  function meets(a, b) { return a[0] < b[2] && a[2] > b[0] && a[1] < b[3] && a[3] > b[1]; }
  L.screen = function () { return screen; };
  g.__tyranoScreenCreate = function (w, h) {
    screen = doc.createElement('canvas');
    screen.width = w; screen.height = h;
    if (screen.__h && g.__mv_canvasResize) g.__mv_canvasResize(screen.__h, w, h);
    painted = 0; shown = null;
    return screen.__h || 0;
  };
  // animationstart and animationend, for the elements whose classes or style were touched. Those with no animation keyframes
  // here get none, as in a browser.
  var running = [];
  function animationEvents() {
    if (watched.length) {
      var list = watched;
      watched = [];
      list.forEach(function (el) {
        if (!el.isConnected || running.some(function (r) { return r.el === el; })) return;
        var s = styleOf(el), name = String(s.animationName || 'none').split(',')[0].trim();
        if (name === 'none' || !keyframes[name] || !el.__an) return;
        running.push({ el: el, key: el.__an.key, name: name, count: s.animationIterationCount || '1',
                       end: el.__an.start + ms(s.animationDelay || '0s') + ms(s.animationDuration || '0s') * (s.animationIterationCount === 'infinite' ? Infinity : parseFloat(s.animationIterationCount || '1')) });
        el.dispatchEvent(new g.AnimationEvent('animationstart', { bubbles: true, animationName: name }));
      });
    }
    if (!running.length) return;
    var t = now(), done = [];
    running = running.filter(function (r) {
      if (!r.el.isConnected || !r.el.__an || r.el.__an.key !== r.key) { if (r.el.isConnected) L.watch(r.el); return false; }
      if (t < r.end) return true;
      done.push(r);
      return false;
    });
    done.forEach(function (r) { r.el.dispatchEvent(new g.AnimationEvent('animationend', { bubbles: true, animationName: r.name })); });
  }
  // Draws the page when it changed or a CSS animation runs; false when what is on the screen still holds.
  g.__tyranoPaintFrame = function () {
    animationEvents();
    if (!screen || (painted === version && !animating && !live)) return false;
    if (animating) version++;
    layout();
    painted = version;
    var ctx = screen.getContext('2d');
    if (!ctx || !root) return false;
    live = false;
    var ops = display(), r = damage(ops);
    shown = ops;
    if (!r) return false;
    ctx.save();
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.globalAlpha = 1;
    ctx.fillStyle = 'black';
    ctx.fillRect(r[0], r[1], r[2] - r[0], r[3] - r[1]);
    ops.forEach(function (o) {
      if (!meets(o.at, r)) return;
      var clip = o.clip ? [Math.max(r[0], o.clip[0]), Math.max(r[1], o.clip[1]), Math.min(r[2], o.clip[2]), Math.min(r[3], o.clip[3])] : r;
      if (clip[0] >= clip[2] || clip[1] >= clip[3]) return;
      ctx.setTransform(o.m[0], o.m[1], o.m[2], o.m[3], o.m[4], o.m[5]);
      ctx.globalAlpha = o.alpha;
      o.draw(ctx, clip);
    });
    ctx.restore();
    return true;
  };
})(typeof globalThis !== 'undefined' ? globalThis : this);
  JS
end
