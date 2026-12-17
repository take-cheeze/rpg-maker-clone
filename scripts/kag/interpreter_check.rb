#!/usr/bin/env ruby
# encoding: UTF-8
#
# Host-side check for the conservative KAG-family scenario RUNNER in
# scripts/kag/kag_runner.rb, built over the merged lexer/parser in
# scripts/kag/kag_scenario.rb. It drives the headless structural foundation:
# label index, [jump]/[call]/[return] control with a call stack, ordered
# text/generic-tag/wait event trace, label/target (* and quoted) normalization,
# and conservative residual reporting for unsupported conditionals / TJS
# expressions (reported and stopped, never eval'd, no branch guessed).
#
# It parses the bundled synthetic fixture (scripts/kag/fixtures/runner.ks,
# which stays inside the SUPPORTED subset so the whole script runs to
# completion) plus inline edge cases. Same standalone, no-gem, house
# error-collecting style as scripts/kag/testbed_check.rb and
# scripts/wolf/interpreter_check.rb.
#
# Usage:
#   ruby scripts/kag/interpreter_check.rb
# Exits 0 when every assertion passes; prints each mismatch and exits non-zero
# otherwise.

require_relative 'kag_scenario'
require_relative 'kag_runner'

FIXTURE = File.expand_path('fixtures/runner.ks', __dir__)

errors = []
check = lambda do |label, got, want|
  if got != want
    errors << label
    warn "  FAIL #{label}"
    warn "    got:  #{got.inspect}"
    warn "    want: #{want.inspect}"
  end
end

# --- the bundled supported-subset fixture must parse and run to completion --
begin
  nodes = KagScenario.parse_file(FIXTURE)
  runner = KagScenario::Runner.new(nodes).run
rescue StandardError => e
  warn "  FAIL fixture run raised #{e.class}: #{e.message}"
  warn e.backtrace.first(8).map { |l| "    #{l}" }.join("\n")
  exit 1
end

# The fixture contains no unsupported construct, so the run finishes cleanly.
check.call('fixture not halted', runner.halted?, false)
check.call('fixture finished', runner.finished?, true)
check.call('fixture no residuals', runner.residuals, [])
check.call('call stack drained', runner.stack, [])
check.call('pc reached end', runner.pc, nodes.size)

# Label index: *start/*land/*sub/*finish -> node positions.
check.call('label index keys', runner.label_index.keys.sort,
           %w[finish land start sub])

# --- exact ordered event trace ----------------------------------------------
# jump *land skips the SKIP_ME text and the first [er]; [call *sub] runs the
# subroutine (SUB text + [er]) and [return] resumes after the call; the final
# bare-target jump skips the already-executed sub definition to *finish.
expected_events = [
  [:text, 'The run begins here.'],
  [:tag, 'bg', { 'storage' => 'room.jpg' }],
  [:text, '"Hi," she said,'],
  [:tag, 'r', {}],
  [:text, ' "there."'],
  [:wait, 'cm'],
  [:text, 'Landed after jump.'],
  [:text, 'Subroutine body.'],
  [:wait, 'er'],
  [:text, 'After call returned.'],
  [:wait, 'p'],
  [:text, 'Final line.'],
  [:wait, 'cm']
]
check.call('full ordered event trace', runner.events, expected_events)

# --- text events in order ----------------------------------------------------
texts = runner.events.select { |e| e[0] == :text }.map { |e| e[1] }
check.call('text events in order', texts, [
  'The run begins here.',
  '"Hi," she said,',
  ' "there."',
  'Landed after jump.',
  'Subroutine body.',
  'After call returned.',
  'Final line.'
])

# jump skips intervening text/wait: SKIP_ME and the [er] right after it never
# execute (the only emitted er wait is the one inside the called subroutine).
check.call('jump skipped text absent', texts.any? { |t| t.include?('SKIP_ME') }, false)
check.call('er waits emitted once (skipped er not run)',
           runner.events.count { |e| e[0] == :wait && e[1] == 'er' }, 1)

# --- generic tag events ------------------------------------------------------
tags = runner.events.select { |e| e[0] == :tag }
check.call('generic tag events', tags, [
  [:tag, 'bg', { 'storage' => 'room.jpg' }],
  [:tag, 'r', {}]
])

# --- wait events -------------------------------------------------------------
waits = runner.events.select { |e| e[0] == :wait }
check.call('wait events (cm/er/p) in order', waits, [
  [:wait, 'cm'], [:wait, 'er'], [:wait, 'p'], [:wait, 'cm']
])

# --- call pushes / return restores pc at the right point --------------------
event_index = lambda do |predicate|
  runner.events.index { |e| predicate.call(e) }
end
sub_idx = event_index.call(->(e) { e[0] == :text && e[1] == 'Subroutine body.' })
after_idx = event_index.call(->(e) { e[0] == :text && e[1] == 'After call returned.' })
land_idx = event_index.call(->(e) { e[0] == :text && e[1] == 'Landed after jump.' })
check.call('subroutine text emitted', sub_idx.nil?, false)
check.call('post-return text emitted', after_idx.nil?, false)
check.call('call/return order (land < sub < after)',
           land_idx && sub_idx && after_idx && land_idx < sub_idx && sub_idx < after_idx,
           true)

# --- label / target normalization: quoted, bare, and no leading * -----------
# "target=\"*next\"" (quoted), target=*next (bare with star), target=next
# (without star) must all resolve to the same *next label and reach its text.
['[jump target="*next"]', '[jump target=*next]', '[jump target=next]'].each do |jump|
  begin
    r = KagScenario::Runner.new(KagScenario.parse("#{jump}\n*next\nreached\n")).run
    check.call("normalized target #{jump}", r.events, [[:text, 'reached']])
    check.call("normalized target #{jump} not halted", r.halted?, false)
  rescue StandardError => e
    errors << "normalized target #{jump} raised"
    warn "  FAIL normalized target #{jump} raised #{e.class}: #{e.message}"
    warn e.backtrace.first(6).map { |l| "    #{l}" }.join("\n")
  end
end

# --- unsupported conditional: residual reported, no exception/eval -----------
# The runner must NOT guess the [if] branch truthiness and must NOT jump into
# or skip over the block: it records a residual and stops at the [if] node, so
# neither the in-block "secret" text nor the post-endif text is emitted.
begin
  cond_src = "before\n[if exp=\"f.x == 1\"]\nsecret\n[endif]\nafter\n"
  cond = KagScenario::Runner.new(KagScenario.parse(cond_src)).run
  check.call('conditional run halted', cond.halted?, true)
  check.call('conditional halt reason', cond.halt_reason, :conditional)
  check.call('conditional residual recorded',
             cond.residuals.include?([:residual, :conditional, 'if', 2]), true)
  check.call('conditional residual event in trace',
             cond.events.include?([:residual, :conditional, 'if', 2]), true)
  # Only the valid prefix before [if] plus the residual; no branch execution.
  check.call('conditional does not execute/skip block',
             cond.events, [[:text, 'before'], [:residual, :conditional, 'if', 2]])
  check.call('conditional block text not emitted',
             cond.events.any? { |e| e[0] == :text && e[1].include?('secret') }, false)
rescue StandardError => e
  errors << "conditional residual case raised"
  warn "  FAIL conditional residual case raised #{e.class}: #{e.message}"
  warn e.backtrace.first(6).map { |l| "    #{l}" }.join("\n")
end

# --- unsupported TJS expression: [eval] and &-sigil are residual, not eval'd -
begin
  ev = KagScenario::Runner.new(KagScenario.parse("[eval exp=\"f.x = 1\"]\nafter\n")).run
  check.call('eval residual recorded',
             ev.residuals.include?([:residual, :expression, 'eval', 1]), true)
  check.call('eval run halted', ev.halted?, true)

  amp = KagScenario::Runner.new(KagScenario.parse("[bg storage=\"&f.file\"]\n")).run
  check.call('& expression attr residual recorded',
             amp.residuals.include?([:residual, :expression, 'bg', 1]), true)
  check.call('& expression run halted', amp.halted?, true)
rescue StandardError => e
  errors << "expression residual case raised"
  warn "  FAIL expression residual case raised #{e.class}: #{e.message}"
  warn e.backtrace.first(6).map { |l| "    #{l}" }.join("\n")
end

# --- result ------------------------------------------------------------------
if errors.empty?
  puts "ok: KAG scenario runner (labels, jump/call/return, text/tag/wait events; #{nodes.size} nodes)"
  exit 0
else
  warn "#{errors.size} KAG runner check(s) failed"
  exit 1
end
