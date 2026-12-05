# Unit tests for mruby-rpgu2u's JSON reader and U2U data classes, against
# small synthetic blobs.
#
# The full formats (MapInfos/System/P2dMap/tileset settings.json) are validated
# against a real demo project instead of synthetic fixtures here --
# scripts/rpgu2u/testbed_check.rb drives this exact mrblib source under CRuby
# over a genuine demo project, the way scripts/wolf/testbed_check.rb does for
# the WOLF RPG Editor layer.

# ---- JSON -------------------------------------------------------------------

assert "U2u::JSON parses objects, arrays, scalars" do
  v = U2u::JSON.parse('{"a":1,"b":[true,false,null],"c":"x","d":1.5,"e":-2e3}')
  assert_equal 1, v["a"]
  assert_equal [true, false, nil], v["b"]
  assert_equal "x", v["c"]
  assert_equal 1.5, v["d"]
  assert_equal(-2000.0, v["e"])
end

assert "U2u::JSON handles escapes and unicode" do
  v = U2u::JSON.parse('"a\\"b\\n\\u65e5\\u672c"')
  assert_equal "a\"b\n日本", v
end

assert "U2u::JSON folds surrogate pairs" do
  v = U2u::JSON.parse('"\\ud83d\\ude00"')
  assert_equal "\u{1F600}", v
end

assert "U2u::JSON rejects trailing data and bad literals" do
  assert_raise(U2u::Error) { U2u::JSON.parse('{} {}') }
  assert_raise(U2u::Error) { U2u::JSON.parse('{') }
  assert_raise(U2u::Error) { U2u::JSON.parse('nul') }
  assert_raise(U2u::Error) { U2u::JSON.parse('01') }
end

assert "U2u::JSON keeps the last duplicate key" do
  assert_equal({ "a" => 2 }, U2u::JSON.parse('{"a":1,"a":2}'))
end

# ---- Marker -----------------------------------------------------------------

assert "U2u::Marker reads the magic line and locale" do
  m = U2u::Marker.parse("RPGU2U 1.0.0/20\n{\"updatedAt\":\"2026-12-05T01:15:03Z\",\"baseLocale\":\"ja_JP\"}\n")
  assert_equal "1.0.0/20", m.version
  assert_equal "ja_JP", m.base_locale
end

assert "U2u::Marker rejects a bad magic" do
  assert_raise(U2u::Error) { U2u::Marker.parse("NOPE 1\n{}") }
end

# ---- MapInfos ---------------------------------------------------------------

assert "U2u::MapInfos skips the null slot and names files" do
  infos = U2u::MapInfos.parse('{"nextMapUid":73,"maps":[null,{"id":1,"name":"A","parentId":0,"order":1,"expanded":false,"scrollX":0.0,"scrollY":0.0,"mapUid":71}]}')
  assert_equal 73, infos.next_map_uid
  assert_equal 1, infos.entries.size
  assert_equal 71, infos.entry(1).map_uid
  assert_equal "P2dMap001.json", U2u::MapInfos.filename(1)
  assert_equal "P2dMap012.json", U2u::MapInfos.filename(12)
end

# ---- System -----------------------------------------------------------------

assert "U2u::System surfaces title, start and screen size" do
  sys = U2u::System.parse('{"gameTitle":"T","locale":"ja_JP","startMapId":1,"startX":8,"startY":6,"switches":[null,"a"],"variables":[null,"b"],"advanced":{"screenWidth":816,"screenHeight":624}}')
  assert_equal "T", sys.game_title
  assert_equal [1, 8, 6], [sys.start_map_id, sys.start_x, sys.start_y]
  assert_equal 816, sys.screen_width
  assert_equal 624, sys.screen_height
end

# ---- P2dMap -----------------------------------------------------------------

assert "U2u::P2dMap decodes the double-encoded layers" do
  tiles = (0...4).map { |i| "{\"mData\":#{i == 0 ? 65536 : 0x10000 + i}}" }.join(",")
  inner = "{\"mName\":\"Ground_Layer1\",\"mTilesetNames\":[\"$Transparent\",\"U2U/S\"],\"mWidth\":2,\"mHeight\":2,\"mCompactTiles\":[#{tiles}]}"
  outer = "{\"version\":3,\"objects\":[{\"id\":0,\"typeName\":\"P2dGroundPartModel\",\"data\":" +
          inner.inspect + "}],\"references\":[],\"roots\":{\"compactGroundLayers\":[0]}," +
          "\"mapDisplayName\":\"M\",\"mapWidth\":2,\"mapHeight\":2,\"events\":\"{\\\"schemaVersion\\\":1,\\\"events\\\":[null]}\"," +
          "\"mapSettings\":\"{\\\"scrollType\\\":1}\",\"mapUid\":71}"
  map = U2u::P2dMap.parse(outer)
  assert_equal "M", map.display_name
  assert_equal [2, 2], [map.width, map.height]
  g = U2u::GroundGrid.new(map.ground_layers[0])
  assert_true g.empty_at?(0, 0)
  assert_false g.empty_at?(1, 0)
  assert_equal ["U2U/S", 1], g.tile_at(1, 0)
  assert_equal nil, g.tile_at(0, 0)
  assert_equal 1, U2u::GroundGrid.slot_of(0x10001)
  assert_equal 1, U2u::GroundGrid.cell_of(0x20001)
  assert_equal 1, map.events["schemaVersion"]
  assert_equal 1, map.settings["scrollType"]
end

assert "U2u::Autotile splits kind/shape and builds quarters" do
  assert_equal [6, 0], U2u::Autotile.kind_shape(288)
  assert_equal [5, 1], U2u::Autotile.kind_shape(241)
  q = U2u::Autotile.a1_quarters(288)
  assert_equal [[0, 0, 18, 10], [1, 0, 17, 10], [0, 1, 18, 9], [1, 1, 17, 9]], q
  assert_equal nil, U2u::Autotile.a1_quarters(5 * 48 + 16)
  # A3 kind 11 + shape 5: MV kind 59 (tx 3, ty 7) -> block (6, 2), wall row 5
  q3 = U2u::Autotile.a3_quarters(11 * 48 + 5)
  assert_equal [[0, 0, 12, 6], [1, 0, 15, 6], [0, 1, 12, 5], [1, 1, 15, 5]], q3
  assert_equal nil, U2u::Autotile.a3_quarters(32 * 48)
  # A4 kind 20 shape 0: MV kind 100 (tx 4, ty 12, even) -> block (8, 5), floor row 0
  q4 = U2u::Autotile.a4_quarters(20 * 48)
  assert_equal [[0, 0, 18, 14], [1, 0, 17, 14], [0, 1, 18, 13], [1, 1, 17, 13]], q4
  assert_equal nil, U2u::Autotile.a4_quarters(48 * 48)
  # quarters_for dispatches per sheet type; autotile? marks the kind/shape sheets
  assert_equal q, U2u::Autotile.quarters_for("A1", 288)
  assert_equal q3, U2u::Autotile.quarters_for("A3", 11 * 48 + 5)
  assert_equal q4, U2u::Autotile.quarters_for("A4", 20 * 48)
  assert_equal nil, U2u::Autotile.quarters_for("B", 21)
  assert_true U2u::Autotile.autotile?("A1")
  assert_true U2u::Autotile.autotile?("A3")
  assert_true U2u::Autotile.autotile?("A4")
  assert_false U2u::Autotile.autotile?("B")
  assert_false U2u::Autotile.autotile?("A2")
end

assert "U2u::GroundGrid masks the fence auto-connect flag" do
  assert_equal 1, U2u::GroundGrid.slot_of((1 << 16) | 64)
  assert_false U2u::GroundGrid.auto_of((1 << 16) | 64)
  assert_equal 1, U2u::GroundGrid.slot_of((0x8001 << 16) | 718)
  assert_true U2u::GroundGrid.auto_of((0x8001 << 16) | 718)
  assert_equal 718, U2u::GroundGrid.cell_of((0x8001 << 16) | 718)
end

assert "U2u::TilesetSettings maps cells to flags" do
  a2 = U2u::TilesetSettings.parse('{"tilesetName":"U2U/A2","tilesetType":"A2","tilesetMode":"Area","tilesetSize":{"x":16,"y":12},"passageFlags":[1536,1,2,3,4,5,6,7,3648]}')
  assert_equal 1536, a2.cell_flag(0)
  assert_equal 1536, a2.cell_flag(33)
  assert_equal 3648, a2.cell_flag(48)
  b = U2u::TilesetSettings.parse('{"tilesetName":"U2U/B","tilesetType":"B","tilesetMode":"Area","tilesetSize":{"x":16,"y":16},"passageFlags":[0,7]}')
  assert_equal 7, b.cell_flag(1)
  assert_equal nil, b.cell_flag(5)
  a1 = U2u::TilesetSettings.parse('{"tilesetName":"U2U/A1","tilesetType":"A1","tilesetMode":"Area","tilesetSize":{"x":16,"y":12},"passageFlags":[2063]}')
  assert_equal nil, a1.cell_flag(0)
end

assert "U2u::P2dMap resolves set children and roof patches" do
  ref = '{"ownerId":7,"propertyPath":"mParts.Array.data[0]","targetId":8}'
  child = '{"id":8,"typeName":"P2dTileBlockPartModel","data":"{\\"mOffset\\":{\\"x\\":1.0,\\"y\\":0.0,\\"z\\":0.0},\\"mTilesetNames\\":[\\"$Transparent\\",\\"U2U/B\\"],\\"mBaseTiles\\":{\\"mRoofTiles\\":[{\\"mOffset\\":{\\"x\\":0.0,\\"y\\":0.0,\\"z\\":1.0},\\"mData\\":65537}]}}"}'
  set = '{"id":7,"typeName":"P2dSetPartModel","data":"{\\"mOffset\\":{\\"x\\":20.0,\\"y\\":34.0,\\"z\\":2.0},\\"mParts\\":[{\\"instanceID\\":-1}]}"}'
  ground = '{"id":0,"typeName":"P2dGroundPartModel","data":"{\\"mName\\":\\"G\\",\\"mTilesetNames\\":[\\"$Transparent\\"],\\"mWidth\\":1,\\"mHeight\\":1,\\"mCompactTiles\\":[{\\"mData\\":65536}]}"}'
  outer = "{\"version\":3,\"objects\":[#{ground},#{set},#{child}],\"references\":[#{ref}],\"roots\":{\"parts\":[7,0],\"compactGroundLayers\":[0]},\"mapDisplayName\":\"M\",\"mapWidth\":1,\"mapHeight\":1,\"events\":\"{}\",\"mapSettings\":\"{}\",\"mapUid\":1}"
  map = U2u::P2dMap.parse(outer)
  kids = map.children_of(7)
  assert_equal [8], kids.map(&:id)
  patches = map.roof_patches
  assert_equal 1, patches.size
  p = patches[0]
  assert_equal [21.0, 34.0, 3.0], [p.x, p.y, p.z]
  assert_equal "U2U/B", p.name
  assert_equal 1, p.cell
  assert_equal nil, p.uv
end
