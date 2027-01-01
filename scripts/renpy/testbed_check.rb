#!/usr/bin/env ruby
# encoding: UTF-8
#
# Smoke-test the Ren'Py script parser against a real Ren'Py-shaped project.
#
# The parser (mruby-renpy/mrblib/script.rb) is written in the mruby/CRuby
# common subset, so this harness loads that exact source under CRuby and
# parses every game/**/*.rpy of the project, the way
# scripts/rpgu2u/testbed_check.rb does for the U2U data layer.
#
# Usage:
#   ruby scripts/renpy/testbed_check.rb [PROJECT_DIR ...]
# With no arguments it scans ./data for directories that hold game/**/*.rpy.
# Exits non-zero if any file fails to parse, a .rpyc fails to load, or the
# start label is missing.

# mruby strings are UTF-8 whatever the locale.
Encoding.default_external = Encoding::UTF_8

mrblib = File.expand_path('../../mruby-renpy/mrblib', __dir__)
load File.join(mrblib, 'script.rb')
load File.join(mrblib, 'atl.rb')
load File.join(mrblib, 'stage.rb')
load File.join(mrblib, 'expr.rb')
load File.join(mrblib, 'archive.rb')
load File.join(mrblib, 'rpyc.rb')
load File.join(mrblib, 'image.rb')
load File.join(mrblib, 'layer.rb')
# screen.rb's parser runs at parse time; its PlayScene part is reopened
# again by runtime.rb below.
load File.join(mrblib, 'screen.rb')
load File.join(mrblib, 'style.rb')
load File.join(mrblib, 'statement.rb')
load File.join(mrblib, 'pylib.rb')
load File.join(mrblib, 'stdlib.rb')
load File.join(mrblib, 'saves.rb')
load File.join(mrblib, 'gallery.rb')
load File.join(mrblib, 'drag.rb')
load File.join(mrblib, 'model.rb')
load File.join(mrblib, 'displayable.rb')

# The game build gets zlib from mruby-rgss's native RGSS.zlib_inflate; under
# CRuby the stdlib stands in, the same method name so archive.rb is the code
# actually exercised (the scripts/wolf/testbed_check.rb pattern).
require 'zlib'
require_relative 'rpa_writer'
module RGSS
  def self.zlib_inflate(s)
    Zlib::Inflate.inflate(s)
  end
end

class Checker
  def initialize
    @errors = 0
    @stmts = 0
  end

  attr_reader :errors

  def fail(msg)
    @errors += 1
    warn "  FAIL #{msg}"
  end

  def check_project(dir)
    puts "== #{dir}"
    unless Renpy::Project.project?(dir)
      fail "#{dir}: no game/**/*.rpy found"
      return
    end
    project = Renpy::Project.new(dir)
    @stmts += project.stmts.size
    fail "#{dir}: no start label" if project.labels["start"].nil?
    fail "#{dir}: empty title" if project.title.strip.empty?
    w, h = project.screen_size
    fail "#{dir}: screen #{w}x#{h}" unless w > 0 && h > 0
    project.compiled.each { |e| puts "  note: #{e} loaded from compiled AST" }
    project.compiled_failed.each { |e, msg| fail "#{e}: #{msg}" }
    project.rpa_files.each { |e| puts "  note: game/#{e} is an archive (.rpa)" }
    kinds = Hash.new(0)
    project.stmts.each { |s| kinds[s.kind] += 1 }
    puts "  ok: #{project.stmts.size} statements, kinds=#{kinds.sort.to_h.inspect}"
    project.unknowns.each { |name, ln, line| puts "  unknown: #{name}:#{ln}: #{line}" }
    check_images(project, dir)
    check_speakers(project, dir)
    check_screens(project)
  rescue Renpy::Error, SystemCallError => e
    fail "#{dir}: #{e.class}: #{e.message}"
  end

  # Screens parse into trees; a called or shown screen no .rpy defines is a
  # note (it may come from a compiled script, which keeps screens unknown).
  def check_screens(project)
    return if project.screens.empty?
    puts "  screens: #{project.screens.keys.sort.join(' ')}"
    project.screens.each_value do |sc|
      puts "  note: screen #{sc.name} ignores #{sc.ignored.join(', ')}" unless sc.ignored.empty?
    end
    project.stmts.each do |s|
      next unless %i[call_screen show_screen].include?(s.kind) && !project.screens.key?(s.text)
      puts "  note: #{s.kind} #{s.text}: no such screen"
    end
  end

  # Every say's speaker resolves through Renpy.speaker, as the runtime does;
  # a bare word that is neither defined nor built in is printed as a note,
  # since the runtime then shows the variable name itself.
  def check_speakers(project, dir)
    seen = {}
    project.stmts.each do |s|
      next unless s.kind == :say && !s.who.nil? && s.who != "extend" && !seen.key?(s.who)
      ch = Renpy.speaker(project.defines, s.who)
      seen[s.who] = ch
      fail "#{dir}: speaker #{s.who} kind #{ch[:kind].inspect}" unless %w[adv nvl centered].include?(ch[:kind])
      known = project.defines.key?(s.who) || Renpy::BUILTIN_SPEAKERS.key?(s.who) || s.who.start_with?('"', "'")
      puts "  note: speaker #{s.who} is not a Character define" unless known
    end
    puts "  speakers: #{seen.map { |w, ch| "#{w}=#{ch[:name].inspect}/#{ch[:kind]}" }.join(' ')}" unless seen.empty?
  end

  # Image resolution without rendering: every scene/show name must resolve
  # through an image statement or the images/ tree, so a renamed file or a
  # misspelled name fails here instead of drawing a stale background.
  # Property clauses (at/behind/with/...) are stripped first, the same way
  # the runtime resolves them.
  def check_images(project, dir)
    project.stmts.each do |s|
      next unless s.kind == :scene || s.kind == :show
      next if s.text.nil? || s.text.strip.empty?
      name, tag = Renpy.show_parts(s.text)
      next if name.empty?
      spec = Renpy.image_spec(project, name)
      if spec.nil? && s.kind == :show && Renpy.image_names(project).any? { |n| n.start_with?("#{tag} ") }
        # Attributes resolve against what the tag shows or remembers then.
        puts "  note: show #{name} resolves by attributes at run time"
      elsif spec.nil?
        fail "#{dir}: #{s.kind} #{s.text.strip.inspect} resolves to nothing"
      else
        bad = Renpy.image_unsupported(spec)
        puts "  note: image #{name}: #{bad} not supported" unless bad.nil?
        puts "  image: #{name} -> #{Renpy.describe_image(spec)}"
      end
    end
  end
end

# The statement path (image <name> = <file>) is not exercised by the sample
# bed, whose scenes resolve through the images/ tree: the committed fixture
# covers a statement-defined image, a tree image and a miss each.
FIXTURE_DIR = File.expand_path('fixtures/stmt-image', __dir__)
fixture = Renpy::Project.new(FIXTURE_DIR)
fixture_errors = []
fixture_errors.push "statement image unresolved" unless Renpy.resolve_image(fixture, "logo title") == "game/art/logo.png"
fixture_errors.push "tree image unresolved" unless Renpy.resolve_image(fixture, "sign") == "game/images/sign.png"
fixture_errors.push "miss should be nil" unless Renpy.resolve_image(fixture, "no such image").nil?
if fixture_errors.empty?
  puts "== #{FIXTURE_DIR}"
  puts "  ok: statement, tree and miss paths resolve as expected"
else
  fixture_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# A tree with no .rpy at all and nothing loadable: a .rpyc that is not a zlib
# stream and a file that is not an archive. Both are logged and left out, so
# there is no statement to run and the boot refuses the tree.
REFUSAL_DIR = File.expand_path('fixtures/refusals', __dir__)
refusal = Renpy::Project.new(REFUSAL_DIR)
refusal_errors = []
refusal_errors.push "rpyc-only tree not recognised" unless Renpy::Project.project?(REFUSAL_DIR)
refusal_errors.push "refusal tree should have no statements" unless refusal.stmts.empty?
refusal_errors.push "rpyc not flagged" unless refusal.rpyc_only == ["only.rpyc"]
refusal_errors.push "bad rpyc not recorded" unless refusal.compiled_failed.map(&:first) == ["game/only.rpyc"]
refusal_errors.push "rpa not flagged" unless refusal.rpa_files == ["pack.rpa"]
if refusal_errors.empty?
  puts "== #{REFUSAL_DIR}"
  puts "  ok: compiled-only tree flagged, nothing to run"
else
  refusal_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# Compiled scripts (scripts/renpy/gen_rpyc_fixture.rb wrote them, byte for
# byte as Python's pickle/zlib does, over renpy.ast-shaped classes): an RPC2 file at the highest
# protocol, a legacy bare-zlib protocol-2 file, one inside an .rpa, and a
# .rpyc its .rpy must shadow. The translated list must match what the .rpy
# parser gives for the same source.
RPYC_DIR = File.expand_path('fixtures/rpyc', __dir__)
rpyc = Renpy::Project.new(RPYC_DIR)
rpyc_errors = []
want_compiled = ["game/scripts.rpa:archived.rpyc", "game/legacy.rpyc", "game/script.rpyc"]
rpyc_errors.push "compiled #{rpyc.compiled.inspect}" unless rpyc.compiled == want_compiled
rpyc_errors.push "failed #{rpyc.compiled_failed.inspect}" unless rpyc.compiled_failed.empty?
start = rpyc.labels["start"]
after = rpyc.labels["after"]
if start.nil? || after.nil?
  rpyc_errors.push "labels #{rpyc.labels.keys.inspect}"
else
  got = rpyc.stmts[start...after].map { |s| [s.kind, s.indent - rpyc.stmts[start].indent, s.text, s.who] }
  want = [
    [:label, 0, "start", nil], [:scene, 4, "bg room", nil], [:show, 4, "eileen happy at left", nil],
    [:show, 4, "eileen happy with dissolve", nil], [:say, 4, "Compiled hello.", "e"],
    [:say, 4, "Narrated line.", nil], [:assign, 4, "count", "count + (1)"], [:nvl, 4, "clear", nil],
    [:pause, 4, "0.5", nil], [:window, 4, "hide", nil], [:play, 4, 'sound "audio/beep.wav"', "sound"],
    [:show_screen, 4, "hud", nil], [:call, 4, "legacy", nil], [:menu, 4, nil, nil],
    [:say, 8, "Pick one.", nil], [:choice, 8, "Go left", nil], [:say, 12, "You went left.", "e"],
    [:jump, 12, "after", nil], [:choice, 8, "Go right", "flag"], [:say, 12, "You went right.", "e"],
    [:if, 4, "count > 1", nil], [:say, 8, "Big count.", "e"], [:else, 4, nil, nil],
    [:say, 8, "Small count.", "e"], [:while, 4, "count < 3", nil],
    [:assign, 8, "count", "count + (1)"], [:jump, 4, "after", nil]
  ]
  got.zip(want).each_with_index do |(g, w), i|
    rpyc_errors.push "start[#{i}] #{g.inspect}, want #{w.inspect}" unless g == w
  end
  rpyc_errors.push "start has #{got.size} stmts, want #{want.size}" unless got.size == want.size
end
rpyc_errors.push "defines #{rpyc.defines.inspect}" unless rpyc.defines == { "e" => 'Character("Eileen")' }
rpyc_errors.push "images #{rpyc.images.inspect}" unless rpyc.images == { "bg room" => "bg.png" }
rpyc_errors.push "defaults #{rpyc.defaults.inspect}" unless rpyc.defaults == { "seen" => "False" }
shadow = rpyc.stmts[rpyc.labels["shadow"].to_i + 1]
rpyc_errors.push "shadow .rpy did not win" unless shadow && shadow.text == "from the rpy"
legacy = rpyc.stmts[rpyc.labels["legacy"].to_i + 1]
rpyc_errors.push "legacy say" unless legacy && legacy.kind == :say && legacy.text == "From a legacy rpyc."
init_py = rpyc.stmts.select { |s| s.kind == :python_line && s.indent.zero? }.map(&:text)
rpyc_errors.push "init python #{init_py.inspect}" unless init_py == ["init python:"]
rpyc_errors.push "unknowns #{rpyc.unknowns.inspect}" unless rpyc.unknowns.empty?
# The compiled transform, show block and screen read as their source does.
atl_src = Renpy::Script.parse("transform slide:\n    xalign 0.0\n    linear 0.5 xalign 1.0\n    repeat 2\n" \
                              "show eileen happy:\n    ease 0.5 xalign 0.25\n    slide\n" \
                              "screen hud():\n    vbox xalign 0.5:\n        text \"Compiled HUD\" size 20\n" \
                              "        if seen:\n            textbutton \"Back\" action Return()\n", "src.rpy")
rpyc_errors.push "transform slide #{rpyc.transforms['slide'].inspect}" unless
  !atl_src.transforms["slide"].empty? && rpyc.transforms["slide"] == atl_src.transforms["slide"]
shown = rpyc.stmts.find { |s| s.kind == :show && !s.who.nil? }
rpyc_errors.push "show block #{shown.inspect}" unless
  shown && shown.who == "game/script.rpyc:35" && rpyc.transforms[shown.who] == atl_src.transforms["src.rpy:5"]
shape = lambda { |n| [n.kind, n.arg, n.props, n.children.map { |c| shape.call(c) }] }
hud = rpyc.screens["hud"]
rpyc_errors.push "screen hud #{hud.inspect}" unless
  hud && hud.ignored.empty? && shape.call(hud.root) == shape.call(atl_src.screens["hud"].root)
begin
  Renpy::Compiled.load("RENPY RPC2" + [2, 0, 0, 0, 0, 0].pack("V*"), "noslot.rpyc")
  rpyc_errors.push "missing slot 1 not refused"
rescue Renpy::Error => e
  rpyc_errors.push "slot refusal message #{e.message}" unless e.message.start_with?("noslot.rpyc:")
end
if rpyc_errors.empty?
  puts "== #{RPYC_DIR}"
  puts "  ok: RPC2, legacy and archived .rpyc translated; .rpy shadows .rpyc"
else
  rpyc_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# .rpyc compiled by real Ren'Py SDKs (scripts/renpy/gen_rpyc_real.bash), loose
# and, for 8.5.2, inside an .rpa written by Ren'Py's own archiver, must
# read as the .rpy parse of the same source. KNOWN lists the statements on
# which the two sides differ, as [side, kind, indent, text, who]: where the
# .rpy parser logs a line it does not read but the compiled tree is
# explicit (show clause order).
REAL_DIR = File.expand_path('fixtures/rpyc-real', __dir__)
# A frozen copy of the sample, so editing data/renpy-sample needs no SDK rerun.
REAL_SOURCES = ["#{REAL_DIR}/src/sample", "#{REAL_DIR}/src"].freeze
REAL_KNOWN = {
  "more" => [
    [:src, :show, 4, "expression \"images/bg room.png\" as y_bg behind eileen onlayer master zorder 2", nil],
    [:cmp, :show, 4, "expression \"images/bg room.png\" as y_bg onlayer master zorder 2 behind eileen", nil],
    [:src, :show, 4, "eileen happy at left, y_more as y_e", nil], [:cmp, :show, 4, "eileen happy as y_e at left, y_more", nil],
    [:src, :unknown, 8, "\"One\" (x=1):", nil], [:cmp, :unknown, 8, "\"One\" (x=1): arguments not read", nil],
    [:cmp, :choice, 8, "One", nil]
  ]
}.freeze

# The statements only one side has, by longest common subsequence.
def real_only(a, b)
  t = Array.new(a.size + 1) { Array.new(b.size + 1, 0) }
  (a.size - 1).downto(0) do |i|
    (b.size - 1).downto(0) do |j|
      t[i][j] = a[i] == b[j] ? t[i + 1][j + 1] + 1 : [t[i + 1][j], t[i][j + 1]].max
    end
  end
  out = []
  i = j = 0
  while i < a.size || j < b.size
    if i < a.size && j < b.size && a[i] == b[j]
      i += 1
      j += 1
    elsif j < b.size && (i == a.size || t[i][j + 1] >= t[i + 1][j])
      out.push([:cmp] + b[j])
      j += 1
    else
      out.push([:src] + a[i])
      i += 1
    end
  end
  out
end

real_errors = []
real_shape = lambda { |n| [n.kind, n.arg, n.props, n.children.map { |c| real_shape.call(c) }] }
Dir.children(REAL_DIR).reject { |v| v == "src" }.sort.each do |version|
  dir = "#{REAL_DIR}/#{version}"
  proj = Renpy::Project.new(dir)
  real_errors.push "#{version}: failed #{proj.compiled_failed.inspect}" unless proj.compiled_failed.empty?
  real_errors.push "#{version}: no start label" if proj.labels["start"].nil?
  compiled = {}
  Dir.glob("#{dir}/game/*.rpyc").each { |f| compiled[File.basename(f, ".rpyc")] = File.binread(f) }
  Dir.glob("#{dir}/game/*.rpa").each do |f|
    arc = Renpy::Archive.open(f)
    arc.entries.keys.each { |m| compiled[File.basename(m, ".rpyc")] = arc.read(m) }
  end
  known_seen = 0
  compiled.keys.sort.each do |base|
    src_path = REAL_SOURCES.map { |d| "#{d}/#{base}.rpy" }.find { |p| File.exist?(p) }
    src = Renpy::Script.parse(File.read(src_path), "#{base}.rpy")
    cmp = Renpy::Compiled.load(compiled[base], "#{base}.rpyc")
    # A show block's transform key names its own file.
    row = lambda do |s|
      r = [s.kind, s.indent, s.text, s.who.is_a?(String) ? s.who.sub(/\.rpyc:(\d+)\z/, ".rpy:\\1") : s.who]
      # A say's attributes and with clause, only where it has them.
      s.attrs.nil? ? r : r + [s.attrs]
    end
    only = real_only(src.stmts.map(&row), cmp.stmts.map(&row))
    known = REAL_KNOWN.fetch(base, [])
    known_seen += (only & known).size
    real_errors.push "#{version}/#{base}: differs #{(only - known).inspect}" unless (only - known).empty?
    real_errors.push "#{version}/#{base}: known difference gone #{(known - only).inspect}" unless (known - only).empty?
    # inspect: style properties must also keep their statement order.
    %i[defines defaults images styles layered].each do |m|
      real_errors.push "#{version}/#{base}: #{m} #{cmp.send(m).inspect}" unless cmp.send(m).inspect == src.send(m).inspect
    end
    src.transforms.each do |k, v|
      got = cmp.transforms[k.sub(".rpy:", ".rpyc:")]
      real_errors.push "#{version}/#{base}: transform #{k} #{got.inspect}" unless got == v
    end
    src.screens.each do |k, v|
      c = cmp.screens[k]
      next if c && real_shape.call(c.root) == real_shape.call(v.root) && c.params == v.params && c.ignored == v.ignored
      real_errors.push "#{version}/#{base}: screen #{k} #{c && real_shape.call(c.root).inspect}"
    end
    real_errors.push "#{version}/#{base}: screens #{cmp.screens.keys}" unless cmp.screens.keys.sort == src.screens.keys.sort
  end
  puts "== #{dir}"
  puts "  note: #{compiled.keys.sort.join(' ')} compiled; #{known_seen} known statement differences (REAL_KNOWN)"
end
if real_errors.empty?
  puts "  ok: real Ren'Py .rpyc read as their .rpy sources"
else
  real_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# Save slots: a temp project with a written manual slot and an autosave
# pointing past the says, so labels cover a say line, a non-say pc and an
# empty slot, and the parser round-trips call/shown entries.
require 'tmpdir'
require 'fileutils'

Dir.mktmpdir do |dir|
  game = "#{dir}/game"
  %w[cache saves .hidden].each do |sub|
    FileUtils.mkdir_p("#{game}/#{sub}")
    File.write("#{game}/#{sub}/ignored.rpy", "label ignored:\n    return\n")
  end
  FileUtils.mkdir_p("#{game}/tl/french")
  File.write("#{game}/tl/french/common.rpy", "translate french strings:\n    old \"a\"\n    new \"b\"\n")
  abort "ignored folders detected as scripts" if Renpy::Project.project?(dir)
  FileUtils.mkdir_p("#{game}/scripts/labels")
  File.write("#{game}/scripts/labels/start.rpy", "label start:\n    call quiz\n")
  File.write("#{game}/scripts/labels/start.rpyc", "shadowed")
  FileUtils.cp("#{RPYC_DIR}/game/legacy.rpyc", "#{game}/scripts/legacy.rpyc")
  File.write("#{game}/scripts/quiz.rpy", "label quiz:\n    return\n")
  abort "nested project missed" unless Renpy::Project.project?(dir)
  nested = Renpy::Project.new(dir)
  abort "wrong nested labels" unless nested.labels.key?("start") && nested.labels.key?("quiz") && !nested.labels.key?("ignored")
  abort "tl/french not read" unless nested.tl_strings == { "french" => { "a" => "b" } } && nested.languages == ["french"]
  abort "nested .rpyc precedence" unless nested.compiled == ["game/scripts/legacy.rpyc"] && nested.compiled_failed.empty?
  puts "  ok: nested source and compiled scripts, source precedence and ignored folders"
end

Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", "define e = Character(\"Eileen\")\nlabel start:\n    e \"Hello\"\n    \"Narr\"\n    return\n")
  Dir.mkdir("#{tmp}/save")
  File.write(Renpy.slot_path(tmp, 2), "pc=3\ncall=7\nbg=game/bg.png\nshown=eileen:game/e.png\nat=eileen:left\nvar=name:'a:b'\n")
  # Written before positions were saved: no at= lines.
  File.write(Renpy.slot_path(tmp, 3), "pc=2\nshown=eileen:game/e.png\n")
  File.write(Renpy.slot_path(tmp, Renpy::AUTO_SLOT), "pc=4\n")
  proj = Renpy::Project.new(tmp)
  save_errors = []
  st = Renpy.parse_save(tmp, 2)
  save_errors.push "slot 2 parse: #{st.inspect}" unless st && st["pc"] == "3" && st["call"] == [7] &&
                                                       st["bg"] == "game/bg.png" && st["shown"] == [["eileen", "game/e.png"]] &&
                                                       st["at"] == [["eileen", "left"]] && st["vars"] == [["name", "'a:b'"]]
  old = Renpy.parse_save(tmp, 3)
  save_errors.push "pre-position slot parse: #{old.inspect}" unless old && old["at"] == [] && old["shown"].size == 1
  { 1 => "Auto: pc 4", 2 => "Slot 2: Narr", 3 => "Slot 3: Eileen: Hello", 4 => "Slot 4: empty" }.each do |slot, want|
    got = Renpy.slot_label(proj, slot)
    save_errors.push "slot #{slot} label #{got.inspect}, want #{want.inspect}" unless got == want
  end
  save_errors.push "empty slot should parse nil" unless Renpy.parse_save(tmp, 4).nil?
  if save_errors.empty?
    puts "== save slots"
    puts "  ok: parse, labels and empty slot"
  else
    save_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Layout helpers the runtime draws with: built-in transform placement, the
# `at` clause, and word wrap with a fake fixed-pitch measure (10 px a char,
# so widths are exact) over Latin, CJK and styled text.
layout_errors = []
{
  "default" => [628, 688], "left" => [0, 688], "right" => [1256, 688],
  "truecenter" => [628, 344], "topright" => [1256, 0],
  "offscreenleft" => [-24, 688], "offscreenright" => [1280, 688],
}.each do |t, want|
  got = Renpy.place(t, 24, 32, 1280, 720)
  layout_errors.push "place #{t}: #{got.inspect}, want #{want.inspect}" unless got == want
end
layout_errors.push "unknown transform placed" unless Renpy.place("sideways", 24, 32, 1280, 720).nil?
layout_errors.push "show_at" unless Renpy.show_at("eileen happy at right with dissolve") == ["right"] &&
                                    Renpy.show_at("eileen happy").empty?
measure = lambda { |s, _st| s.size * 10 }
texts = lambda { |rows| rows.map { |r| r.map { |run| run[0] }.join } }
got = texts.call(Renpy.wrap_segments([["the quick brown fox", {}]], 100, measure))
layout_errors.push "latin wrap #{got.inspect}" unless got == ["the quick ", "brown fox"]
got = texts.call(Renpy.wrap_segments([["今日はいい天気ですね", {}]], 40, measure))
layout_errors.push "cjk wrap #{got.inspect}" unless got == ["今日はい", "い天気で", "すね"]
got = texts.call(Renpy.wrap_segments([["Hi 今日は\nok", {}]], 50, measure))
layout_errors.push "mixed wrap #{got.inspect}" unless got == ["Hi 今日", "は", "ok"]
segs = Renpy.expand_text("plain {b}bold words{/b} tail{w}")
runs = segs.select { |sg| sg[1].is_a?(Hash) }
rows = Renpy.wrap_segments(runs, 120, measure)
want = [[["plain ", {}], ["bold ", { bold: true }]], [["words", { bold: true }], [" tail", {}]]]
layout_errors.push "styled wrap #{rows.inspect}" unless rows == want
got = Renpy.paginate([1, 2, 3, 4, 5], 2)
layout_errors.push "paginate #{got.inspect}" unless got == [[1, 2], [3, 4], [5]]
layout_errors.push "paginate fits" unless Renpy.paginate([1, 2], 2) == [[1, 2]] && Renpy.paginate([1, 2], 0) == [[1], [2]]
layout_errors.push "nvl fits" unless Renpy.nvl_page_start([30, 30, 30], 90).zero?
layout_errors.push "nvl clears" unless Renpy.nvl_page_start([30, 30, 58], 90) == 2
layout_errors.push "nvl lone line" unless Renpy.nvl_page_start([500], 90).zero?
if layout_errors.empty?
  puts "== layout"
  puts "  ok: transforms, at clause, Latin/CJK/styled wrap, say paging, NVL page clear"
else
  layout_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# The Python expression subset: values, operators, None-on-error, and the
# repr round trip the save format relies on.
require 'stringio'
def quietly
  saved = $stderr
  $stderr = StringIO.new
  yield
  $stderr.string
ensure
  $stderr = saved
end
store = { "n" => 3, "s" => "ab", "l" => [1, "x"], "f" => 1.5 }
expr_cases = {
  "1 + 2 * 3" => 7, "(1 + 2) * 3" => 9, "7 // 2" => 3, "-7 // 2" => -4, "-7 % 3" => 2,
  "7 / 2" => 3.5, "n * 2 - 1" => 5, "f + 1" => 2.5, "s + 'c'" => "abc", "s * 2" => "abab",
  "1 < n <= 3" => true, "n == 3 and s" => "ab", "0 or None" => nil, "not n" => false,
  "'a' in s" => true, "'x' in l" => true, "2 not in l" => true, "x is None" => nil,
  "persistent.seen is None" => true, "True + True" => 2, "n != 3.0" => false,
  "[1, 2] + [3]" => [1, 2, 3], "(1,)" => [1], "'it\\'s'" => "it's", "1e2" => 100.0,
  "0x1f" => 31, "-n" => -3, "+n" => 3, '"a" "b"' => "ab",
  "len(s) + len(l)" => 4, "str(n) + s" => "3ab", "int('-12')" => -12, "int(2.9)" => 2,
  "float('1.5')" => 1.5, "abs(-n)" => 3, "min(n, 2)" => 2, "max([1, 5, 2])" => 5,
  "round(2.5)" => 2, "round(3.5)" => 4, "round(f, 1)" => 1.5, "bool([])" => false,
  "l[-1]" => "x", "s[0] + s[1:]" => "ab", "l[:1]" => [1], "s[5:]" => "",
  "{'a': 1, 2: [n]}['a']" => 1, "{2: [n]}[2][0]" => 3, "'k' in {'k': 0}" => true,
  "s.upper()" => "AB", "l.index('x')" => 1, "renpy.random.randint(n, n)" => 3,
  "renpy.random.choice([s])" => "ab",
}
expr_errors = []
expr_cases.each do |src, want|
  got = nil
  quietly { got = Renpy::Expr.value(src, store) }
  expr_errors.push "#{src}: got #{got.inspect}, want #{want.inspect}" unless got == want && got.class == want.class
end
["1 / 0", "foo(1)", "n +", "s < 1", "x = 1", "l[2]", "n[0]", "len(n)", "int('x')", "renpy.pause(1)",
 "renpy.random.randint(2, 1)"].each do |src|
  got = :unset
  log = quietly { got = Renpy::Expr.value(src, store) }
  expr_errors.push "#{src}: should log and give None, got #{got.inspect}" unless got.nil? && log.include?("[RENPY] expr:")
end
[nil, true, false, 0, -12, 2.5, "q'\\\n", [1, ["a", nil]], { "k" => [1], 2 => nil }].each do |v|
  back = Renpy::Expr.value(Renpy::Expr.repr(v), {})
  expr_errors.push "repr round trip #{v.inspect} -> #{back.inspect}" unless back == v
end
{ "[n] and [[n]" => "3 and [n]", "\\[n]" => "\\[n]", "[s!u]" => "AB", "[l]" => "[1, 'x']",
  "[nope]" => "None", "[len(s)]" => "2" }.each do |src, want|
  got = nil
  quietly { got = Renpy.interpolate(src, store) }
  expr_errors.push "interpolate #{src.inspect}: got #{got.inspect}" unless got == want
end
if expr_errors.empty?
  puts "== expressions"
  puts "  ok: #{expr_cases.size} values, errors, repr round trip, interpolation"
else
  expr_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# The PlayScene interpreter itself, over RGSS stubs that draw nothing:
# if/elif/else and while block flow, choice conditions, assignments, `[var]`
# interpolation, and the store surviving a save slot round trip.
module RGSS
  class Stub
    def initialize(*_args); end

    def method_missing(name, *_args)
      %i[width height size].include?(name) ? 0 : self
    end

    def respond_to_missing?(*_args)
      true
    end

    def dispose
      @disposed = true
    end

    def disposed?
      @disposed == true
    end
  end

  # No video decoder, as in a build without one.
  def self.video_open(_path)
    nil
  end

  class Viewport < Stub; end
  class Sprite < Stub
    attr_accessor :x, :y, :z, :bitmap, :mirror
    attr_writer :opacity, :blend_type, :visible, :zoom_x, :zoom_y

    def opacity
      @opacity || 255
    end

    def zoom_x
      @zoom_x || 1.0
    end

    def zoom_y
      @zoom_y || 1.0
    end

    def blend_type
      @blend_type || 0
    end

    def visible
      @visible != false
    end
  end
  class Window < Stub; end
  class Bitmap < Stub; end
  class Rect < Stub; end
  class Color < Stub; end
  class Font < Stub
    class << self
      attr_accessor :default_path
    end

    def self.default_size
      22
    end
  end
  module Graphics
    def self.width
      1280
    end

    def self.height
      720
    end

    def self.snap_to_bitmap
      Bitmap.new
    end
  end
  module Input
    UP = 8
    DOWN = 2
    B = 12
    C = 13
    L = 20
    R = 21
    A = 22
    CTRL = 23
    LEFT = 4
    RIGHT = 6
    SHIFT = 16
    HOME = 30
    END_KEY = 31
    DELETE = 32
    @mouse_x = 0
    @mouse_y = 0
    @text = ""
    @scroll_y = 0
    class << self
      attr_accessor :key, :mouse_x, :mouse_y, :mouse_down, :text, :scroll_y
    end
    def self.mouse_pressed?
      @mouse_down == true
    end
    # A host that delivers typed text, so renpy.input opens its box.
    def self.text_host?
      true
    end
    def self.trigger?(k)
      @key == k
    end

    def self.press?(k)
      @key == k
    end

    def self.repeat?(_k)
      false
    end
  end
end
load File.join(mrblib, 'runtime.rb')
load File.join(mrblib, 'transition.rb')
load File.join(mrblib, 'controls.rb')
load File.join(mrblib, 'channel.rb')
load File.join(mrblib, 'audio.rb')
load File.join(mrblib, 'native_py.rb')
FLOW_SRC = <<~RPY
  define max = 3
  define c = Character("C")
  default n = 0
  default tag = ""
  default log = []
  init python:
      cap = max * 2
      if cap > 5:
          cap += 1
  label start:
      $ renpy.pause(1)
      $ log.append(len(tag) + cap)
      python:
          bonus = 0  # a comment
          if max > 2:
              bonus += 10
          elif max > 1:
              bonus = -1
          else:
              bonus = -2
          import socket
          with open('f') as fh:
              bonus = -3
      while n < max:
          $ n += 1
          if n == 2:
              "two [n]"
          elif n == 3:
              $ tag = tag + "c"
          else:
              call sub
      "after [n] [tag] [max(bonus, cap)]"
      menu:
          "Hidden" if n < max:
              "bad"
          "Shown [n]":
              "picked"
          "Third":
              "third"
      "end"
      return
  label sub:
      "other [n]"
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", FLOW_SRC)
  proj = Renpy::Project.new(tmp)
  flow_errors = []
  quit = false
  scene = nil
  press = lambda do |k|
    RGSS::Input.key = k
    scene.update
    RGSS::Input.key = nil
  end
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> { quit = true })
    # The first press ends the leading renpy.pause(1).
    7.times { press.call(RGSS::Input::C) }
  end
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  want = ["other 1", "two 2", "after 3 c 10", "picked", "end"]
  flow_errors.push "dialogue #{said.inspect}, want #{want.inspect}" unless said == want
  flow_errors.push "hidden choice not reported" unless log.include?("[RENPY-CHOICE] hidden: Hidden (if n < max)")
  skipped = log.lines.grep(/\[RENPY-PY\]/).map(&:chomp)
  want_skipped = ["[RENPY-PY] skipped: import socket (socket not provided)", "[RENPY-PY] skipped: with open('f') as fh: (open('f', 'r'): only the game's files, to read)"]
  flow_errors.push "python skips #{skipped.inspect}" unless skipped == want_skipped
  flow_errors.push "renpy.pause not run" unless log.include?("[RENPY-PAUSE] renpy.pause(1) 60 frames") &&
                                                 log.include?("[RENPY-PAUSE] confirmed at 0/60")
  flow_errors.push "init python logged as a var" if log.include?("[RENPY-VAR] cap")
  flow_errors.push "python block var not logged" unless log.include?("[RENPY-VAR] bonus = 10")
  flow_errors.push "while exit not logged" unless log.include?("[RENPY-WHILE] line 24: n < max -> false")
  flow_errors.push "script did not end" unless quit
  st = Renpy.parse_save(tmp, Renpy::AUTO_SLOT)
  vars = st.nil? ? nil : st["vars"].sort
  want_vars = [["bonus", "10"], ["log", "[7]"], ["n", "3"], ["tag", "'c'"]]
  flow_errors.push "saved vars #{vars.inspect}" unless vars == want_vars
  restored = nil
  quietly { restored = RenpyVN::PlayScene.new(proj, proj.stmts, 0, -> {}, st) }
  got = restored.instance_variable_get(:@store)
  flow_errors.push "define'd Character not a value #{got['c'].inspect}" unless got["c"].is_a?(Renpy::PyRef) && got["c"].src == "c"
  got = got.reject { |k, _v| k == "c" }
  want_store = {
    "config.overlay_screens" => [],
    "config.statement_callbacks" => [],
    "config.searchpath" => [],
    "config.savedir" => "saves",
    "config.keymap" => {},
    "config.lint_ignore_redefine" => [],
    "config.layers" => %w[master transient screens overlay],
    "config.tag_layer" => {},
    "config.lint_stats_callbacks" => [],
    "config.save_json_callbacks" => [],
    "config.renpy_base" => tmp,
    "renpy.session" => {},
    "max" => 3, "cap" => 7, "n" => 3, "tag" => "c", "log" => [7], "bonus" => 10
  }
  flow_errors.push "restored store #{got.inspect}" unless got == want_store
  if flow_errors.empty?
    puts "== interpreter flow"
    puts "  ok: if/elif/else, while, choice conditions, interpolation, python blocks, store save/restore"
  else
    flow_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Python statements past assignment: def/return with keywords, for/while
# with break/continue, subscript and tuple targets, imports, and persistent
# fields surviving into a second run through save/persistent (not a slot).
PY_SRC = <<~RPY
  default persistent.runs = 0
  init python:
      import random
      from random import choice
      def tally(items, bonus=0):
          total = bonus
          for n in items:
              if n % 2 == 0:
                  continue
              total += n
          return total
  label start:
      $ persistent.runs += 1
      python:
          def twice(x):
              return x * 2
          scores = {"a": 1}
          scores["b"] = tally(range(6), bonus=1)
          a, b = 1, 2
          a, b = b, a
          i = 0
          while True:
              i += 1
              if i >= 3:
                  break
          import socket
      "runs [persistent.runs] b [scores.get('b')] [a][b] [twice(i)] [choice('z')]"
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", PY_SRC)
  proj = Renpy::Project.new(tmp)
  py_errors = []
  logs = (1..2).map do
    quietly { RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  end
  [1, 2].each do |run|
    line = "[RENPY-DIALOGUE] runs #{run} b 10 21 6 z"
    py_errors.push "run #{run} dialogue: #{logs[run - 1].lines.grep(/DIALOGUE|RENPY\]/).inspect}" unless logs[run - 1].include?(line)
  end
  py_errors.push "persistent not saved" unless logs[0].include?("[RENPY-PERSISTENT] saved 1 field(s)")
  py_errors.push "persistent not loaded" unless logs[1].include?("[RENPY-PERSISTENT] loaded 1 field(s)")
  py_errors.push "import socket not skipped" unless logs[0].include?("[RENPY-PY] skipped: import socket (socket not provided)")
  py_errors.push "import random not accepted" unless logs[0].include?("[RENPY-PY] import random: provided by the subset")
  st = Renpy.parse_save(tmp, Renpy::AUTO_SLOT)
  names = st.nil? ? [] : st["vars"].map { |n, _| n }.sort
  py_errors.push "slot vars #{names.inspect}" unless names == %w[a b i scores]
  if py_errors.empty?
    puts "== python statements"
    puts "  ok: def/return/keywords, for/while/break/continue, subscript and tuple targets, imports, persistent"
  else
    py_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Python classes, lambdas, comprehensions and try/except through the
# interpreter: an init python class with a method, a runtime instance
# saved to the slot and rebuilt from it, and an exception caught by name.
CLASS_SRC = <<~RPY
  init python:
      class Counter(object):
          def __init__(self, start=0):
              self.n = start
          def bump(self, *steps):
              self.n += sum(steps) if steps else 1
              return self
      tally = Counter(1)
      evens = [x for x in range(7) if x % 2 == 0]
  label start:
      $ tally.bump(2, 3).bump()
      python:
          extra = Counter()
          pick = max(evens, key=lambda v: -v)
          try:
              miss = {"a": 1}["b"]
          except KeyError:
              miss = "none"
      "n [tally.n] pick [pick] miss [miss] [len(evens)]"
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", CLASS_SRC)
  proj = Renpy::Project.new(tmp)
  cls_errors = []
  log = quietly { RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  cls_errors.push "dialogue #{log.lines.grep(/DIALOGUE|RENPY\]/).inspect}" unless log.include?("[RENPY-DIALOGUE] n 7 pick 0 miss none 4")
  cls_errors.push "except not logged" unless log.include?("[RENPY-PY] except KeyError: 'b'")
  st = Renpy.parse_save(tmp, Renpy::AUTO_SLOT)
  names = st.nil? ? [] : st["vars"].map { |n, _| n }.sort
  cls_errors.push "slot vars #{names.inspect}" unless names == %w[extra miss pick]
  extra = st.nil? ? nil : st["vars"].find { |n, _| n == "extra" }
  cls_errors.push "object dump #{extra.inspect}" unless extra == ["extra", "__pyobj__('Counter', {'n': 0})"]
  loaded = nil
  quietly { loaded = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}, st) }
  obj = loaded.instance_variable_get(:@store)["extra"]
  cls_errors.push "object load #{obj.inspect}" unless obj.is_a?(Renpy::PyInstance) && obj.cls.name == "Counter" &&
                                                      obj.attrs["n"].zero?
  log = quietly { Renpy::Expr.load("__pyobj__('Gone', {})", {}) }
  cls_errors.push "missing class not logged" unless log.include?("[RENPY-PY] load: class Gone not defined")
  if cls_errors.empty?
    puts "== python classes"
    puts "  ok: class/method/*args, lambda, comprehension, try/except, objects saved and loaded"
  else
    cls_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Generators, exception classes as values and shared references through a
# save slot: two names holding one list (and an object holding itself) load
# back sharing it.
GEN_SRC = <<~RPY
  init python:
      def evens(limit):
          n = 0
          while n < limit:
              yield n
              n += 2
  label start:
      python:
          picks = list(evens(5))
          shelf = picks
          try:
              int("x")
          except Exception as err:
              kind = type(err).__name__
              caught = isinstance(err, ValueError)
          loop = {"tag": "l"}
          loop["self"] = loop
      "picks [picks] [kind] [caught] [next(evens(9), -1)]"
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", GEN_SRC)
  proj = Renpy::Project.new(tmp)
  gen_errors = []
  log = quietly { RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  gen_errors.push "dialogue #{log.lines.grep(/DIALOGUE|RENPY\]/).inspect}" unless log.include?("[RENPY-DIALOGUE] picks [0, 2, 4] ValueError True 0")
  st = Renpy.parse_save(tmp, Renpy::AUTO_SLOT)
  vars = st.nil? ? {} : st["vars"].to_h
  gen_errors.push "shared dump #{vars.inspect}" unless vars["picks"] == "__ref__(1, [0, 2, 4])" && vars["shelf"] == "__ref__(1)"
  loaded = nil
  quietly { loaded = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}, st) }
  got = loaded.instance_variable_get(:@store)
  gen_errors.push "shared load #{got.inspect}" unless got["picks"].equal?(got["shelf"]) && got["loop"]["self"].equal?(got["loop"])
  if gen_errors.empty?
    puts "== python generators and shared saves"
    puts "  ok: lazy generator, next(), isinstance on exception classes, shared references and cycles saved and loaded"
  else
    gen_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Label parameters bound per call and put back at return, call/jump
# expressions, a menu caption with a named menu, a kept translate block,
# and image definitions drawn (or refused) through the stubs.
CALLS_SRC = <<~RPY
  define e = Character("E", image="e")
  image bg black = Solid("#000")
  image pair = Composite((48, 32), (0, 0), "a.png", (24, 0), "bg black")
  image small = Transform("a.png", zoom=0.5, xalign=0.0)
  image side e = "a.png"
  image mov = Movie(play="x.webm")
  default name = "outer"
  default dest = "away"
  label start:
      scene bg black
      show pair
      show small
      show mov
      call greet("A")
      "back [name]"
      call greet(polite=False, name="B") from _back
      call expression "gr" + "eet" pass ("C")
      menu where:
          e "Pick?"
          "Go":
              jump expression dest
  translate french start_x:
      "Bonjour"
  label greet(name, polite=True):
      if polite:
          e "Hi [name]"
      else:
          "Yo [name]"
      return
  label away:
      "away [name]"
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", CALLS_SRC)
  proj = Renpy::Project.new(tmp)
  call_errors = []
  quit = false
  scene = nil
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> { quit = true })
    6.times do
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
    end
  end
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  want = ["E: Hi A", "back outer", "Yo B", "E: Hi C", "E: Pick?", "away outer"]
  call_errors.push "dialogue #{said.inspect}, want #{want.inspect}" unless said == want
  ["[RENPY-CALL] greet(\"A\")", "[RENPY-LABEL] greet(name='A', polite=True)",
   "[RENPY-LABEL] greet(name='B', polite=False)", "[RENPY-CALL] greet(\"C\")",
   "[RENPY-LABEL] return restores name, polite", "[RENPY-MENU] caption: Pick?",
   "[RENPY-IMAGE] bg black: solid #000", "[RENPY-BG] bg black -> image:bg black",
   "[RENPY-IMAGE] pair: composite 48x32 of game/a.png, solid #000", "[RENPY-SHOW] pair -> image:pair",
   "[RENPY-IMAGE] small: transform xalign=0.0 zoom=0.5 of game/a.png", "[RENPY-AT] small image align 0,y",
   "[RENPY-MOVIE] x.webm: no such file", "[RENPY-MOVIE] x.webm: not drawn", "[RENPY-SIDE] e -> side e"].each do |line|
    call_errors.push "log lacks #{line}" unless log.include?(line)
  end
  call_errors.push "script did not end" unless quit
  store = scene.instance_variable_get(:@store)
  call_errors.push "parameters not restored #{store.inspect}" unless store["name"] == "outer" && !store.key?("polite")
  call_errors.push "_back label" unless proj.labels.key?("_back") && proj.labels.key?("where")
  call_errors.push "unknowns #{proj.unknowns.inspect}" unless proj.unknowns.empty?
  call_errors.push "translation not kept" unless proj.translations["french"]["start_x"].map(&:text) == ["Bonjour"]
  # A non-file background saves by image name and is rebuilt at load.
  st = { "pc" => proj.labels["start"].to_s, "call" => [], "bg" => "image:bg black", "shown" => [["pair", "image:pair"]],
         "at" => [], "vars" => [] }
  log = quietly { RenpyVN::PlayScene.new(proj, proj.stmts, 0, -> {}, st) }
  call_errors.push "restore #{log.inspect}" unless log.include?("[RENPY-RESTORE]") && !log.include?("restore bg failed") &&
                                                   !log.include?("restore sprite pair failed")
  if call_errors.empty?
    puts "== labels, calls and images"
    puts "  ok: label parameters, call/jump expressions, menu caption, translate block, image definitions"
  else
    call_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# A say taller than the half-screen window cap pages: each confirm shows the
# next page, and only the last one advances the script.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  rows = (1..13).map { |i| "r#{i}" }.join("\\n")
  File.write("#{tmp}/game/script.rpy", "label start:\n    \"#{rows}\"\n    \"after\"\n")
  proj = Renpy::Project.new(tmp)
  scene = nil
  steps = []
  [nil, RGSS::Input::C, RGSS::Input::C].each do |k|
    steps.push(quietly do
      if scene.nil?
        scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
      else
        RGSS::Input.key = k
        scene.update
        RGSS::Input.key = nil
      end
    end)
  end
  page_errors = []
  page_errors.push "first page #{steps[0].inspect}" unless steps[0].include?("[RENPY-OVERFLOW] page 1/2")
  page_errors.push "second page #{steps[1].inspect}" unless steps[1].include?("[RENPY-OVERFLOW] page 2/2") &&
                                                           !steps[1].include?("after")
  page_errors.push "no advance #{steps[2].inspect}" unless steps[2].include?("[RENPY-DIALOGUE] after")
  if page_errors.empty?
    puts "== say paging"
    puts "  ok: overlong line paged, confirm advances after the last page"
  else
    page_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Dialogue pacing: timed and click pauses, {w}/{w=N}/{p} stages of one line,
# {nw} with extend's {fast}, `window show`, and unknown tags logged once.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    label start:
        pause 0.1
        "a{w}b{w=0.05}c{p}d"
        "x{nw}"
        extend " y"
        window show
        pause
        "{i}i{/i}{u}u{/u}{s}s{/s}{space=4}{space=2}{foo}z"
        window hide
        $ renpy.pause(delay=0.05)
        pause 0
        "end"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  quit = false
  shown = []
  press = lambda do
    RGSS::Input.key = RGSS::Input::C
    scene.update
    RGSS::Input.key = nil
  end
  staged = -> { shown.push(scene.instance_variable_get(:@say_shown).map(&:first).join) }
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> { quit = true })
    6.times { scene.update }
    staged.call
    press.call
    staged.call
    3.times { scene.update }
    staged.call
    press.call
    staged.call
    press.call
    staged.call
    press.call
    shown.push(scene.instance_variable_get(:@window_mode))
    5.times { scene.update }
    press.call
    press.call
    3.times { scene.update }
    press.call
  end
  pace_errors = []
  want = ["[RENPY-PAUSE] 0.1 6 frames", "[RENPY-PAUSE] done at 6/6", "[RENPY-TEXT] wait",
          "[RENPY-DIALOGUE] a{w}b{w=0.05}c{p}d", "[RENPY-TEXT] wait 3 frames", "[RENPY-TEXT] page",
          "[RENPY-TEXT] nowait", "[RENPY-DIALOGUE] x{nw}", "[RENPY-DIALOGUE] x{nw} y",
          "[RENPY-WINDOW] show", "[RENPY-PAUSE] click until confirm", "[RENPY-PAUSE] confirmed",
          "[RENPY-TEXT] unknown tag {foo} not drawn",
          "[RENPY-DIALOGUE] {i}i{/i}{u}u{/u}{s}s{/s}{space=4}{space=2}{foo}z", "[RENPY-WINDOW] hide",
          "[RENPY-PAUSE] renpy.pause(delay=0.05) 3 frames", "[RENPY-PAUSE] done at 3/3",
          "[RENPY-PAUSE] 0 (instant)", "[RENPY-DIALOGUE] end"]
  got = log.lines.map(&:chomp).select { |l| l.match?(/\A\[RENPY-(PAUSE|TEXT|DIALOGUE|WINDOW)\]/) }
  pace_errors.push "pacing run #{got.inspect}" unless got == want
  pace_errors.push "stages shown #{shown.inspect}" unless shown == ["a", "ab", "abc", "abc\nd", "x y", "show"]
  pace_errors.push "script did not end" unless quit
  if pace_errors.empty?
    puts "== dialogue pacing"
    puts "  ok: pause/renpy.pause timed and by confirm, {w}/{p} stages, {nw}+extend, window, unknown tags"
  else
    pace_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Player controls (controls.rb): rollback restores the line, vars and
# sprites before the current one, history lists the shown lines, a held
# skip key and auto-forward advance without confirm.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  Dir.mkdir("#{tmp}/game/images")
  File.write("#{tmp}/game/images/eileen.png", "")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define e = Character("Eileen")
    default n = 0
    label start:
        "one [n]"
        show eileen
        $ n += 1
        e "two [n]"
        $ n += 5
        "three [n]"
        menu:
            "Pick":
                "picked"
        "end"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  press = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
    end
  end
  said = ->(log) { log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") } }
  store = -> { scene.instance_variable_get(:@store) }
  history = -> { scene.instance_variable_get(:@history).map { |h| h[2] } }
  ctl_errors = []
  quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  press.call(RGSS::Input::C)
  press.call(RGSS::Input::C)
  log = press.call(RGSS::Input::L)
  ctl_errors.push "rollback 1 #{log.inspect}" unless said.call(log) == ["Eileen: two 1"] && log.include?("[RENPY-ROLLBACK]")
  ctl_errors.push "rollback 1 store n=#{store.call['n']}" unless store.call["n"] == 1
  ctl_errors.push "rollback 1 sprites" unless scene.instance_variable_get(:@shown).keys == ["eileen"]
  ctl_errors.push "rollback 1 history #{history.call.inspect}" unless history.call == ["one 0", "two 1"]
  log = press.call(RGSS::Input::L)
  ctl_errors.push "rollback 2 #{log.inspect}" unless said.call(log) == ["one 0"] && store.call["n"].zero? &&
                                                   scene.instance_variable_get(:@shown).empty?
  log = press.call(RGSS::Input::L)
  ctl_errors.push "rollback at start #{log.inspect}" unless log.include?("nothing earlier") && said.call(log).empty?
  press.call(RGSS::Input::C)
  press.call(RGSS::Input::C)
  log = press.call(RGSS::Input::C)
  ctl_errors.push "menu not reached" unless log.include?("[RENPY-CHOICE] 1 options")
  log = press.call(RGSS::Input::L)
  ctl_errors.push "rollback from menu #{log.inspect}" unless said.call(log) == ["three 6"] &&
                                                             scene.instance_variable_get(:@choices_win).nil?
  log = press.call(RGSS::Input::R)
  ctl_errors.push "history open #{log.inspect}" unless log.include?("[RENPY-HISTORY] lines 1-3 of 3")
  log = press.call(RGSS::Input::B)
  ctl_errors.push "history close #{log.inspect}" unless log.include?("[RENPY-HISTORY] closed") &&
                                                         scene.instance_variable_get(:@picker).nil?
  log = press.call(RGSS::Input::CTRL)
  ctl_errors.push "skip #{log.inspect}" unless log.include?("[RENPY-SKIP]") && log.include?("[RENPY-CHOICE] 1 options")
  log = press.call(RGSS::Input::C)
  ctl_errors.push "choice #{log.inspect}" unless said.call(log) == ["picked"]
  log = press.call(RGSS::Input::A)
  ctl_errors.push "auto toggle" unless log.include?("[RENPY-AUTO] on")
  wait = Renpy.auto_forward_frames("picked")
  log = quietly { (wait - 1).times { scene.update } }
  ctl_errors.push "auto too early" unless said.call(log).empty?
  log = quietly { scene.update }
  ctl_errors.push "auto forward #{log.inspect}" unless said.call(log) == ["end"]
  ctl_errors.push "afm frames #{wait}" unless wait == 111 && Renpy.auto_forward_frames("{b}picked{/b}") == 111
  if ctl_errors.empty?
    puts "== player controls"
    puts "  ok: rollback (line, vars, sprites, menu), history, skip, auto-forward"
  else
    ctl_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# The save picker saves at the line on screen (step has already moved the
# pc past it), so the slot loads back onto that line.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", "label start:\n    \"one\"\n    \"two\"\n    return\n")
  proj = Renpy::Project.new(tmp)
  scene = nil
  quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  [RGSS::Input::B, RGSS::Input::C].each do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
    end
  end
  want = proj.stmts.index { |st| st.kind == :say && st.text == "one" }
  got = Renpy.parse_save(tmp, Renpy::AUTO_SLOT + 1)
  if !got.nil? && got["pc"].to_i == want
    puts "== save picker"
    puts "  ok: a manual save keeps the line on screen"
  else
    warn "  FAIL save picker pc #{got && got['pc']}, want #{want}"
    exit 1
  end
end

# Rollback over runtime objects: an instance, a list mutated after the
# snapshot and a function defined during play come back as they were.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    init python:
        class Bag:
            def __init__(self): self.items = []
    default bag = None
    default seen = []
    label start:
        python:
            bag = Bag(); bag.items.append("key"); seen.append(1)
            def twice(n): return n * 2
        "one [len(bag.items)]"
        $ bag.items.append("map"); seen.append(2)
        "two [len(bag.items)] [twice(len(seen))]"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  obj_errors = []
  log = quietly do
    [RGSS::Input::C, RGSS::Input::L].each do |k|
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
    end
  end
  st = scene.instance_variable_get(:@store)
  bag = st["bag"]
  obj_errors.push "rollback log #{log.inspect}" unless log.include?("[RENPY-ROLLBACK]")
  obj_errors.push "bag #{Renpy::Expr.repr(bag)}" unless bag.is_a?(Renpy::PyInstance) && bag.attrs["items"] == ["key"] &&
                                                       bag.cls.equal?(st["Bag"])
  obj_errors.push "seen #{st['seen'].inspect}" unless st["seen"] == [1]
  obj_errors.push "twice #{st['twice'].inspect}" unless Renpy::Expr.value("twice(4)", st) == 8
  if obj_errors.empty?
    puts "== rollback of objects"
    puts "  ok: instance, mutated list and runtime function restored from deep copies"
  else
    obj_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Typewriter text (preferences.text_cps, {cps}, what_slow_cps): confirm
# shows the rest of a stage, a timed {w} and {nw} wait for the typing, skip
# and auto-forward. Then rollback restoring music, shown screens and
# label-parameter scopes, a save keeping those scopes across a load, and a
# side image that cannot load logged once.
module RGSS
  # Records each call as [name, args...]; pos is what bgm_pos reports.
  module Audio
    class << self
      attr_accessor :calls, :pos
    end
    @calls = []
    @pos = 0
    %i[bgm_play bgm_stop bgm_fade bgm_volume bgs_play bgs_stop bgs_fade se_play se_stop].each do |name|
      define_singleton_method(name) { |*args| @calls.push([name] + args) }
    end

    def self.bgm_pos
      @pos
    end

    # Slots play until chan_end says their sound is over.
    @chans = {}
    def self.chan_play(slot, *args)
      @calls.push([:chan_play, slot] + args)
      @chans[slot] = 0
      true
    end

    def self.chan_stop(slot)
      @calls.push([:chan_stop, slot])
      @chans.delete(slot)
    end

    def self.chan_end(slot)
      @chans.delete(slot)
    end

    def self.chan_pos(slot)
      @chans[slot] || -1
    end

    def self.chan_volume(slot, v)
      @calls.push([:chan_volume, slot, v])
    end

    def self.chan_pause(slot, on)
      @calls.push([:chan_pause, slot, on])
    end
  end
end
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define slow = Character("S", what_slow_cps=30)
    label start:
        "instant"
        "{cps=30}abcdef{/cps}{w}gh"
        "{cps=30}ab{w=0.05}{/cps}c"
        slow "xy{nw}"
        extend "z"
        $ preferences.text_cps = 60
        "auto"
        "skipped line"
        "end"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  key = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
    end
  end
  frames = ->(n) { quietly { n.times { scene.update } } }
  said = ->(log) { log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") } }
  shown = -> { scene.instance_variable_get(:@reveal_n) }
  stage = -> { scene.instance_variable_get(:@say_stage) }
  cps_errors = []
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  cps_errors.push "instant line typed #{log.inspect}" if log.include?("[RENPY-CPS]")
  log = key.call(RGSS::Input::C)
  cps_errors.push "typing not started #{log.inspect}" unless log.include?("[RENPY-CPS] typing stage 0")
  frames.call(4)
  # 30 cps is 2 frames a character: 4 frames show "ab".
  cps_errors.push "typed #{shown.call} after 4 frames" unless shown.call == 2
  log = key.call(RGSS::Input::C)
  cps_errors.push "confirm while typing #{log.inspect}" unless log.include?("[RENPY-CPS] shown at once") && said.call(log).empty?
  log = key.call(RGSS::Input::C)
  cps_errors.push "instant second stage #{log.inspect}" if log.include?("[RENPY-CPS] typing") || !said.call(log).empty?
  log = key.call(RGSS::Input::C)
  cps_errors.push "timed line #{log.inspect}" unless said.call(log) == ["{cps=30}ab{w=0.05}{/cps}c"]
  # "ab" types in 4 frames; the 3-frame wait counts from that 4th frame.
  frames.call(5)
  cps_errors.push "timed wait ended during typing" unless stage.call.zero?
  frames.call(1)
  cps_errors.push "timed wait not done" unless stage.call == 1
  log = key.call(RGSS::Input::C)
  log += frames.call(4)
  cps_errors.push "what_slow_cps + nw #{log.inspect}" unless said.call(log) == ["S: xy{nw}", "S: xy{nw}z"] &&
                                                           log.include?("[RENPY-CPS] typed in 4 frames")
  log = frames.call(2)
  cps_errors.push "extend not typed #{log.inspect}" unless log.include?("[RENPY-CPS] typed in 2 frames")
  # A click ends auto-forward unless "auto-forward after click" is on.
  quietly { scene.send(:change_preference, "auto-forward after click", "enable") }
  log = key.call(RGSS::Input::A)
  log += key.call(RGSS::Input::C)
  cps_errors.push "preference line #{log.inspect}" unless said.call(log) == ["auto"] && log.include?("[RENPY-CPS] typing")
  # 4 frames of typing at 60 cps; auto-forward's wait counts from the 4th.
  wait = Renpy.auto_forward_frames("auto")
  log = frames.call(4 + wait - 2)
  cps_errors.push "auto forward ran early #{log.inspect}" unless said.call(log).empty?
  log = frames.call(1)
  cps_errors.push "auto forward #{log.inspect}" unless said.call(log) == ["skipped line"]
  quietly { scene.send(:change_preference, "auto-forward after click", "disable") }
  log = quietly do
    RGSS::Input.key = RGSS::Input::C
    scene.send(:auto_click_ends)
    RGSS::Input.key = nil
  end
  cps_errors.push "click kept auto #{log.inspect}" unless log.include?("[RENPY-AUTO] off (a click ends it)") &&
                                                         !scene.instance_variable_get(:@auto)
  # An unseen line stops a skip until the player skips unseen text too.
  log = key.call(RGSS::Input::CTRL)
  cps_errors.push "unseen skipped #{log.inspect}" unless log.include?("[RENPY-SKIP] stops at unseen text") &&
                                                         said.call(log).empty?
  quietly { scene.send(:change_preference, "skip", "all") }
  log = key.call(RGSS::Input::CTRL)
  cps_errors.push "skip #{log.inspect}" unless said.call(log) == ["end"] && log.include?("[RENPY-CPS] shown at once")
  if cps_errors.empty?
    puts "== typewriter text"
    puts "  ok: {cps}, what_slow_cps, preferences.text_cps, confirm, {w=N}, {nw}+extend, auto, skip"
  else
    cps_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define e = Character("E", image="e")
    image side e = Movie()
    default name = "outer"
    screen hud():
        text "HUD"
    label start:
        play music "a.ogg"
        "one"
        show screen hud
        play music "b.ogg" volume 0.5
        call greet("A")
        "back [name]"
        return
    label greet(name):
        e "hi [name]"
        e "again [name]"
        stop music
        hide screen hud
        "three"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  key = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
    end
  end
  said = ->(log) { log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") } }
  store = -> { scene.instance_variable_get(:@store) }
  screens = -> { scene.instance_variable_get(:@screens_shown).keys }
  rb_errors = []
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  log += key.call(RGSS::Input::C)
  # The autosave of "hi A", inside the call, for the loads below.
  save = File.read(Renpy.slot_path(tmp, Renpy::AUTO_SLOT))
  rb_errors.push "save lacks scope #{save.inspect}" unless save.include?("scope=0:name:'outer'")
  log += key.call(RGSS::Input::C)
  log += key.call(RGSS::Input::C)
  rb_errors.push "run #{said.call(log)}" unless said.call(log) == ["one", "E: hi A", "E: again A", "three"]
  rb_errors.push "side image logged #{log.scan('side: "side e"').size} times" unless log.scan('side: "side e"').size == 1
  log = key.call(RGSS::Input::L)
  rb_errors.push "rollback #{log.inspect}" unless said.call(log) == ["E: again A"] && screens.call == ["hud"] &&
                                                 log.include?("[RENPY-ROLLBACK] music b.ogg") &&
                                                 log.include?("[RENPY-SCREEN] show hud")
  log = key.call(RGSS::Input::C)
  log += key.call(RGSS::Input::C)
  rb_errors.push "return after rollback #{log.inspect}" unless said.call(log) == ["three", "back outer"] &&
                                                              log.include?("return restores name")
  log = key.call(RGSS::Input::L)
  log += key.call(RGSS::Input::L)
  log += key.call(RGSS::Input::L)
  log += key.call(RGSS::Input::L)
  rb_errors.push "rollback across the call #{log.inspect}" unless said.call(log).last == "one" && screens.call.empty? &&
                                                                  store.call["name"] == "outer" &&
                                                                  log.include?("[RENPY-ROLLBACK] music a.ogg") &&
                                                                  scene.instance_variable_get(:@call_stack).empty?
  # Loading the in-call save: the return restores the outer value.
  File.write(Renpy.slot_path(tmp, 2), save)
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, 0, -> {}, Renpy.parse_save(tmp, 2)) }
  3.times { log += key.call(RGSS::Input::C) }
  rb_errors.push "load with scope #{log.inspect}" unless said.call(log).last == "back outer"
  # A save from before scopes were kept still loads; the return keeps the binding.
  File.write(Renpy.slot_path(tmp, 3), save.lines.reject { |l| l.start_with?("scope=") }.join)
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, 0, -> {}, Renpy.parse_save(tmp, 3)) }
  3.times { log += key.call(RGSS::Input::C) }
  rb_errors.push "old save #{log.inspect}" unless said.call(log).last == "back A"
  if rb_errors.empty?
    puts "== rollback state and saved scopes"
    puts "  ok: music, shown screens, call scopes across rollback and load, side image failure logged once"
  else
    rb_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Pacing and audio: an NVL line paced by {w}, typed NVL and centered text,
# an NVL menu whose typed caption holds back the choices, hard pauses,
# renpy.pause / renpy.transition / renpy.music inside a python block, and
# the audio statements on the recording RGSS::Audio stub.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define config.adv_nvl_transition = dissolve
    define config.main_menu_music = "title.ogg"
    define slow = Character("S", what_slow_cps=30)
    label start:
        "adv line"
        nvl show
        "nvl one{w} two"
        slow "{cps=30}ab{/cps}"
        nvl clear
        centered "{cps=30}cd{/cps}"
        menu (nvl=True):
            slow "Pick?"
            "A":
                "picked a"
            "B":
                "picked b"
        nvl hide
        pause 0.1 hard
        python:
            n = 1
            renpy.pause(0.05)
            n = 2
            renpy.transition(dissolve)
            renpy.music.play(["x.ogg", "y.ogg"], fadein=0.5)
            renpy.music.set_volume(0.5)
            renpy.sound.play("s.ogg")
        "n=[n]"
        play music ["a.ogg", "b.ogg"] volume 0.5
        "playing"
        queue music "c.ogg" noloop
        play sound "l.ogg" loop
        play audio "o.ogg"
        voice "v.ogg"
        "voiced"
        voice sustain
        "sustained"
        "unvoiced"
        stop sound fadeout 0.5
        stop music fadeout 1.0
        play custom "z.ogg" fadein 1.0 bogus
        "end"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  key = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
    end
  end
  frames = ->(n) { quietly { n.times { scene.update } } }
  wrap = lambda do
    RGSS::Audio.pos = 500
    log = frames.call(1)
    RGSS::Audio.pos = 100
    log + frames.call(1)
  end
  said = ->(log) { log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") } }
  ivar = ->(n) { scene.instance_variable_get(n) }
  pace_errors = []
  RGSS::Audio.calls = []
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  log += key.call(RGSS::Input::C)
  pace_errors.push "adv->nvl transition #{log.inspect}" unless log.include?("[RENPY-NVL] config.adv_nvl_transition dissolve") &&
                                                              log.include?("[RENPY-WITH] dissolve 30 frames")
  log = key.call(RGSS::Input::C)
  pace_errors.push "nvl {w} stage #{ivar.call(:@say_stage)}" unless ivar.call(:@say_stage).zero? && ivar.call(:@waiting)
  log = key.call(RGSS::Input::C)
  pace_errors.push "nvl {w} second stage #{log.inspect}" unless ivar.call(:@say_stage) == 1 && said.call(log).empty?
  log = key.call(RGSS::Input::C)
  pace_errors.push "nvl typed line #{log.inspect}" unless said.call(log) == ["S: {cps=30}ab{/cps}"] &&
                                                         log.include?("[RENPY-CPS] typing stage 0") &&
                                                         ivar.call(:@reveal_mode) == :nvl
  log = frames.call(4)
  pace_errors.push "nvl line not typed #{log.inspect}" unless log.include?("[RENPY-CPS] typed in 4 frames") &&
                                                             ivar.call(:@nvl_lines).size == 2
  log = key.call(RGSS::Input::C)
  pace_errors.push "centered typed #{log.inspect}" unless said.call(log) == ["{cps=30}cd{/cps}"] &&
                                                         log.include?("[RENPY-CPS] typing stage 0") &&
                                                         ivar.call(:@reveal_mode) == :center
  frames.call(4)
  log = key.call(RGSS::Input::C)
  pace_errors.push "nvl menu #{log.inspect}" unless log.include?("[RENPY-MENU] nvl menu: 2 options on the NVL page") &&
                                                   log.include?("[RENPY-MENU] choices wait for the caption to type out") &&
                                                   ivar.call(:@nvl_lines).last[0] == "S"
  key.call(RGSS::Input::DOWN)
  pace_errors.push "choice moved while the caption typed" unless ivar.call(:@choice_index).zero?
  log = key.call(RGSS::Input::C)
  pace_errors.push "caption confirm #{log.inspect}" unless log.include?("[RENPY-CPS] shown at once") && !ivar.call(:@choices_win).nil?
  key.call(RGSS::Input::DOWN)
  log = key.call(RGSS::Input::C)
  pace_errors.push "nvl menu pick #{log.inspect}" unless said.call(log) == ["picked b"]
  log = key.call(RGSS::Input::C)
  pace_errors.push "hard pause #{log.inspect}" unless log.include?("[RENPY-PAUSE] 0.1 6 frames (hard)")
  log = key.call(RGSS::Input::C)
  pace_errors.push "hard pause ended by confirm" unless ivar.call(:@pausing) && !log.include?("confirmed")
  log = frames.call(5)
  pace_errors.push "python block pause #{log.inspect}" unless log.include?("[RENPY-PAUSE] done at 6/6") &&
                                                              log.include?("[RENPY-PAUSE] renpy.pause(0.05) 3 frames") &&
                                                              ivar.call(:@store)["n"] == 1
  RGSS::Audio.calls = []
  log = key.call(RGSS::Input::C)
  calls = RGSS::Audio.calls
  pace_errors.push "python block rest #{log.inspect}" unless said.call(log) == ["n=2"] &&
                                                             log.include?("renpy.transition(dissolve) queued") &&
                                                             log.include?("[RENPY-WITH] dissolve 30 frames")
  pace_errors.push "python audio #{calls.inspect}" unless calls == [[:bgm_play, "x.ogg", 100, 100, 0, 500], [:bgm_volume, 50],
                                                                    [:chan_play, 0, "s.ogg", 100, false, 0, 0]]
  key.call(RGSS::Input::C)
  RGSS::Audio.calls = []
  log = key.call(RGSS::Input::C)
  pace_errors.push "playlist #{log.inspect}" unless log.include?("[RENPY-AUDIO] play music -> a.ogg, b.ogg (playlist of 2, looped)") &&
                                                   RGSS::Audio.calls == [[:bgm_play, "a.ogg", 25, 100, 0, 0]]
  log = wrap.call
  log += wrap.call
  pace_errors.push "playlist advance #{log.inspect}" unless log.include?("[RENPY-AUDIO] music: next track b.ogg") &&
                                                           log.include?("[RENPY-AUDIO] music: playlist loops to a.ogg")
  RGSS::Audio.calls = []
  log = key.call(RGSS::Input::C)
  pace_errors.push "queue/loop/voice #{log.inspect}" unless said.call(log) == ["voiced"] &&
                                                           log.include?("[RENPY-AUDIO] queue music -> c.ogg (after the current track)") &&
                                                           log.include?("[RENPY-AUDIO] play sound -> l.ogg (looped)") &&
                                                           log.include?("[RENPY-AUDIO] voice -> v.ogg (with the next line)") &&
                                                           RGSS::Audio.calls == [[:chan_stop, 0], [:chan_play, 0, "l.ogg", 100, true, 0, 0],
                                                                                 [:chan_play, 1, "o.ogg", 100, false, 0, 0],
                                                                                 [:chan_play, 2, "v.ogg", 100, false, 0, 0]]
  log = wrap.call
  log += wrap.call
  pace_errors.push "queue then noloop #{log.inspect}" unless log.include?("[RENPY-AUDIO] music: queued c.ogg") &&
                                                             log.include?("[RENPY-AUDIO] music: noloop track ended")
  RGSS::Audio.calls = []
  log = key.call(RGSS::Input::C)
  pace_errors.push "voice sustain #{log.inspect}" unless log.include?("[RENPY-AUDIO] voice sustain") && RGSS::Audio.calls.empty?
  log = key.call(RGSS::Input::C)
  pace_errors.push "voice stop #{log.inspect}" unless log.include?("[RENPY-AUDIO] voice stopped at the next line")
  RGSS::Audio.calls = []
  log = key.call(RGSS::Input::C)
  pace_errors.push "stops #{log.inspect}" unless said.call(log) == ["end"] &&
                                                 log.include?("[RENPY-AUDIO] stop music fadeout 1000 ms") &&
                                                 log.include?("[RENPY-AUDIO] channel custom was never registered") &&
                                                 log.include?("[RENPY-AUDIO] option bogus not applied") &&
                                                 ([[:bgm_fade, 1000], [:chan_play, 3, "z.ogg", 0, false, 0, 0]] - RGSS::Audio.calls).empty?
  pace_errors.push "title music" unless Renpy.title_music(proj) == "title.ogg"
  RGSS::Audio.pos = 0
  # A wipe composed with moves, a nested MultipleTransition and
  # with_statement / nvl show transitions from a python block and nvl.
  Dir.mkdir("#{tmp}/t2")
  Dir.mkdir("#{tmp}/t2/game")
  File.write("#{tmp}/t2/game/script.rpy", <<~RPY)
    image a = "a.png"
    label start:
        show a with ComposeTransition(wipeleft, before=moveoutleft, after=moveinright)
        "c"
        scene with MultipleTransition([False, Dissolve(0.1), "black", MultipleTransition([False, dissolve, "x", Dissolve(0.05), True]), True])
        "m"
        python:
            renpy.with_statement(Dissolve(0.05))
        nvl show Dissolve(0.05)
        "n"
        return
  RPY
  proj = Renpy::Project.new("#{tmp}/t2")
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    3.times do
      70.times { scene.update }
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
    end
  end
  got = log.lines.map(&:chomp).select { |l| l.start_with?("[RENPY-WITH]", "[RENPY-DIALOGUE]", "[RENPY-MOVE]") }
  want = ["[RENPY-WITH] ComposeTransition(wipeleft, before=moveoutleft, after=moveinright): " \
          "ComposeTransition: crop with the before/after moves",
          "[RENPY-MOVE] a 1280,720 -> 640,720",
          "[RENPY-WITH] crop wipeleft + move enter right leave left 60 frames " \
          "(ComposeTransition(wipeleft, before=moveoutleft, after=moveinright))",
          "[RENPY-WITH] done at 60/60", "[RENPY-DIALOGUE] c"]
  pace_errors.push "compose wipe #{got.inspect}" unless got[0, want.size] == want
  # The nested one's phases run in the outer one's place, each in turn.
  nested = got.index { |l| l.start_with?("[RENPY-WITH] multiple 3 phases 39 frames (MultipleTransition(") }
  runs = nested.nil? ? [] : got[nested, got.size].take_while { |l| l != "[RENPY-DIALOGUE] m" }
  pace_errors.push "nested multiple #{got.inspect}" unless runs.map { |l| l[/ (dissolve \d+) frames/, 1] }.compact ==
                                                           ["dissolve 6", "dissolve 30", "dissolve 3"] &&
                                                           runs.any? { |l| l.include?("multiple: scene \"x\"") }
  after = got.index("[RENPY-DIALOGUE] m")
  tail = after.nil? ? [] : got[after, got.size]
  pace_errors.push "python with_statement / nvl show #{got.inspect}" unless tail.count("[RENPY-WITH] dissolve 3 frames (Dissolve(0.05))") == 2 &&
                                                                            got.last == "[RENPY-DIALOGUE] n"
  if pace_errors.empty?
    puts "== pacing and audio"
    puts "  ok: NVL {w} and typing, centered typing, NVL menu caption, hard pause, python-block pause/transition/audio,"
    puts "      playlist, queue, noloop, looping sound, voice and sustain, fadeout stops"
  else
    pace_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    label start:
        $ answers = [("Yes", True), ("No", False)]
        $ correct = renpy.display_menu(answers)
        python:
            def ask(topic):
                return renpy.display_menu([("Pick [topic]", None), ("First", 0), ("Second", 1)])
            choice = ask("one")
        "Result [correct] [choice]"
        $ cancelled = renpy.display_menu(answers)
        "Cancelled [cancelled]"
  RPY
  log = quietly do
    proj = Renpy::Project.new(tmp)
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    [RGSS::Input::DOWN, RGSS::Input::C, RGSS::Input::C, RGSS::Input::C, RGSS::Input::B].each do |key|
      RGSS::Input.key = key
      scene.update
    end
    RGSS::Input.key = nil
  end
  unless log.scan("[RENPY-CHOICE] 2 options").size == 3 && log.include?("Result False 0") && log.include?("Cancelled None")
    warn "FAIL Python menu #{log}"
    exit 1
  end
  puts "  ok: Python menus wait for choices and return False, zero and cancellation"
end

# A python block waiting inside def/for/if/try: each renpy.pause and
# renpy.say pauses the block, which resumes where it stopped.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define e = Character("Eileen")
    label start:
        python:
            def beat(k):
                renpy.pause(0.05)
                return k
            ticks = []
            for i in range(2):
                ticks.append(beat(i))
            if ticks:
                renpy.say(e, "ticks [ticks]")
            try:
                renpy.say(None, "in try")
            except Exception:
                pass
            done = True
        "after [done]"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  wait_errors = []
  said = ->(log) { log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") } }
  confirm = lambda do
    quietly do
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
    end
  end
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  st = scene.instance_variable_get(:@store)
  wait_errors.push "first pause #{log.inspect}" unless log.include?("[RENPY-PAUSE] renpy.pause(0.05) 3 frames") && st["ticks"] == []
  log = quietly { 4.times { scene.update } }
  wait_errors.push "second pause #{log.inspect}" unless log.include?("[RENPY-PAUSE] renpy.pause(0.05) 3 frames") && st["ticks"] == [0]
  log = quietly { 4.times { scene.update } }
  wait_errors.push "say under if #{log.inspect}" unless said.call(log) == ["Eileen: ticks [0, 1]"] && st["done"].nil?
  log = confirm.call
  wait_errors.push "say in try #{log.inspect}" unless said.call(log) == ["in try"] && !Renpy::Python.trying?
  log = confirm.call
  wait_errors.push "after the block #{log.inspect}" unless said.call(log) == ["after True"] && st["ticks"] == [0, 1]
  if wait_errors.empty?
    puts "== python block waits"
    puts "  ok: renpy.pause in a def called from a for loop, renpy.say under if and try, resumed in place"
  else
    wait_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Waits that read a function's locals, a renpy.pause whose value is used
# (True when the player ended it), a renpy.say inside a generator body and
# a sorted() key that waits: each pauses the block and resumes in place.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define e = Character("Eileen")
    label start:
        python:
            def beat(k):
                return renpy.pause(k)
            def lines(who):
                yield "a"
                renpy.say(e, "from " + who)
                yield "b"
            timed = beat(0.05)
            clicked = renpy.pause()
            got = list(lines("gen"))
            order = sorted([2, 1], key=lambda v: (renpy.pause(v / 20.0), v)[1])
        "done [timed] [clicked] [got] [order]"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  expr_errors = []
  said = ->(log) { log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") } }
  confirm = lambda do
    quietly do
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
    end
  end
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  st = scene.instance_variable_get(:@store)
  expr_errors.push "local pause #{log.inspect}" unless log.include?("[RENPY-PAUSE] renpy.pause(k) 3 frames")
  log = quietly { 4.times { scene.update } }
  expr_errors.push "timed value #{log.inspect}" unless st["timed"] == false && log.include?("[RENPY-PAUSE] renpy.pause() until confirm")
  log = confirm.call
  expr_errors.push "say in a generator #{log.inspect}" unless st["clicked"] == true && said.call(log) == ["Eileen: from gen"]
  log = confirm.call
  expr_errors.push "pause in a key #{log.inspect}" unless st["got"] == %w[a b] && log.include?("[RENPY-PAUSE] renpy.pause(_renpy_arg0) 6 frames")
  log = quietly { 10.times { scene.update } }
  expr_errors.push "after the block #{log.inspect}" unless said.call(log) == ["done False True ['a', 'b'] [1, 2]"]
  expr_errors.push "cannot wait logged #{log.inspect}" if log.include?("cannot wait")
  if expr_errors.empty?
    puts "== python waits in expressions and generators"
    puts "  ok: renpy.pause on a local and as a value, renpy.say in a generator, a waiting sorted() key"
  else
    expr_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Speakers and transitions held in locals: renpy.say's who and with_ read
# the calling scope, a Character in a local is called, interact=False shows
# without waiting. Then abandoned blocks: renpy.jump and rollback unwind the
# block through its finally blocks and close the generators it left paused.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define e = Character("Eileen")
    define s = Character("Sam")
    label start:
        python:
            def speak(who, line, t):
                renpy.say(who, line, with_=t)
            speak(s, "local who", Dissolve(0.05))
            for who in [e, "Bob", None, narrator]:
                renpy.say(who, "loop")
            def lines(c):
                talk = c
                talk("gen call")
                yield 1
            got = list(lines(e))
            def quiet():
                renpy.say(e, "no wait", interact=False)
                renpy.pause(0.05)
                t = dissolve
                renpy.with_statement(t)
            quiet()
            done = True
        "after [done]"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  sp_errors = []
  said = ->(log) { log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") } }
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  log += quietly do
    9.times do
      40.times { scene.update }
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
    end
  end
  want = ["Sam: local who", "Eileen: loop", "Bob: loop", "loop", "loop", "Eileen: gen call", "Eileen: no wait", "after True"]
  sp_errors.push "lines #{said.call(log).inspect}" unless said.call(log) == want
  sp_errors.push "with_ from a local #{log.inspect}" unless log.include?("[RENPY-WITH] dissolve 3 frames (Dissolve(0.05))")
  sp_errors.push "interact=False #{log.inspect}" unless log.include?("[RENPY-PY] say interact=False: shown, not waited on") &&
                                                       log.include?("[RENPY-PAUSE] renpy.pause(0.05) 3 frames")
  sp_errors.push "with_statement on a local #{log.inspect}" unless log.include?("[RENPY-WITH] dissolve 30 frames")
  sp_errors.push "skipped calls #{log.inspect}" if log.include?("not supported") || log.include?("is not defined")
  if sp_errors.empty?
    puts "== python speakers in locals"
    puts "  ok: renpy.say who/with_ from function, loop and generator locals, a Character call, interact=False"
  else
    sp_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    label start:
        "first"
        python:
            trail = []
            def gen(tag):
                try:
                    yield tag
                    yield tag
                finally:
                    trail.append(tag + " closed")
            def worker():
                g = gen("local")
                next(g)
                try:
                    for x in gen("loop"):
                        renpy.say(None, "waiting " + x)
                        renpy.jump("away")
                finally:
                    trail.append("worker finally")
                trail.append("not reached")
            keep = gen("kept")
            next(keep)
            worker()
            trail.append("after worker")
        "never"
    label away:
        "away [trail]"
        python:
            def inner():
                try:
                    renpy.say(None, "in gen body")
                    yield 1
                finally:
                    trail.append("rolled back")
            list(inner())
        "unreached"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  ab_errors = []
  said = ->(log) { log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") } }
  press = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
    end
  end
  quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  log = press.call(RGSS::Input::C)
  task = scene.instance_variable_get(:@py_task)
  # The block's own level holds keep; worker's frame the other two.
  gens = ObjectSpace.each_object(Renpy::PyGen).select { |g| g.name == "gen" && !g.done }
  ab_errors.push "waiting in the loop #{log.inspect}" unless said.call(log) == ["waiting loop"] && gens.size == 3 &&
                                                            task.gens.size == 1
  log = press.call(RGSS::Input::C)
  st = scene.instance_variable_get(:@store)
  ab_errors.push "jump #{log.inspect}" unless said.call(log) == ["away ['worker finally', 'local closed', 'loop closed']"] &&
                                              log.include?("[RENPY-JUMP] python block -> away") &&
                                              log.include?("[RENPY-PY] closing abandoned generator gen()")
  ab_errors.push "task kept" unless scene.instance_variable_get(:@py_task).nil? && task.gens.empty? &&
                                    task.instance_variable_get(:@fiber).nil?
  dropped = gens.reject { |g| g.equal?(st["keep"]) }
  ab_errors.push "dropped generators hold their frames" unless dropped.size == 2 &&
                                                             dropped.all? { |g| g.done && g.fiber.nil? && g.body.nil? && g.scope.nil? }
  ab_errors.push "store-held generator closed" if st["keep"].done || !st["keep"].fiber.alive?
  trail = st["trail"]
  log = press.call(RGSS::Input::C)
  ab_errors.push "say in a generator #{log.inspect}" unless said.call(log) == ["in gen body"]
  task = scene.instance_variable_get(:@py_task)
  log = press.call(RGSS::Input::L)
  ab_errors.push "rollback #{log.inspect}" unless log.include?("[RENPY-PY] python block abandoned (rollback)") &&
                                                  trail.last == "rolled back" && said.call(log) == ["away ['worker finally', 'local closed', 'loop closed']"]
  ab_errors.push "rolled back task kept" unless scene.instance_variable_get(:@py_task).nil? && task.instance_variable_get(:@fiber).nil?
  if ab_errors.empty?
    puts "== abandoned python blocks"
    puts "  ok: renpy.jump and rollback run finally blocks, close the paused generators and release the task"
  else
    ab_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Generators the interpreter holds outside the store stay open: a shown or
# called screen's parameters and item scopes, a pending renpy.call
# argument, a call's saved label scope, a persistent field and a rollback
# snapshot. Each closes once the last holder lets go.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    screen holder(it):
        text "held"
    screen lister(gs):
        for g in gs:
            text "listed"
    screen waiter(it):
        timer 0.05 action SetVariable("cg", None)
        timer 0.3 action Return()
    label start:
        python:
            trail = []
            def gen(tag):
                try:
                    yield tag
                    yield tag
                finally:
                    trail.append(tag)
            def mk(tag):
                g = gen(tag)
                next(g)
                return g
            def show_it():
                renpy.show_screen("holder", it=mk("shown"))
            show_it()
            cg = mk("called")
        call screen waiter(cg)
        "one [trail]"
        hide screen holder
        "two [trail]"
        python:
            box = [mk("listed")]
        show screen lister(box)
        python:
            box.pop()
        $ nl = len(trail)
        hide screen lister
        python:
            x = mk("saved")
        call sub(x=1)
        $ x = None
        python:
            persistent.pg = mk("persistent")
            r = mk("rolled")
        "three [trail]"
        $ r = None
        python:
            renpy.call("callee", mk("arg"))
        "four [trail]"
        return
    label sub(x):
        python:
            y = len(trail)
        return
    label callee(a):
        "callee [trail]"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  rt_errors = []
  said = ->(log) { log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") } }
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  log += quietly do
    6.times do
      40.times { scene.update }
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
    end
  end
  want = ["one ['called']", "two ['called', 'shown']", "three ['called', 'shown', 'listed', 'saved']",
          "callee ['called', 'shown', 'listed', 'saved']", "four ['called', 'shown', 'listed', 'saved']"]
  rt_errors.push "lines #{said.call(log).inspect}" unless said.call(log) == want
  st = scene.instance_variable_get(:@store)
  rt_errors.push "held while hidden #{[st['nl'], st['y']].inspect}" unless st["nl"] == 2 && st["y"] == 3
  rt_errors.push "persistent generator closed" unless st["persistent.pg"].is_a?(Renpy::PyGen) && !st["persistent.pg"].done
  rt_errors.push "closing log #{log.inspect}" unless log.include?("[RENPY-PY] closing called screen's generator gen()") &&
                                                     log.include?("[RENPY-PY] closing hidden screen's generator gen()") &&
                                                     log.include?("[RENPY-PY] closing dropped generator gen()")
  rt_errors.push "show_screen #{log.inspect}" if log.include?("not supported")
  if rt_errors.empty?
    puts "== generators held by the interpreter"
    puts "  ok: screens (arguments, item scopes, called), renpy.call arguments, saved label scopes, persistent, rollback"
  else
    rt_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Characters as values: made in Python, held in store variables (say
# statements speak as them), dynamic and [var] names, attributes and
# equality, kept by rollback and saved by reference; renpy.call from a
# python block.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define e = Character("Eileen", color="#c8ffc8")
    define s = Character("Sam", kind=nvl)
    define p = Character("[pname]")
    define d = Character("pname", dynamic=True)
    default pname = "Pat"
    label start:
        $ guest = Character("Guest", kind=e, who_color="#ffd080", what_prefix="<", what_suffix=">", ctc="arrow")
        $ guest2 = guest
        $ who = e
        $ late = NVLCharacter("Nina")
        $ title = "Mr. X"
        who "held"
        guest "made"
        title "string"
        $ pname = "Lee"
        p "sub"
        d "dyn"
        $ facts = [guest.name, guest.who_args, guest.what_prefix, str(e), str(d), who == e, guest == e, e == s, late.mode]
        "[facts]"
        python:
            renpy.call("aside", "py", tag=2)
            facts.append("not reached")
        $ last = facts[-1]
        "back [via] [last]"
        return
    label aside(how, tag=0):
        $ via = how + str(tag)
        "called [how] [tag]"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  ch_errors = []
  said = ->(log) { log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") } }
  press = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
      40.times { scene.update }
    end
  end
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  log += press.call(RGSS::Input::C)
  log += press.call(RGSS::Input::L)
  st = scene.instance_variable_get(:@store)
  ch_errors.push "rollback #{st['who'].inspect}" unless st["who"] == st["e"] && st["guest"].spec[:name] == "Guest"
  7.times { log += press.call(RGSS::Input::C) }
  want = ["Eileen: held", "Guest: <made>", "Eileen: held", "Guest: <made>", "Mr. X: string", "Lee: sub", "Lee: dyn",
          "['Guest', {'color': '#ffd080'}, '<', 'Eileen', 'Lee', True, False, False, 'nvl']",
          "called py 2", "back py2 nvl"]
  ch_errors.push "lines #{said.call(log).inspect} #{log.lines.grep(/RENPY\] /).join}" unless said.call(log) == want
  ch_errors.push "speaker log #{log.inspect}" unless log.include?('[RENPY-SPEAKER] who holds <Character e> -> "Eileen" kind=adv') &&
                                                     log.include?("[RENPY-CALL] python block -> aside") &&
                                                     log.include?('[RENPY-PY] python block abandoned (renpy.call("aside"))') &&
                                                     log.include?('[RENPY] ctc: no image for "arrow"')
  ch_errors.push "not saved #{log.inspect}" if log.include?("not saved") || log.include?("not supported")
  save = File.read(Renpy.slot_path(tmp, Renpy::AUTO_SLOT))
  ch_errors.push "saved #{save.inspect}" unless save.include?("var=who:__pyref__('character', 'e')") &&
                                                save.match?(/var=guest:__ref__\((\d+), __pyref__\('character', 'Character', \{.*var=guest2:__ref__\(\1\)\n/m)
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, 0, -> {}, Renpy.parse_save(tmp, Renpy::AUTO_SLOT)) }
  st = scene.instance_variable_get(:@store)
  ch_errors.push "loaded #{log.inspect}" unless st["who"].equal?(st["e"]) && st["guest2"].equal?(st["guest"]) &&
                                                st["guest"].spec[:color] == "#ffd080" &&
                                                st["guest"].spec[:what_prefix] == "<" && st["late"].spec[:kind] == "nvl" &&
                                                !log.include?("[RENPY] load")
  if ch_errors.empty?
    puts "== characters as values"
    puts "  ok: Character() in Python, held speakers, dynamic and [var] names, attributes, equality, rollback, save/load, renpy.call"
  else
    ch_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# renpy.full_restart and the MainMenu action while a python block waits.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    label start:
        python:
            try:
                renpy.say(None, "before")
                renpy.full_restart()
            finally:
                gone = True
        "never"
        return
    label paused:
        python:
            renpy.pause(0.05)
        "never either"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  mm_errors = []
  quits = 0
  press = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
      scene.update
    end
  end
  quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> { quits += 1 }) }
  log = press.call(RGSS::Input::C)
  log += press.call(RGSS::Input::C)
  st = scene.instance_variable_get(:@store)
  mm_errors.push "full_restart #{log.inspect}" unless quits == 1 && st["gone"] == true && scene.instance_variable_get(:@py_task).nil? &&
                                                      log.include?("[RENPY-PY] renpy.full_restart(): back to the main menu") &&
                                                      !log.include?("never")
  quits = 0
  quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["paused"], -> { quits += 1 }) }
  task = scene.instance_variable_get(:@py_task)
  log = quietly { scene.send(:run_control_action, "MainMenu", ["confirm=False"]) }
  log += press.call(RGSS::Input::C)
  mm_errors.push "MainMenu #{log.inspect}" unless !task.nil? && quits == 1 && scene.instance_variable_get(:@py_task).nil? &&
                                                  log.include?("[RENPY-PY] python block abandoned (MainMenu())") && !log.include?("never")
  if mm_errors.empty?
    puts "== main menu from a waiting python block"
    puts "  ok: renpy.full_restart and MainMenu abandon the block (its finally runs) and leave once"
  else
    mm_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Expression speakers, click-to-continue indicators, yes/no confirms and a
# game's renpy.input screen.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define n = Character("Nia", ctc="arrow", ctc_pause=Text("..."), ctc_timedpause=Text("t"), ctc_position="fixed")
    define adv = Character(None, ctc=Text("v"))
    image arrow = Solid("#fff")
    default kit = {"toys": ["ball", "rope"]}
    screen code_in(prompt):
        modal True
        input length 4
    label start:
        $ crew = [n]
        crew[0] "one{w=0.5} two{w} three"
        "narrated"
        store.n "x [kit['toys'][-1]!u]"
        $ nobody = None
        nobody "from None"
        $ renpy.run(Quit(confirm=True))
        $ renpy.run(MainMenu())
        "after no"
        $ code = renpy.input("Code?", default="abc", screen="code_in")
        "code [code]"
        $ renpy.run(MainMenu())
        "never"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  sp_errors = []
  quits = 0
  said = ->(log) { log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") } }
  press = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
      2.times { scene.update }
    end
  end
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> { quits += 1 }) }
  log += press.call(nil)
  6.times { log += press.call(RGSS::Input::C) }
  # Quit(confirm=True): the built-in prompt starts on No.
  log += press.call(RGSS::Input::C)
  # MainMenu() confirms by default; cancel is No.
  log += press.call(RGSS::Input::B)
  log += press.call(RGSS::Input::C)
  RGSS::Input.text = "\bz\n"
  log += press.call(nil)
  RGSS::Input.text = ""
  log += press.call(RGSS::Input::C)
  log += press.call(RGSS::Input::LEFT)
  log += press.call(RGSS::Input::C)
  want = ["Nia: one{w=0.5} two{w} three", "narrated", "Nia: x ROPE", "from None", "after no", "code abz"]
  sp_errors.push "lines #{said.call(log).inspect}" unless said.call(log) == want
  ['[RENPY-CTC] timed text "t" fixed', '[RENPY-CTC] pause text "..." fixed', '[RENPY-CTC] last image "arrow" fixed',
   '[RENPY-CTC] last text "v" nestled', '[RENPY-SPEAKER] expression crew[0] -> "Nia" kind=adv',
   '[RENPY-SPEAKER] expression store.n -> "Nia" kind=adv', "[RENPY-SPEAKER] nobody is None; the narrator speaks",
   '[RENPY-CONFIRM] layout.QUIT: "Are you sure you want to quit?"', "[RENPY-CONFIRM] layout.MAIN_MENU",
   "[RENPY-CONFIRM] No", "[RENPY-CONFIRM] Yes", "[RENPY-INPUT] screen code_in: the game's input screen",
   '[RENPY-INPUT] "Code?": typing in screen code_in, default "abc"', '[RENPY-INPUT] entered "abz"',
   "[RENPY-PY] renpy.run(MainMenu()): back to the main menu"].each do |s|
    sp_errors.push "log lacks #{s}" unless log.include?(s)
  end
  sp_errors.push "quits #{quits}" unless quits == 1 && !log.include?("never")

  # The game's confirm and ctc screens take over from the built-in ones.
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define e = Character("E", ctc="arrow")
    image arrow = Solid("#fff")
    screen confirm(message, yes_action, no_action):
        modal True
        vbox:
            text message
            textbutton "Yes" action yes_action
            textbutton "No" action no_action
    screen ctc(arg=None):
        if arg:
            add arg
    label start:
        e "hi"
        $ MainMenu()()
        "after"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  quits = 0
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> { quits += 1 }) }
  log += press.call(nil)
  log += press.call(RGSS::Input::C)
  log += press.call(RGSS::Input::DOWN)
  log += press.call(RGSS::Input::C)
  log += quietly { scene.send(:run_control_action, "MainMenu", []) }
  log += press.call(RGSS::Input::C)
  sp_errors.push "screens lines #{said.call(log).inspect}" unless said.call(log) == ["E: hi", "after"]
  ["[RENPY-CTC] last: the game's ctc screen (arrow)", "[RENPY-CONFIRM] the game's confirm screen",
   "[RENPY-CONFIRM] No", "[RENPY-CONFIRM] Yes", "[RENPY-PY] MainMenu(): back to the main menu"].each do |s|
    sp_errors.push "screens log lacks #{s}" unless log.include?(s)
  end
  sp_errors.push "screens quits #{quits}" unless quits == 1
  if sp_errors.empty?
    puts "== expression speakers, ctc, confirm, input screen"
    puts "  ok: list/store speakers, ctc kinds and screen, built-in and game confirm, renpy.input(screen=)"
  else
    sp_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# The voice channel: a WAV whose header gives its length plays once on BGS
# and ends on its own, config.voice_filename_format names it, a muted
# voice_tag stays silent, renpy.music.play(channel="voice") and the looping
# sound share BGS. Then a playlist, its track and queue across rollback and
# a save slot.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  # 8 kHz mono 8-bit, 800 samples: 0.1 s, 6 frames.
  File.binwrite("#{tmp}/game/v.wav", "RIFF" + [836].pack("V") + "WAVEfmt " + [16, 1, 1, 8000, 8000, 1, 8].pack("VvvVVvv") +
                                     "data" + [800].pack("V") + ("\x80" * 800))
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define config.voice_filename_format = "{filename}.wav"
    define l = Character("L", voice_tag="lucy")
    default persistent._voice_mute = ["lucy"]
    label start:
        voice "v"
        "voiced"
        "after"
        voice "v"
        l "muted"
        play sound "loop.ogg" loop
        $ renpy.music.play("v.wav", channel="voice")
        "clash"
        play music ["a.ogg", "b.ogg"] noloop
        "one"
        queue music "c.ogg"
        "two"
        "three"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  key = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
    end
  end
  frames = ->(n) { quietly { n.times { scene.update } } }
  wrap = lambda do
    RGSS::Audio.pos = 500
    log = frames.call(1)
    RGSS::Audio.pos = 100
    log + frames.call(1)
  end
  ivar = ->(n) { scene.instance_variable_get(n) }
  voice_errors = []
  voice_errors.push "wav length #{Renpy.audio_seconds("#{tmp}/game/v.wav").inspect}" unless Renpy.audio_seconds("#{tmp}/game/v.wav") == 0.1
  RGSS::Audio.calls = []
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  voice_errors.push "voice play #{log.inspect}" unless log.include?("[RENPY-AUDIO] voice -> v.wav (with the next line)") &&
                                                      log.include?("[RENPY-AUDIO] play voice -> v.wav") &&
                                                      RGSS::Audio.calls == [[:chan_play, 0, "game/v.wav", 100, false, 0, 0]]
  RGSS::Audio.chan_end(0)
  log = frames.call(1)
  voice_errors.push "voice end #{log.inspect}" unless log.include?("[RENPY-AUDIO] voice ended")
  RGSS::Audio.calls = []
  key.call(RGSS::Input::C)
  voice_errors.push "ended voice stopped again #{RGSS::Audio.calls.inspect}" unless RGSS::Audio.calls.empty?
  log = key.call(RGSS::Input::C)
  voice_errors.push "voice_tag mute #{log.inspect}" unless log.include?("[RENPY-AUDIO] voice v.wav muted (voice_tag lucy)") &&
                                                          RGSS::Audio.calls.empty?
  log = key.call(RGSS::Input::C)
  voice_errors.push "voice under a loop #{log.inspect}" unless
                                                               log.include?("[RENPY-AUDIO] voice stopped at the next line") &&
                                                               RGSS::Audio.calls == [[:chan_play, 1, "loop.ogg", 100, true, 0, 0],
                                                                                     [:chan_play, 0, "game/v.wav", 100, false, 0, 0],
                                                                                     [:chan_stop, 0]]
  key.call(RGSS::Input::C)
  wrap.call
  key.call(RGSS::Input::C)
  save = File.read(Renpy.slot_path(tmp, Renpy::AUTO_SLOT))
  voice_errors.push "saved music #{save.inspect}" unless save.include?("music=1:0:1:100:1.0:100\nmfile=a.ogg\nmfile=b.ogg\nmqueue=c.ogg\n")
  key.call(RGSS::Input::C)
  log = wrap.call
  voice_errors.push "queue after the playlist #{log.inspect}" unless log.include?("[RENPY-AUDIO] music: queued c.ogg")
  RGSS::Audio.calls = []
  log = key.call(RGSS::Input::L)
  voice_errors.push "playlist rollback #{log.inspect}" unless log.include?("[RENPY-ROLLBACK] music b.ogg (track 2/2, at 100 ms, 1 queued)") &&
                                                              RGSS::Audio.calls.include?([:bgm_play, "b.ogg", 100, 100, 100, 0]) &&
                                                              !ivar.call(:@music_loop)
  log = wrap.call
  voice_errors.push "rolled-back queue #{log.inspect}" unless log.include?("[RENPY-AUDIO] music: queued c.ogg") && ivar.call(:@music_loop)
  log = key.call(RGSS::Input::L)
  voice_errors.push "rollback before the queue #{log.inspect}" unless log.include?("[RENPY-ROLLBACK] music a.ogg (track 1/2)") &&
                                                                     ivar.call(:@music_queue).empty? && !ivar.call(:@music_loop)
  File.write(Renpy.slot_path(tmp, 2), save)
  RGSS::Audio.calls = []
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, 0, -> {}, Renpy.parse_save(tmp, 2)) }
  voice_errors.push "playlist load #{log.inspect}" unless log.include?("[RENPY-RESTORE] music b.ogg (track 2/2, at 100 ms, 1 queued)") &&
                                                          RGSS::Audio.calls.include?([:bgm_play, "b.ogg", 100, 100, 100, 0]) &&
                                                          ivar.call(:@playlist) == ["a.ogg", "b.ogg"] && !ivar.call(:@music_loop)
  RGSS::Audio.pos = 0
  if voice_errors.empty?
    puts "== voice channel and playlist state"
    puts "  ok: voice on BGS for its length, voice_filename_format, voice_tag mute, channel=\"voice\", BGS shared with"
    puts "      looping sound; playlist, track, loop flag and queue across rollback and a save slot"
  else
    voice_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Transitions: the spec helper, and the interpreter holding a blend across
# frames until it ends or confirm skips it.
spec_errors = []
{ "dissolve" => { kind: "dissolve", frames: 30 }, "Dissolve(1.0)" => { kind: "dissolve", frames: 60 },
  "Dissolve(time=.25)" => { kind: "dissolve", frames: 15 },
  "fade" => { kind: "fade", out: 30, hold: 0, in: 30, color: "#000" },
  'Fade(0.5, 1, 0.5, color="#fff")' => { kind: "fade", out: 30, hold: 60, in: 30, color: "#fff" },
  "None" => { kind: "none" }, "swirl" => nil,
  "zoomin" => { kind: "move", frames: 30, warp: "linear", enter: nil, leave: nil, stays: true, zoom_in: [0.01, 1.0] },
  "Dissolve(t)" => nil, "Fade(0.5)" => nil }.each do |src, want|
  got = Renpy.transition_spec(src)
  spec_errors.push "transition_spec #{src.inspect}: #{got.inspect}" unless got == want
end
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define slow = Dissolve(0.1)
    label start:
        show x with dissolve
        "a"
        scene
        show y
        with slow
        "b"
        with Fade(0.1, 0.0, 0.1)
        "c"
        with swirl
        "d"
        with dissolve
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  quit = false
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> { quit = true })
    30.times { scene.update }
    RGSS::Input.key = RGSS::Input::C
    scene.update
    RGSS::Input.key = nil
    6.times { scene.update }
    RGSS::Input.key = RGSS::Input::C
    4.times { scene.update }
    RGSS::Input.key = nil
    30.times { scene.update }
  end
  want = ["[RENPY-WITH] dissolve 30 frames", "[RENPY-WITH] done at 30/30", "[RENPY-DIALOGUE] a",
          "[RENPY-WITH] dissolve 6 frames (slow)", "[RENPY-WITH] done at 6/6", "[RENPY-DIALOGUE] b",
          "[RENPY-WITH] fade 6+0+6 frames (Fade(0.1, 0.0, 0.1))", "[RENPY-WITH] skipped at 1/12",
          "[RENPY-DIALOGUE] c", "[RENPY-WITH] swirl (instant cut; not blended)", "[RENPY-DIALOGUE] d",
          "[RENPY-WITH] dissolve 30 frames", "[RENPY-WITH] done at 30/30"]
  got = log.lines.map(&:chomp).select { |l| l.start_with?("[RENPY-WITH]", "[RENPY-DIALOGUE]") }
  spec_errors.push "transition run #{got.inspect}" unless got == want
  spec_errors.push "script did not end after its last transition" unless quit
end
if spec_errors.empty?
  puts "== transitions"
  puts "  ok: Dissolve/Fade specs, blends held across frames, skipped by confirm"
else
  spec_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# Move, wipe, slide and punch transitions (transition.rb): the specs, the
# still placement, and sprites sliding between their old and new places.
mot_errors = []
{ "move" => { kind: "move", frames: 30, warp: "linear", enter: nil, leave: nil },
  "ease" => { kind: "move", frames: 30, warp: "ease", enter: nil, leave: nil },
  "moveinright" => { kind: "move", frames: 30, warp: "linear", enter: "right", leave: nil },
  "easeoutleft" => { kind: "move", frames: 30, warp: "ease", enter: nil, leave: "left", leave_warp: "easeout" },
  "MoveTransition(0.25, enter=offscreentop)" => { kind: "move", frames: 15, warp: "linear", enter: "top", leave: nil },
  "wipeleft" => { kind: "crop", frames: 60, mode: "wipeleft" },
  'CropMove(0.5, "irisout")' => { kind: "crop", frames: 30, mode: "irisout" },
  "CropMove(1.0)" => { kind: "crop", frames: 60, mode: "slideright" },
  "pushup" => { kind: "crop", frames: 60, mode: "pushup" },
  "vpunch" => { kind: "punch", frames: 17, axis: "y" },
  "pixellate" => { kind: "pixellate", frames: 60, steps: 5 },
  "ComposeTransition(dissolve, before=x)" => { kind: "dissolve", frames: 30,
                                               approx: "ComposeTransition: before/after not applied" },
  'MultipleTransition([False, dissolve, "bg", wipeleft, True])' =>
    { kind: "multiple", frames: 90, phases: [[{ kind: "dissolve", frames: 30 }, '"bg"', "dissolve"],
                                             [{ kind: "crop", frames: 60, mode: "wipeleft" }, "True", "wipeleft"]] },
  'CropMove(1.0, "bogus")' => nil, "MoveTransition(t)" => nil }.each do |src, want|
  got = Renpy.transition_spec(src)
  mot_errors.push "transition_spec #{src.inspect}: #{got.inspect}" unless got == want
end
{ ["wipeleft", 0.5] => [[0, 0, 0, 0, 50, 40], nil],
  ["wiperight", 0.5] => [[50, 0, 50, 0, 50, 40], nil],
  ["slideleft", 0.25] => [[0, 0, 0, 0, 100, 40], [75, 0, 0, 0, 100, 40]],
  ["pushdown", 0.5] => [[0, 20, 0, 0, 100, 40], [0, -20, 0, 0, 100, 40]],
  ["irisout", 0.5] => [[0, 0, 0, 0, 100, 40], [25, 10, 25, 10, 50, 20]],
  ["irisin", 0.5] => [[25, 10, 25, 10, 50, 20], nil] }.each do |(mode, p), want|
  got = Renpy.crop_frame(mode, p, 100, 40)
  mot_errors.push "crop_frame #{mode} #{p}: #{got.inspect}" unless got == want
end
punch = [0, 3, 6, 9, 12].map { |f| Renpy.punch_offset(f) }
mot_errors.push "punch_offset #{punch.inspect}" unless punch == [10, -10, 10, -10, 10]
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    image a = "a.png"
    image b = "b.png"
    label start:
        show a at left
        "a"
        show a at right with move
        "b"
        show b at center with moveinright
        "c"
        hide b with moveoutleft
        "d"
        scene with wipeleft
        "e"
        with vpunch
        "f"
        with move
        "g"
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  mid = nil
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    tap = lambda do
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
    end
    tap.call
    15.times { scene.update }
    mid = scene.instance_variable_get(:@shown)["a"].x
    15.times { scene.update }
    tap.call
    40.times { scene.update }
    tap.call
    40.times { scene.update }
    tap.call
    tap.call
    tap.call
    20.times { scene.update }
    tap.call
  end
  want = ["[RENPY-DIALOGUE] a", "[RENPY-MOVE] a 0,720 -> 1280,720", "[RENPY-WITH] move linear 30 frames",
          "[RENPY-WITH] done at 30/30", "[RENPY-DIALOGUE] b", "[RENPY-MOVE] b 1280,720 -> 640,720",
          "[RENPY-WITH] move linear enter right 30 frames (moveinright)", "[RENPY-WITH] done at 30/30",
          "[RENPY-DIALOGUE] c", "[RENPY-MOVE] b 640,720 -> 0,720",
          "[RENPY-WITH] move linear leave left 30 frames (moveoutleft)", "[RENPY-WITH] done at 30/30",
          "[RENPY-DIALOGUE] d", "[RENPY-WITH] crop wipeleft 60 frames", "[RENPY-WITH] skipped at 1/60",
          "[RENPY-DIALOGUE] e", "[RENPY-WITH] punch y punch 17 frames (vpunch)", "[RENPY-WITH] done at 17/17",
          "[RENPY-DIALOGUE] f", "[RENPY-WITH] move: nothing moved (instant)", "[RENPY-DIALOGUE] g"]
  got = log.lines.map(&:chomp).select { |l| l.start_with?("[RENPY-WITH]", "[RENPY-DIALOGUE]", "[RENPY-MOVE]") }
  mot_errors.push "motion run #{got.inspect}" unless got == want
  mot_errors.push "move midpoint x=#{mid.inspect}" unless mid == 640
end
if mot_errors.empty?
  puts "== move/wipe/slide transitions"
  puts "  ok: MoveTransition/CropMove/PushMove/punch specs, still placement, sprites slid, confirm skips"
else
  mot_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# Pixellate, ImageDissolve, ComposeTransition, MultipleTransition through
# `define`d names, and renpy.transition/with_statement from Python.
more_errors = []
defs = { "slow" => "Dissolve(0.1)", "slower" => "slow" }
{ ["Pixellate(0.5, 3)", nil] => { kind: "pixellate", frames: 30, steps: 3 },
  ['ImageDissolve("m.png", 1.0, 8, reverse=True)', nil] =>
    { kind: "imagedissolve", frames: 60, mask: '"m.png"', ramp: 8, reverse: true },
  ["AlphaDissolve(c, 0.5)", nil] =>
    { kind: "alphadissolve", frames: 30, control: "c", reverse: false },
  ["ComposeTransition(wipeleft, before=moveoutleft, after=dissolve)", nil] =>
    { kind: "crop", frames: 60, mode: "wipeleft",
      move: { kind: "move", frames: 30, warp: "linear", enter: nil, leave: "left" },
      approx: "ComposeTransition: crop with the before/after moves; dissolve side not applied" },
  ["ComposeTransition(move, after=moveinright)", nil] =>
    { kind: "move", frames: 30, warp: "linear", enter: "right", leave: nil,
      approx: "ComposeTransition: move with the before/after moves" },
  ['MultipleTransition([False, slower, "a", MultipleTransition([False, dissolve, "b", pixellate, True]), True])', defs] =>
    { kind: "multiple", frames: 96,
      phases: [[{ kind: "dissolve", frames: 6 }, '"a"', "slower"],
               [{ kind: "dissolve", frames: 30 }, '"b"', "dissolve"],
               [{ kind: "pixellate", frames: 60, steps: 5 }, "True", "pixellate"]] },
  ["slower", defs] => { kind: "dissolve", frames: 6 },
  ["ComposeTransition(slower, after=moveinright)", defs] =>
    { kind: "compose", frames: 30, trans: { kind: "dissolve", frames: 6 }, before: nil,
      after: { kind: "move", frames: 30, warp: "linear", enter: "right", leave: nil } },
  ["ComposeTransition(wipeleft, before=dissolve)", nil] =>
    { kind: "compose", frames: 60, trans: { kind: "crop", frames: 60, mode: "wipeleft" },
      before: { kind: "dissolve", frames: 30 }, after: nil },
  ['MultipleTransition([False, slower, Solid("#fff"), nope, True])', defs] =>
    { kind: "multiple", frames: 6, phases: [[{ kind: "dissolve", frames: 6 }, 'Solid("#fff")', "slower"],
                                            [{ kind: "none" }, "True", "nope"]] },
  ["MultipleTransition([False, dissolve])", nil] => nil }.each do |(src, d), want|
  got = Renpy.transition_spec(src, d)
  more_errors.push "transition_spec #{src.inspect}: #{got.inspect}" unless got == want
end
blocks = [0, 24, 30, 59].map { |f| Renpy.pixellate_block(f, 60, 5) }
more_errors.push "pixellate_block #{blocks.inspect}" unless blocks == [[false, 2], [false, 32], [true, 32], [true, 2]]
cmp = { trans: { kind: "dissolve", frames: 30 }, before: nil, after: { kind: "dissolve", frames: 30 } }
w = [0, 15, 30].map { |f| Renpy.compose_old_weight(cmp, f) }
more_errors.push "compose_old_weight #{w.inspect}" unless w == [1.0, 0.75, 0.0]
{ [[0, 0, 0, 0, 100, 40], -50, 0] => [50, 0, 50, 0, 50, 40],
  [[-50, 0, 0, 0, 100, 40], 50, 0] => [-50, 0, 0, 0, 100, 40],
  [[0, 0, 0, 0, 100, 40], 0, 10] => [0, 0, 0, 0, 100, 10],
  [[0, 0, 0, 0, 100, 40], 0, 0] => nil }.each do |(at, nx, ny), want|
  got = Renpy.clip_old(at, nx, ny, 100, 40)
  more_errors.push "clip_old #{at.inspect} #{nx},#{ny}: #{got.inspect}" unless got == want
end
more_errors.push "transition_call" unless Renpy.transition_call("renpy.transition(dissolve, layer='master')") ==
                                          ["transition", "dissolve", "master"] && Renpy.transition_call("renpy.pause(1)").nil?
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define slow = Dissolve(0.1)
    image a = "a.png"
    transform spin:
        linear 1.0 xalign 1.0
        repeat
    label start:
        scene with pixellate
        "a"
        scene with MultipleTransition([False, slow, Solid("#fff"), Pixellate(0.1, 2), True])
        "b"
        show a with ComposeTransition(dissolve, before=moveoutleft, after=moveinright)
        "c"
        with ImageDissolve("mask.png", 0.1, 8)
        "d"
        $ renpy.transition(dissolve)
        "e"
        show a at left
        $ renpy.with_statement(move)
        "f"
        scene with MultipleTransition([False, slow, "black", slow, True])
        "g"
        show a at spin
        with pushleft
        "h"
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    6.times do
      70.times { scene.update }
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
    end
    3.times { scene.update }
    2.times do
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
    end
    30.times { scene.update }
  end
  want = ["[RENPY-WITH] pixellate 5 steps 60 frames", "[RENPY-WITH] done at 60/60", "[RENPY-DIALOGUE] a",
          "[RENPY-WITH] multiple 2 phases 12 frames (MultipleTransition([False, slow, Solid(\"#fff\"), Pixellate(0.1, 2), True]))",
          "[RENPY-WITH] multiple: scene Solid(\"#fff\")", "[RENPY-WITH] dissolve 6 frames (slow)",
          "[RENPY-WITH] done at 6/6", "[RENPY-WITH] pixellate 2 steps 6 frames (Pixellate(0.1, 2))",
          "[RENPY-WITH] done at 6/6", "[RENPY-DIALOGUE] b", "[RENPY-MOVE] a 1280,720 -> 640,720",
          "[RENPY-WITH] compose dissolve before move leave left after move enter right 30 frames " \
          "(ComposeTransition(dissolve, before=moveoutleft, after=moveinright))",
          "[RENPY-WITH] done at 30/30", "[RENPY-DIALOGUE] c",
          "[RENPY-WITH] imagedissolve \"mask.png\" ramp 8 6 frames (ImageDissolve(\"mask.png\", 0.1, 8))",
          "[RENPY-WITH] done at 6/6", "[RENPY-DIALOGUE] d",
          "[RENPY-WITH] renpy.transition(dissolve) queued for the next interaction",
          "[RENPY-DIALOGUE] e", "[RENPY-WITH] dissolve 30 frames", "[RENPY-WITH] done at 30/30",
          "[RENPY-MOVE] a 640,720 -> 0,720", "[RENPY-WITH] move linear 30 frames", "[RENPY-WITH] done at 30/30",
          "[RENPY-DIALOGUE] f",
          "[RENPY-WITH] multiple 2 phases 12 frames (MultipleTransition([False, slow, \"black\", slow, True]))",
          "[RENPY-WITH] multiple: scene \"black\"", "[RENPY-WITH] dissolve 6 frames (slow)",
          "[RENPY-WITH] skipped at 4/6", "[RENPY-WITH] multiple: rest skipped", "[RENPY-DIALOGUE] g",
          "[RENPY-WITH] crop pushleft live layer 60 frames"]
  got = log.lines.map(&:chomp).select { |l| l.start_with?("[RENPY-WITH]", "[RENPY-DIALOGUE]", "[RENPY-MOVE]") }
  more_errors.push "run #{got.inspect}" unless got == want
end
if more_errors.empty?
  puts "== pixellate/image dissolve/compose/multiple"
  puts "  ok: specs through defines, block steps, compose weights, live-slide clip, sequences, renpy.transition"
else
  more_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# ATL: transform and show blocks parsed, the warpers, frame stepping with
# repeat, and the runtime playing a transform on a (stub, 0x0) sprite.
ATL_SRC = <<~RPY
  transform slide:
      left
      alpha 0.0 zoom 2
      linear 1.0 xalign 1.0 alpha 1.0
      pause 0.5
      0.25
      ease 0.5 pos (100, 0.5)
      repeat 2
      sideways:
          xpos 0
      bogus 1
  label start:
      show eileen at slide
      "one"
      show eileen:
          align (0.5, 0.0)
      "two"
      return
RPY
atl_errors = []
sc = nil
quietly { sc = Renpy::Script.parse(ATL_SRC, "atl.rpy") }
atl_errors.push "kinds #{sc.stmts.map(&:kind).inspect}" unless sc.stmts.map(&:kind) == %i[transform label show say show say return]
want = [[:inherit, "left"], [:set, [["alpha", 0.0], ["zoom", 2]]],
        [:interp, "linear", 1.0, [["xpos", 1.0], ["xanchor", 1.0], ["alpha", 1.0]], "linear 1.0 xalign 1.0 alpha 1.0"],
        [:pause, 0.5], [:pause, 0.25],
        [:interp, "ease", 0.5, [["xpos", 100], ["ypos", 0.5]], "ease 0.5 pos (100, 0.5)"], [:repeat, 2, 0]]
atl_errors.push "slide #{sc.transforms['slide'].inspect}" unless sc.transforms["slide"] == want
atl_errors.push "unknowns #{sc.unknowns.inspect}" unless sc.unknowns.map { |u| u[2] } == ["atl: sideways:", "atl: xpos 0", "atl: bogus 1"]
blk = sc.stmts[4]
atl_errors.push "show block #{blk.text.inspect} #{blk.who.inspect}" unless blk.text == "eileen" && blk.who == "atl.rpy:15"
atl_errors.push "block instrs" unless sc.transforms["atl.rpy:15"] == [[:set, [["xpos", 0.5], ["xanchor", 0.5], ["ypos", 0.0], ["yanchor", 0.0]]]]
{ ["linear", 0.25] => 0.25, ["ease", 0.25] => 0.1464466, ["easein", 1.0] => 1.0, ["easeout", 0.0] => 0.0 }.each do |(w, t), v|
  got = Renpy::ATL.warp(w, t)
  atl_errors.push "warp #{w} #{t}: #{got}" unless (got - v).abs < 1e-6
end
# A 24x32 image on 1280x720: `left` puts it at 0,688, zoom 2 at 0,656.
instrs = Renpy::ATL.expand(sc.transforms["slide"], sc.transforms)
pl = nil
log = quietly do
  pl = Renpy::ATL.new(instrs, "e slide", 1280, 720, 24, 32).advance(0.0)
  atl_errors.push "start #{pl.sprite.inspect}" unless pl.sprite[0, 4] == [0, 656, 0, 2]
  pl.advance(0.5)
  atl_errors.push "half #{pl.sprite.inspect}" unless pl.sprite[0, 4] == [616, 656, 128, 2]
  pl.advance(0.5 + 0.5 + 0.25 + 0.5)
  atl_errors.push "repeat restart #{pl.sprite.inspect}" unless pl.sprite[0, 4] == [0, 656, 0, 2] && !pl.done?
  pl.advance(2.75)
  atl_errors.push "repeat 2 end #{pl.sprite.inspect}" unless pl.done? && pl.sprite[0, 4] == [52, 296, 255, 2]
end
atl_errors.push "interp log #{log.inspect}" unless log.include?("[RENPY-ATL] e slide: linear 1.0 xalign 1.0 alpha 1.0 (0,656 -> 1232,656)")
atl_errors.push "end log" unless log.include?("[RENPY-ATL] e slide: end at 52,296") && log.scan("linear 1.0").size == 2
# A repeat with nothing timed ends instead of spinning.
quietly { pl = Renpy::ATL.new([[:set, [["alpha", 0.5]]], [:repeat, nil]], "e x", 1280, 720, 24, 32).advance(0.0) }
atl_errors.push "untimed repeat" unless pl.done? && pl.sprite[2] == 128
quietly { pl = Renpy::ATL.new([[:repeat, nil], [:pause, 1.0]], "e x", 1280, 720, 24, 32).advance(1.5) }
atl_errors.push "repeat before the timed step" unless pl.done?
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  Dir.mkdir("#{tmp}/game/images")
  File.write("#{tmp}/game/images/eileen.png", "")
  File.write("#{tmp}/game/script.rpy", ATL_SRC)
  log = quietly do
    proj = Renpy::Project.new(tmp)
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    70.times { scene.update }
    RGSS::Input.key = RGSS::Input::C
    scene.update
    RGSS::Input.key = nil
  end
  atl_errors.push "runtime at #{log.inspect}" unless log.include?("[RENPY-AT] eileen slide 0,720")
  atl_errors.push "runtime step" unless log.include?("[RENPY-ATL] eileen slide: linear 1.0 xalign 1.0 alpha 1.0 (0,720 -> 1280,720)")
  atl_errors.push "runtime block" unless log.include?("[RENPY-ATL] eileen (show block): end at 640,0")
  st = Renpy.parse_save(tmp, Renpy::AUTO_SLOT)
  atl_errors.push "saved at #{st['at'].inspect}" unless st["at"] == [["eileen", "script.rpy:15"]]
end
if atl_errors.empty?
  puts "== atl"
  puts "  ok: transform/show blocks, warpers, frame stepping, repeat, runtime"
else
  atl_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/defs.rpy", <<~RPY)
    python early:
        def parse_note(l):
            name = l.require(l.word)
            msg = l.require(l.string)
            l.expect_eol()
            return name + ": " + msg
        def show_note(msg):
            renpy.say(None, msg)
            renpy.say(None, "resumed")
        def parse_section(l):
            name = l.require(l.word)
            l.require(":")
            l.expect_eol()
            return name
        def section(name):
            renpy.say(None, name)
        renpy.register_statement("section", parse=parse_section, execute=section, block="script")
        renpy.register_statement("show note", parse=parse_note, execute=show_note)
  RPY
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    label start:
        show note bad "skip" extra
        section Intro:
            show note Sam "hi"
        "done"
  RPY
  log = quietly do
    proj = Renpy::Project.new(tmp)
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    RGSS::Input.key = RGSS::Input::C
    3.times { scene.update }
    RGSS::Input.key = nil
  end
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  unless said == ["Intro", "Sam: hi", "resumed", "done"] && log.include?("show note parse failed")
    warn "FAIL creator-defined statements #{log}"
    exit 1
  end
  puts "  ok: creator-defined statements parse, reject malformed arguments and resume after dialogue"
end

# The rest of the statement API: script read out of a block, the statement
# next picks, what runs behind a statement, labels, errors caught per line.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/01defs.rpy", <<~RPY)
    python early:
        def parse_pick(l):
            which = l.require(l.integer)
            l.require(":")
            l.expect_eol()
            l.expect_block("pick")
            ll = l.subblock_lexer()
            found = []
            while ll.advance():
                with ll.catch_error():
                    ll.require("on")
                    ll.require(":")
                    found.append(ll.subblock_lexer().renpy_block())
            return (int(which), found)
        def next_pick(p):
            return p[1][p[0]]
        renpy.register_statement("pick", parse=parse_pick, next=next_pick, block=True)

        def parse_lines(l):
            l.require(":")
            ll = l.subblock_lexer()
            rv = []
            while ll.advance():
                rv.append(ll.renpy_statement())
            return rv
        renpy.register_statement("last of", parse=parse_lines, next=lambda p: p[-1], block=True)

        def parse_times(l):
            n = l.simple_expression()
            l.require(":")
            return {"n": n, "left": None}
        def next_times(p, block):
            if p["left"] is None:
                p["left"] = eval(p["n"])
            p["left"] -= 1
            return block if p["left"] >= 0 else None
        def after_times(p):
            if p["left"] > 0:
                renpy.jump("times_" + p["n"])
            renpy.say(None, "times over")
        renpy.register_statement("times", parse=parse_times, next=next_times, post_execute=after_times,
                                 label=lambda p: "times_" + p["n"], block="script")

        def parse_tell(l):
            who = l.image_name_component()
            state = l.checkpoint()
            l.keyword("nothing")
            l.revert(state)
            args = l.arguments()
            pos, kw = args.evaluate()
            return "%s %s %s %s %s" % (who, pos[0], kw["b"], l.delimited_python(":"), l.match(":.*"))
        renpy.register_statement("tell", parse=parse_tell, execute=lambda p: renpy.say(None, p))
        renpy.register_statement("setup", parse=lambda l: l.rest(), execute_init=lambda p: setup.append(p))
    define setup = []
  RPY
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    label start:
        pick 1:
            on:
                "zero"
            off:
                "bad line"
            on:
                $ n = 2
                while n > 0:
                    "one [n]"
                    $ n -= 1
                if n == 0:
                    pick 0:
                        on:
                            "nested"
                else:
                    "wrong"
        "after pick"
        last of:
            "first"
            "last"
        times 3:
            "again"
            if True:
                "and again"
        tell 2d (1 + 1, b="x:y") f("a:b").c: rest
        setup done
        "shown" (interact=False)
        "end [setup]"
        return
  RPY
  log = quietly do
    proj = Renpy::Project.new(tmp)
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    RGSS::Input.key = RGSS::Input::C
    16.times { scene.update }
    RGSS::Input.key = nil
  end
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  want = ["one 2", "one 1", "nested", "after pick", "last", "again", "and again", "again", "and again", "again", "and again", "times over",
          '2d 2 x:y f("a:b").c : rest', "shown", "end ['done']"]
  unless said == want && log.include?("expected 'on' (line 5)")
    warn "FAIL creator-defined statement blocks #{said.inspect}\n#{log}"
    exit 1
  end
  puts "  ok: creator-defined statements read blocks, choose the next statement and run behind it"
end

# ATL events through the interpreter: a re-show plays `on replace`, a hide
# keeps the sprite until `on hide` ends, a show of the tag cuts it short;
# {space}/{vspace} widen and lower the say's text.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  Dir.mkdir("#{tmp}/game/images")
  File.write("#{tmp}/game/images/eileen.png", "")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    transform fade:
        on show:
            xpos 10
        on replace:
            parallel:
                xpos 20
            parallel:
                choice:
                    ypos 30
        on replaced:
            linear 0.05 xpos 100
        on hide:
            linear 0.1 alpha 0.0
    label start:
        show eileen at fade
        show eileen at fade
        hide eileen
        "a{space=40}b{vspace=60}c"
        show eileen at fade
        hide eileen
        show eileen
        "end"
        return
  RPY
  ev_errors = []
  scene = nil
  log = quietly do
    proj = Renpy::Project.new(tmp)
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    held = scene.instance_variable_get(:@hiding)
    ev_errors.push "not held #{held.inspect}" unless held.is_a?(Hash) && held.key?("eileen")
    old = held.values.find { |entry| entry[3] == "replaced" }
    ev_errors.push "replacement lost its own sprite" unless old && old[0] != held["eileen"][0]
    scene.update
    ev_errors.push "outgoing motion" unless old && old[0].x > 10 && old[0].x < 100
    3.times { scene.update }
    ev_errors.push "independent exits" unless held.keys == ["eileen"]
    6.times { scene.update }
    ev_errors.push "outgoing sprites leaked" unless held.empty?
    rows = scene.send(:wrap_runs, RGSS::Bitmap.new(400, 400), 400, Renpy.expand_text("a{space=40}b{vspace=60}c"))
    ev_errors.push "vspace rows #{rows.inspect}" unless rows.size >= 3 && rows[0].size == 3 && rows.last == [["c", {}]]
    ev_errors.push "space width" unless scene.send(:run_width, nil, "  ", { space: 40 }) == 80
    RGSS::Input.key = RGSS::Input::C
    scene.update
    RGSS::Input.key = nil
  end
  %w[[RENPY-AT]\ eileen\ fade\ 10, [RENPY-AT]\ eileen\ fade\ 20, [RENPY-HIDE]\ eileen\ (on\ hide\ plays\ first)
     [RENPY-HIDE]\ eileen:\ on\ hide\ ended].each do |want|
    ev_errors.push "missing #{want}" unless log.include?(want)
  end
  ev_errors.push "second hide not cut short" unless log.scan("(on hide plays first)").size == 2 && log.scan("on hide ended").size == 1
  ev_errors.push "text tags logged #{log.inspect}" if log.include?("unknown tag {space}") || log.include?("unknown tag {vspace}")
  if ev_errors.empty?
    puts "== atl events"
    puts "  ok: on show/replace/replaced/hide in the interpreter, parallel+choice, hide held then dropped, {space}/{vspace}"
  else
    ev_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Image attributes through the interpreter: say attributes on a hidden and
# a shown tag (side image following), temporary ones put back after the
# line, a say `with`, a layered image, an `image x:` animation, a
# parameterised transform, `init offset` and a local label.
ATTR_SRC = <<~RPY
  define e = Character("E", image="eileen")
  image eileen happy = "a.png"
  image eileen sad = "b.png"
  image side eileen = "a.png"
  image side eileen sad = "b.png"
  image blink:
      "a.png"
      pause 0.1
      "b.png"
      pause 0.1
      repeat
  layeredimage hero:
      always:
          "a.png"
      group face:
          attribute calm default "b.png"
          attribute angry "c.png"
  transform nudge(x=0.5):
      xalign x
  init offset = 1
  label start:
      e happy "Not shown yet."
      show eileen happy
      e sad "Now sad."
      e @ happy "Briefly happy."
      "Still sad." with dissolve
      show hero
      show hero angry at nudge(0.0)
      show blink
      call .sub
      "End."
      return
  label .sub:
      "In sub."
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", ATTR_SRC)
  %w[a b c].each { |n| File.write("#{tmp}/game/#{n}.png", "") }
  attr_errors = []
  proj = Renpy::Project.new(tmp)
  attr_errors.push "unknowns #{proj.unknowns.inspect}" unless proj.unknowns.empty?
  quit = false
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> { quit = true })
    12.times do
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
      8.times { scene.update }
    end
  end
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  want = ["E: Not shown yet.", "E: Now sad.", "E: Briefly happy.", "Still sad.", "In sub.", "End."]
  attr_errors.push "dialogue #{said.inspect}, want #{want.inspect}" unless said == want
  ["[RENPY-ATTR] eileen not shown; side image takes happy", "[RENPY-SIDE] eileen -> side eileen",
   "[RENPY-ATTR] eileen happy -> eileen sad", "[RENPY-SHOW] eileen sad -> game/b.png",
   "[RENPY-SIDE] eileen -> side eileen sad", "[RENPY-ATTR] eileen sad -> eileen happy",
   "[RENPY-ATTR] eileen temporary attributes end -> eileen sad", "[RENPY-WITH] dissolve 30 frames",
   "[RENPY-IMAGE] hero: layers game/a.png + game/b.png", "[RENPY-ATTR] hero -> hero angry",
   "[RENPY-IMAGE] hero angry: layers game/a.png + game/c.png", "[RENPY-AT] hero nudge(0.0) 0,720",
   "[RENPY-ANIM] blink: 2 frames", "[RENPY-ANIM] transform frame 2: b.png"].each do |line|
    attr_errors.push "log lacks #{line}" unless log.include?(line)
  end
  attr_errors.push "temporary attributes not put back" unless log.scan("[RENPY-SHOW] eileen sad -> game/b.png").size == 2
  attr_errors.push "script did not end" unless quit
  if attr_errors.empty?
    puts "== image attributes"
    puts "  ok: say attributes, side image, temporary attributes, say with, layeredimage, ATL image, transform parameters"
  else
    attr_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Remembered say attributes picked up by the next show, an ambiguous show
# logged and skipped, and `show layer` / `camera` transforms drawing the
# master layer moved and zoomed, then cleared.
EDGE_SRC = <<~RPY
  define e = Character("E", image="eileen")
  image eileen happy = "a.png"
  image eileen sad = "b.png"
  image side eileen = "a.png"
  image side eileen sad = "b.png"
  image lucy happy coat = "a.png"
  image lucy happy hat = "b.png"
  image lucy coat hat = "a.png"
  transform zoomy:
      zoom 2.0 xoffset 10
  label start:
      e sad "Off screen."
      show eileen
      show lucy coat hat
      show lucy happy
      "After the ambiguous show."
      show layer master at zoomy
      "Zoomed layer."
      camera:
          xoffset 5 yoffset 3
      "Camera moved."
      show layer master
      camera
      "Cleared."
      hide eileen
      show eileen
      "No memory."
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", EDGE_SRC)
  %w[a b].each { |n| File.write("#{tmp}/game/#{n}.png", "") }
  edge_errors = []
  proj = Renpy::Project.new(tmp)
  edge_errors.push "unknowns #{proj.unknowns.inspect}" unless proj.unknowns.empty?
  quit = false
  moved = nil
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> { quit = true })
    8.times do
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
      3.times { scene.update }
      next unless moved.nil? && $stderr.string.include?("[RENPY-DIALOGUE] Camera moved.")
      spr = scene.instance_variable_get(:@shown)["eileen"]
      shown = [spr.x, spr.y]
      scene.send(:unplace_layers)
      moved = shown + [spr.x, spr.y]
    end
  end
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  want = ["E: Off screen.", "After the ambiguous show.", "Zoomed layer.", "Camera moved.", "Cleared.", "No memory."]
  edge_errors.push "dialogue #{said.inspect}, want #{want.inspect}" unless said == want
  ["[RENPY-ATTR] eileen not shown; side image takes sad", "[RENPY-ATTR] eileen (remembered sad) -> eileen sad",
   "[RENPY-SHOW] eileen sad -> game/b.png",
   "[RENPY] show: Showing 'lucy happy' is ambiguous, possible images include: lucy happy coat, lucy happy hat; not shown",
   "[RENPY-LAYER] master show layer: origin 10,0 zoom 2 rotate 0 alpha 1",
   "[RENPY-LAYER] master camera: origin 15,3 zoom 2 rotate 0 alpha 1",
   "[RENPY-LAYER] master show layer cleared", "[RENPY-LAYER] master camera cleared",
   "[RENPY] show: no image for \"eileen\""].each do |line|
    edge_errors.push "log lacks #{line}" unless log.include?(line)
  end
  edge_errors.push "ambiguous lucy shown" if log.include?("[RENPY-SHOW] lucy happy")
  # default puts the (stub, 0x0) sprite at 640,720; the layer doubles it and the camera adds 5,3.
  edge_errors.push "layer placement #{moved.inspect}" unless moved == [1295, 1443, 640, 720]
  edge_errors.push "script did not end" unless quit
  if edge_errors.empty?
    puts "== image edges"
    puts "  ok: remembered say attributes, ambiguous show, show layer and camera transforms"
  else
    edge_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# A scene placed by a transform or an ATL block is an image of the master
# layer, and an empty scene takes the plain background away.
SCENE_AT_SRC = <<~RPY
  image bg room = "a.png"
  transform far:
      zoom 0.5 xpos 100
  label start:
      scene bg room
      "Plain."
      scene bg room at far
      "Placed."
      scene bg room:
          xpos 30 ypos 40
      "Block."
      scene bg room
      "Plain again."
      scene
      "Empty."
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", SCENE_AT_SRC)
  File.write("#{tmp}/game/a.png", "")
  proj = Renpy::Project.new(tmp)
  at_errors = []
  at_errors.push "unknowns #{proj.unknowns.inspect}" unless proj.unknowns.empty?
  got = []
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    5.times do
      spr = scene.instance_variable_get(:@shown)["bg"]
      got.push([!scene.instance_variable_get(:@bg_rel).nil?, spr.nil? ? nil : [spr.x, spr.y]])
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
      3.times { scene.update }
    end
  end
  want = [[true, nil], [false, [100, 0]], [false, [30, 40]], [true, nil], [false, nil]]
  at_errors.push "backgrounds #{got.inspect}" unless got == want
  at_errors.push "unread lines" if log.include?("not understood")
  if at_errors.empty?
    puts "== scene transforms"
    puts "  ok: scene at a transform, a scene ATL block, an empty scene"
  else
    at_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# A perspective camera: the layer's map halfway through its move, an image
# that stands in space, and the layer flat again once the camera is cleared.
STAGE_SRC = <<~RPY
  image card = "a.png"
  label start:
      camera:
          perspective (1, 500, 9000)
          linear 1.0 xpos 100
      show card at center:
          zpos 250
          matrixtransform RotateMatrix(0, 0, 0)
          linear 1.0 matrixtransform RotateMatrix(0, 0, 90)
      "Moving."
      camera
      hide card
      "Flat."
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", STAGE_SRC)
  File.write("#{tmp}/game/a.png", "")
  proj = Renpy::Project.new(tmp)
  stage_errors = []
  stage_errors.push "unknowns #{proj.unknowns.inspect}" unless proj.unknowns.empty?
  scene = nil
  sp = nil
  stand = nil
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    30.times { scene.update }
    sp = scene.send(:layer_space, "master")
    stand = scene.send(:sprite_stand, scene.instance_variable_get(:@shown)["card"], sp)
    RGSS::Input.key = RGSS::Input::C
    scene.update
    RGSS::Input.key = nil
    3.times { scene.update }
  end
  # The point (690, 360) of the camera's plane is in its middle.
  mid = Renpy::Stage.point(Renpy::Stage.plane(sp[:m], [1.0, 0.0, 0.0, 0.0, 1.0, 0.0]), 690, 360).map { |v| v.round(3) }
  stage_errors.push "middle #{mid.inspect}" unless mid == [640.0, 360.0, 1.0]
  # The card is at 640,720, halfway to the camera and turned by 45 degrees.
  got = [stand[0].round(4), stand[3].round(3), stand[11]]
  c = Math.cos(Math::PI / 4)
  want = [c.round(4), (640 - 640 * c + 720 * c).round(3), 250.0]
  stage_errors.push "card #{got.inspect}, want #{want.inspect}" unless got == want
  stage_errors.push "still on the stage" unless scene.send(:layer_space, "master").nil?
  stage_errors.push "no perspective line" unless log.include?("[RENPY-LAYER] master camera: perspective 1 500 9000")
  if stage_errors.empty?
    puts "== 3D stage"
    puts "  ok: a perspective camera, an image in space, both cleared"
  else
    stage_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# A glTF model: the stage takes it with no camera, puts it where its image
# stands, and lets go of it with the image.
MODEL_SRC = <<~RPY
  init python:
      renpy.register_shader("my.lit", variables="""
          uniform vec4 u_color_diffuse; uniform vec4 u_glow; uniform sampler2D u_tex_diffuse;
          attribute vec2 a_tex_coord; varying vec2 v_tex_coord;
      """, vertex_200="v_tex_coord = a_tex_coord;", fragment_200="""
          gl_FragColor = texture2D(u_tex_diffuse, v_tex_coord) * u_color_diffuse + u_glow;
      """)
  image tri = GLTFModel("m/tri.gltf", shader="renpy.texture", zoom=50)
  image lit = GLTFModel("m/tri.gltf", shader="my.lit", zoom=50, u_glow=(0, 0, .5, 0))
  screen m():
      fixed at Transform(perspective=True):
          add GLTFModel("m/tri.gltf", shader="my.lit", zoom=60) xpos 200 ypos 200
      fixed at Transform(perspective=True, gl_depth=True):
          add "tri" xpos 400 ypos 200
          add GLTFModel("m/tri.gltf", shader="renpy.texture", zoom=70) xpos 200 ypos 200
  label start:
      show tri:
          xpos 300
          ypos 200
      "A model."
      hide tri
      "None."
      show lit:
          xpos 300
          ypos 200
      "Lit."
      hide lit
      show screen m
      "In a screen."
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  Dir.mkdir("#{tmp}/game/m")
  File.write("#{tmp}/game/script.rpy", MODEL_SRC)
  File.binwrite("#{tmp}/game/m/tri.bin", [0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0].pack("e*"))
  File.write("#{tmp}/game/m/tri.gltf", <<~JSON)
    {"asset": {"version": "2.0"}, "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0}],
     "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}], "buffers": [{"uri": "tri.bin", "byteLength": 36}],
     "bufferViews": [{"buffer": 0, "byteLength": 36}],
     "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0]}]}
  JSON
  drawn = []
  RGSS::Bitmap.define_method(:_mesh_blt) do |meshes, near, far, _keep = false|
    drawn.push([meshes, near, far])
    true
  end
  proj = Renpy::Project.new(tmp)
  model_errors = []
  model_errors.push "unknowns #{proj.unknowns.inspect}" unless proj.unknowns.empty?
  scene = nil
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    3.times { scene.update }
  end
  if drawn.size == 1
    m = drawn[0][0][0]
    # Its corner at the image's place, x to the right and y up, 50 long.
    at = [[0, 0, 0], [1, 0, 0], [0, 1, 0]].map { |p| Renpy::Model.moved(m[5], p)[0, 2] }
    side = [at[1][0] - at[0][0], at[1][1] - at[0][1], at[2][0] - at[0][0], at[2][1] - at[0][1]].map { |v| v.round(3) }
    model_errors.push "sides #{side.inspect}" unless side == [50.0, 0.0, 0.0, -50.0]
    model_errors.push "corner #{at[0].inspect}" unless at[0].map { |v| v.round(3) } == [1.0, 51.0]
  else
    model_errors.push "drawn #{drawn.size} times: #{log}"
  end
  quietly do
    RGSS::Input.key = RGSS::Input::C
    scene.update
    RGSS::Input.key = nil
    3.times { scene.update }
  end
  model_errors.push "still on the stage" unless scene.send(:layer_space, "master").nil?
  shaded = []
  RGSS::Bitmap.define_method(:_shade_meshes) do |meshes, _scale, _add, _keep|
    shaded.push(meshes)
    false
  end
  drawn.clear
  log = quietly do
    RGSS::Input.key = RGSS::Input::C
    scene.update
    RGSS::Input.key = nil
    3.times { scene.update }
  end
  if shaded.size == 1
    text = shaded[0][0][2].split("\n")
    ["u_color_diffuse 1.0 1.0 1.0 1.0", "u_glow 0.0 0.0 0.5 0.0"].each { |l| model_errors.push "no #{l}" unless text.include?(l) }
    model_errors.push "samplers #{shaded[0][0][3].inspect}" unless shaded[0][0][3][0] == "u_tex_diffuse"
  else
    model_errors.push "shaded #{shaded.size} times"
  end
  model_errors.push "no plain light instead: #{log}" unless drawn.size == 1 && !drawn[0][0][0][2].nil? && log.include?("in a plain light")
  shaded.clear
  drawn.clear
  RGSS::Bitmap.define_method(:width) { 1280 }
  RGSS::Bitmap.define_method(:height) { 720 }
  log = quietly do
    RGSS::Input.key = RGSS::Input::C
    scene.update
    RGSS::Input.key = nil
    3.times { scene.update }
  end
  model_errors.push "in a screen: shaded #{shaded.size} times: #{log}" unless shaded.size == 1
  model_errors.push "in a screen: drawn #{drawn.map { |d| d[0].size }.inspect}" unless drawn.map { |d| d[0].size } == [1, 2]
  RGSS::Bitmap.define_method(:_shade_meshes) { |_meshes, _scale, _add, _keep| false }
  %i[_mesh_blt width height].each { |name| RGSS::Bitmap.remove_method(name) }
  if model_errors.empty?
    puts "== glTF model"
    puts "  ok: a model placed on the stage and hidden; its own shader, also in a screen, and a plain light without GL"
  else
    model_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Transform objects in an `at` clause, and several transforms at once.
AT_SRC = <<~RPY
  define dim = Transform(alpha=0.5, matrixcolor=InvertMatrix(1.0))
  image card = "a.png"
  transform grow:
      linear 1.0 zoom 3.0
  transform drift(d):
      linear 1.0 xoffset d
  init python:
      def fall(trans, st, at):
          trans.yoffset = int(st * 60)
          return 0
      def tall(n):
          return Transform(yzoom=n)
  label start:
      show card at Transform(xpos=100, ypos=200, anchor=(0, 0), crop=(0, 0, 40, 30))
      show card as b at left, dim, tall(2.0), grow, drift(60)
      show card as c at Transform(function=fall), drift(60):
          alpha 0.25
      show card as d at Transform("a.png", zoom=2.0), missing
      "Shown."
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", AT_SRC)
  File.write("#{tmp}/game/a.png", "")
  proj = Renpy::Project.new(tmp)
  at_errors = []
  at_errors.push "unknowns #{proj.unknowns.inspect}" unless proj.unknowns.empty?
  scene = nil
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    30.times { scene.update }
  end
  atl = scene.instance_variable_get(:@atl)
  got = atl["card"].sprite
  at_errors.push "inline #{got.inspect}" unless got[0, 2] == [100, 200] && got[5] == [0, 0, 40, 30]
  b = atl["b"]
  m = b.passes(100, 100).last
  state = [b.alpha, m[:m][0].round(3), m[:m][5].round(3), b.placed(100, 100)["xoffset"].round(3), m[:fx][0].nil?]
  at_errors.push "several #{state.inspect}" unless state == [0.5, 2.0, 4.0, 30.0, false]
  c = atl["c"].placed(100, 100)
  at_errors.push "function #{c.inspect} #{atl['c'].alpha}" unless c["yoffset"] > 20 && c["xoffset"].round(3) == 30.0 && atl["c"].alpha == 0.25
  at_errors.push "a Transform with a child" unless atl.key?("d") && atl["d"].zoom_x == 2.0
  at_errors.push "missing not logged" unless log.include?('[RENPY] at: unknown transform "missing"; not applied')
  if at_errors.empty?
    puts "== transforms of an at clause"
    puts "  ok: Transform objects inline, named and returned; several at once, over a block"
  else
    at_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# An image under nested transforms comes back from a save slot and a rollback
# under both of them.
NEST_STATE_SRC = <<~RPY
  image card = "a.png"
  transform half:
      zoom 0.5
  transform grow:
      zoom 3.0 alpha 0.5
  label start:
      show card at left, half, grow
      "One."
      "Two."
      hide card
      "Three."
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", NEST_STATE_SRC)
  File.write("#{tmp}/game/a.png", "")
  ns_errors = []
  proj = Renpy::Project.new(tmp)
  scene = nil
  look = lambda do |sc|
    nest = sc.instance_variable_get(:@atl)["card"]
    next nil if nest.nil?
    # The stand-in image has no size of its own.
    m = nest.passes(100, 80).last[:m]
    [nest.class, nest.alpha, [m[0], m[5], m[3], m[7]].map { |v| v.round(3) }]
  end
  press = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
      3.times { scene.update }
    end
  end
  quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    20.times { scene.update }
  end
  want = look.call(scene)
  ns_errors.push "shown #{want.inspect}" unless want == [Renpy::Nest, 0.5, [1.5, 1.5, 0.0, 600.0]]
  press.call(RGSS::Input::C)
  saved = Renpy.parse_save(tmp, Renpy::AUTO_SLOT)
  loaded = nil
  quietly do
    loaded = RenpyVN::PlayScene.new(proj, proj.stmts, saved["pc"].to_i, -> {}, saved)
    3.times { loaded.update }
  end
  ns_errors.push "loaded #{look.call(loaded).inspect}, want #{want.inspect}" unless look.call(loaded) == want
  press.call(RGSS::Input::C)
  ns_errors.push "not hidden" unless look.call(scene).nil?
  press.call(RGSS::Input::L)
  ns_errors.push "rolled back #{look.call(scene).inspect}, want #{want.inspect}" unless look.call(scene) == want
  if ns_errors.empty?
    puts "== nested transforms"
    puts "  ok: shown, from a save slot and across rollback"
  else
    ns_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# A transform shown on an image that has one goes on from what that set; with
# neither a position nor an image before it, it stands in the top left corner.
KEPT_STATE_SRC = <<~RPY
  image card = "a.png"
  transform small:
      zoom 0.25 xpos 200 matrixcolor TintMatrix("#f00")
  transform low:
      ypos 300
  label start:
      show card at small
      "One."
      show card at low
      "Two."
      show card at right
      "Three."
      hide card
      show card
      show card at low
      "Four."
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", KEPT_STATE_SRC)
  File.write("#{tmp}/game/a.png", "")
  kept_errors = []
  proj = Renpy::Project.new(tmp)
  scene = nil
  look = lambda do |sc|
    pl = sc.instance_variable_get(:@atl)["card"]
    spr = sc.instance_variable_get(:@shown)["card"]
    [spr.x, spr.y, pl.nil? ? nil : [pl.zoom, pl.matrix.nil?]]
  end
  press = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
      3.times { scene.update }
    end
  end
  quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    20.times { scene.update }
  end
  want = [[200, 0, [0.25, false]], [200, 300, [0.25, false]], [1280, 720, [0.25, false]], [640, 300, [1.0, true]]]
  want.each_with_index do |w, i|
    press.call(RGSS::Input::C) if i > 0
    kept_errors.push "line #{i + 1}: #{look.call(scene).inspect}, want #{w.inspect}" unless look.call(scene) == w
    saved = Renpy.parse_save(tmp, Renpy::AUTO_SLOT)
    loaded = nil
    quietly do
      loaded = RenpyVN::PlayScene.new(proj, proj.stmts, saved["pc"].to_i, -> {}, saved)
      3.times { loaded.update }
    end
    kept_errors.push "line #{i + 1} loaded #{look.call(loaded).inspect}, want #{w.inspect}" unless look.call(loaded) == w
  end
  2.times { press.call(RGSS::Input::L) }
  kept_errors.push "rolled back #{look.call(scene).inspect}, want #{want[1].inspect}" unless look.call(scene) == want[1]
  if kept_errors.empty?
    puts "== kept transforms"
    puts "  ok: carried to the next transform, from a save slot and across rollback"
  else
    kept_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Layer transforms in a save slot and across rollback: `show layer` and
# `camera` (master and screens) come back with their ATL run on to the
# saved frame, a rotated image turns again, scene still drops `show layer`.
LAYER_STATE_SRC = <<~RPY
  image tilted = Transform("a.png", rotate=45)
  transform drift:
      linear 1.0 xoffset 60
  label start:
      show tilted
      show layer master at drift
      camera:
          zoom 2.0
      show layer screens at drift
      show layer nowhere at drift
      "One."
      "Two."
      scene
      "Three."
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", LAYER_STATE_SRC)
  File.write("#{tmp}/game/a.png", "")
  ls_errors = []
  proj = Renpy::Project.new(tmp)
  ls_errors.push "unknowns #{proj.unknowns.inspect}" unless proj.unknowns.empty?
  scene = nil
  press = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
    end
  end
  map = ->(sc) { sc.send(:layer_map, "master").map { |v| v.round(3) } }
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  ls_errors.push "unknown layer applied" unless log.include?("[RENPY] show layer nowhere: no such layer; not applied")
  quietly { 20.times { scene.update } }
  press.call(RGSS::Input::C)
  # Saved at "Two." after 20 frames: the drift is a third of the way, under the 2x camera.
  saved = Renpy.parse_save(tmp, Renpy::AUTO_SLOT)
  # The camera block ended at its first frame; its frame count stops there.
  want_rows = [["show_layer", "20", "", "master at drift"], ["camera", "0", "script.rpy:7", "master"],
               ["show_layer", "20", "", "screens at drift"]]
  ls_errors.push "saved rows #{saved['layers'].inspect}" unless saved["layers"] == want_rows
  loaded = nil
  log = quietly { loaded = RenpyVN::PlayScene.new(proj, proj.stmts, saved["pc"].to_i, -> {}, saved) }
  ls_errors.push "loaded map #{map.call(loaded).inspect}" unless map.call(loaded) == [2.0, 0.0, 20.0, 0.0, 1.0]
  ls_errors.push "loaded rows #{loaded.send(:layer_rows).inspect}" unless loaded.send(:layer_rows).size == 3
  ls_errors.push "load log #{log}" unless log.include?("[RENPY-LAYER] restore show_layer master at drift at frame 20")
  ls_errors.push "loaded tilted not turned" unless loaded.instance_variable_get(:@turned)["tilted"] == [45.0, true]
  log = press.call(RGSS::Input::L)
  ls_errors.push "rollback log #{log}" unless log.include?("[RENPY-LAYER] restore show_layer master at drift at frame 0") &&
                                              !log.include?("scene clears")
  # Back at frame 0, then the rollback's own frame steps it once.
  ls_errors.push "rolled back map #{map.call(scene).inspect}" unless map.call(scene) == [2.0, 0.0, 1.0, 0.0, 1.0]
  ls_errors.push "rolled back tilted not turned" unless scene.instance_variable_get(:@turned)["tilted"] == [45.0, true]
  press.call(RGSS::Input::C)
  log = press.call(RGSS::Input::C)
  ls_errors.push "scene log #{log}" unless log.include?("[RENPY-LAYER] master: scene clears the show layer transform")
  kinds = scene.send(:layer_rows).map { |r| [r[0], r[3]] }
  ls_errors.push "after scene #{kinds.inspect}" unless kinds == [%w[camera master], ["show_layer", "screens at drift"]]
  if ls_errors.empty?
    puts "== layer state"
    puts "  ok: show layer and camera in a save slot and across rollback, a restored rotated image, scene"
  else
    ls_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# The screen language subset: a Ren'Py-template-shaped screens.rpy parses
# without a single unknown statement, the subset's tree and rows come out
# as written, and `call screen` runs actions through the interpreter.
SCREENS_SRC = <<~RPY
  screen say(who, what):
      style_prefix "say"
      window:
          id "window"
          if who is not None:
              window:
                  id "namebox"
                  text who id "who"
          text what id "what"
      use quick_menu
  screen choice(items):
      style_prefix "choice"
      vbox:
          for i in items:
              textbutton i.caption action i.action
  screen navigation():
      vbox:
          xpos 60
          yalign 0.5
          spacing 10
          textbutton _("Start") action Start()
          key "game_menu" action ShowMenu("save")
  screen ask():
      frame:
          xalign 0.25
          vbox:
              spacing 6
              label "Mood [mood]"
              textbutton "Off"
              textbutton "Set" action SetVariable("mood", "set")
              if mood == "set":
                  textbutton "Go" action [NullAction(), Return(5)]
              else:
                  text "locked"
              null height 4
              textbutton "Away" action Jump("away")
RPY
screen_errors = []
sc = Renpy::Script.parse(SCREENS_SRC)
screen_errors.push "screen lines became statements #{sc.stmts.map(&:kind).inspect}" unless sc.stmts.empty?
screen_errors.push "screens #{sc.screens.keys.inspect}" unless sc.screens.keys == %w[say choice navigation ask]
%w[say choice navigation].each do |n|
  screen_errors.push "#{n} ignored #{sc.screens[n].ignored.inspect}" unless sc.screens[n].ignored.empty?
end
got = Renpy.screen_problems(sc.screens["say"], sc.screens)
screen_errors.push "say problems #{got.inspect}" unless got == ["say: use quick_menu: no such screen"]
screen_errors.push "say params" unless sc.screens["say"].params == [["who", nil], ["what", nil]]
ask = sc.screens["ask"]
screen_errors.push "ask ignored #{ask.ignored.inspect}" unless ask.ignored.empty?
frame = ask.root.children[0]
vbox = frame.children[0]
screen_errors.push "ask tree" unless frame.kind == :frame && frame.props == { "xalign" => "0.25" } &&
                                    vbox.kind == :vbox &&
                                    vbox.children.map(&:kind) == %i[label textbutton textbutton if else null textbutton]
nav = sc.screens["navigation"].root.children[0]
screen_errors.push "nav props #{nav.props.inspect}" unless nav.props == { "xpos" => "60", "yalign" => "0.5", "spacing" => "10" }
screen_errors.push "nav button" unless nav.children[0].arg == '_("Start")' && nav.children[0].props["action"] == "Start()"
# Layout with 10px-per-character text, 28px rows and 24x32 images.
LAYOUT_CTX = { measure: ->(s, _size) { [s.size * 10, 28] }, image: ->(_n) { [24, 32] } }.freeze
def lay(screens, name, store, pos = [])
  sc = screens[name]
  ctx = LAYOUT_CTX.merge(store: store, screens: screens, timers: [], keys: [])
  scope = Renpy::ScreenScope.new(Renpy.screen_bind(sc, pos, {}, store), store, store)
  items = Renpy.screen_layout(sc, scope, ctx, 1280, 720).map { |it| [it.kind, it.x, it.y, it.w, it.h, it.text, it.action] }
  [items, ctx]
end
# frame xalign 0.25 (60 wide: it has no padding of its own) around a spacing-6 vbox.
items, = lay(sc.screens, "ask", { "mood" => "x" })
want = [[:frame, 305, 0, 60, 174, nil, nil], [:text, 305, 0, 60, 28, "Mood x", nil],
        [:button, 305, 34, 30, 28, "Off", nil], [:button, 305, 68, 30, 28, "Set", 'SetVariable("mood", "set")'],
        [:text, 305, 102, 60, 28, "locked", nil], [:button, 305, 146, 40, 28, "Away", 'Jump("away")']]
screen_errors.push "ask layout #{items.inspect}" unless items == want
items, = lay(sc.screens, "ask", { "mood" => "set" })
screen_errors.push "if branch layout" unless items[4][5..] == ["Go", "[NullAction(), Return(5)]"]
LAYOUT_SRC = <<~RPY
  screen boxes(title, n=2):
      default picked = 0
      $ doubled = n * 2
      hbox:
          xpos 100 ypos 50
          spacing 10
          text title
          text "[doubled] [picked]"
          add "eileen"
      grid 2 2:
          ypos 200
          spacing 4
          for i, name in enumerate(["a", "bb", "ccc"]):
              textbutton name action SetScreenVariable("picked", i + 1)
          null
      side "l c":
          align (1.0, 1.0)
          text "L"
          vbox:
              text "C1"
              text "C2"
      use row("x"):
          text "inside"
      timer 0.5 action Return("t")
      key "K_ESCAPE" action Return("esc")
      imagebutton idle "eileen" hover "eileen happy" action Return("img") pos (600, 600)
  screen row(label):
      frame:
          xalign 0.5
          has hbox
          spacing 2
          text label
          transclude
RPY
lsc = Renpy::Script.parse(LAYOUT_SRC)
screen_errors.push "layout ignored #{lsc.screens['boxes'].ignored.inspect}" unless lsc.screens["boxes"].ignored.empty?
screen_errors.push "layout problems" unless Renpy.screen_problems(lsc.screens["boxes"], lsc.screens).empty?
items, ctx = lay(lsc.screens, "boxes", {}, ["T"])
want = [[:text, 100, 50, 10, 28, "T", nil], [:text, 120, 50, 30, 28, "4 0", nil], [:image, 160, 50, 24, 32, "eileen", nil],
        [:button, 0, 200, 10, 28, "a", 'SetScreenVariable("picked", i + 1)'],
        [:button, 34, 200, 20, 28, "bb", 'SetScreenVariable("picked", i + 1)'],
        [:button, 0, 232, 30, 28, "ccc", 'SetScreenVariable("picked", i + 1)'],
        [:text, 1250, 664, 10, 28, "L", nil], [:text, 1260, 664, 20, 28, "C1", nil], [:text, 1260, 692, 20, 28, "C2", nil],
        [:frame, 604, 0, 72, 28, nil, nil], [:text, 604, 0, 10, 28, "x", nil], [:text, 616, 0, 60, 28, "inside", nil],
        [:imagebutton, 600, 600, 24, 32, "eileen", 'Return("img")']]
screen_errors.push "boxes layout #{items.inspect}" unless items == want
screen_errors.push "timers/keys" unless ctx[:timers].size == 1 && ctx[:keys].size == 1
got = Renpy.screen_actions('[SetVariable("a", [1, 2]), Return()]')
screen_errors.push "actions #{got.inspect}" unless got == [["SetVariable", ['"a"', "[1, 2]"]], ["Return", []]]
screen_errors.push "non-call action" unless Renpy.screen_actions("None") == [["None", nil]]
screen_errors.push "tokens" unless Renpy.screen_tokens('textbutton "a b" action Return((1, 2)) xpos 3') ==
                                   ["textbutton", '"a b"', "action", "Return((1, 2))", "xpos", "3"]
# navigation's integer xpos is pixels, its yalign 0.5 centres the vbox.
items, = lay(sc.screens, "navigation", {})
screen_errors.push "nav layout #{items.inspect}" unless items == [[:button, 60, 346, 50, 28, "Start", "Start()"]]
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/screens.rpy", SCREENS_SRC)
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    default mood = "none"
    label start:
        show screen ask
        hide screen ask
        call screen missing
        call screen ask
        "got [_return] [mood]"
        call screen ask
        "not reached"
    label away:
        "away [mood]"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  quit = false
  scene = nil
  press = lambda do |k|
    RGSS::Input.key = k
    scene.update
    RGSS::Input.key = nil
  end
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> { quit = true })
    # Set (the first live button), then down to Go, which Set made appear;
    # at the second call, down twice to Away.
    [RGSS::Input::C, RGSS::Input::DOWN, RGSS::Input::C, RGSS::Input::C,
     RGSS::Input::DOWN, RGSS::Input::DOWN, RGSS::Input::C, RGSS::Input::C].each { |k| press.call(k) }
  end
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  screen_errors.push "screen dialogue #{said.inspect}" unless said == ["got 5 set", "away set"]
  ['[RENPY-SCREEN] show ask', '[RENPY-SCREEN] hide ask', '[RENPY-SCREEN] call: no screen "missing"',
   '[RENPY-SCREEN] call ask', '[RENPY-SCREEN] call pick "Set"', '[RENPY-SCREEN] action SetVariable("mood", "set")',
   '[RENPY-SCREEN] action NullAction()', '[RENPY-SCREEN] action Return(5)',
   '[RENPY-SCREEN] action Jump("away")'].each do |want_line|
    screen_errors.push "log lacks #{want_line}" unless log.include?(want_line)
  end
  screen_errors.push "script did not end" unless quit
  got = scene.instance_variable_get(:@store)["_return"]
  screen_errors.push "_return #{got.inspect}" unless got == 5
end
# The game's say and choice screens, a key and a timer in a called screen.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/screens.rpy", LAYOUT_SRC + <<~RPY)
    screen choice(items):
        vbox:
            for i in items:
                textbutton i.caption action i.action
    screen say(who, what):
        window:
            xalign 0.5
            yalign 1.0
            xsize 1000
            ysize 180
            text what id "what"
  RPY
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    label start:
        call screen boxes("T")
        "esc [_return]"
        call screen boxes("U")
        "timer [_return]"
        menu:
            "One":
                "picked one"
            "Two":
                "picked two"
        "end"
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  index = nil
  press = lambda do |k|
    RGSS::Input.key = k
    scene.update
    RGSS::Input.key = nil
  end
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    [RGSS::Input::C, RGSS::Input::B, RGSS::Input::C].each { |k| press.call(k) }
    30.times { press.call(nil) }
    [RGSS::Input::C, RGSS::Input::DOWN].each { |k| press.call(k) }
    index = scene.instance_variable_get(:@choice_view).instance_variable_get(:@index)
    [RGSS::Input::C, RGSS::Input::C].each { |k| press.call(k) }
  end
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  screen_errors.push "game screens dialogue #{said.inspect}" unless said == ["esc esc", "timer t", "picked two", "end"]
  screen_errors.push "choice screen cursor #{index.inspect}" unless index == 1
  ["[RENPY-SCREEN] say: window 140,540 1000x180 from the game's screen",
   '[RENPY-SCREEN] call pick "a"', '[RENPY-SCREEN] action SetScreenVariable("picked", i + 1)',
   '[RENPY-SCREEN] boxes: key "K_ESCAPE": accepted', '[RENPY-SCREEN] action Return("esc")',
   '[RENPY-SCREEN] boxes: timer 0.5 fired', '[RENPY-SCREEN] action Return("t")',
   "[RENPY-SCREEN] choice: 2 options through the game's screen"].each do |want_line|
    screen_errors.push "game screens log lacks #{want_line}" unless log.include?(want_line)
  end
end
# The game's main_menu as the title, and the fallbacks to the built-in one.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", "label start:\n    \"hi\"\n")
  menu_src = <<~RPY
    screen main_menu():
        add "bg"
        frame:
            xalign 0.5
            has vbox
            textbutton "Prefs" xsize 18 action ShowMenu("preferences")
            textbutton "Start" action Start()
            textbutton "Load" action ShowMenu("load")
            textbutton "Quit" action Quit(confirm=False)
  RPY
  File.write("#{tmp}/game/screens.rpy", menu_src)
  started = false
  menu = nil
  log = quietly do
    menu = RenpyVN.game_main_menu(Renpy::Project.new(tmp), ->(_l) { started = true }, ->(_s) {})
    # Prefs opens the preferences screen, whose Return leads; then Load, Start.
    [RGSS::Input::C, RGSS::Input::C, RGSS::Input::DOWN, RGSS::Input::DOWN, RGSS::Input::C, RGSS::Input::B,
     RGSS::Input::UP, RGSS::Input::C].each do |k|
      RGSS::Input.key = k
      menu.update
      RGSS::Input.key = nil
    end
  end
  screen_errors.push "main_menu not started" unless started && menu.is_a?(RenpyVN::ScreenMenuScene)
  ["[RENPY-SCREEN] main_menu: the game's screen is the title",
   '[RENPY-SCREEN] main_menu pick "Prefs"', "[RENPY-PREFS] open (built-in screen)", "[RENPY-PREFS] closed",
   '[RENPY-SCREEN] main_menu pick "Load"', "[RENPY-SLOTS] Load: 4 slots",
   '[RENPY-SCREEN] main_menu pick "Start"', "[RENPY-SCREEN] action Start()"].each do |want_line|
    screen_errors.push "main_menu log lacks #{want_line}" unless log.include?(want_line)
  end
  { "    webinput:\n" => "main_menu: not drawable (main_menu: webinput (line 10)); built-in title",
    "" => nil }.each do |extra, want_line|
    File.write("#{tmp}/game/screens.rpy", menu_src.sub("Start()", "NullAction()") + extra)
    got = :unset
    log = quietly { got = RenpyVN.game_main_menu(Renpy::Project.new(tmp), -> {}, ->(_s) {}) }
    want_line ||= "main_menu: no Start() button; built-in title"
    screen_errors.push "main_menu fallback #{log.inspect}" unless got.nil? && log.include?("[RENPY-SCREEN] #{want_line}")
  end
end
if screen_errors.empty?
  puts "== screens"
  puts "  ok: template-shaped screens parse, layout, actions, call screen flow, game title/say/choice screens"
else
  screen_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# Imagemaps: the ground image under hotspot buttons and a hotbar, each cut
# from the state images at its rect; the cursor moves between hotspots like
# buttons, and `auto` fills the images that exist.
imagemap_errors = []
IMAGEMAP_SRC = <<~RPY
  screen map():
      imagemap:
          xpos 10 ypos 20
          auto "vol %s"
          alpha False
          hotspot (5, 6, 30, 40) action Jump("a") alt "A"
          hotspot (50, 6, 30, 40) action Return(2)
          hotbar (0, 60, 100, 10) value VariableValue("vol", 10)
          text "on top"
  screen bare():
      imagemap:
          ground "g"
          hover "h"
      hotspot (0, 0, 1, 1) action Return(1)
RPY
isc = Renpy::Script.parse(IMAGEMAP_SRC)
imagemap_errors.push "ignored #{isc.screens['map'].ignored.inspect}" unless isc.screens["map"].ignored.empty?
known = ["vol idle", "vol hover", "vol selected_idle", "vol insensitive", "g", "h"]
ictx = nil
iitems = nil
quietly do
  istore = { "vol" => 4 }
  ictx = LAYOUT_CTX.merge(store: istore, screens: isc.screens, timers: [], keys: [],
                          image: ->(n) { known.include?(n) ? [100, 80] : nil }, has_image: ->(n) { known.include?(n) })
  iitems = Renpy.screen_layout(isc.screens["map"], Renpy::ScreenScope.new({}, istore, istore), ictx, 1280, 720)
end
got = iitems.map { |it| [it.kind, it.x, it.y, it.w, it.h, it.text, it.action] }
want = [[:image, 10, 20, 100, 80, "vol idle", nil], [:imagebutton, 15, 26, 30, 40, "A", 'Jump("a")'],
        [:imagebutton, 60, 26, 30, 40, "hotspot 50,6", "Return(2)"], [:bar, 10, 80, 100, 10, nil, nil],
        [:text, 10, 20, 60, 28, "on top", nil]]
imagemap_errors.push "layout #{got.inspect}" unless got == want
map = iitems[1].extra[:map]
# No "vol ground" or "vol selected_hover": ground is idle's, selected_hover hover's.
want_map = { "ground" => "vol idle", "idle" => "vol idle", "selected_idle" => "vol selected_idle",
             "hover" => "vol hover", "selected_hover" => "vol hover", "insensitive" => "vol insensitive" }
imagemap_errors.push "auto images #{map.inspect}" unless map == want_map
bar = iitems[3].extra
imagemap_errors.push "hotbar #{bar.inspect}" unless bar[:value] == 4 && bar[:range] == 10 && bar[:var] == "vol" &&
                                                     !bar[:vertical] && bar[:crop] == [0, 60, 100, 10]
imagemap_errors.push "alpha note #{ictx[:notes].inspect}" unless
  ictx[:notes].include?("imagemap alpha: hotspots hit by their rectangle")
quietly do
  bstore = {}
  bctx = LAYOUT_CTX.merge(store: bstore, screens: isc.screens, timers: [], keys: [])
  bitems = Renpy.screen_layout(isc.screens["bare"], Renpy::ScreenScope.new({}, bstore, bstore), bctx, 1280, 720)
  imagemap_errors.push "bare #{bitems.map(&:kind).inspect}" unless bitems.map(&:kind) == [:image]
  imagemap_errors.push "stray hotspot #{bctx[:notes].inspect}" unless
    bctx[:notes].include?("hotspot (line 14): outside an imagemap; not drawn")
end
# Drawn and driven as a called screen: the focused hotspot shows its hover
# crop, the others idle; DOWN/C pick like buttons; RIGHT moves the hotbar.
Dir.mktmpdir do |tmp|
  FileUtils.mkdir_p("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", "#{IMAGEMAP_SRC}label start:\n    \"x\"\n")
  proj = Renpy::Project.new(tmp)
  blts = []
  img = Struct.new(:name, :width, :height)
  RGSS::Bitmap.class_eval { define_method(:blt) { |x, y, b, *_r| blts.push([x, y, b.name]) if b.respond_to?(:name) } }
  begin
    quietly do
      view = RenpyVN::ScreenView.new(proj, proj.screens["map"], { "vol" => 4 }, true)
      view.define_singleton_method(:image) { |n| known.include?(n) ? img.new(n, 100, 80) : nil }
      view.define_singleton_method(:image_known?) { |n| known.include?(n) }
      view.refresh({ "vol" => 4 })
      blts.clear
      view.send(:draw)
      shown = blts.map { |b| b[2] }
      imagemap_errors.push "drawn #{shown.inspect}" unless
        shown == ["vol idle", "vol hover", "vol idle", "vol selected_idle", "vol idle"]
      press = lambda do |k|
        RGSS::Input.key = k
        r = view.update
        RGSS::Input.key = nil
        r
      end
      press.call(RGSS::Input::DOWN)
      blts.clear
      view.send(:draw)
      imagemap_errors.push "focus moved #{blts.inspect}" unless blts.map { |b| b[2] }[1, 2] == ["vol idle", "vol hover"]
      picked = press.call(RGSS::Input::C)
      imagemap_errors.push "picked #{picked.inspect}" unless picked&.action == "Return(2)"
      press.call(RGSS::Input::DOWN)
      stepped = press.call(RGSS::Input::RIGHT)
      imagemap_errors.push "hotbar step #{stepped.inspect}" unless stepped&.action == "SetVariable('vol', 5)"
      view.checked = ->(a) { a == 'Jump("a")' }
      view.instance_variable_set(:@live, ->(a) { a != "Return(2)" })
      view.refresh({ "vol" => 4 })
      blts.clear
      view.send(:draw)
      # The checked hotspot keeps the cursor: selected_hover, here hover's.
      imagemap_errors.push "checked/insensitive #{blts.inspect}" unless
        blts.map { |b| b[2] }[1, 2] == ["vol hover", "vol insensitive"]
      press.call(RGSS::Input::DOWN)
      blts.clear
      view.send(:draw)
      imagemap_errors.push "checked unfocused #{blts.inspect}" unless blts.map { |b| b[2] }[1] == "vol selected_idle"
    end
  ensure
    RGSS::Bitmap.class_eval { remove_method :blt }
  end
end
if imagemap_errors.empty?
  puts "== imagemap"
  puts "  ok: imagemap ground, auto images, hotspot/hotbar crops, focus and picks"
else
  imagemap_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# Screen elements in the interpreter: a viewport following the cursor, an
# adjustable bar, on show/hide, a container button and choice rows picked by
# the mouse, a click advancing dialogue, renpy.input, and the title's
# Continue / FileLoad / Start("label").
element_errors = []
ELEMENTS_SRC = <<~RPY
  transform fadein:
      alpha 0.0
      linear 0.5 alpha 1.0
  screen elems():
      default vol = 3
      on "show" action SetVariable("shown", True)
      on "hide" action SetVariable("shown", False)
      viewport:
          xysize (200, 60)
          scrollbars "vertical"
          draggable True
          mousewheel True
          vbox:
              textbutton "r0" action Return(0)
              textbutton "r1" action Return(1)
              textbutton "r2" action Return(2)
              textbutton "r3" action Return(3)
      bar value ScreenVariableValue("vol", 10) ypos 220
      input value VariableInputValue("pname") length 4 ypos 240
      button:
          ypos 300
          action Return(vol)
          text "Box"
      text "y" at fadein ypos 400
  screen choice(items):
      vbox:
          ypos 100
          for i in items:
              textbutton i.caption action i.action xsize 20
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/screens.rpy", ELEMENTS_SRC)
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    default pname = "Alexander"
    default shown = False
    label start:
        $ n = renpy.input("Name?", default="Bob", length=2)
        call screen elems
        "got [_return] [shown] [n]"
        menu:
            "One":
                "picked one"
            "Two":
                "picked two"
        "end"
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  scroll = nil
  frame = lambda do |key = nil, mx = nil, my = nil, down = false|
    RGSS::Input.mouse_x = mx unless mx.nil?
    RGSS::Input.mouse_y = my unless my.nil?
    RGSS::Input.mouse_down = down
    RenpyVN::Pointer.poll
    RGSS::Input.key = key
    scene.update
    RGSS::Input.key = nil
  end
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    # renpy.input's entry: backspace, a character past length 2, Enter.
    RGSS::Input.text = "\bJo\n"
    frame.call
    RGSS::Input.text = ""
    frame.call(nil, 150, 50, true)
    frame.call(nil, 150, 20, true)
    view = scene.instance_variable_get(:@screen_call)
    element_errors.push "called viewport drag" unless view.instance_variable_get(:@scroll).values == [30]
    frame.call(nil, 150, 80, true)
    frame.call(nil, 150, 80)
    element_errors.push "called viewport clamp" unless view.instance_variable_get(:@scroll).values == [0]
    3.times { frame.call(RGSS::Input::DOWN) }
    scroll = scene.instance_variable_get(:@screen_call).instance_variable_get(:@scroll).values
    frame.call(RGSS::Input::DOWN)
    frame.call(RGSS::Input::RIGHT)
    # Hover the Box button (2px wide: the stub font measures 0), click it,
    # then click through the line.
    frame.call(nil, 1, 310)
    frame.call(nil, 1, 310, true)
    frame.call(nil, 1, 310)
    frame.call(nil, 1, 310, true)
    # The choice screen's rows sit at y 100 and 128: hover Two, click it.
    frame.call(nil, 5, 135)
    frame.call(nil, 5, 135, true)
    frame.call(nil, 5, 135)
  end
  RGSS::Input.mouse_x = 0
  RGSS::Input.mouse_y = 0
  # Two polls at rest, so no move edge is left for later sections.
  2.times { RenpyVN::Pointer.poll }
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  element_errors.push "elements dialogue #{said.inspect}" unless said == ["got 4 False BJ", "picked two"]
  element_errors.push "viewport scroll #{scroll.inspect}" unless scroll == [52]
  ['[RENPY-INPUT] "Name?": typing, default "Bo"', '[RENPY-INPUT] entered "BJ"',
   '[RENPY-SCREEN] elems: on "show"', "[RENPY-SCREEN] action SetVariable(\"shown\", True)",
   "[RENPY-SCREEN] action SetScreenVariable('vol', 4)", '[RENPY-SCREEN] call pick "Box"',
   '[RENPY-SCREEN] action Return(vol)', '[RENPY-SCREEN] elems: on "hide"',
   "[RENPY-SCREEN] elems: input: shows \"Alex\"; typing edits it"].each do |want_line|
    element_errors.push "elements log lacks #{want_line}" unless log.include?(want_line)
  end
end
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", "label start:\n    \"hi\"\nlabel ch2:\n    \"two\"\n")
  File.write("#{tmp}/game/screens.rpy", <<~RPY)
    screen main_menu():
        on "show" action SetVariable("seen", True)
        vbox:
            textbutton "Cont" action Continue()
            textbutton "Slot" action FileLoad(2)
            textbutton "Ch2" action Start("ch2")
  RPY
  proj = Renpy::Project.new(tmp)
  started = []
  loaded = []
  title = lambda { RenpyVN.game_main_menu(proj, ->(l) { started.push(l) }, ->(s) { loaded.push(s) }) }
  press = lambda do |menu, keys|
    keys.each do |k|
      RGSS::Input.key = k
      menu.update
      RGSS::Input.key = nil
    end
  end
  log = quietly do
    press.call(title.call, [RGSS::Input::C])
    # A line read writes the autosave Continue resumes.
    RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    press.call(title.call, [RGSS::Input::C])
    press.call(title.call, [RGSS::Input::DOWN, RGSS::Input::C])
  end
  element_errors.push "title loads #{loaded.inspect} starts #{started.inspect}" unless loaded == [1] && started == ["ch2"]
  ["[RENPY-SCREEN] Continue: slot 1 is empty", "action FileLoad(2): get_sensitive() is false",
   '[RENPY-SCREEN] action SetVariable("seen", True)', '[RENPY-SCREEN] action Start("ch2")'].each do |want_line|
    element_errors.push "title log lacks #{want_line}" unless log.include?(want_line)
  end
end
if element_errors.empty?
  puts "== screen elements"
  puts "  ok: viewport, bar, input, button, on show/hide, at, mouse picks, title Continue/FileLoad/Start(label)"
else
  element_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# ---- transforms on screens: played, hidden late, hit where they are drawn --
at_errors = []
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    transform pulse:
        zoom 1.0
        linear 0.1 zoom 2.0
        linear 0.1 zoom 1.0
        repeat
    transform away:
        alpha 1.0
        on hide:
            linear 0.1 alpha 0.0
    transform bob:
        on idle:
            yoffset 0
        on hover:
            yoffset -8
    screen hud():
        text "HP" at pulse xpos 10
        text "still"
        text "note" at away
    screen pick():
        textbutton "Big" xsize 18 at Transform(zoom=10.0, xpos=100, ypos=100) action Return("big")
        textbutton "Bob" xsize 18 at bob xpos 500 action Return("bob")
        vbox:
            xpos 700
            text "above" at pulse
            text "below"
    screen choice(items):
        vbox:
            for i in items:
                textbutton i.caption action i.action at bob
    screen ctc(arg=None):
        text "v" at pulse
    label start:
        show screen hud
        call screen pick
        "got [_return]"
        hide screen hud
        "later"
        menu:
            "One":
                "one"
            "Two":
                "two"
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  frame = lambda do |n = 1, key = nil, x = nil, y = nil, down = false|
    RGSS::Input.key = key
    RGSS::Input.mouse_x = x unless x.nil?
    RGSS::Input.mouse_y = y unless y.nil?
    RGSS::Input.mouse_down = down
    n.times do
      RenpyVN::Pointer.poll
      scene.update
      RGSS::Input.key = nil
    end
  end
  group = ->(view, text) { view.items.find { |it| it.text == text }.tf }
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    hud = scene.instance_variable_get(:@screens_shown)["hud"]
    pick = scene.instance_variable_get(:@screen_call)
    laid = hud.items
    sprites = hud.sprites
    frame.call(3)
    at_errors.push "pulse #{group.call(hud, 'HP').player.zoom_x}" unless group.call(hud, "HP").player.zoom_x.round(2) == 1.5
    at_errors.push "hud laid out or drawn again" unless hud.items.equal?(laid) && hud.sprites.equal?(sprites) && sprites.size == 3
    below = pick.items.find { |it| it.text == "below" }
    at_errors.push "a growing neighbour #{below.y}" unless below.y == 42
    # 18x28 at 100,100, drawn ten times as large.
    frame.call(1, nil, 275, 375)
    big = pick.items.index { |it| it.text == "Big" }
    at_errors.push "hover on a zoomed button" unless pick.stop_at_pointer == pick.active.index(big) && pick.shown_rect(pick.items[big]) == [100, 100, 180, 280]
    frame.call(1, nil, 505, 5)
    frame.call
    bob = pick.items.find { |it| it.text == "Bob" }
    at_errors.push "hover event #{pick.shown_rect(bob)}" unless pick.shown_rect(bob) == [500, -8, 18, 28]
    frame.call(1, nil, 275, 375)
    frame.call
    bob = pick.items.find { |it| it.text == "Bob" }
    at_errors.push "idle event #{pick.shown_rect(bob)}" unless pick.shown_rect(bob) == [500, 0, 18, 28]
    frame.call(1, nil, 275, 375, true)
    frame.call(1, RGSS::Input::C)
    leaving = scene.instance_variable_get(:@screens_leaving)
    at_errors.push "a hide to play #{leaving.inspect[0, 80]}" unless leaving.size == 1 && leaving[0].equal?(hud) && !hud.sprites.empty?
    frame.call(3)
    ctc = scene.instance_variable_get(:@ctc_view)
    at_errors.push "a ctc screen's ATL" unless !ctc.nil? && group.call(ctc, "v").player.zoom_x > 1.0
    at_errors.push "fading" unless (100..200).cover?(group.call(hud, "note").player.sprite[2])
    frame.call(6)
    at_errors.push "a played hide" unless leaving.empty? && hud.sprites.empty?
    frame.call(1, RGSS::Input::C)
    menu = scene.instance_variable_get(:@choice_view)
    frame.call(1, RGSS::Input::DOWN)
    at_errors.push "choice hover #{menu.items.map { |it| it.tf.y }}" unless menu.items.map { |it| it.tf.rec[:state] } == %w[idle hover]
    frame.call(1, RGSS::Input::C)
  end
  RGSS::Input.mouse_x = 0
  RGSS::Input.mouse_y = 0
  RGSS::Input.mouse_down = false
  2.times { RenpyVN::Pointer.poll }
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  at_errors.push "dialogue #{said.inspect}" unless said == ["got big", "later", "two"]
end
if at_errors.empty?
  puts "== screen transforms"
  puts "  ok: running ATL without a new layout, hits on a zoomed button, hover, idle and hide events"
else
  at_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# 3D transforms, blends inside a frame and the pointer of a displayable under
# a transform.
SCREEN_3D_SRC = <<~RPY
  init python:
      spots = []
      class Pad(renpy.Displayable):
          def render(self, width, height, st, at):
              return renpy.Render(50, 50)
          def event(self, ev, x, y, st):
              if ev.type == pygame.MOUSEMOTION:
                  spots.append((round(x), round(y)))
  transform turn:
      yrotate 60
      linear 1.0 yrotate 60 alpha 0.5
  screen deep():
      textbutton "0123456789" xsize 18 at turn, Transform(perspective=(100, 600, 3000)), Transform(xzoom=10.0, yzoom=10.0, xpos=100, ypos=100) action Return("tilted")
      add Pad() at Transform(zoom=2.0, rotate=90, rotate_pad=False, xpos=300, ypos=300)
      frame:
          at Transform(xpos=600, zoom=1.5)
          text "under"
          text "glow" at Transform(additive=1.0)
          text "over"
  label start:
      call screen deep
      "got [_return]"
RPY
deep_errors = []
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", SCREEN_3D_SRC)
  proj = Renpy::Project.new(tmp)
  scene = nil
  frame = lambda do |x, y, down = false|
    RGSS::Input.mouse_x = x
    RGSS::Input.mouse_y = y
    RGSS::Input.mouse_down = down
    RenpyVN::Pointer.poll
    scene.update
  end
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    view = scene.instance_variable_get(:@screen_call)
    shown = view.instance_variable_get(:@group_sprites).map { |sprs, _, _| sprs.size }
    deep_errors.push "sprites #{shown.inspect}" unless shown == [1, 1, 3]
    button = view.items.find { |it| it.text == "0123456789" }
    # Half as wide as the 180 x 280 it has upright, its near end higher.
    x, y, w, h = view.shown_rect(button)
    deep_errors.push "tilted at #{[x, y, w, h]}" unless x > 140 && (88..92).cover?(w) && y < 100 && h > 280
    frame.call(130, 240)
    deep_errors.push "hit beside a tilted button" unless view.stop_at_pointer.nil?
    # 20 px left of the top right corner, 10 px down: a quarter turn and twice the size.
    frame.call(380, 310)
    spots = scene.instance_variable_get(:@store)["spots"]
    deep_errors.push "pointer #{spots.inspect}" unless spots.last == [5, 10]
    frame.call(200, 240)
    deep_errors.push "no hit on a tilted button" if view.stop_at_pointer.nil?
    frame.call(200, 240, true)
    3.times { frame.call(200, 240) }
  end
  RGSS::Input.mouse_x = 0
  RGSS::Input.mouse_y = 0
  RGSS::Input.mouse_down = false
  2.times { RenpyVN::Pointer.poll }
  deep_errors.push "dialogue: #{log}" unless log.include?("[RENPY-DIALOGUE] got tilted")
end
if deep_errors.empty?
  puts "== 3D screens"
  puts "  ok: a tilted button is hit where it is drawn, a blend in a frame, a displayable's own pointer"
else
  deep_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# Typed text and the wheel (RGSS::Input.text / scroll_y): the wheel advances,
# rolls back and scrolls a mousewheel viewport under the pointer; typing
# edits a shown screen's input, a called screen's input returns on Enter,
# and renpy.input waits for Enter under allow. The choice probe keeps the
# default.
typing_errors = []
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/screens.rpy", <<~RPY)
    screen notes():
        viewport:
            xysize (200, 56)
            edgescroll (4, 60)
            draggable True
            mousewheel True
            vbox:
                text "a0"
                text "a1"
                text "a2"
                text "a3"
        input value VariableInputValue("nick") length 3 ypos 300
    screen ask():
        input default "x" exclude "z" ypos 400
  RPY
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    default nick = "ab"
    label start:
        show screen notes
        "one"
        "two"
        "three [nick]"
        call screen ask
        "asked [_return]"
        $ age = renpy.input("Age?", allow="0123456789")
        "age [age]"
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  frame = lambda do |key: nil, text: "", wheel: 0, at: [900, 700]|
    RGSS::Input.mouse_x, RGSS::Input.mouse_y = at
    RenpyVN::Pointer.poll
    RGSS::Input.key = key
    RGSS::Input.text = text
    RGSS::Input.scroll_y = wheel
    scene.update
    RGSS::Input.key = nil
    RGSS::Input.text = ""
    RGSS::Input.scroll_y = 0
  end
  offsets = nil
  store = nil
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    frame.call(wheel: -1)
    frame.call(wheel: 1)
    frame.call(wheel: -1, at: [5, 5])
    offsets = scene.instance_variable_get(:@screens_shown)["notes"].instance_variable_get(:@scroll).values
    notes = scene.instance_variable_get(:@screens_shown)["notes"]
    RGSS::Input.mouse_down = true
    frame.call(at: [5, 45])
    frame.call(at: [250, 10])
    typing_errors.push "shown drag clamp" unless notes.instance_variable_get(:@scroll).values == [56]
    RGSS::Input.mouse_down = false
    frame.call(at: [5, 45])
    typing_errors.push "shown drag release" unless notes.instance_variable_get(:@scroll).values == [56]
    4.times { frame.call(at: [5, 2]) }
    typing_errors.push "fractional edge scroll" unless notes.instance_variable_get(:@scroll).values == [54]
    frame.call(at: [5, 55])
    frame.call(at: [201, 55])
    typing_errors.push "edge bounds" unless notes.instance_variable_get(:@scroll).values == [55]
    frame.call(text: "c")
    frame.call(text: "d")
    store = scene.instance_variable_get(:@store)
    frame.call(key: RGSS::Input::C)
    frame.call(key: RGSS::Input::C)
    frame.call(key: RGSS::Input::C)
    frame.call(text: "\bq z\n")
    frame.call(key: RGSS::Input::C)
    frame.call(text: "4a2\n")
  end
  RGSS::Input.mouse_x = 0
  RGSS::Input.mouse_y = 0
  2.times { RenpyVN::Pointer.poll }
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  want = ["one", "two", "one", "two", "three abc", "asked q ", "age 42"]
  typing_errors.push "typing dialogue #{said.inspect}" unless said == want
  typing_errors.push "wheel viewport offset #{offsets.inspect}" unless offsets == [28]
  typing_errors.push "typed nick #{store['nick'].inspect}" unless store["nick"] == "abc"
  ["[RENPY-WHEEL] down: advance", "[RENPY-WHEEL] up: rollback", '[RENPY-SCREEN] ask: input entered "q "',
   '[RENPY-INPUT] "Age?": typing, default ""', '[RENPY-INPUT] entered "42"'].each do |want_line|
    typing_errors.push "typing log lacks #{want_line}" unless log.include?(want_line)
  end
  # The choice probe types nothing and never waits on renpy.input.
  log = quietly do
    Object.const_set(:RENPY_CHOICE_TEST, true)
    RGSS::Input.define_singleton_method(:_push) { |_k, _p| nil }
    at = proj.stmts.index { |s| s.kind == :assign && s.who.include?("renpy.input") }
    RenpyVN::PlayScene.new(proj, proj.stmts, at, -> {})
  ensure
    Object.send(:remove_const, :RENPY_CHOICE_TEST)
    RGSS::Input.singleton_class.send(:remove_method, :_push)
  end
  unless log.include?("[RENPY-INPUT] renpy.input('Age?'): no text entry; returns ''") && log.include?("[RENPY-DIALOGUE] age ")
    typing_errors.push "probe renpy.input #{log.inspect}"
  end
end
if typing_errors.empty?
  puts "== typing and wheel"
  puts "  ok: wheel advance/rollback/viewport scroll, shown and called screen inputs, renpy.input entry, probe default"
else
  typing_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# AnimatedValue bars move a frame at a time in shown and called screens;
# renpy.input's with_none (else config.implicit_with_none) decides the
# `with None` after it.
anim_errors = []
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    default hp = 30
    default old_hp = 30
    screen hpbar():
        bar value AnimatedValue(hp, 100, 0.5, old_hp)
    screen hpcall():
        bar value AnimatedValue(value=hp, range=100, delay=0.25, old_value=old_hp)
        textbutton "ok" action Return(1)
    label start:
        $ old_hp, hp = hp, 80
        show screen hpbar
        "shown"
        $ old_hp, hp = hp, 20
        call screen hpcall
        $ a = renpy.input("A?", with_none=False)
        $ b = renpy.input("B?")
        $ config.implicit_with_none = False
        $ c = renpy.input("C?")
        "done [a] [b] [c]"
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  frame = lambda do |key: nil, text: ""|
    RGSS::Input.key = key
    RGSS::Input.text = text
    scene.update
    RGSS::Input.key = nil
    RGSS::Input.text = ""
  end
  bar = ->(v) { v.items.find { |it| it.kind == :bar }.extra[:value] }
  seen = []
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    shown = scene.instance_variable_get(:@screens_shown)["hpbar"]
    seen.push(bar.call(shown))
    15.times { frame.call }
    seen.push(bar.call(shown).round)
    16.times { frame.call }
    seen.push(bar.call(shown))
    frame.call(key: RGSS::Input::C)
    called = scene.instance_variable_get(:@screen_call)
    seen.push(bar.call(called))
    20.times { frame.call }
    seen.push(bar.call(called))
    frame.call(key: RGSS::Input::C)
    frame.call(text: "x\n")
    frame.call(text: "y\n")
    frame.call(text: "z\n")
  end
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  anim_errors.push "bar values #{seen.inspect}" unless seen == [30, 55, 80, 80, 20]
  anim_errors.push "dialogue #{said.inspect}" unless said == ["shown", "done x y z"]
  ["[RENPY-SCREEN] hpbar: bar AnimatedValue 30 -> 80 over 0.5s", "[RENPY-SCREEN] hpbar: bar animated to 80",
   "[RENPY-SCREEN] hpcall: bar animated to 20", "[RENPY-INPUT] with_none=False: no with None",
   "[RENPY-INPUT] with None after the input\n[RENPY-WITH] none (instant)"].each do |want_line|
    anim_errors.push "log lacks #{want_line}" unless log.include?(want_line)
  end
  anim_errors.push "with_none count #{log.inspect}" unless log.scan("with_none=False").size == 2 &&
                                                           log.scan("with None after the input").size == 1
end
if anim_errors.empty?
  puts "== animated bars and renpy.input with_none"
  puts "  ok: AnimatedValue in shown and called screens, with_none / config.implicit_with_none"
else
  anim_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# User Python classes on screens (Renpy::PyLib): a renpy.Displayable gets
# pointer events and ends its called screen with event()'s result; Action,
# BarValue and InputValue subclasses run, draw and take typing.
pyclass_errors = []
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    init python:
        class Clicks(renpy.Displayable):
            def __init__(self):
                renpy.Displayable.__init__(self)
                self.hits = 0
            def render(self, w, h, st, at):
                r = renpy.Render(w, h)
                r.blit(renpy.render(Solid("#00ff00", xsize=10, ysize=10), w, h, st, at), (self.hits, 0))
                return r
            def event(self, ev, x, y, st):
                if ev.type == pygame.MOUSEBUTTONDOWN:
                    self.hits += 1
                    renpy.restart_interaction()
                    if self.hits == 2:
                        return (x, y)
                raise renpy.IgnoreEvent()
        class Pick(Action):
            def __init__(self, v):
                self.v = v
            def __call__(self):
                return self.v * 2
            def get_sensitive(self):
                return self.v > 0
        class Name(InputValue):
            def __init__(self):
                self.text = "Ann"
                self.returnable = True
            def get_text(self):
                return self.text
            def set_text(self, s):
                self.text = s
        class Meter(BarValue):
            def get_adjustment(self):
                return ui.adjustment(range=4, value=3)
        name_value = Name()
    screen field():
        default m = Clicks()
        add m
        text "hits [m.hits]"
    screen picks():
        vbox:
            bar value Meter()
            textbutton "off" xsize 18 action Pick(0)
            textbutton "two" xsize 18 action Pick(2)
    screen typed():
        input value name_value
    label start:
        call screen field
        "field [_return]"
        call screen picks
        "picked [_return]"
        call screen typed
        "typed [_return] [name_value.text]"
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  frame = lambda do |key: nil, text: "", down: false|
    RGSS::Input.key = key
    RGSS::Input.text = text
    RGSS::Input.mouse_down = down
    RenpyVN::Pointer.poll
    scene.update
    RGSS::Input.key = nil
    RGSS::Input.text = ""
  end
  texts = []
  bars = nil
  live = nil
  log = quietly do
    RGSS::Input.mouse_x = 100
    RGSS::Input.mouse_y = 50
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    view = scene.instance_variable_get(:@screen_call)
    frame.call(down: true)
    frame.call
    texts.push(view.items.find { |it| it.kind == :text }.text)
    frame.call(down: true)
    frame.call(key: RGSS::Input::C)
    view = scene.instance_variable_get(:@screen_call)
    bar = view.items.find { |it| it.kind == :bar }
    bars = [bar.extra[:value], bar.extra[:range]]
    live = view.active.map { |i| view.items[i].text }
    frame.call(key: RGSS::Input::C)
    frame.call(key: RGSS::Input::C)
    frame.call(text: "x\n")
    RGSS::Input.mouse_x = 0
    RGSS::Input.mouse_y = 0
    RenpyVN::Pointer.poll
  end
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  pyclass_errors.push "texts #{texts.inspect}" unless texts == ["hits 1"]
  pyclass_errors.push "bar #{bars.inspect}" unless bars == [3, 4]
  pyclass_errors.push "live buttons #{live.inspect}" unless live == ["two"]
  pyclass_errors.push "dialogue #{said.inspect}" unless said == ["field [100, 50]", "picked 4", "typed Annx Annx"]
  pyclass_errors.push "log #{log}" if log.include?("not supported") || log.include?("[RENPY-PY]") ||
                                      !log.include?("picks: action Pick(0): get_sensitive() is false; button off")
end
if pyclass_errors.empty?
  puts "== Python classes on screens"
  puts "  ok: renpy.Displayable events and render, Action, BarValue and InputValue subclasses"
else
  pyclass_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# Text entry editing: the caret (Left/Right, a multiline entry's Shift+Enter),
# FieldInputValue / DictInputValue targets, `changed`, focus by click,
# returnable, and renpy.input's mask / multiline / copypaste.
caret_errors = []
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    init python:
        class Prof:
            name = "Al"
        def on_change(s):
            changes.append(s)
    default prof = Prof()
    default changes = []
    default d = {"k": "v"}
    screen form():
        input value FieldInputValue(prof, "name") ypos 100 changed on_change
        input value DictInputValue(d, "k", returnable=True) ypos 200
    label start:
        call screen form
        $ summary = prof.name + "|" + d["k"] + "|" + ",".join(changes)
        "[summary] [_return]"
        $ pw = renpy.input("Pass?", mask="*", multiline=True, copypaste=True)
        $ pw2 = pw.replace("\\n", "/")
        "pw [pw2]"
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  frame = lambda do |key: nil, text: "", at: [900, 700], down: false|
    RGSS::Input.mouse_x, RGSS::Input.mouse_y = at
    RGSS::Input.mouse_down = down
    RenpyVN::Pointer.poll
    RGSS::Input.key = key
    RGSS::Input.text = text
    scene.update
    RGSS::Input.key = nil
    RGSS::Input.text = ""
    RGSS::Input.mouse_down = false
  end
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    frame.call(key: RGSS::Input::LEFT)
    frame.call(text: "e")
    frame.call(key: RGSS::Input::RIGHT)
    frame.call(text: "x")
    # Focus the dict input by clicking it, then edit and return it.
    frame.call(at: [1, 205])
    frame.call(at: [1, 205], down: true)
    frame.call(text: "\bw\n")
    frame.call(key: RGSS::Input::C)
    frame.call(text: "ab")
    frame.call(key: RGSS::Input::SHIFT, text: "\n")
    frame.call(text: "c")
    frame.call(key: RGSS::Input::LEFT)
    frame.call(text: "d")
    # Home, Delete (the "a" after the caret), End, then type at the end.
    frame.call(key: RGSS::Input::HOME)
    frame.call(key: RGSS::Input::DELETE)
    frame.call(key: RGSS::Input::END_KEY)
    frame.call(text: "e\n")
  end
  RGSS::Input.mouse_x = 0
  RGSS::Input.mouse_y = 0
  2.times { RenpyVN::Pointer.poll }
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  caret_errors.push "caret dialogue #{said.inspect}" unless said == ["Aelx|w|Ael,Aelx w", "pw b/dce"]
  ['[RENPY-SCREEN] form: input entered "w"', '[RENPY-INPUT] "Pass?": typing, default ""',
   "[RENPY-INPUT] #{Renpy::TextEntry::KEYS_NOTE}", "[RENPY-INPUT] renpy.input copypaste: no clipboard; ignored",
   "[RENPY-INPUT] entered \"b\\ndce\""].each do |want_line|
    caret_errors.push "caret log lacks #{want_line}" unless log.include?(want_line)
  end
end
if caret_errors.empty?
  puts "== text entry caret"
  puts "  ok: caret keys, Home/End/Delete, Shift+Enter, FieldInputValue/DictInputValue, changed, click focus, returnable, mask"
else
  caret_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# The font size / line spacing preferences on dialogue rows, and the caret
# blinking on the focused input only (Ren'Py's CaretBlink at 1.0 s).
font_errors = []
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    default other = "zz"
    screen ask():
        input default "ab" ypos 100
        input value VariableInputValue("other", default=False) ypos 200
    label start:
        "One two three four five six seven eight nine ten eleven twelve."
        "Three four five six seven eight nine ten eleven twelve thirteen."
        show screen ask
        "Five."
  RPY
  proj = Renpy::Project.new(tmp)
  calls = []
  [RGSS::Bitmap, RGSS::Window].each do |k|
    k.class_eval do
      define_method(:draw_text) { |*a| calls.push([k, :text] + a) }
      define_method(:fill_rect) { |*a| calls.push([k, :fill] + a) }
      define_method(:text_size) { |t| Struct.new(:width, :height).new(t.to_s.size * 10, 28) }
    end
  end
  RGSS::Window.class_eval { define_method(:width) { 300 } }
  row_ys = lambda do
    calls.select { |c| c[0] == RGSS::Window && c[1] == :text }.map { |c| c[3] }.uniq
  end
  blinks = []
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    scene.update
    ys = row_ys.call
    font_errors.push "rows at 1.0 #{ys.inspect}" unless ys.size > 1 && ys.each_cons(2).all? { |a, b| b - a == 28 }
    scene.send(:change_preference, "font size", 1.5)
    calls.clear
    scene.send(:change_preference, "font line spacing", 1.2)
    # The line on screen is drawn again at once.
    ys = row_ys.call
    font_errors.push "redrawn at 1.5x1.2 #{ys.inspect}" unless ys.size > 1 && ys.each_cons(2).all? { |a, b| b - a == 50 }
    calls.clear
    RGSS::Input.key = RGSS::Input::C
    scene.update
    RGSS::Input.key = nil
    ys = row_ys.call
    font_errors.push "rows at 1.5x1.2 #{ys.inspect}" unless ys.size > 1 && ys.each_cons(2).all? { |a, b| b - a == 50 }
    RGSS::Input.key = RGSS::Input::C
    scene.update
    RGSS::Input.key = nil
    95.times do |f|
      calls.clear
      scene.update
      drew = calls.any? { |c| c[0] == RGSS::Bitmap && c[1] == :text }
      carets = calls.count { |c| c[0] == RGSS::Bitmap && c[1] == :fill && c[4] == 2 }
      blinks.push([f + 1, carets]) if drew
    end
  end
  [RGSS::Bitmap, RGSS::Window].each do |k|
    k.class_eval do
      remove_method :draw_text
      remove_method :fill_rect
      remove_method :text_size
    end
  end
  RGSS::Window.class_eval { remove_method :width }
  font_errors.push "blink redraws #{blinks.inspect}" unless blinks == [[60, 0], [90, 1]]
  font_errors.push "font log #{log.inspect}" unless
    log.include?("[RENPY-PREFS] font_size: dialogue, history, menus, screens and the input box follow it") &&
    log.include?("[RENPY-TEXT] font size 1.5, rows 50 px: redrawn now")
end
if font_errors.empty?
  puts "== font size and caret blink"
  puts "  ok: scaled dialogue rows, redrawn as the preference changes, caret blink on the focused input only"
else
  font_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# Styles and gui.*: statements, inheritance, and the standard project
# template's own say/choice/main_menu screens laid out at its geometry.
style_errors = []
styles = {}
got = Renpy.style_statement(styles, "a_button", "is base", ["xpos 3 take other", "size 5"])
style_errors.push "statement #{got.inspect}" unless got == ["style a_button: take other"] &&
                                                  styles["a_button"].parent == "base" &&
                                                  styles["a_button"].props == { "xpos" => "3", "size" => "5" }
got = Renpy.style_statement(styles, "a_button", "", ['variant "small"', "xpos 9"])
style_errors.push "variant #{got.inspect}" unless got.size == 1 && styles["a_button"].props["xpos"] == "3"
Renpy.style_statement(styles, "button", "", ["ypos 7", "xpos 1"])
Renpy.style_statement(styles, "base", "xalign 0.5", [])
style_errors.push "derived parent" unless Renpy.style_parent("say_button", styles) == "button" &&
                                          Renpy.style_parent("x_y", styles) == "default" &&
                                          Renpy.style_parent("default", styles).nil?
got = Renpy.style_props("a_button", styles, {}, {})
style_errors.push "inherited #{got.inspect}" unless got == { "xalign" => "0.5", "xpos" => "3", "size" => "5" }
gui = { "gui.button_text_size" => 1, "gui.text_size" => 2, "gui.choice_button_borders" => nil }
got = Renpy.style_properties('gui.button_text_properties("choice_button")', gui)
style_errors.push "text_properties #{got.inspect}" unless got == { "size" => "gui.button_text_size" }
got = Renpy.style_properties('gui.button_properties("choice_button")', gui)
style_errors.push "button_properties #{got.inspect}" unless
  got["padding"] == "gui.choice_button_borders.padding" &&
  got["background"].start_with?('Frame("gui/button/choice_[prefix_]background.png"')
quietly do
  style_errors.push "Borders padding" unless Renpy::Expr.value("Borders(1, 2, 3, 4).padding", {}) == [1, 2, 3, 4]
  style_errors.push "_() / variant" unless Renpy::Expr.value('_("x") if renpy.variant("pc") else 1', {}) == "x"
end
TEMPLATE_DIR = File.expand_path('fixtures/template', __dir__)
tpl = Renpy::Project.new(TEMPLATE_DIR)
style_errors.push "template screen size #{tpl.screen_size.inspect}" unless tpl.screen_size == [1280, 720]
%w[say choice main_menu navigation quick_menu].each do |n|
  probs = Renpy.screen_problems(tpl.screens[n], tpl.screens)
  style_errors.push "template #{n} problems #{probs.inspect}" unless probs.empty?
end
tstore = nil
quietly { tstore = Renpy.title_store(tpl) }
tlay = lambda do |name, store, pos|
  sc = tpl.screens[name]
  ctx = LAYOUT_CTX.merge(store: store, screens: tpl.screens, timers: [], keys: [], styles: tpl.styles,
                         image: ->(_n) { nil })
  scope = Renpy::ScreenScope.new(Renpy.screen_bind(sc, pos, {}, store), store, store)
  items = nil
  quietly { items = Renpy.screen_layout(sc, scope, ctx, 1280, 720) }
  items.map { |it| [it.kind, it.x, it.y, it.w, it.h, it.text, it.action] }
end
# choice_vbox centred at ypos 270; buttons gui.choice_button_width wide,
# gui.choice_button_borders' 5 px above and below, gui.choice_spacing apart.
got = tlay.call("choice", tstore, [Renpy.choice_items(%w[One Two])])
style_errors.push "template choice #{got.inspect}" unless got == [[:button, 245, 221, 790, 38, "One", "_choice(0)"],
                                                                   [:button, 245, 281, 790, 38, "Two", "_choice(1)"]]
# The window at the bottom, gui.textbox_height tall; namebox and dialogue
# at the gui name/dialogue positions.
got = tlay.call("say", tstore, %w[Eileen Hello])
style_errors.push "template say #{got.inspect}" unless got == [[:frame, 0, 535, 1280, 185, nil, nil],
                                                                [:frame, 240, 535, 70, 38, nil, nil],
                                                                [:text, 245, 540, 60, 28, "Eileen", nil],
                                                                [:text, 268, 585, 744, 28, "Hello", nil]]
# Navigation at gui.navigation_xpos, buttons gui.navigation_button_width
# wide; the darkening frame; the title bottom-right.
got = tlay.call("main_menu", tstore, [])
style_errors.push "template main_menu #{got.inspect}" unless
  got[1] == [:frame, 0, 0, 280, 720, nil, nil] && got[2] == [:button, 40, 242, 250, 36, "Start", "Start()"] &&
  got[2..7].map { |g| g[5] } == %w[Start Load Preferences About Help Quit] &&
  got[8] == [:text, 1100, 644, 160, 28, "Template Fixture", nil]
started = false
log = quietly do
  menu = RenpyVN.game_main_menu(tpl, ->(_l) { started = true }, ->(_s) {})
  RGSS::Input.key = RGSS::Input::C
  menu.update
  RGSS::Input.key = nil
end
style_errors.push "template title not started #{log.inspect}" unless started &&
                                                                  log.include?("[RENPY-SCREEN] main_menu: the game's screen is the title")
# The quick menu: an hbox centred on the bottom edge, each button padded by
# gui.quick_button_borders (10, 4, 10, 0) around its text.
got = tlay.call("quick_menu", tstore, [])
want = [["Back", 360, 60], ["History", 420, 90], ["Skip", 510, 60], ["Auto", 570, 60], ["Save", 630, 60],
        ["Q.Save", 690, 80], ["Q.Load", 770, 80], ["Prefs", 850, 70]].map do |t, x, w|
  [:button, x, 688, w, 32, t]
end
style_errors.push "template quick_menu #{got.inspect}" unless got.map { |g| g[0, 6] } == want
# Labels, bars, sliders, scrollbars and inputs take the template's styles.
wsrc = <<~RPY
  screen widgets():
      vbox:
          label "Settings"
          bar value StaticValue(3, 10) xsize 200
          bar value VariableValue("vol", 10) xsize 200
          vbar value StaticValue(1, 2) ysize 100
          vscrollbar value StaticValue(0, 1) ysize 100
          viewport:
              xysize (100, 50)
              scrollbars "vertical"
              vbox:
                  text "a"
                  text "b"
                  text "c"
          input default "Pat"
RPY
wscreens = Renpy::Script.parse(wsrc).screens
witems = nil
quietly do
  wctx = LAYOUT_CTX.merge(store: tstore.merge("vol" => 5), screens: wscreens, timers: [], keys: [],
                          styles: tpl.styles, image: ->(_n) { nil })
  wscope = Renpy::ScreenScope.new({}, wctx[:store], wctx[:store])
  witems = Renpy.screen_layout(wscreens["widgets"], wscope, wctx, 1280, 720)
end
got = witems.map { |it| [it.kind, it.x, it.y, it.w, it.h] }
style_errors.push "template widgets #{got.inspect}" unless
  got == [[:text, 0, 0, 80, 28], [:bar, 0, 28, 200, 38], [:bar, 0, 66, 200, 38], [:bar, 0, 104, 38, 100],
          [:bar, 0, 204, 18, 100], [:viewport, 0, 304, 100, 50], [:text, 0, 304, 10, 28], [:text, 0, 332, 10, 28],
          [:text, 0, 360, 10, 28], [:button, 0, 354, 40, 28]]
label_it, bar_it, slider_it, vbar_it, vsb_it, vp_it = witems
style_errors.push "template label text #{label_it.props.inspect}" unless
  label_it.props["size"] == "gui.label_text_size" && label_it.props["color"] == "gui.accent_color"
style_errors.push "template bar style #{bar_it.props.inspect}" unless
  bar_it.props["left_bar"].start_with?('Frame("gui/bar/left.png"') &&
  slider_it.props["thumb"] == '"gui/slider/horizontal_[prefix_]thumb.png"' &&
  vbar_it.props["bottom_bar"].start_with?('Frame("gui/bar/bottom.png"') &&
  vsb_it.props["base_bar"].start_with?('Frame("gui/scrollbar/vertical_[prefix_]bar.png"') &&
  vp_it.props["vscrollbar_thumb"].start_with?('Frame("gui/scrollbar/vertical_[prefix_]thumb.png"') &&
  witems[9].props["color"] == "gui.accent_color"
# Drawn, each takes its style's images (idle_ for the unselected).
wlog = quietly do
  view = RenpyVN::ScreenView.new(tpl, wscreens["widgets"], tstore.merge("vol" => 5), false)
  loaded = view.instance_variable_get(:@images).keys.sort
  want_imgs = ["gui/bar/bottom.png", "gui/bar/left.png", "gui/bar/right.png", "gui/bar/top.png",
               "gui/scrollbar/vertical_idle_bar.png", "gui/scrollbar/vertical_idle_thumb.png",
               "gui/slider/horizontal_idle_bar.png", "gui/slider/horizontal_idle_thumb.png"]
  style_errors.push "template widget images #{loaded.inspect}" unless loaded == want_imgs
end
style_errors.push "template widget styles #{wlog.inspect}" unless
  wlog.include?("[RENPY-STYLE] widgets: styles bar, default, input, label_text, slider, vbar, vscrollbar")
Dir.mktmpdir do |tmp|
  Dir.mkdir(File.join(tmp, "game"))
  File.write(File.join(tmp, "game", "script.rpy"), <<~RPY)
    python early:
        def layers(st, at):
            calls.append(st)
            if st == 0:
                return Composite((40, 30)), 0.03
            return Composite((80, 30)), None
    default calls = []
    image backdrop = DynamicDisplayable(layers)
    screen main_menu():
        add "backdrop"
    label start:
        return
  RPY
  proj = Renpy::Project.new(tmp)
  store = Renpy.title_store(proj)
  view = RenpyVN::ScreenView.new(proj, proj.screens["main_menu"], store, true)
  widths = [view.items.first.w]
  5.times do
    view.tick
    widths.push(view.items.first.w)
  end
  style_errors.push "dynamic screen timing #{widths.inspect}" unless
    widths == [40, 40, 80, 80, 80, 80] && store["calls"].size == 2
end
# An Image() background keeps its size, placed by its own align.
spec = Renpy.style_background('Image("gui/textbox.png", xalign=0.5, yalign=1.0)', {}, "idle_")
style_errors.push "Image() spec #{spec.inspect}" unless spec == [:file, "gui/textbox.png", [0.5, 1.0]]
canvas = Class.new do
  attr_reader :calls

  def initialize
    @calls = []
  end

  def blt(x, y, _b, _r)
    @calls.push([:blt, x, y])
  end
end.new
img = Struct.new(:width, :height).new(1000, 100)
RenpyVN.paint(canvas, spec, 0, 535, 1280, 185, ->(_n) { img })
style_errors.push "Image() placed #{canvas.calls.inspect}" unless canvas.calls == [[:blt, 140, 620]]
# size_group: the narrower button is widened to its group's widest.
gsc = Renpy::Script.parse(<<~RPY).screens["g"]
  screen g():
      vbox:
          textbutton "ab" action Return(1) size_group "n"
          textbutton "abcdef" action Return(2) size_group "n"
RPY
got = nil
quietly do
  gstore = {}
  gctx = LAYOUT_CTX.merge(store: gstore, screens: { "g" => gsc }, timers: [], keys: [])
  got = Renpy.screen_layout(gsc, Renpy::ScreenScope.new({}, gstore, gstore), gctx, 1280, 720).map(&:w)
end
style_errors.push "size_group #{got.inspect}" unless got == [60, 60]
style_errors.push "outlines" unless Renpy.style_outline([[2, "#000", 0, 0]]) == [0, 0, 0, 255] &&
                                    Renpy.style_outline([]) == false && Renpy.style_outline(nil).nil?
# Played from a copy: the run autosaves into the project's save/. Text is
# 10 px a character, and every draw_text is recorded.
log = nil
draws = []
# The stub Window's contents is the window itself.
[RGSS::Bitmap, RGSS::Window].each do |k|
  k.class_eval do
    define_method(:text_size) { |s| Struct.new(:width, :height).new(s.to_s.size * 10, 28) }
    define_method(:draw_text) { |*a| draws.push([k == RGSS::Window ? :say : :screen] + a) }
  end
end
press = lambda do |scene, k|
  RGSS::Input.key = k
  scene.update
  RGSS::Input.key = nil
end
click = lambda do |scene, x, y|
  RGSS::Input.mouse_x = x
  RGSS::Input.mouse_y = y
  RGSS::Input.mouse_down = true
  RenpyVN::Pointer.poll
  scene.update
  RGSS::Input.mouse_down = false
  RenpyVN::Pointer.poll
end
said = nil
Dir.mktmpdir do |tmp|
  FileUtils.cp_r(File.join(TEMPLATE_DIR, "game"), tmp)
  play = Renpy::Project.new(tmp)
  log = quietly do
    scene = RenpyVN::PlayScene.new(play, play.stmts, play.labels["start"], -> {})
    scene.update
    said = draws.select { |d| d[0] == :say }
    draws.clear
    press.call(scene, RGSS::Input::C)
    said.concat(draws.select { |d| d[0] == :say })
    # Quick menu: Q.Save, Skip on and off, Auto, Back (rollback), Q.Load,
    # History, then Prefs: the preferences screen, closed by cancel.
    click.call(scene, 730, 700)
    click.call(scene, 530, 700)
    click.call(scene, 530, 700)
    click.call(scene, 600, 700)
    click.call(scene, 600, 700)
    click.call(scene, 380, 700)
    click.call(scene, 810, 700)
    [RGSS::Input::UP, RGSS::Input::C].each { |k| press.call(scene, k) }
    click.call(scene, 450, 700)
    press.call(scene, RGSS::Input::B)
    click.call(scene, 660, 700)
    press.call(scene, RGSS::Input::B)
    click.call(scene, 890, 700)
    press.call(scene, RGSS::Input::B)
    [RGSS::Input::C, RGSS::Input::DOWN, RGSS::Input::C, RGSS::Input::C].each do |k|
      press.call(scene, k)
    end
  end
end
[RGSS::Bitmap, RGSS::Window].each do |k|
  k.class_eval do
    remove_method :text_size
    remove_method :draw_text
  end
end
# Eileen's name in the namebox at gui.name_xpos plus its 5 px border, the
# line at gui.dialogue_xpos/ypos; both relative to the say box's top-left
# (0, 535). The narrated line wraps at gui.dialogue_width.
want_draws = [[245, 5, 62, 36, "Eileen", 0], [268, 50, 744, 28, "The template's say screen draws this."],
              [268, 50, 744, 28, "A narrated line long enough that the template's dialogue width has to wrap "],
              [268, 78, 744, 28, "it onto a second row of the box."]].map { |d| [:say] + d }
style_errors.push "template say draws #{said.inspect}" unless said == want_draws
["[RENPY-SCREEN] say: window 0,535 1280x185, dialogue at 268,585 744 wide, 4 rows, from the game's screen",
 "[RENPY-SCREEN] overlay quick_menu: 8 buttons run here",
 "[RENPY-SCREEN] quick_menu pick \"Prefs\"", "[RENPY-PREFS] open (built-in screen)", "[RENPY-PREFS] closed",
 "[RENPY-STYLE] font DejaVuSans.ttf: not in game/; default font",
 "[RENPY-SCREEN] quick_menu pick \"Q.Save\"", "[RENPY-SAVE] slot=quick-1 pc=",
 "[RENPY-SKIP] on", "[RENPY-SKIP] off", "[RENPY-AUTO] on", "[RENPY-AUTO] off",
 "[RENPY-ROLLBACK] pc=", "[RENPY-LOAD] slot=quick-1 pc=", "[RENPY-HISTORY]",
 "[RENPY-SCREEN] choice: 2 options through the game's screen",
 "[RENPY-STYLE] choice: styles choice_button, choice_button_text, choice_vbox",
 "[RENPY-DIALOGUE] Eileen: Right it is."].each do |want_line|
  style_errors.push "template play log lacks #{want_line}" unless log.include?(want_line)
end
if style_errors.empty?
  puts "== styles"
  puts "  ok: style statements, inheritance, gui properties; the template's say/choice/main_menu at its geometry"
else
  style_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end


# The font preferences on the game's own say and choice screens and on
# renpy.input's box, each redrawn the moment the preference changes.
font_errors = []
Dir.mktmpdir do |tmp|
  FileUtils.cp_r(File.join(TEMPLATE_DIR, "game"), tmp)
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define e = Character("Eileen")
    label start:
        e "Before the change."
        menu:
            "Left":
                pass
            "Right":
                pass
        python:
            name = renpy.input("Name?")
        "done"
  RPY
  proj = Renpy::Project.new(tmp)
  fdraws = []
  [RGSS::Bitmap, RGSS::Window].each do |k|
    k.class_eval do
      define_method(:text_size) { |s| Struct.new(:width, :height).new(s.to_s.size * 10, 28) }
      define_method(:draw_text) { |*a| fdraws.push([k == RGSS::Window ? :say : :screen] + a) }
    end
  end
  heights = lambda do |sc|
    sc.instance_variable_get(:@choice_view).items.select { |it| it.kind == :button }.map(&:h)
  end
  got = {}
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    scene.update
    got[:say1] = fdraws.select { |d| d[0] == :say }.map { |d| [d[4], d[5]] }
    fdraws.clear
    scene.send(:change_preference, "font size", 1.5)
    got[:say2] = fdraws.select { |d| d[0] == :say }.map { |d| [d[4], d[5]] }
    scene.send(:change_preference, "font size", 1.0)
    press.call(scene, RGSS::Input::C)
    got[:menu1] = heights.call(scene)
    scene.send(:change_preference, "font line spacing", 1.5)
    got[:menu2] = heights.call(scene)
    scene.send(:change_preference, "font line spacing", 1.0)
    press.call(scene, RGSS::Input::C)
    win = scene.instance_variable_get(:@text_input)
    got[:input1] = win.nil? ? nil : scene.send(:text_input_rect, win[1])[3]
    fdraws.clear
    scene.send(:change_preference, "font size", 1.5)
    got[:input2] = win.nil? ? nil : scene.send(:text_input_rect, win[1])[3]
    got[:prompt] = fdraws.select { |d| d[5] == "Name?" }.map { |d| d[4] }
  end
  [RGSS::Bitmap, RGSS::Window].each do |k|
    k.class_eval do
      remove_method :text_size
      remove_method :draw_text
    end
  end
  want = { say1: [[36, "Eileen"], [28, "Before the change."]], say2: [[54, "Eileen"], [42, "Before the change."]],
           menu1: [38, 38], menu2: [52, 52], input1: 96, input2: 124, prompt: [42] }
  font_errors.push "game screens at the font preferences #{got.inspect}" unless got == want
  font_errors.push "restyle log #{log.inspect}" unless log.include?("[RENPY-TEXT] font size 1.5, rows 42 px: redrawn now") &&
                                                       log.include?("[RENPY-SCREEN] say: window 0,535 1280x185, dialogue at 268,585 744 wide, 3 rows")
end
if font_errors.empty?
  puts "== font preferences on the game's screens"
  puts "  ok: say and choice screens, renpy.input's box, redrawn as the preference changes"
else
  font_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end
# Preferences (controls.rb): the quick menu's keyboard focus and hover, the
# built-in screen's toggles and bars, their effect on text speed and audio,
# persistence past rollback and into a new run, the game menu's row and a
# game's own `screen preferences`.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define e = Character("Eileen")
    label start:
        e "one"
        e "two"
        menu:
            "Pick":
                "picked"
        "end"
        return
  RPY
  File.write("#{tmp}/game/screens.rpy", <<~RPY)
    screen quick_menu():
        hbox:
            xalign 0.5
            yalign 1.0
            textbutton "Back" xsize 18 action Rollback()
            textbutton "Prefs" xsize 18 action ShowMenu("preferences")
    init python:
        config.overlay_screens.append("quick_menu")
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  press = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
    end
  end
  pref_errors = []
  quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  quick = scene.instance_variable_get(:@overlays)[0]
  press.call(nil)
  press.call(RGSS::Input::RIGHT)
  press.call(RGSS::Input::RIGHT)
  pref_errors.push "key focus #{quick.instance_variable_get(:@focus).inspect}" unless quick.instance_variable_get(:@focus) == 1
  log = press.call(RGSS::Input::C)
  pref_errors.push "quick Prefs #{log.inspect}" unless log.include?('quick_menu pick "Prefs"') &&
                                                       log.include?("[RENPY-PREFS] open (built-in screen)")
  # Return, Window, Fullscreen, Unseen Text, After Choices, then the bars.
  log = [RGSS::Input::DOWN, RGSS::Input::DOWN, RGSS::Input::C, RGSS::Input::DOWN, RGSS::Input::C,
         RGSS::Input::DOWN, RGSS::Input::DOWN, RGSS::Input::LEFT, RGSS::Input::DOWN, RGSS::Input::RIGHT,
         RGSS::Input::DOWN, RGSS::Input::LEFT].map { |k| press.call(k) }.join
  ["display fullscreen: this display has no fullscreen mode", "[RENPY-PREFS] skip_unseen = True",
   "[RENPY-PREFS] text_cps = 190", "[RENPY-PREFS] afm_time = 17", "[RENPY-PREFS] volumes = {'music': 0.9}"].each do |w|
    pref_errors.push "prefs log lacks #{w}" unless log.include?(w)
  end
  log = press.call(RGSS::Input::B)
  pref_errors.push "prefs close #{log.inspect}" unless log.include?("[RENPY-PREFS] closed") &&
                                                      scene.instance_variable_get(:@prefs).nil?
  pref_errors.push "text cps" unless scene.send(:text_cps, {}) == 190.0
  pref_errors.push "music volume" unless scene.send(:audio_volume, "music", 0.5) == 45
  pref_errors.push "skip unseen" unless scene.send(:skip_stops?) == false
  disk = {}
  quietly { Renpy.load_persistent(tmp, disk) }
  pref_errors.push "persistent #{disk.inspect}" unless disk["persistent._preferences.text_cps"] == 190
  press.call(RGSS::Input::C)
  press.call(RGSS::Input::L)
  store = scene.instance_variable_get(:@store)
  pref_errors.push "rolled back prefs" unless Renpy.pref_text_cps(store) == 190 && Renpy.pref_afm_time(store) == 17
  # Hover highlights the button under the pointer; moving off clears it.
  back = quick.items.find { |it| it.text == "Back" }
  RGSS::Input.mouse_x = back.x + 2
  RGSS::Input.mouse_y = back.y + 2
  RenpyVN::Pointer.poll
  press.call(nil)
  pref_errors.push "hover #{quick.instance_variable_get(:@focus).inspect}" unless quick.instance_variable_get(:@focus).zero?
  RGSS::Input.mouse_x = 0
  RGSS::Input.mouse_y = 0
  RenpyVN::Pointer.poll
  press.call(nil)
  pref_errors.push "hover kept" unless quick.instance_variable_get(:@focus).nil?
  RenpyVN::Pointer.poll
  # The game menu (cancel at a line) offers Preferences after the slots.
  press.call(RGSS::Input::B)
  press.call(RGSS::Input::UP)
  log = press.call(RGSS::Input::C)
  pref_errors.push "game menu row #{log.inspect}" unless log.include?("[RENPY-PREFS] open")
  press.call(RGSS::Input::B)
  # Skipping goes on past a menu once "After Choices" is set.
  quietly { scene.send(:change_preference, "after choices", "skip") }
  scene.instance_variable_set(:@skip_on, true)
  6.times { press.call(nil) }
  pref_errors.push "after choices" unless scene.instance_variable_get(:@choices_win) &&
                                          scene.instance_variable_get(:@skip_on)
  # A new run reads the player's values back.
  quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  pref_errors.push "next run" unless scene.send(:text_cps, {}) == 190.0
  # A game's own screen, when the subset can run a preference in it.
  File.write("#{tmp}/game/screens.rpy", <<~RPY)
    screen preferences():
        vbox:
            textbutton "Done" action Return()
            textbutton "Fast" action Preference("text speed", 0)
  RPY
  proj = Renpy::Project.new(tmp)
  quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  log = quietly { scene.send(:open_preferences) }
  log += [RGSS::Input::DOWN, RGSS::Input::C, RGSS::Input::UP, RGSS::Input::C].map { |k| press.call(k) }.join
  ["[RENPY-PREFS] open (the game's screen)", "[RENPY-PREFS] text_cps = 0", "[RENPY-PREFS] closed"].each do |w|
    pref_errors.push "game screen log lacks #{w}" unless log.include?(w)
  end
  if pref_errors.empty?
    puts "== preferences"
    puts "  ok: quick menu focus/hover, built-in and game screens, text/afm/volume/skip, persistence, game menu"
  else
    pref_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# More preferences and voice actions (controls.rb, audio.rb, screen.rb): a
# bar dragged by the mouse, a click on the rollback side, mixer mutes, wait
# for voice and voice sustain, the voice actions, and the built-in title's
# Preferences row.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define e = Character("Eileen", voice_tag="eileen")
    label start:
        e "one"
        e "two"
        e "three"
        return
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  press = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
    end
  end
  mouse = lambda do |x, y, down|
    RGSS::Input.mouse_x = x
    RGSS::Input.mouse_y = y
    RGSS::Input.mouse_down = down
    RenpyVN::Pointer.poll
    press.call(nil)
  end
  more_errors = []
  quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  store = scene.instance_variable_get(:@store)
  # Press on the music bar's middle, drag to a fifth, release, move on.
  quietly { scene.send(:open_preferences) }
  view = scene.instance_variable_get(:@prefs).instance_variable_get(:@view)
  bar = view.items.find { |it| it.kind == :bar && it.extra[:pref] == "music volume" }
  y = bar.y + 2
  log = mouse.call(bar.x + bar.w / 2, y, true)
  log += mouse.call(bar.x + bar.w / 5, y, true)
  log += mouse.call(bar.x + bar.w / 5, y, false)
  log += mouse.call(bar.x + bar.w - 1, y, false)
  more_errors.push "bar drag #{log.inspect}" unless log.include?("volumes = {'music': 0.5}") &&
                                                    log.include?("volumes = {'music': 0.2}") &&
                                                    Renpy.pref_volume(store, "music") == 0.2
  press.call(RGSS::Input::B)
  # Mutes zero a mixer; "all" covers main too.
  quietly { scene.send(:change_preference, "music mute", "enable") }
  more_errors.push "music mute" unless scene.send(:audio_volume, "music", 1.0).zero? &&
                                       scene.send(:action_checked?, 'Preference("music mute", "toggle")')
  quietly { scene.send(:change_preference, "all mute", "toggle") }
  quietly { scene.send(:change_preference, "all mute", "toggle") }
  more_errors.push "all mute" unless Renpy.mixers_muted?(store, "all") == false && scene.send(:audio_volume, "sfx", 1.0) == 100
  # A click on the left fifth at a line rolls back once the side is set.
  press.call(RGSS::Input::C)
  quietly { scene.send(:change_preference, "rollback side", "left") }
  mouse.call(600, 300, false)
  log = mouse.call(10, 300, true)
  mouse.call(10, 300, false)
  more_errors.push "rollback side #{log.inspect}" unless log.include?("[RENPY-ROLLBACK] click on the left side") &&
                                                         log.include?("[RENPY-DIALOGUE] Eileen: one")
  # Auto-forward holds while a voice of known length plays, unless off.
  scene.instance_variable_set(:@voice_on, :bgs)
  more_errors.push "wait voice on" unless scene.send(:voice_holds_auto?)
  quietly { scene.send(:change_preference, "wait for voice", "disable") }
  more_errors.push "wait voice off" if scene.send(:voice_holds_auto?)
  quietly { scene.send(:change_preference, "voice sustain", "enable") }
  log = quietly { scene.send(:voice_for_line, nil) }
  more_errors.push "voice sustain #{log.inspect}" unless log.include?("voice sustained into the next line") &&
                                                         scene.instance_variable_get(:@voice_on) == :bgs
  quietly { scene.send(:change_preference, "voice sustain", "disable") }
  scene.instance_variable_set(:@voice_on, nil)
  # Voice actions: mutes kept in persistent._voice_mute, the replay of the
  # last voice and a character's sample. Rollback made a new store.
  store = scene.instance_variable_get(:@store)
  log = quietly { scene.send(:run_control_action, "VoiceReplay", []) }
  log += quietly { scene.send(:run_control_action, "ToggleVoiceMute", ['"eileen"']) }
  more_errors.push "voice mute #{log.inspect}" unless log.include?("VoiceReplay: no voice played yet") &&
                                                      Renpy.voice_muted?(store, "eileen") &&
                                                      scene.send(:action_checked?, 'ToggleVoiceMute("eileen")')
  log = quietly { scene.send(:run_control_action, "PlayCharacterVoice", ['"eileen"', '"v.ogg"']) }
  log += quietly { scene.send(:run_control_action, "SetVoiceMute", ['"eileen"', "False"]) }
  log += quietly { scene.send(:run_control_action, "PlayCharacterVoice", ['"eileen"', '"v.ogg"']) }
  more_errors.push "character voice #{log.inspect}" unless log.include?("voice v.ogg muted (voice_tag eileen)") &&
                                                           log.include?("play voice -> v.ogg") &&
                                                           !Renpy.voice_muted?(store, "eileen")
  disk = {}
  quietly { Renpy.load_persistent(tmp, disk) }
  more_errors.push "voice mute saved #{disk.inspect}" unless disk["persistent._voice_mute"] == []
  # The built-in title (no main_menu screen) has a Preferences row.
  title = nil
  quietly { title = RenpyVN::MenuScene.new(proj, ->(_l) {}, -> {}, ->(_s) {}) }
  scene = title
  log = [RGSS::Input::DOWN, RGSS::Input::DOWN, RGSS::Input::DOWN, RGSS::Input::C].map { |k| press.call(k) }.join
  more_errors.push "title prefs #{log.inspect}" unless log.include?("[RENPY-PREFS] open (built-in screen)")
  log = press.call(RGSS::Input::B)
  more_errors.push "title prefs close #{log.inspect}" unless log.include?("[RENPY-PREFS] closed")
  RGSS::Input.mouse_down = false
  RGSS::Input.mouse_x = 0
  RGSS::Input.mouse_y = 0
  RenpyVN::Pointer.poll
  if more_errors.empty?
    puts "== more preferences"
    puts "  ok: bar drag, mutes, rollback side, wait for voice, voice sustain, voice actions, title Preferences"
  else
    more_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Bars of a shown screen over the running game (screen.rb) and the
# preferences that are kept or acted on (controls.rb): a press and drag on a
# HUD bar that does not advance the line, arrows over a hovered bar, a click
# off the bars that does, read-only bars drawn, emphasize audio, show empty
# window, high contrast text, the voicing modes and number preferences.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~RPY)
    define e = Character("Eileen")
    default persistent.zoom = 5
    default v = 2
    label start:
        show screen hud
        e "one"
        e "two"
        window show
        e "three"
        return
  RPY
  File.write("#{tmp}/game/screens.rpy", <<~RPY)
    screen hud():
        vbox:
            xpos 0
            ypos 0
            bar value Preference("music volume") xsize 200
            bar value StaticValue(3, 10) xsize 200
            bar value FieldValue(persistent, "zoom", 10) xsize 200
            vbar value VariableValue("v", 10) ysize 100
  RPY
  proj = Renpy::Project.new(tmp)
  scene = nil
  press = lambda do |k|
    quietly do
      RGSS::Input.key = k
      scene.update
      RGSS::Input.key = nil
    end
  end
  mouse = lambda do |x, y, down|
    RGSS::Input.mouse_x = x
    RGSS::Input.mouse_y = y
    RGSS::Input.mouse_down = down
    RenpyVN::Pointer.poll
    press.call(nil)
  end
  hud_errors = []
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  hud_errors.push "show log #{log.inspect}" unless log.include?("[RENPY-SCREEN] show hud (4 bars, 3 adjustable over the game)")
  store = scene.instance_variable_get(:@store)
  view = scene.instance_variable_get(:@screens_shown)["hud"]
  bars = view.items.select { |it| it.kind == :bar }
  music, static, field, vbar = bars
  hud_errors.push "read-only bar #{static.extra.inspect}" unless static.extra[:var].nil? && static.extra[:value] == 3 &&
                                                                 !view.adjustable_bars.include?(view.items.index(static)) &&
                                                                 !view.sprite.nil?
  # A press on the music bar sets it and follows the held press; the line
  # stays where it is.
  log = mouse.call(music.x + music.w / 5, music.y + 2, true)
  log += mouse.call(music.x + music.w / 2, music.y + 2, true)
  log += mouse.call(music.x + music.w / 2, music.y + 2, false)
  hud_errors.push "hud drag #{log.inspect}" unless log.include?("volumes = {'music': 0.2}") &&
                                                   log.include?("volumes = {'music': 0.5}") &&
                                                   !log.include?("Eileen: two") && Renpy.pref_volume(store, "music") == 0.5
  # RIGHT over the FieldValue bar steps the persistent field; the vbar
  # takes the value under the pointer.
  mouse.call(field.x + 4, field.y + 2, false)
  log = press.call(RGSS::Input::RIGHT)
  log += mouse.call(vbar.x + 2, vbar.y + vbar.h / 2, true)
  mouse.call(vbar.x + 2, vbar.y + vbar.h / 2, false)
  hud_errors.push "field/vbar #{log.inspect}" unless store["persistent.zoom"] == 6 && store["v"] == 5 &&
                                                     !log.include?("Eileen: two")
  # A click away from the bars advances the line as before.
  mouse.call(600, 400, false)
  log = mouse.call(600, 400, true)
  mouse.call(600, 400, false)
  hud_errors.push "click off the bars #{log.inspect}" unless log.include?("[RENPY-DIALOGUE] Eileen: two")
  # Emphasize audio ducks the playing track while a voice plays.
  quietly { scene.send(:change_preference, "music volume", 1.0) }
  quietly { scene.send(:change_preference, "emphasize audio", "enable") }
  scene.instance_variable_set(:@playlist, ["a.ogg"])
  scene.instance_variable_set(:@voice_on, :bgs)
  log = quietly { scene.send(:emphasize_follow) }
  log += quietly { scene.send(:voice_ended) }
  hud_errors.push "emphasize #{log.inspect}" unless log.include?("music at 80 under the voice (emphasize audio)") &&
                                                    log.include?("music at 100 (emphasize audio)")
  quietly { scene.send(:change_preference, "emphasize audio", "disable") }
  scene.instance_variable_set(:@playlist, nil)
  # "show empty window" hide: `window show` leaves no window between lines.
  quietly { scene.send(:change_preference, "show empty window", "hide") }
  log = press.call(RGSS::Input::C)
  hud_errors.push "empty window #{log.inspect}" unless log.include?("[RENPY-WINDOW] show\n[RENPY-WINDOW] no empty window")
  quietly { scene.send(:change_preference, "show empty window", "show") }
  # High contrast, voicing modes and the number preferences.
  quietly { scene.send(:change_preference, "high contrast text", "toggle") }
  hud_errors.push "high contrast" unless Renpy.high_contrast?(store)
  log = quietly { scene.send(:change_preference, "debug voicing", "enable") }
  hud_errors.push "debug voicing #{log.inspect}" unless log.include?("debug voicing: the spoken text") &&
                                                        scene.send(:action_checked?, 'Preference("debug voicing", "toggle")') &&
                                                        !scene.send(:action_checked?, 'Preference("clipboard voicing", "toggle")')
  quietly { scene.send(:change_preference, "debug voicing", "disable") }
  log = quietly { scene.send(:change_preference, "font size", 2.0) }
  spec = Renpy.pref_bar("font size", store).merge(pref: "font size")
  hud_errors.push "font size #{log.inspect} #{spec.inspect}" unless log.include?("font_size = 1.5") && spec[:value] == 1.0 &&
                                                                    Renpy.screen_bar_action(spec, -0.5) == "Preference('font size', 1.0)"
  log = quietly { scene.send(:change_preference, "gl tearing", true) }
  log += quietly { scene.send(:change_preference, "display", 2.0) }
  hud_errors.push "kept/unsupported #{log.inspect}" unless log.include?("gl_tearing: the renderer is the engine's; kept") &&
                                                           log.include?('Preference("display", 2.0): not supported')
  hud_errors.push "menus are not preferences" if Renpy.pref_name?("accessibility menu") || Renpy.pref_name?("joystick")
  quietly { scene.send(:change_preference, "high contrast text", "disable") }
  RGSS::Input.mouse_down = false
  RGSS::Input.mouse_x = 0
  RGSS::Input.mouse_y = 0
  RenpyVN::Pointer.poll
  if hud_errors.empty?
    puts "== screen bars and kept preferences"
    puts "  ok: HUD bar drag/arrows over dialogue, FieldValue, read-only bars, emphasize audio, empty window, voicing"
  else
    hud_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# A genuine RPA-3.0 archive (scripts/renpy/gen_rpa_fixture.rb wrote it, byte
# for byte as Python's own pickle/zlib does): the reader's header, index and member reads.
ARCHIVE_DIR = File.expand_path('fixtures/rpa/game', __dir__)
archive = Renpy::Archive.open(File.join(ARCHIVE_DIR, "data.rpa"))
archive_errors = []
archive_errors.push "version #{archive.version}" unless archive.version == 3
archive_errors.push "key #{archive.key.inspect}" unless archive.key == [0x42, 0x42, 0x42, 0x42]
archive_errors.push "entries #{archive.entries.keys.inspect}" unless archive.entries.keys.sort == ["game/images/bg.png", "game/script.rpy"]
archive_errors.push "script content" unless archive.read("game/script.rpy") == "label start:\n    \"from the archive\"\n"
archive_errors.push "binary content" unless archive.read("game/images/bg.png") == (0...64).map(&:chr).join
archive_errors.push "exist?" unless archive.exist?("game/script.rpy") && !archive.exist?("nope")
begin
  archive.read("nope")
  archive_errors.push "missing member not refused"
rescue Renpy::Error
end
if archive_errors.empty?
  puts "== #{ARCHIVE_DIR}/data.rpa"
  puts "  ok: RPA-3.0 header, index and members read"
else
  archive_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# Displayables of the game's own shown as images: drawn again when
# renpy.redraw is due, given the frame's events before the line, a value
# ending the line or pause, and a `with` written in Python.
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~'RPY')
    init python:
        import pygame
        class Pad(renpy.Displayable):
            def __init__(self, **kwargs):
                super(Pad, self).__init__(**kwargs)
                self.drawn = 0
                self.seen = []
            def render(self, width, height, st, at):
                self.drawn += 1
                renpy.redraw(self, 0.1)
                return renpy.Render(300, 200)
            def event(self, ev, x, y, st):
                if ev.type == pygame.MOUSEBUTTONDOWN:
                    self.seen.append((x, y))
                    raise renpy.IgnoreEvent()
                if ev.type == pygame.KEYDOWN and ev.key == pygame.K_LEFT:
                    self.seen.append("left")
                    raise renpy.IgnoreEvent()
                if ev.type == pygame.KEYDOWN and ev.key == pygame.K_UP:
                    return "up"
        class Cut(renpy.display.transition.Transition):
            def __init__(self, old_widget=None, new_widget=None, **kwargs):
                super(Cut, self).__init__(0.1, **kwargs)
                self.new_widget = new_widget
            def render(self, width, height, st, at):
                return renpy.render(self.new_widget, width, height, st, at)
    default pad = Pad(xpos=100, ypos=50, xanchor=0, yanchor=0)
    image pad = pad
    image gone = Missing(1)
    label start:
        show pad with Cut
        "one"
        "two"
        "three"
        python:
            got = renpy.pause()
        "four [got]"
        show expression Pad() as other
        show gone
        hide pad
        "five"
        show kid at spot
        "six"
        show kid at right
        with None
        show kid at spot
        with MoveTransition(0.5)
        "seven"
        return
    transform spot:
        xalign 0.0 yalign 0.0
    image kid = "kid.png"
  RPY
  proj = Renpy::Project.new(tmp)
  said = lambda { |text| text.lines.grep(/\A\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") } }
  scene = nil
  frame = lambda do |n, key = nil, down = nil|
    n.times do
      RGSS::Input.key = key
      RGSS::Input.mouse_down = down unless down.nil?
      RenpyVN::Pointer.poll
      scene.update
      RGSS::Input.key = nil
    end
  end
  errors = []
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    frame.call(10)
  end
  errors.push "transition #{log}" unless log.include?("[RENPY-WITH] widget Cut 6 frames") && said.call(log) == ["one"]
  errors.push "place #{log[/.*own place.*/]}" unless log.include?("[RENPY-AT] pad own place 100,50")
  pad = scene.instance_variable_get(:@store)["pad"]
  drawn = pad.attrs["drawn"]
  quietly { frame.call(60) }
  # Every 0.1s, not every frame.
  errors.push "redraws #{pad.attrs["drawn"] - drawn}" unless (9..11).cover?(pad.attrs["drawn"] - drawn)
  RGSS::Input.mouse_x = 130
  RGSS::Input.mouse_y = 90
  log = quietly { frame.call(2, nil, true) }
  errors.push "a press alone advanced #{log}" unless said.call(log).empty? && pad.attrs["seen"] == [[30, 40]]
  log = quietly { frame.call(2, nil, false) }
  errors.push "the button coming up #{log}" unless said.call(log) == ["two"]
  log = quietly { frame.call(1, RGSS::Input::LEFT) }
  errors.push "ignored key #{log}" unless said.call(log).empty? && pad.attrs["seen"].last == "left"
  log = quietly { frame.call(1, RGSS::Input::UP) }
  errors.push "value ends a line #{log}" unless said.call(log) == ["three"]
  log = quietly { [1, 3].each { |n| frame.call(n, n == 1 ? RGSS::Input::C : nil) } }
  errors.push "confirm #{log}" unless said.call(log).empty?
  log = quietly { frame.call(1, RGSS::Input::UP) }
  errors.push "value ends a pause #{log}" unless said.call(log) == ["four up"]
  log = quietly { frame.call(1, RGSS::Input::C) }
  errors.push "show expression #{log}" unless said.call(log) == ["five"] && log.include?("other shows a Pad") &&
                                                log.include?("Missing")
  # An image a finished transform places moves as any other.
  log = quietly { 2.times { frame.call(1, RGSS::Input::C); frame.call(40) } }
  errors.push "a placed image in a move #{log}" unless said.call(log).last == "seven" && log.include?("[RENPY-MOVE] kid 1280,720 -> 0,0")
  RGSS::Input.mouse_x = RGSS::Input.mouse_y = 0
  if errors.empty?
    puts "== displayables shown as images"
    puts "  ok: place, redraw times, events before the line, IgnoreEvent, returned values, a transition in Python"
  else
    errors.each { |m| warn "  FAIL displayables: #{m}" }
    exit 1
  end
end

Dir.mktmpdir do |tmp|
  g = File.join(tmp, "game")
  FileUtils.mkdir_p(File.join(g, "images", "sub"))
  FileUtils.mkdir_p(File.join(g, "saves"))
  File.write(File.join(g, "notes.txt"), "x")
  File.write(File.join(g, "images", "a.png"), "x")
  File.write(File.join(g, "images", "sub", "b.jpg"), "x")
  File.write(File.join(g, "saves", "skip.sav"), "x")
  proj = Struct.new(:dir, :archives).new(tmp, {})
  Renpy::PyLib.bind_scene(proj, nil)
  files = Renpy::PyLib.call("renpy.list_files", [], {}, {})
  want = ["images/a.png", "images/sub/b.jpg", "notes.txt"]
  unless files == want
    warn "  FAIL renpy.list_files: #{files.inspect} != #{want.inspect}"
    exit 1
  end
end

# A transform taking old_widget and new_widget runs as a transition for its
# delay; a menu's screen= and other arguments reach the screen it names.
ATL_WITH_SRC = <<~RPY
  transform spin(duration=1.0, new_widget=None, old_widget=None):
      delay duration
      old_widget
      events False
      easeout (duration / 2) rotate 360.0 xzoom 0.5
      new_widget
      time duration
      events True
  image bg a = Solid("#f00")
  image bg b = Solid("#00f")
  image ring = Solid("#ff0")
  image twin = Solid("#0ff")
  image clip = Movie(play="x.webm", start_image="bg a")
  init python:
      def drift(trans, st, at):
          trans.xoffset = 7
          return None
      class Counter(renpy.Displayable):
          def __init__(self):
              super(Counter, self).__init__()
              self.n = 0
          def render(self, width, height, st, at):
              self.n += 1
              return renpy.Render(10, 10)
  transform orbit:
      around (640, 360) angle 0 radius 100
      function drift
      linear 1.0 angle 90
  transform pair:
      contains:
          "bg a"
          linear 1.0 xpos 100
      contains:
          Solid("#0f0")
  screen pick(items, tone=1):
      vbox:
          text "tone [tone]"
          for i in items:
              textbutton i.caption action i.action
  label start:
      scene bg a
      "one"
      scene bg b with spin(0.5)
      scene bg b with {"master": Dissolve(0.1)}
      show ring at orbit
      show twin at pair
      show ring as low zorder -1
      show twin as under behind ring, low
      show expression Counter() as count
      show clip
      "two"
      menu (screen="pick", tone=3):
          "A":
              "picked"
      $ got = renpy.display_menu([("X", 7)], screen="pick", tone=5)
      "got [got]"
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", ATL_WITH_SRC)
  proj = Renpy::Project.new(tmp)
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    confirm = lambda do
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
    end
    confirm.call
    40.times { scene.update }
    confirm.call
    kept = scene.instance_variable_get(:@store)["_shown_widgets"].values[0]
    drawn = kept.attrs["n"]
    loaded = RenpyVN::PlayScene.new(proj, proj.stmts, 0, -> {}, Renpy.parse_save(tmp, Renpy::AUTO_SLOT))
    again = loaded.instance_variable_get(:@store)["_shown_widgets"].values[0].attrs["n"]
    $stderr.puts "[CHECK] counter #{drawn > 0 && again > drawn ? 'kept' : "lost (#{drawn} -> #{again})"}"
    4.times { confirm.call }
  end
  errs = []
  ["[RENPY-ATL] ring orbit: linear 1.0 angle 90 (647,260 -> 747,360)", "[RENPY-ATL] contains: 2 of 2 children",
   "[RENPY-ATL] contains 1: linear 1.0 xpos 100 (0,0 -> 100,0)", "[RENPY-SHOW] clip -> image:clip",
   "[RENPY-SHOW] zorder -1", "[RENPY-SHOW] behind ring, low",
   "[RENPY-RESTORE] count: the Counter it showed, as saved", "[CHECK] counter kept"].each do |l|
    errs.push "log lacks #{l}" unless log.include?(l)
  end
  ["[RENPY-WITH] atl ATL 30 frames (spin(0.5))", "[RENPY-WITH] done at 30/30", "[RENPY-DIALOGUE] two",
   "[RENPY-WITH] dissolve 6 frames ({\"master\": Dissolve(0.1)}) on the master layer",
   "[RENPY-SCREEN] pick: 1 options through the game's screen", "[RENPY-DIALOGUE] picked",
   "[RENPY-DIALOGUE] got 7"].each { |l| errs.push "log lacks #{l}" unless log.include?(l) }
  errs.push "unread ATL #{proj.unknowns.inspect}" unless proj.unknowns.empty?
  if errs.empty?
    puts "== ATL transitions and menu arguments"
    puts "  ok: a transform with old_widget/new_widget as a transition, menu and display_menu screen arguments"
    puts "  ok: ATL angle/radius, function and contains; a Movie's still; a shown displayable object kept by a save"
  else
    errs.each { |m| warn "  FAIL #{m}" }
    warn log
    exit 1
  end
end

# renpy.show / hide / scene from Python, and a creator-defined statement
# whose block is ATL (block="atl"), handed to its execute as atl=.
PY_SHOW_SRC = <<~'RPY'
  image bg a = Solid("#400")
  image dot = Solid("#0f0")
  image star = Solid("#ff0")
  transform slide:
      xpos 100
      linear 1.0 xpos 300
  python early:
      def parse_fly(l):
          name = l.word()
          l.require(":")
          l.expect_eol()
          return name
      def exec_fly(name, atl=None):
          renpy.show(name, at_list=[atl], tag="flyer")
      renpy.register_statement("fly", parse=parse_fly, execute=exec_fly, block="atl")
  label start:
      $ renpy.scene()
      $ renpy.show("bg a")
      $ renpy.show("dot", at_list=[slide], zorder=5)
      $ renpy.show("star", at_list=[left], tag="s2", behind=["dot"])
      "shown"
      $ renpy.hide("dot")
      fly star:
          ypos 50
          linear 0.5 ypos 200
      "flown"
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", PY_SHOW_SRC)
  proj = Renpy::Project.new(tmp)
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    3.times do
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
      scene.update
    end
  end
  errs = []
  ["[RENPY] scene: cleared layer, no image", "[RENPY-SHOW] bg a -> image:bg a", "[RENPY-SHOW] zorder 5",
   "[RENPY-AT] dot slide 100,0", "[RENPY-SHOW] behind dot", "[RENPY-AT] s2 left 0,720", "[RENPY-HIDE] dot",
   "[RENPY-ATL] flyer (show block): linear 0.5 ypos 200 (0,50 -> 0,200)",
   "[RENPY-DIALOGUE] flown"].each { |l| errs.push "log lacks #{l}" unless log.include?(l) }
  if errs.empty?
    puts "== Python image calls"
    puts "  ok: renpy.show with at_list, tag, zorder and behind; renpy.hide and renpy.scene; a statement's ATL block"
  else
    errs.each { |m| warn "  FAIL #{m}" }
    warn log
    exit 1
  end
end

# Colour matrices: matrixcolor in a transform and a show block, on a
# Transform image, and im.Sepia.
MATRIX_SRC = <<~'RPY'
  image bg a = Solid("#888")
  image bars = Composite((300, 300), (0, 0), Transform(Solid("#f00"), crop=(0, 0, 100, 300)), (100, 0), Transform(Solid("#0f0"), crop=(0, 0, 100, 300)), (200, 0), Transform(Solid("#00f"), crop=(0, 0, 100, 300)))
  image grey bars = Transform("bars", matrixcolor=SaturationMatrix(0.0))
  image old bars = im.Sepia("bars")
  transform inverted:
      matrixcolor InvertMatrix(1.0)
  label start:
      scene bg a
      show bars at topleft
      show grey bars at top as g
      show bars at topright, inverted as inv
      show old bars at left as o
      show bars at right as fade:
          matrixcolor IdentityMatrix()
          linear 1.0 matrixcolor TintMatrix("#f00") * BrightnessMatrix(-0.2)
      "tinted"
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", MATRIX_SRC)
  proj = Renpy::Project.new(tmp)
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    3.times { scene.update }
  end
  errs = []
  ["[RENPY-IMAGE] grey bars: transform matrixcolor of composite", "[RENPY-IMAGE] old bars: transform matrixcolor of composite",
   "[RENPY-ATL] matrixcolor: a picture drawn through its matrix",
   '[RENPY-ATL] fade (show block): linear 1.0 matrixcolor TintMatrix("#f00") * BrightnessMatrix(-0.2)',
   # An ATL transform starts from the built-in position named with it.
   "[RENPY-AT] inv inverted 1280,0", "BrightnessMatrix(-0.2) (1280,720 -> 1280,720)",
   "[RENPY-DIALOGUE] tinted"].each { |l| errs.push "log lacks #{l}" unless log.include?(l) }
  errs.push "something was left out: #{log[/^.*(ignored|not read|not applied).*$/]}" if log.match?(/ignored|not read|not applied/)
  if errs.empty?
    puts "== Colour matrices"
    puts "  ok: matrixcolor in a transform, a show block and a Transform image; im.Sepia"
  else
    errs.each { |m| warn "  FAIL #{m}" }
    warn log
    exit 1
  end
end

# The camera's colours, shader and blending on the pictures of its layer, and
# `show layer`'s blur, which takes them all as one; `scene` ends only the blur.
LAYER_LOOK_SRC = <<~'RPY'
  image bg a = Solid("#888")
  image bar = Transform(Solid("#f00"), crop=(0, 0, 100, 300))
  label start:
      camera:
          matrixcolor InvertMatrix(1.0) additive 1.0
      scene bg a
      show bar at topleft
      "coloured"
      show layer master:
          blur 8
      "blurred"
      scene bg a
      "sharp"
      camera
      "plain"
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", LAYER_LOOK_SRC)
  proj = Renpy::Project.new(tmp)
  errs = []
  quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    bar = scene.instance_variable_get(:@shown)["bar"]
    own = bar.bitmap
    # What is on the screen between two updates: [the bar's own picture is
    # shown, its blending, whether it shows, whether a blurred layer does].
    look = lambda do
      2.times { scene.update }
      rec = (scene.instance_variable_get(:@blurred) || {})["master"]
      [bar.bitmap.equal?(own), bar.blend_type, bar.visible, !rec.nil? && rec[:spr].visible]
    end
    say = lambda do
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
    end
    got = look.call
    errs.push "coloured #{got.inspect}" unless got == [false, 511, true, false]
    say.call
    got = look.call
    errs.push "blurred #{got.inspect}" unless got == [false, 511, false, true]
    scene.send(:unplace_layers)
    errs.push "not put back" unless bar.bitmap.equal?(own) && bar.blend_type == 0 && bar.visible
    say.call
    2.times { scene.update }
    errs.push "still blurred" unless scene.instance_variable_get(:@blurred).empty?
    errs.push "colours gone with the scene" if scene.instance_variable_get(:@lit).empty?
    say.call
    2.times { scene.update }
    errs.push "still coloured" unless scene.send(:layer_look, "master").nil?
  end
  if errs.empty?
    puts "== Layer effects"
    puts "  ok: a camera's matrixcolor and additive on each picture, show layer's blur on all as one"
  else
    errs.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# blur, and matrixcolor arguments from a transform's own and the store.
EFFECTS_SRC = <<~'RPY'
  image bg a = Solid("#888")
  image bars = Composite((300, 300), (0, 0), Transform(Solid("#f00"), crop=(0, 0, 100, 300)), (100, 0), Transform(Solid("#0f0"), crop=(0, 0, 100, 300)), (200, 0), Transform(Solid("#00f"), crop=(0, 0, 100, 300)))
  image soft bars = Transform("bars", blur=30)
  define night = "#4060c0"
  transform tinted(c):
      matrixcolor TintMatrix(c)
  transform dusk:
      matrixcolor TintMatrix(night) * SaturationMatrix(0.5)
  label start:
      scene bg a
      show soft bars at topleft
      show bars at top, tinted("#ff0") as t
      show bars at topright, dusk as d
      show bars at left as b:
          linear 0.5 blur 16
      "effects"
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", EFFECTS_SRC)
  proj = Renpy::Project.new(tmp)
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    3.times { scene.update }
  end
  errs = []
  ["[RENPY-IMAGE] soft bars: transform blur=30.0 of composite", '[RENPY-AT] t tinted("#ff0") 640,0', "[RENPY-AT] d dusk 1280,0",
   "[RENPY-ATL] b (show block): linear 0.5 blur 16", "[RENPY-ATL] blur: a picture drawn blurred",
   "[RENPY-DIALOGUE] effects"].each { |l| errs.push "log lacks #{l}" unless log.include?(l) }
  errs.push "two matrices expected: #{log.scan('matrixcolor: a picture drawn').size}" unless log.scan("matrixcolor: a picture drawn").size == 2
  errs.push "something was left out: #{log[/^.*(ignored|not read|not applied|not a number).*$/]}" if log.match?(/ignored|not read|not applied|not a number/)
  if errs.empty?
    puts "== Blur and matrix arguments"
    puts "  ok: blur on a Transform image and in ATL; matrixcolor from a transform argument and a store name"
  else
    errs.each { |m| warn "  FAIL #{m}" }
    warn log
    exit 1
  end
end

# Shaders: registered parts, the shader and u_ properties in ATL and on a
# Transform image, and a name nobody registered.
SHADER_SRC = <<~'RPY'
  init python:
      renpy.register_shader("demo.swap", variables="""
          uniform float u_amount;
      """, fragment_300="""
          gl_FragColor.rgb = mix(gl_FragColor.rgb, gl_FragColor.gbr, u_amount);
      """)
      renpy.register_shader("demo.mask", variables="""
          uniform sampler2D u_mask;
          uniform float u_time;
          in vec2 v_tex_coord;
      """, fragment_300="""
          fragment_color *= texture(u_mask, v_tex_coord).a * sin(u_time);
      """)
      from renpy.uguu import GL_REPEAT
  image bg a = Solid("#888")
  image bars = Solid("#f00")
  image dots = Solid("#0f08")
  image masked bars = Transform("bars", shader="demo.mask", u_mask="dots", mesh=(4, 4), gl_texture_wrap=(GL_REPEAT, GL_REPEAT))
  image still bars = Transform("bars", shader="demo.swap", u_amount=1.0)
  transform swapped(a):
      mesh True
      shader "demo.swap"
      u_amount a
  label start:
      scene bg a
      show still bars at topleft
      show masked bars at topright
      show bars at center as m:
          shader "demo.mask"
          u_mask "dots"
      show bars at top, swapped(0.5) as t
      show bars at left as f:
          shader "demo.swap"
          u_amount 0.0
          linear 0.5 u_amount 1.0
      show bars at right as lost:
          shader "demo.nowhere"
      "shaders"
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", SHADER_SRC)
  proj = Renpy::Project.new(tmp)
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    3.times { scene.update }
  end
  errs = []
  ["[RENPY-SHADER] registered demo.swap", '[RENPY-IMAGE] still bars: displayable Transform',
   "[RENPY-AT] t swapped(0.5)", "[RENPY-ATL] f (show block): linear 0.5 u_amount 1.0",
   "[RENPY-SHADER] demo.nowhere: no such shader registered; drawn without",
   "[RENPY-DIALOGUE] shaders"].each { |l| errs.push "log lacks #{l}" unless log.include?(l) }
  errs.push "three shaded sprites expected: #{log.scan('shader: a picture drawn').size}" unless log.scan("shader: a picture drawn").size == 3
  errs.push "something was left out: #{log[/^.*(ignored|not read|not applied|not a number|unsupported).*$/]}" if log.match?(/ignored|not read|not applied|not a number|unsupported/)
  if errs.empty?
    puts "== Shaders"
    puts "  ok: register_shader; shader, uniforms and a texture in ATL, from a transform argument and on Transform images"
  else
    errs.each { |m| warn "  FAIL #{m}" }
    warn log
    exit 1
  end
end

# Video: Movie images and renpy.movie_cutscene over a stand-in for the
# decoder (RGSS.video_*), which gives 12 frames a pass.
VIDEO_SRC = <<~RPY
  image clip = Movie(play="clip.webm")
  image once = Movie(play="clip.webm", loop=False, size=(160, 120))
  image cut = Movie(play="clip.webm", mask="clip.webm")
  image side = Movie(play="clip.webm", side_mask=True)
  label start:
      show clip
      show once
      show cut
      show side
      "playing"
      hide clip
      $ renpy.movie_cutscene("clip.webm", loops=1)
      "after"
      return
RPY
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", VIDEO_SRC)
  File.write("#{tmp}/game/clip.webm", "x")
  left = {}
  closed = []
  fake = { video_open: ->(_path) { left[left.size + 1] = 12; [left.size, 320, 240, 24_000] },
           video_frame: ->(h, _bitmap, _mask = nil) { left[h] > 0 && (left[h] -= 1) && true },
           video_rewind: ->(h) { left[h] = 12; true },
           video_audio: ->(_path, _wav) { false },
           video_close: ->(h) { closed.push(h); nil } }
  fake.each { |name, fn| RGSS.define_singleton_method(name, &fn) }
  proj = Renpy::Project.new(tmp)
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    40.times { scene.update }
    RGSS::Input.key = RGSS::Input::C
    scene.update
    RGSS::Input.key = nil
    90.times { scene.update }
  end
  RGSS.define_singleton_method(:video_open) { |_path| nil }
  errs = []
  ["[RENPY-MOVIE] clip.webm: 320x240, 24.0 frames a second", "[RENPY-MOVIE] clip.webm: 160x120, 24.0 frames a second",
   "[RENPY-MOVIE] clip.webm: ended on its last frame", "[RENPY-MOVIE] clip.webm: 960x720, 24.0 frames a second",
   "[RENPY-PAUSE] movie clip.webm until confirm", "[RENPY-MOVIE] clip.webm: cutscene over",
   "[RENPY-DIALOGUE] after"].each { |l| errs.push "log lacks #{l}" unless log.include?(l) }
  ["[RENPY-MOVIE] clip.webm: 320x240, 24.0 frames a second, masked",
   "[RENPY-MOVIE] clip.webm: 160x240, 24.0 frames a second, masked"].each { |l| errs.push "log lacks #{l}" unless log.include?(l) }
  # The looping sprite's handle and the cutscene's are closed; the others still show.
  errs.push "closed #{closed.inspect}" unless closed.sort == [1, 6]
  if errs.empty?
    puts "== video"
    puts "  ok: Movie images loop or end on their last frame, a cutscene plays its loops and ends by itself"
  else
    errs.each { |m| warn "  FAIL #{m}" }
    warn log
    exit 1
  end
end

# Translations: tl/french replaces lines by Ren'Py's identifiers (digests
# from CRuby's own MD5 here), a voiced line by a longer block, strings and
# names by the table; Language() and renpy.change_language() switch.
require 'digest'
TL_SRC = <<~RPY
  define e = Character("Eileen")
  default word = "Yes"
  screen langs():
      textbutton _("Yes") action [Language("french"), Return()]
  label start:
      e "Hello, world."
      call screen langs
      e "Hello, world."
      voice "a.ogg"
      e "Second line."
      "Value [word!t]."
      menu:
          "Pick one"
          "Yes":
              "Chosen."
      $ renpy.change_language(None)
      e "Hello, world."
      return
RPY
Dir.mktmpdir do |tmp|
  FileUtils.mkdir_p("#{tmp}/game/tl/french")
  File.write("#{tmp}/game/script.rpy", TL_SRC)
  id = lambda { |code| "start_" + Digest::MD5.hexdigest(code.map { |c| c + "\r\n" }.join)[0, 8] }
  hello = id.call(['e "Hello, world."'])
  File.write("#{tmp}/game/tl/french/script.rpy", <<~RPY)
    translate french #{hello}:
        e "Jamais dit."
    translate french #{hello}_1:
        e "Bonjour."
    translate french #{id.call(['voice "a.ogg"', 'e "Second line."'])}:
        voice "b.ogg"
        e "Deuxieme."
        e "Et encore."
    translate french strings:
        old "Yes"
        new "Oui"
        old "Pick one"
        new "Choisissez"
        old "Eileen"
        new "Eliane"
    translate french python:
        word = "Yes"
    translate french style say_dialogue:
        size 30
  RPY
  proj = Renpy::Project.new(tmp)
  rows = nil
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    12.times do
      rows ||= scene.instance_variable_get(:@choice_rows).map(&:first) if scene.instance_variable_get(:@choices_win)
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
      scene.update
    end
  end
  said = log.lines.grep(/\[RENPY-DIALOGUE\]/).map { |l| l.chomp.sub("[RENPY-DIALOGUE] ", "") }
  want = ["Eileen: Hello, world.", "Eliane: Bonjour.", "Eliane: Deuxieme.", "Eliane: Et encore.", "Value Oui.",
          "Choisissez", "Chosen.", "Eileen: Hello, world."]
  tl_errors = []
  tl_errors.push "dialogue #{said.inspect}, want #{want.inspect}" unless said == want
  tl_errors.push "choices #{rows.inspect}" unless rows == ["Oui"]
  tl_errors.push "voice of the translation not played" unless log.include?("voice -> b.ogg")
  tl_errors.push "languages #{proj.languages.inspect}" unless proj.languages == ["french"]
  map = proj.dialogue_map("french")
  tl_errors.push "dialogue map #{map.inspect}" unless map == { "Hello, world." => "Bonjour.", "Second line." => "Deuxieme." } && proj.dialogue_map("german") == {}
  tl_errors.push "choice not kept" unless File.read(Renpy.persistent_path(tmp)).include?("language_chosen")
  tl_errors.push "style left on" unless proj.styles["say_dialogue"].nil? && proj.tl_styles["french"].key?("say_dialogue")
  resaid = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    scene.send(:set_language, "french")
    tl_errors.push "style not applied" unless proj.styles["say_dialogue"].props["size"] == "30"
    scene.send(:set_language, nil)
  end
  tl_errors.push "line not said again #{resaid}" unless resaid.scan("the line on screen said again").size == 2
  Renpy.set_language(nil, nil)
  if tl_errors.empty?
    puts "== translations"
    puts "  ok: dialogue blocks by identifier, strings, names, Language() and renpy.change_language()"
  else
    tl_errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# A game's own save and load screens: pages, times, names, pictures, the
# overwrite and load prompts, and a load from the title.
Dir.mktmpdir do |tmp|
  FileUtils.mkdir_p("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~'RPY')
    default save_name = "Chapter 1"
    default n = 1
    init python:
        def extra(d):
            d["n"] = n
        config.save_json_callbacks.append(extra)
    screen slots():
        default page_name = FilePageNameInputValue(pattern="Page {}")
        vbox:
            for i in range(1, 3):
                button:
                    action FileAction(i)
                    has vbox
                    add FileScreenshot(i)
                    text FileTime(i, format="%Y", empty="empty")
                    text FileSaveName(i)
            textbutton "Delete" action FileDelete(1)
            textbutton "Next" action FilePageNext()
            textbutton "Prev" action FilePagePrevious()
            textbutton "Rename" action page_name.Toggle()
            input value page_name
            textbutton "Return" action Return()
    screen save():
        tag menu
        use slots
    screen load():
        tag menu
        use slots
    screen main_menu():
        vbox:
            textbutton "Start" action Start()
            textbutton "Load" action ShowMenu("load")
    label start:
        "one"
        $ n = 5
        "two"
        $ renpy.save("7-1", "By script")
        $ found = [renpy.list_slots(), renpy.can_load("7-1"), renpy.can_load("7-2"), FileJson(1, "n"), FileLoadable(1), renpy.slot_json("7-1")["_save_name"]]
        "three"
        return
  RPY
  errors = []
  want = ->(what, got, expected) { errors.push "#{what}: #{got.inspect}" unless got == expected }
  proj = Renpy::Project.new(tmp)
  scene = nil
  key = lambda do |s, k|
    RGSS::Input.key = k
    s.update
    RGSS::Input.key = nil
  end
  press = lambda do |s, k, row = nil|
    unless row.nil?
      view = s.instance_variable_get(:@prefs).instance_variable_get(:@view)
      act = view.active
      view.instance_variable_set(:@index, act.index(act.find { |i| view.items[i].action.to_s.include?(row) }))
    end
    key.call(s, k)
  end
  c = RGSS::Input::C
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    press.call(scene, RGSS::Input::B)
    press.call(scene, c, "FileAction")
    press.call(scene, c, "FileAction")
  end
  want.call("the save screen", log.include?("[RENPY-SCREEN] menu screen save"), true)
  want.call("saved", log.include?("[RENPY-SAVE] slot=1-1"), true)
  want.call("overwrite asks", log.include?("overwrite your save"), true)
  saved = Renpy::Saves.info(tmp, "1-1")
  want.call("json", saved[2].values_at("_save_name", "n"), ["Chapter 1", 1])
  want.call("picture", File.exist?("#{tmp}/save/#{saved[3]}"), true)
  log = quietly do
    press.call(scene, RGSS::Input::B)
    press.call(scene, c, "FilePageNext")
  end
  want.call("page", Renpy::PyRef.store["persistent._file_page"], "2")
  log = quietly do
    press.call(scene, c, "FilePagePrevious")
    press.call(scene, RGSS::Input::B)
    2.times { press.call(scene, c) }
  end
  want.call("the calls", Renpy::PyRef.store["found"], [%w[1-1 7-1], true, false, 1, true, "By script"])
  loaded = []
  log = quietly do
    title = RenpyVN.game_main_menu(proj, ->(_l) {}, ->(s) { loaded.push(s) })
    key.call(title, RGSS::Input::DOWN)
    key.call(title, c)
    press.call(title, c, "FileAction")
  end
  want.call("a load from the title", loaded, ["1-1"])
  log = quietly { scene.send(:load_over, "1-1") }
  want.call("loaded over the game", log.include?("[RENPY-DIALOGUE] one") && Renpy::PyRef.store["n"] == 1, true)
  if errors.empty?
    puts "== a game's save and load screens"
    puts "  ok: File* actions and functions, pages, pictures, JSON, prompts, renpy.save/list_slots/can_load, loads from game and title"
  else
    errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Images on other layers than master.
Dir.mktmpdir do |tmp|
  FileUtils.mkdir_p("#{tmp}/game/images")
  %w[red green blue].each { |n| File.binwrite("#{tmp}/game/images/#{n}.png", "x") }
  File.write("#{tmp}/game/script.rpy", <<~'RPY')
    init python:
        renpy.add_layer("near", above="master")
        config.tag_layer["blue"] = "near"
    transform half:
        zoom .5
    label start:
        show red
        show red onlayer top
        show green onlayer near zorder 2
        show blue
        $ seen = [renpy.get_showing_tags("near"), renpy.showing("red", layer="top"), renpy.showing("green"), renpy.showing("blue")]
        "one"
        show layer near at half
        scene
        "two"
        hide red onlayer top
        $ renpy.show("red", layer="overlay")
        scene onlayer near
        "three"
        "four"
        return
  RPY
  errors = []
  want = ->(what, got, expected) { errors.push "#{what}: #{got.inspect}, not #{expected.inspect}" unless got == expected }
  proj = Renpy::Project.new(tmp)
  scene = nil
  shown = -> { scene.instance_variable_get(:@shown).transform_values(&:z) }
  on = []
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    3.times do
      on.push(shown.call)
      RGSS::Input.key = RGSS::Input::C
      scene.update
      RGSS::Input.key = nil
    end
  end
  step = RenpyVN::PlayScene::LAYER_STEP
  want.call("one", on[0], { "red" => 10, "red onlayer top" => 5 * step + 11, "green onlayer near" => step + 213, "blue onlayer near" => step + 13 })
  want.call("scene", on[1].keys, ["red onlayer top", "green onlayer near", "blue onlayer near"])
  want.call("scene onlayer", on[2].keys, ["red onlayer overlay"])
  want.call("what is asked", Renpy::PyRef.store["seen"], [%w[green blue], true, false, true])
  want.call("show layer", log.include?("[RENPY-LAYER] near show layer: origin"), true)
  log = quietly do
    scene.send(:roll_back)
    scene.send(:save_state, "1-1")
    scene.send(:load_over, "1-1")
  end
  want.call("back and loaded", shown.call.keys, on[2].keys)
  want.call("no trouble", log.scan(/failed|unknown|skipped/), [])
  if errors.empty?
    puts "== image layers"
    puts "  ok: onlayer, config.tag_layer, renpy.add_layer, scene/show/hide per layer, show layer on one, rollback and saves"
  else
    errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# The rotating slots: autosaves at choices, on leaving and by count, quick
# saves, and what a game stopped without quitting leaves.
Dir.mktmpdir do |tmp|
  FileUtils.mkdir_p("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~'RPY')
    define config.quicksave_slots = 2
    define config.autosave_slots = 3
    define config.autosave_frequency = 4
    default n = 1
    label start:
        "one"
        $ n += 1
        menu:
            "pick"
            "a":
                "two"
        "three"
        "four"
        "five"
        "six"
        return
  RPY
  errors = []
  want = ->(what, got, expected) { errors.push "#{what}: #{got.inspect}, not #{expected.inspect}" unless got == expected }
  proj = Renpy::Project.new(tmp)
  slots = -> { Renpy::Saves.names(tmp) }
  scene = nil
  key = lambda do |k|
    RGSS::Input.key = k
    scene.update
    RGSS::Input.key = nil
  end
  c = RGSS::Input::C
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    key.call(c)
  end
  want.call("at a choice", slots.call, %w[auto-1])
  at_menu = Renpy.parse_save(tmp, "auto-1")
  want.call("the choice's place", proj.stmts[at_menu["pc"].to_i].kind, :menu)
  want.call("the choice's n", at_menu["vars"].to_h["n"], "2")
  log += quietly { 3.times { scene.send(:run_control_action, "QuickSave", []) } }
  want.call("quick saves", slots.call, %w[auto-1 quick-1 quick-2])
  pictures = slots.call.map { |n| Renpy::Saves.info(tmp, n)[3] }
  want.call("a picture each", pictures.uniq.size == 3 && pictures.all? { |f| File.exist?("#{tmp}/save/#{f}") }, true)
  want.call("no picture left over", Dir.children("#{tmp}/save").count { |f| f.end_with?(".bmp") }, 3)
  log += quietly { 5.times { key.call(c) } }
  want.call("by count", slots.call, %w[auto-1 auto-2 quick-1 quick-2])
  log += quietly { scene.send(:run_control_action, "QuickLoad", ["confirm=False"]) }
  want.call("what quick save says", log.scan("[RENPY-SAVE] slot=quick-1").size, 3)
  want.call("quick load", log.include?("[RENPY-LOAD] slot=quick-1"), true)
  scene.instance_variable_set(:@on_quit, -> {})
  quietly { scene.send(:main_menu_action, ["confirm=False"], {}) }
  want.call("on leaving", slots.call, %w[auto-1 auto-2 auto-3 quick-1 quick-2])
  line = File.read("#{tmp}/save/1.rpysave")
  before = File.read("#{tmp}/save/auto-1.rpysave")
  quietly { Renpy::Saves.adopt(tmp) }
  want.call("nothing newer to adopt", File.read("#{tmp}/save/auto-1.rpysave"), before)
  newer = line.sub(/^time=\d+/) { |t| "time=#{t[5..].to_i + 60}" }
  File.write("#{tmp}/save/1.rpysave", newer)
  File.delete("#{tmp}/save/quick-1.rpysave")
  File.write("#{tmp}/save/5.rpysave", line)
  quietly { Renpy::Saves.adopt(tmp) }
  want.call("a line adopted", File.read("#{tmp}/save/auto-1.rpysave"), newer)
  want.call("the one before it", File.read("#{tmp}/save/auto-2.rpysave"), before)
  want.call("an old quick save", File.read("#{tmp}/save/quick-1.rpysave"), line)
  if errors.empty?
    puts "== rotating slots"
    puts "  ok: autosaves at choices, by count, on leaving and from a game stopped; quick saves; pictures follow their slots"
  else
    errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# An autosave at renpy.input, called straight or through functions: loading
# it runs the whole statement again, from the variables it started with.
Dir.mktmpdir do |tmp|
  FileUtils.mkdir_p("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~'RPY')
    default n = 1
    default names = []
    init python:
        def ask(what):
            return renpy.input(what)
        def twice():
            names.append("twice")
            return ask("Second?")
    label start:
        "one"
        $ n += 1
        python:
            n += 10
            who = renpy.input("First?")
        "two"
        $ other = twice()
        "three"
        return
  RPY
  errors = []
  want = ->(what, got, expected) { errors.push "#{what}: #{got.inspect}, not #{expected.inspect}" unless got == expected }
  proj = Renpy::Project.new(tmp)
  scene = nil
  key = lambda do |k, t = ""|
    RGSS::Input.key = k
    RGSS::Input.text = t
    scene.update
    RGSS::Input.key = nil
    RGSS::Input.text = ""
  end
  store = -> { scene.instance_variable_get(:@store) }
  quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    key.call(RGSS::Input::C)
  end
  want.call("asking", [store.call["n"], scene.instance_variable_get(:@text_input).nil?], [12, false])
  want.call("an autosave", Renpy::Saves.names(tmp), %w[auto-1])
  first = Renpy.parse_save(tmp, "auto-1")
  want.call("before the block", first["vars"].to_h["n"], "2")
  quietly do
    key.call(nil, "Ann\n")
    key.call(RGSS::Input::C)
  end
  want.call("the answer", store.call["who"], "Ann")
  want.call("asking in a function", store.call["names"], ["twice"])
  want.call("a second autosave", Renpy::Saves.names(tmp), %w[auto-1 auto-2])
  quietly { scene.send(:load_over, "auto-1") }
  want.call("loaded", [store.call["names"], scene.instance_variable_get(:@text_input)[0]], [["twice"], "Second?"])
  quietly { scene.send(:load_over, "auto-2") }
  want.call("the first loaded", [store.call["n"], scene.instance_variable_get(:@text_input)[0]], [12, "First?"])
  want.call("a load does not autosave", Renpy::Saves.names(tmp), %w[auto-1 auto-2])
  before = Renpy::Saves.names(tmp).size
  quietly do
    proj2 = Renpy::Project.new(tmp)
    scene = RenpyVN::PlayScene.new(proj2, proj2.stmts, proj2.labels["start"], -> {})
    store.call["config.autosave_on_input"] = false
    key.call(RGSS::Input::C)
  end
  want.call("switched off", Renpy::Saves.names(tmp).size, before)
  if errors.empty?
    puts "== autosave at an input"
    puts "  ok: at renpy.input, straight or in a function; a load asks again from the statement's start"
  else
    errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# areapicker, and shutil inside the game's directory.
Dir.mktmpdir do |tmp|
  FileUtils.mkdir_p("#{tmp}/game/sub")
  File.binwrite("#{tmp}/game/a.txt", "hello\x00")
  File.write("#{tmp}/game/script.rpy", <<~'RPY')
    default log = []
    init python:
        import shutil
        def say(kind):
            def f(v):
                log.append((kind, v))
            return f
        def tries(a, b):
            try:
                shutil.copy(a, b)
                return "ok"
            except FileNotFoundError:
                return "missing"
            except IOError:
                return "same"
    screen pick():
        fixed:
            pos (100, 100) xysize (200, 100)
            areapicker:
                rows 4
                cols 2
                position say("at")
                changed say("changed")
                finished say("finished")
                add Solid("#f00")
        textbutton "end" ypos 300 action Return(1)
    label start:
        $ d = config.gamedir
        $ shutil.copy(d + "/a.txt", d + "/b.txt")
        $ shutil.copy(d + "/a.txt", d + "/sub")
        $ shutil.move(d + "/b.txt", d + "/c.txt")
        $ res = [tries(d + "/none", d + "/x"), tries(d + "/a.txt", d + "/a.txt")]
        $ shutil.copy(d + "/a.txt", d + "/../../out.txt")
        call screen pick
        return
  RPY
  errors = []
  want = ->(what, got, expected) { errors.push "#{what}: #{got.inspect}, not #{expected.inspect}" unless got == expected }
  proj = Renpy::Project.new(tmp)
  scene = nil
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  want.call("copied and moved", Dir.glob("**/*.txt", base: "#{tmp}/game").sort, %w[a.txt c.txt sub/a.txt])
  want.call("the bytes", File.binread("#{tmp}/game/c.txt"), "hello\x00")
  want.call("what fails", scene.instance_variable_get(:@store)["res"], %w[missing same])
  want.call("outside", [File.exist?("#{tmp}/../out.txt"), log.include?("outside the game's directory")], [false, true])
  view = scene.instance_variable_get(:@called)
  view ||= scene.instance_variables.map { |v| scene.instance_variable_get(v) }.find { |v| v.is_a?(RenpyVN::ScreenView) }
  frame = lambda do |x, y, down|
    RGSS::Input.mouse_x = x
    RGSS::Input.mouse_y = y
    RGSS::Input.mouse_down = down
    RenpyVN::Pointer.poll
    scene.update
  end
  box = -> { view.items.select { |it| it.kind == :cdd }.map { |it| [it.x, it.y, it.w, it.h] } }
  boxes = []
  quietly do
    frame.call(400, 400, false)
    frame.call(110, 110, false)
    boxes.push(box.call)
    frame.call(110, 110, true)
    frame.call(210, 160, true)
    boxes.push(box.call)
    frame.call(210, 160, false)
    frame.call(400, 400, false)
    boxes.push(box.call)
  end
  got = scene.instance_variable_get(:@store)["log"]
  want.call("the area shown", boxes, [[[100, 100, 50, 50]], [[100, 100, 150, 100]], []])
  want.call("finished", got.select { |k, _| k == "finished" }.map { |_, v| v.to_a }, [[0, 0, 150, 100]])
  want.call("changed", got.select { |k, _| k == "changed" }.map { |_, v| v.to_a }, [[0, 0, 50, 50], [0, 0, 150, 100]])
  want.call("position", got.find { |k, _| k == "at" }&.last&.to_a, [10, 10])
  if errors.empty?
    puts "== area picker and shutil"
    puts "  ok: hover, drag and release on a grid; copy and move inside the game only"
  else
    errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# The title's extras: a gallery, a music room and replays that unlock by what
# was seen, and tooltips.
Dir.mktmpdir do |tmp|
  FileUtils.mkdir_p("#{tmp}/game/images")
  %w[red green blue thumb lock].each { |n| File.binwrite("#{tmp}/game/images/#{n}.png", "x") }
  %w[m1 m2].each { |n| File.binwrite("#{tmp}/game/#{n}.ogg", "x") }
  File.write("#{tmp}/game/script.rpy", <<~'RPY')
    default who = "game"
    default tt = Tooltip("none")
    init python:
        g = Gallery()
        g.locked_button = "lock"
        g.hover_border = Solid("#0f0")
        g.navigation = True
        g.button("one")
        g.unlock_image("red", show_extra=3)
        g.image("green")
        g.unlock("green")
        g.button("two")
        g.unlock_image("blue")
        mr = MusicRoom()
        mr.add("m1.ogg", always_unlocked=True)
        mr.add("m2.ogg")
    screen main_menu():
        vbox:
            textbutton "Start" action Start()
            textbutton "Gallery" action ShowMenu("gallery")
            textbutton "Music" action ShowMenu("music")
            textbutton "Replays" action ShowMenu("replays")
            textbutton "About" action Show("about", None, 3)
    screen about(n):
        text "about [n]"
        textbutton "Close" action Hide("about")
    screen first():
        tag t
        on "show" action SetVariable("ev", ev + ["show"])
        on "replaced" action SetVariable("ev", ev + ["replaced"])
        on "hide" action SetVariable("ev", ev + ["hide"])
    screen second():
        tag t
        on "show" action SetVariable("ev", ev + ["show 2"])
        on "replace" action SetVariable("ev", ev + ["replace 2"])
        on "hide" action SetVariable("ev", ev + ["hide 2"])
    default ev = []
    label events:
        show screen first
        show screen second
        hide screen second
        "events"
        return
    screen gallery():
        add g.make_button("one", "thumb")
        add g.make_button("two", "thumb")
        text g.get_fraction(None)
        textbutton "Back" action Return()
    screen music():
        textbutton "One" action mr.Play("m1.ogg") tooltip "first"
        textbutton "Two" action mr.Play("m2.ogg") tooltip "second"
        textbutton "Next" action mr.Next() hovered tt.Action("next!")
        textbutton "Loop" action mr.ToggleLoop()
        textbutton "Back" action Return()
        text "[tt.value]"
        text "about [GetTooltip()]"
    screen replays():
        textbutton "A" action Replay("a", scope={"who": "replay"})
        textbutton "B" action Replay("b")
    label start:
        scene red
        play music "m2.ogg"
        call a
        return
    label a:
        "I am [who]"
        $ renpy.end_replay()
        "after"
        return
    label b:
        "b"
        return
  RPY
  errors = []
  want = ->(what, got, expected) { errors.push "#{what}: #{got.inspect}" unless got == expected }
  proj = Renpy::Project.new(tmp)
  vn = RenpyVN.allocate
  { project: proj, stmts: proj.stmts, pc: proj.labels["start"] }.each { |k, v| vn.instance_variable_set("@#{k}", v) }
  view = lambda do
    menu = vn.instance_variable_get(:@scene).instance_variable_get(:@prefs)
    show = menu.nil? ? nil : menu.instance_variable_get(:@gallery)
    (show || menu || vn.instance_variable_get(:@scene)).instance_variable_get(:@view)
  end
  texts = -> { view.call.items.map(&:text) }
  key = lambda do |k|
    RGSS::Input.key = k
    vn.instance_variable_get(:@scene).update
    RGSS::Input.key = nil
    Renpy::PyLib.title_tick
  end
  # Puts the cursor on the button whose text or action has `row`.
  lit = lambda do |row|
    v = view.call
    v.instance_variable_set(:@index, v.active.index(v.active.find { |i| "#{v.items[i].text} #{v.items[i].action}".include?(row) }))
    2.times { key.call(nil) }
  end
  pick = lambda do |row|
    lit.call(row)
    key.call(RGSS::Input::C)
  end
  locked = nil
  quietly do
    vn.send(:build_menu_scene)
    pick.call("Gallery")
    locked = [texts.call.include?("0/3"), view.call.active.size]
    pick.call("Back")
    pick.call("Start")
    2.times { key.call(RGSS::Input::C) }
  end
  want.call("nothing seen yet", locked, [true, 1])
  shown = []
  log = quietly do
    pick.call("Gallery")
    shown.push(texts.call.include?("1/3"))
    border = view.call.items.find { |i| i.kind == :foreground }
    border.w = border.h = 10
    painted = []
    canvas = RGSS::Bitmap.new(1, 1)
    canvas.define_singleton_method(:fill_rect) { |*a| painted.push(:fill) if a.last.is_a?(RGSS::Color) }
    [false, true].each { |on| painted.push(on) && view.call.send(:draw_item, canvas, border, 0, 0, on) }
    want.call("the hover border", painted, [false, true, :fill])
    pick.call("_btn_action")
    shown.push(texts.call.include?("red"))
    pick.call("next")
    shown.push(texts.call.include?("Image 2 of 2 locked."))
    pick.call("return")
    shown.push(texts.call.include?("Back"))
    pick.call("Back")
  end
  want.call("the gallery", shown, [true] * 4)
  want.call("its images", log.scan(/^\[RENPY-GALLERY\].*/), ["[RENPY-GALLERY] image 1 of 2", "[RENPY-GALLERY] image 2 of 2 (locked)"])
  gal = vn.instance_variable_get(:@scene).instance_variable_get(:@store)["g"].attrs
  gal["transition"] = Renpy::Expr.value("dissolve", Renpy::PyRef.store)
  gal["intra_transition"] = nil
  gal["exit_transition"] = Renpy::Expr.value("Fade(.1, 0, .1)", Renpy::PyRef.store)
  log = quietly do
    pick.call("Gallery")
    pick.call("_btn_action")
    40.times { key.call(nil) }
    pick.call("next")
    pick.call("return")
    20.times { key.call(nil) }
    pick.call("Back")
  end
  want.call("its transitions", log.scan(/^\[RENPY-(?:WITH|GALLERY)\].*/),
            ["[RENPY-GALLERY] image 1 of 2", "[RENPY-WITH] dissolve 30 frames (transition)", "[RENPY-WITH] done at 30/30",
             "[RENPY-GALLERY] image 2 of 2 (locked)", "[RENPY-WITH] fade 6+0+6 frames (transition)", "[RENPY-WITH] done at 12/12"])
  tips = []
  log = quietly do
    pick.call("Music")
    lit.call("Two")
    tips.push(texts.call.last(2))
    key.call(RGSS::Input::C)
    lit.call("Next")
    tips.push(texts.call.last(2))
    key.call(RGSS::Input::C)
    pick.call("Loop")
    pick.call("Back")
  end
  want.call("tooltips", tips, [["none", "about second"], ["next!", "about None"]])
  want.call("the music room", log.scan(/^\[RENPY-AUDIO\] (?:play|queue).*/),
            ["[RENPY-AUDIO] play music -> m2.ogg, m1.ogg (playlist of 2, looped)", "[RENPY-AUDIO] play music -> m1.ogg, m2.ogg (playlist of 2, looped)",
             "[RENPY-AUDIO] queue music -> m2.ogg (after the current track)"])
  before = File.read("#{tmp}/save/1.rpysave")
  replays = []
  log = quietly do
    pick.call("Replays")
    replays.push(view.call.active.size)
    pick.call("Replay(\"a\"")
    key.call(RGSS::Input::C)
    replays.push(texts.call)
  end
  want.call("a replay", [log.include?("[RENPY-DIALOGUE] I am replay"), log.include?("[RENPY-DIALOGUE] after"), replays], [true, false, [1, %w[A B]]])
  want.call("a replay saves nothing", File.read("#{tmp}/save/1.rpysave"), before)
  over = []
  quietly do
    vn.send(:build_menu_scene)
    pick.call("About")
    over_view = vn.instance_variable_get(:@scene).instance_variable_get(:@over).instance_variable_get(:@views)
    over.push(over_view["about"].items.map(&:text))
    key.call(RGSS::Input::C)
    over.push(over_view.size)
    RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["events"], -> {})
  end
  want.call("Show at the title", over, [["about 3", "Close"], 0])
  want.call("screen events", Renpy::PyRef.store["ev"], ["show", "replaced", "replace 2", "hide 2"])
  tl = Renpy::Script.parse("label start:\n    e \"Hi\" nointeract\ntranslate de x_1:\n    e \"Na?\" nointeract\n", "t.rpy")
  want.call("nointeract", [tl.stmts[1].text, tl.translations["de"]["x_1"].map { |st| [st.kind, st.text] }, tl.unknowns], ["Hi{nw}", [[:say, "Na?"]], []])
  if errors.empty?
    puts "== the extras menu"
    puts "  ok: Gallery, MusicRoom, Replay, Tooltip and GetTooltip, hovered, what was seen, sounds at the title"
  else
    errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# What a screen does with the pointer: drags, mouse areas, `nearrect` over a
# `dismiss`, viewports that scroll across, focus masks; and `showif`.
Dir.mktmpdir do |tmp|
  FileUtils.mkdir_p("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~'RPY')
    transform cut(box):
        crop box
        linear .1 crop (box[0], 0, 8, 8)
    init python:
        class Tipped(Action):
            def __call__(self):
                pass
            def get_tooltip(self):
                return "from the action"
        log = []
        def say(x):
            renpy.log(x)
        def dragged(drags, drop):
            say("dragged %s on %s at %d,%d" % (drags[0].drag_name, drop.drag_name if drop else None, drags[0].x, drags[0].y))
            if drop and drop.drag_name == "bin":
                return drags[0].drag_name
            drags[0].snap(0, 0, .1)
        def dropped(drop, drags):
            say("dropped %s" % drop.drag_name)
        def clicked(d):
            say("clicked " + d.drag_name)
    default on = False
    default zone = "out"
    transform fader:
        on appear:
            alpha .5
        on show:
            alpha 0.0
            linear .1 alpha 1.0
        on hide:
            linear .2 alpha 0.0
    screen board():
        draggroup:
            drag:
                drag_name "card"
                xpos 10 ypos 10
                dragged dragged clicked clicked
                idle_child Solid("#f00", xysize=(40, 40))
                hover_child Solid("#0f0", xysize=(40, 40))
            drag:
                drag_name "bin"
                draggable False
                dropped dropped
                pos (200, 100)
                text "bin" xysize (80, 80)
    screen misc():
        showif on:
            text "shown" at fader
        else:
            text "off"
        textbutton "toggle" ypos 100 action ToggleVariable("on")
        mousearea:
            area (300, 0, 100, 100)
            hovered SetVariable("zone", "in")
            unhovered SetVariable("zone", "out")
        text "[zone]" ypos 140
        textbutton "drop" pos (50, 200) action CaptureFocus("dd")
        textbutton "end" ypos 240 action Return(1)
        textbutton "tip" pos (400, 200) action Tipped() alternate SetVariable("zone", "other")
        text "tip: [GetTooltip()]"
        viewport:
            id "vp"
            area (0, 300, 100, 50)
            draggable True
            scrollbars "both"
            fixed:
                xysize (400, 300)
                text "map"
        textbutton "right" pos (200, 300) action Scroll("vp", "horizontal increase", 100)
        textbutton "down" pos (300, 300) action Scroll("vp", "vertical increase", "page")
        if GetFocusRect("dd"):
            dismiss action ClearFocus("dd")
            nearrect:
                focus "dd"
                frame:
                    modal True
                    textbutton "item" action [SetVariable("zone", "picked"), ClearFocus("dd")]
    label start:
        call screen board
        "got [_return]"
        call screen misc
        "end"
  RPY
  errors = []
  want = ->(what, got, expected) { errors.push "#{what}: #{got.inspect}, not #{expected.inspect}" unless got == expected }
  proj = Renpy::Project.new(tmp)
  scene = nil
  view = -> { scene.instance_variable_get(:@screen_call) }
  frame = lambda do |x, y, down, key = nil|
    RGSS::Input.mouse_x = x
    RGSS::Input.mouse_y = y
    RGSS::Input.mouse_down = down
    RGSS::Input.key = key
    RenpyVN::Pointer.poll
    scene.update
    RGSS::Input.mouse_down = false
    RGSS::Input.key = nil
  end
  drag = lambda do |a, b, c, d|
    frame.call(a, b, false)
    3.times { |i| frame.call(a + (c - a) * i / 2, b + (d - b) * i / 2, true) }
    3.times { frame.call(c, d, false) }
  end
  at = ->(text) { view.call.items.find { |i| i.text == text } }
  click = lambda do |text|
    it = at.call(text)
    [false, true, false].each { |down| frame.call(it.x + 1, it.y + 1, down) }
  end
  log = quietly do
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
    drag.call(20, 20, 20, 20)
    drag.call(20, 20, 120, 300)
  end
  card = view.call.items.find { |i| i.kind == :drag && i.extra[:drag][:obj].attrs["drag_name"] == "card" }
  want.call("a drag under way home", [card.x, card.y].min.between?(0, 190), true)
  log += quietly do
    10.times { frame.call(600, 400, false) }
    drag.call(5, 5, 215, 115)
  end
  want.call("what drags call", log.scan(/^\[RENPY-LOG\] (.*)/).flatten, ["clicked card", "dragged card on None at 110,290", "dragged card on bin at 210,110"])
  want.call("a dragged result", log.include?("[RENPY-DIALOGUE] got card"), true)
  seen = []
  quietly do
    20.times { frame.call(600, 400, false, RGSS::Input::C) if view.call.nil? }
    seen.push(at.call("off").nil?)
    click.call("toggle")
    seen.push(at.call("shown").nil?, at.call("off").nil?)
    click.call("toggle")
    seen.push(at.call("shown").nil?)
    20.times { frame.call(600, 400, false) }
    seen.push(at.call("shown").nil?)
  end
  want.call("showif", seen, [false, false, true, false, true])
  got = []
  quietly do
    [350, 600].each do |x|
      2.times { frame.call(x, 50, false) }
      got.push(Renpy::PyRef.store["zone"])
    end
    click.call("drop")
    item = at.call("item")
    got.push([item.x, item.y], view.call.active.map { |i| view.call.items[i].text })
    click.call("item")
    got.push(Renpy::PyRef.store["zone"], at.call("item").nil?)
    click.call("drop")
    [false, true, false].each { |down| frame.call(600, 500, down) }
    got.push(at.call("item").nil?)
  end
  under = at.call("drop")
  want.call("mousearea, nearrect and dismiss", got, ["in", "out", [under.x, under.y + under.h], ["item"], "picked", true, true])
  heard = []
  quietly do
    tip = at.call("tip")
    2.times { frame.call(tip.x + 1, tip.y + 1, false) }
    heard.push(Renpy::PyLib.tooltip)
    frame.call(tip.x + 1, tip.y + 1, false, RGSS::Input::B)
    heard.push(Renpy::PyRef.store["zone"])
    off = at.call("toggle")
    2.times { frame.call(off.x + 1, off.y + 1, false) }
    heard.push(Renpy::PyLib.tooltip)
  end
  want.call("an action's tooltip and an alternate", heard, ["from the action", "other", nil])
  cut = Renpy::ATL.new(Renpy::ATL.bind(proj.transforms["cut"], [[1, 2, 3, 4]], {}, "cut"), "cut", 1280, 720, 20, 20).advance(0.0)
  crops = [cut.sprite.last]
  crops.push(cut.advance(0.2).sprite.last)
  want.call("a crop by argument", crops, [[1, 2, 3, 4], [1, 0, 8, 8]])
  spots = []
  map = ->(*) { [at.call("map").x, at.call("map").y] }
  quietly do
    click.call("right")
    click.call("down")
    spots.push(map.call)
    drag.call(50, 320, 20, 310)
    spots.push(map.call)
  end
  want.call("a viewport scrolled across", spots, [[-100, 250], [-130, 240]])
  if errors.empty?
    puts "== the pointer in screens"
    puts "  ok: drag and draggroup, mousearea, dismiss, nearrect with captured focus, showif, Scroll and horizontal viewports"
  else
    errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# An image's own ATL: its steps under the show's transforms, over a
# replacement, as a scene and after a rollback.
Dir.mktmpdir do |tmp|
  FileUtils.mkdir_p("#{tmp}/game")
  %w[a b].each { |n| File.write("#{tmp}/game/#{n}.png", "") }
  File.write("#{tmp}/game/script.rpy", <<~'RPY')
    image spin:
        "a.png"
        alpha .5
        linear .1 xoffset 40
    image spin still = "b.png"
    image frames:
        "a.png"
        pause .1
        "b.png"
        pause .1
        repeat
    transform dim:
        alpha .5
    label start:
        scene spin
        show spin as l at left
        show spin as d at dim
        show frames
        "one"
        $ renpy.session["seen"] = renpy.session.get("seen", 0) + 1
        show spin still as d
        "two"
        return
  RPY
  errors = []
  want = ->(what, got, expected) { errors.push "#{what}: #{got.inspect}" unless got == expected }
  scene = nil
  log = quietly do
    proj = Renpy::Project.new(tmp)
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
  end
  shown = scene.instance_variable_get(:@shown)
  want.call("shown", shown.keys, %w[spin l d frames])
  half = shown["spin"].opacity
  want.call("a step's alpha", [127, 128].include?(half), true)
  x = %w[spin l].map { |t| shown[t].x }
  log += quietly { 12.times { scene.update } }
  want.call("moved", %w[spin l].map { |t| shown[t].x }, x.map { |v| v + 40 })
  want.call("frames", log.include?("[RENPY-ANIM] transform frame 2: b.png"), true)
  quietly do
    RGSS::Input.key = RGSS::Input::C
    scene.update
    RGSS::Input.key = nil
  end
  shown = scene.instance_variable_get(:@shown)
  want.call("a plain image after it", (shown["d"].opacity - half).abs <= 1, true)
  if errors.empty?
    puts "== an image's own ATL"
    puts "  ok: its steps under left and a transform, as a scene; frames; not carried to the next image"
  else
    errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# The game's own .py modules and packages, reading its files, a creator-
# defined statement's file name, and string escapes.
Dir.mktmpdir do |tmp|
  FileUtils.mkdir_p("#{tmp}/game/pkg")
  FileUtils.mkdir_p("#{tmp}/game/python-packages")
  File.write("#{tmp}/game/helper.py", <<~'PY')
    """A module's
    docstring."""
    import math
    WORDS = ['a',
        'b',  # the second
    ]
    count = 0
    _own = 1
    def bump(n=1):
        global count
        count += n
        return count
    class Thing(object):
        def __init__(self, v):
            self.v = v
        def twice(self):
            return bump(self.v * 2)
  PY
  File.write("#{tmp}/game/pkg/__init__.py", "")
  File.write("#{tmp}/game/pkg/sub.py", "from helper import bump\nx = 5\n")
  File.write("#{tmp}/game/python-packages/ext.py", "def hi(): return 'hi'\n")
  File.write("#{tmp}/game/notes.txt", "one\ntw\u00f6\nthree")
  File.write("#{tmp}/game/script.rpy", <<~'RPY')
    python early:
        def parse_where(l):
            return (l.filename, l.number)
        renpy.register_statement("where", parse=parse_where, execute=lambda p: seen.append(p))
    default seen = []
    init python:
        import helper
        import pkg.sub
        import ext as e2
        from pkg import sub as s3
        from helper import *
        with renpy.open_file("notes.txt", "utf-8") as f:
            rows = [r.rstrip() for r in f]
        with open(config.gamedir + "/notes.txt") as f:
            head = [f.read(2), f.readline(), f.readlines()]
        tries = 0
        def stuck():
            while True:
                store.tries += 1
                nowhere()
        stuck()
    label start:
        where
        $ got = [helper.bump(), helper.count, Thing(2).twice(), helper.count, pkg.sub.x, s3.x, e2.hi(), WORDS, "\x41\u3042\101"]
        "one"
        $ menu = nvl_menu
        menu:
            "pick"
            "yes":
                pass
        return
  RPY
  errors = []
  want = ->(what, got, expected) { errors.push "#{what}: #{got.inspect}" unless got == expected }
  scene = nil
  log = quietly do
    proj = Renpy::Project.new(tmp)
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
  end
  st = scene.instance_variable_get(:@store)
  want.call("modules", st["got"], [1, 1, 5, 5, 5, 5, "hi", %w[a b], "A\u3042A"])
  want.call("a private name of import *", st.key?("_own"), false)
  want.call("renpy.open_file", st["rows"], ["one", "tw\u00f6", "three"])
  want.call("open", st["head"], ["on", "e\n", ["tw\u00f6\n", "three"]])
  want.call("a statement's file", st["seen"], [["game/script.rpy", 23]])
  errors.push "stuck loop #{st['tries']}" unless st["tries"] < 1000 && log.include?("while True: stopped, as every pass fails")
  log = quietly do
    RGSS::Input.key = RGSS::Input::C
    scene.update
    RGSS::Input.key = nil
  end
  errors.push "menu = nvl_menu #{log.inspect}" unless log.include?("RENPY-NVL")
  if errors.empty?
    puts "== the game's modules and files"
    puts "  ok: import, from, packages, python-packages; renpy.open_file, open; lexer.filename; menu = nvl_menu"
  else
    errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# The order definitions run in, classes and operators, `store.` names and
# label arguments, then the sound channels: specs, queues, fades, a
# registered channel, audio names and a file inside an archive.
Dir.mktmpdir do |tmp|
  FileUtils.mkdir_p("#{tmp}/game/audio")
  pcm = "\0" * 8000
  wav = ["RIFF", 36 + pcm.bytesize, "WAVEfmt ", 16, 1, 1, 8000, 16_000, 2, 16, "data", pcm.bytesize].pack("a4Va8VvvVVvva4V") + pcm
  File.binwrite("#{tmp}/game/audio/Moon.wav", wav)
  File.binwrite("#{tmp}/game/sfx.wav", wav)
  File.binwrite("#{tmp}/game/snd.rpa", RpaWriter.archive({ "game/packed.wav" => wav }))
  File.write("#{tmp}/game/script.rpy", <<~'RPY')
    define order = first + ["define"]
    init -5 python:
        first = ["early"]
    init 5:
        $ order.append("init 5")
        if True:
            $ order.append("block")
    init offset = -2
    define base = ["offset"]
    init offset = 0
    define order += base
    define table = {}
    define table["k"] = 7
    define audio.hit = "sfx.wav"
    default n = 1
    default r = []
    init python:
        renpy.music.register_channel("amb", "sfx", loop=True)
        class A(object):
            x = "a"
            def who(self): return "A"
        class B(A):
            def who(self): return "B" + super().who()
        class C(A):
            x = "c"
            def who(self): return "C" + super().who()
        class D(B, C):
            pass
        def bump(k):
            store.n += k
            store.r.append(getattr(store, "n"))
            return [6 & 3, 6 | 1, 6 ^ 3, ~5, 1 << 4, 256 >> 2, sorted({1, 2} | {3}), sorted({1, 2} & {2, 3}), {"a": 1} | {"b": 2}]
    label start:
        $ got = [D().who(), D().x, [c.__name__ for c in D.__mro__], bump(4)]
        call lab(*[1, 2, 3], k=4, z=5)
        call lab(7, **{"q": 8})
        $ renpy.call("lab", 1, k=9)
        "values"
        play music moon
        play sound [ hit, "packed.wav" ]
        play amb "<from 0.25 to 0.5 volume 0.5>audio/Moon.wav"
        "playing"
        play sound "sfx.wav" fadein 1.0
        stop amb fadeout 1.0
        "fading"
        return
    label lab(a, *rest, k=0, **kw):
        $ r.append((a, list(rest), k, dict(kw)))
        return
  RPY
  errors = []
  want = ->(what, got, expected) { errors.push "#{what}: #{got.inspect}" unless got == expected }
  scene = nil
  quietly do
    proj = Renpy::Project.new(tmp)
    scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {})
  end
  st = scene.instance_variable_get(:@store)
  want.call("init order", st["order"], ["early", "define", "offset", "init 5", "block"])
  want.call("define of an item", st["table"], { "k" => 7 })
  want.call("classes and operators", st["got"],
            ["BCA", "c", %w[D B C A], [2, 7, 5, -6, 16, 64, [1, 2, 3], [2], { "a" => 1, "b" => 2 }]])
  want.call("store. and label arguments", Renpy::Expr.repr(st["r"]),
            "[5, [1, [2, 3], 4, {'z': 5}], [7, [], 0, {'q': 8}], [1, [], 9, {}]]")
  frames = lambda do |n, key = nil|
    RGSS::Audio.calls.clear
    quietly do
      RGSS::Input.key = key
      n.times do
        scene.update
        RGSS::Input.key = nil
      end
    end
    RGSS::Audio.calls.dup
  end
  calls = frames.call(1, RGSS::Input::C)
  slot = ->(name) { scene.instance_variable_get(:@channels)[name].instance_variable_get(:@slot) }
  want.call("an audio name plays its file", calls.find { |c| c[0] == :bgm_play }&.at(1), "game/audio/Moon.wav")
  want.call("sound", calls.find { |c| c[0..1] == [:chan_play, slot.call("sound")] }, [:chan_play, slot.call("sound"), "game/sfx.wav", 100, false, 0, 0])
  want.call("a part of a file on a registered channel", calls.find { |c| c[0..1] == [:chan_play, slot.call("amb")] },
            [:chan_play, slot.call("amb"), "game/audio/Moon.wav", 50, true, 250, 500])
  RGSS::Audio.chan_end(slot.call("sound"))
  want.call("the queued file follows", frames.call(1).find { |c| c[0] == :chan_play }, [:chan_play, slot.call("sound"), "game/packed.wav", 100, false, 0, 0])
  archived = Renpy::ArchivedSounds.new(scene.instance_variable_get(:@project))
  want.call("a sound in an archive", archived.read("game/packed.wav") == wav, true)
  calls = frames.call(30, RGSS::Input::C)
  fade = calls.select { |c| c[0..1] == [:chan_volume, slot.call("sound")] }.map(&:last)
  errors.push "fadein #{fade.inspect}" unless fade == fade.sort && (45..55).cover?(fade.last)
  errors.push "fadeout too early" if calls.include?([:chan_stop, slot.call("amb")])
  errors.push "fadeout does not stop" unless frames.call(40).include?([:chan_stop, slot.call("amb")])
  sound = scene.instance_variable_get(:@channels)["sound"]
  quietly { sound.play(["sfx.wav", "game/audio/Moon.wav"], true, 1.0, 0.0, 0.0) }
  RGSS::Audio.chan_end(slot.call("sound"))
  frames.call(1)
  RGSS::Audio.chan_end(slot.call("sound"))
  want.call("files that do not play stop looping", frames.call(3).count { |c| c[0] == :chan_play }, 0)
  if errors.empty?
    puts "== init order, Python and sound channels"
    puts "  ok: priorities, multiple bases, operators, store., label arguments; queues, parts, fades, names, archives"
  else
    errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

# Ren'Py's own actions as values and on buttons, screens over the running
# game (their clicks, keys, bars, modal and transient ones), and the game's
# menu screens.
Dir.mktmpdir do |tmp|
  FileUtils.mkdir_p("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", <<~'RPY')
    default n = 0
    default d = {"k": 2}
    default calls = []
    init python:
        def note(*args): calls.append(list(args))
        def leave(): renpy.jump("left")
        def pair(): return [SetVariable("n", 9), Function(note, "pair")]
    screen acts():
        vbox:
            textbutton "fn" action Function(note, 1, 2)
            textbutton "many" action [Notify("n is [n]"), CycleVariable("n", [0, 4]), IncrementDict(d, "k", 3)]
            textbutton "pair" action pair()
            textbutton "ask" action Confirm("Sure?", Function(note, "yes"), Function(note, "no"))
            textbutton "off" action Confirm("Sure?", None)
            textbutton "done" action Function(renpy.end_interaction, "bye")
    screen hud(who):
        zorder 3
        textbutton "sub" action Call("sub", 7) align (1.0, 0.0)
        textbutton "go" action Function(leave) align (1.0, 0.3)
        textbutton "tip" action ShowTransient("tip") align (1.0, 0.6)
        textbutton "about" action ShowMenu("about") align (1.0, 0.9)
        key "K_x" action SetVariable("n", 77)
    screen tip():
        text "tip"
    screen box():
        modal True
        bar value DictValue(d, "k", 10) area (0, 100, 200, 20)
        textbutton "shut" action Hide("box") align (0.5, 0.0)
    screen pick(base):
        textbutton "one" action Return(base + 1)
    screen about():
        textbutton "help" action ShowMenu("help")
    screen help():
        textbutton "back" action Return()
    label start:
        call screen acts
        "back [_return] [n]"
        $ got = renpy.call_screen("pick", 4)
        "got [got]"
        show screen hud("eve")
        "line"
        "after"
        show screen box
        "boxed"
        "free"
        return
    label sub(k):
        "sub [k]"
        return
    label left:
        $ seen = [renpy.get_screen("hud") is not None, renpy.has_label("sub"), renpy.has_screen("zz"), store.n]
        "left"
        return
  RPY
  errors = []
  proj = Renpy::Project.new(tmp)
  scene = nil
  frame = lambda do |key = nil, mouse = nil, down = false|
    RGSS::Input.mouse_x, RGSS::Input.mouse_y = mouse unless mouse.nil?
    RGSS::Input.mouse_down = down
    RenpyVN::Pointer.poll
    RGSS::Input.key = key
    scene.update
    RGSS::Input.key = nil
    RGSS::Input.text = ""
  end
  at = lambda do |x, y|
    quietly do
      frame.call(nil, [x, y])
      frame.call(nil, [x, y], true)
      frame.call(nil, [x, y])
    end
  end
  click = lambda do |text|
    prefs = scene.instance_variable_get(:@prefs)
    views = [prefs.nil? ? nil : prefs.instance_variable_get(:@view), scene.instance_variable_get(:@screen_call)] +
            scene.instance_variable_get(:@screens_shown).values
    it = views.compact.flat_map { |v| v.items }.find { |i| i.text == text && !i.action.nil? }
    it.nil? ? "no button #{text}" : at.call(it.x + it.w / 2, it.y + it.h / 2)
  end
  ok = -> { quietly { frame.call(RGSS::Input::C) } }
  var = ->(name) { scene.instance_variable_get(:@store)[name] }
  want = ->(what, cond, log) { errors.push "#{what}: #{log.inspect}" unless cond }
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, proj.labels["start"], -> {}) }
  want.call("disabled confirm", log.include?('Confirm("Sure?", None): get_sensitive() is false'), log)
  log = click.call("fn")
  want.call("Function", var.call("calls") == [[1, 2]], log)
  log = click.call("many")
  want.call("Notify, CycleVariable, IncrementDict", log.include?("show notify") && var.call("n") == 4 && var.call("d") == { "k" => 5 }, log)
  log = click.call("pair")
  want.call("an action list from a function", var.call("n") == 9 && var.call("calls").last == ["pair"], log)
  log = click.call("ask") + quietly { frame.call(RGSS::Input::LEFT) } + ok.call
  want.call("Confirm yes", log.include?('prompt: "Sure?"') && var.call("calls").last == ["yes"], log)
  log = click.call("ask") + quietly { frame.call(RGSS::Input::B) }
  want.call("Confirm no", var.call("calls").last == ["no"], log)
  log = click.call("done")
  want.call("end_interaction", log.include?("[RENPY-DIALOGUE] back bye 9"), log)
  log = ok.call + click.call("one")
  want.call("renpy.call_screen", log.include?("[RENPY-DIALOGUE] got 5"), log)
  log = ok.call + click.call("tip")
  want.call("ShowTransient", scene.instance_variable_get(:@screens_shown).key?("tip"), log)
  RGSS::Input.text = "x"
  log = quietly { frame.call }
  want.call("key of a shown screen", var.call("n") == 77, log)
  log = click.call("about") + click.call("help") + click.call("back")
  want.call("menu screens", log.include?("menu screen about") && log.include?("menu screen help") && log.include?("[RENPY-PREFS] closed"), log)
  log = click.call("sub")
  want.call("Call from a shown screen", log.include?("[RENPY-DIALOGUE] sub 7") && !scene.instance_variable_get(:@screens_shown).key?("tip"), log)
  log = ok.call
  want.call("Call returns after the line", log.include?("[RENPY-DIALOGUE] after"), log)
  ok.call
  log = ok.call + at.call(100, 110)
  want.call("a modal screen keeps the line and moves its bar", !log.include?("free") && var.call("d") == { "k" => 5 }, log)
  log = at.call(180, 110) + click.call("shut") + ok.call
  want.call("DictValue bar", var.call("d") == { "k" => 9 } && log.include?("[RENPY-DIALOGUE] free"), log)
  st = Renpy.parse_save(tmp, Renpy::AUTO_SLOT)
  log = quietly { scene = RenpyVN::PlayScene.new(proj, proj.stmts, 0, -> {}, st) }
  want.call("shown screens in a save", scene.instance_variable_get(:@screens_shown).keys == ["hud"], log)
  log = click.call("go")
  want.call("renpy.jump from an action", log.include?("[RENPY-DIALOGUE] left") && var.call("seen") == [true, true, false, 77], log)
  if errors.empty?
    puts "== actions and screens over the game"
    puts "  ok: Function, Notify, Confirm, Cycle*/Increment*, Call, Jump, keys, bars, modal, transient and menu screens, saves"
  else
    errors.each { |m| warn "  FAIL #{m}" }
    exit 1
  end
end

dirs = ARGV.dup
env_bed = ENV['RENPY_BED']
dirs << env_bed if env_bed && !env_bed.to_s.empty?
if dirs.empty?
  Dir.glob("data/*/game").select { |g| Dir.glob("#{g}/*.rpy").any? }.each do |g|
    dirs.push(File.dirname(g))
  end
end
checker = Checker.new
dirs.each { |d| checker.check_project(d) }
exit(checker.errors.zero? ? 0 : 1)
