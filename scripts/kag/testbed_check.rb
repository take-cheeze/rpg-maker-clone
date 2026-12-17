#!/usr/bin/env ruby
# encoding: UTF-8
#
# Host-side check for the dependency-free KAG-family (.ks) scenario lexer /
# parser in scripts/kag/kag_scenario.rb -- the shared common-subset foundation
# for KiriKiri2/KAG3 and TyranoScript (both use `;` comments, `*labels`,
# `[tag attr="v" bare flag]` tags and plain dialogue/narration text).
#
# Parse-only: it does not execute tags, interpret TJS2 (.tjs), or run the
# TyranoScript JS/web runtime. It parses the bundled synthetic fixture
# (scripts/kag/fixtures/sample.ks) plus a few inline edge cases and asserts the
# ordered node list. Same standalone host-CRuby philosophy as
# scripts/wolf/testbed_check.rb and scripts/renpy/testbed_check.rb, but with no
# mruby gem and no downloaded test bed.
#
# Usage:
#   ruby scripts/kag/testbed_check.rb
# Exits 0 when every assertion passes; prints each mismatch and exits non-zero
# otherwise.

require_relative 'kag_scenario'

FIXTURE = File.expand_path('fixtures/sample.ks', __dir__)

errors = []
check = lambda do |label, got, want|
  if got != want
    errors << label
    warn "  FAIL #{label}"
    warn "    got:  #{got.inspect}"
    warn "    want: #{want.inspect}"
  end
end

# --- the bundled fixture must parse without raising -------------------------
begin
  nodes = KagScenario.parse_file(FIXTURE)
rescue StandardError => e
  warn "  FAIL fixture parse raised #{e.class}: #{e.message}"
  warn e.backtrace.first(8).map { |l| "    #{l}" }.join("\n")
  exit 1
end

source_lines = File.read(FIXTURE, encoding: 'UTF-8')
                   .gsub("\r\n", "\n").gsub("\r", "\n").lines

# Every node is one of the four known shapes and carries a valid 1-based line.
valid_types = %i[comment label tag text]
nodes.each do |n|
  check.call("node type #{n.inspect}", valid_types.include?(n[0]), true)
  ln = n.last
  check.call("node line #{ln.inspect} in range",
             ln.is_a?(Integer) && ln >= 1 && ln <= source_lines.size, true)
end

comments = nodes.select { |n| n[0] == :comment }
labels   = nodes.select { |n| n[0] == :label }
tags     = nodes.select { |n| n[0] == :tag }
texts    = nodes.select { |n| n[0] == :text }

# --- comments ---------------------------------------------------------------
check.call('comment count', comments.size, 2)
check.call('first comment text', comments[0][1],
           '; KAG-family .ks sample scenario (synthetic; shared KAG3/TyranoScript common subset).')
check.call('comment line numbers', comments.map(&:last), [1, 2])

# --- labels -----------------------------------------------------------------
# The only real label is *start. The "*next" inside [jump target="*next"] is a
# quoted attribute value and must NOT become a label node.
check.call('label count (quoted *next is an attr, not a label)', labels.size, 1)
check.call('label name', labels[0][1], 'start')
check.call('label line', labels[0].last, 4)

# --- tag names in source order ----------------------------------------------
check.call('tag names in order', tags.map { |n| n[1] }, %w[bg chara_new r jump cm])

# --- quoted vs bare attributes, insertion order preserved ------------------
bg = tags.find { |n| n[1] == 'bg' }
check.call('bg quoted storage', bg[2], { 'storage' => 'room.jpg' })

chara = tags.find { |n| n[1] == 'chara_new' }
check.call('chara attrs (quoted + bare)', chara[2],
           { 'name' => 'chara', 'storage' => 'c.png', 'x' => '100', 'y' => '200' })
check.call('chara attr key order', chara[2].keys, %w[name storage x y])

jump = tags.find { |n| n[1] == 'jump' }
check.call('jump quoted target keeps asterisk', jump[2], { 'target' => '*next' })

# A parameterless/valueless tag ([cm], and the inline [r]) has empty attrs.
cm = tags.find { |n| n[1] == 'cm' }
check.call('valueless [cm] tag attrs', cm[2], {})
r_tag = tags.find { |n| n[1] == 'r' }
check.call('inline valueless [r] tag attrs', r_tag[2], {})

# --- mixed text + tag + text on one line, in source order -------------------
mixed_line = r_tag.last
mixed = nodes.select { |n| n.last == mixed_line }
check.call('mixed line node types', mixed.map(&:first), %i[text tag text])
check.call('mixed text before tag', mixed[0][1], '"Hello there," she said,')
check.call('mixed tag is [r]', mixed[1][1], 'r')
check.call('mixed text after tag', mixed[2][1], ' "welcome."')
check.call('mixed line number', mixed_line, 10)

# --- plain narration/dialogue text ------------------------------------------
narration = texts.find { |n| n[1].to_s.start_with?('The room was quiet.') }
check.call('narration text node', narration && narration[1],
           'The room was quiet. This is plain narration text.')
check.call('narration line', narration && narration.last, 9)

# --- exact line numbers (blank lines are counted) ---------------------------
check.call('bg tag line', bg.last, 6)
check.call('chara tag line', chara.last, 7)
check.call('jump tag line', jump.last, 12)
check.call('cm tag line', cm.last, 13)

# Every node's reported line corresponds to the matching source line.
nodes.each do |n|
  src = source_lines[n.last - 1].to_s.chomp
  case n[0]
  when :comment then check.call("comment line #{n.last} source", src.lstrip.start_with?(';'), true)
  when :label   then check.call("label line #{n.last} source includes *#{n[1]}", src.include?("*#{n[1]}"), true)
  when :tag     then check.call("tag line #{n.last} source includes [#{n[1]}", src.include?("[#{n[1]}"), true)
  when :text    then check.call("text line #{n.last} source includes segment", src.include?(n[1]), true)
  end
end

# --- inline edge cases ------------------------------------------------------
# A bare word with no '=' is a valueless/boolean flag; a quoted value may hold
# spaces; bare values stay Strings (the parser does not coerce numbers).
inline = KagScenario.parse('[demo title="A long title" count=42 enabled]')
itag = inline.find { |n| n[0] == :tag }
check.call('inline flag/quoted/bare tag name', itag && itag[1], 'demo')
check.call('inline flag + spaced quoted + bare attrs', itag && itag[2],
           { 'title' => 'A long title', 'count' => '42', 'enabled' => true })
check.call('inline attr order', itag && itag[2].keys, %w[title count enabled])

# Single-quoted attribute value and a self-closing '/' marker.
sq = KagScenario.parse("[a name='q' /]")
sqtag = sq.find { |n| n[0] == :tag }
check.call('single-quoted + self-close', sqtag && [sqtag[1], sqtag[2]],
           ['a', { 'name' => 'q' }])

# CRLF / CR normalization: no trailing CR leaks into names/text; line numbers
# follow the normalized lines.
crlf = KagScenario.parse("; c\r\n*start\r\n[cm]\r\n")
check.call('crlf node types/lines', crlf.map { |n| [n[0], n.last] },
           [[:comment, 1], [:label, 2], [:tag, 3]])
check.call('crlf label name clean', crlf.find { |n| n[0] == :label }[1], 'start')

# A comment swallows tags/labels on the same line (KAG ';' runs to end of line).
comment_only = KagScenario.parse('; [bg storage="x"] *not-a-label')
check.call('comment hides tags/labels', comment_only.map(&:first), [:comment])
check.call('comment raw text', comment_only[0][1], '; [bg storage="x"] *not-a-label')

# A line with no brackets is one text node; blank/whitespace lines yield none.
check.call('plain text node', KagScenario.parse('just dialogue').map(&:first), [:text])
check.call('blank lines skipped', KagScenario.parse("\n   \n\t\n").size, 0)

# --- result -----------------------------------------------------------------
if errors.empty?
  puts "ok: KAG .ks lexer/parser (#{nodes.size} fixture nodes; comments, labels, [tag attrs/flags], mixed text, line numbers)"
  exit 0
else
  warn "#{errors.size} KAG parser check(s) failed"
  exit 1
end
