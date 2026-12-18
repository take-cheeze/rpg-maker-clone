#!/usr/bin/env ruby
# encoding: UTF-8
#
# Host-side standalone check for the thin KAG -> TJS2 expression bridge in
# scripts/kag/kag_tjs_bridge.rb.
#
# It builds small, fully synthetic KagScenario.parse strings/nodes (no real
# game/proprietary data, no network) and asserts:
#   * pure extraction of `exp="..."`, leading `&` and `*` value markers and
#     `[eval exp="..."]`;
#   * evaluation of the inner TJS2 source through the existing tree-walk
#     runtime with independent f/sf/tf/mp root scopes (member/index,
#     comparisons, arithmetic, assignment side effects);
#   * `&f.name` and `*target` marker extraction + eval, and the conservative
#     distinction between a value-position `*target` and a line label
#     (`*start`) / jump-call destination (`[jump target="*next"]`);
#   * structured residuals (no crash, no scenario control execution) for
#     jump/call, labels, macros, tag builtins, destination `*label` attrs and
#     embedded/non-simple marker positions;
#   * narrow recoverable ExpressionFailure for invalid/unsupported TJS rather
#     than a raw crash or a broad rescue.
#
# This is an EXPRESSION/variable seam only: it never runs a KAG scenario
# control flow, jumps/calls, macros, tag builtins or krkr natives (the removed
# parallel runner, #3954, is not revived).
#
# Usage:
#   ruby scripts/kag/tjs_bridge_check.rb
# Exits 0 when every assertion passes; prints each mismatch and exits 1
# otherwise. Same standalone host-CRuby, error-collecting style as
# scripts/kag/testbed_check.rb and scripts/wolf/interpreter_check.rb.

require 'stringio'
require_relative 'kag_scenario'
require_relative '../tjs2/tjs_lexer'
require_relative '../tjs2/tjs_parser'
require_relative '../tjs2/tjs_interpreter'
require_relative 'kag_tjs_bridge'

# Capture the bridge's narrow residual diagnostics instead of writing them to
# $stderr during the green run (the log content is asserted at the end).
log_io = StringIO.new
KagTjsBridge.logger = log_io

errors = []
assertion_count = 0
check = lambda do |label, got, want|
  assertion_count += 1
  if got != want
    errors << label
    warn "  FAIL #{label}"
    warn "    got:  #{got.inspect}"
    warn "    want: #{want.inspect}"
  end
end

# Fresh KAG variable dictionaries (plus optional extra root globals, e.g. the
# bare `target` a `*target` value ref resolves to).
def fresh_vars(extra = {})
  {
    'f'  => { 'x' => 1, 'name' => 'hero' },
    'sf' => { 'score' => 100 },
    'tf' => { 'temp' => true },
    'mp' => { 'arg' => 'one' }
  }.merge(extra)
end

# First parsed tag node with the given tag name from a synthetic .ks string.
def tag_node(text, name)
  KagScenario.parse(text).find { |n| n[0] == :tag && n[1] == name }
end

# Parsed text nodes from a synthetic .ks string.
def text_nodes(text)
  KagScenario.parse(text).select { |n| n[0] == :text }
end

# --- pure marker / exp extraction (no evaluation) ---------------------------

check.call('marker_ref &f.name', KagTjsBridge.marker_ref('&f.name'), ['&', 'f.name'])
check.call('marker_ref *target', KagTjsBridge.marker_ref('*target'), ['*', 'target'])
check.call('marker_ref strips surrounding whitespace',
           KagTjsBridge.marker_ref('  &f.x  '), ['&', 'f.x'])
check.call('marker_ref plain literal is nil', KagTjsBridge.marker_ref('room.jpg'), nil)
check.call('marker_ref "* bullet" prose is nil', KagTjsBridge.marker_ref('* bullet'), nil)
check.call('marker_ref spaced "& f.x" is nil', KagTjsBridge.marker_ref('& f.x'), nil)
check.call('marker_ref non-string is nil', KagTjsBridge.marker_ref(true), nil)

check.call('exp_source reads the exp attribute',
           KagTjsBridge.exp_source('exp' => 'f.x == 1'), 'f.x == 1')
check.call('exp_source nil when no exp key',
           KagTjsBridge.exp_source('storage' => 'x.ks'), nil)
check.call('exp_source nil for blank exp',
           KagTjsBridge.exp_source('exp' => '   '), nil)
check.call('exp_source nil for non-Hash', KagTjsBridge.exp_source(nil), nil)

# --- exp="f.x == 1" condition evaluation with an f scope --------------------
# Evaluating an [if] tag's exp is the KAG3->TJS2 expression delegation; the
# bridge returns the condition value but never executes if/else/endif blocks
# or jumps (there is no scenario control runner).

vars = fresh_vars
if_true = tag_node('[if exp="f.x == 1"]', 'if')
check.call('parsed [if exp] tag attrs', if_true && if_true[2], 'exp' => 'f.x == 1')
check.call('[if exp="f.x == 1"] with x=1 -> true',
           KagTjsBridge.process_node(if_true, vars), true)

if_false = tag_node('[if exp="f.x == 2"]', 'if')
check.call('[if exp="f.x == 2"] with x=1 -> false',
           KagTjsBridge.process_node(if_false, vars), false)

# --- &f.name and *target marker extraction + eval ---------------------------

amp_text = text_nodes('&f.name').first
check.call('&f.name line parses to a text node', amp_text && amp_text[0], :text)
check.call('&f.name text marker eval -> hero',
           KagTjsBridge.process_node(amp_text, vars), 'hero')

amp_tag = tag_node('[text content="&f.name"]', 'text')
check.call('&f.name attr marker eval -> hero',
           KagTjsBridge.process_node(amp_tag, vars), 'hero')

star_vars = fresh_vars('target' => 'slime')
star_tag = tag_node('[foo bar="*target"]', 'foo')
check.call('*target value attr marker split',
           KagTjsBridge.marker_ref(star_tag[2]['bar']), ['*', 'target'])
check.call('*target value-position attr eval -> slime',
           KagTjsBridge.process_node(star_tag, star_vars), 'slime')

# The same `*target` after an inline tag is a whole text-segment value marker.
inline_star_text = KagScenario.parse('[cm]*target').find { |n| n[0] == :text }
check.call('[cm]*target mid-line text marker eval -> slime',
           KagTjsBridge.process_node(inline_star_text, star_vars), 'slime')

# Conservative contrast: a line-anchored `*target` is a LABEL definition
# (control metadata), not a value expansion, and is never evaluated as TJS.
star_label = KagScenario.parse('*target').find { |n| n[0] == :label }
check.call('line *target parses as a label node', star_label && star_label[1], 'target')
label_result = KagTjsBridge.process_node(star_label, star_vars)
check.call('line *target label is a structured Residual',
           label_result.is_a?(KagTjsBridge::Residual), true)
check.call('label residual reason', label_result && label_result.reason, :label_definition)
check.call('label residual carries no evaluated value', label_result.value, nil)

# --- [eval exp="..."] ---------------------------------------------------------

eval_vars = fresh_vars
eval_assign = tag_node(%q{[eval exp="f.name = 'mage'"]}, 'eval')
eval_assign_result = KagTjsBridge.process_node(eval_assign, eval_vars)
check.call('[eval exp assignment] returns the assigned value', eval_assign_result, 'mage')
check.call('[eval exp assignment] writes through the f dictionary',
           eval_vars['f']['name'], 'mage')

eval_arith = tag_node('[eval exp="1 + 41"]', 'eval')
check.call('[eval exp="1 + 41"] -> 42',
           KagTjsBridge.process_node(eval_arith, fresh_vars), 42)

# --- f / sf / tf / mp root scopes resolve independently ----------------------

sv = fresh_vars
check.call('f.x from f dictionary', KagTjsBridge.eval_source('f.x', sv), 1)
check.call('f["x"] index access', KagTjsBridge.eval_source(%q{f["x"]}, sv), 1)
check.call('f.name member access', KagTjsBridge.eval_source('f.name', sv), 'hero')
check.call('sf.score from sf dictionary', KagTjsBridge.eval_source('sf.score', sv), 100)
check.call('tf.temp from tf dictionary', KagTjsBridge.eval_source('tf.temp', sv), true)
check.call('mp.arg from mp dictionary', KagTjsBridge.eval_source('mp.arg', sv), 'one')
check.call('f does not see sf-only score (independent scopes)',
           KagTjsBridge.eval_source('f.score', sv), nil)
check.call('sf does not see f-only x (independent scopes)',
           KagTjsBridge.eval_source('sf.x', sv), nil)

# --- arithmetic / comparison / logical / ternary ----------------------------

check.call('arithmetic 1 + 2 * 3', KagTjsBridge.eval_source('1 + 2 * 3', sv), 7)
check.call('comparison f.x >= 1', KagTjsBridge.eval_source('f.x >= 1', sv), true)
check.call('logical && across f/sf',
           KagTjsBridge.eval_source('f.x == 1 && sf.score > 50', sv), true)
check.call('ternary expression',
           KagTjsBridge.eval_source(%q{f.x == 1 ? "yes" : "no"}, sv), 'yes')

# --- unsupported / control forms: structured residual, never a crash --------
# NO jump/call/tag-builtin execution occurs: the bridge has no scenario runner
# or tag dispatch, it only returns residuals for these forms.

# Binding the jump label's inner name to a sentinel proves the bridge does NOT
# strip `*` and evaluate jump/call destinations as TJS variables.
jump_vars = fresh_vars('next' => 'should-not-eval')
jump_tag = tag_node('[jump target="*next"]', 'jump')
jump_result = KagTjsBridge.process_node(jump_tag, jump_vars)
check.call('jump tag returns a Residual (no jump execution)',
           jump_result.is_a?(KagTjsBridge::Residual), true)
check.call('jump residual reason is control_flow',
           jump_result && jump_result.reason, :control_flow)
check.call('jump residual form is the tag name', jump_result && jump_result.form, 'jump')
check.call('jump residual preserves the *next destination',
           jump_result.source.is_a?(Array) && jump_result.source[2]['target'], '*next')
check.call('jump residual value is nil', jump_result.value, nil)
check.call('jump destination was not evaluated as a variable',
           jump_result == 'should-not-eval', false)

call_tag = tag_node('[call storage="*sub"]', 'call')
call_result = KagTjsBridge.process_node(call_tag, fresh_vars)
check.call('call tag returns control_flow residual',
           call_result.is_a?(KagTjsBridge::Residual) && call_result.reason == :control_flow,
           true)
check.call('call residual form', call_result && call_result.form, 'call')

macro_tag = tag_node('[macro name="mymacro"]', 'macro')
macro_result = KagTjsBridge.process_node(macro_tag, fresh_vars)
check.call('macro definition returns a Residual',
           macro_result.is_a?(KagTjsBridge::Residual), true)
check.call('macro residual reason', macro_result && macro_result.reason, :macro)

bg_tag = tag_node('[bg storage="room.jpg"]', 'bg')
bg_result = KagTjsBridge.process_node(bg_tag, fresh_vars)
check.call('tag-builtin [bg] returns a Residual (not executed)',
           bg_result.is_a?(KagTjsBridge::Residual), true)
check.call('bg residual reason is tag_builtin', bg_result && bg_result.reason, :tag_builtin)
check.call('bg residual carries no value', bg_result.value, nil)

cm_tag = tag_node('[cm]', 'cm')
cm_result = KagTjsBridge.process_node(cm_tag, fresh_vars)
check.call('valueless [cm] tag residual',
           cm_result.is_a?(KagTjsBridge::Residual) && cm_result.reason == :tag_builtin,
           true)

# A `*label` in a destination attribute is a flow/file reference even on a
# non-jump/call tag: residual label_ref, never a TJS value expansion.
dest_tag = tag_node('[other target="*lbl"]', 'other')
dest_result = KagTjsBridge.process_node(dest_tag, fresh_vars)
check.call('non-jump * destination attr is label_ref residual',
           dest_result.is_a?(KagTjsBridge::Residual) && dest_result.reason == :label_ref,
           true)

# Markers embedded in prose (not a whole simple value ref) and `* bullet`
# narration are not inline-evaluated: nil result, no crash.
prose_text = KagScenario.parse('Hello &f.name; there').find { |n| n[0] == :text }
check.call('embedded-marker line is a text node', prose_text && prose_text[0], :text)
check.call('embedded & in prose is not inline-evaluated (nil)',
           KagTjsBridge.process_node(prose_text, fresh_vars), nil)

bullet_text = KagScenario.parse('* bullet narration').find { |n| n[0] == :text }
check.call('"* bullet" is prose text (not a label)', bullet_text && bullet_text[0], :text)
check.call('bullet prose is not evaluated',
           KagTjsBridge.process_node(bullet_text, fresh_vars), nil)

# --- invalid TJS: narrow recoverable failure, not a raw crash ----------------

fail_result = KagTjsBridge.try_eval('new Foo(1)', fresh_vars)
check.call('unsupported TJS construct returns a failure (no raise)',
           fail_result.is_a?(KagTjsBridge::ExpressionFailure), true)
check.call('failure is residual?', fail_result.residual?, true)
check.call('failure reason is expression_error', fail_result.reason, :expression_error)
check.call('failure error class is the narrow InterpreterError',
           fail_result.error_class.to_s.include?('InterpreterError'), true)
check.call('failure message preserves the narrow cause',
           fail_result.message.to_s.include?('new'), true)
check.call('failure value is nil', fail_result.value, nil)

# A malformed exp recovered by the tolerant parser surfaces as the same narrow
# recoverable failure through node processing, instead of crashing the check.
bad_eval = tag_node(%q{[eval exp="f.x =="]}, 'eval')
bad_result = KagTjsBridge.process_node(bad_eval, fresh_vars)
check.call('malformed exp via process_node is a recoverable failure',
           bad_result.is_a?(KagTjsBridge::ExpressionFailure), true)
check.call('malformed failure residual?', bad_result && bad_result.residual?, true)
check.call('malformed failure reason', bad_result && bad_result.reason, :expression_error)

bad_marker = KagTjsBridge.eval_value('&new Bar()', fresh_vars)
check.call('eval_value on a bad marker returns a failure (no raise)',
           bad_marker.is_a?(KagTjsBridge::ExpressionFailure), true)

# --- end-to-end: process a small mixed synthetic scenario -------------------

mixed_ks = <<~KS
  ; a synthetic mixed KAG/Tyrano scenario
  *start
  [if exp="f.x == 1"]
  [eval exp="1 + 1"]
  [jump target="*next"]
  [bg storage="room.jpg"]
  &f.name
  [foo bar="*target"]
KS
mixed_vars = fresh_vars('target' => 'slime')
mixed_nodes = KagScenario.parse(mixed_ks)
mixed_results = KagTjsBridge.process(mixed_nodes, mixed_vars)

check.call('process returns one aligned result per node',
           mixed_results.size, mixed_nodes.size)
check.call('mixed scenario evaluates the if condition true',
           mixed_results.include?(true), true)
check.call('mixed scenario evaluates [eval] arithmetic 2',
           mixed_results.include?(2), true)
check.call('mixed scenario evaluates &f.name -> hero',
           mixed_results.include?('hero'), true)
check.call('mixed scenario evaluates *target -> slime',
           mixed_results.include?('slime'), true)
check.call('mixed scenario has structured residuals (label/jump/bg)',
           mixed_results.any? { |r| r.is_a?(KagTjsBridge::Residual) }, true)
check.call('mixed valid scenario has no expression failures',
           mixed_results.none? { |r| r.is_a?(KagTjsBridge::ExpressionFailure) }, true)
check.call('mixed scenario comment yields nil', mixed_results.include?(nil), true)

# --- narrow residual logging was captured, not sent to $stderr ---------------

check.call('narrow residual log line emitted',
           log_io.string.include?('[KAG-TJS] unsupported expression form:'), true)
check.call('log records the jump control form', log_io.string.include?('jump'), true)

# --- result ------------------------------------------------------------------

if errors.empty?
  puts "ok: KAG->TJS2 expression bridge (#{assertion_count} assertions; " \
       "exp/&/*/[eval] extraction + eval, f/sf/tf/mp scopes, arithmetic/" \
       "compare, residual control forms, narrow error recovery, no KAG " \
       "control runner)"
  exit 0
else
  warn "#{errors.size} KAG-TJS bridge check(s) failed (#{assertion_count} assertions run)"
  exit 1
end
