#!/usr/bin/env ruby
# encoding: UTF-8
#
# Drives RPGU2U::MapScene's real draw path under CRuby with a recording
# Bitmap stand-in. Catches API misuse (wrong arity, nil bitmaps,
# out-of-bounds blits) that syntax checks miss; every blt/blt_quads/
# stretch_blt is bounds-checked against the real sheet PNG sizes, and
# occupancy fallbacks are counted. Pixel fidelity is verified separately
# (map1 ground and map2 water + castle roofs render coherently from the
# same decode).
#
# Usage:
#   ruby scripts/rpgu2u/render_check.rb [PROJECT_DIR ...]
# With no arguments it scans ./data for directories that contain
# game.rmu2uproject. Exits non-zero on any API misuse or bounds violation.

mrblib = File.expand_path('../../mruby-rpgu2u/mrblib', __dir__)
load File.join(mrblib, 'json.rb')
load File.join(mrblib, 'data.rb')
MRBLIB = mrblib

module RGSS
  class Color
    def initialize(*); end
  end
  class Rect
    attr_reader :x, :y, :width, :height
    def initialize(x, y, w, h)
      @x, @y, @width, @height = x, y, w, h
    end
  end
  class Bitmap
    LoadError = Class.new(StandardError)
    attr_reader :width, :height, :calls
    SHEETS = {}
    def self.register(path, w, h)
      SHEETS[path] = [w, h]
    end
    def initialize(a, b = nil)
      if b.nil?
        dims = SHEETS[a]
        raise LoadError, "missing #{a}" if dims.nil?
        @width, @height = dims
      else
        @width, @height = a, b
      end
      @calls = Hash.new(0)
    end
    def fill_rect(*)
      @calls[:fill] += 1
    end
    def blt(_x, _y, src, r, _op = 255)
      raise "blt past src" unless r.x + r.width <= src.width && r.y + r.height <= src.height
      @calls[:blt] += 1
    end
    def blt_quads(_x, _y, src, quads)
      quads.each do |(_qdx, _qdy, sx, sy, w, h)|
        raise "quad past src" unless sx + w <= src.width && sy + h <= src.height
      end
      @calls[:quad] += quads.size
    end
    def stretch_blt(dr, src, sr)
      raise "stretch past src" unless sr.x + sr.width <= src.width && sr.y + sr.height <= src.height
      raise "stretch past dst" unless dr.x + dr.width <= @width && dr.y + dr.height <= @height
      @calls[:stretch] += 1
    end
  end
  class Viewport
    attr_accessor :ox, :oy
    def initialize(*); @ox = @oy = 0; end
    def update; end
  end
  class Sprite
    attr_accessor :bitmap, :x, :y, :z, :src_rect
    def initialize(*); end
  end
  module Graphics
    def self.width; 816; end
    def self.height; 624; end
    def self.resize_screen(*); end
    def self.update; end
  end
  module Input
    UP = DOWN = LEFT = RIGHT = C = 0
    def self.press?(*); false; end
    def self.update; end
  end
  def self.window_title=(*); end
end

require "find"

class RenderCheck
  def initialize
    @errors = 0
  end

  attr_reader :errors

  def fail(msg)
    @errors += 1
    warn "  FAIL #{msg}"
  end

  def check_project(dir)
    puts "== #{dir}"
    Object.send(:remove_const, :GAME_DIR) if defined?(GAME_DIR)
    Object.const_set(:GAME_DIR, dir)
    project = U2u::Project.new(dir)
    Find.find("#{dir}/img/tilesets") do |p|
      next unless p.end_with?(".png")
      w, h = `python3 -c "from PIL import Image; im = Image.open('#{p}'); print(im.size[0], im.size[1])"`.split.map(&:to_i)
      RGSS::Bitmap.register(p, w, h)
    end
    load File.join(MRBLIB, 'runtime.rb')
    maps = project.map_infos.entries.map(&:id)
    fail "#{dir}: no maps" if maps.empty?
    maps.each do |id|
      map = project.map(id)
      scene = RPGU2U::MapScene.new(project, map, 48, map.width / 2, map.height / 2)
      calls = scene.instance_variable_get(:@map_bitmap).calls
      total = calls.values.sum
      puts "  map #{id}: #{total} draws #{calls.inspect}"
      fail "map #{id}: nothing drawn" if total.zero?
      # Roofs read as floors, A1 water blocks without one: every map must
      # have both a walkable and a blocked cell (a map that is all of one
      # is a degenerate decode, not a game).
      walkable = blocked = false
      map.height.times do |y|
        map.width.times do |x|
          if scene.send(:passable?, x, y)
            walkable = true
          else
            blocked = true
          end
        end
      end
      fail "map #{id}: nothing walkable" unless walkable
      fail "map #{id}: nothing blocked" unless blocked
    end
  rescue U2u::Error, RGSS::Bitmap::LoadError, SystemCallError, RuntimeError => e
    fail "#{dir}: #{e.class}: #{e.message}"
  end
end

dirs = ARGV.dup
env_bed = ENV['RPGU2U_BED']
dirs << env_bed if env_bed && !env_bed.to_s.empty?
dirs = Dir.glob('data/*/').select { |d| U2u::Project.project?(d) } if dirs.empty?
if dirs.empty?
  warn "render_check.rb: no U2U projects found (pass a project dir)"
  exit 1
end
checker = RenderCheck.new
dirs.each { |dir| checker.check_project(dir) }
exit checker.errors.zero? ? 0 : 1
