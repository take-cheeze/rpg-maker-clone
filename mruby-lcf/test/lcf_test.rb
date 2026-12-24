# Spelled as expressions: a 32-bit mrb_int parser negates the literal 2147483648 (a bignum there), and mruby's float
# reader flushes a subnormal literal to zero.
INT32_MIN = -2147483647 - 1
SUBNORMAL_MIN = 2.0 ** -1074

assert 'Read BER number' do
  [
    [0x7f, "\x7f"],
    [0x80, "\x81\x00"],
    [-1, "\x8f\xff\xff\xff\x7f"],
  ].each do |num, data|
    s = StringIO.new(data)
    assert_equal num, LCF.read_ber(s)
    assert_true s.eof?
  end
end

assert 'Read BER number folds the sign without pack' do
  # Every value with bit 31 set overflows a 32-bit `mrb_int` while it is being
  # accumulated, so on the browser/Emscripten build (and Wio, and PSP) it is a
  # bignum by the time the sign is folded in. Folding it with
  # `[ret].pack('L').unpack1('l')` raised `RangeError: integer out of range`
  # there -- New Game died on the first command list carrying a -1 parameter,
  # which is every real project -- so the fold is plain arithmetic instead.
  assert_equal(-1, LCF.read_ber(StringIO.new("\x8f\xff\xff\xff\x7f")))
  assert_equal(-2, LCF.read_ber(StringIO.new("\x8f\xff\xff\xff\x7e")))
  # The extremes of the signed 32-bit range the format stores.
  assert_equal(INT32_MIN, LCF.read_ber(StringIO.new("\x88\x80\x80\x80\x00")))
  assert_equal(2147483647, LCF.read_ber(StringIO.new("\x87\xff\xff\xff\x7f")))
  # Only the low 32 bits are significant, exactly as the pack fold behaved: a
  # (malformed) encoding wider than five groups keeps its bottom 32 bits rather
  # than growing without bound.
  assert_equal 1, LCF.read_ber(StringIO.new("\x81\x80\x80\x80\x80\x01"))
end

assert 'LCF.ber_value decodes what read_ber does' do
  ["\x7f", "\x81\x00", "\x8f\xff\xff\xff\x7f", "\x88\x80\x80\x80\x00",
   "\x87\xff\xff\xff\x7f", "\x81\x80\x80\x80\x80\x01", "\x05\x09"].each do |data|
    assert_equal LCF.read_ber(StringIO.new(data)), LCF.ber_value(data)
  end
  assert_raise(RuntimeError) { LCF.ber_value("\xff") }
  assert_raise(RuntimeError) { LCF.ber_value("") }
end

assert "cp932 to unicode" do
  assert_equal "あ", LCF.cp932_to_utf8("\x82\xa0")
  assert_equal "あああ", LCF.cp932_to_utf8("\x82\xa0\x82\xa0\x82\xa0")
  assert_equal "AあA", LCF.cp932_to_utf8("A\x82\xa0A")
  assert_equal "LcfDataBase", LCF.cp932_to_utf8("LcfDataBase")
end

assert "cp932 to unicode degrades on unmappable bytes instead of crashing" do
  # A truncated double-byte sequence (lead byte 0x82 with no trailing byte)
  # must not abort the process; it decodes to the replacement character.
  assert_equal "�", LCF.cp932_to_utf8("\x82")
  assert_equal "A�", LCF.cp932_to_utf8("A\x82")
  # A lead byte followed by more text consumes its (invalid) trailing byte so
  # the rest of the string is still decoded correctly.
  assert_equal "�あ", LCF.cp932_to_utf8("\x82\x00\x82\xa0")
end

# The table layout: single bytes, the computed user-defined area, and
# best-fit code points that only encode. scripts/cp932_tables_check.rb covers
# every input; these pin the real transcoders to it.
assert "cp932 to unicode across the table layout" do
  assert_equal "ｱ", LCF.cp932_to_utf8("\xb1")
  assert_equal "\u{e000}\u{e0bb}\u{e757}", LCF.cp932_to_utf8("\xf0\x40\xf0\xfc\xf9\xfc")
  assert_equal "�", LCF.cp932_to_utf8("\xf0\x7f")
  assert_equal "\\A", LCF.cp932_to_utf8("\x5c\x41")
end

assert "unicode to cp932" do
  assert_equal "\x82\xa0A\xb1", LCF.utf8_to_cp932("あAｱ")
  assert_equal "\xf0\x40\xf0\xfc\xf9\xfc", LCF.utf8_to_cp932("\u{e000}\u{e0bb}\u{e757}")
  # Best fit: several code points share one CP932 code.
  assert_equal "\x5cA", LCF.utf8_to_cp932("¥À")
  assert_equal "?", LCF.utf8_to_cp932("\u{1f600}")
end

# ---- LCF binary format encoders (mirror the on-disk layout) ----------------
# These let the parser be exercised against synthetic, self-consistent data.
def lcf_ber(n)
  # A negative n is its 32-bit two's complement, five groups; arithmetic shifts
  # keep every value inside a 32-bit mrb_int.
  if n < 0
    return [((n >> 28) & 0x0f) | 0x80, ((n >> 21) & 0x7f) | 0x80, ((n >> 14) & 0x7f) | 0x80,
            ((n >> 7) & 0x7f) | 0x80, n & 0x7f].pack('C*')
  end
  out = [n & 0x7f]
  n >>= 7
  while n > 0
    out.unshift((n & 0x7f) | 0x80)
    n >>= 7
  end
  out.pack('C*')
end

def lcf_field(idx, bytes); lcf_ber(idx) + lcf_ber(bytes.bytesize) + bytes; end
def lcf_int_field(idx, v); lcf_field(idx, lcf_ber(v)); end
def lcf_str_field(idx, s); lcf_field(idx, s); end
def lcf_shorts_field(idx, arr); lcf_field(idx, arr.pack('v*')); end
def lcf_array1d(fields); fields.join + lcf_ber(0); end

def lcf_array2d(entries) # entries: array of [id, array1d_bytes]
  body = lcf_ber(entries.size)
  entries.each { |id, b| body += lcf_ber(id) + b }
  body
end

def lcf_tree(maps, selected)
  body = lcf_ber(maps.size)
  maps.each { |m| body += lcf_ber(m) }
  body + lcf_ber(selected)
end

def lcf_file(hdr, body); StringIO.new(lcf_ber(hdr.bytesize) + hdr + body); end

assert "LCF::Database nested Array2D actor table + int16_array status" do
  actor = lcf_array1d([lcf_str_field(1, "Hero"),
                       lcf_field(31, [10, 20, 30, 40, 50, 60].pack('v*'))])
  db = LCF::Database.new(lcf_file("LcfDataBase",
    lcf_array1d([lcf_field(11, lcf_array2d([[1, actor]]))])))
  assert_equal "Hero", db[:player][1][:name]
  st = db[:player][1][:status]
  assert_equal 10, st[:max_hp]
  assert_equal 60, st[:agi]
end

assert "LCF::Database chipset passability table (int8_array)" do
  chip = lcf_array1d([lcf_str_field(2, "World"),
                      lcf_field(4, "\x0f\x00\x08")])
  db = LCF::Database.new(lcf_file("LcfDataBase",
    lcf_array1d([lcf_field(20, lcf_array2d([[1, chip]]))])))
  assert_equal "World", db[:chipset][1][:chipset_name]
  assert_equal [0x0f, 0x00, 0x08], db[:chipset][1][:passable_data_lower]
end

assert "LCF::MapTree multi-part parse exposes start position" do
  props = lcf_array2d([[1, lcf_array1d([lcf_str_field(1, "MAP1")])]])
  tree = lcf_tree([1], 1)
  initial = lcf_array1d([lcf_int_field(1, 1), lcf_int_field(2, 5),
                         lcf_int_field(3, 7)])
  lmt = LCF::MapTree.new(lcf_file("LcfMapTree", props + tree + initial))
  assert_equal 1, lmt[:initial][:initial_map_id]
  assert_equal 5, lmt[:initial][:initial_x]
  assert_equal 7, lmt[:initial][:initial_y]
  assert_equal [1], lmt[:tree].maps
  assert_equal "MAP1", lmt[:map_properties][1][:name]
end

assert "section-based files read from their bytes (LCF.source's mapped path)" do
  actor = lcf_array1d([lcf_str_field(1, "Hero")])
  db = LCF::Database.new(lcf_ber("LcfDataBase".bytesize) + "LcfDataBase" +
    lcf_array1d([lcf_field(11, lcf_array2d([[1, actor]]))]))
  assert_equal "Hero", db[:player][1][:name]

  props = lcf_array2d([[1, lcf_array1d([lcf_str_field(1, "MAP1")])]])
  initial = lcf_array1d([lcf_int_field(1, 1), lcf_int_field(2, 5),
                         lcf_int_field(3, 7)])
  lmt = LCF::MapTree.new(lcf_ber("LcfMapTree".bytesize) + "LcfMapTree" +
    props + lcf_tree([1], 1) + initial)
  assert_equal 5, lmt[:initial][:initial_x]
  assert_equal "MAP1", lmt[:map_properties][1][:name]
  assert_equal [1], lmt[:tree].maps
  assert_equal 1, lmt[:tree].selected_id
end

assert "LCF::Database item armour option flags (chunks 25-28) and equip animation" do
  # 使用時アニメ (chunk 70) is an object list; its weapon fields (3/4/12) come
  # from the item page, so the shared BATTLER_ANIMATION union must decode them.
  equip_anim = lcf_array1d([lcf_int_field(3, 2), lcf_int_field(4, 5),
                            lcf_int_field(12, 4)])
  item = lcf_array1d([lcf_str_field(1, "Shield"),
                      lcf_field(25, "\x01"), lcf_field(26, "\x00"),
                      lcf_field(27, "\x01"), lcf_field(28, "\x01"),
                      lcf_field(70, lcf_array2d([[1, equip_anim]]))])
  db = LCF::Database.new(lcf_file("LcfDataBase",
    lcf_array1d([lcf_field(13, lcf_array2d([[1, item]]))]))) # item = chunk 13
  assert_equal "Shield", db[:item][1][:name]
  assert_true db[:item][1][:prevent_critical]
  assert_false db[:item][1][:raise_evasion]
  assert_true db[:item][1][:half_sp_cost]
  assert_true db[:item][1][:no_terrain_damage]
  a = db[:item][1][:animation_data][1]
  assert_equal 2, a[:weapon_cba]
  assert_equal 5, a[:weapon]
  assert_equal 4, a[:speed]
end

assert "LCF::Database battle-commands table (chunk 29 -- name + type)" do
  # RPG2003's database-wide Battle Commands list: a singleton struct (not a
  # table) whose own field 10 holds the actual name+type entries an actor's
  # or class's `battle_commands` ids (field 80) index into.
  cmd1 = lcf_array1d([lcf_str_field(1, "Attack"), lcf_int_field(2, 0)])
  cmd2 = lcf_array1d([lcf_str_field(1, "Cast Fire"), lcf_int_field(2, 2)])
  battlecommands = lcf_array1d([lcf_field(10, lcf_array2d([[1, cmd1], [2, cmd2]]))])
  db = LCF::Database.new(lcf_file("LcfDataBase",
    lcf_array1d([lcf_field(29, battlecommands)])))
  assert_equal "Attack", db[:battlecommands][:commands][1][:name]
  assert_equal 0, db[:battlecommands][:commands][1][:type]
  assert_equal "Cast Fire", db[:battlecommands][:commands][2][:name]
  assert_equal 2, db[:battlecommands][:commands][2][:type]
end

assert "LCF::Database battle-commands table decodes battle_type (chunk 29 field 7)" do
  # BattleType picks RPG2003's alternate sprite/gauge battle-screen
  # presentation over RPG2000's status-window-only one -- 0 traditional, 1
  # alternative, 2 gauge (lcf::rpg::BattleCommands::BattleType). A database
  # that never sets field 7 at all (every RPG2000 file) defaults to 0.
  gauge = lcf_array1d([lcf_int_field(7, 2)])
  db = LCF::Database.new(lcf_file("LcfDataBase",
    lcf_array1d([lcf_field(29, gauge)])))
  assert_equal 2, db[:battlecommands][:battle_type]

  bare = lcf_array1d([lcf_field(10, lcf_array2d([]))])
  db2 = LCF::Database.new(lcf_file("LcfDataBase",
    lcf_array1d([lcf_field(29, bare)])))
  assert_equal 0, db2[:battlecommands][:battle_type]
end

assert "LCF::Database battle-commands table decodes placement (chunk 29 field 2)" do
  # Where a living party member's battle sprite sits in the alternative/gauge
  # layouts -- 0 manual (the actor's own database battle_x/battle_y), 1
  # automatic (a grid formula, not yet implemented in mruby-rpg2k). A
  # database that never sets field 2 (every RPG2000 file, and most RPG2003
  # ones too) defaults to 0/manual.
  automatic = lcf_array1d([lcf_int_field(2, 1)])
  db = LCF::Database.new(lcf_file("LcfDataBase",
    lcf_array1d([lcf_field(29, automatic)])))
  assert_equal 1, db[:battlecommands][:placement]

  bare = lcf_array1d([lcf_field(10, lcf_array2d([]))])
  db2 = LCF::Database.new(lcf_file("LcfDataBase",
    lcf_array1d([lcf_field(29, bare)])))
  assert_equal 0, db2[:battlecommands][:placement]
end

assert "LCF::Array1D#key? distinguishes an absent chunk from a present one" do
  row = LCF::Array1D.new(lcf_array1d([lcf_int_field(1, 5), lcf_int_field(3, 0)]),
                         { elements: { 1 => { name: :a, type: :int },
                                       3 => { name: :b, type: :int } } })
  assert_true row.key?(1)
  # Present but zero-valued: still counts as physically written.
  assert_true row.key?(3)
  assert_false row.key?(2)
end

assert "int16 unpack format comes from the schema: default signed, 'S<*' unsigned" do
  # 0xffff then 1, little-endian: signed reads -1, the schema's 'S<*' reads 65535.
  bytes = "\xff\xff\x01\x00"
  assert_equal [-1, 1], LCF.to_rb(bytes, { type: :int16_array })
  assert_equal [-1, 1], LCF.to_rb(bytes, { type: :int16_array, format: 's<*' })
  assert_equal [65535, 1], LCF.to_rb(bytes, { type: :int16_array, format: 'S<*' })
  # The encoder masks to 16 bits, so both readers see the same bytes back.
  assert_equal bytes, LCF.encode([65535, 1], :int16_array)
  assert_equal [65535, 1], LCF.to_rb(LCF.encode([65535, 1], :int16_array),
                                     { type: :int16_array, format: 'S<*' })
end

assert 'an :int16_array template the schema never names raises' do
  assert_raise(ArgumentError) { LCF.to_rb("\x01\x00", { type: :int16_array, format: 'n*' }) }
end

assert "LCF::Array1D#int16_values uses the field's schema format" do
  row = LCF::Array1D.new(
    lcf_array1d([lcf_shorts_field(31, [-1, 1])]),
    { elements: { 31 => { name: :raw, type: :int16_array, format: 'S<*' } } })
  assert_equal [65535, 1], row.int16_values(31)
end

assert "LCF::Array1D#int16_values reads a raw short array past a named field read" do
  # Chunk 31 with a two-level parameter curve (six shorts per level); the named
  # `status` accessor only surfaces the first row, int16_values sees all of it.
  status = [10, 5, 3, 2, 1, 4, 20, 10, 6, 4, 2, 8]
  row = LCF::Array1D.new(
    lcf_array1d([lcf_shorts_field(31, status)]),
    { elements: { 31 => { name: :status, type: :int16_array,
                          order: [:max_hp, :max_mp, :atk, :def, :int, :agi] } } })
  assert_equal 10, row[:status][:max_hp]        # named read: level 1 only
  assert_equal status, row.int16_values(31)   # raw: the whole curve
  assert_nil row.int16_values(99)             # absent chunk
  # A schema field name is reflected by #field? (and LCF.field?), so callers
  # can probe for an optional section (e.g. the item table) instead of
  # rescuing a failed read. Fields are not methods: respond_to? says no.
  assert_true row.field?(:status)
  assert_false row.field?(:no_such_field)
  assert_true LCF.field?(row, :status)
  assert_false LCF.field?(nil, :status)
  assert_false row.respond_to?(:status)
end

assert "LCF absent-field defaults: a lambda default is evaluated, not returned raw" do
  row = LCF::Array1D.new(
    lcf_array1d([lcf_int_field(1, 7)]),
    { elements: { 1 => { name: :present, type: :int, default: 0 },
                  2 => { name: :lazy,    type: :int, default: -> { 42 } },
                  3 => { name: :static,  type: :int, default: 5 } } })
  assert_equal 7, row[:present] # a present chunk decodes normally
  assert_equal 42, row[:lazy]    # absent + callable default -> its called value
  assert_equal 5, row[:static]  # absent + plain default -> the value itself
end

assert "LCF edition-dependent helpers are callable as module methods (used by lazy defaults)" do
  # The real schema uses the Symbols `:level_max` / `:exp_default` as lazy
  # defaults (LCF.edition_default), so these must be reachable as `LCF.<name>` -- otherwise
  # evaluating an absent field's default raises NoMethodError for module LCF.
  assert_equal LCF::MODE == 2003 ? 99 : 50, LCF.level_max
  assert_equal LCF::MODE == 2003 ? 300 : 30, LCF.exp_default
  assert_equal LCF::MODE == 2003 ? 9_999_999 : 999_999, LCF.var_max
  assert_equal LCF::MODE == 2003 ? -9_999_999 : -999_999, LCF.var_min
  assert_equal LCF::MODE == 2003 ? 9999 : 999, LCF.pc_hp_max
  assert_equal LCF::MODE == 2003 ? 99_999 : 9999, LCF.npc_hp_max
end

assert "LCF.edition_default resolves a schema Symbol default to the edition's value" do
  assert_equal LCF.level_max, LCF.edition_default(:level_max)
  assert_equal LCF.exp_default, LCF.edition_default(:exp_default)
  assert_raise(ArgumentError) { LCF.edition_default(:nope) }
  # An absent field of the real schema yields the edition's value through the reader.
  player = LCF.elements_of(LCF.sget(LCF.sget(LCF::Schema::DATABASE, :elements), 11))
  assert_equal LCF.level_max, LCF.to_rb(nil, LCF.sget(player, 8))
  assert_equal LCF.exp_default, LCF.to_rb(nil, LCF.sget(player, 41))
end

assert "LCF::Database#maker detects RPG2003 by the Classes section (chunk 30)" do
  actor = lcf_array1d([lcf_str_field(1, "Hero"), lcf_int_field(57, 3)])
  klass = lcf_array1d([lcf_str_field(1, "Soldier")])
  db2003 = LCF::Database.new(lcf_file("LcfDataBase",
    lcf_array1d([lcf_field(11, lcf_array2d([[1, actor]])),
                 lcf_field(30, lcf_array2d([[3, klass]]))])))
  assert_true db2003.rpg2003?
  assert_equal 2003, db2003.maker
  assert_equal "Soldier", db2003[:job][3][:name]
  assert_equal 3, db2003[:player][1][:class_id]

  db2000 = LCF::Database.new(lcf_file("LcfDataBase",
    lcf_array1d([lcf_field(11, lcf_array2d([[1, lcf_array1d([lcf_str_field(1, "Hero")])]]))])))
  assert_false db2000.rpg2003?
  assert_equal 2000, db2000.maker
end

assert "LCF::Database skill switch/occasion chunks (13, 16, 18, 19)" do
  se = lcf_array1d([lcf_str_field(1, "Teleport"), lcf_int_field(3, 80)])
  skill = lcf_array1d([lcf_str_field(1, "Warp"), lcf_int_field(13, 7),
                       lcf_field(16, se), lcf_field(18, "\x01"),
                       lcf_field(19, "\x00")])
  db = LCF::Database.new(lcf_file("LcfDataBase",
    lcf_array1d([lcf_field(12, lcf_array2d([[1, skill]]))]))) # skill = chunk 12
  assert_equal 7, db[:skill][1][:switch_id]
  assert_equal "Teleport", db[:skill][1][:sound_effect][:file]
  assert_equal 80, db[:skill][1][:sound_effect][:volume]
  assert_true db[:skill][1][:occasion_field]
  assert_false db[:skill][1][:occasion_battle]
end

assert "LCF::Database battleranimations speed and weapon_data pose lists (chunk 32, fields 2, 11)" do
  weapon = lcf_array1d([lcf_str_field(1, "Blade"), lcf_str_field(2, "WpnGfx"),
                        lcf_int_field(3, 2)])
  anim = lcf_array1d([lcf_str_field(1, "Fighter"), lcf_int_field(2, 3),
                      lcf_field(11, lcf_array2d([[1, weapon]]))])
  db = LCF::Database.new(lcf_file("LcfDataBase",
    lcf_array1d([lcf_field(32, lcf_array2d([[1, anim]]))]))) # battleranimations = chunk 32
  assert_equal "Fighter", db[:battleranimations][1][:name]
  assert_equal 3, db[:battleranimations][1][:speed]
  assert_equal "WpnGfx", db[:battleranimations][1][:weapon_data][1][:battler_name]
end

assert "LCF::Database battleranimations poses (chunk 32 field 10) round-trip, id-keyed by Pose" do
  # `poses` is keyed by lcf::rpg::BattlerAnimation::Pose, not densely packed
  # -- an entry may define anywhere from 0 to 12 of the 12 poses. Build one
  # with only Idle (0) and Victory (10) present and confirm both resolve at
  # their own Pose id while the gap (e.g. AttackRight, 1) stays absent.
  idle = lcf_array1d([lcf_str_field(1, "Idle Pose"), lcf_str_field(2, "Hero"),
                      lcf_int_field(3, 1), lcf_int_field(4, 1),
                      lcf_int_field(5, 4)])
  victory = lcf_array1d([lcf_str_field(2, "HeroWin"), lcf_int_field(4, 0),
                         lcf_int_field(5, 7)])
  anim = lcf_array1d([lcf_str_field(1, "Fighter"),
                      lcf_field(10, lcf_array2d([[0, idle], [10, victory]]))])
  db = LCF::Database.new(lcf_file("LcfDataBase",
    lcf_array1d([lcf_field(32, lcf_array2d([[1, anim]]))])))
  poses = db[:battleranimations][1][:poses]
  assert_equal "Idle Pose", poses[0][:name]
  assert_equal "Hero", poses[0][:battler_name]
  assert_equal 1, poses[0][:battler_index]
  assert_equal 1, poses[0][:animation_type]
  assert_equal 4, poses[0][:battle_animation_id]
  assert_equal "HeroWin", poses[10][:battler_name]
  assert_equal 0, poses[10][:animation_type]
  assert_equal 7, poses[10][:battle_animation_id]
  assert_nil poses[1]
end

assert "LCF decodes boolean chunks (1 byte 0/1)" do
  ce = lcf_array1d([lcf_int_field(11, 3), lcf_field(12, "\x01"),
                    lcf_int_field(13, 7)])
  db = LCF::Database.new(lcf_file("LcfDataBase",
    lcf_array1d([lcf_field(25, lcf_array2d([[1, ce]]))]))) # common_event = chunk 25
  assert_true db[:common_event][1][:need_flag]
  assert_equal 3, db[:common_event][1][:start_term]
end

# An event command's bytes. At the top level: a closed world (scripts/mrbbc/gem_test.rb) defines no method in a block.
def lcf_command(code, indent, str, params)
  lcf_ber(code) + lcf_ber(indent) + lcf_ber(str.bytesize) + str +
    lcf_ber(params.size) + params.map { |p| lcf_ber(p) }.join
end

assert "LCF.parse_event_commands decodes an event command list" do
  blob = lcf_command(10110, 0, "Hi", [1, 2]) + lcf_command(10210, 1, "", [0, 3, 3, 0])
  cmds = LCF.parse_event_commands(blob)
  assert_equal 2, cmds.size
  assert_equal 10110, cmds[0].code
  assert_equal "Hi", cmds[0].string
  assert_equal [1, 2], cmds[0].parameters
  assert_equal 1, cmds[1].indent
  assert_equal 0, cmds[1].param(9) # missing parameters read as 0
end

assert "LCF::EventList reads each command as parse_event_commands does" do
  blob = lcf_command(10110, 0, "Hi", [1, -2]) + lcf_command(10210, 1, "", [0, 3, 3, 0]) +
         lcf_command(10, 0, "", []) + lcf_command(12010, 2, "\x82\xa0", [2147483647])
  list = LCF::EventList.new(blob)
  ref = LCF.parse_event_commands(blob)
  assert_equal 4, list.size
  assert_false list.empty?
  ref.each_with_index do |c, i|
    got = list[i]
    assert_kind_of LCF::EventCommand, got
    assert_equal [c.code, c.indent, c.string, c.parameters], [got.code, got.indent, got.string, got.parameters]
    assert_equal c.code, list.code_at(i)
    assert_equal c.indent, list.indent_at(i)
  end
  assert_true list[1].string.equal?(LCF.empty_str)
  assert_equal 12010, list[-1].code
  assert_nil list[4]
  assert_nil list[-5]
  # Every read builds a new command, so a caller's change to one stays its own.
  assert_false list[0].equal?(list[0])
  list[0].parameters.push 9
  assert_equal [1, -2], list[0].parameters
  assert_equal [10110, 10210, 10, 12010], list.to_a.map(&:code)
  codes = []
  assert_same list, list.each { |c| codes << c.code }
  assert_equal [10110, 10210, 10, 12010], codes
  assert_same blob, list.to_lcf
  built = LCF::EventCommand.build(10110, 3, "Hi", [7, -1])
  assert_equal [10110, 3, "Hi", [7, -1], 2], [built.code, built.indent, built.string, built.parameters, built.param_count]
  assert_same blob, LCF.encode_event_commands(list)
  assert_raise(IndexError) { list.code_at(4) }
  # #command keeps nothing while the list is read straight through, and keeps
  # what it builds from the first read of an earlier command on.
  assert_false list.command(2).equal?(list.command(2))
  assert_equal 10210, list.command(1).code
  assert_same list.command(2), list.command(2)
  # FLYWEIGHT_COMMAND: a field is read from the list's bytes; param is 0 past the end and counts back from it.
  cmd = list[0]
  assert_equal 2, cmd.param_count
  assert_equal [1, -2], [cmd.param(0), cmd.param(-1)]
  assert_equal [0, 0], [cmd.param(2), cmd.param(-3)]
  assert_equal 0, list[2].param_count
  assert_equal 2147483647, list[3].param(0)
  assert_same list.command(1), list.command(1)
  assert_nil list.command(4)
end

assert "LCF::EventList.of keeps a list and encodes an Array" do
  cmds = [LCF::EventCommand.build(10110, 0, "Hi", [1, 2]), LCF::EventCommand.build(0, 0, "", [])]
  list = LCF::EventList.of(cmds)
  assert_equal LCF.encode_event_commands(cmds), list.to_lcf
  assert_same list, LCF::EventList.of(list)
  assert_equal 0, LCF::EventList.of(nil).size
  assert_true LCF::EventList.empty.empty?
  assert_same LCF::EventList.empty, LCF::EventList.empty
end

assert "LCF::EventList checks the whole list when it is built" do
  ok = lcf_ber(10) + lcf_ber(0) + lcf_ber(2) + "ab" + lcf_ber(1) + lcf_ber(5)
  assert_equal 1, LCF::EventList.new(ok).size
  (1...ok.bytesize).each do |n|
    assert_raise(RuntimeError) { LCF::EventList.new(ok[0, n]) }
  end
  # A negative string length or parameter count reads as none, as parse_event_commands reads it.
  neg = lcf_ber(10) + lcf_ber(0) + lcf_ber(-1) + lcf_ber(-3)
  list = LCF::EventList.new(neg)
  assert_equal '', list[0].string
  assert_equal [], list[0].parameters
  assert_equal 0, list[0].param_count
  assert_equal 0, list[0].param(0)
end

assert "LCF::EventList#seek finds the next command of a code at an indent" do
  # (a string and parameters before it, a nested one of the same code, and a code past one BER byte)
  blob = lcf_command(12010, 0, "x", [1, 2]) + lcf_command(10110, 1, "Hi", [300]) + lcf_command(22010, 1, "", []) +
         lcf_command(22010, 0, "", [7]) + lcf_command(22011, 0, "", [])
  list = LCF::EventList.new(blob)
  codes = [22010, 22011]
  assert_equal 3, list.seek(0, 0, codes)
  assert_equal 3, list.seek(3, 0, codes)
  assert_equal 4, list.seek(4, 0, codes)
  assert_equal 4, list.seek(0, 0, [22011])
  assert_equal 2, list.seek(0, 1, codes)
  assert_equal 5, list.seek(0, 2, codes)
  assert_equal 5, list.seek(5, 0, codes)
  assert_equal 9, list.seek(9, 0, codes)
  assert_raise(IndexError) { list.seek(-1, 0, codes) }
end

assert "LCF::EventList indexes a list past 64 KB with 4-byte offsets" do
  cmd = lcf_ber(10110) + lcf_ber(1) + lcf_ber(40) + ("x" * 40) + lcf_ber(2) + lcf_ber(7) + lcf_ber(300)
  n = 0x10000 / cmd.bytesize + 10
  list = LCF::EventList.new(cmd * n)
  assert_equal n, list.size
  assert_equal [7, 300], list[n - 1].parameters
  assert_equal 1, list.indent_at(n - 1)
  assert_equal n - 1, list.seek(n - 1, 1, [10110])
  assert_equal "x" * 40, list[n - 2].string
end

assert "LCF.parse_move_commands decodes bare and parameterised commands" do
  # face_down (bare), switch_on + id, change_graphic + name/index,
  # play_sound + name/volume/tempo/balance, move_forward (bare).
  blob = lcf_ber(14)
  blob += lcf_ber(32) + lcf_ber(7)
  blob += lcf_ber(34) + lcf_ber("Hero".bytesize) + "Hero" + lcf_ber(2)
  blob += lcf_ber(35) + lcf_ber("bell".bytesize) + "bell" +
          lcf_ber(100) + lcf_ber(80) + lcf_ber(50)
  blob += lcf_ber(11)
  cmds = LCF.parse_move_commands(blob)
  assert_equal 5, cmds.size
  assert_equal 14, cmds[0].command_id
  assert_equal 0, cmds[0].parameter_a
  assert_equal '', cmds[0].parameter_string
  assert_equal 32, cmds[1].command_id
  assert_equal 7, cmds[1].parameter_a
  assert_equal "Hero", cmds[2].parameter_string
  assert_equal 2, cmds[2].parameter_a
  assert_equal "bell", cmds[3].parameter_string
  assert_equal 100, cmds[3].parameter_a
  assert_equal 80, cmds[3].parameter_b
  assert_equal 50, cmds[3].parameter_c
  assert_equal 11, cmds[4].command_id
end

assert "LCF.parse_move_commands shares one command per parameterless id" do
  # move_up, move_up, switch_on 0 (its id is a parameter even when 0), move_up from a second route.
  a = LCF.parse_move_commands(lcf_ber(0) + lcf_ber(0) + lcf_ber(32) + lcf_ber(0))
  b = LCF.parse_move_commands(lcf_ber(0) + lcf_ber(70))
  assert_true a[0].equal?(a[1])
  assert_true a[0].equal?(b[0])
  assert_equal 32, a[2].command_id
  assert_equal 70, b[1].command_id
  assert_false b[1].equal?(LCF.parse_move_commands(lcf_ber(70))[0]), 'an id past the format is not shared'
end

assert "LCF.encode_event_commands is the exact inverse of .parse_event_commands" do
  cmds = [LCF::EventCommand.build(10110, 0, "Hi", [1, 2]),
          LCF::EventCommand.build(10210, 1, "", [0, 3, 3, 0])]
  expected = lcf_command(10110, 0, "Hi", [1, 2]) + lcf_command(10210, 1, "", [0, 3, 3, 0])
  assert_equal expected, LCF.encode_event_commands(cmds)
  # And through the generic dispatcher a schema's :event field actually uses.
  back = LCF.parse_event_commands(LCF.encode(cmds, :event))
  assert_equal 10110, back[0].code
  assert_equal [1, 2], back[0].parameters
  assert_equal "", back[1].string
end

assert "LCF.encode_move_commands is the exact inverse of .parse_move_commands, " \
       "writing only the fields each command id carries" do
  cmds = [LCF::MoveCommand.new(14, '', 0, 0, 0),         # bare
          LCF::MoveCommand.new(32, '', 7, 0, 0),         # switch_on + id
          LCF::MoveCommand.new(34, "Hero", 2, 0, 0),     # change_graphic + name/index
          LCF::MoveCommand.new(35, "bell", 100, 80, 50), # play_sound + name/vol/tempo/balance
          LCF::MoveCommand.new(11, '', 0, 0, 0)]         # bare
  expected = lcf_ber(14) +
             lcf_ber(32) + lcf_ber(7) +
             lcf_ber(34) + lcf_ber("Hero".bytesize) + "Hero" + lcf_ber(2) +
             lcf_ber(35) + lcf_ber("bell".bytesize) + "bell" +
             lcf_ber(100) + lcf_ber(80) + lcf_ber(50) +
             lcf_ber(11)
  assert_equal expected, LCF.encode_move_commands(cmds)
  back = LCF.parse_move_commands(LCF.encode(cmds, :move_commands))
  assert_equal 5, back.size
  assert_equal "bell", back[3].parameter_string
  assert_equal 50, back[3].parameter_c
end

assert "LCF map-tree scroll bars decode as ints, not booleans" do
  # These chunks (5/6) hold the editor's signed scrollbar positions; a real game
  # stores multi-byte BER ints here, which the old :bool schema could not read.
  props = lcf_array2d([[1, lcf_array1d([lcf_str_field(1, "MAP1"),
                                        lcf_int_field(5, 320),
                                        lcf_int_field(6, -48)])]])
  lmt = LCF::MapTree.new(lcf_file("LcfMapTree",
    props + lcf_tree([1], 1) +
    lcf_array1d([lcf_int_field(1, 1), lcf_int_field(2, 0), lcf_int_field(3, 0)])))
  assert_equal 320, lmt[:map_properties][1][:scrollbar_x]
  assert_equal(-48, lmt[:map_properties][1][:scrollbar_y])
end

assert "LCF::MapUnit event page decodes a move route" do
  route = lcf_array1d([lcf_int_field(11, 2),
                       lcf_field(12, lcf_ber(14) + lcf_ber(11)),
                       lcf_field(21, "\x00"), lcf_field(22, "\x01")])
  page = lcf_array1d([lcf_str_field(21, "hero"), lcf_field(41, route)])
  event = lcf_array1d([lcf_str_field(1, "NPC"), lcf_int_field(2, 0),
                       lcf_int_field(3, 0),
                       lcf_field(5, lcf_array2d([[1, page]]))])
  body = lcf_array1d([lcf_int_field(1, 1), lcf_int_field(2, 1),
                      lcf_int_field(3, 1),
                      lcf_field(81, lcf_array2d([[1, event]]))])
  lmu = LCF::MapUnit.new(lcf_file("LcfMapUnit", body))
  mr = lmu[:events][1][:pages][1][:move_route]
  assert_false mr[:repeat]
  assert_true mr[:skippable]
  cmds = mr[:commands]
  assert_equal 2, cmds.size
  assert_equal 14, cmds[0].command_id
  assert_equal 11, cmds[1].command_id
end

assert "LCF::MapUnit parses layers, nested events and event commands" do
  cmds = lcf_ber(10110) + lcf_ber(0) + lcf_ber("Hi".bytesize) + "Hi" + lcf_ber(0)
  page = lcf_array1d([lcf_str_field(21, "hero"), lcf_int_field(23, 4),
                      lcf_int_field(33, 0), lcf_field(52, cmds)])
  event = lcf_array1d([lcf_str_field(1, "NPC"), lcf_int_field(2, 1),
                       lcf_int_field(3, 1),
                       lcf_field(5, lcf_array2d([[1, page]]))])
  body = lcf_array1d([lcf_int_field(1, 3), lcf_int_field(2, 4),
                      lcf_int_field(3, 2),
                      lcf_shorts_field(71, [1, 2, 3, 4, 5, 6, 7, 8]),
                      lcf_shorts_field(72, [0, 0, 0, 0, 0, 0, 0, 0]),
                      lcf_field(81, lcf_array2d([[1, event]]))])
  lmu = LCF::MapUnit.new(lcf_file("LcfMapUnit", body))
  assert_equal 3, lmu[:chipset_id]
  assert_equal 4, lmu[:width]
  assert_equal 2, lmu[:height]
  assert_kind_of LCF::ShortArray, lmu[:lower_layer]
  assert_equal [1, 2, 3, 4, 5, 6, 7, 8], lmu[:lower_layer].to_a
  assert_equal "NPC", lmu[:events][1][:name]
  page1 = lmu[:events][1][:pages][1]
  assert_equal "hero", page1[:charset_name]
  assert_equal 4, page1[:direction]
  assert_equal 10110, page1[:event_commands][0].code
  assert_equal "Hi", page1[:event_commands][0].string
  # :event_packed: an LCF::EventList, decoded once and kept, like a nested table.
  assert_kind_of LCF::EventList, page1[:event_commands]
  assert_same page1[:event_commands], page1[:event_commands]
  page1[:event_commands] = [LCF::EventCommand.build(10110, 0, "Bye", [])]
  assert_equal "Bye", page1[:event_commands][0].string

  collected = []
  lmu[:events].each { |id, ev| collected << [id, ev[:name]] }
  assert_equal [[1, "NPC"]], collected
end

assert "LCF::SaveData teleport targets, map events and pictures" do
  # Teleport targets (chunk 110): Array2D indexed by map id (0 = escape).
  target = lcf_array1d([lcf_int_field(1, 5), lcf_int_field(2, 3),
                        lcf_int_field(3, 7), lcf_field(4, "\x01"),
                        lcf_int_field(5, 12)])
  # Map events (chunk 111): field 11 is a per-event position table reusing the
  # movable layout; fields 21/22 are the packed tile-replacement blobs.
  event_pos = lcf_array1d([lcf_int_field(12, 4), lcf_int_field(13, 9),
                           lcf_str_field(73, "npc")])
  map_events = lcf_array1d([lcf_field(11, lcf_array2d([[1, event_pos]])),
                            lcf_field(21, "\x02\x03")])
  # Pictures (chunk 103): Array2D of picture state.
  picture = lcf_array1d([lcf_str_field(1, "Fog"), lcf_field(9, "\x01"),
                         lcf_int_field(33, 150), lcf_int_field(41, 20)])

  body = lcf_array1d([lcf_field(103, lcf_array2d([[1, picture]])),
                      lcf_field(110, lcf_array2d([[0, target]])),
                      lcf_field(111, map_events)])
  save = LCF::SaveData.new(lcf_file("LcfSaveData", body))

  assert_equal 5, save[:targets][0][:map_id]
  assert_equal 3, save[:targets][0][:x]
  assert_true save[:targets][0][:switch_on]
  assert_equal 12, save[:targets][0][:switch_id]

  ev = save[:map_events][:events][1]
  assert_equal 4, ev[:x]
  assert_equal 9, ev[:y]
  assert_equal "npc", ev[:charset_name]
  assert_equal [0x02, 0x03], save[:map_events][:chip_replacement_lower]

  assert_equal "Fog", save[:pictures][1][:name]
  assert_true save[:pictures][1][:use_transparent_color]
  assert_equal 150, save[:pictures][1][:zoom]
  assert_equal 20, save[:pictures][1][:tone_red]
end

assert "LCF::SaveData decodes bool_array switches, int32 variables and the double timestamp" do
  # System (chunk 101): a switch count + packed switch bytes (one byte per
  # boolean) and a variable count + packed little-endian int32 variables. These
  # only appear in a real Save<N>.lsd, so they exercise the :bool_array and the
  # save file's :int32_array/:double readers that synthetic database data never
  # reaches.
  # Chunk 111 (teleport_erase_transition) is a single raw byte, not a BER int:
  # a real save stores 0xff ("use database value"), which is invalid BER.
  system = lcf_array1d([lcf_int_field(31, 3),
                        lcf_field(32, "\x01\x00\x01"),
                        lcf_int_field(33, 2),
                        lcf_field(34, "\x07\x00\x00\x00\xfd\xff\xff\xff"),
                        lcf_field(111, "\xff")])
  # Title (chunk 100): field 1 is an 8-byte little-endian double (1.5 here).
  title = lcf_array1d([lcf_field(1, "\x00\x00\x00\x00\x00\x00\xf8\x3f"),
                       lcf_str_field(11, "Iris"), lcf_int_field(12, 7)])
  body = lcf_array1d([lcf_field(100, title), lcf_field(101, system)])
  save = LCF::SaveData.new(lcf_file("LcfSaveData", body))

  sys = save[101]
  assert_equal [true, false, true], sys[:switches]
  assert_equal [7, -3], sys[:variables]
  assert_equal 0xff, sys[:teleport_erase_transition]
  assert_equal "Iris", save[:title][:hero_name]
  assert_equal 7, save[:title][:hero_level]
  assert_equal 1.5, save[:title][:timestamp]
end

assert "LCF::SaveData decodes the inventory, common-event and foreground-event chunks" do
  # Inventory (chunk 109): parallel item-id (int16) / count (uint8) arrays plus
  # gold, mirroring a real save's 薬草 x3 + 導きの書 x1 (ids 1 and 451) with 100G.
  inventory = lcf_array1d([lcf_int_field(11, 2),
                           lcf_shorts_field(12, [1, 451]),
                           lcf_field(13, "\x03\x01"),
                           lcf_field(14, "\x00\x00"),
                           lcf_int_field(21, 100)])
  # Common-event state (chunk 114) and foreground event (chunk 113, cycle
  # #191): each is a SAVE_EVENT_EXEC_STATE (field 1: `stack`, an Array2D of
  # SAVE_EVENT_EXEC_FRAME -- see mruby-lcf/mrblib/schema.rb's own comment on
  # these two tables), no longer an opaque blob. One single-frame stack per
  # chunk here, with an empty `commands` list (field 2, the `:event` type,
  # already covered end-to-end by the "decodes an event command list" test
  # elsewhere in this file) -- current_command/event_id/
  # triggered_by_decision_key are the fields this test is actually pinning.
  ce_frame = lcf_array1d([lcf_int_field(1, 0), lcf_field(2, ''),
                          lcf_int_field(11, 3), lcf_int_field(12, 7),
                          lcf_field(13, "\x01")])
  ce_state = lcf_array1d([lcf_field(1, lcf_array2d([[1, ce_frame]]))])
  common = lcf_array2d([[1, lcf_array1d([lcf_field(1, ce_state)])]])
  fg_frame = lcf_array1d([lcf_int_field(1, 0), lcf_field(2, ''),
                          lcf_int_field(11, 5), lcf_int_field(12, 0),
                          lcf_field(13, "\x00")])
  fg_state = lcf_array1d([lcf_field(1, lcf_array2d([[1, fg_frame]]))])
  foreground = fg_state
  body = lcf_array1d([lcf_field(109, inventory),
                      lcf_field(113, foreground),
                      lcf_field(114, common)])
  save = LCF::SaveData.new(lcf_file("LcfSaveData", body))

  assert_equal 2, save[:inventory][:item_count]
  assert_equal [1, 451], save[:inventory][:item_ids]
  assert_equal [3, 1], save[:inventory][:item_counts]
  assert_equal 100, save[:inventory][:gold]

  ce = save[:common_events][1][:execution_state][:stack][1]
  assert_equal [], ce[:commands]
  assert_equal 3, ce[:current_command]
  assert_equal 7, ce[:event_id]
  assert_equal true, ce[:triggered_by_decision_key]

  fg = save[:foreground_event][:stack][1]
  assert_equal [], fg[:commands]
  assert_equal 5, fg[:current_command]
  assert_equal 0, fg[:event_id]
  assert_equal false, fg[:triggered_by_decision_key]
end

assert "LCF::SaveData decodes per-actor level/exp/skills/HP/MP (chunk 108)" do
  # Mirrors a real save's actor 3 (L5, 307 exp, HP 56/MP 53, three skills) and
  # actor 1 (level-1 hero, HP 50/MP 0, no skills or states).
  a3 = lcf_array1d([lcf_int_field(31, 5), lcf_int_field(32, 307),
                    lcf_int_field(51, 3), lcf_shorts_field(52, [11, 12, 13]),
                    lcf_shorts_field(61, [82, 0, 128, 220, 0]),
                    lcf_int_field(71, 56), lcf_int_field(72, 53),
                    lcf_int_field(81, 25), lcf_shorts_field(82, [0] * 25)])
  a1 = lcf_array1d([lcf_int_field(31, 1), lcf_int_field(32, 0),
                    lcf_int_field(71, 50), lcf_int_field(72, 0)])
  body = lcf_array1d([lcf_field(108, lcf_array2d([[1, a1], [3, a3]]))])
  save = LCF::SaveData.new(lcf_file("LcfSaveData", body))

  assert_equal 5, save[:actors][3][:level]
  assert_equal 307, save[:actors][3][:exp]
  assert_equal 3, save[:actors][3][:skill_size]
  assert_equal [11, 12, 13], save[:actors][3][:skills]
  assert_equal [82, 0, 128, 220, 0], save[:actors][3][:equipment]
  assert_equal 56, save[:actors][3][:hp]
  assert_equal 53, save[:actors][3][:mp]
  assert_equal 1, save[:actors][1][:level]
  assert_equal 50, save[:actors][1][:hp]
  assert_equal 0, save[:actors][1][:mp]
  # Absent optional vitals read as nil, so the runtime restore leaves them alone.
  assert_nil save[:actors][1][:skills]
end

# ---- LCF binary format WRITER -----------
# uni-algo stand-in for the reverse transcoder, mirroring the cp932_to_utf8 the
# harness relies on for reads; the writer only needs it for :string fields.
module LCF
  def utf8_to_cp932(s); s.dup; end
  module_function :utf8_to_cp932
end

assert 'LCF.write_ber matches the reference encoder and round-trips read_ber' do
  # write_ber is the exact inverse of read_ber; cross-check it against lcf_ber
  # (the test's own reference encoder) and prove read(write(n)) == n.
  [0, 1, 0x7f, 0x80, 0x3fff, 0x4000, 100, 200, 123_456, -1, -2, -1000].each do |n|
    assert_equal lcf_ber(n), LCF.write_ber(n)
    assert_equal n, LCF.read_ber(StringIO.new(LCF.write_ber(n)))
  end
  # The documented edge vectors, byte for byte (see the "Read BER number" test).
  assert_equal "\x7f", LCF.write_ber(0x7f)
  assert_equal "\x81\x00", LCF.write_ber(0x80)
  assert_equal "\x8f\xff\xff\xff\x7f", LCF.write_ber(-1)
end

assert 'LCF.unpack_int32/pack_int32 round-trip the signed 32bit range' do
  # The extremes of the signed 32-bit range the save's variable table holds.
  [0, 1, -1, -2, 2147483647, INT32_MIN, 1_000_000, -1_000_000].each do |n|
    packed = LCF.pack_int32([n])
    assert_equal 4, packed.bytesize
    assert_equal [n], LCF.unpack_int32(packed)
  end
  # Byte-exact little-endian encoding for a couple of the extremes.
  assert_equal "\xff\xff\xff\x7f", LCF.pack_int32([2147483647])
  assert_equal "\x00\x00\x00\x80", LCF.pack_int32([INT32_MIN])
  assert_equal "\xff\xff\xff\xff", LCF.pack_int32([-1])
  assert_equal [2147483647, INT32_MIN, -1], LCF.unpack_int32("\xff\xff\xff\x7f\x00\x00\x00\x80\xff\xff\xff\xff")
end

assert "LCF.pack_int8 matches Array#pack('C*'): each value's low 8 bits" do
  a = [0, 1, 127, 128, 255, 256, -1, -128, -129, 0x1234, INT32_MIN]
  assert_equal a.pack('C*'), LCF.pack_int8(a)
  assert_equal '', LCF.pack_int8([])
  assert_raise(TypeError) { LCF.pack_int8([1, nil]) }
  assert_raise(TypeError) { LCF.pack_int8(1) }
end

assert 'LCF.unpack_int16 matches String#unpack, signed and unsigned, odd trailing byte ignored' do
  d = [-32768, -1, 0, 1, 32767, 65535].pack('S<*') + "\x7f".b
  assert_equal d.unpack('s<*'), LCF.unpack_int16(d, true)
  assert_equal d.unpack('S<*'), LCF.unpack_int16(d, false)
  assert_equal [], LCF.unpack_int16("".b, true)
end

assert 'LCF native BER codec: 32-bit wrap, over-long and truncated input' do
  # Over-long encodings keep their low 32 bits, whichever reader decodes them.
  {
    "\x8f\xff\xff\xff\x7f" => -1,
    "\x88\x80\x80\x80\x00" => INT32_MIN,
    "\x87\xff\xff\xff\x7f" => 2147483647,
    "\x81\x80\x80\x80\x80\x01" => 1,
    "\xff\xff\xff\xff\xff\xff\x7f" => -1,
    "\x80\x80\x80\x80\x80\x80\x80\x05" => 5,
    "\x80\x00" => 0,
    "\x9f\xff\xff\xff\x7f" => -1
  }.each do |data, num|
    assert_equal num, LCF.read_ber(StringIO.new(data))
    assert_equal num, LCF.ber_value(data + "\x01")
  end
  assert_raise(RuntimeError) { LCF.read_ber(StringIO.new("\x8f\xff\xff\xff\xff")) }
  assert_raise(RuntimeError) { LCF.ber_value("\x8f\xff\xff\xff\xff") }
  assert_equal(-128, LCF.ber_shift(-1, 0))
  assert_equal 0x7f, LCF.ber_shift(0, 0xff)
  [2147483647, INT32_MIN, 0x0fff_ffff, 0x1000_0000].each do |n|
    assert_equal n, LCF.ber_value(LCF.write_ber(n))
  end
  assert_equal "\x87\xff\xff\xff\x7f", LCF.write_ber(2147483647)
  assert_equal "\x88\x80\x80\x80\x00", LCF.write_ber(INT32_MIN)
  assert_equal "\x81\x80\x80\x80\x00", LCF.write_ber(0x1000_0000)
  out = "ab"
  assert_same out, LCF.append_ber(out, 300)
  assert_equal "ab\x82\x2c", out
  # A trailing partial group is not a value.
  assert_equal [1, -1], LCF.unpack_int32("\x01\x00\x00\x00\xff\xff\xff\xff\x05\x06")
  assert_equal [], LCF.unpack_int32("\x01")
end

assert 'LCF native double codec: the edge cases pack_double used to compute' do
  assert_nil LCF.unpack_double(nil)
  assert_nil LCF.unpack_double("\x00" * 7)
  assert_equal 1.5, LCF.unpack_double("\x00\x00\x00\x00\x00\x00\xf8\x3f\xff")
  assert_equal(-2.0, LCF.unpack_double("\x00\x00\x00\x00\x00\x00\x00\xc0"))
  assert_equal SUBNORMAL_MIN, LCF.unpack_double("\x01\x00\x00\x00\x00\x00\x00\x00")
  assert_true LCF.unpack_double("\x00\x00\x00\x00\x00\x00\xf0\x7f").infinite? == 1
  assert_true LCF.unpack_double("\x00\x00\x00\x00\x00\x00\xf0\xff").infinite? == -1
  nan = LCF.unpack_double("\x01\x00\x00\x00\x00\x00\xf0\xff")
  assert_true nan.nan?
  # Every NaN packs to one pattern, both zeros to +0, a subnormal to a signed zero.
  assert_equal "\x00\x00\x00\x00\x00\x00\xf8\x7f", LCF.pack_double(nan)
  assert_equal "\x00" * 8, LCF.pack_double(-0.0)
  assert_equal "\x00" * 8, LCF.pack_double(SUBNORMAL_MIN)
  assert_equal "\x00" * 7 + "\x80", LCF.pack_double(-SUBNORMAL_MIN)
  assert_equal "\x00\x00\x00\x00\x00\x00\x10\x00", LCF.pack_double(2.2250738585072014e-308)
  assert_equal "\x00\x00\x00\x00\x00\x00\x08\x40", LCF.pack_double(3)
  assert_raise(FloatDomainError) { LCF.pack_double(1.0 / 0.0) }
  assert_raise(FloatDomainError) { LCF.pack_double(-1.0 / 0.0) }
  [1.0e300, -123.456, 45000.123456789, 2.0 ** -1000].each do |v|
    assert_equal v, LCF.unpack_double(LCF.pack_double(v))
  end
end

assert 'Array1D#to_lcf reproduces its source bytes (terminated and not)' do
  body = lcf_array1d([lcf_int_field(12, 5), lcf_int_field(13, 7),
                      lcf_str_field(73, "chr")])
  a = LCF::Array1D.new(body, nil)
  # As embedded in an Array2D: keep the trailing 0 terminator.
  assert_equal body, a.to_lcf
  # As at the top level of a save file: no terminator.
  assert_equal body[0...-1], a.to_lcf(false)
end

assert 'LCF loops preserve terminator, EOF, and StopIteration result behavior' do
  row = lcf_int_field(12, 5) + lcf_ber(0)
  assert_equal row, LCF::Array1D.new(row, nil).to_lcf
  assert_equal row[0...-1], LCF::Array1D.new(row[0...-1], nil).to_lcf(false)
  table = lcf_ber(1) + lcf_ber(3) + row
  assert_equal table, LCF::Array2D.new(table, nil).to_lcf

  stream = Object.new
  def stream.eof?
    error = StopIteration.new
    error.result = 7
    raise error
  end
  assert_equal 7, LCF::Array1D.allocate.__send__(:initialize, stream, nil)
  assert_equal '', LCF::Array2D.allocate.__send__(:read_row_bytes, stream)
end

assert 'LCF shares one frozen String per byte value and one empty String' do
  assert_equal "\x07", LCF.byte_str(7)
  assert_true LCF.byte_str(7).frozen?
  assert_true LCF.byte_str(7).equal?(LCF.byte_str(7))
  assert_equal "\xff", LCF.byte_str(255)
  assert_nil LCF.byte_str(nil)
  assert_equal '', LCF.empty_str
  assert_true LCF.empty_str.frozen?
  assert_true LCF.empty_str.equal?(LCF.empty_str)
  body = lcf_array1d([lcf_field(1, "\x07"), lcf_field(2, ''), lcf_field(3, "ab")])
  assert_equal body, LCF::Array1D.new(body, nil).to_lcf
  cmds = LCF.parse_event_commands(lcf_ber(10) + lcf_ber(0) + lcf_ber(0) + lcf_ber(0))
  assert_true cmds[0].string.equal?(LCF.empty_str)
  assert_raise(FrozenError) { cmds[0].string << 'x' }
  # A 1-byte chunk cut short is still a truncated file.
  assert_raise(RuntimeError) { LCF::Array1D.new(lcf_ber(1) + lcf_ber(1), nil) }
end

assert 'LCF.pool_str shares a short decoded String, frozen' do
  a = LCF.pool_str(+'ctrl')
  assert_equal 'ctrl', a
  assert_true a.frozen?
  assert_true a.equal?(LCF.pool_str(+'ctrl'))
  assert_raise(FrozenError) { a << 'x' }
  assert_true LCF.pool_str(+'').equal?(LCF.empty_str)
  long = 'x' * 33
  assert_true LCF.pool_str(long).equal?(long)
  assert_false long.frozen?
  # A string field and the strings of event and move commands are interned.
  schema = { elements: { 1 => { name: :name, type: :string } } }
  r1 = LCF::Array1D.new(lcf_array1d([lcf_str_field(1, 'ctrl')]), schema)
  r2 = LCF::Array1D.new(lcf_array1d([lcf_str_field(1, 'ctrl')]), schema)
  assert_true r1[:name].equal?(r2[:name])
  assert_true r1[:name].equal?(a)
  cmd = lcf_ber(10) + lcf_ber(0) + lcf_ber(4) + 'ctrl' + lcf_ber(0)
  assert_true LCF.parse_event_commands(cmd)[0].string.equal?(a)
  assert_true LCF::EventList.new(cmd)[0].string.equal?(a)
  move = lcf_ber(LCF::MOVE_CHANGE_GRAPHIC) + lcf_ber(4) + 'ctrl' + lcf_ber(1)
  assert_true LCF.parse_move_commands(move)[0].parameter_string.equal?(a)
end

assert 'A map layer read once stands in for its chunk bytes' do
  schema = { elements: { 71 => { name: :lower_layer, type: :int16_packed } } }
  body = lcf_array1d([lcf_shorts_field(71, [1, 2, 0xffff])])
  r = LCF::Array1D.new(StringIO.new(body), schema)
  layer = r[:lower_layer]
  assert_equal [1, 2, -1], layer.to_a
  assert_true layer.equal?(r[:lower_layer])
  assert_equal body, r.to_lcf
  assert_equal [1, 2, -1], r.int16_values(71)
  layer[0] = 5
  assert_equal lcf_array1d([lcf_shorts_field(71, [5, 2, 0xffff])]), r.to_lcf
  assert_equal [5, 2, 0xffff].pack('v*'), r.delete(71)
  assert_false r.key?(71)
  # A chunk of an odd length keeps its bytes, so it is written back as read.
  odd = lcf_array1d([lcf_field(71, "\x01\x00\x02")])
  o = LCF::Array1D.new(StringIO.new(odd), schema)
  assert_equal [1], o[:lower_layer].to_a
  assert_false o[:lower_layer].equal?(o[:lower_layer])
  assert_equal odd, o.to_lcf
end

assert 'LCF.chunk_at finds the last chunk of an id before the terminator' do
  row = lcf_array1d([lcf_int_field(1, 5), lcf_field(3, 'ab'), lcf_int_field(1, 7)])
  at = LCF.chunk_at(row, 1)
  assert_equal 7, LCF.ber_at(row, LCF.ber_next(row, at))
  assert_equal 2, LCF.ber_at(row, LCF.chunk_at(row, 3))
  assert_nil LCF.chunk_at(row, 2)
  assert_nil LCF.chunk_at(lcf_ber(0) + lcf_field(4, 'x'), 4)
  assert_nil LCF.chunk_at('', 1)
  assert_raise(RuntimeError) { LCF.chunk_at(lcf_ber(1) + lcf_ber(5) + 'ab', 1) }
end

assert 'LCF.record_without leaves out the chunks named, and what follows the terminator' do
  one = lcf_int_field(1, 5)
  two = lcf_field(2, 'ab')
  three = lcf_field(3, '')
  far = lcf_field(200, 'x' * 200)
  assert_equal two + far, LCF.record_without(one + two + three + far, 1, 3, 9)
  assert_equal one + two, LCF.record_without(one + two + lcf_ber(0) + far, 7, 8, 9)
  assert_equal '', LCF.record_without(one + one, 1, 1, 1)
  assert_equal '', LCF.record_without('', 1, 2, 3)
  assert_nil LCF.record_without(one + lcf_ber(2) + lcf_ber(5) + 'ab', 1, 2, 3)
end

assert 'An Array1D read from a String reads, writes and deletes as one read from a stream' do
  schema = { elements: { 1 => { name: :a, type: :int, default: 0 }, 2 => { name: :s, type: :string, default: '' },
                         3 => { name: :b, type: :bool, default: false }, 4 => { name: :big, type: :int, default: 0 },
                         5 => { name: :shorts, type: :int16_array, default: [] } } }
  body = lcf_array1d([lcf_int_field(1, 5), lcf_str_field(2, 'name'), lcf_field(3, "\x01"),
                      lcf_int_field(4, -1), lcf_shorts_field(5, [1, 2])])
  r = LCF::Array1D.new(body, schema)
  eager = LCF::Array1D.new(StringIO.new(body), schema)
  %i[a s b big shorts].each { |k| assert_equal eager[k], r[k] }
  assert_equal(-1, r[:big])
  assert_true r.key?(:a)
  assert_false r.key?(6)
  assert_equal [1, 2], r.int16_values(5)
  assert_nil r.int16_values(6)
  assert_equal body, r.to_lcf
  r[:a] = 9
  assert_equal 9, r[:a]
  assert_equal 'name', r[:s]
  assert_equal(-1, r[:big])
  d = LCF::Array1D.new(body, schema)
  assert_equal lcf_ber(5), d.delete(1)
  assert_false d.key?(1)
  assert_equal 0, d[:a]
  # An :int chunk whose BER runs past the chunk still raises.
  bad = LCF::Array1D.new(lcf_array1d([lcf_field(1, "\x81\x81"), lcf_int_field(3, 1)]), schema)
  assert_raise(RuntimeError) { bad[:a] }
  assert_raise(RuntimeError) { LCF::Array1D.new(lcf_array1d([lcf_field(1, '')]), schema)[:a] }
end

assert 'An in-memory Array2D reads, peeks and writes back the rows it holds as offsets' do
  schema = { elements: { 1 => { name: :a, type: :int, default: 0 } } }
  e1 = lcf_array1d([lcf_int_field(1, 3)])
  e4 = lcf_array1d([lcf_int_field(1, 8)])
  body = lcf_array2d([[1, e1], [4, e4]])
  t = LCF::Array2D.new(body, schema)
  assert_equal 8, t.peek(4)[:a]
  assert_equal 3, t[1][:a]
  assert_nil t[2]
  assert_equal body, t.to_lcf
  t.load_lazy
  assert_equal [1, 4], t.map { |i, _| i }
end

assert 'Array2D rows of an in-memory table are slices of its bytes' do
  e1 = lcf_array1d([lcf_int_field(31, 1), lcf_field(32, "x" * 40)])
  e3 = lcf_array1d([lcf_int_field(31, 5)])
  body = lcf_array2d([[1, e1], [3, e3]])
  t = LCF::Array2D.new(body, nil)
  assert_equal body, t.to_lcf
  assert_equal e1, t[1].to_lcf
  assert_equal e3, t[3].to_lcf
  assert_raise(RuntimeError) { LCF::Array2D.new(lcf_ber(1) + lcf_ber(1) + lcf_ber(31) + lcf_ber(9), nil) }
end

assert 'LCF.ber_at / ber_next / row_end read a String through a position' do
  d = "\x05\x82\x2c\x8f\xff\xff\xff\x7f"
  assert_equal 5, LCF.ber_at(d, 0)
  assert_equal 1, LCF.ber_next(d, 0)
  assert_equal 300, LCF.ber_at(d, 1)
  assert_equal 3, LCF.ber_next(d, 1)
  assert_equal(-1, LCF.ber_at(d, 3))
  assert_equal 8, LCF.ber_next(d, 3)
  assert_raise(RuntimeError) { LCF.ber_at(d, 8) }
  assert_raise(RuntimeError) { LCF.ber_next("\x81", 0) }
  assert_raise(ArgumentError) { LCF.ber_at(d, -1) }
  row = lcf_array1d([lcf_int_field(12, 5), lcf_field(13, "ab")])
  assert_equal row.bytesize, LCF.row_end(row + "\x09", 0)
  # A row without its terminator runs to the end; a chunk past the end raises.
  assert_equal 3, LCF.row_end(row[0, 3], 0)
  assert_raise(RuntimeError) { LCF.row_end(row[0, 6], 0) }
  assert_raise(RuntimeError) { LCF.row_end(lcf_ber(1) + lcf_ber(-1), 0) }
end

assert 'LCF.row_int reads one :int chunk of a row in place' do
  row = lcf_array1d([lcf_int_field(11, 3), lcf_field(1, "ab"), lcf_int_field(13, -1)])
  assert_equal 3, LCF.row_int("\x07" + row, 1, 11)
  assert_equal(-1, LCF.row_int(row, 0, 13))
  assert_nil LCF.row_int(row, 0, 12)
  # A later chunk of the same id wins, as Array1D#[] reads it.
  assert_equal 4, LCF.row_int(lcf_array1d([lcf_int_field(11, 3), lcf_int_field(11, 4)]), 0, 11)
  assert_raise(RuntimeError) { LCF.row_int(row[0, 6], 0, 13) }
  assert_raise(RuntimeError) { LCF.row_int(lcf_array1d([lcf_field(11, "")]), 0, 11) }
end

assert 'Array2D#each_int yields each row\'s field as #peek reads it' do
  schema = { elements: LCF::Schema::COMMON_EVENT }
  rows = [[1, lcf_array1d([lcf_int_field(11, 3), lcf_str_field(1, "a")])],
          [4, lcf_array1d([lcf_str_field(1, "b")])],
          [7, lcf_array1d([lcf_int_field(11, 4), lcf_int_field(13, 9)])]]
  body = lcf_array2d(rows)
  [LCF::Array2D.new(body, schema), LCF::Array2D.new(StringIO.new(body), schema)].each do |t|
    seen = []
    t.each_int(11) { |id, v| seen << [id, v] }
    # Row 4 has no start_term: the schema default (5, called).
    assert_equal [[1, 3], [4, 5], [7, 4]], seen
    peeked = []
    t.each_peek { |id, r| peeked << [id, r[:start_term]] }
    assert_equal peeked, seen
  end
  # SPARSE_ROWS: more rows than RowIndex::STEP * 2, one of them kept by #[].
  many = (1..40).map { |id| [id, lcf_array1d(id.odd? ? [lcf_int_field(11, id % 3 + 3)] : [lcf_str_field(1, "n")])] }
  sparse = LCF::Array2D.new(lcf_array2d(many), schema)
  sparse[3]
  seen = []
  sparse.each_int(11) { |id, v| seen << [id, v] }
  assert_equal(many.map { |id, _| [id, id.odd? ? id % 3 + 3 : 5] }, seen)
  # LAZY_MAP_TREE: the same table read from a file.
  lazy = LCF::Array2D.lazy_section(StringIO.new(lcf_array2d(many)), schema)
  lazy[3]
  seen = []
  lazy.each_int(11) { |id, v| seen << [id, v] }
  assert_equal(many.map { |id, _| [id, id.odd? ? id % 3 + 3 : 5] }, seen)
end

assert 'Array1D and Array2D read a String as they read the same bytes from a stream' do
  e1 = lcf_array1d([lcf_int_field(31, 1), lcf_field(32, "x" * 40), lcf_field(33, "\x07"), lcf_field(34, '')])
  body = lcf_array2d([[1, e1], [4, lcf_array1d([lcf_int_field(31, 5)])]])
  from_str = LCF::Array2D.new(body, nil)
  from_io = LCF::Array2D.new(StringIO.new(body), nil)
  assert_equal from_io.to_lcf, from_str.to_lcf
  assert_equal from_io[1].to_lcf, from_str[1].to_lcf
  assert_equal LCF::Array1D.new(StringIO.new(e1), nil).to_lcf, LCF::Array1D.new(e1, nil).to_lcf
  # The truncation checks are the stream reader's.
  assert_raise(RuntimeError) { LCF::Array1D.new(lcf_ber(1) + lcf_ber(5) + 'ab', nil) }
  assert_raise(RuntimeError) { LCF::Array1D.new(lcf_ber(70_000) + lcf_ber(0), nil) }
  assert_raise(RuntimeError) { LCF::Array2D.new(lcf_ber(2) + lcf_ber(1) + lcf_ber(0), nil) }
end

assert 'Array1D#[]= re-encodes int and string fields through the schema' do
  schema = { elements: LCF::Schema::SAVE_MOVABLE }
  a = LCF::Array1D.new(lcf_array1d([lcf_int_field(12, 5), lcf_int_field(13, 7),
                                    lcf_str_field(73, "old")]), schema)
  assert_equal 5, a[:x]
  a[12] = 9                 # :int field
  a[73] = "newchr"          # :string field (exercises LCF.encode + utf8_to_cp932)
  assert_equal 9, a[:x]
  reread = LCF::Array1D.new(a.to_lcf, schema)
  assert_equal 9, reread[:x]
  assert_equal 7, reread[:y]             # untouched field preserved
  assert_equal "newchr", reread[:charset_name]
end

assert 'Array1D hands out one decoded nested table, and re-decodes after a write' do
  # Decoding a nested table re-parses the whole thing, and the runtime asks for
  # the same one over and over (Game::Actor#equip_bonus reads db.item thirty
  # times to build a party), so a container decode is kept. It must still be
  # dropped when the chunk underneath is rewritten or removed.
  learning = lcf_array2d([[1, lcf_array1d([lcf_int_field(1, 3)])]])
  schema = { elements: LCF.sget(LCF.sget(LCF.sget(LCF::Schema::DATABASE, :elements), 11), :elements) }
  a = LCF::Array1D.new(lcf_array1d([lcf_field(63, learning)]), schema)
  first = a[63]
  assert_true first.is_a?(LCF::Array2D)
  assert_true first.equal?(a[63]), "a nested table must be decoded once"
  # A scalar is cheap to decode and is not cached, so callers still get their
  # own object to do as they like with.
  a[63] = LCF::Array2D.new(lcf_array2d([[2, lcf_array1d([lcf_int_field(1, 9)])]]),
                           schema[:elements][63])
  assert_false first.equal?(a[63]), "a rewritten chunk must decode afresh"
  assert_nil a[63][1]
  a.delete 63
  assert_nil a[63]
end

assert 'Array2D#to_lcf reproduces its source bytes' do
  e1 = lcf_array1d([lcf_int_field(31, 1)])
  e3 = lcf_array1d([lcf_int_field(31, 5), lcf_int_field(32, 307)])
  body = lcf_array2d([[1, e1], [3, e3]])
  a = LCF::Array2D.new(body, { elements: LCF::Schema::SAVE_PARTY_ACTOR })
  assert_equal body, a.to_lcf
end

assert 'SaveData#to_lcf round-trips a whole file byte-for-byte' do
  # A real .lsd has no top-level terminator: the chunk list runs to EOF.
  title = lcf_array1d([lcf_str_field(11, "Hero"), lcf_int_field(12, 3)])
  sys   = lcf_array1d([lcf_int_field(131, 1)])
  hero  = lcf_array1d([lcf_int_field(12, 11), lcf_int_field(13, 7)])
  body  = lcf_field(100, title) + lcf_field(101, sys) + lcf_field(104, hero)
  file  = lcf_ber("LcfSaveData".bytesize) + "LcfSaveData" + body
  save  = LCF::SaveData.new(StringIO.new(file))
  assert_equal file, save.to_lcf
end

assert 'SaveData edit survives a write/reload round-trip' do
  sys   = lcf_array1d([lcf_int_field(131, 1)])
  hero  = lcf_array1d([lcf_int_field(12, 11), lcf_int_field(13, 7)])
  body  = lcf_field(101, sys) + lcf_field(104, hero)
  save  = LCF::SaveData.new(lcf_file("LcfSaveData", body))

  h = save[104]; h[12] = 42;               save[104] = h
  s = save[101]; s[131] = s[:save_count] + 1; save[101] = s

  reread = LCF::SaveData.new(StringIO.new(save.to_lcf))
  assert_equal 42, reread[:hero][:x]
  assert_equal 7, reread[:hero][:y]          # untouched field preserved
  assert_equal 2, reread[101][:save_count]
end

assert "LCF::ShortArray reads, writes and encodes signed int16" do
  bytes = "\xff\xff\x01\x00\x00\x80\xff\x7f"
  a = LCF.to_rb(bytes, { type: :int16_packed })
  assert_kind_of LCF::ShortArray, a
  assert_equal 4, a.size
  assert_equal [-1, 1, -32768, 32767], a.to_a
  assert_equal(-1, a[0])
  assert_equal 32767, a[-1]
  assert_nil a[4]
  assert_nil a[-5]
  seen = []
  a.each { |v| seen << v }
  assert_equal [-1, 1, -32768, 32767], seen
  assert_equal bytes, a.to_lcf
  assert_equal bytes, LCF.encode(a, :int16_packed)
  assert_equal bytes, LCF.encode([-1, 1, -32768, 32767], :int16_packed)
  # A trailing odd byte is ignored, as unpack('s<*') does.
  assert_equal [1], LCF::ShortArray.from_lcf("\x01\x00\x05").to_a
  assert_equal 7, (a[1] = 7)
  a[-4] = -2
  assert_equal [-2, 7, -32768, 32767], a.to_a
  copy = a.dup
  copy[0] = 0
  assert_equal(-2, a[0])
  assert_equal [0, 0, 0], LCF::ShortArray.new(3).to_a
  assert_equal 0, LCF::ShortArray.new(0).size
end

assert "LCF::ShortArray refuses writes outside the table or int16" do
  a = LCF::ShortArray.new(2)
  assert_raise(IndexError) { a[2] = 0 }
  assert_raise(IndexError) { a[-3] = 0 }
  assert_raise(RangeError) { a[0] = 32768 }
  assert_raise(RangeError) { a[0] = -32769 }
  assert_raise(RangeError) { a[1] = 0x1_0000_0000 }
  assert_raise(TypeError) { a[0] = nil }
  assert_raise(TypeError) { a[0] = "1" }
  assert_raise(ArgumentError) { LCF::ShortArray.new(-1) }
  assert_raise(ArgumentError) { a.each }
  assert_equal [0, 0], a.to_a
end

# MAPPED_LCF: a file read in place from bytes that stay put (LCF::Test, test/mapped.c). The layers are longer than
# an embedded String, so their chunks are slices of those bytes.
LCF_MAPPED_LOWER = [1, -2, 3, 32767, -32768] + (5...40).to_a
LCF_MAPPED_UPPER = (100...140).to_a

def lcf_mapped_lmu_bytes
  page = lcf_array1d([lcf_str_field(21, "hero")])
  event = lcf_array1d([lcf_str_field(1, "NPC"), lcf_field(5, lcf_array2d([[1, page]]))])
  body = lcf_array1d([lcf_int_field(1, 3), lcf_int_field(2, 8), lcf_int_field(3, 5),
                      lcf_shorts_field(71, LCF_MAPPED_LOWER),
                      lcf_shorts_field(72, LCF_MAPPED_UPPER),
                      lcf_field(81, lcf_array2d([[1, event]]))])
  lcf_ber(10) + "LcfMapUnit" + body
end

assert "MAPPED_LCF: a map read in place shares its layers and writes back the same bytes" do
  orig = lcf_mapped_lmu_bytes
  lmu = LCF::MapUnit.new(LCF::Test.static_bytes(orig))
  assert_equal 8, lmu[:width]
  lower = lmu[:lower_layer]
  assert_kind_of LCF::ShortArray, lower
  assert_same lower, lmu[:lower_layer]
  assert_equal LCF_MAPPED_LOWER, lower.to_a
  assert_equal "NPC", lmu[:events][1][:name]
  assert_equal orig, lmu.to_lcf
  # The first write copies the table; the mapped bytes stay as they were.
  lower[1] = 9
  edited_lower = LCF_MAPPED_LOWER.dup
  edited_lower[1] = 9
  assert_equal edited_lower, lmu[:lower_layer].to_a
  edited = lmu.to_lcf
  assert_equal edited_lower, LCF::MapUnit.new(StringIO.new(edited))[:lower_layer].to_a
  assert_equal orig, LCF::MapUnit.new(LCF::Test.static_bytes(orig)).to_lcf
  # A later write to another chunk keeps the edited table.
  lmu[:width] = 8
  assert_equal edited_lower, lmu[:lower_layer].to_a
  assert_equal edited, lmu.to_lcf
  assert_equal LCF_MAPPED_UPPER, lmu[:upper_layer].to_a
end

assert "MAPPED_LCF: a map read from a String or a stream is the same map" do
  orig = lcf_mapped_lmu_bytes
  from_stream = LCF::MapUnit.new(StringIO.new(orig))
  from_string = LCF::MapUnit.new(orig.dup)
  assert_equal from_stream[:lower_layer].to_a, from_string[:lower_layer].to_a
  assert_equal from_stream.to_lcf, from_string.to_lcf
  assert_raise(RuntimeError) { LCF::MapUnit.new(LCF::Test.static_bytes(lcf_ber(10) + "LcfDataBas")) }
end

assert "MAPPED_LCF: a view's copies and writes leave its bytes alone" do
  vals = (1..30).to_a
  bytes = LCF::Test.static_bytes(vals.pack('v*'))
  a = LCF::ShortArray.from_lcf(bytes)
  b = a.dup
  b[0] = -1
  assert_equal vals, a.to_a
  assert_equal [-1] + vals[1, 29], b.to_a
  assert_equal bytes, a.to_lcf
  a.each { |v| a[2] = 7 if v == 1 }
  assert_equal [1, 2, 7] + vals[3, 27], a.to_a
  assert_equal vals.pack('v*'), bytes
  # A write to the String copies its bytes first: the view still reads them.
  c = LCF::ShortArray.from_lcf(bytes)
  bytes.setbyte(0, 9)
  bytes << "x"
  assert_equal vals, c.to_a
  assert_equal [9] + vals[1, 29], LCF::ShortArray.from_lcf(bytes).to_a
end

assert "MAPPED_LCF: LCF.mapped_file is the platform's bytes, or nil" do
  orig = lcf_mapped_lmu_bytes
  path = LCF::Test.map(orig)
  mapped = LCF.mapped_file(path)
  assert_equal orig, mapped
  assert_nil LCF.mapped_file("/mapped/other.lmu")
  assert_equal orig, LCF::MapUnit.new(mapped).to_lcf
end

# The lower layer of the map at +path+, read in place; nothing else of the map outlives the call.
def lcf_mapped_layer(path)
  LCF::MapUnit.new(LCF.mapped_file(path))[:lower_layer]
end

assert "FILE_CACHE: lcf_mapped_in_use finds what points into mapped bytes" do
  path = LCF::Test.map(lcf_mapped_lmu_bytes)
  assert_false LCF::Test.in_use?
  layer = lcf_mapped_layer(path)
  assert_true LCF::Test.in_use? # the layer's view
  layer[0] = 1                  # now a copy
  assert_false LCF::Test.in_use?
  assert_equal [1, -2, 3], layer.to_a[0, 3]
  name = LCF::MapUnit.new(LCF.mapped_file(path))[:events][1][:name]
  assert_equal "NPC", name
  layer = LCF::ShortArray.from_lcf(LCF.mapped_file(path))
  assert_true LCF::Test.in_use?
end

# ---- Build a save FROM SCRATCH --------------
# The writer above edits a save parsed from bytes; these exercise assembling a
# save with no source file: int16 field encoding, an Array2D populated via #[]=,
# and an empty SaveData built up chunk by chunk and read straight back.

assert 'LCF.pack_int16 / encode :int16_array inverts the reader' do
  vals = [0, 1, 255, 256, 32767, 40000, 65535]
  bytes = LCF.pack_int16(vals)
  assert_equal LCF.encode(vals, :int16_array), bytes
  # unpack('s<*') reads these back as signed 16; masking to 16 bits recovers the
  # value written, so the low half round-trips exactly.
  assert_equal vals, bytes.unpack('s<*').map { |v| v & 0xffff }
  # Non-negative ids (equipment/skills/item ids) match the unsigned LE reference
  # the test helper uses to author int16 fields.
  assert_equal [10, 20, 0, 0, 5].pack('v*'), LCF.pack_int16([10, 20, 0, 0, 5])
end

assert 'LCF.pack_double / encode :double inverts unpack_double' do
  # The little-endian IEEE-754 bytes of 1.5 -- the same reference the reader test
  # above decodes -- must be exactly what pack_double emits.
  assert_equal "\x00\x00\x00\x00\x00\x00\xf8\x3f", LCF.pack_double(1.5)
  assert_equal LCF.pack_double(2.5), LCF.encode(2.5, :double)
  # The non-negative finite values a save timestamp actually takes round-trip
  # through unpack_double exactly (the reader's 63bit assembly holds this domain).
  [0.0, 1.0, 2.5, 0.5, 1234.0, 45000.5, 100.25].each do |v|
    assert_equal v, LCF.unpack_double(LCF.pack_double(v)), "double #{v}"
  end
end

assert 'SaveData title chunk + system message/bgm/access fields round-trip from scratch' do
  save = LCF::SaveData.new
  # Title (chunk 100): the :double timestamp exercises the pack_double encoder,
  # plus the leader name/level/HP and a face slot shown on the file screen.
  title = LCF::Array1D.new('', { elements: LCF::Schema::SAVE_TITLE })
  title[1] = 45000.5
  title[11] = "Iris"; title[12] = 9; title[13] = 123
  title[21] = "FaceA"; title[22] = 2
  save[100] = title
  # System (chunk 101): message-window config, the player-transparent flag, a
  # nested current-BGM chunk and the access flags.
  sys = LCF::Array1D.new('', { elements: LCF::Schema::SAVE_SYSTEM })
  sys[41] = 1; sys[42] = 0; sys[43] = false
  sys[51] = "MsgFace"; sys[52] = 4; sys[53] = 1; sys[54] = true
  cur = LCF::Array1D.new('', { elements: LCF::Schema::BGM })
  cur[1] = "Field"; cur[3] = 80; cur[4] = 120
  sys[75] = cur
  sys[121] = true; sys[122] = false; sys[123] = false; sys[124] = true
  save[101] = sys

  reread = LCF::SaveData.new(StringIO.new(save.to_lcf))
  t = reread[100]
  assert_equal 45000.5, t[:timestamp]
  assert_equal "Iris", t[:hero_name]
  assert_equal 9, t[:hero_level]
  assert_equal 123, t[:hero_hp]
  assert_equal "FaceA", t[:face1_name]
  assert_equal 2, t[:face1_index]
  s = reread[101]
  assert_equal 1, s[:message_transparent]
  assert_equal 0, s[:message_position]
  assert_false s[:message_prevent_overlap]
  assert_equal "MsgFace", s[:face_name]
  assert_equal 4, s[:face_index]
  assert_equal 1, s[:face_right_position]
  assert_true s[:face_flip]
  assert_equal "Field", s[:current_bgm][:file]
  assert_equal 80, s[:current_bgm][:volume]
  assert_equal 120, s[:current_bgm][:pitch]
  assert_true s[:teleport_allowed]
  assert_false s[:escape_allowed]
  assert_false s[:save_allowed]
  assert_true s[:menu_allowed]
end

assert 'SAVE_MOVABLE transparency (Set Transparent Flag on the hero record, ' \
       'field 24 -- not SAVE_SYSTEM field 55) round-trips from scratch' do
  hero = LCF::Array1D.new('', { elements: LCF::Schema::SAVE_MOVABLE })
  hero[11] = 3; hero[12] = 5; hero[13] = 7
  hero[24] = 3 # liblcf's own "0 or 3" convention
  reread = LCF::Array1D.new(hero.to_lcf, { elements: LCF::Schema::SAVE_MOVABLE })
  assert_equal 3, reread[:map_id]
  assert_equal 3, reread[:transparency]
end

assert 'Array2D built from scratch serialises and reads back' do
  schema = { elements: LCF::Schema::SAVE_PARTY_ACTOR }
  a = LCF::Array2D.new('', schema)         # empty, writable table
  e = LCF::Array1D.new('', schema)
  e[31] = 5                                # level (:int)
  e[52] = [101, 102]                       # skills (:int16_array)
  e[61] = [1, 2, 0, 0, 0]                  # equipment (:int16_array)
  a[1] = e
  reread = LCF::Array2D.new(a.to_lcf, schema)
  assert_equal 5, reread[1][:level]
  assert_equal [101, 102], reread[1][:skills]
  assert_equal [1, 2, 0, 0, 0], reread[1][:equipment]
end

assert 'SaveData built from scratch round-trips through the reader' do
  save = LCF::SaveData.new                 # no io => empty, writable save
  hero = LCF::Array1D.new('', { elements: LCF::Schema::SAVE_MOVABLE })
  hero[11] = 3; hero[12] = 8; hero[13] = 4; hero[22] = 1
  save[104] = hero
  sys = LCF::Array1D.new('', { elements: LCF::Schema::SAVE_SYSTEM })
  sys[32] = [false, true, false]           # switches (:bool_array)
  sys[34] = [0, 7, 0]                       # variables (:int32_array)
  sys[131] = 2                              # save_count
  save[101] = sys

  reread = LCF::SaveData.new(StringIO.new(save.to_lcf))
  assert_equal 3, reread[:hero][:map_id]
  assert_equal 8, reread[:hero][:x]
  assert_equal 4, reread[:hero][:y]
  assert_equal 1, reread[:hero][:direction]
  assert_equal [false, true, false], reread[101][:switches]
  assert_equal [0, 7, 0], reread[101][:variables]
  assert_equal 2, reread[101][:save_count]
end

assert 'native RPG_RT weather and in-flight pan/flash fields (ADR 0400)' do
  screen = LCF::Array1D.new([48, 1, 1, 49, 1, 2, 0].pack('C*'),
                           { elements: LCF::Schema::SAVE_SCREEN })
  assert_equal 1, screen[:weather]
  assert_equal 2, screen[:weather_strength]
  bytes = [81, 1, 31, 82, 1, 7, 83, 1, 3, 84, 8, 0, 0, 0, 0, 0, 0, 57, 64,
           85, 2, 132, 88, 111, 1, 0, 114, 2, 138, 0, 121, 1, 4, 0].pack('C*')
  hero = LCF::Array1D.new(bytes, { elements: LCF::Schema::SAVE_PARTY_LOCATION })
  assert_equal 31, hero[:flash_red]
  assert_equal 7, hero[:flash_green]
  assert_equal 3, hero[:flash_blue]
  assert_equal 25.0, hero[:flash_current_level]
  assert_equal 600, hero[:flash_time_left]
  assert_equal 0, hero[:pan_state]
  assert_equal 2304, hero[:pan_current_x]
  assert_equal 1792, hero[:pan_current_y]
  assert_equal 1280, hero[:pan_finish_x]
  assert_equal 1792, hero[:pan_finish_y]
  assert_equal 4, hero[:pan_speed]
end

assert 'native RPG_RT aboard and completed-pan fields (ADR 0400)' do
  bytes = [102, 1, 1, 103, 1, 3, 113, 2, 136, 0, 115, 2, 136, 0,
           121, 1, 8, 0].pack('C*')
  hero = LCF::Array1D.new(bytes, { elements: LCF::Schema::SAVE_PARTY_LOCATION })
  assert_equal true, hero[:aboard]
  assert_equal 3, hero[:vehicle]
  assert_equal false, hero[:boarding]
  assert_equal false, hero[:unboarding]
  assert_equal 1, hero[:pan_state]
  assert_equal 1024, hero[:pan_current_y]
  assert_equal 1024, hero[:pan_finish_y]
  assert_equal 8, hero[:pan_speed]
  vehicle = LCF::Array1D.new([101, 1, 3, 0].pack('C*'),
                            { elements: LCF::Schema::SAVE_MOVABLE })
  assert_equal 3, vehicle[:vehicle]
end

assert 'native RPG_RT fractional current picture transparency (ADR 0400)' do
  bytes = [8, 8, 248, 40, 92, 143, 194, 117, 49, 64, 34, 1, 63,
           51, 2, 132, 82, 0].pack('C*')
  picture = LCF::Array1D.new(bytes, { elements: LCF::Schema::SAVE_PICTURE })
  assert_true((picture[:current_transparency] - 17.46).abs < 0.000001)
  assert_equal 63, picture[:transparency]
  assert_equal 594, picture[:time_left]
end

assert 'native RPG_RT encounter accumulator and common-event cursor (ADR 0400)' do
  hero = LCF::Array1D.new([124, 2, 224, 57, 0].pack('C*'),
                         { elements: LCF::Schema::SAVE_PARTY_LOCATION })
  assert_equal 12345, hero[:total_encounter_rate]
  bytes = [1, 37, 1, 30, 1, 1, 1, 1, 17, 2, 17, 214, 62, 0, 0, 2, 1, 1,
           217, 18, 0, 0, 1, 100, 0, 0, 0, 0, 11, 1, 2, 22, 0, 0,
           31, 2, 132, 87, 0, 0].pack('C*')
  common = LCF::Array1D.new(bytes, { elements: LCF::Schema::SAVE_COMMON_EVENT })
  execution = common[1]
  frame = execution[:stack][1]
  assert_equal 2, frame[:current_command]
  assert_equal 0, frame[:event_id]
  assert_equal [11070, 11410, 0], frame[:commands].map { |cmd| cmd.code }
  assert_equal 599, execution[:wait_time]
end

assert 'LCF.pack_fixed_double matches pack_double of the same value' do
  # Integer-only encoder: the same bytes pack_double writes for n / 2**shift.
  [[3, 1], [1, 0], [-1, 0], [0, 0], [5, 4], [1000, 10], [123456, 16], [-99999, 8],
   [2147483646, 0], [-2147483646, 20]].each do |n, shift|
    assert_equal LCF.pack_double(n.to_f / (2.0 ** shift)), LCF.pack_fixed_double(n, shift), "n #{n} shift #{shift}"
  end
  assert_equal "\x00\x00\x00\x00\x00\x00\xf8\x3f", LCF.pack_fixed_double(3, 1)
end

assert 'LCF.unpack_fixed_double inverts pack_fixed_double' do
  [[3, 1], [1, 0], [-1, 0], [0, 0], [5, 4], [1000, 10], [-99999, 8], [2147483646, 0]].each do |n, shift|
    assert_equal n, LCF.unpack_fixed_double(LCF.pack_fixed_double(n, shift), shift), "n #{n} shift #{shift}"
  end
  assert_nil LCF.unpack_fixed_double("\x00\x00\x00\x00\x00\x00\xf0\x7f", 0)
end

assert 'LCF.double_from_fixed / double_to_fixed convert a 1/1024 fixed value to and from a :double' do
  assert_equal 1.5, LCF.double_from_fixed(1536)
  assert_equal(-0.25, LCF.double_from_fixed(-256))
  assert_equal 1536, LCF.double_to_fixed(1.5)
  assert_equal(-256, LCF.double_to_fixed(-0.25))
  [0, 1, -1, 1536, -99999, 123_456_789].each do |n|
    assert_equal n, LCF.double_to_fixed(LCF.double_from_fixed(n)), "n #{n}"
    # The save bytes of the fixed value are exactly those of its Float form.
    assert_equal LCF.pack_fixed_double(n, 10), LCF.encode(LCF.double_from_fixed(n), :double), "bytes #{n}"
  end
end
