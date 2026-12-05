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
  inner = '{"mName":"Ground_Layer1","mWidth":2,"mHeight":1,"mCompactTiles":[{"mData":65536},{"mData":0}]}'
  outer = '{"version":3,"objects":[{"id":0,"typeName":"P2dGroundPartModel","data":' +
          inner.inspect + '}],"references":[],"roots":{"compactGroundLayers":[0]},' +
          '"mapDisplayName":"M","mapWidth":2,"mapHeight":1,"events":"{\\"schemaVersion\\":1,\\"events\\":[null]}",' +
          '"mapSettings":"{\\"scrollType\\":1}","mapUid":71}'
  map = U2u::P2dMap.parse(outer)
  assert_equal "M", map.display_name
  assert_equal [2, 1], [map.width, map.height]
  g = U2u::GroundGrid.new(map.ground_layers[0])
  assert_true g.empty_at?(0, 0)
  assert_false g.empty_at?(1, 0)
  assert_equal 1, map.events["schemaVersion"]
  assert_equal 1, map.settings["scrollType"]
end
