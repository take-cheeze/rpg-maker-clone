#!/usr/bin/env ruby
# encoding: UTF-8
#
# The screen tint (chunk 102) through the no-Float build's save codec (MRB_NO_FLOAT, the Wio and SL6806 firmware):
# there a :double field is an Integer in 1/1024 units, while Game::Screen keeps whole tint units. Loads the no-Float
# copies that mruby-lcf/gen_lcf_nofloat.rb and mruby-rpg2k/gen_rpg2k_nofloat.rb write, with the :double defaults the
# firmware's schema gives (mruby-lcf/src/schema_rom.hxx, mruby-lcf/gen_schema_blob.rb).
#
# Usage: ruby scripts/rpg2k/lsd_nofloat_tint_check.rb   (exits non-zero on failure)

require 'fileutils'
require 'stringio'
require 'tmpdir'

module LCF
  def cp932_to_utf8(s)
    s.dup.force_encoding('Windows-31J')
     .encode('UTF-8', invalid: :replace, undef: :replace, replace: "\u{FFFD}")
  end
  def utf8_to_cp932(s)
    s.dup.encode('Windows-31J', invalid: :replace, undef: :replace)
     .force_encoding('BINARY')
  end
  module_function :cp932_to_utf8, :utf8_to_cp932
  def self.max_level; MODE == 2003 ? 99 : 50; end
end

module RGSS
  module Audio
    class << self
      def bgm_play(*); end
      def bgm_volume(*); end
      def bgm_pan(*); end
      def se_play(*); end
    end
  end
  def self.warn_stub(*); end
end

ROOT = File.expand_path('../..', __dir__)
NOFLOAT_DIR = Dir.mktmpdir('lsd_nofloat_tint_check')
at_exit { FileUtils.rm_rf(NOFLOAT_DIR) }

# The no-Float copy of one mrblib file, as the firmware build writes it.
def nofloat(gem, rel, gen)
  out = File.join(NOFLOAT_DIR, gem, rel)
  FileUtils.mkdir_p(File.dirname(out))
  ok = system(RbConfig.ruby, File.join(ROOT, gem, gen), File.join(ROOT, gem, 'mrblib', rel), out, err: File::NULL)
  abort "lsd_nofloat_tint_check: #{gen} failed on #{rel}" unless ok
  out
end

lcf_lib = File.join(ROOT, 'mruby-lcf', 'mrblib')
load nofloat('mruby-lcf', 'lcf.rb', 'gen_lcf_nofloat.rb')
require_relative '../lcf/native_stand_ins'
load File.join(lcf_lib, 'schema.rb')
load File.join(lcf_lib, 'lcf_file.rb')
%w[save_typed.rb save_typed_accessors.rb save_typed_put.rb save_typed_setters.rb].each do |f|
  load File.join(lcf_lib, f)
end

# schema.rb spells a :double default as a Float; the firmware's schema gives it as LCF.double_default does.
def blob_defaults(v, seen = {})
  return if seen[v.object_id]

  seen[v.object_id] = true
  case v
  when Hash
    v[:default] = LCF.double_default(v[:default].to_i) if v[:type] == :double && v[:default].is_a?(Float)
    v.each_value { |x| blob_defaults(x, seen) }
  when Array then v.each { |x| blob_defaults(x, seen) }
  end
end
LCF::Schema.constants.each { |c| blob_defaults(LCF::Schema.const_get(c)) }

load nofloat('mruby-rpg2k', 'game.rb', 'gen_rpg2k_nofloat.rb')
require_relative 'native_stand_ins'
lib = File.join(ROOT, 'mruby-rpg2k', 'mrblib')
%w[game/battle.rb game/battle_support.rb game/legacy_lsd.rb].each { |f| load File.join(lib, f) }
load nofloat('mruby-rpg2k', 'game/lsd_io.rb', 'gen_rpg2k_nofloat.rb')
load nofloat('mruby-rpg2k', 'interpreter.rb', 'gen_rpg2k_nofloat.rb')

FakeSystem = Struct.new(:party, :equipment_setting)

class FakeDB
  def initialize
    @system = FakeSystem.new([], nil)
  end
  def [](name) = public_send(name)
  def system = @system
  def player = []
  def rpg2003? = false
end

$failures = 0
$checks = 0

def check(name)
  $checks += 1
  yield
  puts "ok   #{name}"
rescue StandardError => e
  $failures += 1
  puts "FAIL #{name}: #{e.class}: #{e.message}"
end

def eq(expected, actual, msg = nil)
  raise(msg || "expected #{expected.inspect}, got #{actual.inspect}") unless expected == actual
end

def lsd_bytes(st) = st.to_lsd(st.save_count).to_lcf
def load_lsd(db, bytes) = Game::State.from_lsd(db, LCF::SaveData.new(StringIO.new(bytes)))

db = FakeDB.new
fresh = -> { Game::State.new(Game::Party.new(db), 1, 0, 0) }

check 'a save with an untouched tint loads neutral' do
  back = load_lsd(db, lsd_bytes(fresh.call))
  eq [100, 100, 100, 100], back.screen.tint
end

check 'a tint in flight keeps its finish, current and frames' do
  st = fresh.call
  st.screen.tint_to(50, 150, 100, 0, 10)
  3.times { st.screen.send(:update_tint) }
  eq st.screen.tint_save_data, load_lsd(db, lsd_bytes(st)).screen.tint_save_data
end

check 'the current tint is written as the plain number a Float build reads' do
  st = fresh.call
  st.screen.tint_to(40, 100, 100, 100, 0)
  save = LCF::SaveData.new(StringIO.new(lsd_bytes(st)))
  eq 40 << 10, save[102][:tint_current_red]
end

puts "#{$checks - $failures}/#{$checks} checks passed"
exit($failures.zero? ? 0 : 1)
