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
check.call('add function params/line', [add_fn[2], add_fn[4]], [[['a', nil], ['b', nil]], 10])

classify_fn = functions.find { |n| n[1] == 'classify' }
check.call('classify function params/line', [classify_fn[2], classify_fn[4]], [[['score', nil]], 14])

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

# --- expressions fixture: Dictionary %[], ?:, ??, ?., ** ---------------------
# Synthetic, network-free program in fixtures/expr.tjs exercising the common
# expression slice that used to be parse-only / an InterpreterError residual.
EXPR_FIXTURE = File.expand_path('fixtures/expr.tjs', __dir__)

expr_source =
  begin
    File.read(EXPR_FIXTURE, encoding: 'UTF-8')
  rescue StandardError => e
    warn "  FAIL cannot read expr fixture: #{e.class}: #{e.message}"
    exit 1
  end

begin
  expr_file_ast = TjsParser.parse_file(EXPR_FIXTURE)
  expr_ast, expr_diags = TjsParser.parse_with_diagnostics(expr_source)
  expr_tokens = TjsLexer.tokenize(expr_source)
  expr_interp = TjsInterpreter.run(expr_ast)
rescue StandardError => e
  warn "  FAIL expr fixture parse/eval raised #{e.class}: #{e.message}"
  warn e.backtrace.first(8).map { |l| "    #{l}" }.join("\n")
  exit 1
end

check.call('expr fixture parse_file returns a program', expr_file_ast[0], :program)
check.call('expr fixture parses with no diagnostics', expr_diags, [])
check.call('expr fixture lexes to tokens', expr_tokens.size > 0, true)

# Dictionary construction + index/member read/write + insertion order.
check.call('expr dict index get d["name"]', expr_interp.lookup('getName'), 'kiri')
check.call('expr dict member get d.level', expr_interp.lookup('getLevel'), 5)
check.call('expr dict index set updates level', expr_interp.lookup('afterLevel'), 7)
check.call('expr dict index set adds newKey', expr_interp.lookup('afterNew'), 9)
check.call('expr dict member set adds added', expr_interp.lookup('afterAdded'), 'yep')
check.call('expr dict ordered readout',
           expr_interp.lookup('orderReadout'), ['kiri', 7, 9, 'yep'])
expr_d = expr_interp.lookup('d')
check.call('expr dict evaluates to a Hash', expr_d.is_a?(Hash), true)
check.call('expr dict preserves insertion keys',
           expr_d.keys, ['name', 'level', 'newKey', 'added'])
check.call('expr empty dictionary %[] is {}', expr_interp.lookup('emptyDict'), {})

# Ternary ?:.
check.call('expr ternary true branch', expr_interp.lookup('tYes'), 'yes')
check.call('expr ternary false branch', expr_interp.lookup('tNo'), 'no')
check.call('expr ternary comparison condition', expr_interp.lookup('tCmp'), 10)
check.call('expr ternary inside function', expr_interp.lookup('tMax'), 9)

# Nullish coalescing ?? (only null/undefined) vs logical OR ||.
check.call('expr ?? null falls back', expr_interp.lookup('nNull'), 'fb')
check.call('expr ?? undefined falls back', expr_interp.lookup('nUndef'), 'fb2')
check.call('expr ?? keeps 0 (not nullish)', expr_interp.lookup('nZero'), 0)
check.call('expr ?? keeps empty string', expr_interp.lookup('nEmpty'), '')
check.call('expr ?? keeps false', expr_interp.lookup('nFalse'), false)
check.call('expr || treats 0 as falsy', expr_interp.lookup('orZero'), 'orFb')
check.call('expr || null falls back', expr_interp.lookup('orNull'), 'orNull')

# Optional chaining ?. short-circuits null/undefined receivers to undefined.
check.call('expr ?. member on null is undefined', expr_interp.lookup('oMember'), nil)
check.call('expr ?. index on null is undefined', expr_interp.lookup('oIndex'), nil)
check.call('expr ?. call on null is undefined (no raise)', expr_interp.lookup('oCall'), nil)
check.call('expr ?. member on present receiver', expr_interp.lookup('oPresent'), 5)
check.call('expr ?. call on a real function', expr_interp.lookup('oRealCall'), 'hi')
check.call('expr ?. computed index on array', expr_interp.lookup('oArr'), 20)

# Exponentiation ** (right-associative, tighter than * / +).
check.call('expr ** 2 ** 3', expr_interp.lookup('e1'), 8)
check.call('expr ** 3 ** 2', expr_interp.lookup('e2'), 9)
check.call('expr ** binds tighter than +', expr_interp.lookup('e3'), 9)
check.call('expr ** binds tighter than *', expr_interp.lookup('e4'), 16)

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

# TJS2 ordered Dictionary literal %[k, v, ...] now parses (and evaluates; see
# the expr fixture below), while a krkr builtin call (KAGParser.loadScenario) is
# ordinary member/call syntax: parsed here, and only a structured
# InterpreterError if actually evaluated (the seed provides no krkr builtins).
# Surrounding statements all survive.
krkr_src = <<~TJS
  var before = 1;
  var d = %["a", 1, "b", 2];
  KAGParser.loadScenario("x.ks");
  var after2 = 42;
TJS
krkr_ast, krkr_diags = TjsParser.parse_with_diagnostics(krkr_src)
check.call('krkr snippet parses without raising', krkr_ast[0], :program)
check.call('dictionary + krkr snippet parses with no diagnostics', krkr_diags, [])
check.call('krkr snippet statement kinds',
           krkr_ast[1].map(&:first), [:var, :var, :expr_stmt, :var])

d_var = krkr_ast[1].find { |s| s[0] == :var && s[1][0][0] == 'd' }
d_init = d_var[1][0][1]
check.call('dictionary init is a :dictionary node', d_init[0], :dictionary)
check.call('dictionary pair count', d_init[1].size, 2)
check.call('dictionary pair key/value AST',
           d_init[1].map { |k, v| [k[0], k[1], v[0], v[1]] },
           [[:literal, 'a', :literal, 1], [:literal, 'b', :literal, 2]])

call_stmt = krkr_ast[1].find { |s| s[0] == :expr_stmt && s[1][0] == :call }
check.call('KAGParser.loadScenario parses as member call',
           [call_stmt[1][1][0], call_stmt[1][1][1], call_stmt[1][1][2],
            call_stmt[1][2][0][1]],
           [:member, [:ref, 'KAGParser', 3], 'loadScenario', 'x.ks'])

after2_var = krkr_ast[1].find { |s| s[0] == :var && s[1][0][0] == 'after2' }
check.call('statement after krkr block parsed',
           after2_var[1][0][1][1], 42)

# --- residual: new/classes stay a structured InterpreterError ----------------
# `new`/classes are now implemented (see below); `new` on an unknown class
# returns nil without raising. Classes/prototypes/property accessors, krkr
# builtins are parsed but not executed: evaluation must raise the narrow
# InterpreterError, not crash with an unrelated exception. Dictionary %[] and
# the common expression operators are now implemented (see fixtures/expr.tjs).
begin
  unknown_new_interp = TjsInterpreter.run(TjsParser.parse('var o = new UnknownCls(1);'))
  check.call('new on unknown class returns nil', unknown_new_interp.lookup('o'), nil)
rescue StandardError => e
  check.call("new on unknown class raised #{e.class}", false, true)
end

# Dictionary %[] is implemented: a small inline construction + read/write
# evaluates to an ordered Hash rather than raising. Comprehensive coverage is
# in fixtures/expr.tjs and the expr section above.
dict_src = <<~TJS
  var d = %["k", 7, "n", 2];
  var a = d["k"];
  var b = d.k;
  d["k"] = 8;
  d.extra = "x";
TJS
dict_run = TjsInterpreter.run(TjsParser.parse(dict_src))
check.call('inline dictionary index get', dict_run.lookup('a'), 7)
check.call('inline dictionary member get', dict_run.lookup('b'), 7)
check.call('inline dictionary index set', dict_run.lookup('d')['k'], 8)
check.call('inline dictionary member set adds key', dict_run.lookup('d')['extra'], 'x')
check.call('inline dictionary preserves order',
           dict_run.lookup('d').keys, ['k', 'n', 'extra'])

# --- iteration/enumeration fixture: for...in over ordered Dictionary/Object ---
# Synthetic, network-free program in fixtures/iter.tjs exercising for...in
# enumeration over ordered Dictionary/Object (and Array indices), break/continue,
# return propagation, empty-object iteration, and the `in` membership operator.
ITER_FIXTURE = File.expand_path('fixtures/iter.tjs', __dir__)

iter_source =
  begin
    File.read(ITER_FIXTURE, encoding: 'UTF-8')
  rescue StandardError => e
    warn "  FAIL cannot read iter fixture: #{e.class}: #{e.message}"
    exit 1
  end

begin
  iter_file_ast = TjsParser.parse_file(ITER_FIXTURE)
  iter_ast, iter_diags = TjsParser.parse_with_diagnostics(iter_source)
  iter_tokens = TjsLexer.tokenize(iter_source)
  iter_interp = TjsInterpreter.run(iter_ast)
rescue StandardError => e
  warn "  FAIL iter fixture parse/eval raised #{e.class}: #{e.message}"
  warn e.backtrace.first(8).map { |l| "    #{l}" }.join("\n")
  exit 1
end

check.call('iter fixture parse_file returns a program', iter_file_ast[0], :program)
check.call('iter fixture parses with no diagnostics', iter_diags, [])
check.call('iter fixture lexes to tokens', iter_tokens.size > 0, true)
check.call('iter fixture top-level statement kinds',
           iter_ast[1].map(&:first),
           [:var, :var, :var, :for_in, :var, :var, :for_in, :var, :for_of,
            :var, :for_in, :function, :var, :var, :var, :var, :for_in, :var,
            :var, :var, :var, :var])

check.call('iter for-in keys order', iter_interp.lookup('keys'), ['a', 'b', 'c'])
check.call('iter for-in values order', iter_interp.lookup('vals'), [1, 2, 3])
check.call('iter for-in over Array yields indices', iter_interp.lookup('idxs'), [0, 1, 2])
check.call('iter for-of over Array yields values', iter_interp.lookup('ofVals'), [10, 20, 30])
check.call('iter for-in break+continue acc', iter_interp.lookup('acc'), 1)
check.call('iter for-in return unwinds function', iter_interp.lookup('found'), 'b')
check.call('iter for-in empty object ran', iter_interp.lookup('emptyRan'), false)
check.call('iter for-in empty object keys', iter_interp.lookup('ek'), [])
check.call('iter `in` membership on Dictionary', iter_interp.lookup('hasA'), true)
check.call('iter `in` non-membership on Dictionary', iter_interp.lookup('hasZ'), false)
check.call('iter `in` index in Array', iter_interp.lookup('idxIn'), true)
check.call('iter `in` out-of-range index', iter_interp.lookup('oob'), false)
check.call('iter `in` on null is false', iter_interp.lookup('notInNull'), false)

# for-in on a null receiver raises a structured InterpreterError (not a crash).
begin
  null_in_ast = TjsParser.parse('for (var k in null) { var x = 1; }')
  TjsInterpreter.run(null_in_ast)
  check.call('for-in on null raises InterpreterError', false, true)
rescue TjsInterpreter::InterpreterError
  check.call('for-in on null raises InterpreterError', true, true)
rescue StandardError => e
  check.call("for-in on null raised #{e.class}", false, true)
end

# for...of is now modelled: parses to a for_of node with no diagnostics (no run).
of_src = 'for (var v of arr) { var x = v; }'
of_ast, of_diags = TjsParser.parse_with_diagnostics(of_src)
check.call('for...of parses with no diagnostics', of_diags, [])
check.call('for...of parses to a for_of node',
           of_ast[1].any? { |n| n[0] == :for_of }, true)

# for-of on a null receiver raises a structured InterpreterError (not a crash).
begin
  null_of_ast = TjsParser.parse('for (var v of null) { var x = 1; }')
  TjsInterpreter.run(null_of_ast)
  check.call('for-of on null raises InterpreterError', false, true)
rescue TjsInterpreter::InterpreterError
  check.call('for-of on null raises InterpreterError', true, true)
rescue StandardError => e
  check.call("for-of on null raised #{e.class}", false, true)
end

# --- colon-separated Dictionary literal + void/property/&/* residuals ---------
colon_src = '%[ "a": 1, "b": 2 ]'
colon_ast, colon_diags = TjsParser.parse_with_diagnostics(colon_src)
check.call('colon dict parses with no diagnostics', colon_diags, [])
check.call('colon dict evaluates to ordered Hash',
           TjsInterpreter.run(TjsParser.parse(colon_src + '; var __d = ' + colon_src)).lookup('__d'),
           { 'a' => 1, 'b' => 2 })

void_src = 'var vv = void;'
void_ast, void_diags = TjsParser.parse_with_diagnostics(void_src)
check.call('void standalone parses with no diagnostics', void_diags, [])
vv_interp = TjsInterpreter.run(void_ast)
check.call('void standalone evaluates to nil', vv_interp.lookup('vv'), nil)

prop_src = 'property foo { getter { return 1; } }'
prop_ast, prop_diags = TjsParser.parse_with_diagnostics(prop_src)
check.call('property parses with no diagnostics', prop_diags, [])
check.call('property parses to a property node',
           prop_ast[1].any? { |n| n[0] == :property }, true)

# & and * parse as unary nodes but raise a structured InterpreterError at eval.
amp_src = 'var __r = &x;'
amp_ast = TjsParser.parse(amp_src)
check.call('address-of parses to a unary node',
           amp_ast[1][0][1][0][1][0], :unary)
begin
  amp_interp = TjsInterpreter.run(amp_ast)
  check.call('address-of evaluates without raising', true, true)
rescue StandardError => e
  check.call("address-of raised #{e.class}", false, true)
end

# --- regex literal (parsed; residual at eval) -------------------------------
rx_src = '"abcdef".replace(/cd/, "ab");'
rx_ast, rx_diags = TjsParser.parse_with_diagnostics(rx_src)
check.call('regex literal parses with no diagnostics', rx_diags, [])
check.call('regex literal tokenizes as :regex',
           TjsLexer.tokenize(rx_src).any? { |t| t[0] == :regex && t[1] == 'cd' }, true)
begin
  TjsInterpreter.run(rx_ast)
  check.call('regex literal raises InterpreterError', false, true)
rescue TjsInterpreter::InterpreterError
  check.call('regex literal raises InterpreterError', true, true)
rescue StandardError => e
  check.call("regex literal raised #{e.class}", false, true)
end

# --- empty arguments / parameters (void) ------------------------------------
ea_src = 'function ea(a, b) { return a === void && b == 5; } var ea_r = !ea(, 5);'
ea_ast, ea_diags = TjsParser.parse_with_diagnostics(ea_src)
check.call('empty arg parses with no diagnostics', ea_diags, [])
ea_interp = TjsInterpreter.run(ea_ast)
check.call('empty arg evaluates to void (not failed)', ea_interp.lookup('ea_r'), false)

# --- krkr builtins (Debug, Scripts, Dictionary methods) ----------------------
bi_src = <<~TJS
  var bi_d = %["a", 1, "b", 2];
  var bi_c = bi_d.count();
  bi_d.remove("a");
  var bi_hasA = "a" in bi_d;
  var bi_d2 = %["c", 3];
  bi_d.assign(bi_d2);
  var bi_hasC = "c" in bi_d;
  var bi_cval = bi_d["c"];
  bi_d.clear();
  var bi_empty = bi_d.count();
TJS
bi_ast, bi_diags = TjsParser.parse_with_diagnostics(bi_src)
check.call('builtins parse with no diagnostics', bi_diags, [])
bi_interp = TjsInterpreter.run(bi_ast)
check.call('Dictionary count', bi_interp.lookup('bi_c'), 2)
check.call('Dictionary remove', bi_interp.lookup('bi_hasA'), false)
check.call('Dictionary assign', bi_interp.lookup('bi_hasC'), true)
check.call('Dictionary assign value', bi_interp.lookup('bi_cval'), 3)
check.call('Dictionary clear', bi_interp.lookup('bi_empty'), 0)

begin
  TjsInterpreter.run(TjsParser.parse('Scripts.execStorage("x.tjs");'))
  check.call('Scripts.execStorage raises', false, true)
rescue TjsInterpreter::InterpreterError
  check.call('Scripts.execStorage raises', true, true)
rescue StandardError => e
  check.call("Scripts.execStorage raised #{e.class}", false, true)
end

# --- do-while and switch -----------------------------------------------------
dw_src = 'var dw_x = 0; do { dw_x++; } while (dw_x < 3);'
dw_ast, dw_diags = TjsParser.parse_with_diagnostics(dw_src)
check.call('do-while parses with no diagnostics', dw_diags, [])
dw_interp = TjsInterpreter.run(dw_ast)
check.call('do-while runs body then checks condition', dw_interp.lookup('dw_x'), 3)

sw_src = 'var sw_r = ""; var sw_v = 2; switch (sw_v) { case 1: sw_r += "a"; case 2: sw_r += "b"; case 3: sw_r += "c"; break; default: sw_r += "d"; }'
sw_ast, sw_diags = TjsParser.parse_with_diagnostics(sw_src)
check.call('switch parses with no diagnostics', sw_diags, [])
sw_interp = TjsInterpreter.run(sw_ast)
check.call('switch fall-through collects bc', sw_interp.lookup('sw_r'), "bc")

sw2_src = 'var sw2_r = ""; var sw2_v = 99; switch (sw2_v) { case 1: sw2_r = "a"; break; default: sw2_r = "d"; }'
sw2_interp = TjsInterpreter.run(TjsParser.parse(sw2_src))
check.call('switch default branch', sw2_interp.lookup('sw2_r'), "d")

# --- instanceof inheritance + incontextof function -------------------------
inst_src = <<~'TJS'
class BaseI { function BaseI() { } }
class DerivedI extends BaseI { function DerivedI() { super.BaseI(); } }
var di = new DerivedI();
var inst_d = di instanceof "DerivedI";
var inst_b = di instanceof "BaseI";
var inst_o = di instanceof "Object";
var inst_n = di instanceof "Number";
function fctx() { return this.v; }
var octx = %["v", 7];
var gctx = fctx incontextof octx;
var rctx = gctx();
TJS
inst_ast, inst_diags = TjsParser.parse_with_diagnostics(inst_src)
check.call('instanceof/incontextof parses with no diagnostics', inst_diags, [])
inst_interp = TjsInterpreter.run(inst_ast)
check.call('instanceof derived', inst_interp.lookup('inst_d'), true)
check.call('instanceof base', inst_interp.lookup('inst_b'), true)
check.call('instanceof Object', inst_interp.lookup('inst_o'), true)
check.call('instanceof Number false', inst_interp.lookup('inst_n'), false)
check.call('incontextof binds function this', inst_interp.lookup('rctx'), 7)

# --- result ------------------------------------------------------------------
if errors.empty?
  puts "ok: TJS2 lexer/parser + tiny eval (#{tokens.size} fixture tokens, " \
       "#{body.size} stmts, #{assertion_count} assertions; comments, " \
       "strings/numbers, AST, eval, loops, dictionary/operators, recovery)"
  exit 0
else
  warn "#{errors.size} TJS2 check(s) failed (#{assertion_count} assertions run)"
  exit 1
end
