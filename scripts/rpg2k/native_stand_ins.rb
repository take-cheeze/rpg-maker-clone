# frozen_string_literal: true

# CRuby stand-ins for mruby-rpg2k's native arithmetic (src/rgss_ext.cxx), for the harnesses that load
# mruby-rpg2k/mrblib under CRuby. They give the native results; mruby-rpg2k/test/test.rb holds the native ones to the
# same cases.
module Game
  INT32_RANGE = (-0x8000_0000..0x7fff_ffff).freeze

  def self.var_op(op, cur, val)
    a = cur.clamp(INT32_RANGE)
    b = val.clamp(INT32_RANGE)
    trunc = ->(n, d) { (n.abs / d.abs) * ((n < 0) == (d < 0) ? 1 : -1) }
    r = case op
        when 0 then b
        when 1 then a + b
        when 2 then a - b
        when 3 then a * b
        when 4 then b.zero? ? a : trunc.(a, b)
        when 5 then b.zero? ? 0 : a - b * trunc.(a, b)
        when 6 then a | b
        when 7 then a & b
        when 8 then a ^ b
        when 9 then int32((a & 0xffff_ffff) << (b & 31))
        when 10 then int32((a & 0xffff_ffff) >> (b & 31))
        else a
        end
    r.clamp(INT32_RANGE)
  end

  def self.int32(v)
    v &= 0xffff_ffff
    v >= 0x8000_0000 ? v - 0x1_0000_0000 : v
  end

  def self.maniac_math(function, a, b, c, d)
    rad = Math::PI / 180
    one = ->(n) { (n.zero? ? 1 : n).to_f }
    v = case function
        when 7 then a.to_f**b
        when 8 then Math.sqrt(a.abs) * (a.negative? ? -b : b)
        when 9 then Math.sin(a / one.(b) * rad) * c
        when 10 then Math.cos(a / one.(b) * rad) * c
        when 11 then Math.atan2(a, b) / rad * c
        when 16 then Rational(a * b, c.zero? ? 1 : c).truncate
        when 17 then a / one.(b) * c
        when 19 then d.zero? ? a : a + (b - a) * c / d.to_f
        else 0
        end
    v = v.round if (v - v.round).abs < 1e-6
    v.to_i.clamp(INT32_RANGE)
  end

  def self.maniac_hex(n) = (n & 0xffff_ffff).to_s(16).upcase

  def self.mul_div(a, b, c)
    raise ZeroDivisionError, 'divided by 0' if c.zero?

    q = a * b / c
    raise RangeError, 'integer overflow in mul_div' unless [a, b, q].all? { |v| INT32_RANGE.cover?(v) }

    q
  end

  # Actor#calc_exp's RPG2000 Float loop as it was in Ruby before it moved to C. scripts/rpg2k/exp_curve_check.rb holds
  # the native to this over every editor input, so it stays the Ruby it was.
  def self.exp_curve(basic, increase, correction_in, n, cap)
    base = basic.to_f
    inflation = 1.5 + increase * 0.01
    correction = correction_in.to_f
    result = 0
    i = 0
    while i < n
      term = correction + base
      return cap if result >= 0 && base >= 0 && correction >= 0 && inflation >= 1 && result + term >= cap

      result += term.to_i
      base *= inflation
      inflation = ((n + 1) * 0.002 + 0.8) * (inflation - 1) + 1
      i += 1
    end
    result > cap ? cap : result
  end
end

# PEEK_ROWS: the harnesses' map events and event pages are Hashes standing in for LCF::Array2D tables, so they answer
# the row peeks Scene::Map and Game::EventPage read them with.
class Hash
  def each_peek(&) = each(&)

  def peek(id) = self[id]

  def id_limit = empty? ? 0 : keys.max + 1
end

require 'ostruct'

# LCF::Array1D#bytes_at for the chipset rows the checks fake with Structs: their tables are Arrays.
module FixtureRowBytes
  def bytes_at(name)
    values = self[name]
    values && values.pack('C*')
  end
end
Struct.include(FixtureRowBytes)
OpenStruct.include(FixtureRowBytes)
