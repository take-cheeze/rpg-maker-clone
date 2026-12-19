# TyranoScript support (skeleton — milestone M0).
#
# TyranoScript is a *JavaScript* visual-novel engine: its logic lives in
# `tyrano/tyrano.js` and it drives `.ks` scenarios (KAG-like tag syntax) under
# a browser host. Like MV/MZ, rather than reimplement that logic in mruby we
# embed a real JavaScript engine (quickjs-ng, via mruby-mvjs) and run the
# game's own script unmodified, providing the browser/host environment it
# expects.
#
# This class is the thin Ruby orchestration layer, mirroring MV/MZ. Milestone
# M0 lands only project recognition and the (trivial) script inventory so the
# pure-Ruby logic is testable in the host harness without the embedded runtime.
# The heavy lifting — host-global shims, Canvas2D/WebGL bridge, IO, input,
# storage, audio, and the boot/pump loop — is M2/M3/M4 work, marked below.
class Tyrano
  # TyranoScript games render at 960x640 by default (the classic Tyrano
  # canvas size). M2 may revisit this once a real bed is measured.
  WIDTH = 960
  HEIGHT = 640

  # The files that unambiguously mark a directory as a TyranoScript project:
  # the engine entry script and the scenario directory marker. (A minimal
  # deployed bed may omit sources, so `tyrano_project?` in scripts/tyrano also
  # accepts an index.html alone; here we require the engine script.)
  REQUIRED_MARKERS = ["tyrano/tyrano.js", "index.html"].freeze

  # The TyranoScript engine is a single bundled file (unlike MV's modular
  # rpg_*.js). It is loaded once, after the page's own <script> tags in
  # index.html; the host evaluates it and then dispatches scenarios through
  # the shared KAG lexer (scripts/kag/kag_scenario.rb) via Tyrano::HostBridge.
  CORE_SCRIPTS = ["tyrano/tyrano.js"].freeze

  # Recognise a TyranoScript project layout from the list of paths it contains
  # (relative, as produced by a directory walk). Pure Ruby, no JS runtime.
  def self.satisfied?(paths)
    return false if paths.nil? || paths.empty?
    set = paths.to_set
    REQUIRED_MARKERS.all? { |m| set.include?(m) }
  end

  # The engine scripts, in load order. Tyrano ships one bundled file.
  def self.core_scripts
    CORE_SCRIPTS
  end

  # True once the quickjs-ng engine is compiled into this build. Tyrano reuses
  # the same embedded runtime as MV/MZ, so this tracks the gem's compile flag.
  # M2: wire up the host.
  def self.js_available?
    defined?(JS) ? true : false
  end

  # True once the host globals, IO, event loop and Canvas2D bridge are wired
  # for Tyrano. M3/M4 work.
  def self.runtime_available?
    false
  end
end
