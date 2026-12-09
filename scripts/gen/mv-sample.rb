# frozen_string_literal: true

# Generate the minimal committed RPG Maker MV sample project's data files.
#
# Our MV support runs the game's own JavaScript, so a test bed needs a valid MV `data/*.json` database. Rather than
# depend on downloading a whole third-party game (as the RPG2k/XP beds do), this authors a tiny, fully-controlled MV
# project we own: one walkable map with a parallel test event, a one-actor party, and just enough database for the
# engine to boot to `Scene_Title` and, on New Game, into `Scene_Map`. The MIT engine (rpg_core.js + PIXI) is fetched
# separately by scripts/download/mv-corescript.bash; only this authored data is committed.
#
# No copyrighted RTP art is referenced, but we author tiny hand-encoded PNGs (no image library) so the sample is
# actually visible: a two-tile A5 tileset (a grass floor and a stone wall) so the map renders as a tiled room, a small
# walk sheet for the player so the hero shows on the map, and a plain blue windowskin so message/menu boxes render as
# framed boxes. It writes data/mv-sample/data/*.json and the PNGs under data/mv-sample/img/. Deterministic (no
# timestamps) so re-running is a no-op in git.
require_relative 'sample_writer'

ROOT = File.expand_path('../../data/mv-sample', __dir__)
OUT = SampleWriter.new(ROOT)

def sound(name = '')
  { name: name, pan: 0, pitch: 100, volume: 90 }
end

# --- System.json -----------------------------------------------------------
MESSAGE_KEYS = %w[
  actionFailure actorDamage actorDrain actorGain actorLoss
  actorNoDamage actorNoHit actorRecovery alwaysDash bgmVolume
  bgsVolume buffAdd buffRemove commandRemember counterAttack
  criticalToActor criticalToEnemy debuffAdd defeat emerge
  enemyDamage enemyDrain enemyGain enemyLoss enemyNoDamage
  enemyNoHit enemyRecovery escapeFailure escapeStart evasion
  expNext expTotal file levelUp loadMessage magicEvasion
  magicReflection meVolume obtainExp obtainGold obtainItem
  obtainSkill partyName possession preemptive saveMessage
  seVolume substitute surprise useItem victory
].freeze

def vehicle
  { bgm: sound, characterIndex: 0, characterName: '', startMapId: 0, startX: 0, startY: 0 }
end

system = {
  airship: vehicle,
  armorTypes: ['', 'General Armor', 'Magic Armor', 'Light Armor', 'Heavy Armor', 'Small Shield', 'Large Shield'],
  attackMotions: Array.new(13) { { type: 0, weaponImageId: 0 } },
  battleBgm: sound,
  battleback1Name: '', battleback2Name: '',
  battlerHue: 0, battlerName: '',
  boat: vehicle,
  currencyUnit: 'G',
  defeatMe: sound,
  editMapId: 1,
  elements: ['', 'Physical', 'Fire', 'Ice', 'Thunder', 'Water', 'Earth', 'Wind', 'Light', 'Darkness'],
  equipTypes: ['', 'Weapon', 'Shield', 'Head', 'Body', 'Accessory'],
  gameTitle: 'MV Sample (test bed)',
  gameoverMe: sound,
  locale: 'en_US',
  magicSkills: [1],
  menuCommands: [true, true, true, true, true, true],
  optDisplayTp: true, optDrawTitle: true, optExtraExp: false,
  optFloorDeath: false, optFollowers: false, optSideView: false,
  optSlipDeath: false, optTransparent: false,
  partyMembers: [1],
  ship: vehicle,
  skillTypes: ['', 'Magic', 'Special'],
  # The 24 system SEs. Point the common UI sounds (0 Cursor, 1 OK, 2 Cancel, 3 Buzzer) at the authored Beep.wav so
  # menu/interaction actually plays a sound through the audio bridge; the rest stay silent.
  sounds: Array.new(24) { |i| i < 4 ? sound('Beep') : sound },
  startMapId: 1, startX: 8, startY: 6,
  switches: [''] * 21,
  terms: {
    basic: %w[Level Lv HP HP MP MP TP TP EXP EXP],
    commands: ['Fight', 'Escape', 'Attack', 'Guard', 'Item', 'Skill', 'Equip', 'Status', 'Formation', 'Save',
               'Game End', 'Options', 'Weapon', 'Armor', 'Key Item', 'Equip', 'Optimize', 'Clear', 'New Game',
               'Continue', nil, 'To Title', 'Cancel', nil, 'Buy', 'Sell'],
    params: ['Max HP', 'Max MP', 'Attack', 'Defense', 'M.Attack', 'M.Defense', 'Agility', 'Luck', 'Hit', 'Evasion'],
    messages: MESSAGE_KEYS.to_h { |k| [k, ''] }
  },
  testBattlers: [{ actorId: 1, equips: [0, 0, 0, 0, 0], level: 1 }],
  testTroopId: 1,
  title1Name: '', title2Name: '',
  titleBgm: sound,
  variables: [''] * 21,
  versionId: 1,
  victoryMe: sound,
  weaponTypes: ['', 'Dagger', 'Sword', 'Axe', 'Whip', 'Staff'],
  windowTone: [0, 0, 0, 0]
}
OUT.write_json('System.json', system)

# --- Audio -----------------------------------------------------------------
# A tiny authored sound effect so the sample has real, loadable audio (see System.sounds above). RGSS::Audio resolves
# "audio/se/Beep" to this file.
OUT.write_wav('audio/se/Beep.wav')

# --- Character sprite ------------------------------------------------------
# A tiny authored walk sheet so the player is visible on the map. The "$" prefix marks a single-character (big)
# sheet: 3 walk columns x 4 direction rows, each cell 48x48 (Sprite_Character.patternWidth = width/3 for such files).
CHAR_NAME = '$Hero'

def gen_character
  cw = ch = 48
  cols = 3
  rows = 4
  c = Canvas.new(cw * cols, ch * rows) # 144 x 192
  skin = [245, 205, 170]
  shirt = [200, 60, 60]
  legs = [60, 60, 110]
  rows.times do |row|     # direction: down/left/right/up
    cols.times do |col|   # walk frame 0..2
      oy = row * ch
      cx = col * cw + cw / 2
      c.fill(cx - 6, oy + 10, 12, 12, skin)  # head
      c.fill(cx - 9, oy + 22, 18, 16, shirt) # body
      lift = [0, 2, 0][col]                  # simple alternating stride
      c.fill(cx - 8, oy + 38 - lift, 6, 8, legs)
      c.fill(cx + 2, oy + 38 - (2 - lift), 6, 8, legs)
    end
  end
  OUT.write_png("img/characters/#{CHAR_NAME}.png", c.w, c.h, c.px)
end

gen_character

# --- Windowskin ------------------------------------------------------------
# img/system/Window.png is the skin every Window_Base draws from. Its 192x192 quadrants: top-left = background,
# bottom-left = a tiling overlay, top-right = the 9-slice frame (24px corners/edges), bottom-right = the selection
# cursor. A plain blue box: solid background and a lighter solid border, transparent overlay/cursor.
def gen_windowskin
  q = 96
  c = Canvas.new(192, 192)
  c.fill(0, 0, q, q, [40, 56, 112])    # top-left: window background (blue)
  c.fill(q, 0, q, q, [160, 176, 224])  # top-right: 9-slice frame (light blue)
  OUT.write_png('img/system/Window.png', c.w, c.h, c.px)
end

gen_windowskin

# --- Actors / Classes ------------------------------------------------------
OUT.write_json('Actors.json', [nil, {
  id: 1, name: 'Hero', nickname: '', note: '', profile: '',
  classId: 1, initialLevel: 1, maxLevel: 99,
  characterName: CHAR_NAME, characterIndex: 0,
  faceName: '', faceIndex: 0,
  battlerName: '', equips: [0, 0, 0, 0, 0], traits: []
}])

# Class param curve: 8 params x 100 levels. MV indexes params[p][level], so a length-100 row covers levels 0..99; a
# flat curve keeps the actor non-degenerate.
params = Array.new(8) { |p| [[400, 80, 30, 30, 30, 30, 30, 30][p]] * 100 }
OUT.write_json('Classes.json', [nil, {
  id: 1, name: 'Hero', note: '',
  expParams: [30, 20, 30, 30],
  params: params,
  learnings: [{ level: 1, note: '', skillId: 1 }],
  traits: [
    { code: 23, dataId: 0, value: 1 },    # param rate: hit 100%
    { code: 22, dataId: 0, value: 0.95 }, # xparam hit
    { code: 41, dataId: 1, value: 0 },    # add skill type: Magic
    { code: 51, dataId: 1, value: 0 },    # add weapon type: Dagger
    { code: 55, dataId: 1, value: 0 }     # enable dual wield off
  ]
}])

# --- Skills (1=Attack, 2=Guard are hard-referenced by the engine) ----------
def skill(sid, name, stype, note = '')
  {
    id: sid, name: name, note: note, description: '',
    stypeId: stype, mpCost: 0, tpCost: 0, scope: 1,
    occasion: 1, speed: 0, successRate: 100, repeats: 1,
    tpGain: 0, hitType: 1, animationId: 0,
    message1: '', message2: '', iconIndex: 0,
    requiredWtypeId1: 0, requiredWtypeId2: 0,
    damage: { type: 1, elementId: 0, formula: 'a.atk * 2 - b.def', variance: 20, critical: true },
    effects: []
  }
end

OUT.write_json('Skills.json', [
  nil,
  skill(1, 'Attack', 0),
  skill(2, 'Guard', 0).merge(scope: 11, occasion: 1,
                             damage: { type: 0, elementId: 0, formula: '0', variance: 20, critical: false })
])

# --- Enemies / Troops (battle data present; not auto-triggered) -------------
OUT.write_json('Enemies.json', [nil, {
  id: 1, name: 'Slime', note: '',
  battlerName: '', battlerHue: 0,
  params: [100, 0, 20, 20, 20, 20, 20, 20],
  exp: 10, gold: 5,
  actions: [{ conditionParam1: 0, conditionParam2: 0, conditionType: 0, rating: 5, skillId: 1 }],
  dropItems: [{ dataId: 0, denominator: 1, kind: 0 }],
  traits: []
}])
OUT.write_json('Troops.json', [nil, {
  id: 1, name: 'Slime', members: [{ enemyId: 1, x: 408, y: 300, hidden: false }],
  pages: [{ conditions: { actorHp: 50, actorId: 1, actorValid: false,
                          enemyHp: 50, enemyIndex: 0, enemyValid: false,
                          switchId: 1, switchValid: false, turnA: 0, turnB: 0,
                          turnEnding: false, turnValid: false },
            list: [{ code: 0, indent: 0, parameters: [] }],
            span: 0 }]
}])

# --- States (state 1 = death/Knockout, hard-referenced) --------------------
OUT.write_json('States.json', [nil, {
  id: 1, name: 'Knockout', note: '',
  autoRemovalTiming: 0, chanceByDamage: 100, iconIndex: 1,
  maxTurns: 1, minTurns: 1, motion: 3, overlay: 0, priority: 100,
  message1: '', message2: '', message3: '', message4: '',
  releaseByDamage: false, removeAtBattleEnd: false,
  removeByDamage: false, removeByRestriction: false,
  removeByWalking: false, restriction: 4, stepsToRemove: 100,
  traits: []
}])

# --- Empty-but-valid database files ----------------------------------------
%w[Items Weapons Armors Animations CommonEvents].each { |name| OUT.write_json("#{name}.json", [nil]) }

# --- Tileset (a minimal authored A5 set: grass floor + stone wall) ---------
# Two 48x48 A5 tiles so the map renders as visible tiles. tileId 1536 (A5 index 0) is the floor, 1537 (A5 index 1)
# the wall: Tilemap._drawNormalTile maps them to the first two 48x48 cells of the A5 image's top row.
TILE = 48
A5_COLS = 8 # a standard A5 sheet is 384x768
A5_ROWS = 16
FLOOR_ID = 1536 # Tilemap.TILE_ID_A5 (+0, +1)
WALL_ID = 1537

def gen_tileset
  c = Canvas.new(TILE * A5_COLS, TILE * A5_ROWS)
  cell = lambda do |col, row, fill, edge|
    c.fill(col * TILE, row * TILE, TILE, TILE, fill)
    c.frame(col * TILE, row * TILE, TILE, TILE, edge)
  end
  # A5 index 0 (tileId 1536): grass floor, with a slightly darker cell border so the tile grid is visible.
  cell.call(0, 0, [86, 132, 74], [66, 104, 58])
  # A5 index 1 (tileId 1537): stone wall.
  cell.call(1, 0, [120, 116, 110], [86, 84, 80])
  OUT.write_png('img/tilesets/Sample_A5.png', c.w, c.h, c.px)
end

gen_tileset

# Passability flags are indexed by tileId. Floor is fully passable (0); the wall blocks all four directions (low
# nibble bits: down/left/right/up).
tileset_flags = [0] * 8192
tileset_flags[WALL_ID] = 0x0f
OUT.write_json('Tilesets.json', [nil, {
  id: 1, name: 'Sample', note: '', mode: 1,
  flags: tileset_flags,
  # Order: A1,A2,A3,A4,A5,B,C,D,E — only A5 (index 4) is authored.
  tilesetNames: ['', '', '', '', 'Sample_A5', '', '', '', '']
}])

# --- MapInfos + Map001 -----------------------------------------------------
OUT.write_json('MapInfos.json', [nil, {
  id: 1, name: 'Sample Map', order: 1, parentId: 0,
  expanded: false, scrollX: 0, scrollY: 0
}])

W = 17
H = 13
# 6 layers (4 tile + shadow + region). The ground layer (z=0) is a stone-wall border around a grass interior; the
# other layers stay 0. Indexing matches Game_Map.tileId: data[(z*H + y)*W + x].
map_data = [0] * (W * H * 6)
H.times do |y|
  W.times do |x|
    border = x.zero? || y.zero? || x == W - 1 || y == H - 1
    map_data[y * W + x] = border ? WALL_ID : FLOOR_ID
  end
end

def command(code, params, indent = 0)
  { code: code, indent: indent, parameters: params }
end

def event_page(trigger, commands)
  {
    conditions: { actorId: 1, actorValid: false, itemId: 1,
                  itemValid: false, selfSwitchCh: 'A',
                  selfSwitchValid: false, switch1Id: 1,
                  switch1Valid: false, switch2Id: 1,
                  switch2Valid: false, variableId: 1,
                  variableValid: false, variableValue: 0 },
    directionFix: false,
    image: { characterName: '', characterIndex: 0, direction: 2, pattern: 1, tileId: 0 },
    list: commands,
    moveFrequency: 3,
    moveRoute: { list: [command(0, [])], repeat: true, skippable: false, wait: false },
    moveSpeed: 3, moveType: 0, priorityType: 0,
    stepAnime: false, through: false, trigger: trigger,
    walkAnime: true
  }
end

# A parallel-process event (trigger 4) that keeps setting variable 1 = 42 via Control Variables (122). Exercises the
# interpreter each frame without blocking on UI, so a headless boot proves the map + interpreter run.
test_event = {
  id: 1, name: 'ParallelTest', note: '', x: 8, y: 6,
  pages: [event_page(4, [
                       command(122, [1, 1, 0, 0, 42]), # var[1] = 42
                       command(0, [])
                     ])]
}

OUT.write_json('Map001.json', {
  autoplayBgm: false, autoplayBgs: false,
  bgm: sound, bgs: sound,
  battleback1Name: '', battleback2Name: '',
  data: map_data,
  disableDashing: false, displayName: '',
  encounterList: [], encounterStep: 30,
  events: [nil, test_event],
  height: H, width: W, note: '',
  parallaxLoopX: false, parallaxLoopY: false, parallaxName: '',
  parallaxShow: true, parallaxSx: 0, parallaxSy: 0,
  scrollType: 0, specifyBattleback: false, tilesetId: 1
})

puts "generated MV sample data -> #{File.join(ROOT, 'data')}"
