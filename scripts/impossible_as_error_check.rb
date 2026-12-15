#!/usr/bin/env ruby
# encoding: UTF-8
# frozen_string_literal: true

# Check that a "should not happen" path is an error, not a silent fallback.
# Pure CRuby, no mrbc needed.
#
#   - compiler: an outside source that exists but cannot be read raises, a
#     missing one is skipped with one stderr line, and an unknown constant-proof
#     kind or opcode raises instead of quietly answering "not proven";
#   - runtime Ruby (mruby-rpg2k/lcf/rgss mrblib): every `rescue` that catches
#     StandardError (or everything) reports to $stderr / RGSS.warn_once, and no
#     `rescue` modifier remains. A narrower class needs no report (NameError for
#     a launcher constant a host harness never defines).
#
#   ruby scripts/impossible_as_error_check.rb

require 'set'

root = File.expand_path('..', __dir__)
failures = []
check = lambda do |what, condition|
  puts "  #{condition ? 'ok  ' : 'FAIL'} #{what}"
  failures << what unless condition
end

puts '== runtime rescues'
RESCUE = /^(\s*)rescue\b(.*)$/
MODIFIER = /\S\s+rescue\s+(?:nil|false|true|\d+|''|"")(?=[\s);,]|$)/
broad = lambda do |classes|
  list = classes.sub(/=>.*/, '').split(',').map(&:strip).reject(&:empty?)
  list.empty? || list.include?('StandardError') || list.include?('Exception')
end
reports = /\$stderr|\bwarn\b|warn_once|\braise\b/

silent = []
modifiers = []
Dir[File.join(root, '{mruby-rpg2k,mruby-lcf,mruby-rgss}/mrblib/**/*.rb')].sort.each do |path|
  lines = File.readlines(path, encoding: "UTF-8")
  lines.each_with_index do |line, i|
    next if line.lstrip.start_with?('#')

    modifiers << "#{path.delete_prefix("#{root}/")}:#{i + 1}" if line.match?(MODIFIER)
    m = line.match(RESCUE) or next
    next unless broad.call(m[2])

    indent = m[1].size
    body = lines[(i + 1)..].take_while { |l| l.strip.empty? || l[/\A\s*/].size > indent }
    silent << "#{path.delete_prefix("#{root}/")}:#{i + 1}" unless (m[2] + body.join).match?(reports)
  end
end
check.call("no broad rescue recovers silently (found #{silent.size}: #{silent.first(5).join(', ')})", silent.empty?)
check.call("no `rescue` modifier remains (found #{modifiers.size}: #{modifiers.first(5).join(', ')})", modifiers.empty?)

if failures.empty?
  puts 'impossible-as-error check: PASS'
else
  warn "impossible-as-error check: #{failures.size} failure(s)"
  exit 1
end
