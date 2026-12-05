#!/usr/bin/env ruby
# encoding: UTF-8
#
# Smoke-test the RPG Maker U2U data loaders against a real demo project.
#
# The parser (mruby-rpgu2u/mrblib/{json,data}.rb) is written in the
# mruby/CRuby common subset, so this harness loads those exact sources under
# CRuby and parses a demo project's game.rmu2uproject, data/MapInfos.json,
# data/System.json, every data/P2dMapNNN.json and every tileset
# settings.json. The unit tests in mruby-rpgu2u/test exercise the format
# against small synthetic blobs; this exercises it against genuine editor
# output, the way scripts/wolf/testbed_check.rb does for the WOLF RPG Editor
# layer.
#
# Usage:
#   ruby scripts/rpgu2u/testbed_check.rb [PROJECT_DIR ...]
# With no arguments it scans ./data for directories that contain
# game.rmu2uproject. Exits non-zero if any file fails to parse or an
# invariant is violated.

mrblib = File.expand_path('../../mruby-rpgu2u/mrblib', __dir__)
load File.join(mrblib, 'json.rb')
load File.join(mrblib, 'data.rb')

class Checker
  def initialize
    @errors = 0
    @maps = 0
    @parts = 0
    @refs = 0
  end

  attr_reader :errors

  def fail(msg)
    @errors += 1
    warn "  FAIL #{msg}"
  end

  def check_project(dir)
    puts "== #{dir}"
    project = U2u::Project.new(dir)

    fail "marker: empty version" if project.marker.version.empty?
    infos = project.map_infos
    fail "MapInfos: no entries" if infos.entries.empty?
    sys = project.system
    if sys.nil?
      fail "System.json: missing"
    else
      fail "System.json: empty title" if sys.game_title.strip.empty?
      fail "System.json: screen #{sys.screen_width}x#{sys.screen_height}" unless sys.screen_width > 0 && sys.screen_height > 0
    end
    check_maps(project, infos)

    puts "  ok: #{@maps} maps, #{@parts} parts, #{@refs} references"
  rescue U2u::Error, SystemCallError => e
    fail "#{dir}: #{e.class}: #{e.message}"
  end

  def check_maps(project, infos)
    infos.entries.each do |e|
      map = project.map(e.id)
      @maps += 1
      @parts += map.parts.size
      @refs += map.references.size
      fail "map #{e.id}: uid #{map.map_uid} != infos #{e.map_uid}" unless map.map_uid == e.map_uid
      fail "map #{e.id}: dims #{map.width}x#{map.height}" unless map.width > 0 && map.height > 0
      map.ground_layers.each do |part|
        g = U2u::GroundGrid.new(part)
        fail "map #{e.id} part #{part.id}: #{g.tiles.size} tiles != #{g.width}x#{g.height}" unless g.tiles.size == g.width * g.height
        # Every named slot must resolve to a real sheet PNG + settings, and
        # every non-empty cell to a drawable tile: autotile sheets hold
        # kind*48+shape ids (A1 water, A3/A4 walls), everything else the demo
        # writes holds flat sheet cells.
        g.height.times do |y|
          g.width.times do |x|
            placement = g.tile_at(x, y)
            next if placement.nil?
            name, cell = placement
            ts = project.tileset(name)
            if ts.nil?
              fail "map #{e.id}: slot #{name} has no settings"
              next
            end
            quarters = case ts.tileset_type
                       when "A1" then U2u::Autotile.a1_quarters(cell)
                       when "A3" then U2u::Autotile.a3_quarters(cell)
                       when "A4" then U2u::Autotile.a4_quarters(cell)
                       end
            if ts.tileset_type == "A1" || ts.tileset_type == "A3" || ts.tileset_type == "A4"
              kind, shape = U2u::Autotile.kind_shape(cell)
              fail "map #{e.id}: A1 kind #{kind}" if ts.tileset_type == "A1" && kind >= 16
              fail "map #{e.id}: A3 kind #{kind}" if ts.tileset_type == "A3" && kind >= U2u::Autotile::A3_KIND_COUNT
              fail "map #{e.id}: A4 kind #{kind}" if ts.tileset_type == "A4" && kind >= U2u::Autotile::A4_KIND_COUNT
              fail "map #{e.id}: #{ts.tileset_type} #{cell} has no quarters" if quarters.nil?
            elsif cell >= ts.sheet_w * ts.sheet_h
              fail "map #{e.id}: cell #{cell} past #{name} #{ts.sheet_w}x#{ts.sheet_h}"
            end
          end
        end
      end
      # Every roof patch must resolve to a real sheet PNG + settings with
      # drawable art: grid cells use the same per-sheet decoding as ground,
      # UV rects must sit inside their sheet.
      map.roof_patches.each do |patch|
        ts = project.tileset(patch.name)
        if ts.nil?
          fail "map #{e.id}: roof slot #{patch.name} has no settings"
          next
        end
        rel = project.tileset_image(patch.name)
        fail "map #{e.id}: roof slot #{patch.name} has no PNG" if rel.nil?
        if patch.uv
          (_sx, _sy, sw, sh), (_w, _h) = patch.uv
          fail "map #{e.id}: roof uv empty" if sw <= 0 || sh <= 0
        else
          quarters = case ts.tileset_type
                     when "A1" then U2u::Autotile.a1_quarters(patch.cell)
                     when "A3" then U2u::Autotile.a3_quarters(patch.cell)
                     when "A4" then U2u::Autotile.a4_quarters(patch.cell)
                     end
          if ts.tileset_type == "A1" || ts.tileset_type == "A3" || ts.tileset_type == "A4"
            fail "map #{e.id}: roof #{ts.tileset_type} #{patch.cell} has no quarters" if quarters.nil?
          elsif patch.cell >= ts.sheet_w * ts.sheet_h
            fail "map #{e.id}: roof cell #{patch.cell} past #{patch.name} #{ts.sheet_w}x#{ts.sheet_h}"
          end
        end
      end
      ev = map.events
      fail "map #{e.id}: events not a hash" unless ev.is_a?(Hash)
      st = map.settings
      fail "map #{e.id}: settings not a hash" unless st.is_a?(Hash)
      # Every decoration link must resolve to a real part; -1 is the
      # editor's own "empty slot" sentinel (mDecoration.mLayers always has
      # 4 entries, unset ones are -1), not a dangling link.
      map.references.each do |r|
        fail "map #{e.id}: ref owner #{r.owner_id} missing" unless map.part(r.owner_id)
        next if r.target_id == -1
        fail "map #{e.id}: ref target #{r.target_id} missing" unless map.part(r.target_id)
      end
    end
  end

  def check_tilesets(dir)
    Dir.glob(File.join(dir, 'img/tilesets/U2U/*/settings.json')).each do |path|
      ts = U2u::TilesetSettings.parse(File.open(path, 'rb') { |f| f.read })
      fail "#{path}: empty name" if ts.tileset_name.empty?
      fail "#{path}: empty type" if ts.tileset_type.empty?
    end
  end
end

dirs = ARGV.empty? ? Dir.glob('data/*/').select { |d| U2u::Project.project?(d) } : ARGV
if dirs.empty?
  warn "testbed_check.rb: no U2U projects found (pass a project dir)"
  exit 1
end
checker = Checker.new
dirs.each do |dir|
  checker.check_project(dir)
  checker.check_tilesets(dir)
end
exit checker.errors.zero? ? 0 : 1
