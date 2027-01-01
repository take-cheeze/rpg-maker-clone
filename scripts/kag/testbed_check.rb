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
COV_FIXTURE = File.expand_path('fixtures/coverage.ks', __dir__)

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

# ===========================================================================
# coverage.ks -- broader synthetic KAG3/Tyrano-ish surface (additive).
# Expression/value-ref markers, robust quoted/balanced attrs, structural
# control/macro/eval tags, mixed line forms and CRLF/CR. Parse-only: the
# standalone Ruby runner was dropped (#3954); nothing here is executed.
# ===========================================================================
begin
  cov_nodes = KagScenario.parse_file(COV_FIXTURE)
rescue StandardError => e
  warn "  FAIL coverage fixture parse raised #{e.class}: #{e.message}"
  warn e.backtrace.first(8).map { |l| "    #{l}" }.join("\n")
  exit 1
end

cov_source = File.read(COV_FIXTURE, encoding: 'UTF-8')
                 .gsub("\r\n", "\n").gsub("\r", "\n")
cov_source_lines = cov_source.lines

# Every coverage node is a known shape with a valid 1-based line.
cov_nodes.each do |n|
  check.call("cov node type #{n.inspect}", valid_types.include?(n[0]), true)
  ln = n.last
  check.call("cov node line #{ln.inspect} in range",
             ln.is_a?(Integer) && ln >= 1 && ln <= cov_source_lines.size, true)
end

cov_comments = cov_nodes.select { |n| n[0] == :comment }
cov_labels   = cov_nodes.select { |n| n[0] == :label }
cov_tags     = cov_nodes.select { |n| n[0] == :tag }
cov_texts    = cov_nodes.select { |n| n[0] == :text }

# --- labels: only line-anchored *start / *common; quoted/bare targets are attrs
check.call('cov label names', cov_labels.map { |n| n[1] }, %w[start common])
check.call('cov label count', cov_labels.size, 2)
check.call('cov label lines', cov_labels.map(&:last), [5, 42])

# --- tag names in source order (26 tags; tag-per-line + adjacent + mixed) ----
check.call('cov tag names in order', cov_tags.map { |n| n[1] },
           %w[bg chara_new eval bg call msg tip link jump button choice
              cm er p return if elsif else endif loop endloop macro endmacro
              r p cm])
check.call('cov tag count', cov_tags.size, 26)
check.call('cov comment count', cov_comments.size, 8)
check.call('cov text count', cov_texts.size, 5)

# --- basic + expression-ref attribute values (raw strings, never evaluated) -
cov_bg_room = cov_tags.find { |n| n[1] == 'bg' && n[2]['storage'] == 'room.jpg' }
check.call('cov bg room', cov_bg_room && cov_bg_room[2],
           { 'storage' => 'room.jpg' })

cov_chara = cov_tags.find { |n| n[1] == 'chara_new' }
check.call('cov chara quoted+bare attrs', cov_chara && cov_chara[2],
           { 'name' => 'chara', 'storage' => 'c.png', 'x' => '100', 'y' => '200' })

cov_eval = cov_tags.find { |n| n[1] == 'eval' }
check.call('cov eval exp kept raw (no evaluation)', cov_eval && cov_eval[2],
           { 'exp' => '&f.counter = &f.counter + 1' })

cov_bg_ref = cov_tags.find { |n| n[1] == 'bg' && n[2]['storage'] == '&sf.file' }
check.call('cov bg & expression-ref storage', cov_bg_ref && cov_bg_ref[2],
           { 'storage' => '&sf.file' })

cov_call = cov_tags.find { |n| n[1] == 'call' }
check.call('cov call bare * target kept raw', cov_call && cov_call[2],
           { 'target' => '*common' })

# --- robust quoted values: escaped quotes, balanced brackets/parens, commas --
cov_msg = cov_tags.find { |n| n[1] == 'msg' }
check.call('cov msg escaped quotes preserved raw',
           cov_msg && cov_msg[2]['text'],
           'she said \"hi, there\" okay')

cov_tip = cov_tags.find { |n| n[1] == 'tip' }
check.call('cov tip brackets/parens/commas/colon/= inside quotes',
           cov_tip && cov_tip[2]['text'],
           'a: b, c=d, (e) and [nested] brackets')

cov_link = cov_tags.find { |n| n[1] == 'link' }
check.call('cov link quoted refs + comma in value + boolean flag',
           cov_link && cov_link[2],
           { 'target' => '*next', 'text' => 'Go, go!', 'flag' => true })

cov_jump = cov_tags.find { |n| n[1] == 'jump' }
check.call('cov jump quoted * target', cov_jump && cov_jump[2],
           { 'target' => '*next' })

cov_button = cov_tags.find { |n| n[1] == 'button' }
check.call('cov button mixed quoted/bare + bare *start target',
           cov_button && cov_button[2],
           { 'graphic' => 'btn.png', 'x' => '10', 'y' => '20', 'target' => '*start' })

cov_choice = cov_tags.find { |n| n[1] == 'choice' }
check.call('cov choice *yes target is an attr, not a label',
           cov_choice && cov_choice[2],
           { 'text' => 'Yes', 'target' => '*yes' })

# --- expression / value-ref markers in narration text (raw text nodes) -------
cov_expr1 = cov_texts.find { |t| t[1].include?('&f.name') }
check.call('cov text &f.name / &f.gold markers raw',
           cov_expr1 && cov_expr1[1],
           'Hello &f.name, you have &f.gold gold.')

cov_expr2 = cov_texts.find { |t| t[1].include?('*sf.item') }
check.call('cov text *sf.item / &sf.list markers raw',
           cov_expr2 && cov_expr2[1],
           'Selected *sf.item from &sf.list.')

# --- structural / control / macro / eval tags: generic raw nodes, no runner --
structural = %w[jump call return link button choice cm er p
                if elsif else endif loop endloop macro endmacro eval]
cov_names = cov_tags.map { |n| n[1] }
structural.each do |nm|
  check.call("cov structural tag [#{nm}] recorded as a raw node",
             cov_names.include?(nm), true)
end

%w[if elsif else endif loop endloop macro endmacro].each do |nm|
  t = cov_tags.find { |n| n[1] == nm }
  check.call("cov [#{nm}] is a plain :tag data node", t && t[0] == :tag, true)
  check.call("cov [#{nm}] attrs are raw String/true data",
             t && t[2].values.all? { |v| v.is_a?(String) || v == true }, true)
end

cov_if = cov_tags.find { |n| n[1] == 'if' }
check.call('cov if condition kept raw (not evaluated)', cov_if && cov_if[2],
           { 'exp' => '(&f.a == 1 || &f.b == 2) && &f.c' })

cov_macro = cov_tags.find { |n| n[1] == 'macro' }
check.call('cov macro name attr recorded (not expanded)', cov_macro && cov_macro[2],
           { 'name' => 'greet' })

# The standalone Ruby runner/interpreter was dropped (#3954); the parser must
# not resurrect a Runner or evaluate expressions/control flow.
check.call('no KagScenario::Runner (dropped #3954)',
           KagScenario.const_defined?(:Runner), false)

# --- multiple adjacent tags on one line: [cm][er][p], no narration -----------
cov_er = cov_tags.find { |n| n[1] == 'er' }
cov_adj = cov_tags.select { |n| n.last == cov_er.last }
check.call('cov adjacent tags [cm][er][p] on one line',
           cov_adj.map { |n| n[1] }, %w[cm er p])
check.call('cov adjacent tag line carries no text',
           cov_nodes.none? { |n| n[0] == :text && n.last == cov_er.last }, true)

# --- mixed text + multiple tags + text on one line, source order -------------
cov_r = cov_tags.find { |n| n[1] == 'r' }
cov_mixed = cov_nodes.select { |n| n.last == cov_r.last }
check.call('cov mixed line node types', cov_mixed.map(&:first),
           %i[text tag text tag text])
check.call('cov mixed text before [r]', cov_mixed[0][1], 'Before ')
check.call('cov mixed first tag is [r]', cov_mixed[1][1], 'r')
check.call('cov mixed text between tags', cov_mixed[2][1], ' middle ')
check.call('cov mixed second tag is [p]', cov_mixed[3][1], 'p')
check.call('cov mixed text after [p]', cov_mixed[4][1], ' after.')

# --- CRLF / CR normalisation: coverage.ks parses identically under all EOLs -
cov_crlf = KagScenario.parse(cov_source.gsub("\n", "\r\n"))
cov_cr   = KagScenario.parse(cov_source.gsub("\n", "\r"))
check.call('cov CRLF parse equals LF parse', cov_crlf, cov_nodes)
check.call('cov CR parse equals LF parse', cov_cr, cov_nodes)

# Every coverage node's reported line corresponds to the matching source line.
cov_nodes.each do |n|
  csrc = cov_source_lines[n.last - 1].to_s.chomp
  case n[0]
  when :comment then check.call("cov comment line #{n.last} source", csrc.lstrip.start_with?(';'), true)
  when :label   then check.call("cov label line #{n.last} source includes *#{n[1]}", csrc.include?("*#{n[1]}"), true)
  when :tag     then check.call("cov tag line #{n.last} source includes [#{n[1]}", csrc.include?("[#{n[1]}"), true)
  when :text    then check.call("cov text line #{n.last} source includes segment", csrc.include?(n[1]), true)
  end
end

# --- additive inline robustness edge cases (parse-only; no evaluator) -------
# Comma separators, a trailing comma and a valueless boolean flag.
tc = KagScenario.parse('[link a=1, b=2, flag,]')
ttag = tc.find { |n| n[0] == :tag }
check.call('comma separators + trailing comma + flag', ttag && ttag[2],
           { 'a' => '1', 'b' => '2', 'flag' => true })

# A closing/end-style slash tag is recorded raw as /name (not an empty name
# with a bogus boolean attr).
cl = KagScenario.parse('[/link]')
cltag = cl.find { |n| n[0] == :tag }
check.call('slash close tag name/attrs', cltag && [cltag[1], cltag[2]],
           ['/link', {}])

# Bare & expression ref and bare * label ref survive unevaluated.
br = KagScenario.parse('[eval exp=&x target=*next]')
brtag = br.find { |n| n[0] == :tag }
check.call('bare &/* refs kept raw', brtag && brtag[2],
           { 'exp' => '&x', 'target' => '*next' })

# CR-only line endings normalise like CRLF/LF with correct line numbers.
cr_only = KagScenario.parse("*a\r[b]\r[p]")
check.call('cr-only normalization nodes/lines',
           cr_only.map { |n| [n[0], n.last] },
           [[:label, 1], [:tag, 2], [:tag, 3]])

# --- real in-repo sample.ks (parse-only probe, no TJS2/eval) ----------------
sample_path = File.expand_path('../../data/tyrano-sample/data/scenario/first.ks', __dir__)
sample_src = File.open(sample_path, 'rb') { |f| f.read }
sample_nodes = KagScenario.parse(sample_src)
check.call('real sample.ks parses without error', sample_nodes.is_a?(Array), true)
sample_kinds = {}
sample_nodes.each { |n| sample_kinds[n[0]] = (sample_kinds[n[0]] || 0) + 1 }
check.call('real sample.ks has tags/labels/text', (sample_kinds[:tag] || 0) >= 1 && (sample_kinds[:label] || 0) >= 1 && (sample_kinds[:text] || 0) >= 1, true)
check.call('real sample.ks line numbers positive ints', sample_nodes.all? { |n| n.last.is_a?(Integer) && n.last >= 1 }, true)

# --- optional real .ks beds (ARGV dirs/files; parse-only, no JS/TJS2/eval) --
# Lenient sweep for a Tyrano/KAG game or SDK tree: parse every *.ks found under
# each argument. Reports failures per file without aborting the sweep. No tag
# execution, no TJS2, no network.
extra_beds = ARGV.dup
extra_beds << ENV['KAG_BED'] if ENV['KAG_BED'] && !ENV['KAG_BED'].to_s.empty?
extra_total = 0
extra_files = 0
extra_beds.each do |raw|
  dir = File.expand_path(raw)
  unless File.exist?(dir)
    errors << "bed path missing: #{dir}"
    warn "  FAIL bed path missing: #{dir}"
    next
  end
  files = if File.directory?(dir)
            Dir.glob(File.join(dir, '**', '*.ks')).sort
          else
            [dir]
          end
  if files.empty?
    warn "  skip #{dir}: no .ks files"
    next
  end
  puts "== #{dir}"
  bed_errors_before = errors.size
  bed_nodes = 0
  files.each do |f|
    begin
      src = File.open(f, 'rb') { |io| io.read }
      nodes_b = KagScenario.parse(src)
      bed_nodes += nodes_b.size
      extra_total += nodes_b.size
      extra_files += 1
      # basic sanity: every node has a valid type and positive int line
      nodes_b.each do |n|
        unless valid_types.include?(n[0]) && n.last.is_a?(Integer) && n.last >= 1
          errors << "#{f}: invalid node #{n.inspect}"
          warn "  FAIL #{f}: invalid node #{n.inspect}"
          break
        end
      end
    rescue StandardError => e
      errors << "#{f}: #{e.class}: #{e.message}"
      warn "  FAIL #{f}: #{e.class}: #{e.message}"
    end
  end
  bed_fail = errors.size - bed_errors_before
  puts "  ok: #{dir}: #{files.size} .ks file(s), #{bed_nodes} node(s) parsed (#{bed_fail} failure(s); no TJS2/eval)"
end

# --- result -----------------------------------------------------------------
if errors.empty?
  extra = extra_files > 0 ? "; real beds: #{extra_files} .ks file(s), #{extra_total} node(s)" : ""
  puts "ok: KAG .ks parser coverage (sample.ks: #{nodes.size} nodes; coverage.ks: #{cov_nodes.size} nodes; real tyrano-sample: #{sample_nodes.size} nodes#{extra}; comments, labels, tags/attrs/flags, &/* refs, structural control/macro/eval, mixed text, CRLF/CR)"
  exit 0
else
  warn "#{errors.size} KAG parser check(s) failed"
  exit 1
end
