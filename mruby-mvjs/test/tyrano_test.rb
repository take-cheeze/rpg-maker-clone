# Tests for the pure Ruby logic of the Tyrano maker layer (skeleton, M0/M2).
# These exercise project detection, the script load order and the boot seam
# without needing the embedded JavaScript runtime (which is not built until
# milestone M2), so they run in the host test harness like the other maker
# gems' specs.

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

assert 'Tyrano shim ajax ignores cache-buster query strings' do
  if Tyrano.js_available?
    MV::JS.eval(Tyrano::JQUERY_SHIM_JS)
    dir = "mvjs_tyrano_ajax_fixture"
    begin
      Dir.mkdir(dir) rescue nil
      File.open("#{dir}/qtest.txt", "w") { |f| f.write("hello") }
      MV::JS.base_dir = dir
      assert_equal "hello", MV::JS.eval(
        "var __ar = ''; $.ajax({ url: 'qtest.txt?12345', dataType: 'text', " \
        "success: function (d) { __ar = d; } }); __ar"
      )
    ensure
      MV::JS.base_dir = ""
      File.delete("#{dir}/qtest.txt") rescue nil
      Dir.rmdir(dir) rescue nil
    end
  end
end

assert 'Tyrano shim synthesizes animationend for animated elements' do
  if Tyrano.js_available?
    MV::JS.eval(Tyrano::JQUERY_SHIM_JS)
    MV::JS.eval(
      "var __ae = 0; var __a = $('<div/>'); " \
      "__a.css('animation-duration', '100ms').addClass('animated fadeIn').one('animationend', " \
      "function () { __ae = 1; });"
    )
    MV::JS.pump(8_000_000.0)
    assert_equal 1, MV::JS.eval("__ae")
  end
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
    assert_equal true, MV::JS.eval("typeof $ === 'function'") if Tyrano.js_available?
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

assert 'Tyrano::JQUERY_SHIM_JS installs a limited jQuery' do
  assert_kind_of String, Tyrano::JQUERY_SHIM_JS
  if Tyrano.js_available?
    MV::JS.eval(Tyrano::JQUERY_SHIM_JS)
    assert_equal true, MV::JS.eval("typeof $ === 'function' && $ === jQuery")
    MV::JS.eval("var __tq = $(\"<div id='tq_root' class='tq'>hi <span>there</span></div>\"); $('body').append(__tq);")
    assert_equal 1, MV::JS.eval("$('#tq_root').length")
    assert_equal "there", MV::JS.eval("$('#tq_root').find('span').text()")
    assert_equal "hi there", MV::JS.eval("$('#tq_root').text()")
    assert_equal "clicked", MV::JS.eval(
      "var __tq_clicked = ''; $('#tq_root').on('click', function () { __tq_clicked = 'clicked'; }); " \
      "$('#tq_root').trigger('click'); __tq_clicked"
    )
    assert_equal true, MV::JS.eval(
      "var __tq_ext = $.extend(true, { a: { b: 1 } }, { a: { c: 2 } }); " \
      "__tq_ext.a.b === 1 && __tq_ext.a.c === 2"
    )
  end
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

assert 'Tyrano.mouse_event_js builds the synthetic DOM mouse event' do
  assert_equal "$(document).trigger({type:'mousedown',button:0,pageX:12,pageY:34," \
               "clientX:12,clientY:34});",
               Tyrano.mouse_event_js("mousedown", 12.7, 34.2)
  assert_equal "$(document).trigger({type:'mouseup',button:2,pageX:0,pageY:0," \
               "clientX:0,clientY:0});",
               Tyrano.mouse_event_js("mouseup", 0, 0, 2)
end

assert 'Tyrano shim .on returns the jQuery object for chaining' do
  if Tyrano.js_available?
    MV::JS.eval(Tyrano::JQUERY_SHIM_JS)
    assert_equal true, MV::JS.eval(
      "var __ch = $('<div/>'); __ch.on('click', function () {}).attr('data-x', '1') === __ch"
    )
  end
end

assert 'Tyrano shim img src load fires a jQuery load event' do
  if Tyrano.js_available?
    MV::JS.eval(Tyrano::JQUERY_SHIM_JS)
    assert_equal "queued", MV::JS.eval(
      "var __il = ''; var __im = $('<img />').on('load', function () { __il = 'loaded'; }); " \
      "__im.attr('src', 'missing_tyrano_probe.png'); 'queued'"
    )
    MV::JS.pump(11_000_000.0)
    assert_equal "loaded", MV::JS.eval("__il")
    assert_equal true, MV::JS.eval("__im[0].complete")
  end
end

assert 'Tyrano shim fadeIn options object calls complete after its duration' do
  if Tyrano.js_available?
    MV::JS.eval(Tyrano::JQUERY_SHIM_JS)
    MV::JS.eval(
      "var __fi = 0; var __f = $('<div style=\"display:none\"></div>'); " \
      "__f.fadeIn({ duration: 100, complete: function () { __fi = 1; } });"
    )
    MV::JS.pump(12_000_000.0)
    assert_equal 1, MV::JS.eval("__fi")
    assert_equal "block", MV::JS.eval("__f.css('display')")
  end
end

assert 'Tyrano shim reports style-backed layout metrics' do
  if Tyrano.js_available?
    MV::JS.eval(Tyrano::JQUERY_SHIM_JS)
    MV::JS.eval(
      "var __lm = document.createElement('div');"       "__lm.style.left='10px'; __lm.style.top='20px';"       "__lm.style.width='100px'; __lm.style.height='50px';"       "document.body.appendChild(__lm);"
    )
    assert_equal 100, MV::JS.eval("__lm.getBoundingClientRect().width")
    assert_equal 50, MV::JS.eval("__lm.getBoundingClientRect().height")
    assert_equal 10, MV::JS.eval("__lm.getBoundingClientRect().left")
    assert_equal 20, MV::JS.eval("__lm.getBoundingClientRect().top")
    assert_equal 100, MV::JS.eval("__lm.offsetWidth")
    assert_equal 50, MV::JS.eval("__lm.offsetHeight")
    assert_equal 100, MV::JS.eval("$(__lm).width()")
    assert_equal 50, MV::JS.eval("$(__lm).height()")
    assert_equal 10, MV::JS.eval("$(__lm).offset().left")
    assert_equal 20, MV::JS.eval("$(__lm).offset().top")
  end
end

assert 'Tyrano shim parses stylesheets and cascades computed style' do
  if Tyrano.js_available?
    MV::JS.eval(Tyrano::JQUERY_SHIM_JS)
    MV::JS.eval(
      "__tyranoAddCSS(\"/* c */ @keyframes spin { 0% { opacity: 0; } 100% { opacity: 1; } } " \
      ".ta { color: red; font-size: 10px; } #tb { color: blue; } .tc p { margin: 3px; } " \
      ".ta { color: orange !important; }\");"
    )
    MV::JS.eval("var __cd = $(\"<div id='tb' class='ta'><div class='tc'><p>x</p></div></div>\"); $('body').append(__cd);")
    assert_equal 4, MV::JS.eval("__tyranoRuleCount()")
    assert_equal "orange", MV::JS.eval("getComputedStyle(__cd[0]).getPropertyValue('color')")
    assert_equal "10px", MV::JS.eval("getComputedStyle(__cd[0]).getPropertyValue('font-size')")
    assert_equal "3px", MV::JS.eval("getComputedStyle(__cd.find('p')[0]).getPropertyValue('margin')")
    MV::JS.eval("__cd.css('color', 'green');")
    assert_equal "orange", MV::JS.eval("getComputedStyle(__cd[0]).getPropertyValue('color')")
  end
end

assert 'Tyrano shim effect calls complete after its duration' do
  if Tyrano.js_available?
    MV::JS.eval(Tyrano::JQUERY_SHIM_JS)
    MV::JS.eval(
      "var __ei = 0; var __e = $('<div/>'); " \
      "__e.effect('shake', { times: 5 }, 100, function () { __ei = 1; });"
    )
    MV::JS.pump(13_000_000.0)
    assert_equal 1, MV::JS.eval("__ei")
  end
end

assert 'Tyrano shim mouseenter does not bubble to ancestors' do
  if Tyrano.js_available?
    MV::JS.eval(Tyrano::JQUERY_SHIM_JS)
    MV::JS.eval("var __hb = 0; var __hp = $('<div/>'); var __hc = $('<div/>'); __hp.append(__hc); $('body').append(__hp);")
    MV::JS.eval("__hp.on('mouseenter', function(){ __hb++; }); __hc.trigger('mouseenter');")
    assert_equal 0, MV::JS.eval("__hb")
    MV::JS.eval("var __cb = 0; __hp.on('click', function(){ __cb++; }); __hc.trigger('click');")
    assert_equal 1, MV::JS.eval("__cb")
    MV::JS.eval("__hp.remove();")
  end
end

assert 'Tyrano shim estimates rects for unlayouted event-setting links' do
  if Tyrano.js_available?
    MV::JS.eval(Tyrano::JQUERY_SHIM_JS)
    MV::JS.eval("var __host = $('<div/>').css({position:'absolute',left:'10px',top:'20px',width:'400px',height:'100px'});")
    MV::JS.eval("var __p = $('<p/>'); __host.append(__p); $('body').append(__host);")
    MV::JS.eval("var __a = $('<span class=\"event-setting-element\">AAA</span>').css({fontSize:'20px',lineHeight:'24px'});")
    MV::JS.eval("var __b = $('<span class=\"event-setting-element\">BBB</span>').css({fontSize:'20px',lineHeight:'24px'});")
    MV::JS.eval("__p.append(__a); __p.append(__b);")
    ax = MV::JS.eval("__a[0].getBoundingClientRect().left")
    bx = MV::JS.eval("__b[0].getBoundingClientRect().left")
    aw = MV::JS.eval("__a[0].getBoundingClientRect().width")
    by = MV::JS.eval("__b[0].getBoundingClientRect().top")
    assert_true ax.to_f >= 10.0
    assert_true bx.to_f > ax.to_f
    assert_true aw.to_f > 0
    assert_true by.to_f >= 20.0
    hit = MV::JS.eval("(function(){var r=__b[0].getBoundingClientRect();var x=r.left+2;var y=r.top+2;var hits=document.elementsFromPoint(x,y);for(var i=0;i<hits.length;i++){if(hits[i]===__b[0]) return 'b'; if(hits[i]===__a[0]) return 'a';} return 'none';})()")
    assert_equal 'b', hit
    MV::JS.eval("__host.remove();")
  end
end

assert 'Tyrano shim link rect estimate accounts for nested br line breaks' do
  if Tyrano.js_available?
    MV::JS.eval(Tyrano::JQUERY_SHIM_JS)
    MV::JS.eval("var __host2 = $('<div/>').css({position:'absolute',left:'10px',top:'20px',width:'400px',height:'120px'});")
    MV::JS.eval("var __p2 = $('<p/>'); __host2.append(__p2); $('body').append(__host2);")
    MV::JS.eval("var __a2 = $('<span class=\"event-setting-element\">AAA</span>').css({fontSize:'20px',lineHeight:'24px'});")
    MV::JS.eval("var __mid = $('<span/>'); __mid.append($('<br/>'));")
    MV::JS.eval("var __b2 = $('<span class=\"event-setting-element\">BBB</span>').css({fontSize:'20px',lineHeight:'24px'});")
    MV::JS.eval("__p2.append(__a2); __p2.append(__mid); __p2.append(__b2);")
    ay = MV::JS.eval("__a2[0].getBoundingClientRect().top")
    by = MV::JS.eval("__b2[0].getBoundingClientRect().top")
    bx = MV::JS.eval("__b2[0].getBoundingClientRect().left")
    ax = MV::JS.eval("__a2[0].getBoundingClientRect().left")
    assert_true by.to_f > ay.to_f
    assert_true (bx.to_f - ax.to_f).abs < 1.0
    MV::JS.eval("__host2.remove();")
  end
end
