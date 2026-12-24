# The page around the game as plugins see it (mvpage.cxx): scripts put into it run, events reach their listeners, and
# require() gives the NW.js modules, over the game's files only.

# A game directory with FILES ({ name => text }) in it, as the host's base dir while the block runs.
def with_page_game(files)
  dir = "mvjs_page_fixture"
  Dir.mkdir(dir) unless Dir.exist?(dir)
  Dir.mkdir("#{dir}/js") unless Dir.exist?("#{dir}/js")
  Dir.mkdir("#{dir}/js/plugins") unless Dir.exist?("#{dir}/js/plugins")
  files.each { |name, text| File.open("#{dir}/#{name}", "w") { |f| f.write(text) } }
  MV::JS.base_dir = dir
  MV::JS.eval("__mv_nodeGlobals()") # as right before a game's plugins
  yield dir
ensure
  MV::JS.base_dir = ""
  files.each_key { |name| File.delete("#{dir}/#{name}") if File.exist?("#{dir}/#{name}") }
  Dir.rmdir("#{dir}/js/plugins")
  Dir.rmdir("#{dir}/js")
  Dir.rmdir(dir)
end

PAGE_ADD_SCRIPT = "globalThis.addScript = function (src) { var s = document.createElement('script'); s.src = src; " \
                  "s.onload = function () { log.push('loaded ' + src); }; " \
                  "s.onerror = function (e) { log.push('missing ' + e.target.src); }; " \
                  "document.body.appendChild(s); }; globalThis.log = []; undefined"

assert "a script put into the page runs once, in order, and knows itself" do
  files = {
    "js/plugins/One.js" => "log.push('one ' + document.currentScript.src); addScript('js/plugins/Three.js');",
    "js/plugins/Two.js" => "log.push('two'); throw new Error('two is broken');",
    "js/plugins/Three.js" => "\xEF\xBB\xBFlog.push('three');"
  }
  with_page_game(files) do
    MV::JS.eval(PAGE_ADD_SCRIPT)
    assert_false MV::JS.eval("__mv_scriptsPending()")
    MV::JS.eval("addScript('js/plugins/One.js'); addScript('js/plugins/Two.js'); addScript('js/plugins/None.js')")
    assert_equal "", MV::JS.eval("log.join()"), "not before the script that adds them is done"
    assert_true MV::JS.eval("__mv_scriptsPending()")
    MV::JS.eval("__mv_runScripts()")
    assert_equal "one js/plugins/One.js,loaded js/plugins/One.js,two,loaded js/plugins/Two.js," \
                 "missing js/plugins/None.js,three,loaded js/plugins/Three.js", MV::JS.eval("log.join()")
    assert_true MV::JS.eval("document.currentScript === null")
    MV::JS.eval("addScript('js/plugins/Three.js')")
    MV::JS.pump(0)
    assert_equal "loaded js/plugins/Three.js", MV::JS.eval("log[log.length - 1]"), "a later one, with the next frame"
  end
end

assert "a file is found in another case, and percent-encoded, as PluginManager names it" do
  with_page_game("js/plugins/Big Name.js" => "log.push('big');") do
    MV::JS.eval(PAGE_ADD_SCRIPT)
    MV::JS.eval("addScript('js/Plugins/big%20name.js'); __mv_runScripts()")
    assert_equal "big,loaded js/Plugins/big%20name.js", MV::JS.eval("log.join()")
  end
end

assert "events reach listeners up to the window, and a listener that throws stops nobody" do
  MV::JS.eval(<<-JS)
    globalThis.log = [];
    var div = document.createElement('div');
    div.id = 'inner';
    document.body.appendChild(div);
    var gone = function () { log.push('gone'); };
    div.addEventListener('probe', gone);
    div.removeEventListener('probe', gone);
    div.addEventListener('probe', function (e) { log.push('div ' + (e.target === div)); });
    div.addEventListener('probe', function () { throw new Error('a broken listener'); });
    document.addEventListener('probe', function (e) { log.push('document ' + e.detail); }, { once: true });
    window.addEventListener('probe', { handleEvent: function (e) { log.push('window'); e.preventDefault(); } });
    log.push(div.dispatchEvent(new CustomEvent('probe', { bubbles: true, detail: 7 })));
    log.push(div.dispatchEvent(new CustomEvent('probe', { bubbles: false })));
    undefined
  JS
  assert_equal "div true,document 7,window,false,div true,true", MV::JS.eval("log.join()")
  assert_equal "true,true,null", MV::JS.eval(
    "[document.getElementById('inner') === div, document.querySelector('div#inner') === div, " \
    "(div.remove(), document.getElementById('inner'))].map(String).join()"
  )
end

assert "keys arrive as events, and the engine's own buttons only when no key is held" do
  MV::JS.eval(<<-JS)
    globalThis.log = [];
    globalThis.Input = { _currentState: { up: true } };
    globalThis.realKeys = __mv_keys;
    globalThis.keys = [];
    __mv_keys = function () { return keys; };
    ['keydown', 'keyup'].forEach(function (t) {
      document.addEventListener(t, function (e) {
        log.push(e.type + ' ' + e.keyCode + ' ' + e.key + ' ' + e.code);
        if (e.keyCode === 87) Input._currentState.up = e.type === 'keydown';
      });
    });
    globalThis.held = function (pad) {
      __mv_input(pad, 0, 0, false, 0);
      return Object.keys(Input._currentState).filter(function (k) { return Input._currentState[k]; }).join();
    };
    undefined
  JS
  begin
    assert_equal "ok", MV::JS.eval("held(['ok'])"), "a pad"
    assert_equal "", MV::JS.eval("held([])")
    assert_equal "", MV::JS.eval("log.join()")
    # W, which the engine itself takes for page down
    assert_equal "up", MV::JS.eval("keys = [87, 3]; held(['pagedown'])")
    assert_equal "up", MV::JS.eval("keys = [87, 1]; held(['pagedown'])")
    assert_equal "", MV::JS.eval("keys = []; held(['pagedown'])"), "its echo, a frame late"
    assert_equal "", MV::JS.eval("held([])")
    assert_equal "pagedown", MV::JS.eval("held(['pagedown'])")
    assert_equal "keydown 87 w KeyW,keyup 87 w KeyW", MV::JS.eval("log.join()")
    MV::JS.eval("log.length = 0; keys = [16, 1, 49, 2]; held([]); keys = [16, 1]; held([]); undefined")
    assert_equal "keydown 16 Shift ShiftLeft,keydown 49 ! Digit1,keyup 49 ! Digit1", MV::JS.eval("log.join()")
  ensure
    MV::JS.eval("keys = []; held([]); __mv_keys = realKeys; delete globalThis.Input; undefined")
  end
end

assert "the pointer arrives as mouse events once the game listens" do
  MV::JS.eval(<<-JS)
    globalThis.log = [];
    globalThis.realKeys = __mv_keys;
    __mv_keys = function () { return [2, 1]; };
    globalThis.before = __mv_input([], 5, 6, false, 0);
    ['mousemove', 'mousedown', 'mouseup', 'click', 'contextmenu', 'wheel'].forEach(function (t) {
      document.addEventListener(t, function (e) { log.push(t + ' ' + e.pageX + ' ' + e.button + ' ' + (e.deltaY || 0)); });
    });
    __mv_input([], 10, 20, true, 0);
    __mv_keys = realKeys;
    globalThis.after = __mv_input([], 10, 20, false, -1);
    undefined
  JS
  assert_equal "false,true", MV::JS.eval("[before, after].join()")
  assert_equal "mousemove 10 0 0,mousedown 10 0 0,mousedown 10 2 0,mouseup 10 0 0,click 10 0 0,mouseup 10 2 0," \
               "contextmenu 10 2 0,wheel 10 0 100", MV::JS.eval("log.join()")
end

assert "require('fs') reads, writes and lists the game's files" do
  with_page_game("js/plugins/a.json" => "{\"name\":\"\u540d\"}") do
    result = MV::JS.eval(<<-JS)
      (function () {
        var fs = require('fs'), path = require('path');
        var dir = path.join('/game', 'js', '../js/plugins/');
        var out = [dir, fs.existsSync(dir), fs.statSync(dir).isDirectory(), fs.readdirSync(dir).join('+')];
        out.push(fs.readFileSync(dir + 'a.json', 'utf8').length, fs.readFileSync(dir + 'a.json').length);
        out.push(JSON.parse(fs.readFileSync('js/plugins/a.json')).name === '\u540d');
        fs.mkdirSync('/game/save/deep', { recursive: true });
        fs.writeFileSync('/game/save/deep/100%.txt', 'one');
        fs.appendFileSync('/game/save/deep/100%.txt', Buffer.from('dHdv', 'base64'));
        fs.renameSync('save/deep/100%.txt', 'save/two.txt');
        out.push(fs.readFileSync('save/two.txt', { encoding: 'utf8' }), fs.statSync('save/two.txt').size);
        fs.unlinkSync('save/two.txt');
        fs.rmdirSync('save/deep');
        fs.rmdirSync('save');
        out.push(fs.existsSync('save'));
        return out.join();
      })()
    JS
    assert_equal "/game/js/plugins/,true,true,a.json,12,14,true,onetwo,6,false", result
  end
end

assert "require('fs') does not leave the game" do
  with_page_game({}) do
    codes = MV::JS.eval(<<-JS)
      ['/etc/passwd', '../mvjs_page_fixture2', '/game/../etc', 'missing.txt'].map(function (p) {
        try { require('fs').readFileSync(p); return 'read'; } catch (e) { return e.code; }
      }).join()
    JS
    assert_equal "EACCES,EACCES,EACCES,ENOENT", codes
    assert_equal "false", MV::JS.eval("String(require('fs').existsSync('/etc/passwd'))")
    assert_equal "ENOENT", MV::JS.eval("try { require('child_process').execSync('ls'); } catch (e) { e.code }")
  end
end

assert "require() loads the game's own modules" do
  files = { "js/plugins/lib.js" => "exports.n = require('./data').n + 1; exports.at = __dirname;",
            "js/plugins/data.json" => '{"n":41}' }
  with_page_game(files) do
    assert_equal "42 /game/js/plugins", MV::JS.eval("var lib = require('./js/plugins/lib.js'); lib.n + ' ' + lib.at")
    assert_equal "MODULE_NOT_FOUND", MV::JS.eval("try { require('greenworks'); } catch (e) { e.code }")
  end
end

assert "path does as Node's does" do
  assert_equal "/a/c|../x|b.js|.js|b|/game/save|../c/d|.", MV::JS.eval(<<-JS)
    (function (p) {
      return [p.join('/a/', 'b', '..', 'c'), p.normalize('../x'), p.basename('/a/b.js'), p.extname('a.b/c.js'),
              p.basename('b.js', '.js'), p.resolve('save/'), p.relative('/a/b', '/a/c/d'), p.dirname('x')].join('|');
    })(require('path'))
  JS
end

assert "text and bytes turn into each other" do
  assert_equal "\u3042\u{1F600} 44GC 4 \u3042", MV::JS.eval(<<-JS)
    [new TextDecoder().decode(new TextEncoder().encode('\u3042\u{1F600}')), Buffer_('\u3042').toString('base64'),
     new TextEncoder().encode('\u{1F600}').length, Buffer_('44GC', 'base64').toString()].join(' ');
    function Buffer_(s, e) { return require('buffer').Buffer.from(s, e); }
  JS
  assert_equal "hi aGk=", MV::JS.eval("[atob('aGk='), btoa('hi')].join(' ')")
end

assert "fetch reads a file of the game" do
  with_page_game("js/plugins/a.json" => '{"n":5}') do
    MV::JS.eval("globalThis.got = []; fetch('js/plugins/a.json').then(function (r) { return r.json(); })" \
                ".then(function (j) { got.push(j.n); }); " \
                "fetch('none.json').catch(function (e) { got.push(e.name); }); undefined")
    MV::JS.pump(0)
    assert_equal "5,TypeError", MV::JS.eval("got.sort().join()")
  end
end

assert "closing the window is told to the engine" do
  assert_false MV.closed?
  MV::JS.eval("require('nw.gui').App.quit()")
  assert_true MV.closed?
  MV::JS.eval("__mv_closed = false")
end

assert "a class of a plugin may have a static fileName" do
  assert_equal "a.js", MV::JS.eval("(function () { 'use strict'; class A {} A.fileName = 'a.js'; return A.fileName; })()")
end

assert "a plugin that loads the page again with options changes the game's" do
  assert_equal "?test", MV::JS.eval("var before = location.search; location.replace('?test'); location.replace('other.html'); " \
                                    "var now = location.search; location.search = before; now")
end

assert "an error in a request's load handler is not a failed request" do
  with_page_game("js/plugins/a.json" => "{}") do
    MV::JS.eval("globalThis.calls = []; var x = new XMLHttpRequest(); x.open('GET', 'js/plugins/a.json'); " \
                "x.onload = function () { calls.push('load' + x.status); throw new Error('plugin'); }; " \
                "x.onerror = function () { calls.push('error'); }; x.send(); undefined")
    assert_equal "load200", MV::JS.eval("calls.join()")
  end
end
