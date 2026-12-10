#!/usr/bin/env ruby
# encoding: UTF-8
#
# Plays the games shipped with a Ren'Py SDK (the_question, tutorial)
# headless under CRuby: mruby-renpy's own sources over draw-nothing RGSS
# stubs (rgss_stubs.rb), booting to the title, starting, confirming through
# dialogue and picking menu choices, until the game returns to the title or
# a frame cap. Prints statements reached, every distinct unsupported or
# skipped log line with its count, and any Ruby exception.
#
# Usage:
#   ruby scripts/renpy/sdk_games_check.rb SDK_DIR [GAME ...] [--frames N] [--runs N] [--log FILE]
# GAME defaults to "the_question tutorial". At its m-th menu run k picks row
# bit m of k (first or second, so runs 0..3 try every pair of answers to the
# first two menus); from the ninth menu on, row m + k, cycling. A called
# screen's buttons are picked first, second, ... in turn; one drawn by a
# displayable object is clicked. Statements reached
# are the union over the runs. With no SDK_DIR, or one that does not exist,
# it prints "skipped: no SDK" and exits 0: the SDK is in neither the
# repository nor CI, so this is a local tool. Exits 1 on a Ruby exception.

require 'stringio'
require 'tmpdir'

args = ARGV.dup
opts = { "--frames" => "8000", "--runs" => "4", "--log" => nil }
opts.each_key do |k|
  i = args.index(k)
  next if i.nil?
  opts[k] = args[i + 1]
  args.slice!(i, 2)
end
FRAMES = opts["--frames"].to_i
RUNS = opts["--runs"].to_i
LOG_PATH = opts["--log"]
sdk = args.shift
if sdk.nil? || !File.directory?(sdk)
  puts "skipped: no SDK#{sdk.nil? ? '' : " at #{sdk}"}"
  exit 0
end
games = args.empty? ? %w[the_question tutorial] : args

mrblib = File.expand_path('../../mruby-renpy/mrblib', __dir__)
%w[script atl expr archive rpyc image screen style pylib].each { |f| load File.join(mrblib, "#{f}.rb") }
load File.join(__dir__, 'rgss_stubs.rb')
%w[runtime transition controls audio].each { |f| load File.join(mrblib, "#{f}.rb") }

# Every statement index the interpreter steps onto: PlayScene#step runs
# many statements per call, so the line that fetches each one is traced.
RUNTIME_RB = File.join(mrblib, "runtime.rb")
FETCH_LINE = File.readlines(RUNTIME_RB).index { |l| l.strip == "s = @stmts[@pc]" } + 1
REACH = TracePoint.new(:line) do |tp|
  pc = tp.self.instance_variable_get(:@pc)
  $sdk_reached[pc] = true unless pc.nil?
end
REACH.enable(target: RenpyVN::PlayScene.instance_method(:step), target_line: FETCH_LINE)

GAP = /unsupported|not supported|skipped|ignor|unknown|no such|not drawable|not read|not provided|failed|no screen|
       no\ label|missing|not\ found|not\ applied|not\ defined|no\ image|expr:|button\ off|not\ in\ game/ix
# Dialogue text, and transitions cut short by the harness's own confirms.
NOT_GAP = /\A\[RENPY-(DIALOGUE|SAY|NVL|CHOICE-PLAY)\]|\A\[RENPY-WITH\] skipped at/

def press(vn, key)
  RGSS::Input.key = key
  vn.main_loop
  RGSS::Input.key = nil
  vn.main_loop
end

def ivar(obj, name)
  obj.instance_variable_get(name)
end

# Moves a shown menu's cursor to row want and confirms it.
def pick(vn, scene, want)
  guard = ivar(scene, :@choice_rows).size + 1
  while ivar(scene, :@choice_index) != want && guard > 0
    press(vn, RGSS::Input::DOWN)
    guard -= 1
  end
  press(vn, RGSS::Input::C)
end

# One playthrough from a fresh boot. Returns [ending, frames, picks,
# statements, exception or nil].
def play_once(game, offset, log)
  saved = $stderr
  frame = 0
  picks = 0
  calls = 0
  # Calls per screen name, so one screen's picks do not shift another's.
  calls_of = Hash.new(0)
  total = []
  # The project dir is a scratch one whose game/ links the SDK's, so the
  # autosave and seen-lines files are not written into the SDK.
  Dir.mktmpdir do |tmp|
    File.symlink(File.expand_path(game), File.join(tmp, "game"))
    Object.send(:remove_const, :GAME_DIR) if Object.const_defined?(:GAME_DIR)
    Object.const_set(:GAME_DIR, tmp)
    played = false
    begin
      $stderr = log
      vn = RenpyVN.new(nil)
      total = ivar(vn, :@stmts)
      while frame < FRAMES
        frame += 1
        scene = ivar(vn, :@scene)
        if scene.is_a?(RenpyVN::PlayScene)
          played = true
          if ivar(scene, :@choices_win)
            rows = ivar(scene, :@choice_rows)
            m = picks - calls
            want = m < 8 ? (offset >> m) % 2 : m + offset
            pick(vn, scene, rows.empty? ? 0 : want % rows.size)
            picks += 1
            next
          end
          view = ivar(scene, :@screen_call)
          # A called screen's buttons cycle on that screen's own count, so a
          # screen the game keeps returning to (a chapter list) offers each in
          # turn.
          if view && ivar(scene, :@prefs).nil? && !view.active.empty?
            ((offset + calls_of[view.name]) % view.active.size).times { press(vn, RGSS::Input::DOWN) }
            calls_of[view.name] += 1
            press(vn, RGSS::Input::C)
            picks += 1
            calls += 1
            next
          end
          # A called screen's displayable object (a minigame) gets clicks.
          if view && view.cdd?
            RGSS::Input.mouse_down = true
            vn.main_loop
            RGSS::Input.mouse_down = false
            vn.main_loop
            next
          end
        elsif played
          return ["back at the title", frame, picks, total, nil]
        end
        press(vn, RGSS::Input::C)
      end
    rescue StandardError, SystemStackError, NotImplementedError => e
      return ["exception", frame, picks, total, e]
    ensure
      $stderr = saved
    end
  end
  ["frame cap", frame, picks, total, nil]
end

# Every run of one game; false on an exception.
def play(sdk, name)
  game = File.join(sdk, name, "game")
  unless File.directory?(game)
    puts "== #{name}: skipped: no #{game}"
    return true
  end
  puts "== #{name}"
  ok = true
  log = StringIO.new
  $sdk_reached = {}
  total = []
  RUNS.times do |r|
    ending, frame, picks, total, e = play_once(game, r, log)
    puts "  run #{r}: #{ending} (#{frame} frames, #{picks} menu picks), reached so far #{$sdk_reached.size}"
    next if e.nil?
    ok = false
    puts "  EXCEPTION #{e.class}: #{e.message}"
    e.backtrace.first(25).each { |l| puts "    #{l}" }
  end
  File.write("#{LOG_PATH}.#{name}", log.string) if LOG_PATH
  puts "  statements reached: #{$sdk_reached.size} / #{total.size}"
  says = total.each_index.select { |k| total[k].kind == :say }
  puts "  say statements reached: #{says.count { |k| $sdk_reached[k] }} / #{says.size}"
  # Unreached says by the label above them: where the playthroughs stop.
  missed = Hash.new(0)
  label = "(before any label)"
  total.each_with_index do |s, k|
    label = s.text if s.kind == :label
    missed[label] += 1 if s.kind == :say && !$sdk_reached[k]
  end
  top = missed.sort_by { |l, n| [-n, l] }.first(12).map { |l, n| "#{l} #{n}" }
  puts "  unreached says by label: #{top.join(', ')}" unless top.empty?
  gaps = Hash.new(0)
  log.string.each_line do |l|
    l = l.chomp
    gaps[l] += 1 if l =~ GAP && l !~ NOT_GAP
  end
  puts "  distinct gap lines: #{gaps.size}"
  gaps.sort_by { |l, n| [-n, l] }.each { |l, n| puts format("  %5d  %s", n, l) }
  ok
end

ok = true
games.each { |g| ok = false unless play(sdk, g) }
exit(ok ? 0 : 1)
