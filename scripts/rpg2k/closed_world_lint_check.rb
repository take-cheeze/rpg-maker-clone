#!/usr/bin/env ruby
# frozen_string_literal: true
# Self-test for scripts/rpg2k/closed_world_lint.rb: every cop fires on its
# construct, the look-alikes it must ignore stay quiet, and an allow comment
# needs a known cop and a reason.

require_relative 'closed_world_lint'

failures = []
check = lambda do |what, condition|
  puts "  #{condition ? 'ok  ' : 'FAIL'} #{what}"
  failures << what unless condition
end

lint = ->(src) { lint_file('fixture.rb', source: src) }
cops = ->(src) { lint.call(src)[0].map(&:cop) }

{
  'Dynamic/MethodMissing' => ["def method_missing(n, *a); end", "def respond_to_missing?(n, p = false); end"],
  'Dynamic/Send' => ['obj.send(name)', 'obj.public_send(field, 1)', 'obj.__send__(m)'],
  'Dynamic/ConstReflection' => ['Foo.const_get(sym)', 'Foo.const_set(:X, 1)', 'def self.const_missing(n); end'],
  'Dynamic/IvarReflection' => ['o.instance_variable_get(:@a)', 'o.instance_variable_set(:@a, 1)'],
  'Dynamic/MethodDefinition' => ['define_method(:x) { }', 'alias_method :a, :b', 'alias a b', 'undef x'],
  'Dynamic/Eval' => ['eval(src)', 'Kernel.eval(src)', 'obj.instance_eval { }', 'Foo.class_eval { }', 'obj.method(:x)', 'binding'],
  'Dynamic/Extend' => ['obj.extend(Mod)'],
  'Dynamic/RescueModifier' => ['x = (a.b rescue nil)'],
  'Dynamic/CoreReopen' => ["class Array\n  def x; end\nend", "class Object\n  include RGSS\nend", 'module Kernel; end']
}.each do |cop, sources|
  sources.each { |src| check.call("#{cop} flags `#{src}`", cops.call(src).include?(cop)) }
end

[
  'obj.send(:fixed)', 'MV::JS.eval(src)', 'JS.eval(src)', 'extend Mod', 'self.extend(Mod)', 'method = 1', 'x.method',
  'class RPG2k::Array; end', 'class Mine < Array; end', 'class RGSS; end',
  "begin\n  a.b\nrescue StandardError\n  nil\nend"
].each { |src| check.call("`#{src.lines.first.strip}` is not flagged", cops.call(src).empty?) }

check.call('an allow comment with a reason suppresses the next line',
           cops.call("# rpg2k-lint:allow Dynamic/Send -- field names come from the LCF schema\no.send(f)").empty?)
check.call('a trailing allow comment suppresses its own line',
           cops.call('o.send(f) # rpg2k-lint:allow Dynamic/Send -- data-driven').empty?)
check.call('an allow comment only covers the cop it names',
           cops.call('o.send(f) # rpg2k-lint:allow Dynamic/Eval -- wrong cop') == ['Dynamic/Send'])
check.call('an allow comment without a reason is rejected',
           !lint.call('o.send(f) # rpg2k-lint:allow Dynamic/Send').last.empty?)
check.call('an allow comment naming an unknown cop is rejected',
           !lint.call('o.send(f) # rpg2k-lint:allow Dynamic/Nope -- x').last.empty?)

duplicate_globals = global_reassignment_offences('$state' => [['a.rb', 1, '$state = 1', false], ['b.rb', 2, '$state = 2', false]])
single_global = global_reassignment_offences('$once' => [['a.rb', 1, '$once = 1', false]])
repeatable_global = global_reassignment_offences('$looped' => [['a.rb', 1, '$looped = 1', true]])
check.call('global writes at multiple closed-world sites are rejected',
           duplicate_globals.size == 2 && duplicate_globals.all? { |o| o.cop == 'Dynamic/GlobalVariableReassignment' })
check.call('one global write site is not a reassignment', single_global.empty?)
check.call('a single global write in a repeatable context is rejected', repeatable_global.size == 1)
check.call('plain, ||=, &&= and operator global writes are collected',
           lint.call("$plain = 1\n$or ||= 2\n$and &&= 3\n$operator += 4")[2].size == 4)
check.call('global variables in multiple assignment are collected', lint.call('$left, $right = 1, 2')[2].size == 2)
check.call('writes in methods and blocks are marked repeatable',
           lint.call("def update_probe\n  $method_write = 1\nend\n[1].each { $block_write = 1 }")[2].all?(&:last))


# CONSTANT_ONCE: Dynamic/ConstantReassignment.
const_cops = lambda do |src|
  writes = []
  offences, = lint_file('fixture.rb', source: src, constant_writes: writes)
  offences.map(&:cop) + constant_reassignment_offences(writes).map(&:cop)
end
reassign = 'Dynamic/ConstantReassignment'
check.call('a constant written twice in one scope is rejected',
           const_cops.call("module M\n  X = 1\n  X = 2\nend").count(reassign) == 2)
check.call('a constant written in a reopened body is rejected',
           const_cops.call("module M\n  X = 1\nend\nmodule M\n  X = 2\nend").count(reassign) == 2)
check.call('a path write to a constant defined in its body is rejected',
           const_cops.call("module M\n  X = 1\nend\nM::X = 2").count(reassign) == 2)
# A write inside a def is already a syntax error (dynamic constant assignment).
check.call('a constant written in a block or loop is rejected',
           ["[1].each { X = 1 }", "while c\n  X = 1\nend", "loop do\n  X = 1\nend"].all? { |src| const_cops.call(src) == [reassign] })
check.call('a constant written under a condition or a rescue is rejected',
           ["X = 1 if c", "c ? (X = 1) : nil", "case c\nwhen 1 then X = 1\nend", "c && (X = 1)",
            "begin\n  X = 1\nrescue StandardError\n  nil\nend", "if c\n  class K\n    X = 1\n  end\nend"]
             .all? { |src| const_cops.call(src) == [reassign] })
check.call('a begin with no rescue and a value with a condition are not conditional writes',
           const_cops.call("begin\n  X = 1\nend\nY = c ? 1 : 2").empty?)
check.call('||=, &&= and operator writes to a constant are rejected',
           ['X ||= 1', 'X &&= 1', 'X += 1', 'M::X ||= 1'].all? { |src| const_cops.call(src).include?(reassign) })
check.call('constants in multiple assignment are collected',
           const_cops.call("A, B = 1, 2\nA = 3").count(reassign) == 2)
check.call('the same name in different scopes is not a reassignment',
           const_cops.call("module M\n  X = 1\nend\nmodule N\n  X = 2\nend\nX = 3").empty?)
check.call('one constant write site in a class body is not a reassignment',
           const_cops.call("class C\n  X = [1, 2].freeze\n  Y = X.size\nend").empty?)
check.call('an allow comment covers a constant write',
           const_cops.call("X = 1\n# rpg2k-lint:allow Dynamic/ConstantReassignment -- reset by the test harness\nX = 2").empty?)
if failures.empty?
  puts 'rpg2k closed-world lint check: PASS'
else
  warn "rpg2k closed-world lint check: #{failures.size} failure(s)"
  exit 1
end
