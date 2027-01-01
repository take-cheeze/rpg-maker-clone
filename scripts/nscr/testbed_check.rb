#!/usr/bin/env ruby
# encoding: UTF-8
#
# Host-side parse/load probe for the NScripter script layer (mruby-nscr/mrblib
# nscr/archive). Loads the same mrblib source under CRuby and parses the
# committed boot fixture (and any optional real NScripter beds passed as ARGV),
# reporting line/label/archive counts. Parse-only: it does not run the
# interpreter or the runtime shell and performs no rendering/network.
#
# Usage:
#   ruby scripts/nscr/testbed_check.rb [BED_DIR ...]
# Exits 0 when every assertion passes.

root = File.expand_path('../..', __dir__)

# The game build transcodes with mruby-lcf's native; String#encode stands in.
module LCF
  def self.cp932_to_utf8(s)
    s.dup.force_encoding('Windows-31J').encode('UTF-8')
  end

  def self.utf8_to_cp932(s)
    s.dup.force_encoding('UTF-8').encode('Windows-31J').b
  end
end

%w[nscr archive].each { |f| load File.join(root, 'mruby-nscr/mrblib', "#{f}.rb") }

FIXTURE = File.expand_path('fixtures/boot', __dir__)

errors = []
check = lambda do |label, got, want|
  if got != want
    errors << label
    warn "  FAIL #{label}"
    warn "    got:  #{got.inspect}"
    warn "    want: #{want.inspect}"
  end
end

probe = lambda do |dir, strict|
  begin
    unless NScr::Script.project?(dir)
      msg = "#{dir}: no NScripter script found"
      if strict
        errors << msg
        warn "  FAIL #{msg}"
      else
        warn "  skip #{msg}"
      end
      next
    end
    script = NScr::Script.load(dir)
    check.call("#{File.basename(dir)} lines > 0", script.lines.size > 0, true) if strict
    check.call("#{File.basename(dir)} has labels", script.labels.size > 0, true) if strict
    check.call("#{File.basename(dir)} width > 0", script.width.to_i > 0, true) if strict
    check.call("#{File.basename(dir)} height > 0", script.height.to_i > 0, true) if strict
    archives = NScr::Archive.open_all(dir, script.key_table)
    arc_entries = archives.inject(0) { |n, a| n + a.entries.size }
    puts "  ok: #{dir}: #{script.lines.size} lines, #{script.labels.size} labels, screen=#{script.width}x#{script.height}, #{archives.size} archive(s), #{arc_entries} entries"
  rescue StandardError => e
    errors << "#{dir}: #{e.class}: #{e.message}"
    warn "  FAIL #{dir}: #{e.class}: #{e.message}"
    warn e.backtrace.first(6).map { |l| "    #{l}" }.join("\n")
  end
end

puts "== fixture #{FIXTURE}"
probe.call(FIXTURE, true)
# fixture-specific expectations (match boot_check.bash's committed bed)
begin
  s = NScr::Script.load(FIXTURE)
  check.call('fixture screen 320x240', [s.width, s.height], [320, 240])
  check.call('fixture global_border', s.global_border, 200)
  check.call('fixture sources', s.sources.map { |x| File.basename(x) }, ['0.txt'])
  arcs = NScr::Archive.open_all(FIXTURE, s.key_table)
  check.call('fixture archive count', arcs.size, 1)
  check.call('fixture arc entry count', arcs[0] ? arcs[0].entries.size : 0, 2)
rescue StandardError => e
  errors << "fixture detail: #{e.class}: #{e.message}"
  warn "  FAIL fixture detail: #{e.class}: #{e.message}"
end

extra_beds = ARGV.dup
extra_beds << ENV['NSCR_BED'] if ENV['NSCR_BED'] && !ENV['NSCR_BED'].to_s.empty?
extra_beds.each do |raw|
  dir = File.expand_path(raw)
  puts "== #{dir}"
  if !File.exist?(dir)
    errors << "bed path missing: #{dir}"
    warn "  FAIL bed path missing: #{dir}"
    next
  end
  probe.call(dir, false)
end

if errors.empty?
  puts "ok: NScripter testbed probe (fixture parsed; no runtime/JS/network)"
  exit 0
else
  warn "FAIL: #{errors.size} NScripter testbed check(s) failed"
  errors.each { |label| warn "  - #{label}" }
  exit 1
end
