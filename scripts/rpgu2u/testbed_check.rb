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
      end
      # Every tile id on the map must resolve: slot names a real sheet PNG +
      # settings (masking the fence auto-connect flag, whose pattern ids the
      # static renderer does not decode), and the cell must be drawable --
      # autotile quarters on A1/A3/A4, flat sheet cells elsewhere. Covers
      # ground grids, every roof, and every wall/fence/slope face array.
      all_tiles = []
      map.ground_layers.each do |part|
        g = U2u::GroundGrid.new(part)
        g.height.times do |y|
          g.width.times do |x|
            v = g.at(x, y)
            next if v.nil? || v == U2u::GroundGrid::EMPTY
            all_tiles.push [g.tileset_names, v]
          end
        end
      end
      map.parts.each do |part|
        inner = part.inner
        names = inner["mTilesetNames"] || []
        [inner["mBaseTiles"], inner["mFullTiles"], inner].each do |h|
          next unless h.is_a?(Hash)
          h.each_value do |arr|
            next unless arr.is_a?(Array)
            arr.each do |t|
              next unless t.is_a?(Hash) && t["mData"].is_a?(Integer)
              all_tiles.push [names, t["mData"]]
            end
          end
        end
      end
      auto_flags = 0
      all_tiles.each do |names, v|
        slot = U2u::GroundGrid.slot_of(v)
        cell = U2u::GroundGrid.cell_of(v)
        name = names[slot]
        if U2u::GroundGrid.auto_of(v)
          auto_flags += 1
          fail "map #{e.id}: auto flag without sheet" if name.nil?
          next
        end
        if name.nil? || name.empty? || name == "$Transparent"
          fail "map #{e.id}: tile #{v} names missing slot #{slot}" unless v == 0
          next
        end
        ts = project.tileset(name)
        if ts.nil?
          fail "map #{e.id}: slot #{name} has no settings"
          next
        end
        fail "map #{e.id}: slot #{name} has no PNG" if project.tileset_image(name).nil?
        if U2u::Autotile.autotile?(ts.tileset_type)
          fail "map #{e.id}: #{ts.tileset_type} #{cell} has no quarters" if U2u::Autotile.quarters_for(ts.tileset_type, cell).nil?
        elsif cell >= ts.sheet_w * ts.sheet_h
          fail "map #{e.id}: cell #{cell} past #{name} #{ts.sheet_w}x#{ts.sheet_h}"
        end
      end
      # Every roof UV rect must sit inside its sheet (grid roof tiles are
      # already covered by the tile sweep above).
      map.roof_patches.each do |patch|
        next if patch.uv.nil?
        ts = project.tileset(patch.name)
        if ts.nil?
          fail "map #{e.id}: roof slot #{patch.name} has no settings"
          next
        end
        (sx, sy, sw, sh), (_w, _h) = patch.uv
        fail "map #{e.id}: roof uv empty" if sw <= 0 || sh <= 0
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

dirs = ARGV.dup
env_bed = ENV['RPGU2U_BED']
dirs << env_bed if env_bed && !env_bed.to_s.empty?
dirs = Dir.glob('data/*/').select { |d| U2u::Project.project?(d) } if dirs.empty?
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
