# Tests for TyranoScript support: project detection, the script order, and the page its games run in.

# Runs +body+ in a fresh 200x100 page, whose files are +files+ (name => text).
def tyrano_page(html = "", files = {})
  return unless Tyrano.js_available?
  dir = "mvjs_tyrano_page"
  Dir.mkdir(dir) rescue nil
  files.each { |name, text| File.open("#{dir}/#{name}", "w") { |f| f.write(text) } }
  MV::JS.base_dir = dir
  MV::JS.eval("window.innerWidth = 200; window.innerHeight = 100;")
  MV::JS.eval(Tyrano::LAYOUT_JS)
  MV::JS.eval(Tyrano::DOM_JS)
  MV::JS.eval("document.body.style.margin = '0'; document.body.innerHTML = #{html.inspect};")
  yield
ensure
  if dir
    MV::JS.base_dir = ""
    files.each_key { |name| File.delete("#{dir}/#{name}") rescue nil }
    Dir.rmdir(dir) rescue nil
  end
end

# The host's clock only goes forward across the tests of one run.
def tyrano_pump(frames = 1)
  $tyrano_clock = ($tyrano_clock || 20_000_000.0)
  frames.times { MV::JS.pump($tyrano_clock += 20.0) }
end

def tyrano_box(selector)
  MV::JS.eval("(function(){var r=document.querySelector('#{selector}').getBoundingClientRect();" \
              "return [r.left,r.top,r.width,r.height].map(Math.round).join(' ')})()")
end

assert 'Tyrano.satisfied? recognises a TyranoScript project layout' do
  present = [
    "index.html",
    "tyrano/tyrano.js",
    "data/scenario/first.ks",
  ]
  assert_true Tyrano.satisfied?(present)
end

assert 'Tyrano.satisfied? rejects layouts missing a required marker' do
  # Has the scenario but no engine script.
  assert_false Tyrano.satisfied?(["index.html", "data/scenario/first.ks"])
  # Has the engine script but no index.html.
  assert_false Tyrano.satisfied?(["tyrano/tyrano.js", "data/scenario/first.ks"])
  # An MV project is not a Tyrano project.
  assert_false Tyrano.satisfied?(["js/rpg_core.js", "data/System.json"])
  # An LCF project is not a Tyrano project.
  assert_false Tyrano.satisfied?(["RPG_RT.ldb", "RPG_RT.lmt"])
  assert_false Tyrano.satisfied?([])
end

assert 'Tyrano.core_scripts lists the bundled engine' do
  scripts = Tyrano.core_scripts
  assert_equal 1, scripts.size
  assert_equal "tyrano/tyrano.js", scripts.first
  assert_equal "tyrano/tyrano.js", scripts.last
end

assert 'Tyrano.boot_scripts prefers the index.html load list' do
  dir = "mvjs_tyrano_boot_fixture"
  begin
    Dir.mkdir(dir) rescue nil
    File.open("#{dir}/index.html", "w") do |f|
      f.write('<script src="tyrano/libs/jquery-3.6.0.min.js"></script>')
      f.write('<script src="tyrano/tyrano.js"></script>')
      f.write('<script src="tyrano/tyrano.base.js"></script>')
    end
    scripts = Tyrano.new(dir).boot_scripts(dir)
    assert_equal 3, scripts.size
    assert_equal "tyrano/libs/jquery-3.6.0.min.js", scripts[0]
    assert_equal "tyrano/tyrano.js", scripts[1]
    assert_equal "tyrano/tyrano.base.js", scripts[2]
  ensure
    File.delete("#{dir}/index.html") rescue nil
    Dir.rmdir(dir) rescue nil
  end
end

assert 'Tyrano.boot_scripts falls back to CORE_SCRIPTS without index.html' do
  dir = "mvjs_tyrano_boot_fallback"
  begin
    Dir.mkdir(dir) rescue nil
    scripts = Tyrano.new(dir).boot_scripts(dir)
    assert_equal Tyrano.core_scripts, scripts
  ensure
    Dir.rmdir(dir) rescue nil
  end
end

assert 'Tyrano.boot_scripts falls back on an unreadable index.html' do
  dir = "mvjs_tyrano_boot_bad"
  begin
    Dir.mkdir(dir) rescue nil
    File.mkdir("#{dir}/index.html") rescue nil
    scripts = Tyrano.new(dir).boot_scripts(dir)
    assert_equal Tyrano.core_scripts, scripts
  ensure
    Dir.rmdir("#{dir}/index.html") rescue nil
    Dir.rmdir(dir) rescue nil
  end
end

assert 'Tyrano.js_available? tracks the embedded runtime' do
  assert_equal MV.js_available?, Tyrano.js_available?
end

assert 'Tyrano.runtime_available? tracks the embedded JS runtime' do
  assert_equal Tyrano.js_available?, Tyrano.runtime_available?
end

assert 'Tyrano#started? is false before boot' do
  t = Tyrano.new("/tmp")
  assert_false t.started?
end

assert 'Tyrano#boot marks the game started without raising' do
  dir = "mvjs_tyrano_boot_run"
  begin
    Dir.mkdir(dir) rescue nil
    t = Tyrano.new(dir)
    assert_false t.started?
    t.boot
    assert_true t.started?
    assert_equal "complete", MV::JS.eval("document.readyState") if Tyrano.js_available?
  ensure
    Dir.rmdir(dir) rescue nil
  end
end

assert 'Tyrano#start reports the pending runtime without raising' do
  t = Tyrano.new("/tmp")
  if Tyrano.runtime_available?
    # With the JS host present #start would enter the frame loop, so only the
    # pending path is exercised here (the CRuby harness has no MV::JS).
    assert_false t.started?
  else
    assert_nothing_raised { t.start }
    assert_false t.started?
  end
end

assert 'Tyrano#key_map maps RGSS input onto Tyrano DOM keys' do
  map = Tyrano.new("/tmp").key_map
  assert_equal ["Enter", "Enter", 13], map[RGSS::Input::C]
  assert_equal ["Escape", "Escape", 27], map[RGSS::Input::B]
  assert_equal [" ", "Space", 32], map[RGSS::Input::A]
  assert_equal ["ArrowUp", "ArrowUp", 38], map[RGSS::Input::UP]
  assert_equal ["ArrowLeft", "ArrowLeft", 37], map[RGSS::Input::LEFT]
end

assert 'Tyrano#held_keys reflects RGSS::Input button state' do
  t = Tyrano.new("/tmp")
  assert_equal [], t.held_keys if defined?(RGSS::Input)
end

assert 'Tyrano.parse_audio_op parses the Howl bridge op lines' do
  assert_equal [:bgm_play, "data/bgm/music.ogg", 50.0, 100.0, 0, 200],
               Tyrano.parse_audio_op("bgm_play\tdata/bgm/music.ogg\t50\t100\t0\t200")
  assert_equal [:se_play, "data/sound/beep.mp3", 80.0, 100.0],
               Tyrano.parse_audio_op("se_play\tdata/sound/beep.mp3\t80\t100")
  assert_equal [:bgm_fade, 300], Tyrano.parse_audio_op("bgm_fade\t300")
  assert_equal [:bgm_volume, 70.0], Tyrano.parse_audio_op("bgm_volume\t70")
  assert_equal [:bgm_stop], Tyrano.parse_audio_op("bgm_stop")
  assert_equal [:se_stop], Tyrano.parse_audio_op("se_stop")
  assert_nil Tyrano.parse_audio_op("unknown\tx")
end

assert 'Tyrano::AUDIO_BRIDGE_JS queues Howler ops for RGSS::Audio' do
  assert_kind_of String, Tyrano::AUDIO_BRIDGE_JS
  if Tyrano.js_available?
    MV::JS.eval(Tyrano::AUDIO_BRIDGE_JS)
    assert_equal "function", MV::JS.eval("typeof __tyrano_drainAudio")
    MV::JS.eval("var __ta = new Howl({ src: './data/bgm/probe.ogg', volume: 0.5 }); " \
                "__ta.once('load', function () { __ta.play(); }); __ta.load();")
    # Pump values in this file run monotonically (the animationend test
    # above already pumped 8_000_000.0): a smaller `now` would rewind the
    # host clock and strand the load timer scheduled against it.
    MV::JS.pump(9_000_000.0)
    assert_equal "bgm_play\tdata/bgm/probe.ogg\t50\t100\t0\t0",
                 MV::JS.eval("__tyrano_drainAudio()")
    MV::JS.eval("var __ts = new Howl({ src: './data/sound/probe.ogg', volume: 1 }); " \
                "__ts.once('load', function () { __ts.play(); }); __ts.load();")
    MV::JS.pump(10_000_000.0)
    assert_equal "se_play\tdata/sound/probe.ogg\t100\t100",
                 MV::JS.eval("__tyrano_drainAudio()")
  end
end

assert 'Tyrano.config_size reads the screen size of Config.tjs' do
  assert_equal [1280, 720], Tyrano.config_size("// size\n;scWidth = 1280;\n;scHeight = 720;\n;scWidthMax = 9;\n")
  assert_equal [960, 640], Tyrano.config_size("")
end

assert 'Tyrano.mouse_js passes whole pixels to the page' do
  assert_equal "__tyranoMouse('down',12,34,0);", Tyrano.mouse_js("down", 12.7, 34.2)
  assert_equal "__tyranoMouse('wheel',1,2,-100);", Tyrano.mouse_js("wheel", 1, 2, -100)
end

assert 'Tyrano page parses HTML and finds elements' do
  tyrano_page("<ul id=list><li class='a b'>one<li class=a>two &amp; three</ul><p data-n='1'>x<br>y</p><!-- c -->") do
    assert_equal "one,two & three", MV::JS.eval("[].map.call(document.querySelectorAll('#list > li.a'), function (e) { return e.textContent; }).join()")
    assert_equal "two & three", MV::JS.eval("document.querySelector('li:not(.b)').textContent")
    assert_equal "1", MV::JS.eval("document.querySelector('p[data-n]').dataset.n")
    assert_equal '<p data-n="1">x<br>y</p>', MV::JS.eval("document.querySelector('p').outerHTML")
    assert_equal "SyntaxError", MV::JS.eval("(function(){try{document.querySelector('p:eq(0)')}catch(e){return e.name}})()")
  end
end

assert 'Tyrano page cascades its style sheets' do
  css = ".t { color: red; font-size: 10px; margin: 1px 2px } #i { color: blue } .t p { margin: 3px } .t { color: orange !important }"
  tyrano_page("<div id=i class=t style='color: green'><p>x</p></div>", "s.css" => "@import url('./in.css');", "in.css" => css) do
    MV::JS.eval("document.head.innerHTML = \"<link rel='stylesheet' href='s.css'>\";")
    assert_equal "rgb(255, 165, 0)", MV::JS.eval("getComputedStyle(document.querySelector('#i')).color")
    assert_equal "rgb(255, 165, 0)", MV::JS.eval("getComputedStyle(document.querySelector('p')).color")
    assert_equal "10px", MV::JS.eval("getComputedStyle(document.querySelector('p')).getPropertyValue('font-size')")
    assert_equal "3px", MV::JS.eval("getComputedStyle(document.querySelector('p')).marginLeft")
    MV::JS.eval("document.querySelector('#i').classList.remove('t');")
    assert_equal "rgb(0, 128, 0)", MV::JS.eval("getComputedStyle(document.querySelector('p')).color")
  end
end

assert 'Tyrano page lays out blocks, positioned boxes and lines' do
  html = "<div id=a style='width:50%;height:10px;padding:5px'></div><div id=b style='height:20px;margin:0 auto;width:40px'></div>" \
         "<div id=c style='position:absolute;right:10px;bottom:5px;width:30px;height:20px'></div>" \
         "<div id=f style='display:flex;justify-content:center;align-items:center;height:30px'><i id=g style='width:20px;height:10px'></i></div>" \
         "<div style='line-height:10px;font-size:10px'><b id=h>x</b><br><b id=k>y</b></div>"
  tyrano_page(html) do
    assert_equal "0 0 110 20", tyrano_box("#a")
    assert_equal "80 20 40 20", tyrano_box("#b")
    assert_equal "160 75 30 20", tyrano_box("#c")
    assert_equal "90 50 20 10", tyrano_box("#g")
    assert_equal "0 70", tyrano_box("#h").split[0, 2].join(" ")
    assert_equal "0 80", tyrano_box("#k").split[0, 2].join(" ")
    MV::JS.eval("document.querySelector('#c').style.transform = 'translate(-10px,-5px) scale(2)';")
    assert_equal "135 60 60 40", tyrano_box("#c")
    assert_equal "c", MV::JS.eval("document.elementFromPoint(140, 65).id")
  end
end

assert 'Tyrano page wraps text at words' do
  tyrano_page("<div style='width:60px;font-size:20px;line-height:20px' id=t><span>aaa</span> <span>bbb</span> <span id=l>ccc</span></div>") do
    assert_true tyrano_box("#l").split[1].to_i >= 20
    assert_true tyrano_box("#t").split[3].to_i >= 40
  end
end

assert 'Tyrano page draws only when something changed' do
  tyrano_page("<div id=r style='position:absolute;left:10px;top:10px;width:20px;height:20px;background:#ff0000'></div>") do
    pixel = "Array.prototype.join.call(__tyranoLayout.screen().getContext('2d').getImageData(%d, 15, 1, 1).data)"
    MV::JS.eval("__tyranoScreenCreate(200, 100)")
    assert_equal true, MV::JS.eval("__tyranoPaintFrame()")
    assert_equal false, MV::JS.eval("__tyranoPaintFrame()")
    assert_equal "255,0,0,255", MV::JS.eval(pixel % 15)
    MV::JS.eval("document.querySelector('#r').style.left = '50px';")
    assert_equal true, MV::JS.eval("__tyranoPaintFrame()")
    assert_equal "0,0,0,255", MV::JS.eval(pixel % 15)
    assert_equal "255,0,0,255", MV::JS.eval(pixel % 55)
    MV::JS.eval("document.querySelector('#r').title = 'unseen';")
    assert_equal false, MV::JS.eval("__tyranoPaintFrame()")
  end
end

assert 'Tyrano page sends the mouse to what is under it' do
  tyrano_page("<div id=o style='width:100px;height:100px'><button id=b style='width:50px;height:50px'></button></div>") do
    MV::JS.eval("var __log = []; ['mouseenter','mousedown','mouseup','click','mouseleave'].forEach(function (t) {" \
                "['o','b'].forEach(function (i) { document.getElementById(i).addEventListener(t, function () { __log.push(i + ':' + t); }); }); });")
    MV::JS.eval("__tyranoMouse('move',10,10,0);__tyranoMouse('down',10,10,0);__tyranoMouse('up',10,10,0);__tyranoMouse('move',80,80,0);")
    assert_equal "o:mouseenter b:mouseenter b:mousedown o:mousedown b:mouseup o:mouseup b:click o:click b:mouseleave", MV::JS.eval("__log.join(' ')")
  end
end

assert 'Tyrano page types into the text box that has the focus' do
  tyrano_page("<input id=n maxlength=3><input id=c type=checkbox>") do
    MV::JS.eval("var __in = 0; document.getElementById('n').oninput = function () { __in++; };")
    MV::JS.eval("__tyranoType('no'); document.getElementById('n').focus(); __tyranoType('ab\\bcde');")
    assert_equal "acd", MV::JS.eval("document.getElementById('n').value")
    assert_equal 5, MV::JS.eval("__in")
    MV::JS.eval("document.getElementById('c').click();")
    assert_equal true, MV::JS.eval("document.getElementById('c').checked")
  end
end

assert 'Tyrano page requests files later, without the cache mark' do
  tyrano_page("", "q.txt" => "hello") do
    MV::JS.eval("var __r = ''; function __ask(u) { var x = new XMLHttpRequest(); x.open('GET', u); " \
                "x.onload = function () { __r += x.status + x.responseText + ' '; }; x.send(); }; __ask('q.txt?123'); __ask('none.txt');")
    assert_equal "", MV::JS.eval("__r")
    tyrano_pump
    assert_equal "200hello 404 ", MV::JS.eval("__r")
  end
end

assert 'Tyrano page reports images that cannot be read' do
  tyrano_page do
    MV::JS.eval("var __e = ''; var __i = new Image(); __i.onload = function () { __e = 'load'; }; __i.onerror = function () { __e = 'error'; }; __i.src = 'none.png';")
    tyrano_pump
    assert_equal "error", MV::JS.eval("__e")
  end
end

assert 'Tyrano page runs CSS animations and tells when they end' do
  tyrano_page("<div id=a style='width:10px;height:10px'></div>", "a.css" => "@keyframes go { from { left: 0 } to { left: 40px } } .go { position: relative; animation: go 0s forwards }") do
    MV::JS.eval("document.head.innerHTML = \"<link rel='stylesheet' href='a.css'>\"; __tyranoScreenCreate(200, 100);" \
                "var __a = document.getElementById('a'), __ends = []; __a.addEventListener('animationend', function (e) { __ends.push(e.animationName); });" \
                "__a.classList.add('go'); __tyranoPaintFrame(); __tyranoPaintFrame();")
    assert_equal "go", MV::JS.eval("__ends.join()")
    assert_equal "40 0 10 10", tyrano_box("#a")
  end
end

assert 'the host clock takes delays as text and stops an interval from inside it' do
  if Tyrano.js_available?
    MV::JS.eval("var __t = ''; setTimeout(function (a) { __t += a; }, '30', 'late'); setTimeout(function () { __t += 'soon '; }, 10);" \
                "var __n = 0, __iv = setInterval(function () { if (++__n === 2) clearInterval(__iv); }, 1);")
    tyrano_pump(6)
    assert_equal "soon late", MV::JS.eval("__t")
    assert_equal 2, MV::JS.eval("__n")
  end
end

assert 'Tyrano page keeps the size an em gave when it is inherited' do
  skip "JavaScript engine not built" unless Tyrano.js_available?
  tyrano_page("<style>.m { font-size: 1.5em }</style><div class='m'><p id='p'><b id='b'>a</b></p></div>") do
    assert_equal "24px 24px", MV::JS.eval("['p','b'].map(function(i){return getComputedStyle(document.getElementById(i)).fontSize}).join(' ')")
  end
end

assert 'Tyrano page reads styles as a browser spells them' do
  skip "JavaScript engine not built" unless Tyrano.js_available?
  tyrano_page("<div id='d' style='color:orange;margin-left:2em;font-size:10px;width:50%'></div>") do
    MV::JS.eval("var s = getComputedStyle(document.getElementById('d'));")
    assert_equal "rgb(255, 165, 0)", MV::JS.eval("s.color")
    assert_equal "rgba(0, 0, 0, 0)", MV::JS.eval("s.backgroundColor")
    assert_equal "20px 0px 100px static", MV::JS.eval("[s.marginLeft, s.paddingTop, s.getPropertyValue('width'), s.position].join(' ')")
  end
end

assert 'Tyrano page puts letters of all sizes on one baseline' do
  skip "JavaScript engine not built" unless Tyrano.js_available?
  tyrano_page("<div id='d' style='font-size:10px;line-height:20px'>a<span id='big' style='font-size:40px;line-height:40px'>b</span>" \
              "<img id='i' style='width:10px;height:10px'></div>") do
    # The big letter reaches 34 px over the baseline and the image stands on it.
    assert_equal "34 34", MV::JS.eval("(function(){var y=function(i){return document.getElementById(i).getBoundingClientRect()}," \
                                      "d=y('d').top,b=y('big');return [Math.round(b.top+36-d), Math.round(y('i').bottom-d)].join(' ')})()")
  end
end

assert 'Tyrano page floats boxes and lets lines go around them' do
  skip "JavaScript engine not built" unless Tyrano.js_available?
  tyrano_page("<div id='f' style='float:right;width:60px;height:30px'></div><div id='t'><span id='s'></span>a</div>" \
              "<div id='c' style='clear:both;height:5px'></div>") do
    assert_equal "140 0 60 30", tyrano_box("#f")
    assert_equal "0 30 200 5", tyrano_box("#c")
  end
end

assert 'Tyrano page lays out tables' do
  skip "JavaScript engine not built" unless Tyrano.js_available?
  tyrano_page("<ul style='display:table;width:100px;margin:0;padding:0;border-spacing:0 10px'>" \
              "<li style='display:table-row;height:20px'><span id='a' style='display:table-cell;width:30px'></span><span id='b' style='display:table-cell'></span></li>" \
              "<li style='display:table-row;height:20px'><span id='c' style='display:table-cell'></span></li></ul>") do
    assert_equal "0 10 30 20", tyrano_box("#a")
    assert_equal "30 10 70 20", tyrano_box("#b")
    assert_equal "0 40 30 20", tyrano_box("#c")
  end
end

assert 'Tyrano page centres the blocks of align=center, not those of text-align' do
  skip "JavaScript engine not built" unless Tyrano.js_available?
  box = "style='width:100px;height:10px'"
  tyrano_page("<div align='center'><div id='a' #{box}></div></div><div style='text-align:center'><div id='b' #{box}></div></div>") do
    assert_equal "50 0 100 10", tyrano_box("#a")
    assert_equal "0 10 100 10", tyrano_box("#b")
  end
end

assert 'Tyrano page does not cut a positioned box by the boxes it leaves' do
  skip "JavaScript engine not built" unless Tyrano.js_available?
  tyrano_page("<div style='overflow:hidden;height:0'><div style='position:absolute;width:20px;height:20px;background:red'></div></div>") do
    MV::JS.eval("__tyranoScreenCreate(200, 100); __tyranoPaintFrame();")
    assert_equal "255,0,0", MV::JS.eval("Array.prototype.slice.call(__tyranoLayout.screen().getContext('2d').getImageData(5, 5, 1, 1).data, 0, 3).join()")
  end
end

assert 'Tyrano page keeps to the declarations Chromium knows' do
  skip "JavaScript engine not built" unless Tyrano.js_available?
  css = ".g { background: -webkit-gradient(linear, left top, left bottom, from(#ff0000), to(#0000ff)); background: -moz-linear-gradient(top, #00ff00, #00ff00) }"
  tyrano_page("<style>#{css}</style><div class='g' style='width:20px;height:100px'></div>") do
    MV::JS.eval("__tyranoScreenCreate(200, 100); __tyranoPaintFrame();")
    MV::JS.eval("var at = function (y) { return __tyranoLayout.screen().getContext('2d').getImageData(5, y, 1, 1).data; };")
    assert_true MV::JS.eval("at(2)[0] > 240 && at(2)[2] < 20 && at(97)[0] < 20 && at(97)[2] > 240 && at(50)[1] === 0")
  end
end
