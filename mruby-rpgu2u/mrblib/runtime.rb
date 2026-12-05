# The RPG Maker U2U runtime shell: boots a project (mruby-rpgu2u's U2u::
# data layer, data.rb) into a walkable map, the same role mruby-rpg2k's
# `class RPG2k` and mruby-wolf's `class WolfRPG` play for their makers.
#
# U2U's game logic core is sealed C# (IL2CPP) with no script bundle to host,
# and the demo writes no event content (events:[null]) or database files, so
# this shell is map exploration only, the same incremental order
# mruby-rpg2k's own history followed (map exploration before any event
# interpreter): it loads the project's System.json start position, draws the
# starting map's ground layers from their real mCompactTiles grids, and lets
# the hero walk with per-tile occupancy from the grid itself. P2D part boxes
# (walls, fences, decorations) are not drawn yet -- only the ground layers
# the walkability comes from.
class RPGU2U
  # Pixels per ground tile on screen. U2U's own tileSize is 48 (System.json);
  # the grid is drawn 1:1 at that size.
  DEFAULT_TILE = 48

  def initialize(_args)
    @dir = GAME_DIR
    @project = U2u::Project.new(@dir)
    @title = @project.title
    @tile = (@project.system && @project.system.raw["tileSize"]) || DEFAULT_TILE
    @tile = DEFAULT_TILE unless @tile.is_a?(Integer) && @tile > 0
    RGSS::Graphics.resize_screen(@project.system.screen_width, @project.system.screen_height) if @project.system
    RGSS.window_title = @title
    @scene = nil
    build_start_scene
  end

  def start
    loop do
      main_loop
      break unless @scene
    end
  rescue RGSS::Timeout
  end

  # One frame: the scene acts on the previous frame's input state, then
  # Graphics flips the screen -- the RPG2k/RPGXP/Wolf shape (see
  # WolfRPG#main_loop), so the web build's per-frame callback can drive this
  # the same way it drives every other maker.
  def main_loop
    @scene.update if @scene
    RGSS::Input.update
    RGSS::Graphics.update
  end

  private

  def build_start_scene
    sys = @project.system
    unless sys
      $stderr.puts "[U2U] #{@dir.inspect}: no data/System.json (demo map project?); nothing to show"
      return
    end
    map_id, x, y = sys.start_map_id, sys.start_x, sys.start_y
    $stderr.puts "[U2U-MAP] map=#{map_id} x=#{x} y=#{y}" if load_scene(map_id, x, y)
  end

  def load_scene(map_id, x, y)
    map = @project.map(map_id)
    @scene = MapScene.new(@project, map, @tile, x, y)
    true
  rescue U2u::Error => e
    $stderr.puts "[U2U] failed to open map #{map_id}: #{e.class}: #{e.message}"
    false
  end

  # A minimal walkable view of one P2D map: every ground layer's grid drawn
  # from the tilesets' own real PNGs (one tile_size square blitted per cell
  # from the sheet the cell's slot names), a hero block, arrow-key movement
  # blocked by empty cells, and a camera that follows the hero. A cell whose
  # sheet image is missing falls back to a flat colour block keyed by
  # occupancy. No part boxes, no events, no menus yet.
  class MapScene
    TILE = RGSS::Color.new(96, 160, 96, 255)
    EMPTY = RGSS::Color.new(32, 32, 32, 255)
    GRID = RGSS::Color.new(0, 0, 0, 40)
    HERO = RGSS::Color.new(240, 220, 120, 255)

    def initialize(project, map, tile, x, y)
      @project = project
      @map = map
      @tile = tile
      @x = x
      @y = y
      @grids = map.ground_layers.map { |p| U2u::GroundGrid.new(p) }
      # Roof-covered cells, for passability: a footprint cell counts when a
      # roof patch covers it (rounded like the renderer places it).
      @roof_cells = {}
      map.roof_patches.each do |patch|
        if patch.uv
          (_sx, _sy, _sw, _sh), (w, h) = patch.uv
          ox = patch.x.round
          oy = patch.y.round
          (ox...(ox + w)).each do |cx|
            (oy...(oy + h)).each do |cy|
              @roof_cells[[cx, cy]] = true
            end
          end
        else
          @roof_cells[[patch.x.round, patch.y.round]] = true
        end
      end
      # Sheet bitmaps, keyed by mTilesetNames entry and loaded once up front:
      # #draw_tiles below blits from this same cache for every cell.
      @sheets = {}
      @sheet_widths = {}
      @viewport = RGSS::Viewport.new(0, 0, RGSS::Graphics.width, RGSS::Graphics.height)
      @map_bitmap = RGSS::Bitmap.new([map.width * tile, 1].max, [map.height * tile, 1].max)
      draw_tiles
      @map_sprite = RGSS::Sprite.new(@viewport)
      @map_sprite.bitmap = @map_bitmap
      @hero_bitmap = RGSS::Bitmap.new(tile, tile)
      @hero_bitmap.fill_rect(0, 0, tile, tile, HERO)
      @hero_sprite = RGSS::Sprite.new(@viewport)
      @hero_sprite.bitmap = @hero_bitmap
      @hero_sprite.z = 1
      update_camera
    end

    def update
      move_hero
      update_camera
      @viewport.update
    end

    private

    def draw_tiles
      @grids.each do |g|
        g.height.times do |y|
          g.width.times do |x|
            draw_ground_cell(g, x, y)
          end
        end
      end
      draw_roofs
    end

    # Every part roof over the ground, lowest z first: grid tiles use the
    # same per-sheet decoding as ground cells; scaled faces stretch their
    # explicit UV rect over the footprint. Cells outside the map bitmap are
    # skipped (blocks may overhang the ground edge).
    def draw_roofs
      patches = @map.roof_patches.sort_by(&:z)
      patches.each do |patch|
        bitmap = sheet_bitmap(patch.name)
        next if bitmap.nil?
        if patch.uv
          draw_uv_patch(patch, bitmap)
        else
          draw_roof_cell(patch)
        end
      end
    end

    def draw_uv_patch(patch, bitmap)
      (sx, sy, sw, sh), (w, h) = patch.uv
      return if sw <= 0 || sh <= 0
      dx = (patch.x * @tile).round
      dy = (patch.y * @tile).round
      dw = (w * @tile).round
      dh = (h * @tile).round
      # The canvas is ground-sized; patches overhanging it are skipped (a
      # content-bounds canvas is a follow-up, not a silent crop).
      return if dx < 0 || dy < 0 || dx + dw > @map_bitmap.width || dy + dh > @map_bitmap.height
      return unless sx + sw <= bitmap.width && sy + sh <= bitmap.height
      @map_bitmap.stretch_blt(RGSS::Rect.new(dx, dy, dw, dh), bitmap, RGSS::Rect.new(sx, sy, sw, sh))
    end

    # One grid roof tile at its footprint cell: same sheet decoding as a
    # ground cell (autotile quarters for A1/A3/A4, flat cells otherwise).
    def draw_roof_cell(patch)
      x = patch.x.round
      y = patch.y.round
      return if x < 0 || y < 0 || x >= @map.width || y >= @map.height
      draw_sheet_cell(x, y, patch.name, patch.cell)
    end

    # One ground cell at (x, y): the sheet cell the slot names, blitted from
    # the cached sheet bitmap -- or the occupancy colour block when the sheet
    # image is missing/undecodable or names a cell past its real bounds.
    def draw_ground_cell(g, x, y)
      placement = g.tile_at(x, y)
      if placement
        name, cell = placement
        return if draw_sheet_cell(x, y, name, cell)
      end
      c = g.empty_at?(x, y) ? EMPTY : TILE
      @map_bitmap.fill_rect(x * @tile, y * @tile, @tile, @tile, c)
    end

    # One sheet cell at map cell (x, y): autotile quarters for A1/A3/A4,
    # flat cells otherwise. True when drawn, false when the sheet is missing
    # or the cell runs past it.
    def draw_sheet_cell(x, y, name, cell)
      bitmap = sheet_bitmap(name)
      return false if bitmap.nil?
      stype = sheet_type(name)
      quarters = case stype
                 when "A1" then U2u::Autotile.a1_quarters(cell)
                 when "A3" then U2u::Autotile.a3_quarters(cell)
                 when "A4" then U2u::Autotile.a4_quarters(cell)
                 end
      if quarters
        return draw_autotile_cell(x, y, bitmap, quarters)
      elsif stype != "A1" && stype != "A3" && stype != "A4"
        w = @sheet_widths[name] || 16
        sx = (cell % w) * @tile
        sy = (cell / w) * @tile
        if sx + @tile <= bitmap.width && sy + @tile <= bitmap.height
          @map_bitmap.blt(x * @tile, y * @tile, bitmap, RGSS::Rect.new(sx, sy, @tile, @tile))
          return true
        end
      end
      false
    end

    # Autotile quarter-tiles composited from the kind's sheet block, one
    # #blt_quads dispatch the way Wolf's autotile renderer batches. Falls
    # back to the occupancy colour block when quarters run past the sheet.
    def draw_autotile_cell(x, y, bitmap, quarters)
      half = @tile / 2
      quads = quarters.map do |(qdx, qdy, qsx, qsy)|
        [qdx * half, qdy * half, qsx * half, qsy * half, half, half]
      end
      return false unless quads.all? do |(_, _, sx, sy, w, h)|
        sx + w <= bitmap.width && sy + h <= bitmap.height
      end
      @map_bitmap.blt_quads(x * @tile, y * @tile, bitmap, quads)
      true
    end

    def sheet_type(name)
      settings = @project.tileset(name)
      settings ? settings.tileset_type : nil
    end

    # The sheet bitmap for one mTilesetNames entry, cached. Silent nil for
    # $Transparent/empty names and missing files (nothing wrong to report);
    # a real load failure is logged the way Wolf's tileset loader logs its
    # own, since a named-but-undecodable sheet is genuine breakage.
    def sheet_bitmap(name)
      return @sheets[name] if @sheets.key?(name)
      rel = @project.tileset_image(name)
      if rel.nil?
        @sheets[name] = nil
        return nil
      end
      bitmap = RGSS::Bitmap.new(File.join(@project.dir, rel))
      @sheets[name] = bitmap
      settings = @project.tileset(name)
      @sheet_widths[name] = settings ? settings.sheet_w : 16
      bitmap
    rescue RGSS::Bitmap::LoadError => e
      $stderr.puts "[U2U] sheet image failed to load #{rel.inspect}: #{e.message}"
      @sheets[name] = nil
      nil
    end

    # A cell is walkable when a roof covers it (castle floors over water)
    # or its ground is land: A1 sheets are water and block without a roof,
    # every other sheet the demo writes is walkable ground. Height levels
    # (climbing onto roofs, falling) are not modeled -- roofs read as floors.
    def passable?(x, y)
      return false if x < 0 || y < 0 || x >= @map.width || y >= @map.height
      return true if @roof_cells[[x, y]]
      @grids.any? do |g|
        placement = g.tile_at(x, y)
        next false if placement.nil?
        stype = sheet_type(placement[0])
        !stype.nil? && stype != "A1"
      end
    end

    def move_hero
      dx = 0
      dy = 0
      dy -= 1 if RGSS::Input.press?(RGSS::Input::UP)
      dy += 1 if RGSS::Input.press?(RGSS::Input::DOWN)
      dx -= 1 if RGSS::Input.press?(RGSS::Input::LEFT)
      dx += 1 if RGSS::Input.press?(RGSS::Input::RIGHT)
      return if dx == 0 && dy == 0
      nx = @x + dx
      ny = @y + dy
      if passable?(nx, ny)
        @x = nx
        @y = ny
      end
    end

    def update_camera
      @hero_sprite.x = @x * @tile
      @hero_sprite.y = @y * @tile
      vw = RGSS::Graphics.width
      vh = RGSS::Graphics.height
      ox = @x * @tile + @tile / 2 - vw / 2
      oy = @y * @tile + @tile / 2 - vh / 2
      ox = [[ox, 0].max, [@map.width * @tile - vw, 0].max].min
      oy = [[oy, 0].max, [@map.height * @tile - vh, 0].max].min
      @viewport.ox = ox
      @viewport.oy = oy
    end
  end
end
