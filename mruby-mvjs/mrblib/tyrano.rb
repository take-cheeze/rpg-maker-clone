# TyranoScript, a JavaScript visual novel engine: a game is a web page (index.html) that loads the engine
# (tyrano/tyrano.js), jQuery and .ks scenarios. As with MV and MZ, the game's own scripts run unmodified on the embedded
# JavaScript engine. DOM_JS (tyrano_dom.rb) is the page they run in and LAYOUT_JS (tyrano_layout.rb) draws it; this file
# starts the game and passes it input, time and sound.
class Tyrano
  # The size when the game's Config.tjs gives none.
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

  # Minimal Howl/Howler bridge installed after the engine scripts load. The
  # host has no audio device or decoder, so instead of howler.js's Web Audio
  # playback it queues plain ops ("bgm_play\t<path>\t<vol>\t<pitch>\t<pos_ms>\t<fadein_ms>",
  # "se_play\t<path>\t<vol>\t<pitch>", "bgm_stop", ...) that #pump_audio drains
  # into RGSS::Audio, mirroring MV's AUDIO_BRIDGE_JS.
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

  # True once the embedded JavaScript engine is compiled into this build.
  # Tyrano reuses the same embedded runtime as MV/MZ.
  def self.js_available?
    MV.js_available?
  end

  # True once a Tyrano game can boot on the shared JS host: the runtime plus
  # the jQuery/DOM shim is enough for the engine to parse its config and first
  # scenario, present frames and bridge input/audio.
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

  # The screen size in the text of a Config.tjs (";scWidth = 1280;"), or the default.
  def self.config_size(text)
    size = %w[scWidth scHeight].map do |key|
      line = text.to_s.split("\n").find { |l| l.strip.start_with?(";#{key}") && l.include?("=") }
      line ? line.split("=", 2)[1].to_i : 0
    end
    size.all? { |n| n > 0 } ? size : [WIDTH, HEIGHT]
  end

  # JS that passes a mouse event to the page: "move", "down", "up" or "wheel" (its +detail+ the distance, down positive).
  def self.mouse_js(type, x, y, detail = 0)
    "__tyranoMouse('#{type}',#{x.to_i},#{y.to_i},#{detail.to_i});"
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
    # Before the boot: src/main.cxx sizes the window by it.
    @screen_w, @screen_h = screen_size
    RGSS::Graphics.resize_screen(@screen_w, @screen_h)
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

  # Boot the game: open its page, run the page's scripts in order, and tell the page that it has loaded.
  def boot
    @booted = true
    return unless self.class.js_available?

    MV::JS.base_dir = @game_dir
    MV::JS.eval("window.innerWidth = #{@screen_w}; window.innerHeight = #{@screen_h};")
    MV::JS.eval(LAYOUT_JS)
    MV::JS.eval(DOM_JS)
    create_screen
    MV::JS.eval("__tyranoOpenPage();")
    title = MV::JS.eval("document.title")
    RGSS.window_title = title if title.is_a?(String) && !title.empty?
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
    # The engine starts from jQuery's ready callback.
    MV::JS.eval("__tyranoPageLoaded();")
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
    path = "#{@game_dir}/data/system/Config.tjs"
    self.class.config_size(File.exist?(path) ? File.open(path, "r") { |f| f.read } : "")
  rescue StandardError
    [WIDTH, HEIGHT]
  end

  def create_screen
    w = @screen_w
    h = @screen_h
    @screen_bitmap = RGSS::Bitmap.new(w, h)
    @screen_sprite = RGSS::Sprite.new
    @screen_sprite.bitmap = @screen_bitmap
    @screen_sprite.z = 0
    handle = MV::JS.eval("__tyranoScreenCreate(#{w}, #{h})")
    @screen_handle = handle.to_i
  rescue StandardError => e
    $stderr.puts "[Tyrano] screen create error: #{e.message}"
  end

  def present_frame
    return unless @screen_bitmap && @screen_handle > 0
    # False when nothing on the page changed.
    MV::JS.present(@screen_bitmap, @screen_handle) if MV::JS.eval("__tyranoPaintFrame()")
  rescue StandardError => e
    $stderr.puts "[Tyrano] present error: #{e.message}"
  end

  # Pass the keys pressed and released since the last frame to the page (the engine keeps its own state of what is held),
  # and typed text to the page's text box.
  def sync_input
    held = held_keys
    js = ""
    (held - @held_keys).each { |k| js << key_js("keydown", k) }
    (@held_keys - held).each { |k| js << key_js("keyup", k) }
    @held_keys = held
    text = RGSS::Input.text
    js << "__tyranoType('#{js_string(text)}');" unless text.empty?
    MV::JS.eval(js) unless js.empty?
  rescue StandardError => e
    $stderr.puts "[Tyrano] input sync error: #{e.message}"
  end

  def key_js(type, k)
    key, code, number = key_map[k]
    "__tyranoKey('#{type}','#{key}','#{code}',#{number});"
  end

  def js_string(s)
    s.to_s.gsub(/['\\]/) { |c| "\\#{c}" }.gsub("\n", "\\n")
  end

  # Pass the pointer to the page, which works out what is under it. Scale
  # from RGSS/Graphics canvas pixels to the Tyrano config (DOM) resolution.
  def sync_mouse
    gx = RGSS::Input.mouse_x.to_i
    gy = RGSS::Input.mouse_y.to_i
    gw = RGSS::Graphics.width.to_i
    gh = RGSS::Graphics.height.to_i
    x = (gw > 0 && @screen_w.to_i > 0) ? (gx * @screen_w / gw) : gx
    y = (gh > 0 && @screen_h.to_i > 0) ? (gy * @screen_h / gh) : gy
    down = RGSS::Input.mouse_pressed? ? true : false
    js = ""
    js << self.class.mouse_js("move", x, y) if @mouse_pos != [x, y]
    js << self.class.mouse_js(down ? "down" : "up", x, y) if down != @mouse_down
    js << self.class.mouse_js("wheel", x, y, RGSS::Input.scroll_y * -100) if RGSS::Input.scroll_y != 0
    @mouse_pos = [x, y]
    @mouse_down = down
    MV::JS.eval(js) unless js.empty?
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

  # Report once when the embedded JS runtime is absent. Emscripten drives
  # main_loop every frame, so without the guard this would print on each one.
  def warn_runtime_pending
    return if @warned_runtime_pending
    @warned_runtime_pending = true
    $stderr.puts "[Tyrano] TyranoScript cannot run: the embedded JavaScript " \
                 "runtime is not built into this binary."
  end
end
