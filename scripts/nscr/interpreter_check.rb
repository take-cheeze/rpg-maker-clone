#!/usr/bin/env ruby
# encoding: UTF-8
#
# Runs mruby-nscr's unit tests (mruby-nscr/test/nscr_test.rb) on the same
# mrblib source under CRuby: the script loader, the interpreter and the
# archive decoders are written in the mruby/CRuby common subset. The runtime
# shell (runtime.rb) draws through RGSS and is covered by boot_check.bash.
#
# Usage: ruby scripts/nscr/interpreter_check.rb ; exits 0/1.

root = File.expand_path('../..', __dir__)

# The game build transcodes with mruby-lcf's native; String#encode stands in.
module LCF
  def self.cp932_to_utf8(s)
    s.dup.force_encoding('Windows-31J').encode('UTF-8')
  end

  def self.utf8_to_cp932(s)
    s.dup.force_encoding('UTF-8').encode('Windows-31J').b
  end
end

%w[nscr archive save plugin interpreter ponscripter lua].each { |f| load File.join(root, 'mruby-nscr/mrblib', "#{f}.rb") }

$failures = []
$asserts = 0
$current = nil

def assert(name = nil)
  $current = name
  yield
rescue StandardError => e
  $failures << "#{name}: #{e.class}: #{e.message} (#{e.backtrace.first})"
end

def assert_equal(expected, actual)
  $asserts += 1
  $failures << "#{$current}: expected #{expected.inspect}, got #{actual.inspect}" unless expected == actual
end

def assert_true(value)
  assert_equal(true, value)
end

def assert_raise(klass)
  $asserts += 1
  yield
  $failures << "#{$current}: #{klass} not raised"
rescue klass
  nil
end

# keep the interpreter's own reports out of the check's output
$stderr = File.open(File::NULL, 'w')
load File.join(root, 'mruby-nscr/test/nscr_test.rb')
$stderr = STDERR

# The runtime shell does not run here; what it calls must at least be public.
shell = %w[runtime menu].map { |f| File.read(File.join(root, 'mruby-nscr/mrblib', "#{f}.rb"), encoding: 'UTF-8') }.join
$current = 'the runtime calls public methods only'
{ 'interp' => NScr::Interpreter, 'plugins' => NScr::Plugins, 'script' => NScr::Script }.each do |ivar, klass|
  calls = shell.scan(/@#{ivar}\.(\w+[?!]?)( = )?/).map { |name, set| set ? "#{name}=" : name }.uniq
  calls.each { |name| assert_equal [klass, name, true], [klass, name, klass.public_method_defined?(name)] }
end

if $failures.empty?
  puts "ok: #{$asserts} assertions"
else
  $failures.each { |f| warn "FAIL #{f}" }
  exit 1
end
