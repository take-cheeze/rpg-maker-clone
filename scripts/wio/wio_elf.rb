# frozen_string_literal: true

# The little of a 32-bit little-endian ELF the Wio link hooks read (scripts/wio/qspi_xip.rb, exidx_merge.rb,
# veneer_place.rb): section headers and FUNC symbols.
class WioElf
  Section = Struct.new(:name, :type, :flags, :addr, :offset, :size)

  attr_reader :bytes, :sections

  def initialize(path)
    @bytes = File.binread(path)
    shoff = @bytes.unpack1('V', offset: 0x20)
    shentsize, shnum, shstrndx = @bytes.unpack('vvv', offset: 0x2e)
    raw = Array.new(shnum) { |i| @bytes.unpack('V10', offset: shoff + (i * shentsize)) }
    names = raw[shstrndx][4]
    @sections = {}
    raw.each do |r|
      @sections[cstr(names + r[0])] = Section.new(cstr(names + r[0]), r[1], r[2], r[3], r[4], r[5])
    end
  end

  def [](name) = @sections[name]

  def body(section) = @bytes.byteslice(section.offset, section.size)

  # [name, value, size, shndx] of each FUNC symbol.
  def functions
    symtab = @sections.fetch('.symtab')
    strtab = @sections.fetch('.strtab').offset
    (symtab.size / 16).times.filter_map do |i|
      name_off, value, size, info, _, shndx = @bytes.unpack('VVVCCv', offset: symtab.offset + (i * 16))
      [cstr(strtab + name_off), value, size, shndx] if info & 0xf == 2
    end
  end

  # [:func or :object, name, value, size] of each FUNC and OBJECT symbol of a section.
  def objects
    symtab = @sections.fetch('.symtab')
    strtab = @sections.fetch('.strtab').offset
    (symtab.size / 16).times.filter_map do |i|
      name_off, value, size, info, _, shndx = @bytes.unpack('VVVCCv', offset: symtab.offset + (i * 16))
      type = { 1 => :object, 2 => :func }[info & 0xf]
      [type, cstr(strtab + name_off), value, size] if type && shndx != 0
    end
  end

  private

  def cstr(off) = @bytes.byteslice(off, @bytes.index("\0", off) - off)
end
