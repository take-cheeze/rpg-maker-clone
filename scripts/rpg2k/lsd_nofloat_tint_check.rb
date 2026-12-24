#!/usr/bin/env ruby
# encoding: UTF-8
#
# The screen tint (chunk 102) through the no-Float build's save codec (MRB_NO_FLOAT, the Wio and SL6806 firmware):
# there a :double field is an Integer in 1/1024 units, while Game::Screen keeps whole tint units. Loads the no-Float
# copies of the engine whatever NOFLOAT says (scripts/rpg2k/engine_loader.rb).
#
# Usage: ruby scripts/rpg2k/lsd_nofloat_tint_check.rb   (exits non-zero on failure)

require 'stringio'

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

require_relative 'engine_loader'
EngineLoader.nofloat = true
EngineLoader.load('mruby-lcf', 'lcf.rb')
require_relative '../lcf/native_stand_ins'
%w[schema.rb lcf_file.rb save_typed.rb save_typed_accessors.rb save_typed_put.rb save_typed_setters.rb].each do |f|
  EngineLoader.load('mruby-lcf', f)
end
EngineLoader.load('mruby-rpg2k', 'game.rb')
require_relative 'native_stand_ins'
%w[game/battle.rb game/battle_support.rb game/legacy_lsd.rb game/lsd_io.rb game/maniac.rb interpreter.rb].each do |f|
  EngineLoader.load('mruby-rpg2k', f)
end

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
