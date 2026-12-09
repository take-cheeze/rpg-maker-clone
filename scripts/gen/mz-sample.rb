# frozen_string_literal: true

# Generate the committed RPG Maker MZ sample project's data files and art.
#
# Our MZ support runs the game's own JavaScript (the fetched `rmmz_*` corescript on PIXI v5, see
# docs/adr/0004-javascript-maker-mv-quickjs.md M6), so the test bed needs a valid MZ `data/*.json` database plus the
# system art the engine hard-requires. MZ has no redistributable project, so this authors a tiny one we own: two
# walkable maps (the start map and a Transfer Player destination), each with a parallel test event, a one-actor
# party, one usable item, and enough database and art for the engine to boot through `Scene_Title` and, on New Game,
# into `Scene_Map`. The engine itself is fetched by scripts/download/mz-corescript.bash.
#
# Two of MZ's system images are not optional the way MV's are:
#
#   * `img/system/ButtonSet.png` — MZ's touch UI (`ConfigManager.touchUI`, on by default) puts Sprite_Button instances
#     in every scrollable window, and `Sprite_Button.checkBitmap` *throws* ("ButtonSet image is too small") unless
#     the sheet is at least 11 blocks (11 * 48 = 528px) wide. A missing file resolves to our host's 1x1 placeholder,
#     so without an authored sheet the first map frame aborts.
#   * `img/system/Window.png` — the windowskin every Window_Base draws from, and the source `ColorManager` samples its
#     text colours from.
#
# No copyrighted RTP art is referenced: the PNGs are hand-encoded (scripts/gen/sample_writer.rb). It writes
# data/mz-sample/data/*.json and the PNGs under data/mz-sample/img/. Deterministic (no timestamps) so re-running is a
# no-op in git.
require_relative 'sample_writer'

ROOT = File.expand_path('../../data/mz-sample', __dir__)
OUT = SampleWriter.new(ROOT)

TILE = 48 # MZ's default tile size (System.tileSize)

def sound(name = '')
  { name: name, volume: 90, pitch: 100, pan: 0 }
end

def vehicle
  { bgm: sound, characterName: '', characterIndex: 0, startMapId: 0, startX: 0, startY: 0 }
end

# --- System.json -----------------------------------------------------------
# MZ's terms.commands indices are the ones TextManager reads (18 = New Game, 19 = Continue, 11 = Options,
# 21 = To Title, 22 = Cancel...), so the title command window shows real words instead of blanks.
COMMANDS = [
  'Fight', 'Escape', 'Attack', 'Guard', 'Item', 'Skill', 'Equip', 'Status',
  'Formation', 'Save', 'Game End', 'Options', 'Weapon', 'Armor', 'Key Item',
  'Equip', 'Optimize', 'Clear', 'New Game', 'Continue', '', 'To Title',
  'Cancel', '', 'Buy', 'Sell'
].freeze

# The message terms MZ's option/status windows read. Only the ones a boot to the map can reach need text; the rest
# are present (empty) so a lookup never resolves to undefined.
MESSAGE_KEYS = %w[
  actionFailure actorDamage actorDrain actorGain actorLoss
  actorNoDamage actorNoHit actorRecovery alwaysDash autosave
  bgmVolume bgsVolume buffAdd buffRemove commandRemember
  counterAttack criticalToActor criticalToEnemy debuffAdd
  defeat emerge enemyDamage enemyDrain enemyGain enemyLoss
  enemyNoDamage enemyNoHit enemyRecovery escapeFailure
  escapeStart evasion expNext expTotal file levelUp
  loadMessage magicEvasion magicReflection meVolume obtainExp
  obtainGold obtainItem obtainSkill partyName possession
  preemptive saveMessage seVolume substitute surprise
  touchUI useItem victory
].freeze

system = {
  gameTitle: 'MZ Testbed',
  versionId: 1,
  locale: 'en_US',
  hasEncryptedImages: false,
  hasEncryptedAudio: false,
  encryptionKey: '',
  title1Name: '',
  title2Name: '',
  optDrawTitle: true,
  titleBgm: sound,
  titleCommandWindow: { background: 0, offsetX: 0, offsetY: 0 },
  battleback1Name: '',
  battleback2Name: '',
  battleBgm: sound,
  victoryMe: sound,
  defeatMe: sound,
  gameoverMe: sound,
  # The 24 system SEs. The common UI sounds (0 Cursor, 1 OK, 2 Cancel, 3 Buzzer) point at the authored Beep.ogg so
  # menu interaction actually plays through the audio bridge; the rest stay silent.
  sounds: Array.new(24) { |i| i < 4 ? sound('Beep') : sound },
  airship: vehicle,
  boat: vehicle,
  ship: vehicle,
  windowTone: [0, 0, 0, 0],
  currencyUnit: 'G',
  partyMembers: [1],
  startMapId: 1,
  startX: 8,
  startY: 6,
  editMapId: 1,
  switches: [nil, 'sw', 'sw2'],
  # Five variables, not one: `Game_Variables.setValue` silently ignores any id at or past the length of this table
  # (`variableId < $dataSystem.variables.length`), so an event writing an undeclared variable is a no-op with no
  # error anywhere. Map 1's parallel event writes `var`, map 2's writes `var2`, which is how the transfer probe tells
  # the destination's events apart from the start map's.
  variables: [nil, 'var', 'var2', 'var3', 'var4', 'var5'],
  armorTypes: [nil, 'General Armor'],
  weaponTypes: [nil, 'Dagger'],
  skillTypes: [nil, 'Magic'],
  equipTypes: [nil, 'Weapon', 'Shield', 'Head', 'Body', 'Accessory'],
  elements: [nil, '', 'Fire', 'Ice'],
  attackMotions: [nil, { type: 0, weaponImageId: 0 }],
  magicSkills: [1],
  terms: {
    basic: %w[Level Lv HP HP MP MP TP TP],
    commands: COMMANDS,
    params: ['Max HP', 'Max MP', 'Attack', 'Defense', 'M.Attack', 'M.Defense', 'Agility', 'Luck'],
    messages: MESSAGE_KEYS.to_h { |k| [k, ''] }
  },
  itemCategories: [true, true, true, true],
  menuCommands: [true, true, true, true, true, true],
  battleSystem: 0,
  optDisplayTp: true,
  optExtraExp: false,
  optFloorDeath: false,
  optFollowers: true,
  optKeyItemsLimit: false,
  optSideView: false,
  optSlipDeath: false,
  optTransparent: false,
  optAutosave: false,
  tileSize: TILE,
  advanced: {
    gameId: 1,
    screenWidth: 816,
    screenHeight: 624,
    uiAreaWidth: 808,
    uiAreaHeight: 616,
    # The authored font (scripts/gen/sample-font.rb), shipped as .woff because that is what real MZ projects ship,
    # which also makes CI exercise the WOFF unpacker in mvcanvas.cxx.
    mainFontFilename: 'Sample.woff',
    numberFontFilename: 'Sample.woff',
    fallbackFonts: '',
    fontSize: 26,
    windowOpacity: 192,
    screenScale: 1,
    numberInputVariableId: 0
  }
}
OUT.write_json('System.json', system)

# --- Audio -----------------------------------------------------------------
# The beep is a plain WAV body named `.ogg`: real MZ only ever asks for `.ogg` (AudioManager.audioFileExt), and
# scripts/gen/mz-encrypted.rb only encrypts `.png`/`.ogg`/`.m4a`, so this is what puts encrypted audio in the derived
# bed. SDL_mixer sniffs the RIFF magic from the bytes, so the extension does not matter for playback, and no Ogg
# encoder is needed.
OUT.write_wav('audio/se/Beep.ogg')

# --- Windowskin ------------------------------------------------------------
# img/system/Window.png is the skin every Window_Base draws from, and the image ColorManager samples the 32 text
# colours out of. Its 192x192 quadrants are: top-left window background (stretched), bottom-left tiling overlay,
# top-right the 9-slice frame (24px corners/edges), bottom-right the cursor + colour table.
def gen_windowskin
  q = 96
  c = Canvas.new(192, 192)
  c.fill(0, 0, q, q, [40, 56, 112])     # background (blue)
  c.fill(q, 0, q, q, [160, 176, 224])   # 9-slice frame (light blue)
  # Cursor: the 48x48 block at (96, 96) — a light frame MZ stretches over the selected item.
  c.fill(q, q, 48, 48, [255, 255, 255, 48])
  c.frame(q, q, 48, 48, [255, 255, 255, 200], 2)
  # The 32-entry text-colour table ColorManager.textColor reads: 8x8 swatches laid out 8 per row starting at
  # (96, 144). Entry 0 (white) is the normal text colour; the rest are distinguishable hues.
  palette = [
    [255, 255, 255], [32, 160, 214], [255, 120, 76], [102, 204, 64],
    [128, 192, 240], [192, 128, 255], [204, 204, 64], [128, 128, 128],
    [192, 192, 192], [32, 208, 255], [255, 176, 128], [128, 255, 128],
    [192, 224, 255], [224, 176, 255], [255, 255, 128], [224, 224, 224],
    [32, 32, 32], [255, 64, 64], [64, 255, 64], [64, 64, 255],
    [255, 255, 64], [64, 255, 255], [255, 64, 255], [160, 160, 160],
    [208, 208, 208], [255, 128, 128], [128, 255, 128], [128, 128, 255],
    [255, 255, 128], [128, 255, 255], [255, 128, 255], [240, 240, 240]
  ]
  palette.each_with_index { |col, i| c.fill(q + (i % 8) * 8, 144 + (i / 8) * 8, 8, 8, col) }
  OUT.write_png('img/system/Window.png', c.w, c.h, c.px)
end

gen_windowskin

# --- ButtonSet -------------------------------------------------------------
# MZ's touch UI. 11 blocks of 48x48 across (cancel x2, pageup, pagedown, down, up, down2, up2, ok x2, menu) and two
# rows: cold (top) and hot/pressed (bottom). Sprite_Button.checkBitmap throws unless the sheet is >= 11 blocks wide.
def gen_buttonset
  blocks = 11
  bw = bh = 48
  c = Canvas.new(bw * blocks, bh * 2)
  2.times do |row|
    plate = row.zero? ? [72, 80, 104] : [120, 132, 168]
    edge = [160, 176, 224]
    glyph = [236, 240, 255]
    blocks.times do |b|
      x0 = b * bw
      y0 = row * bh
      c.fill(x0 + 2, y0 + 2, bw - 4, bh - 4, plate)
      c.frame(x0 + 2, y0 + 2, bw - 4, bh - 4, edge, 2)
      cx = x0 + bw / 2
      cy = y0 + bh / 2
      # A bar for the wide (cancel/ok) plates, a chevron for the arrows.
      if [0, 1, 8, 9].include?(b)
        c.fill(cx - 8, cy - 2, 16, 4, glyph)
      else
        up = [5, 7, 2].include?(b)
        8.times do |i|
          dy = up ? -i : i
          c.fill(cx - i, cy + dy - 4, 1, 2, glyph)
          c.fill(cx + i, cy + dy - 4, 1, 2, glyph)
        end
      end
    end
  end
  OUT.write_png('img/system/ButtonSet.png', c.w, c.h, c.px)
end

gen_buttonset

# --- IconSet ---------------------------------------------------------------
# 32x32 icons, 16 per row. Nothing references an icon, but Scene_Boot preloads the sheet, so an authored image keeps
# the preload honest instead of resolving to the host's 1x1 placeholder.
def gen_iconset
  cell = 32
  cols = 16
  rows = 20
  c = Canvas.new(cell * cols, cell * rows)
  cols.times do |i|
    shade = 80 + i * 10
    c.frame(i * cell + 6, 6, 20, 20, [shade, 200 - i * 8, 220], 2)
  end
  OUT.write_png('img/system/IconSet.png', c.w, c.h, c.px)
end

gen_iconset

# `img/system/Balloon.png` and `img/system/Shadow1.png` are reserved by Spriteset_Map: MZ asks ImageManager for both
# while building the map scene. Unencrypted, a missing image resolves to a loaded 1x1 placeholder; encrypted, it is a
# 404 that makes `ImageManager.isReady()` throw on every frame and the map scene never starts.
def gen_balloon
  cell = 48
  cols = 8
  rows = 10
  c = Canvas.new(cell * cols, cell * rows)
  rows.times do |r|
    cols.times do |col|
      x0 = col * cell
      y0 = r * cell
      # A blob that grows across the frames, so a played balloon visibly animates.
      grow = 6 + (col * 2)
      cell.times do |y|
        cell.times do |x|
          dx = (x - cell / 2.0) / grow.to_f
          dy = (y - cell / 2.0) / grow.to_f
          c.set(x0 + x, y0 + y, [250, 250, 250, 235]) if dx * dx + dy * dy <= 1.0
        end
      end
    end
  end
  OUT.write_png('img/system/Balloon.png', c.w, c.h, c.px)
end

# The airship/character drop shadow: one soft dark ellipse.
def gen_shadow
  cell = 48
  c = Canvas.new(cell, cell)
  cell.times do |y|
    cell.times do |x|
      dx = (x - cell / 2.0) / 20.0
      dy = (y - cell / 2.0) / 10.0
      c.set(x, y, [0, 0, 0, 110]) if dx * dx + dy * dy <= 1.0
    end
  end
  OUT.write_png('img/system/Shadow1.png', cell, cell, c.px)
end

gen_balloon
gen_shadow

# --- Animation sheet -------------------------------------------------------
# An MV-format animation (one with `frames`) is drawn by `Sprite_AnimationMV` from a plain sprite sheet; the other
# kind needs Effekseer, which our host does not initialise. The sheet is the MV layout
# `Sprite_AnimationMV.updateCellSprite` indexes: 192x192 cells, five per row.
#
# Each pattern is a filled disc of the same radius, differing only in colour: a smoke test captures one frame at a
# moment it does not control, and equal-area cells make any captured frame the same amount of evidence.
ANIM_NAME = 'Burst'
ANIM_CELL = 192
ANIM_PATTERNS = 5
ANIM_RADIUS = 72

def gen_animation
  c = Canvas.new(ANIM_CELL * ANIM_PATTERNS, ANIM_CELL)
  ANIM_PATTERNS.times do |p|
    ox = p * ANIM_CELL
    cx = cy = ANIM_CELL / 2
    # Cyan fading to magenta at full alpha: the map under it is green, so any pixel of this on screen is unmistakable.
    col = [60 + p * 48, 230 - p * 40, 255, 255]
    ANIM_CELL.times do |y|
      ANIM_CELL.times do |x|
        c.set(ox + x, y, col) if Math.hypot(x - cx, y - cy) <= ANIM_RADIUS
      end
    end
  end
  OUT.write_png("img/animations/#{ANIM_NAME}.png", c.w, c.h, c.px)
end

gen_animation

# --- Character sprite ------------------------------------------------------
# A tiny authored walk sheet so the player is visible on the map. The "$" prefix marks a single-character (big)
# sheet: 3 walk columns x 4 direction rows, each cell 48x48 — MZ reads it the same way MV does.
CHAR_NAME = '$Hero'

def gen_character
  cols = 3
  rows = 4
  c = Canvas.new(TILE * cols, TILE * rows)
  skin = [245, 205, 170]
  shirt = [200, 60, 60]
  legs = [60, 60, 110]
  rows.times do |row|     # direction: down/left/right/up
    cols.times do |col|   # walk frame 0..2
      oy = row * TILE
      cx = col * TILE + TILE / 2
      c.fill(cx - 6, oy + 10, 12, 12, skin)  # head
      c.fill(cx - 9, oy + 22, 18, 16, shirt) # body
      lift = [0, 2, 0][col]                  # alternating stride
      c.fill(cx - 8, oy + 38 - lift, 6, 8, legs)
      c.fill(cx + 2, oy + 38 - (2 - lift), 6, 8, legs)
    end
  end
  OUT.write_png("img/characters/#{CHAR_NAME}.png", c.w, c.h, c.px)
end

gen_character

# --- Tileset (a minimal authored A5 set: grass floor + stone wall) ---------
# tileId 1536 (A5 index 0) is the floor, 1537 (A5 index 1) the wall — MZ's Tilemap maps those ids to the first two
# 48x48 cells of the A5 sheet's top row, the same as MV.
A5_COLS = 8 # a standard A5 sheet is 384x768
A5_ROWS = 16
FLOOR_ID = 1536
WALL_ID = 1537

def gen_tileset
  c = Canvas.new(TILE * A5_COLS, TILE * A5_ROWS)
  cell = lambda do |col, row, fill, edge|
    c.fill(col * TILE, row * TILE, TILE, TILE, fill)
    c.frame(col * TILE, row * TILE, TILE, TILE, edge)
  end
  cell.call(0, 0, [86, 132, 74], [66, 104, 58])    # A5 index 0: grass floor
  cell.call(1, 0, [120, 116, 110], [86, 84, 80])   # A5 index 1: stone wall
  OUT.write_png('img/tilesets/Sample_A5.png', c.w, c.h, c.px)
end

gen_tileset

# Passability flags are indexed by tileId: the floor is fully passable (0), the wall blocks all four directions.
tileset_flags = [0] * 8192
tileset_flags[WALL_ID] = 0x0f
# The empty tile (id 0) must carry 0x10, "no effect on passage": Game_Map's checkPassage lets the first tile not so
# marked decide, so a plain 0 would make the empty upper layers answer "passable" over every wall. Editor-written
# tilesets flag id 0 this way.
tileset_flags[0] = 0x10
OUT.write_json('Tilesets.json', [nil, {
  id: 1, name: 'Sample', note: '', mode: 1,
  flags: tileset_flags,
  # Order: A1,A2,A3,A4,A5,B,C,D,E — only A5 (index 4) is authored.
  tilesetNames: ['', '', '', '', 'Sample_A5', '', '', '', '']
}])

# --- Actors / Classes ------------------------------------------------------
OUT.write_json('Actors.json', [nil, {
  id: 1, name: 'Hero', nickname: '', note: '', profile: '',
  classId: 1, initialLevel: 1, maxLevel: 99,
  characterName: CHAR_NAME, characterIndex: 0,
  faceName: '', faceIndex: 0,
  battlerName: '', equips: [0, 0, 0, 0, 0], traits: []
}])

# Class param curve: 8 params x 100 levels (MZ indexes params[p][level], so a length-100 row covers levels 0..99).
OUT.write_json('Classes.json', [nil, {
  id: 1, name: 'Class', note: '',
  expParams: [30, 20, 30, 30],
  params: Array.new(8) { |p| [[400, 80, 30, 30, 30, 30, 30, 30][p]] * 100 },
  learnings: [{ level: 1, note: '', skillId: 1 }],
  traits: [
    { code: 51, dataId: 1, value: 0 }, # add weapon type: Dagger
    # The armor type is a separate trait; without it the shield is never selectable, with no error to say why.
    { code: 52, dataId: 1, value: 0 }, # add armor type: General Armor
    { code: 41, dataId: 1, value: 0 }, # add skill type: Magic
    # Hit rate is xparam 0, which is 0 unless a trait grants it: without this every physical attack misses and a
    # battle can never end. Editor-created classes carry it at 95%.
    { code: 22, dataId: 0, value: 0.95 }, # xparam HIT 95%
    { code: 22, dataId: 1, value: 0.05 }  # xparam EVA 5%
  ]
}])

# --- Skills (1 = Attack, 2 = Guard are hard-referenced by the engine) ------
def skill(sid, name, scope: 1, formula: 'a.atk * 2 - b.def', dtype: 1)
  {
    id: sid, name: name, note: '', description: '',
    stypeId: 0, mpCost: 0, tpCost: 0, scope: scope,
    occasion: 1, speed: 0, successRate: 100, repeats: 1,
    tpGain: 0, hitType: 1, animationId: 0, messageType: 0,
    message1: '', message2: '', iconIndex: 0,
    requiredWtypeId1: 0, requiredWtypeId2: 0,
    damage: { type: dtype, elementId: 0, formula: formula, variance: 20, critical: true },
    effects: []
  }
end

OUT.write_json('Skills.json', [nil, skill(1, 'Attack'), skill(2, 'Guard', scope: 11, formula: '0', dtype: 0)])

# --- States (state 1 = Knockout, hard-referenced by the engine) ------------
OUT.write_json('States.json', [nil, {
  id: 1, name: 'Knockout', note: '',
  autoRemovalTiming: 0, chanceByDamage: 100, iconIndex: 0,
  maxTurns: 1, minTurns: 1, motion: 3, overlay: 0, priority: 100,
  message1: '', message2: '', message3: '', message4: '',
  releaseByDamage: false, removeAtBattleEnd: false,
  removeByDamage: false, removeByRestriction: false,
  removeByWalking: false, restriction: 4, stepsToRemove: 100,
  traits: []
}])

# --- Enemies / Troops (valid battle data; no encounter is set on map 1) ----
# The battler image is not cosmetic: `Sprite_Enemy.updateBitmap` only loads a bitmap when the name differs from its
# initial "", so an enemy with an empty battlerName leaves `this.bitmap` undefined and `updateFrame` throws on every
# battle frame. That is rmmz's own behaviour; the editor never writes an empty battlerName.
ENEMY_NAME = 'Slime'

# A front-view battler: a blob with a highlight, on transparent ground.
def gen_enemy
  w = h = 144
  c = Canvas.new(w, h)
  cx = w / 2
  cy = h / 2 + 16
  h.times do |y|
    w.times do |x|
      # A squashed ellipse — wider than it is tall.
      dx = (x - cx) / 62.0
      dy = (y - cy) / 44.0
      next unless dx * dx + dy * dy <= 1.0

      shade = 120 + (70 * (1.0 - (y - (cy - 44)) / 88.0)).to_i
      c.set(x, y, [60, [255, shade + 40].min, 110, 235])
    end
  end
  # A highlight, so a frame check can tell the sprite apart from a filled rectangle.
  ((cy - 34)...(cy - 14)).each do |y|
    ((cx - 24)...(cx - 4)).each do |x|
      c.set(x, y, [230, 255, 240, 235]) if (x - (cx - 14))**2 + (y - (cy - 24))**2 <= 100
    end
  end
  OUT.write_png("img/enemies/#{ENEMY_NAME}.png", w, h, c.px)
end

gen_enemy

OUT.write_json('Enemies.json', [nil, {
  id: 1, name: 'Slime', note: '',
  battlerName: ENEMY_NAME, battlerHue: 0,
  params: [100, 0, 20, 20, 20, 20, 20, 20],
  exp: 10, gold: 5,
  actions: [{ conditionParam1: 0, conditionParam2: 0, conditionType: 0, rating: 5, skillId: 1 }],
  dropItems: [{ dataId: 0, denominator: 1, kind: 0 }],
  # The same hit trait the class needs: without it the slime misses forever too.
  traits: [{ code: 22, dataId: 0, value: 0.95 }]
}])
OUT.write_json('Troops.json', [nil, {
  id: 1, name: 'Slime', members: [{ enemyId: 1, x: 408, y: 300, hidden: false }],
  pages: [{ conditions: { actorHp: 50, actorId: 1, actorValid: false,
                          enemyHp: 50, enemyIndex: 0,
                          enemyValid: false, switchId: 1,
                          switchValid: false, turnA: 0, turnB: 0,
                          turnEnding: false, turnValid: false },
            list: [{ code: 0, indent: 0, parameters: [] }],
            span: 0 }]
}])

# --- Items -----------------------------------------------------------------
# One usable item, so the menu has something to do. `scope` 7 (one ally) puts the actor-selection window in the flow,
# `occasion` 0 (always) keeps it usable from the menu, and the flat recovery (`value2`) lets the probe assert an exact
# figure. A HP-recovery item is only enabled while someone is hurt, so the probe wounds the actor first.
POTION_HEAL = 100

OUT.write_json('Items.json', [nil, {
  id: 1, name: 'Potion', note: '', description: 'Restores HP.',
  iconIndex: 0, itypeId: 1, price: 50, consumable: true,
  scope: 7, occasion: 0, speed: 0, successRate: 100, repeats: 1,
  tpGain: 0, hitType: 0, animationId: 0,
  damage: { type: 0, elementId: 0, formula: '0', variance: 20, critical: false },
  effects: [{ code: 11, dataId: 0, value1: 0, value2: POTION_HEAL }]
}])

# --- Equipment -------------------------------------------------------------
# A weapon and an armor so Scene_Equip has something to put in a slot. Each needs an `etypeId` matching a slot and a
# class trait allowing its type (codes 51/52 above); neither mismatch reports anything.
WEAPON_ATK = 20
ARMOR_DEF = 15

OUT.write_json('Weapons.json', [nil, {
  id: 1, name: 'Dagger', note: '', description: '',
  animationId: 1, etypeId: 1, wtypeId: 1, iconIndex: 0, price: 100,
  # params are [mhp, mmp, atk, def, mat, mdf, agi, luk] deltas.
  params: [0, 0, WEAPON_ATK, 0, 0, 0, 0, 0],
  traits: []
}])
OUT.write_json('Armors.json', [nil, {
  id: 1, name: 'Shield', note: '', description: '',
  atypeId: 1, etypeId: 2, iconIndex: 0, price: 100,
  params: [0, 0, 0, ARMOR_DEF, 0, 0, 0, 0],
  traits: []
}])

# --- Animations ------------------------------------------------------------
# One MV-format animation: four frames walking patterns 0..3 of the sheet; each cell is [pattern, x, y, scale%,
# rotation, mirror, opacity, blendMode]. Frame 3 is additive (blendMode 1) because nothing else in the bed asks the
# renderer for a non-normal blend. `position: 1` centres it on the target; `timings` is empty so a smoke test's frame
# diff measures the animation and not a screen flash.
OUT.write_json('Animations.json', [nil, {
  id: 1, name: ANIM_NAME,
  displayType: 0, effectName: '', flashTimings: [], soundTimings: [],
  offsetX: 0, offsetY: 0, rotation: { x: 0, y: 0, z: 0 },
  scale: 100, speed: 100, alignBottom: false,
  animation1Name: ANIM_NAME, animation1Hue: 0,
  animation2Name: '', animation2Hue: 0,
  position: 1,
  frames: [
    [[0, 0, 0, 100, 0, 0, 255, 0]],
    [[1, 0, 0, 100, 0, 0, 255, 0]],
    [[2, 0, 0, 100, 0, 0, 255, 0]],
    [[3, 0, 0, 100, 0, 0, 255, 1]]
  ],
  timings: []
}])

# --- MapInfos + maps -------------------------------------------------------
# Two maps, so Transfer Player, the Scene_Map re-creation and the arriving map's event setup all run. Map 2 is laid
# out differently (a cross rather than a border room) and its parallel event writes a different variable.
OUT.write_json('MapInfos.json', [nil, {
  id: 1, name: 'Sample Map', order: 1, parentId: 0,
  expanded: false, scrollX: 0, scrollY: 0
}, {
  id: 2, name: 'Second Map', order: 2, parentId: 0,
  expanded: false, scrollX: 0, scrollY: 0
}])

W = 17
H = 13
# 6 layers (4 tile + shadow + region); only the ground layer (z=0) is filled. Indexing matches Game_Map.tileId:
# data[(z*H + y)*W + x].
def ground_layer
  data = [0] * (W * H * 6)
  H.times do |y|
    W.times { |x| data[y * W + x] = yield(x, y) ? WALL_ID : FLOOR_ID }
  end
  data
end

map_data = ground_layer { |x, y| x.zero? || y.zero? || x == W - 1 || y == H - 1 }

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

# --- Common events ---------------------------------------------------------
# A parallel common event (trigger 2, active while its switch is on) runs on an interpreter of its own; a called one
# (trigger 0) runs through command117's child interpreter. Each writes its own variable, and the parallel one is gated
# on switch 2 so it stays independent of the save probe (which sets switch 1).
COMMON_PARALLEL_VAR = 3
COMMON_PARALLEL_VALUE = 11
COMMON_CALLED_VAR = 4
COMMON_CALLED_VALUE = 22

OUT.write_json('CommonEvents.json', [nil, {
  id: 1, name: 'ParallelCommon', trigger: 2, switchId: 2,
  list: [
    command(122, [COMMON_PARALLEL_VAR, COMMON_PARALLEL_VAR, 0, 0, COMMON_PARALLEL_VALUE]),
    command(0, [])
  ]
}, {
  id: 2, name: 'CalledCommon', trigger: 0, switchId: 1,
  list: [
    command(122, [COMMON_CALLED_VAR, COMMON_CALLED_VAR, 0, 0, COMMON_CALLED_VALUE]),
    command(0, [])
  ]
}])

# A parallel-process event (trigger 4) that keeps setting variable 1 = 42 via Control Variables (122), so a headless
# boot proves the map and its interpreter run.
test_event = {
  id: 1, name: 'ParallelTest', note: '', x: 2, y: 2,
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

# Map 2: the transfer destination. A wall cross through an open floor, so a frame from here is unmistakably not map 1.
map2_data = ground_layer { |x, y| x == W / 2 || y == H / 2 }

# The arriving map's own parallel event writes variable 2 (map 1's writes variable 1), so the probe can assert the
# destination's events were loaded and are running.
second_map_event = {
  id: 1, name: 'ArrivalTest', note: '', x: 1, y: 1,
  pages: [event_page(4, [
                       command(122, [2, 2, 0, 0, 7]), # var[2] = 7
                       command(0, [])
                     ])]
}

# Map 2 is the only map with a random encounter, so probes walking on map 1 are never interrupted. With
# encounterStep 2, `makeEncounterCount` puts an encounter at most three steps away.
OUT.write_json('Map002.json', {
  autoplayBgm: false, autoplayBgs: false,
  bgm: sound, bgs: sound,
  battleback1Name: '', battleback2Name: '',
  data: map2_data,
  disableDashing: false, displayName: '',
  encounterList: [{ troopId: 1, weight: 100, regionSet: [] }],
  encounterStep: 2,
  events: [nil, second_map_event],
  height: H, width: W, note: '',
  parallaxLoopX: false, parallaxLoopY: false, parallaxName: '',
  parallaxShow: true, parallaxSx: 0, parallaxSy: 0,
  scrollType: 0, specifyBattleback: false, tilesetId: 1
})
