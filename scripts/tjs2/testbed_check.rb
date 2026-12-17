#!/usr/bin/env ruby
# encoding: UTF-8
#
# Host-side check for the dependency-free TJS2 (.tjs) lexer, parser/AST and
# tiny tree-walk evaluator seed in scripts/tjs2/ -- the first isolated
# foundation for KiriKiri2/KAG3 support.
#
# It parses the bundled synthetic fixture (scripts/tjs2/fixtures/sample.tjs),
# asserts token/AST/eval facts, and exercises a few inline edge cases including
# tolerant recovery of krkr-specific / unknown input. It does NOT run a krkr
# runtime, bytecode or native code, and never evals TJS source with Ruby eval.
#
# Usage:
#   ruby scripts/tjs2/testbed_check.rb
# Exits 0 when every assertion passes; prints each mismatch and exits non-zero
# otherwise.

require_relative 'tjs_lexer'
require_relative 'tjs_parser'
require_relative 'tjs_interpreter'

FIXTURE = File.expand_path('fixtures/sample.tjs', __dir__)

errors = []
check = lambda do |label, got, want|
  if got != want
    errors << label
    warn "  FAIL #{label}"
    warn "    got:  #{got.inspect}"
    warn "    want: #{want.inspect}"
  end
end

# --- the bundled fixture must read/parse without raising --------------------
source =
  begin
    File.read(FIXTURE, encoding: 'UTF-8')
  rescue StandardError => e
    warn "  FAIL cannot read fixture: #{e.class}: #{e.message}"
    exit 1
  end

begin
  file_ast = TjsParser.parse_file(FIXTURE)
  ast, diagnostics = TjsParser.parse_with_diagnostics(source)
  tokens = TjsLexer.tokenize(source)
rescue StandardError => e
  warn "  FAIL fixture parse raised #{e.class}: #{e.message}"
  warn e.backtrace.first(8).map { |l| "    #{l}" }.join("\n")
  exit 1
end

check.call('parse_file returns a program', file_ast[0], :program)
check.call('fixture parses with no diagnostics', diagnostics, [])
check.call('program node', ast[0], :program)

body = ast[1]
check.call('top-level statement count', body.size, 9)

# Every top-level statement carries a valid positive 1-based line.
body.each do |stmt|
  ln = stmt.last
  check.call("stmt line #{ln.inspect} is a positive Integer",
             ln.is_a?(Integer) && ln >= 1, true)
end

# --- lexer: comments skipped, line tracking, keyword vs ident ----------------
# Lines 1-5 are comments/blank; the first real token is `var` on line 7. This
# proves // and /* */ comments (and blank lines) are skipped and newlines
# inside a block comment are counted.
check.call('first token (comments/blanks skipped, line 7)',
           tokens.first, [:keyword, 'var', 7])
check.call('no comment tokens emitted',
           tokens.none? { |k, _, _| k == :comment }, true)
check.call('minimum token line is 7', tokens.map(&:last).min, 7)

check.call('var keyword token', tokens.include?([:keyword, 'var', 7]), true)
check.call('function keyword token', tokens.include?([:keyword, 'function', 10]), true)
check.call('if keyword token', tokens.include?([:keyword, 'if', 15]), true)
check.call('else keyword token', tokens.include?([:keyword, 'else', 17]), true)
check.call('return keyword present',
           tokens.any? { |k, v, _| k == :keyword && v == 'return' }, true)

check.call('title is an ident', tokens.include?([:ident, 'title', 7]), true)
check.call('add is an ident', tokens.include?([:ident, 'add', 10]), true)
check.call('classify is an ident', tokens.include?([:ident, 'classify', 14]), true)

# --- lexer: strings and numbers ----------------------------------------------
check.call('single-quoted string decoded',
           tokens.include?([:string, 'sample', 7]), true)
check.call('double-quoted string decoded',
           tokens.include?([:string, 'pass', 16]), true)
check.call('fail string decoded',
           tokens.include?([:string, 'fail', 18]), true)

check.call('integer number lexed (40 @22)',
           tokens.include?([:number, 40, 22]), true)
check.call('comparison literal 60 @15',
           tokens.include?([:number, 60, 15]), true)
check.call('array literal number 10 @23',
           tokens.include?([:number, 10, 23]), true)

# float + hex via an inline snippet (also exercises 0x and decimal float).
num_tokens = TjsLexer.tokenize('var a = 3.14; var b = 0xFF; var c = 10;')
num_values = num_tokens.select { |k, _, _| k == :number }.map { |_, v, _| v }
check.call('float/hex/int number values', num_values, [3.14, 255, 10])
check.call('float token is a Float',
           num_tokens.find { |k, v, _| k == :number && v == 3.14 }[1].is_a?(Float), true)

# block comment spanning lines keeps post-comment line numbers.
bc = TjsLexer.tokenize("var a = 1; /* c\nc */ var b = 2;")
check.call('block comment line tracking',
           bc.select { |k, v, _| k == :keyword && v == 'var' }.map(&:last), [1, 2])

# --- AST: var / function / if / array / object / call / index ----------------
vars = body.select { |n| n[0] == :var }
check.call('var statement count', vars.size, 7)

functions = body.select { |n| n[0] == :function }
check.call('function count', functions.size, 2)

add_fn = functions.find { |n| n[1] == 'add' }
check.call('add function params/line', [add_fn[2], add_fn[4]], [%w[a b], 10])

classify_fn = functions.find { |n| n[1] == 'classify' }
check.call('classify function params/line', [classify_fn[2], classify_fn[4]], [['score'], 14])

# if/else inside classify: if (score >= 60) { return "pass"; } else { ... }
classify_body = classify_fn[3][1]
ifnode = classify_body.find { |s| s[0] == :if }
check.call('if node present', ifnode[0], :if)
check.call('if line', ifnode[4], 15)
check.call('if condition is score >= 60',
           [ifnode[1][0], ifnode[1][1], ifnode[1][2][1], ifnode[1][3][1]],
           [:binop, '>=', 'score', 60])

then_return = ifnode[2][1].find { |s| s[0] == :return }
else_return = ifnode[3][1].find { |s| s[0] == :return }
check.call('then branch returns "pass" @16',
           [then_return[1][1], then_return[2]], ['pass', 16])
check.call('else branch returns "fail" @18',
           [else_return[1][1], else_return[2]], ['fail', 18])

# var total = add(40, 2);  -- a call expression statement initializer.
total_var = vars.find { |n| n[1].any? { |name, _| name == 'total' } }
total_init = total_var[1].find { |name, _| name == 'total' }[1]
check.call('total init is call add(40,2)',
           [total_init[0], total_init[1], total_init[2].map { |a| a[1] }, total_init[3]],
           [:call, [:ref, 'add', 22], [40, 2], 22])

# var scores = [10, 20, 30];
scores_var = vars.find { |n| n[1].any? { |name, _| name == 'scores' } }
scores_init = scores_var[1].find { |name, _| name == 'scores' }[1]
check.call('scores array literal',
           [scores_init[0], scores_init[1].map { |e| e[1] }, scores_init[2]],
           [:array, [10, 20, 30], 23])

# var first = scores[0];  -- index expression.
first_var = vars.find { |n| n[1].any? { |name, _| name == 'first' } }
first_init = first_var[1].find { |name, _| name == 'first' }[1]
check.call('first init is scores[0] index',
           [first_init[0], first_init[1], first_init[2], first_init[3]],
           [:index, [:ref, 'scores', 24], [:literal, 0, 24], 24])

# var info = { name: "hero", level: total, passed: classify(total) };
info_var = vars.find { |n| n[1].any? { |name, _| name == 'info' } }
info_init = info_var[1].find { |name, _| name == 'info' }[1]
check.call('info object literal keys',
           [info_init[0], info_init[1].map(&:first), info_init[2]],
           [:object, %w[name level passed], 25])
passed_value = info_init[1].find { |k, _| k == 'passed' }[1]
check.call('object passed: value is classify(total) call',
           [passed_value[0], passed_value[1][0], passed_value[2][0][1]],
           [:call, :ref, 'total'])

# member access parses (inline): arr.length
member_ast = TjsParser.parse('var l = arr.length;')
member_init = member_ast[1][0][1][0][1]
check.call('member expression arr.length',
           [member_init[0], member_init[1], member_init[2]],
           [:member, [:ref, 'arr', 1], 'length'])

# --- evaluator seed over the parsed fixture AST ------------------------------
interp =
  begin
    TjsInterpreter.run(ast)
  rescue StandardError => e
    warn "  FAIL fixture eval raised #{e.class}: #{e.message}"
    warn e.backtrace.first(6).map { |l| "    #{l}" }.join("\n")
    exit 1
  end

check.call('eval title', interp.lookup('title'), 'sample')
check.call('eval max', interp.lookup('max'), 3)
check.call('eval add(40,2) total', interp.lookup('total'), 42)
check.call('eval scores array', interp.lookup('scores'), [10, 20, 30])
check.call('eval scores[0] first', interp.lookup('first'), 10)
check.call('eval result = 42 + 10 + 3', interp.lookup('result'), 55)

info = interp.lookup('info')
check.call('eval info is a Hash', info.is_a?(Hash), true)
check.call('eval info.name', info && info['name'], 'hero')
check.call('eval info.level', info && info['level'], 42)
# classify(42): 42 >= 60 is false -> else branch -> "fail".
check.call('eval info.passed (else branch)', info && info['passed'], 'fail')

# --- inline eval: precedence, both if branches, assignment/postfix ----------
inline = TjsParser.parse(<<~TJS)
  var v = 2 + 3 * 4;
  function grade(s) {
    if (s >= 60) { return 'pass'; } else { return 'fail'; }
  }
  var p = grade(80);
  var q = grade(10);
  var x = 10;
  x += 5;
  var y = x++;
  var z = x;
TJS
r = TjsInterpreter.run(inline)
check.call('eval arithmetic precedence 2+3*4', r.lookup('v'), 14)
check.call('eval if true branch grade(80)', r.lookup('p'), 'pass')
check.call('eval if false branch grade(10)', r.lookup('q'), 'fail')
check.call('eval compound += then postfix x++ old value',
           [r.lookup('y'), r.lookup('z')], [15, 16])

# --- loops fixture: while/for/break/continue + return propagation -----------
# Synthetic, network-free program in fixtures/loops.tjs exercising the loop
# control-flow execution that used to be a parse-only InterpreterError residual.
LOOP_FIXTURE = File.expand_path('fixtures/loops.tjs', __dir__)

loop_source =
  begin
    File.read(LOOP_FIXTURE, encoding: 'UTF-8')
  rescue StandardError => e
    warn "  FAIL cannot read loops fixture: #{e.class}: #{e.message}"
    exit 1
  end

begin
  loop_file_ast = TjsParser.parse_file(LOOP_FIXTURE)
  loop_ast, loop_diags = TjsParser.parse_with_diagnostics(loop_source)
  loop_tokens = TjsLexer.tokenize(loop_source)
  loop_interp = TjsInterpreter.run(loop_ast)
rescue StandardError => e
  warn "  FAIL loops fixture parse/eval raised #{e.class}: #{e.message}"
  warn e.backtrace.first(8).map { |l| "    #{l}" }.join("\n")
  exit 1
end

check.call('loops fixture parse_file returns a program', loop_file_ast[0], :program)
check.call('loops fixture parses with no diagnostics', loop_diags, [])
check.call('loops fixture token count', loop_tokens.size, 178)
check.call('loops fixture top-level statement kinds',
           loop_ast[1].map(&:first),
           [:var, :for, :var, :var, :while, :var, :for, :function,
            :var, :var, :var, :while])

# for(var i=0;i<10;i++) sum += i  -> 0+1+...+9 == 45.
check.call('loop for sum 0..9 == 45', loop_interp.lookup('sum'), 45)
# while (n < 5) { acc += n; n++; } -> 0+1+2+3+4 == 10.
check.call('while accumulates n=0..4 (acc)', loop_interp.lookup('acc'), 10)
# continue skips k==2 (update still runs), break stops at k==7: 0+1+3+4+5+6.
check.call('for break+continue skips 2 and stops at 7 (bc)',
           loop_interp.lookup('bc'), 19)
# return inside a loop must unwind the enclosing function, not be swallowed by
# the loop's break/continue rescue: findFirst() returns 40.
check.call('return inside loop unwinds enclosing function (found)',
           loop_interp.lookup('found'), 40)
# while + continue skips the evens: 1+3+5+7+9 == 25.
check.call('while continue skips evens (odds 1+3+5+7+9)',
           loop_interp.lookup('odds'), 25)

# --- tolerance: unknown lexer chars, recovery, krkr extensions ---------------
# Unknown character lexes as :unknown rather than raising.
unk = TjsLexer.tokenize('var x = 1 @ 2;')
check.call('unknown char lexed generically',
           unk.select { |k, _, _| k == :unknown }.map { |_, v, _| v }, ['@'])

# Unterminated block comment is consumed to EOF without raising.
begin
  unclosed = TjsLexer.tokenize('var a = 1; /* never closed')
  check.call('unclosed comment does not raise',
             unclosed.any? { |k, v, _| k == :keyword && v == 'var' }, true)
rescue StandardError => e
  check.call("unclosed comment raised #{e.class}", false, true)
end

# Parser recovery: a bad token records an error but parsing continues to the
# next statement after the terminating ';'.
rec_ast, rec_diags = TjsParser.parse_with_diagnostics('var x = 1 @ 2; var after = 9;')
check.call('recovery records an error', rec_diags.any? { |lvl, _, _| lvl == :error }, true)
rec_vars = rec_ast[1].select { |n| n[0] == :var }
after_var = rec_vars.find { |n| n[1].any? { |name, _| name == 'after' } }
check.call('parsing continues after recovered token', after_var.nil?, false)
if after_var
  after_init = after_var[1].find { |name, _| name == 'after' }[1]
  check.call('statement after recovery parsed', after_init[1], 9)
end

# TJS2 Dictionary literal %[...] is skipped generically (residual) and a krkr
# builtin call (KAGParser.loadScenario) is ordinary member/call syntax: parsed,
# not evaluated. Surrounding statements all survive.
krkr_src = <<~TJS
  var before = 1;
  var d = %[a: 1, b: 2];
  KAGParser.loadScenario("x.ks");
  var after2 = 42;
TJS
krkr_ast, krkr_diags = TjsParser.parse_with_diagnostics(krkr_src)
check.call('krkr snippet parses without raising', krkr_ast[0], :program)
check.call('dictionary records residual diagnostic',
           krkr_diags.any? { |lvl, msg, _| lvl == :residual && msg.include?('dictionary') }, true)
check.call('krkr snippet statement kinds',
           krkr_ast[1].map(&:first), [:var, :var, :expr_stmt, :var])

d_var = krkr_ast[1].find { |s| s[0] == :var && s[1][0][0] == 'd' }
check.call('dictionary init is an unknown_expr skip',
           d_var[1][0][1][0..1], [:unknown_expr, 'tjs-dictionary'])

call_stmt = krkr_ast[1].find { |s| s[0] == :expr_stmt && s[1][0] == :call }
check.call('KAGParser.loadScenario parses as member call',
           [call_stmt[1][1][0], call_stmt[1][1][1], call_stmt[1][1][2],
            call_stmt[1][2][0][1]],
           [:member, [:ref, 'KAGParser', 3], 'loadScenario', 'x.ks'])

after2_var = krkr_ast[1].find { |s| s[0] == :var && s[1][0][0] == 'after2' }
check.call('statement after krkr block parsed',
           after2_var[1][0][1][1], 42)

# --- residual: new/classes and Dictionary execution stay structured errors --
# These parse (and Dictionary records a residual diagnostic), but the seed does
# not execute them: evaluation must raise InterpreterError, not crash with an
# unrelated exception. Loops/break/continue are no longer in this residual set.
begin
  TjsInterpreter.run(TjsParser.parse('var o = new Foo(1);'))
  check.call('new expression raises InterpreterError', :no_raise, :raised)
rescue TjsInterpreter::InterpreterError => e
  check.call('new expression raises InterpreterError',
             e.message.include?('new'), true)
rescue StandardError => e
  check.call("new expression raised #{e.class} (want InterpreterError)",
             e.class, TjsInterpreter::InterpreterError)
end

begin
  TjsInterpreter.run(TjsParser.parse('var d = %[a: 1];'))
  check.call('dictionary residual raises InterpreterError', :no_raise, :raised)
rescue TjsInterpreter::InterpreterError => e
  check.call('dictionary residual raises InterpreterError',
             e.message.include?('unknown_expr') || e.message.include?('recovered'),
             true)
rescue StandardError => e
  check.call("dictionary residual raised #{e.class} (want InterpreterError)",
             e.class, TjsInterpreter::InterpreterError)
end

# --- result ------------------------------------------------------------------
if errors.empty?
  puts "ok: TJS2 lexer/parser + tiny eval (#{tokens.size} fixture tokens, " \
       "#{body.size} stmts; comments, strings/numbers, AST, eval, recovery/tolerance)"
  exit 0
else
  warn "#{errors.size} TJS2 check(s) failed"
  exit 1
end
