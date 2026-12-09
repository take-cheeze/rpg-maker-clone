# frozen_string_literal: true

# Generates the compiled-script fixtures under scripts/renpy/fixtures/rpyc/, read by scripts/renpy/testbed_check.rb
# and the rpyc boot smoke.
#
# The renpy.ast objects are written with the module/class names and the pickled state Ren'Py itself writes
# (renpy/script.py, renpy/cslots.pyx, renpy/object.py), byte for byte as Python's pickler would (pickle_writer.rb):
#   * script.rpyc, archived.rpyc (inside scripts.rpa): "RENPY RPC2" slot table, protocol 5, Ren'Py 8 cslot state
#     (None, {slots}), PyCode's tuple state and renpy.astsupport.PyExpr strings.
#   * legacy.rpyc: Ren'Py 6/7 shape -- a bare zlib'd protocol-2 pickle, dict state, renpy.ast.PyExpr.
#   * shadow.rpyc next to shadow.rpy: the .rpy must win.
# Run:
#   ruby scripts/renpy/gen_rpyc_fixture.rb
#
# String identity matters to the pickle memo (see pickle_writer.rb): literals here are Python constants, and a
# `.dup` or a split marks a string Python builds at run time.
require 'fileutils'
require 'zlib'
require_relative 'pickle_writer'
require_relative 'rpa_writer'

GAME = File.join(__dir__, 'fixtures', 'rpyc', 'game')
FILENAME = 'game/script.rpy'
HIGHEST_PROTOCOL = 5

# One Pickle::Global per class, so a second reference is a memo hit as in Python.
CLASSES = {}

def global(module_name, name)
  CLASSES[[module_name, name]] ||= Pickle::Global.new(module_name, name)
end

# True pickles like Ren'Py 8's cslots, false like the Ren'Py 6/7 Object.__getstate__ dict.
$cslots = true

# A renpy.ast node: fixed slots, then the fields in keyword order.
def node(cls, lineno, **fields)
  d = { 'filename' => FILENAME, 'linenumber' => lineno, 'col_offset' => 0, 'next' => nil }
  fields.each { |k, v| d[k.name] = v }
  if $cslots
    state = Pickle.tuple(nil, d)
  else
    d['name'] = d.delete('_name') if d.key?('_name')
    d.delete('col_offset')
    state = d
  end
  Pickle::Reduced.new(global('renpy.ast', cls), [], state)
end

# 0xdeadbeef: a hashcode past 31 bits, which pickles as LONG1.
def pycode(source, line, mode = 'exec')
  state = Pickle.tuple(1, source, Pickle.tuple(FILENAME, line), mode, 3, 0xDEADBEEF, 0)
  Pickle::Reduced.new(global('renpy.ast', 'PyCode'), [], state)
end

# A str subclass: NEWOBJ with a run-time copy of the string (str(self)), the filename and the line.
def pyexpr(str, line = 1, module_name = 'renpy.astsupport')
  Pickle::Reduced.new(global(module_name, 'PyExpr'), [str.dup, FILENAME, line], Pickle::NO_STATE)
end

def old_pyexpr(str, line = 1) = pyexpr(str, line, 'renpy.ast')

def revertable_list = Pickle::Reduced.new(global('renpy.revertable', 'RevertableList'), [], Pickle::NO_STATE)

# renpy.atl / renpy.sl2.slast nodes: plain-object dict state, the (filename, line) in `loc` (ATL) or `location` (SL2).
def located(module_name, cls, loc_key, lineno, **fields)
  d = { loc_key => Pickle.tuple(FILENAME, lineno) }
  fields.each { |k, v| d[k.name] = v }
  Pickle::Reduced.new(global(module_name, cls), [], d)
end

def atl(cls, lineno, **fields) = located('renpy.atl', cls, 'loc', lineno, **fields)
def slast(cls, lineno, **fields) = located('renpy.sl2.slast', cls, 'location', lineno, **fields)

# A stand-in for the displayable callable SL2 keeps, pickled by name; the names are split at run time.
def global_ref(path)
  module_name, _, name = path.rpartition('.')
  global(module_name, name)
end

MULTI_BOX = global_ref(+'renpy.display.layout.MultiBox')
TEXT = global_ref(+'renpy.text.text.Text')
TEXT_BUTTON = global_ref(+'renpy.ui._textbutton')

def mp(line, warper = nil, duration = '0', props = [], exprs = [])
  atl('RawMultipurpose', line, warper: warper, duration: duration, properties: props.dup, expressions: exprs.dup,
                               splines: [], revolution: nil, circles: '0', warp_function: nil)
end

def sl(line, fn, style, pos: [], kw: [], children: [])
  slast('SLDisplayable', line, displayable: fn, style: style, positional: pos.dup, keyword: kw.dup,
                               children: children.dup)
end

def say(line, who, what, **kw)
  node('Say', line, who: who, what: what, with_: nil, attributes: nil, **kw)
end

# str.split returns the string itself when there is nothing to split.
def imspec(name, tag: nil, at: [], layer: nil, behind: [])
  parts = name.include?(' ') ? name.split : [name]
  Pickle.tuple(Pickle.tuple(*parts), nil, tag, at.dup, layer, nil, behind.dup)
end

def py(line, src) = node('Python', line, code: pycode(src, line), store: 'store', hide: false)
def init(line, prio, *block) = node('Init', line, block: block, priority: prio)
def us(line, text) = node('UserStatement', line, line: text, parsed: nil, block: revertable_list)
def t(*items) = Pickle.tuple(*items)

def script_stmts
  [
    init(1, 0, node('Define', 1, varname: 'e', store: 'store', operator: '=',
                                 index: nil, code: pycode(pyexpr('Character("Eileen")'), 1))),
    init(2, 500, node('Image', 2, imgname: t('bg', 'room'), code: pycode(pyexpr('"bg.png"'), 2), atl: nil)),
    init(3, 0, py(4, "flag = True\nif flag:\n    count = 1")),
    init(6, 0, node('Default', 6, varname: 'seen', store: 'store', code: pycode(pyexpr('False'), 6))),
    node('Label', 8, _name: 'start', block: [
      node('Scene', 9, imspec: imspec('bg room'), layer: 'master', atl: nil),
      node('Show', 10, imspec: imspec('eileen happy', at: ['left']), atl: nil),
      node('With', 11, expr: 'None', paired: 'dissolve'),
      node('Show', 11, imspec: imspec('eileen happy'), atl: nil),
      node('With', 11, expr: 'dissolve', paired: nil),
      say(12, 'e', 'Compiled hello.'),
      say(13, nil, 'Narrated line.'),
      py(14, 'count += 1'),
      us(15, 'nvl clear'),
      us(16, 'pause 0.5'),
      us(17, 'window hide'),
      us(18, 'play sound "audio/beep.wav"'),
      us(19, 'show screen hud'),
      node('Call', 20, label: 'legacy', expression: false, arguments: nil, global_label: ''),
      node('Pass', 20),
      node('Menu', 21, items: [
        t('Pick one.', 'True', nil),
        t('Go left', 'True', [say(23, 'e', 'You went left.'), node('Jump', 24, target: 'after', expression: false)]),
        t('Go right', pyexpr('flag'), [say(26, 'e', 'You went right.')])
      ], set: nil, with_: nil, has_caption: true, arguments: nil, item_arguments: nil),
      node('If', 27, entries: [
        t(pyexpr('count > 1'), [say(28, 'e', 'Big count.')]),
        t(pyexpr('True'), [say(30, 'e', 'Small count.')])
      ]),
      node('While', 31, condition: pyexpr('count < 3'), block: [py(32, 'count += 1')]),
      node('Jump', 33, target: 'after', expression: false, global_label: '')
    ]),
    node('Label', 34, _name: 'after', block: [
      node('Hide', 35, imspec: imspec('eileen')),
      node('Show', 35, imspec: imspec('eileen happy'),
                       atl: atl('RawBlock', 35, statements: [mp(35, 'ease', '0.5', [t('xalign', pyexpr('0.25'))]),
                                                             mp(35, nil, '0', [], [t('slide', nil)])],
                                                animation: false)),
      say(36, 'e', 'After the menu.'),
      node('Jump', 37, target: 'archived', expression: false, global_label: '')
    ]),
    init(38, 0, node('Transform', 38, varname: 'slide', parameters: nil, store: 'store',
                                      atl: atl('RawBlock', 38, statements: [
                                        mp(39, nil, '0', [t('xalign', pyexpr('0.0'))]),
                                        mp(40, 'linear', '0.5', [t('xalign', pyexpr('1.0'))]),
                                        atl('RawRepeat', 41, repeats: pyexpr('2'))
                                      ], animation: false))),
    init(42, -500, node('Screen', 42, screen: slast(
      'SLScreen', 42, name: 'hud', parameters: nil, keyword: [], children: [
        sl(43, MULTI_BOX, 'vbox', kw: [t('xalign', pyexpr('0.5'))], children: [
          sl(44, TEXT, 'text', pos: [pyexpr('"Compiled HUD"')], kw: [t('size', pyexpr('20'))]),
          slast('SLIf', 45, entries: [
            t(pyexpr('seen'), slast('SLBlock', 45, keyword: [], children: [
              sl(46, TEXT_BUTTON, 'button', pos: [pyexpr('"Back"')], kw: [t('action', pyexpr('Return()'))])
            ]))
          ])
        ])
      ]
    )))
  ]
end

def legacy_stmts
  [
    node('Label', 1, _name: 'legacy', block: [
      say(2, 'e', 'From a legacy rpyc.'),
      node('Python', 3, code: pycode(old_pyexpr('legacy = 1'), 3), store: 'store', hide: false),
      node('Return', 4, expression: nil)
    ])
  ]
end

def pickled(stmts, protocol)
  data = { 'version' => 5_003_000, 'key' => 'unlocked' }
  Pickle.dumps(Pickle.tuple(data, stmts), protocol)
end

# renpy/script.py write_rpyc_header/write_rpyc_data: the magic, three (slot, start, length) words, then each slot's
# zlib data appended, then the md5 (zeroed here).
def rpc2(blob)
  header = 'RENPY RPC2'.b
  start = header.bytesize + 12 * 3
  slots = ''.b
  body = ''.b
  [1, 2].each do |slot|
    data = Zlib::Deflate.deflate(blob, 3)
    slots << [slot, start + body.bytesize, data.bytesize].pack('L<3')
    body << data
  end
  slots << [0, 0, 0].pack('L<3')
  header + slots + body + ("\0" * 16).b
end

def write(name, blob)
  File.binwrite(File.join(GAME, name), blob)
  puts "wrote #{name} #{blob.bytesize} bytes"
end

FileUtils.mkdir_p(GAME)
$cslots = true
write('script.rpyc', rpc2(pickled(script_stmts, HIGHEST_PROTOCOL)))
shadow = [node('Label', 1, _name: 'shadow', block: [say(2, nil, 'from the rpyc')])]
write('shadow.rpyc', rpc2(pickled(shadow, HIGHEST_PROTOCOL)))
archived = [node('Label', 1, _name: 'archived', block: [say(2, 'e', 'From an archived rpyc.'),
                                                        node('Return', 3, expression: nil)])]
write('scripts.rpa', RpaWriter.archive({ 'archived.rpyc' => rpc2(pickled(archived, HIGHEST_PROTOCOL)) }))
$cslots = false
write('legacy.rpyc', Zlib::Deflate.deflate(pickled(legacy_stmts, 2)))
