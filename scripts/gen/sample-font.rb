# frozen_string_literal: true

# Author the test beds' font: a tiny TrueType face we own, plus its WOFF wrapper.
#
# The MV/MZ text path rasterises the game's own bundled font with stb_truetype (mruby-mvjs/src/mvcanvas.cxx), and the
# fonts real projects use are not redistributable. This writes a font that is entirely ours: a 5x7 dot-matrix face
# covering ASCII 32..126 (plus U+00D7), each lit cell a square contour, hand-assembled into the minimum set of sfnt
# tables stb_truetype needs (cmap/glyf/head/hhea/hmtx/loca/maxp, plus name/post).
#
#   * data/mz-sample/fonts/Sample.woff — the tables in a WOFF 1.0 container, what MZ games ship, so CI covers
#     `woff_to_sfnt` end to end;
#   * data/mv-sample/fonts/Sample.ttf  — the bare sfnt.
#
# Deterministic (the head table's dates are fixed), so re-running is a no-op in git.
require 'fileutils'
require 'zlib'

ROOT = File.expand_path('../../data', __dir__)

UNITS_PER_EM = 1000
CELL = 100                      # one dot-matrix cell, in font units
COLS = 5
ROWS = 7
ADVANCE = (COLS + 1) * CELL     # one blank column of side bearing
ASCENT = ROWS * CELL
DESCENT = -CELL

# A 5x7 face for ASCII 32..126. Each glyph is 7 rows of 5 characters, top row first; '#' lights the cell.
GLYPHS = {
  ' ' => ['     ', '     ', '     ', '     ', '     ', '     ', '     '],
  '!' => ['  #  ', '  #  ', '  #  ', '  #  ', '  #  ', '     ', '  #  '],
  '"' => [' # # ', ' # # ', '     ', '     ', '     ', '     ', '     '],
  '#' => [' # # ', ' # # ', '#####', ' # # ', '#####', ' # # ', ' # # '],
  '$' => ['  #  ', ' ####', '# #  ', ' ### ', '  # #', '#### ', '  #  '],
  '%' => ['##  #', '##  #', '   # ', '  #  ', ' #   ', '#  ##', '#  ##'],
  '&' => [' ##  ', '#  # ', '#  # ', ' ##  ', '#  ##', '#  # ', ' ## #'],
  '\'' => ['  #  ', '  #  ', '     ', '     ', '     ', '     ', '     '],
  '(' => ['   # ', '  #  ', ' #   ', ' #   ', ' #   ', '  #  ', '   # '],
  ')' => [' #   ', '  #  ', '   # ', '   # ', '   # ', '  #  ', ' #   '],
  '*' => ['     ', '# # #', ' ### ', '#####', ' ### ', '# # #', '     '],
  '+' => ['     ', '  #  ', '  #  ', '#####', '  #  ', '  #  ', '     '],
  ',' => ['     ', '     ', '     ', '     ', '  ## ', '  ## ', '   # '],
  '-' => ['     ', '     ', '     ', '#####', '     ', '     ', '     '],
  '.' => ['     ', '     ', '     ', '     ', '     ', '  ## ', '  ## '],
  '/' => ['    #', '    #', '   # ', '  #  ', ' #   ', '#    ', '#    '],
  '0' => [' ### ', '#   #', '#  ##', '# # #', '##  #', '#   #', ' ### '],
  '1' => ['  #  ', ' ##  ', '  #  ', '  #  ', '  #  ', '  #  ', ' ### '],
  '2' => [' ### ', '#   #', '    #', '   # ', '  #  ', ' #   ', '#####'],
  '3' => ['#####', '   # ', '  #  ', '   # ', '    #', '#   #', ' ### '],
  '4' => ['   # ', '  ## ', ' # # ', '#  # ', '#####', '   # ', '   # '],
  '5' => ['#####', '#    ', '#### ', '    #', '    #', '#   #', ' ### '],
  '6' => ['  ## ', ' #   ', '#    ', '#### ', '#   #', '#   #', ' ### '],
  '7' => ['#####', '    #', '   # ', '  #  ', ' #   ', ' #   ', ' #   '],
  '8' => [' ### ', '#   #', '#   #', ' ### ', '#   #', '#   #', ' ### '],
  '9' => [' ### ', '#   #', '#   #', ' ####', '    #', '   # ', ' ##  '],
  ':' => ['     ', '  ## ', '  ## ', '     ', '  ## ', '  ## ', '     '],
  ';' => ['     ', '  ## ', '  ## ', '     ', '  ## ', '  ## ', '   # '],
  '<' => ['   # ', '  #  ', ' #   ', '#    ', ' #   ', '  #  ', '   # '],
  '=' => ['     ', '     ', '#####', '     ', '#####', '     ', '     '],
  '>' => [' #   ', '  #  ', '   # ', '    #', '   # ', '  #  ', ' #   '],
  '?' => [' ### ', '#   #', '    #', '   # ', '  #  ', '     ', '  #  '],
  '@' => [' ### ', '#   #', '# ###', '# # #', '# ###', '#    ', ' ### '],
  'A' => [' ### ', '#   #', '#   #', '#####', '#   #', '#   #', '#   #'],
  'B' => ['#### ', '#   #', '#   #', '#### ', '#   #', '#   #', '#### '],
  'C' => [' ### ', '#   #', '#    ', '#    ', '#    ', '#   #', ' ### '],
  'D' => ['###  ', '#  # ', '#   #', '#   #', '#   #', '#  # ', '###  '],
  'E' => ['#####', '#    ', '#    ', '#### ', '#    ', '#    ', '#####'],
  'F' => ['#####', '#    ', '#    ', '#### ', '#    ', '#    ', '#    '],
  'G' => [' ### ', '#   #', '#    ', '#  ##', '#   #', '#   #', ' ####'],
  'H' => ['#   #', '#   #', '#   #', '#####', '#   #', '#   #', '#   #'],
  'I' => [' ### ', '  #  ', '  #  ', '  #  ', '  #  ', '  #  ', ' ### '],
  'J' => ['  ###', '   # ', '   # ', '   # ', '   # ', '#  # ', ' ##  '],
  'K' => ['#   #', '#  # ', '# #  ', '##   ', '# #  ', '#  # ', '#   #'],
  'L' => ['#    ', '#    ', '#    ', '#    ', '#    ', '#    ', '#####'],
  'M' => ['#   #', '## ##', '# # #', '# # #', '#   #', '#   #', '#   #'],
  'N' => ['#   #', '##  #', '# # #', '#  ##', '#   #', '#   #', '#   #'],
  'O' => [' ### ', '#   #', '#   #', '#   #', '#   #', '#   #', ' ### '],
  'P' => ['#### ', '#   #', '#   #', '#### ', '#    ', '#    ', '#    '],
  'Q' => [' ### ', '#   #', '#   #', '#   #', '# # #', '#  # ', ' ## #'],
  'R' => ['#### ', '#   #', '#   #', '#### ', '# #  ', '#  # ', '#   #'],
  'S' => [' ####', '#    ', '#    ', ' ### ', '    #', '    #', '#### '],
  'T' => ['#####', '  #  ', '  #  ', '  #  ', '  #  ', '  #  ', '  #  '],
  'U' => ['#   #', '#   #', '#   #', '#   #', '#   #', '#   #', ' ### '],
  'V' => ['#   #', '#   #', '#   #', '#   #', '#   #', ' # # ', '  #  '],
  'W' => ['#   #', '#   #', '#   #', '# # #', '# # #', '## ##', '#   #'],
  'X' => ['#   #', '#   #', ' # # ', '  #  ', ' # # ', '#   #', '#   #'],
  'Y' => ['#   #', '#   #', ' # # ', '  #  ', '  #  ', '  #  ', '  #  '],
  'Z' => ['#####', '    #', '   # ', '  #  ', ' #   ', '#    ', '#####'],
  '[' => [' ### ', ' #   ', ' #   ', ' #   ', ' #   ', ' #   ', ' ### '],
  '\\' => ['#    ', '#    ', ' #   ', '  #  ', '   # ', '    #', '    #'],
  ']' => [' ### ', '   # ', '   # ', '   # ', '   # ', '   # ', ' ### '],
  '^' => ['  #  ', ' # # ', '#   #', '     ', '     ', '     ', '     '],
  '_' => ['     ', '     ', '     ', '     ', '     ', '     ', '#####'],
  '`' => [' #   ', '  #  ', '     ', '     ', '     ', '     ', '     '],
  '{' => ['   ##', '  #  ', '  #  ', ' #   ', '  #  ', '  #  ', '   ##'],
  '|' => ['  #  ', '  #  ', '  #  ', '  #  ', '  #  ', '  #  ', '  #  '],
  '}' => ['##   ', '  #  ', '  #  ', '   # ', '  #  ', '  #  ', '##   '],
  '~' => ['     ', '     ', ' #  #', '# ## ', '     ', '     ', '     '],
  # U+00D7 MULTIPLICATION SIGN: `Window_ShopNumber` draws it between the item and the quantity.
  "×" => ['     ', '     ', '#   #', ' # # ', '  #  ', ' # # ', '#   #']
}
# Lower case reuses the upper-case shapes: a 5x7 matrix has no room for a real lower case.
('a'..'z').each { |c| GLYPHS[c] = GLYPHS[c.upcase] }
GLYPHS.freeze

CHARS = ((32..126).map(&:chr) + ["×"]).freeze

def pad4(data)
  data + ("\0" * (-data.bytesize % 4)).b
end

# The lit cells of `ch` as closed square contours, in font units (y up).
def glyph_contours(ch)
  contours = []
  GLYPHS.fetch(ch, GLYPHS[' ']).each_with_index do |row, r|
    row.each_char.with_index do |cell, c|
      next unless cell == '#'

      x0 = (c + 1) * CELL            # +1 for the left side bearing
      y1 = (ROWS - r) * CELL         # row 0 is the top
      y0 = y1 - CELL
      x1 = x0 + CELL
      # Clockwise in a y-up space, so the non-zero winding fills it.
      contours << [[x0, y0], [x0, y1], [x1, y1], [x1, y0]]
    end
  end
  contours
end

# One simple-glyph record (empty for a blank glyph, as the spec allows).
def glyf_entry(ch)
  contours = glyph_contours(ch)
  return ''.b if contours.empty?

  pts = contours.flatten(1)
  xs = pts.map(&:first)
  ys = pts.map(&:last)
  out = [contours.size, xs.min, ys.min, xs.max, ys.max].pack('s>5')
  last = -1
  out << contours.map { |c| last += c.size }.pack('n*')
  out << [0].pack('n') # no instructions
  # All points on-curve (straight edges only), flags un-repeated for simplicity.
  out << ("\x01".b * pts.size)
  [0, 1].each do |axis|
    prev = 0
    out << pts.map { |p| (p[axis] - prev).tap { prev = p[axis] } }.pack('s>*')
  end
  out
end

def table_checksum(data)
  pad4(data).unpack('N*').sum & 0xFFFFFFFF
end

def cmap_table
  # cmap format 4: one segment for ASCII 32..126, one for the multiplication sign, and the 0xFFFF terminator.
  # stb_truetype's binary search is driven by searchRange/entrySelector/rangeShift rather than segCount, so they must
  # be right or a codepoint above 126 asserts in stbtt_FindGlyphIndex:
  #   searchRange = 2 * 2^floor(log2(segCount)), entrySelector = floor(log2(segCount)),
  #   rangeShift = 2*segCount - searchRange
  first = 32
  last = 126
  times = 0x00D7
  times_glyph = CHARS.size # glyph ids follow CHARS order after .notdef
  seg_count = 3
  entry_selector = seg_count.bit_length - 1
  search_range = 2 * (1 << entry_selector)
  sub = [4, 16 + 8 * seg_count, 0, seg_count * 2, search_range, entry_selector,
         seg_count * 2 - search_range].pack('n7')
  sub << [last, times, 0xFFFF].pack('n3')                          # endCode[]
  sub << [0].pack('n')                                             # reservedPad
  sub << [first, times, 0xFFFF].pack('n3')                         # startCode[]
  sub << [1 - first, times_glyph - times, 1].pack('s>3')           # idDelta[]
  sub << [0, 0, 0].pack('n3')                                      # idRangeOffset[]
  [0, 1, 3, 1, 12].pack('n4N') + sub
end

def name_table
  names = [[1, 'RPG Maker Clone Sample'], [2, 'Regular'], [4, 'RPG Maker Clone Sample Regular'],
           [6, 'RPGMakerCloneSample']]
  storage = ''.b
  records = ''.b
  names.each do |nid, text|
    utf16 = text.encode('UTF-16BE').b
    records << [3, 1, 0x0409, nid, utf16.bytesize, storage.bytesize].pack('n6')
    storage << utf16
  end
  [0, names.size, 6 + 12 * names.size].pack('n3') + records + storage
end

def build_tables
  n_glyphs = CHARS.size + 1 # glyph 0 is .notdef

  glyf = ''.b
  loca = [0]
  ([nil] + CHARS).each do |ch|
    glyf << pad4(ch.nil? ? ''.b : glyf_entry(ch))
    loca << glyf.bytesize
  end

  head = [0x00010000, 0x00010000, 0, 0x5F0F3CF5, 0x000B, UNITS_PER_EM,
          0, 0, # created / modified: fixed, for determinism
          0, DESCENT, (COLS + 1) * CELL, ASCENT, 0, 8, 2, 1, 0].pack('N4n2q>2s>4n2s>3')
  hhea = [0x00010000, ASCENT, DESCENT, 0, ADVANCE, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, n_glyphs].pack('Ns>3ns>11n')
  # maxp v1.0: version + 14 uint16 fields.
  maxp = [0x00010000, n_glyphs, COLS * ROWS * 4, COLS * ROWS, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0].pack('Nn14')
  {
    'cmap' => cmap_table, 'glyf' => glyf, 'head' => head, 'hhea' => hhea,
    'hmtx' => ([ADVANCE, 0] * n_glyphs).pack('n*'),
    'loca' => loca.pack('N*'), # long format (indexToLocFormat = 1)
    'maxp' => maxp, 'name' => name_table,
    'post' => [0x00030000, 0, 0, 0, 0, 0, 0, 0, 0].pack('N2s>2N5')
  }
end

def build_sfnt(tables, tags)
  n = tags.size
  entry_selector = 0
  entry_selector += 1 while (1 << (entry_selector + 1)) <= n
  search_range = (1 << entry_selector) * 16
  header = [0x00010000, n, search_range, entry_selector, n * 16 - search_range].pack('Nn4')

  offset = 12 + 16 * n
  directory = ''.b
  body = ''.b
  tags.each do |tag|
    data = tables[tag]
    directory << tag.b << [table_checksum(data), offset, data.bytesize].pack('N3')
    body << pad4(data)
    offset += pad4(data).bytesize
  end
  header + directory + body
end

# The same tables in a WOFF 1.0 container (what MZ projects ship).
def build_woff(sfnt, tables, tags)
  dir_size = 44 + 20 * tags.size
  directory = ''.b
  body = ''.b
  offset = dir_size
  tags.each do |tag|
    data = tables[tag]
    comp = Zlib::Deflate.deflate(data, 9)
    stored = comp.bytesize < data.bytesize ? comp : data
    directory << tag.b << [offset, stored.bytesize, data.bytesize, table_checksum(data)].pack('N4')
    body << pad4(stored)
    offset += pad4(stored).bytesize
  end
  header = 'wOFF'.b + [0x00010000, dir_size + body.bytesize].pack('N2') +
           [tags.size, 0].pack('n2') + [sfnt.bytesize].pack('N') + [1, 0].pack('n2') + [0, 0, 0, 0, 0].pack('N5')
  header + directory + body
end

tables = build_tables
tags = tables.keys.sort
sfnt = build_sfnt(tables, tags)
woff = build_woff(sfnt, tables, tags)
[['mz-sample', woff, 'Sample.woff'], ['mv-sample', sfnt, 'Sample.ttf']].each do |bed, blob, name|
  path = File.join(ROOT, bed, 'fonts', name)
  FileUtils.mkdir_p(File.dirname(path))
  File.binwrite(path, blob)
  puts format('wrote %<path>s (%<size>d bytes)', path: path, size: blob.bytesize)
end
