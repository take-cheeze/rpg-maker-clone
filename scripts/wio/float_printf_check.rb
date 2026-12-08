#!/usr/bin/env ruby
# frozen_string_literal: true

# NO_PRINTF_FLOAT check of a linked Wio firmware (app/wio/src/wio_dtostrf.c): without newlib's _printf_float, nano
# printf skips a float conversion and prints nothing in its place. So an image that does not link _printf_float may
# hold no format string with one: every NUL-terminated string in the image's data (allocated sections, outside any
# function's code) is scanned for a %e/%f/%g/%a conversion. An image that links _printf_float passes as it is.
#
# usage: float_printf_check.rb FIRMWARE.elf

FLOAT_CONVERSION = /%[-+ #0]*(?:\d+|\*)?(?:\.(?:\d+|\*)?)?(?:hh|h|ll|l|L|j|z|t)?[eEfFgGaA]/

elf = ARGV[0]
abort "usage: #{$PROGRAM_NAME} FIRMWARE.elf" unless elf && File.file?(elf)
bytes = File.binread(elf)
abort "#{elf}: not an ELF32 little-endian file" unless bytes[0, 6] == "\x7fELF\x01\x01".b

shoff = bytes.unpack1('V', offset: 0x20)
shentsize, shnum = bytes.unpack('vv', offset: 0x2e)
sections = Array.new(shnum) { |i| bytes.unpack('V10', offset: shoff + (i * shentsize)) }
# name type flags addr offset size link info align entsize
symtab = sections.find { |s| s[1] == 2 }
abort "#{elf}: no symbol table" unless symtab
strtab = sections[symtab[6]]
printf_float = false
code = []
funcs = Set.new
(symtab[5] / 16).times do |i|
  name_off, value, size, info = bytes.unpack('VVVC', offset: symtab[4] + (i * 16))
  printf_float ||= bytes[strtab[4] + name_off, 14] == "_printf_float\0".b
  next unless (info & 0xf) == 2

  funcs << value
  code << ((value & ~1)...((value & ~1) + size)) if size.positive?
end
if printf_float
  puts 'float_printf_check: _printf_float is linked; PASS'
  exit
end
code.sort_by!(&:begin)
in_code = lambda do |addr|
  i = code.bsearch_index { |r| r.end > addr }
  i && code[i].cover?(addr)
end

found = []
sections.each do |_, type, flags, addr, offset, size|
  next unless type == 1 && flags.anybits?(2) # allocated PROGBITS

  data = bytes.byteslice(offset, size)
  data.scan(/(?<=\0)[\x20-\x7e\t\n]{2,}(?=\0)|\A[\x20-\x7e\t\n]{2,}(?=\0)/n) do
    m = Regexp.last_match
    at = addr + m.begin(0)
    # A word that is a function's address (a vtable or callback table entry) can read as "%E" (0x00004525).
    next if (at % 4).zero? && m[0].bytesize < 4 && funcs.include?(data.unpack1('V', offset: m.begin(0)))

    found << format('0x%08x %p', at, m[0]) if m[0].match?(FLOAT_CONVERSION) && !in_code.call(at)
  end
end
if found.empty?
  puts 'float_printf_check: no _printf_float and no float conversion in the image; PASS'
else
  puts found.first(40)
  puts "float_printf_check: FAIL (#{found.size} format strings with a float conversion, but no _printf_float: " \
       'nano printf would print nothing for them)'
  exit 1
end
