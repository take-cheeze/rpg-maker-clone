#!/usr/bin/env ruby
# encoding: UTF-8
#
# Smoke-test the Ren'Py script parser against a real Ren'Py-shaped project.
#
# The parser (mruby-renpy/mrblib/script.rb) is written in the mruby/CRuby
# common subset, so this harness loads that exact source under CRuby and
# parses every game/*.rpy of the project, the way
# scripts/rpgu2u/testbed_check.rb does for the U2U data layer.
#
# Usage:
#   ruby scripts/renpy/testbed_check.rb [PROJECT_DIR ...]
# With no arguments it scans ./data for directories that hold game/*.rpy.
# Exits non-zero if any file fails to parse, the start label is missing, or
# an .rpyc-only / .rpa file is present (M1 refuses those with a clear log
# at boot rather than running half a game).

mrblib = File.expand_path('../../mruby-renpy/mrblib', __dir__)
load File.join(mrblib, 'script.rb')
load File.join(mrblib, 'archive.rb')

# The game build gets zlib from mruby-rgss's native RGSS.zlib_inflate; under
# CRuby the stdlib stands in, the same method name so archive.rb is the code
# actually exercised (the scripts/wolf/testbed_check.rb pattern).
require 'zlib'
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
      fail "#{dir}: no game/*.rpy found"
      return
    end
    project = Renpy::Project.new(dir)
    @stmts += project.stmts.size
    fail "#{dir}: no start label" if project.labels["start"].nil?
    fail "#{dir}: empty title" if project.title.strip.empty?
    w, h = project.screen_size
    fail "#{dir}: screen #{w}x#{h}" unless w > 0 && h > 0
    project.rpyc_only.each { |e| puts "  note: game/#{e} is compiled-only (.rpyc without .rpy)" }
    project.rpa_files.each { |e| puts "  note: game/#{e} is an archive (.rpa)" }
    kinds = Hash.new(0)
    project.stmts.each { |s| kinds[s.kind] += 1 }
    puts "  ok: #{project.stmts.size} statements, kinds=#{kinds.sort.to_h.inspect}"
    project.unknowns.each { |name, ln, line| puts "  unknown: #{name}:#{ln}: #{line}" }
    check_images(project, dir)
    check_speakers(project, dir)
  rescue Renpy::Error, SystemCallError => e
    fail "#{dir}: #{e.class}: #{e.message}"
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
      name, _tag = Renpy.show_parts(s.text)
      next if name.empty?
      rel = Renpy.resolve_image(project, name)
      if rel.nil?
        fail "#{dir}: #{s.kind} #{s.text.strip.inspect} resolves to nothing"
      else
        puts "  image: #{name} -> #{rel}"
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

# A tree with no .rpy at all: a compiled-only .rpyc and an .rpa archive.
# The archive is read (RPA-3.0 support), so its entries load; the .rpyc still
# refuses with a clear log instead of running half a game. The check asserts
# the archive's contents and the refusal inputs (.rpyc flagged, no start).
REFUSAL_DIR = File.expand_path('fixtures/refusals', __dir__)
refusal = Renpy::Project.new(REFUSAL_DIR)
refusal_errors = []
refusal_errors.push "rpyc-only tree not recognised" unless Renpy::Project.project?(REFUSAL_DIR)
refusal_errors.push "refusal tree should have no start label" unless refusal.labels["start"].nil?
refusal_errors.push "rpyc not flagged" unless refusal.rpyc_only == ["only.rpyc"]
refusal_errors.push "rpa not flagged" unless refusal.rpa_files == ["pack.rpa"]
if refusal_errors.empty?
  puts "== #{REFUSAL_DIR}"
  puts "  ok: compiled-only tree flagged, nothing to run"
else
  refusal_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# Save slots: a temp project with a written manual slot and an autosave
# pointing past the says, so labels cover a say line, a non-say pc and an
# empty slot, and the parser round-trips call/shown entries.
require 'tmpdir'
Dir.mktmpdir do |tmp|
  Dir.mkdir("#{tmp}/game")
  File.write("#{tmp}/game/script.rpy", "define e = Character(\"Eileen\")\nlabel start:\n    e \"Hello\"\n    \"Narr\"\n    return\n")
  Dir.mkdir("#{tmp}/save")
  File.write(Renpy.slot_path(tmp, 2), "pc=3\ncall=7\nbg=game/bg.png\nshown=eileen:game/e.png\nat=eileen:left\n")
  # Written before positions were saved: no at= lines.
  File.write(Renpy.slot_path(tmp, 3), "pc=2\nshown=eileen:game/e.png\n")
  File.write(Renpy.slot_path(tmp, Renpy::AUTO_SLOT), "pc=4\n")
  proj = Renpy::Project.new(tmp)
  save_errors = []
  st = Renpy.parse_save(tmp, 2)
  save_errors.push "slot 2 parse: #{st.inspect}" unless st && st["pc"] == "3" && st["call"] == [7] &&
                                                       st["bg"] == "game/bg.png" && st["shown"] == [["eileen", "game/e.png"]] &&
                                                       st["at"] == [["eileen", "left"]]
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
if layout_errors.empty?
  puts "== layout"
  puts "  ok: transforms, at clause, Latin/CJK/styled wrap"
else
  layout_errors.each { |m| warn "  FAIL #{m}" }
  exit 1
end

# A genuine RPA-3.0 archive (scripts/renpy/gen_rpa_fixture.py wrote it with
# Python's own pickle/zlib): the reader's header, index and member reads.
ARCHIVE_DIR = File.expand_path('fixtures/rpa/game', __dir__)
archive = Renpy::Archive.open(File.join(ARCHIVE_DIR, "data.rpa"))
archive_errors = []
archive_errors.push "version #{archive.version}" unless archive.version == 3
archive_errors.push "key #{archive.key.to_s(16)}" unless archive.key == 0x4242424242424242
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

dirs = ARGV.dup
if dirs.empty?
  Dir.glob("data/*/game").select { |g| Dir.glob("#{g}/*.rpy").any? }.each do |g|
    dirs.push(File.dirname(g))
  end
end
checker = Checker.new
dirs.each { |d| checker.check_project(d) }
exit(checker.errors.zero? ? 0 : 1)
