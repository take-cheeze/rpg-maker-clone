#!/usr/bin/env ruby
# frozen_string_literal: true

# RGSS::Tts is available on all builds by default (backends install at runtime
# when present). Set RGSS_NO_TTS=1 to opt out: no RGSS::Tts native registration
# and no Ruby naming it, with the empty stand-ins compiled instead.
#
#   ruby scripts/tts_limited_check.rb                 # pure Ruby, no submodules
#
# The default run proves, from the real mrbgem.rake files and sources:
#   1. tools/rgss_tts_config.rb: default-on for all builds; RGSS_NO_TTS=1 opts out.
#   2. mruby-rgss/mrbgem.rake: tts.cxx is the default object, tts_off.cxx only when opted out.
#   3. mruby-rpg2k/mrbgem.rake: scene/map_tts.rb is default, map_tts_off.rb only when opted out.
#   4. Scene::Map#speak_message: the real method behaves like the original; the opt-out
#      stand-in is a private no-op that never touches RGSS::Tts, even with one defined.

require 'open3'
require 'ripper'
require 'rbconfig'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
require_relative '../tools/rgss_tts_config'

$failures = 0
def check(name, ok, detail = nil)
  if ok
    puts "ok   #{name}"
  else
    $failures += 1
    puts "FAIL #{name}#{detail ? " -- #{detail}" : ''}"
  end
end

LIMITED = %w[wio maix psp emscripten android].freeze
BUILDS = (['host'] + LIMITED).freeze

# -- 1. the predicate -----------------------------------------------------------

# Default: RGSS::Tts is available on all builds (runtime backend is optional).
saved = ENV['RGSS_NO_TTS']
begin
  ENV.delete('RGSS_NO_TTS')
  BUILDS.each do |b|
    check "backend_possible?(#{b}) == true by default", RgssTtsConfig.backend_possible?(b) == true
  end
  check 'optcarrot-probe enabled by default', RgssTtsConfig.backend_possible?('optcarrot-probe') == true

  # Opt-out: RGSS_NO_TTS=1 disables TTS registration/selection everywhere.
  ENV['RGSS_NO_TTS'] = '1'
  BUILDS.each do |b|
    check "backend_possible?(#{b}) == false when RGSS_NO_TTS=1", RgssTtsConfig.backend_possible?(b) == false
  end
  check 'optcarrot-probe disabled when RGSS_NO_TTS=1', !RgssTtsConfig.backend_possible?('optcarrot-probe')
ensure
  if saved.nil?
    ENV.delete('RGSS_NO_TTS')
  else
    ENV['RGSS_NO_TTS'] = saved
  end
end

# -- 2/3. the real mrbgem.rake files, evaluated against a recording spec ----------

# Just enough of MRuby::Gem::Specification for the two rake files: the attributes
# they filter (rbfiles, objs, cxx.defines); anything else is swallowed. Same idea
# as scripts/wio/unreachable_methods.rb's SpecProbe.
class SpecProbe
  class Sink < BasicObject
    def method_missing(*) = self
    def respond_to_missing?(*) = true
    def <<(_other) = self
  end

  Build = Struct.new(:name) do
    # The rake files read spec.build.cc/cxx.defines; the probe records none (the no-Float branch stays off).
    def cc = @cc ||= Compiler.new
    def cxx = @cxx ||= Compiler.new
  end
  class Compiler
    attr_reader :defines

    def initialize = @defines = []
    def method_missing(*) = Sink.new
    def respond_to_missing?(*) = true
  end
  attr_reader :dir, :build_dir, :rbfiles, :objs, :cxx, :build

  def initialize(dir, build_name)
    @dir = dir
    @build_dir = "/nonexistent/build/#{build_name}/#{File.basename(dir)}"
    @build = Build.new(build_name)
    @cxx = Compiler.new
    @rbfiles = Dir.glob("#{dir}/mrblib/**/*.rb").sort
    @objs = Dir.glob("#{dir}/src/*.{c,cxx}").map { |f| objfile("#{build_dir}/src/#{File.basename(f, '.*')}") }
  end

  def objfile(path) = "#{path}.o"
  def spec = self
  def rbfiles=(files)
    @rbfiles = files
  end

  def method_missing(*) = Sink.new
  def respond_to_missing?(*) = true
end

def probe(gem_name, build_name)
  gem_dir = File.join(ROOT, gem_name)
  spec = SpecProbe.new(gem_dir, build_name)
  spec_class = Class.new { define_singleton_method(:new) { |_name, &blk| spec.instance_exec(spec, &blk) } }
  mruby = Module.new
  mruby.const_set(:Gem, Module.new)
  mruby::Gem.const_set(:Specification, spec_class)
  sandbox = Module.new
  sandbox.const_set(:MRuby, mruby)
  # The ENV the cross builds set must not leak into a name-keyed decision.
  sandbox.module_eval(File.read("#{gem_dir}/mrbgem.rake", encoding: 'UTF-8'), "#{gem_dir}/mrbgem.rake")
  spec
end

saved = ENV['RGSS_NO_TTS']
begin
  [{flag: nil, enabled: true}, {flag: '1', enabled: false}].each do |cfg|
    if cfg[:flag].nil?
      ENV.delete('RGSS_NO_TTS')
    else
      ENV['RGSS_NO_TTS'] = cfg[:flag]
    end
    enabled = cfg[:enabled]
    BUILDS.each do |b|
      rgss = probe('mruby-rgss', b)
      check "mruby-rgss #{b} (RGSS_NO_TTS=#{cfg[:flag].inspect}): tts.cxx is #{enabled ? '' : 'not '}an object",
            rgss.objs.any? { |o| o.end_with?('/src/tts.o') } == enabled
      check "mruby-rgss #{b} (RGSS_NO_TTS=#{cfg[:flag].inspect}): tts_off.cxx is #{enabled ? 'not ' : ''}an object",
            rgss.objs.any? { |o| o.end_with?('/src/tts_off.o') } == !enabled

      rpg2k = probe('mruby-rpg2k', b)
      names = rpg2k.rbfiles.map { |f| f.delete_prefix("#{File.join(ROOT, 'mruby-rpg2k')}/") }
      check "mruby-rpg2k #{b} (RGSS_NO_TTS=#{cfg[:flag].inspect}): map_tts.rb is #{enabled ? '' : 'not '}shipped",
            names.include?('mrblib/scene/map_tts.rb') == enabled
      check "mruby-rpg2k #{b} (RGSS_NO_TTS=#{cfg[:flag].inspect}): map_tts_off.rb is #{enabled ? 'not ' : ''}shipped",
            names.include?('mrblib_limited/map_tts_off.rb') == !enabled
      check "mruby-rpg2k #{b} (RGSS_NO_TTS=#{cfg[:flag].inspect}): the stand-in loads after map.rb",
            enabled || names.index('mrblib_limited/map_tts_off.rb') > names.index('mrblib/scene/map.rb')

      ruby_files = rpg2k.rbfiles + rgss.rbfiles
      named = ruby_files.select { |f| Ripper.lex(File.read(f, encoding: 'UTF-8')).any? { |(_, type, tok, _)| type == :on_const && tok == 'Tts' } }
                        .map { |f| File.basename(f) }
      check "#{b} (RGSS_NO_TTS=#{cfg[:flag].inspect}): Ruby code naming the Tts constant is #{enabled ? 'exactly map_tts.rb' : 'absent'}",
            named == (enabled ? ['map_tts.rb'] : [])
    end
  end
ensure
  if saved.nil?
    ENV.delete('RGSS_NO_TTS')
  else
    ENV['RGSS_NO_TTS'] = saved
  end
end

# lib.cxx must stay byte-identical in this respect: it calls rgss_tts_define
# unconditionally, and
# tts_off.cxx's empty definition is what keeps RGSS::Tts unregistered.
lib_src = File.read(File.join(ROOT, 'mruby-rgss/src/lib.cxx'), encoding: 'UTF-8')
off_cxx = File.read(File.join(ROOT, RgssTtsConfig::RGSS_TTS_OFF_CXX), encoding: 'UTF-8')
tts_cxx = File.read(File.join(ROOT, RgssTtsConfig::RGSS_TTS_CXX), encoding: 'UTF-8')
check 'lib.cxx calls rgss_tts_define once, unconditionally', lib_src.scan('rgss_tts_define(M, m);').size == 1 && !lib_src.include?('RGSS_NO_TTS')
check 'tts_off.cxx defines rgss_tts_define and registers nothing',
      off_cxx.include?('void rgss_tts_define(mrb_state* M, RClass* rgss)') && off_cxx !~ /mrb_define|define_module|"Tts"/
check 'tts_off.cxx provides rgss_tts_install_backend stub',
      off_cxx.include?('rgss_tts_install_backend(const RgssTtsBackend* backend)')
check 'tts.cxx is the one that registers RGSS::Tts', tts_cxx.include?('mrb_define_module_under(M, rgss, "Tts")')

# -- 4. speak_message ---------------------------------------------------------------

map_rb = File.read(File.join(ROOT, 'mruby-rpg2k/mrblib/scene/map.rb'), encoding: 'UTF-8')
check 'map.rb no longer defines or names RGSS::Tts', !map_rb.match?(/def speak_message|RGSS::Tts/)
check 'map.rb still calls speak_message at both Show Text/Choices sites', map_rb.scan(/^\s*speak_message\(/).size == 2

# Reference: the original method (map.rb).
REFERENCE = <<~'RUBY'
  class RPG2k
    module Scene
      class Map < Base
        private

        def speak_message(plain_lines)
          return unless RGSS::Tts.available?
          text = plain_lines.join("\n")
          RGSS::Tts.speak(text) unless text.strip.empty?
        end
      end
    end
  end
RUBY

# Evaluates each source in a fresh namespace holding a stand-in RPG2k::Scene::Map
# (Base is empty) and, when `with_tts`, a recording RGSS::Tts. Returns
# [texts spoken, return value, whether #speak_message is private].
def speak_run(sources:, with_tts: true, available: true, lines:)
  calls = []
  ns = Module.new
  ns.module_eval('class RPG2k; module Scene; class Base; end; class Map < Base; end; end; end', 'speak_ns.rb')
  if with_tts
    tts = Module.new
    tts.define_singleton_method(:available?) { available }
    tts.define_singleton_method(:speak) { |t| calls << t; nil }
    rgss = Module.new
    rgss.const_set(:Tts, tts)
    ns.const_set(:RGSS, rgss)
  end
  sources.each { |text| ns.module_eval(text, 'speak_variant.rb') }
  map = ns::RPG2k::Scene::Map
  [calls, map.allocate.send(:speak_message, lines), map.private_method_defined?(:speak_message)]
end

tts_src = File.read(File.join(ROOT, 'mruby-rpg2k/mrblib/scene/map_tts.rb'), encoding: 'UTF-8')
off_src = File.read(File.join(ROOT, 'mruby-rpg2k/mrblib_limited/map_tts_off.rb'), encoding: 'UTF-8')
[
  [%w[hello world], true], [['  '], true], [[], true], [['a'], false], [["こんにちは", "\n", "x"], true]
].each do |lines, available|
  want = speak_run(sources: [REFERENCE], available: available, lines: lines)
  got = speak_run(sources: [tts_src], available: available, lines: lines)
  check "desktop speak_message(#{lines.inspect}, available=#{available}) == pre-ADR-0417", want == got, "#{want.inspect} vs #{got.inspect}"
  limited = speak_run(sources: [off_src], available: available, lines: lines)
  check "limited speak_message(#{lines.inspect}) speaks nothing", limited == [[], nil, true], limited.inspect
end
check 'limited speak_message needs no RGSS::Tts at all',
      speak_run(sources: [off_src], with_tts: false, lines: %w[x]) == [[], nil, true]
check 'desktop speak_message really speaks', speak_run(sources: [tts_src], lines: %w[a b])[0] == ["a\nb"]

puts($failures.zero? ? 'tts limited check: all checks passed' : "tts limited check: #{$failures} FAILED")
exit($failures.zero? ? 0 : 1)
