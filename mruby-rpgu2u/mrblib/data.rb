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
  # mCompactTiles[{mData}], row-major. mData is a bitfield (0x10000 = empty).
  class GroundGrid
    EMPTY = 0x10000

    attr_reader :width, :height, :tiles

    def initialize(part)
      inner = part.inner
      @width = inner["mWidth"] || 0
      @height = inner["mHeight"] || 0
      @tiles = (inner["mCompactTiles"] || []).map { |t| t["mData"] || 0 }
    end

    def at(x, y)
      return nil if x < 0 || y < 0 || x >= @width || y >= @height
      @tiles[y * @width + x]
    end

    def empty_at?(x, y)
      v = at(x, y)
      v.nil? || v == EMPTY
    end
  end

  # ---------------------------------------------------------------------------
  # img/tilesets/U2U/<Name>/settings.json -- one tileset's type, sheet size,
  # passability flags and chip UV groups, plus manifest.json {id, provider}.
  class TilesetSettings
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
      @marker = Marker.parse(read("game.rmu2uproject"))
      @map_infos = MapInfos.parse(read("data/MapInfos.json"))
      sys_path = "#{dir}/data/System.json"
      @system = System.parse(read("data/System.json")) if File.exist?(sys_path)
    end

    def read(rel)
      path = "#{@dir}/#{rel}"
      File.open(path, "rb") { |f| f.read }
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
