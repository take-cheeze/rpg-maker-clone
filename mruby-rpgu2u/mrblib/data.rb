# The RPG Maker U2U project files, one class per file, on top of the JSON
# reader in json.rb. Each `parse` takes the whole file's bytes (so the same
# code runs under mruby in the game build and under CRuby in
# scripts/rpgu2u/testbed_check.rb) and builds plain attribute holders;
# nothing here knows about rendering.
#
# The formats are the demo build's on-disk layout (app 1.0.0, build 2952782,
# surveyed from a real demo project): data/MapInfos.json indexes the maps,
# data/P2dMapNNN.json holds one map's part tree, data/System.json the
# MZ-shaped database header, img/tilesets/U2U/*/settings.json the per-tileset
# passability/UV tables.
module U2u
  # ---------------------------------------------------------------------------
  # game.rmu2uproject -- the marker file: `RPGU2U <version>` on line 1, then a
  # small JSON object (updatedAt, baseLocale).
  class Marker
    MAGIC = "RPGU2U"

    attr_reader :version, :updated_at, :base_locale

    def self.parse(data)
      new(data)
    end

    def initialize(data)
      line, _, rest = data.partition("\n")
      parts = line.strip.split(" ", 2)
      raise Error, "game.rmu2uproject: bad magic #{line.strip.inspect}" unless parts[0] == MAGIC
      @version = parts[1] || ""
      obj = JSON.parse(rest)
      raise Error, "game.rmu2uproject: expected object" unless obj.is_a?(Hash)
      @updated_at = obj["updatedAt"] || ""
      @base_locale = obj["baseLocale"] || ""
    end
  end

  # ---------------------------------------------------------------------------
  # data/MapInfos.json -- the map list: {nextMapUid, maps:[null, {id, name,
  # parentId, order, expanded, scrollX, scrollY, mapUid}, ...]}. Editor `id`
  # numbers the P2dMapNNN.json files; `mapUid` is the stable cross-file key.
  class MapInfos
    Entry = Struct.new(:id, :name, :parent_id, :order, :map_uid)

    attr_reader :next_map_uid, :entries

    def self.parse(data)
      new(data)
    end

    def initialize(data)
      obj = JSON.parse(data)
      raise Error, "MapInfos.json: expected object" unless obj.is_a?(Hash)
      @next_map_uid = obj["nextMapUid"] || 0
      @entries = []
      (obj["maps"] || []).each do |m|
        next if m.nil?
        @entries.push Entry.new(m["id"], m["name"] || "", m["parentId"] || 0,
                               m["order"] || 0, m["mapUid"])
      end
    end

    # The P2dMapNNN.json filename for editor id `id` (zero-padded to 3, the
    # way the demo names them: P2dMap001.json).
    def self.filename(id)
      "P2dMap%03d.json" % id
    end

    def entry(id)
      @entries.find { |e| e.id == id }
    end
  end

  # ---------------------------------------------------------------------------
  # data/System.json -- the MZ-shaped database header (gameTitle, switches,
  # variables, party, audio, terms, advanced screen/font settings, ...).
  # Only the fields the runtime needs are surfaced; the rest stays in @raw.
  class System
    attr_reader :raw, :game_title, :locale, :start_map_id, :start_x,
                :start_y, :switches, :variables

    def self.parse(data)
      new(data)
    end

    def initialize(data)
      obj = JSON.parse(data)
      raise Error, "System.json: expected object" unless obj.is_a?(Hash)
      @raw = obj
      @game_title = obj["gameTitle"] || ""
      @locale = obj["locale"] || ""
      @start_map_id = obj["startMapId"] || 0
      @start_x = obj["startX"] || 0
      @start_y = obj["startY"] || 0
      @switches = obj["switches"] || []
      @variables = obj["variables"] || []
    end

    def screen_width
      adv = @raw["advanced"]
      adv.is_a?(Hash) && adv["screenWidth"] ? adv["screenWidth"] : 816
    end

    def screen_height
      adv = @raw["advanced"]
      adv.is_a?(Hash) && adv["screenHeight"] ? adv["screenHeight"] : 624
    end
  end

  # ---------------------------------------------------------------------------
  # data/P2dMapNNN.json -- one map's part tree: {version, objects:[{id,
  # typeName, data}], references, roots, mapDisplayName, mapWidth/Height,
  # events, mapSettings, mapUid, mapVoxelPassageOverrides}.
  #
  # `data`, `events` and `mapSettings` are JSON *strings* inside the JSON
  # (double-encoded); each class below decodes its own layer on access and
  # keeps the raw string for anything it does not model.
  class P2dMap
    # One entry of objects[]: the type name plus its decoded inner hash.
    Part = Struct.new(:id, :type_name, :inner)

    # One entry of references[]: an owner part's property path pointing at
    # another part (decoration layer links).
    Reference = Struct.new(:owner_id, :property_path, :target_id)

    GROUND_TYPE = "P2dGroundPartModel"

    attr_reader :version, :parts, :references, :roots, :display_name,
                :width, :height, :events_raw, :settings_raw, :map_uid

    def self.parse(data)
      new(data)
    end

    def initialize(data)
      obj = JSON.parse(data)
      raise Error, "P2dMap: expected object" unless obj.is_a?(Hash)
      @version = obj["version"]
      @parts = (obj["objects"] || []).map do |o|
        inner = o["data"].is_a?(String) ? JSON.parse(o["data"]) : {}
        Part.new(o["id"], o["typeName"], inner)
      end
      @references = (obj["references"] || []).map do |r|
        Reference.new(r["ownerId"], r["propertyPath"], r["targetId"])
      end
      @roots = obj["roots"] || {}
      @display_name = obj["mapDisplayName"] || ""
      @width = obj["mapWidth"] || 0
      @height = obj["mapHeight"] || 0
      @events_raw = obj["events"] || ""
      @settings_raw = obj["mapSettings"] || ""
      @map_uid = obj["mapUid"]
    end

    def part(id)
      @parts.find { |p| p.id == id }
    end

    def parts_of(type)
      @parts.select { |p| p.type_name == type }
    end

    # The ground layers in draw order (compactGroundLayers ids resolved to
    # parts); the demo writes four, only some carrying tiles.
    def ground_layers
      ids = @roots["compactGroundLayers"] || []
      ids.map { |id| part(id) }.compact
    end

    # One roof tile's placement: footprint origin in map cells (floats --
    # FlexTile parts sit at half cells), z height, sheet art by tileset name
    # plus either a cell id or an explicit {[sx, sy, sw, sh], [w, h]} UV rect.
    RoofPatch = Struct.new(:x, :y, :z, :name, :cell, :uv)

    # Every roof tile of every part on this map, in roots order, with Set
    # children resolved through references[] and offsets accumulated down
    # the chain (part + child + tile). Grid roofs (TileBlock/WallBlock/
    # Decoration) carry one cell per mData; FlexTile/Cylinder roofs are
    # single stretched UV rects over their mTileSize footprint. Slopes,
    # fences and wall faces are left out -- a top-down view shows roofs.
    def roof_patches
      out = []
      order = @roots["parts"] || @parts.map(&:id)
      order.each do |id|
        p = part(id)
        next if p.nil?
        if p.type_name == "P2dSetPartModel"
          set_offset = offset_of(p.inner)
          children_of(id).each { |child| collect_roof(child, set_offset, out) }
        else
          collect_roof(p, [0.0, 0.0, 0.0], out)
        end
      end
      out
    end

    # The object ids grouped under one Set part, via references[].
    def children_of(id)
      @references.select { |r| r.owner_id == id && r.property_path.start_with?("mParts.Array.data[") }
                 .map(&:target_id).map { |cid| part(cid) }.compact
    end

    private

    def offset_of(inner)
      o = inner["mOffset"] || {}
      [(o["x"] || 0.0).to_f, (o["y"] || 0.0).to_f, (o["z"] || 0.0).to_f]
    end

    # Roof tiles of one (non-set) part, offset by the accumulated ancestor
    # position. Each entry is {mOffset, mData[, mTileSize, mUvTopLeft,
    # mUvSize]}; footprint origin = ancestor + part + tile mOffset, z
    # likewise. A Set child's mOffset is set-relative (small values), so the
    # caller passes just the set's offset and this adds the child's once.
    # UV-less tiles resolve art through the part's mTilesetNames slot + cell,
    # the same decoding ground cells use.
    def collect_roof(part, acc, out)
      inner = part.inner
      po = offset_of(inner)
      base = [acc[0] + po[0], acc[1] + po[1], acc[2] + po[2]]
      names = inner["mTilesetNames"] || []
      roof_arrays(part).each do |tiles|
        tiles.each do |t|
          o = t["mOffset"] || {}
          v = t["mData"] || 0
          name = names[GroundGrid.slot_of(v)]
          next if name.nil? || name.empty? || name == "$Transparent"
          x = base[0] + (o["x"] || 0.0).to_f
          y = base[1] + (o["y"] || 0.0).to_f
          z = base[2] + (o["z"] || 0.0).to_f
          if t["mUvTopLeft"]
            size = t["mTileSize"] || {}
            uv = t["mUvTopLeft"]
            uvsize = t["mUvSize"] || {}
            out.push RoofPatch.new(x, y, z, name, nil,
                                  [[uv["x"] || 0, uv["y"] || 0, uvsize["x"] || 0, uvsize["y"] || 0],
                                   [size["x"] || 1, size["y"] || 1]])
          else
            out.push RoofPatch.new(x, y, z, name, GroundGrid.cell_of(v), nil)
          end
        end
      end
    end

    # The roof tile arrays of one part, whatever key its type nests them
    # under (TileBlock hides them in mBaseTiles; Flex/Cylinder carry UVs).
    def roof_arrays(part)
      inner = part.inner
      base = inner["mBaseTiles"]
      if base.is_a?(Hash) && base["mRoofTiles"].is_a?(Array)
        return [base["mRoofTiles"]]
      end
      full = inner["mFullTiles"]
      if full.is_a?(Hash) && full["mRoofTiles"].is_a?(Array)
        return [full["mRoofTiles"]]
      end
      own = inner["mRoofTiles"]
      own.is_a?(Array) ? [own] : []
    end

    public

    # Decoded events object ({schemaVersion, nextEventUid, events}); the
    # demo writes an empty list.
    def events
      return { "schemaVersion" => 1, "events" => [] } if @events_raw.empty?
      obj = JSON.parse(@events_raw)
      obj.is_a?(Hash) ? obj : { "schemaVersion" => 1, "events" => [] }
    end

    # Decoded map settings object (scroll, encounters, BGM/BGS, battlebacks,
    # time-of-day, camera preset, parallax, screenEffectPresets).
    def settings
      return {} if @settings_raw.empty?
      obj = JSON.parse(@settings_raw)
      obj.is_a?(Hash) ? obj : {}
    end
  end

  # A ground layer part's tile grid: mWidth x mHeight entries of
  # mCompactTiles[{mData}], row-major.
  #
  # mData packs two fields: the high 16 bits select the part's mTilesetNames
  # slot (0 is always $Transparent/empty), the low 16 bits the cell index into
  # that sheet's uniform tile grid (verified by rendering map1's ground layer
  # against MV_Outside_A2's 16x12 sheet: a coherent map comes out). 0x10000 is
  # the empty cell.
  class GroundGrid
    EMPTY = 0x10000
    SLOT_SHIFT = 16
    CELL_MASK = 0xffff
    # Fence auto-connect marker in the slot field (P2dFenceBlockPartModel
    # carries mAutoFenceInfo; its face tiles name a sheet with this bit set
    # and a pattern id the static renderer does not decode).
    AUTO_FLAG = 0x8000
    SLOT_MASK = 0x7fff

    attr_reader :width, :height, :tiles, :tileset_names

    def initialize(part)
      inner = part.inner
      @width = inner["mWidth"] || 0
      @height = inner["mHeight"] || 0
      @tiles = (inner["mCompactTiles"] || []).map { |t| t["mData"] || 0 }
      @tileset_names = inner["mTilesetNames"] || []
    end

    def self.slot_of(v)
      (v >> SLOT_SHIFT) & SLOT_MASK
    end

    def self.auto_of(v)
      ((v >> SLOT_SHIFT) & AUTO_FLAG) != 0
    end

    def self.cell_of(v)
      v & CELL_MASK
    end

    def at(x, y)
      return nil if x < 0 || y < 0 || x >= @width || y >= @height
      @tiles[y * @width + x]
    end

    def empty_at?(x, y)
      v = at(x, y)
      v.nil? || v == EMPTY
    end

    # [tileset_name, cell] for a non-empty cell, else nil. Slot 0
    # ($Transparent) and unknown slots resolve to nil -- nothing to draw.
    def tile_at(x, y)
      v = at(x, y)
      return nil if v.nil? || v == EMPTY
      name = @tileset_names[GroundGrid.slot_of(v)]
      return nil if name.nil? || name.empty? || name == "$Transparent"
      [name, GroundGrid.cell_of(v)]
    end
  end

  # MV's autotile quarter tables (MIT-licensed corescript Tilemap.js): shape
  # (0-47) -> four [qx, qy] quarter offsets into the kind's sheet block, in
  # quarter-tile units. WATERFALL covers the waterfall kinds' shapes.
  module Autotile
    KIND_SIZE = 48

    # kind/shape split of one A1 low word (MV Tilemap.getAutotileKind/Shape
    # with TILE_ID_A1 = 0: U2U stores the relative id directly).
    def self.kind_shape(v)
      [v / KIND_SIZE, v % KIND_SIZE]
    end

    FLOOR = [
      [[2, 4], [1, 4], [2, 3], [1, 3]], [[2, 0], [1, 4], [2, 3], [1, 3]],
      [[2, 4], [3, 0], [2, 3], [1, 3]], [[2, 0], [3, 0], [2, 3], [1, 3]],
      [[2, 4], [1, 4], [2, 3], [3, 1]], [[2, 0], [1, 4], [2, 3], [3, 1]],
      [[2, 4], [3, 0], [2, 3], [3, 1]], [[2, 0], [3, 0], [2, 3], [3, 1]],
      [[2, 4], [1, 4], [2, 1], [1, 3]], [[2, 0], [1, 4], [2, 1], [1, 3]],
      [[2, 4], [3, 0], [2, 1], [1, 3]], [[2, 0], [3, 0], [2, 1], [1, 3]],
      [[2, 4], [1, 4], [2, 1], [3, 1]], [[2, 0], [1, 4], [2, 1], [3, 1]],
      [[2, 4], [3, 0], [2, 1], [3, 1]], [[2, 0], [3, 0], [2, 1], [3, 1]],
      [[0, 4], [1, 4], [0, 3], [1, 3]], [[0, 4], [3, 0], [0, 3], [1, 3]],
      [[0, 4], [1, 4], [0, 3], [3, 1]], [[0, 4], [3, 0], [0, 3], [3, 1]],
      [[2, 2], [1, 2], [2, 3], [1, 3]], [[2, 2], [1, 2], [2, 3], [3, 1]],
      [[2, 2], [1, 2], [2, 1], [1, 3]], [[2, 2], [1, 2], [2, 1], [3, 1]],
      [[2, 4], [3, 4], [2, 3], [3, 3]], [[2, 4], [3, 4], [2, 1], [3, 3]],
      [[2, 0], [3, 4], [2, 3], [3, 3]], [[2, 0], [3, 4], [2, 1], [3, 3]],
      [[2, 4], [1, 4], [2, 5], [1, 5]], [[2, 0], [1, 4], [2, 5], [1, 5]],
      [[2, 4], [3, 0], [2, 5], [1, 5]], [[2, 0], [3, 0], [2, 5], [1, 5]],
      [[0, 4], [3, 4], [0, 3], [3, 3]], [[2, 2], [1, 2], [2, 5], [1, 5]],
      [[0, 2], [1, 2], [0, 3], [1, 3]], [[0, 2], [1, 2], [0, 3], [3, 1]],
      [[2, 2], [3, 2], [2, 3], [3, 3]], [[2, 2], [3, 2], [2, 1], [3, 3]],
      [[2, 4], [3, 4], [2, 5], [3, 5]], [[2, 0], [3, 4], [2, 5], [3, 5]],
      [[0, 4], [1, 4], [0, 5], [1, 5]], [[0, 4], [3, 0], [0, 5], [1, 5]],
      [[0, 2], [3, 2], [0, 3], [3, 3]], [[0, 2], [1, 2], [0, 5], [1, 5]],
      [[0, 4], [3, 4], [0, 5], [3, 5]], [[2, 2], [3, 2], [2, 5], [3, 5]],
      [[0, 2], [3, 2], [0, 5], [3, 5]], [[0, 0], [1, 0], [0, 1], [1, 1]]
    ].freeze

    WATERFALL = [
      [[2, 0], [1, 0], [2, 1], [1, 1]], [[0, 0], [1, 0], [0, 1], [1, 1]],
      [[2, 0], [3, 0], [2, 1], [3, 1]], [[0, 0], [3, 0], [0, 1], [3, 1]]
    ].freeze

    # Sheet-block origin (bx, by, in tile units) and quarter table for one A1
    # kind at animation frame 0 (MV Tilemap._drawAutotile's A1 branch with
    # waterSurfaceIndex 0 and no waterfall frame advance). Odd kinds >= 4 use
    # the waterfall table; their runtime animation stays a follow-up.
    def self.a1_block(kind)
      case kind
      when 0 then [0, 0, FLOOR]
      when 1 then [0, 3, FLOOR]
      when 2 then [6, 0, FLOOR]
      when 3 then [6, 3, FLOOR]
      else
        tx = kind % 8
        ty = kind / 8
        bx = (tx / 4) * 8
        by = ty * 6 + ((tx / 2) % 2) * 3
        [bx, by, kind.even? ? FLOOR : WATERFALL]
      end
    end

    # Quarter-tile source rects for one A1 low word at frame 0: [[qdx, qdy,
    # qsx, qsy]] in quarter-tile units, or nil when the shape is outside its
    # kind's table.
    def self.a1_quarters(v)
      kind, shape = kind_shape(v)
      bx, by, table = a1_block(kind)
      row = table[shape]
      return nil if row.nil?
      row.each_with_index.map do |(qsx, qsy), i|
        [(i % 2), (i / 2), bx * 2 + qsx, by * 2 + qsy]
      end
    end

    # MV kind bases per sheet (Tilemap.TILE_ID_A1/A3/A4 minus A1's own base):
    # U2u stores the sheet-local kind, MV's branch formulas take the global
    # one. A2 has no entry: the demo bakes A2 ground to flat cells.
    A3_KIND_BASE = 48
    A4_KIND_BASE = 80
    A3_KIND_COUNT = 32
    A4_KIND_COUNT = 48

    # MV's wall autotile table (A3 faces and A4 odd rows), 16 shapes.
    WALL = [
      [[2, 2], [1, 2], [2, 1], [1, 1]], [[0, 2], [1, 2], [0, 1], [1, 1]],
      [[2, 0], [1, 0], [2, 1], [1, 1]], [[0, 0], [1, 0], [0, 1], [1, 1]],
      [[2, 2], [3, 2], [2, 1], [3, 1]], [[0, 2], [3, 2], [0, 1], [3, 1]],
      [[2, 0], [3, 0], [2, 1], [3, 1]], [[0, 0], [3, 0], [0, 1], [3, 1]],
      [[2, 2], [1, 2], [2, 3], [1, 3]], [[0, 2], [1, 2], [0, 3], [1, 3]],
      [[2, 0], [1, 0], [2, 3], [1, 3]], [[0, 0], [1, 0], [0, 3], [1, 3]],
      [[2, 2], [3, 2], [2, 3], [3, 3]], [[0, 2], [3, 2], [0, 3], [3, 3]],
      [[2, 0], [3, 0], [2, 3], [3, 3]], [[0, 0], [3, 0], [0, 3], [3, 3]]
    ].freeze

    # Quarter-tile rects for one A3 low word (MV A3 branch, wall table).
    def self.a3_quarters(v)
      kind, shape = kind_shape(v)
      return nil unless kind < A3_KIND_COUNT
      table = WALL
      row = table[shape]
      return nil if row.nil?
      mv_kind = kind + A3_KIND_BASE
      tx = mv_kind % 8
      ty = mv_kind / 8
      bx = tx * 2
      by = (ty - 6) * 2
      row.each_with_index.map do |(qsx, qsy), i|
        [(i % 2), (i / 2), bx * 2 + qsx, by * 2 + qsy]
      end
    end

    # Quarter-tile rects for one A4 low word (MV A4 branch: wall table on odd
    # rows, floor table on even ones).
    def self.a4_quarters(v)
      kind, shape = kind_shape(v)
      return nil unless kind < A4_KIND_COUNT
      mv_kind = kind + A4_KIND_BASE
      tx = mv_kind % 8
      ty = mv_kind / 8
      bx = tx * 2
      by = ((ty - 10) * 5 + (ty.odd? ? 1 : 0)) / 2
      table = ty.odd? ? WALL : FLOOR
      row = table[shape]
      return nil if row.nil?
      row.each_with_index.map do |(qsx, qsy), i|
        [(i % 2), (i / 2), bx * 2 + qsx, by * 2 + qsy]
      end
    end

    # Quarter-tile rects for one low word on an autotile sheet (A1 water,
    # A3/A4 walls, frame 0), or nil for flat sheets and out-of-range
    # kind/shapes. The one place the per-sheet encoding lives: the renderer
    # and the checks both go through here.
    def self.quarters_for(type, v)
      case type
      when "A1" then a1_quarters(v)
      when "A3" then a3_quarters(v)
      when "A4" then a4_quarters(v)
      end
    end

    # Whether a sheet type holds kind*48+shape autotile ids (as opposed to
    # flat sheet cells).
    def self.autotile?(type)
      type == "A1" || type == "A3" || type == "A4"
    end
  end

  # ---------------------------------------------------------------------------
  # img/tilesets/U2U/<Name>/settings.json -- one tileset's type, sheet size,
  # passability flags and chip UV groups, plus manifest.json {id, provider}.
  #
  # Cell -> flag rules below are per sheet type, confirmed against the demo's
  # own sheets: A2 ground autotiles group 2x3-cell terrains in row-major
  # order ((x/2) + (y/3)*8 over the 16x12 sheet); B sheets carry one flag per
  # cell in sheet order. A1/A5/D sheets mix group shapes, so cell_flag only
  # answers the direct-index case and returns nil otherwise -- flag semantics
  # (which bit blocks movement) are still unmodeled.
  class TilesetSettings
    # A2 autotile terrain block: 2 columns x 3 rows of cells per group.
    A2_GROUP_W = 2
    A2_GROUP_H = 3

    attr_reader :raw, :tileset_name, :tileset_type, :tileset_mode,
                :sheet_w, :sheet_h, :passage_flags

    def self.parse(data)
      new(data)
    end

    def initialize(data)
      obj = JSON.parse(data)
      raise Error, "settings.json: expected object" unless obj.is_a?(Hash)
      @raw = obj
      @tileset_name = obj["tilesetName"] || ""
      @tileset_type = obj["tilesetType"] || ""
      @tileset_mode = obj["tilesetMode"] || ""
      size = obj["tilesetSize"] || {}
      @sheet_w = size["x"] || 0
      @sheet_h = size["y"] || 0
      @passage_flags = obj["passageFlags"] || []
    end

    # The raw passage flag for one sheet cell id, or nil when the sheet type
    # has no verified cell mapping.
    def cell_flag(cell)
      return nil if @sheet_w <= 0
      x = cell % @sheet_w
      y = cell / @sheet_w
      return nil if x < 0 || y < 0 || x >= @sheet_w || y >= @sheet_h
      case @tileset_type
      when "A2"
        groups_per_row = @sheet_w / A2_GROUP_W
        @passage_flags[(x / A2_GROUP_W) + (y / A2_GROUP_H) * groups_per_row]
      when "B"
        @passage_flags[cell]
      end
    end
  end

  # ---------------------------------------------------------------------------
  # A whole project: the marker plus data files on demand, addressed the way
  # the runtime needs them (editor id -> P2dMap file).
  class Project
    attr_reader :dir, :marker, :map_infos, :system

    # Whether `dir` holds a U2U project: the game.rmu2uproject marker the
    # demo's own new-project flow writes (every demo project has one).
    def self.project?(dir)
      File.exist?("#{dir}/game.rmu2uproject")
    end

    def initialize(dir)
      @dir = dir
      @maps = {}
      @tilesets = {}
      @marker = Marker.parse(read("game.rmu2uproject"))
      @map_infos = MapInfos.parse(read("data/MapInfos.json"))
      sys_path = "#{dir}/data/System.json"
      @system = System.parse(read("data/System.json")) if File.exist?(sys_path)
    end

    def read(rel)
      path = "#{@dir}/#{rel}"
      File.open(path, "rb") { |f| f.read }
    end

    # One tileset's settings by its mTilesetNames entry ("U2U/MV_Outside_A2"
    # -> img/tilesets/U2U/MV_Outside_A2/settings.json), or nil for
    # $Transparent/empty names and missing files.
    def tileset(name)
      return nil if name.nil? || name.empty? || name == "$Transparent"
      @tilesets[name] ||= begin
        TilesetSettings.parse(read("img/tilesets/#{name}/settings.json"))
      rescue SystemCallError, Error
        nil
      end
    end

    # The sheet PNG path for an mTilesetNames entry, or nil when there is
    # none (the file is named after its folder: <Name>/<Name>.png).
    def tileset_image(name)
      return nil if name.nil? || name.empty? || name == "$Transparent"
      base = name.split("/").last
      rel = "img/tilesets/#{name}/#{base}.png"
      File.exist?("#{@dir}/#{rel}") ? rel : nil
    end

    def title
      t = @system ? @system.game_title : ""
      t = File.basename(@dir) if t.strip.empty?
      t
    end

    def map(id)
      @maps[id] ||= P2dMap.parse(read("data/#{MapInfos.filename(id)}"))
    end
  end
end
