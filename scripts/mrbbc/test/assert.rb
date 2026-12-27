# frozen_string_literal: true

# The assertions of mruby's test/assert.rb for a gem test lowered by mrbbc (scripts/mrbbc/gem_test.rb): the same
# results (a failed assertion fails its enclosing `assert` and the block goes on; a raise ends it as a crash; `skip`
# skips it), written without the dynamic sends and singleton aliases a closed world cannot lower.

$mt_ok = 0
$mt_ko = 0
$mt_crash = 0
$mt_skip = 0
$mt_warn = 0
$mt_any_fail = false
# one frame per open `assert`: [name, failures, assertion count]
$mt_frames = []
$mt_report = []

def mt_reset
  $mt_ok = 0
  $mt_ko = 0
  $mt_crash = 0
  $mt_skip = 0
  $mt_warn = 0
  $mt_frames.clear
  $mt_report.clear
end

class MRubyTestSkip < NotImplementedError; end

def skip(cause = '')
  raise MRubyTestSkip, cause
end

def assert(name = 'assert', _iso = '')
  frame = [name, [], 0]
  $mt_frames.push(frame)
  outcome = nil
  begin
    yield
  rescue MRubyTestSkip => e
    outcome = "Skip: #{name} => #{e.message}"
  rescue Exception => e # rubocop:disable Lint/RescueException -- a crash of any kind is the test's result
    outcome = "#{e.class}: #{name} => #{e.message}"
    frame[1] << outcome
  ensure
    $mt_frames.pop
  end
  parent = $mt_frames.last
  if parent
    # a nested assert is one assertion of its parent
    parent[2] += 1
    frame[1].each { |f| parent[1] << "#{name} / #{f}" }
    return nil
  end
  if outcome && outcome.start_with?('Skip: ')
    $mt_skip += 1
    $mt_report << outcome
  elsif !frame[1].empty?
    if outcome
      $mt_crash += 1
    else
      $mt_ko += 1
    end
    $mt_report << "Fail: #{name}\n - #{frame[1].join("\n - ")}"
  elsif frame[2].zero?
    $mt_warn += 1
    $mt_report << "Warn: #{name} => no assertion"
  else
    $mt_ok += 1
  end
  nil
end

def assert_true(obj, msg = nil, diff = nil)
  frame = $mt_frames.last
  return obj unless frame

  frame[2] += 1
  frame[1] << [msg, diff || "Expected #{obj.inspect} to be true."].compact.join(': ') unless obj == true
  obj
end

def pass
  assert_true(true)
end

def flunk(msg = 'Epic Fail!', diff = '')
  assert_true(false, msg, diff)
end

def assert_false(obj, msg = nil, diff = nil)
  diff ||= "Expected #{obj.inspect} to be false." unless obj == false
  assert_true(!obj, msg, diff)
end

def assert_equal(exp, act_or_msg = nil, msg = nil)
  if block_given?
    msg = act_or_msg
    act = yield
  else
    act = act_or_msg
  end
  ret = exp == act
  assert_true(ret, msg, ret ? nil : "Expected: #{exp.inspect}, Actual: #{act.inspect}")
end

def assert_not_equal(exp, act_or_msg = nil, msg = nil)
  if block_given?
    msg = act_or_msg
    act = yield
  else
    act = act_or_msg
  end
  ret = exp == act
  assert_true(!ret, msg, ret ? "Expected #{act.inspect} to not be equal to #{exp.inspect}." : nil)
end

def assert_same(exp, act, msg = nil)
  ret = exp.equal?(act)
  assert_true(ret, msg, ret ? nil : "Expected #{act.inspect} to be the same as #{exp.inspect}.")
end

def assert_not_same(exp, act, msg = nil)
  ret = !exp.equal?(act)
  assert_true(ret, msg, ret ? nil : "Expected #{act.inspect} to not be the same as #{exp.inspect}.")
end

def assert_nil(obj, msg = nil)
  ret = obj.nil?
  assert_true(ret, msg, ret ? nil : "Expected #{obj.inspect} to be nil.")
end

def assert_not_nil(obj, msg = nil)
  ret = !obj.nil?
  assert_true(ret, msg, ret ? nil : 'Expected nil to not be nil.')
end

def assert_include(collection, obj, msg = nil)
  ret = collection.include?(obj)
  assert_true(ret, msg, ret ? nil : "Expected #{collection.inspect} to include #{obj.inspect}.")
end

def assert_not_include(collection, obj, msg = nil)
  ret = !collection.include?(obj)
  assert_true(ret, msg, ret ? nil : "Expected #{collection.inspect} to not include #{obj.inspect}.")
end

def assert_kind_of(cls, obj, msg = nil)
  ret = obj.kind_of?(cls)
  assert_true(ret, msg, ret ? nil : "Expected #{obj.inspect} to be a kind of #{cls}, not #{obj.class}.")
end

def assert_float(exp, act, msg = nil)
  e = exp.to_f
  a = act.to_f
  ret = e.nan? ? a.nan? : (e == a || (e - a).abs <= 1e-10)
  assert_true(ret, msg, ret ? nil : "Expected #{act} to be #{exp}.")
end

def assert_raise(*exc)
  msg = exc.last.is_a?(String) ? exc.pop : nil
  exc = [StandardError] if exc.empty?
  begin
    yield
  rescue Exception => e # rubocop:disable Lint/RescueException -- matched against the expected classes below
    if exc.any? { |k| e.is_a?(k) }
      pass
      return e
    end
    flunk(msg, "#{exc.inspect} exception expected, not #{e.class}: #{e.message}")
    return nil
  end
  flunk(msg, "#{exc.inspect} expected but nothing was raised.")
  nil
end

def assert_nothing_raised(msg = nil)
  yield
  pass
rescue Exception => e # rubocop:disable Lint/RescueException -- any raise fails the assertion
  flunk(msg, "Exception raised: #{e.class}: #{e.message}")
end

# Prints the results (mruby's report format) and, with finish, ends the program: status 0 when nothing failed or crashed.
# Without finish (a combined multi-gem binary), records any failure and resets counters for the next gem.
def mt_report(gem, finish = true)
  $mt_report.each { |line| puts line }
  puts "#{gem} on mrbbc: Total: #{$mt_ok + $mt_ko + $mt_crash + $mt_warn + $mt_skip} OK: #{$mt_ok} KO: #{$mt_ko} " \
       "Crash: #{$mt_crash} Warning: #{$mt_warn} Skip: #{$mt_skip}"
  failed = $mt_ko.positive? || $mt_crash.positive? || $mt_ok.zero?
  $mt_any_fail = true if failed
  if finish
    exit(!$mt_any_fail)
  else
    mt_reset
  end
end

def mt_finish
  exit(!$mt_any_fail)
end
