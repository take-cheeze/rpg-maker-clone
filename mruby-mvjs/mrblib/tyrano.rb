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

  # True once the host globals, IO, event loop and Canvas2D bridge are wired
  # for Tyrano. M3/M4 work.
  def self.runtime_available?
    false
  end

  attr_reader :game_dir

  def initialize(game_dir)
    @game_dir = game_dir
    @booted = false
  end

  # Native entry point (mirrors MV#start / MZ#start). Until the Tyrano host
  # shims and pump land (M3/M4) this reports the pending state instead of
  # failing hard.
  def start
    unless self.class.runtime_available?
      warn_runtime_pending
      return
    end
    boot
    loop { main_loop }
  rescue RGSS::Timeout
  end

  # Boot the game: set the asset base dir, load the engine scripts, install the
  # host shims, and fire the page's onload (which starts tyrano.js). M2
  # skeleton: the seams are marked; the actual shim installation lands in M3.
  # M2: base_dir + script load + onload.
  def boot
    @booted = true
    return unless self.class.js_available?

    MV::JS.base_dir = @game_dir
    boot_scripts(@game_dir).each do |script|
      path = "#{@game_dir}/#{script}"
      next unless File.exist?(path)
      begin
        MV::JS.eval_file(path)
      rescue StandardError => e
        $stderr.puts "[Tyrano] error loading #{script}: #{e.message}"
      end
    end
    # M3: install Tyrano host shims (DOM, localStorage, fetch, audio, canvas).
    # M4: fire tyrano.js init (window.onload or tyrano's own bootstrap).
    begin
      MV::JS.eval("if (typeof window.onload === 'function') { window.onload(); }")
    rescue StandardError => e
      $stderr.puts "[Tyrano] error in window.onload: #{e.message}"
    end
  end

  # Drive one frame. Tyrano runs its own loop via requestAnimationFrame in a
  # browser; under the embedded host the pump is driven from Ruby (M4).
  def main_loop
    unless self.class.runtime_available?
      warn_runtime_pending
      return
    end
    boot unless @booted
    @clock = (@clock || 0.0) + 1000.0 / 60.0
    MV::JS.pump(@clock)
  rescue StandardError => e
    $stderr.puts "[Tyrano] frame error: #{e.message}"
  end

  def started?
    @booted == true
  end

  private

  # Report the pending runtime once. Emscripten drives main_loop every frame, so
  # without the guard this would print on each one.
  def warn_runtime_pending
    return if @warned_runtime_pending
    @warned_runtime_pending = true
    $stderr.puts "[Tyrano] TyranoScript support is under construction: the " \
                 "Tyrano host shims and frame pump are not wired yet (M3/M4)."
  end
end
