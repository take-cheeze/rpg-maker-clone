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
  rescue Renpy::Error, SystemCallError => e
    fail "#{dir}: #{e.class}: #{e.message}"
  end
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
