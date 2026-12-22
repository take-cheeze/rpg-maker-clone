#!/usr/bin/env ruby
# frozen_string_literal: true

# Translates plugin DLLs' x86 code into C for dynrpg-emu. Only what is common is
# translated; a block stops before anything else and the interpreter goes on, so
# missing an instruction or a piece of code costs speed, not correctness.
#
# Usage: translate.rb <out-dir> <plugin.dll>... (writes aot*.c into out-dir)

require 'open3'
require 'set'

# A DLL's layout, as far as finding its code needs.
class PE
  attr_reader :base, :entry, :hash_value, :relocations, :code_range

  def initialize(path)
    @data = File.binread(path)
    @hash_value = @data.each_byte.reduce(0xcbf29ce484222325) { |h, b| ((h ^ b) * 0x100000001b3) & 0xffffffffffffffff }
    pe = u32(0x3c)
    optional = pe + 24
    raise "#{path}: not a 32-bit x86 DLL" unless @data[pe, 4] == "PE\0\0" && u16(pe + 4) == 0x14c

    @base = u32(optional + 28)
    @entry = u32(optional + 16)
    table = optional + u16(pe + 20)
    @sections = Array.new(u16(pe + 6)) do |i|
      h = table + 40 * i
      { rva: u32(h + 12), size: u32(h + 16), offset: u32(h + 20), code: u32(h + 36).anybits?(0x20000000) }
    end
    code = @sections.select { |s| s[:code] }
    @code_range = code.map { |s| s[:rva] }.min...code.map { |s| s[:rva] + s[:size] }.max
    @relocations = read_relocations(u32(optional + 136), u32(optional + 140))
    @exports = read_exports(u32(optional + 96))
  end

  # Where code is likely to be entered from outside: exports, the entry point
  # and every pointer into the code.
  def entry_points
    pointers = @relocations.map { |rva| (word(rva) - @base) & 0xffffffff }
    ([@entry] + @exports + pointers).select { |rva| @code_range.cover?(rva) }
  end

  private

  def u16(at) = @data[at, 2].unpack1('v')
  def u32(at) = @data[at, 4].unpack1('V')

  def offset(rva)
    s = @sections.find { |x| rva >= x[:rva] && rva < x[:rva] + x[:size] }
    s && (s[:offset] + rva - s[:rva])
  end

  def word(rva) = (at = offset(rva)) ? u32(at) : 0

  def read_relocations(rva, size)
    found = Set.new
    done = 0
    while done + 8 <= size
      page = word(rva + done)
      length = word(rva + done + 4)
      break if length < 8

      (length - 8).fdiv(2).to_i.times do |i|
        entry = u16(offset(rva + done + 8 + 2 * i))
        found << (page + (entry & 0xfff)) if entry >> 12 == 3
      end
      done += length
    end
    found
  end

  def read_exports(rva)
    return [] if rva.zero?

    functions = word(rva + 28)
    Array.new(word(rva + 20)) { |i| word(functions + 4 * i) }
  end
end

Instruction = Struct.new(:address, :length, :mnemonic, :operands)

def disassemble(path)
  objdump = ENV['OBJDUMP'] || 'objdump'
  text, status = Open3.capture2(objdump, '-d', '-M', 'intel', '--insn-width=16', path)
  raise "#{objdump} failed on #{path}" unless status.success?

  text.each_line.filter_map do |line|
    m = line.match(/\A\s*(\h+):\t((?:\h\h )+)\s*\t(.*)\n/) or next
    body = m[3].sub(/\s*[<#].*/, '').strip
    mnemonic, operands = body.split(' ', 2)
    Instruction.new(m[1].to_i(16), m[2].split.size, mnemonic, operands.to_s.split(',').map(&:strip))
  end
end

REG32 = %w[eax ecx edx ebx esp ebp esi edi].freeze
REG16 = %w[ax cx dx bx sp bp si di].freeze
REG8 = %w[al cl dl bl ah ch dh bh].freeze
SIZES = { 'BYTE' => 8, 'WORD' => 16, 'DWORD' => 32 }.freeze
CONDITIONS = {
  'o' => 'f.of', 'no' => '!f.of', 'b' => 'f.cf', 'ae' => '!f.cf', 'e' => 'f.zf', 'ne' => '!f.zf',
  'be' => '(f.cf | f.zf)', 'a' => '!(f.cf | f.zf)', 's' => 'f.sf', 'ns' => '!f.sf', 'p' => 'f.pf', 'np' => '!f.pf',
  'l' => '(f.sf != f.of)', 'ge' => '(f.sf == f.of)', 'le' => '(f.zf | (f.sf != f.of))',
  'g' => '(!f.zf & (f.sf == f.of))'
}.freeze
CF = 0x1
AF = 0x10
OF = 0x800

# Raised for what stays with the interpreter.
Unsupported = Class.new(StandardError)

Operand = Struct.new(:kind, :bits, :value) # kind: :reg, :high, :mem, :imm

# One basic block's C. Every memory access is checked before anything it
# belongs to is changed, so a block can stop at any instruction.
class Block
  def initialize(pe)
    @pe = pe
    @lines = []
    @undefined = 0
    @done = 0
    @temporaries = 0
  end

  attr_reader :done

  # Adds the instruction; true if it ends the block.
  def add(insn)
    @insn = insn
    mark = @lines.size
    undefined = @undefined
    ended = translate(insn)
    @done += 1
    ended
  rescue Unsupported
    @lines.slice!(mark..)
    @undefined = undefined
    raise
  end

  def stop_before(address)
    emit leave(@done, at(address))
  end

  # Every way out goes through one label, which keeps the code small.
  def source(name)
    "uint32_t #{name}(Aot* a) {\n  uint32_t* const r = a->r;\n  AotF f = aot_unpack(a->eflags);\n" \
      "  uint32_t ip, n, u;\n" \
      "#{@lines.map { |l| "  #{l}\n" }.join}" \
      "out:\n  a->count = n;\n  a->eflags = aot_pack(a->eflags, f);\n  a->undefined = u;\n  return ip;\n}\n"
  end

  private

  def emit(line) = @lines << line

  def at(address) = format('(0x%xu + a->delta)', address)

  def leave(count, target)
    "{ n = #{count}; u = #{@undefined}; ip = #{target}; goto out; }"
  end

  def temporary(value)
    name = "t#{@temporaries += 1}"
    emit "const uint32_t #{name} = #{value};"
    name
  end

  # Whether the 4 bytes at `offset` into the instruction hold an address.
  def relocated?(offset) = @pe.relocations.include?(@insn.address - @pe.base + offset)

  def relocation_offsets = (0..@insn.length - 4).select { |o| relocated?(o) }

  def immediate_relocated?
    relocated?(@insn.length - 4) && @insn.operands.any? { |o| o.match?(/\A0x\h+\z/) }
  end

  def displacement_relocated?
    offsets = relocation_offsets
    offsets.delete(@insn.length - 4) if immediate_relocated?
    !offsets.empty?
  end

  def operand(text, bits = nil)
    if (i = REG32.index(text)) then Operand.new(:reg, 32, i)
    elsif (i = REG16.index(text)) then Operand.new(:reg, 16, i)
    elsif (i = REG8.index(text)) then Operand.new(i < 4 ? :reg : :high, 8, i % 4)
    elsif text.match?(/\A0x\h+\z/)
      value = format('0x%xu', text.to_i(16) & 0xffffffff)
      value = "(#{value} + a->delta)" if immediate_relocated?
      Operand.new(:imm, bits, value)
    elsif (m = text.match(/\A(?:(BYTE|WORD|DWORD) PTR )?(?:(ds|ss):)?(\[.*\]|0x\h+)\z/))
      Operand.new(:mem, m[1] ? SIZES[m[1]] : bits, address_of(m[3].delete('[]')))
    else
      raise Unsupported, text
    end
  end

  def address_of(expression)
    terms = expression.scan(/[+-]?[^+-]+/).map do |term|
      sign = term.start_with?('-') ? '-' : '+'
      body = term.delete_prefix('+').delete_prefix('-')
      name, scale = body.split('*')
      if (i = REG32.index(name)) then "#{sign} r[#{i}]#{" * #{scale}u" if scale}"
      elsif name == 'eiz' then nil
      elsif body.match?(/\A0x\h+\z/) then "#{sign} #{body}u#{' + a->delta' if displacement_relocated?}"
      else raise Unsupported, expression
      end
    end
    "0u #{terms.compact.join(' ')}"
  end

  # The pointer for a memory operand, leaving the block if it has none.
  def pointer(address, bits)
    name = "p#{@temporaries += 1}"
    emit "uint8_t* const #{name} = aot_at(a, #{address}, #{bits / 8});"
    emit "if (!#{name}) #{leave(@done, at(@insn.address))}"
    name
  end

  # A readable and writable view of the operand: [C to read it, ->(v) writing].
  def access(o)
    case o.kind
    when :imm then [o.value, nil]
    when :mem
      raise Unsupported, 'size' unless o.bits

      p = pointer(o.value, o.bits)
      ["aot_load(#{p}, #{o.bits / 8})", ->(v) { emit "aot_store(a, #{p}, #{v}, #{o.bits / 8});" }]
    when :high
      ["(r[#{o.value}] >> 8 & 0xffu)",
       ->(v) { emit "r[#{o.value}] = (r[#{o.value}] & ~0xff00u) | ((#{v}) & 0xffu) << 8;" }]
    else
      return ["r[#{o.value}]", ->(v) { emit "r[#{o.value}] = #{v};" }] if o.bits == 32

      mask = format('0x%xu', (1 << o.bits) - 1)
      ["(r[#{o.value}] & #{mask})",
       ->(v) { emit "r[#{o.value}] = (r[#{o.value}] & ~#{mask}) | ((#{v}) & #{mask});" }]
    end
  end

  # The destination and source of a two-operand instruction.
  def pair(operands)
    first = operand(operands[0])
    second = operand(operands[1], first.bits)
    first.bits ||= second.bits
    [first, second]
  end

  def push(value)
    p = pointer('r[4] - 4u', 32)
    emit "aot_store(a, #{p}, #{value}, 4);"
    emit 'r[4] -= 4u;'
  end

  def pop
    p = pointer('r[4]', 32)
    value = temporary("aot_load(#{p}, 4)")
    emit 'r[4] += 4u;'
    value
  end

  def branch_target(text)
    return at(text.to_i(16)) if text.match?(/\A0x\h+\z/)

    read, = access(operand(text, 32))
    temporary(read)
  end

  def arithmetic(mnemonic, operands)
    d, s = pair(operands)
    read, write = access(d)
    source, = access(s)
    bits = d.bits
    result = case mnemonic
             when 'add' then "aot_add(&f, #{read}, #{source}, 0, #{bits})"
             when 'adc' then "aot_add(&f, #{read}, #{source}, f.cf, #{bits})"
             when 'sub', 'cmp' then "aot_sub(&f, #{read}, #{source}, 0, #{bits})"
             when 'sbb' then "aot_sub(&f, #{read}, #{source}, f.cf, #{bits})"
             when 'and', 'test' then "aot_logic(&f, (#{read}) & (#{source}), #{bits})"
             when 'or' then "aot_logic(&f, (#{read}) | (#{source}), #{bits})"
             when 'xor' then "aot_logic(&f, (#{read}) ^ (#{source}), #{bits})"
             end
    @undefined = %w[and test or xor].include?(mnemonic) ? AF : 0
    value = temporary(result)
    write.call(value) unless %w[cmp test].include?(mnemonic)
  end

  def shift(mnemonic, operands)
    d = operand(operands[0])
    read, write = access(d)
    count = operands[1]
    n = case count
        when nil then '1u'
        when 'cl' then 'r[1]'
        else format('%du', Integer(count))
        end
    function = { 'shl' => 'aot_shl', 'sal' => 'aot_shl', 'shr' => 'aot_shr', 'sar' => 'aot_sar' }[mnemonic]
    @undefined = [nil, '1', '0x1'].include?(count) ? AF : AF | OF
    write.call(temporary("#{function}(&f, #{read}, #{n}, #{d.bits})"))
  end

  def translate(insn)
    m = insn.mnemonic
    o = insn.operands
    following = insn.address + insn.length
    case m
    when 'nop', 'endbr32' then nil
    when 'mov'
      d, s = pair(o)
      source, = access(s)
      value = temporary(source)
      _, write = access(d)
      write.call(value)
    when 'movzx', 'movsx'
      d = operand(o[0])
      s = operand(o[1])
      source, = access(s)
      source = "(uint32_t)((int32_t)((#{source}) << #{32 - s.bits}) >> #{32 - s.bits})" if m == 'movsx'
      value = temporary(source)
      access(d)[1].call(value)
    when 'lea'
      d = operand(o[0])
      s = operand(o[1], 32)
      raise Unsupported, m unless s.kind == :mem

      access(d)[1].call(temporary(s.value))
    when 'push'
      source, = access(operand(o[0], 32))
      push(temporary(source))
    when 'pop'
      d = operand(o[0])
      raise Unsupported, m unless d.kind == :reg && d.bits == 32

      access(d)[1].call(pop)
    when 'leave'
      p = pointer('r[5]', 32)
      emit "r[4] = r[5] + 4u; r[5] = aot_load(#{p}, 4);"
    when 'add', 'adc', 'sub', 'sbb', 'cmp', 'and', 'or', 'xor', 'test' then arithmetic(m, o)
    when 'inc', 'dec'
      d = operand(o[0])
      read, write = access(d)
      emit "const uint32_t carry#{@done} = f.cf;"
      value = temporary("aot_#{m == 'inc' ? 'add' : 'sub'}(&f, #{read}, 1u, 0, #{d.bits})")
      emit "f.cf = carry#{@done};"
      @undefined &= CF
      write.call(value)
    when 'neg'
      d = operand(o[0])
      read, write = access(d)
      @undefined = 0
      write.call(temporary("aot_sub(&f, 0u, #{read}, 0, #{d.bits})"))
    when 'not'
      read, write = access(operand(o[0]))
      write.call(temporary("~(#{read})"))
    when 'shl', 'sal', 'shr', 'sar' then shift(m, o)
    when 'imul'
      raise Unsupported, m if o.size < 2

      d = operand(o[0])
      x, = access(operand(o.size == 2 ? o[0] : o[1], d.bits))
      y, = access(operand(o.last, d.bits))
      @undefined = 0xd4 # sf, zf, af, pf
      access(d)[1].call(temporary("aot_imul(&f, #{x}, #{y}, #{d.bits})"))
    when 'xchg'
      d, s = pair(o)
      raise Unsupported, m unless d.kind == :reg && s.kind == :reg

      x = temporary(access(d)[0])
      y = temporary(access(s)[0])
      access(d)[1].call(y)
      access(s)[1].call(x)
    when 'cdq' then emit 'r[2] = (uint32_t)((int32_t)r[0] >> 31);'
    when 'cwde' then emit 'r[0] = (uint32_t)(int32_t)(int16_t)r[0];'
    when 'call'
      target = branch_target(o[0])
      push(at(following))
      emit leave(@done + 1, target)
      return true
    when 'ret'
      target = pop
      emit "r[4] += #{Integer(o[0])}u;" if o[0]
      emit leave(@done + 1, target)
      return true
    when 'jmp'
      emit leave(@done + 1, branch_target(o[0]))
      return true
    else
      return conditional(m, o, following)
    end
    false
  end

  def conditional(m, o, following)
    if m.start_with?('j') && (condition = CONDITIONS[m.delete_prefix('j')]) && o[0].match?(/\A0x\h+\z/)
      emit leave(@done + 1, "#{condition} ? #{at(o[0].to_i(16))} : #{at(following)}")
      return true
    elsif m.start_with?('set') && (condition = CONDITIONS[m.delete_prefix('set')])
      access(operand(o[0], 8))[1].call(temporary(condition))
    elsif m.start_with?('cmov') && (condition = CONDITIONS[m.delete_prefix('cmov')])
      d, s = pair(o)
      source, = access(s)
      read, write = access(d)
      write.call(temporary("#{condition} ? (#{source}) : (#{read})"))
    else
      raise Unsupported, m
    end
    false
  end
end

MAX_BLOCK = 64

# The blocks reachable from where code is entered: name => C source, by rva.
def translate_module(path, index)
  pe = PE.new(path)
  code = disassemble(path).to_h { |i| [i.address, i] }
  queue = pe.entry_points.map { |rva| rva + pe.base }
  # Branch targets and whatever follows a transfer, wherever it was found.
  code.each_value do |i|
    next unless i.mnemonic.start_with?('j', 'call', 'ret')

    queue << (i.address + i.length)
    queue << i.operands[0].to_i(16) if i.operands[0]&.match?(/\A0x\h+\z/)
  end
  leaders = queue.to_set
  blocks = {}
  until queue.empty?
    start = queue.pop
    next if blocks.key?(start) || !code[start]

    block = Block.new(pe)
    address = start
    loop do
      insn = code[address]
      if !insn || block.done >= MAX_BLOCK || (address != start && leaders.include?(address))
        block.stop_before(address)
        queue << address
        break
      end
      begin
        break if block.add(insn)
      rescue Unsupported
        block.stop_before(address) if block.done.positive?
        # The interpreter runs this one; go on translating after it.
        queue << (address + insn.length)
        leaders << (address + insn.length)
        break
      end
      address += insn.length
    end
    blocks[start] = block.done.positive? ? block.source(format('b%d_%x', index, start - pe.base)) : nil
  end
  [pe, blocks.compact.sort]
end

# Compilers slow down badly on one huge file.
BLOCKS_PER_FILE = 1500

def write_module(directory, path, index)
  pe, blocks = translate_module(path, index)
  names = blocks.map { |start, _| format('b%d_%x', index, start - pe.base) }
  blocks.map { |_, source| source }.each_slice(BLOCKS_PER_FILE).with_index do |sources, part|
    File.write(File.join(directory, "aot#{index}_#{part}.c"), "#include \"aot.h\"\n#{sources.join}")
  end
  table = names.map { |n| "uint32_t #{n}(Aot*);\n" }.join
  table << "static const AotBlock blocks#{index}[] = {\n"
  blocks.zip(names).each { |(start, _), n| table << format("  {0x%x, %s},\n", start - pe.base, n) }
  table << "};\n"
  warn "translate.rb: #{File.basename(path)}: #{blocks.size} blocks"
  [table, format('  {0x%xull, blocks%d, %du},', pe.hash_value, index, blocks.size)]
end

if $PROGRAM_NAME == __FILE__
  abort 'usage: translate.rb <out-dir> <plugin.dll>...' if ARGV.size < 2

  directory, *paths = ARGV
  parts = paths.each_with_index.map { |path, index| write_module(directory, path, index) }
  File.write(File.join(directory, 'aot_table.c'), <<~C)
    /* Generated by translate.rb. */
    #include "aot.h"
    #{parts.map(&:first).join}
    const AotModule aot_modules[] = {
    #{parts.map(&:last).join("\n")}
    };
    const uint32_t aot_module_count = #{parts.size};
  C
end
