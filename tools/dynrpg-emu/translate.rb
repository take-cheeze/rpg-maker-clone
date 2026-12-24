#!/usr/bin/env ruby
# frozen_string_literal: true

# Translates plugin DLLs' x86 code into C for dynrpg-emu. Only what is common is
# translated; a block stops before anything else and the interpreter goes on, so
# missing an instruction or a piece of code costs speed, not correctness.
#
# Usage: translate.rb <out-dir> <plugin.dll>... (writes aot*.c into out-dir)

require 'etc'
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

Instruction = Struct.new(:address, :bytes, :mnemonic, :operands) do
  def length = bytes.size
end

def disassemble(path)
  objdump = ENV['OBJDUMP'] || 'objdump'
  text, status = Open3.capture2(objdump, '-d', '-M', 'intel', '--insn-width=16', path)
  raise "#{objdump} failed on #{path}" unless status.success?

  text.each_line.filter_map do |line|
    m = line.match(/\A\s*(\h+):\t((?:\h\h )+)\s*\t(.*)\n/) or next
    body = m[3].sub(/\s*[<#].*/, '').strip
    mnemonic, operands = body.split(' ', 2)
    # Where the DLL has symbols, a target comes without its 0x.
    operands = "0x#{operands}" if mnemonic&.match?(/\A(?:j|call)/) && operands&.match?(/\A\h+\z/)
    Instruction.new(m[1].to_i(16), m[2].split.map(&:hex), mnemonic, operands.to_s.split(',').map(&:strip))
  end
end

REG32 = %w[eax ecx edx ebx esp ebp esi edi].freeze
REG16 = %w[ax cx dx bx sp bp si di].freeze
REG8 = %w[al cl dl bl ah ch dh bh].freeze
SIZES = { 'BYTE' => 8, 'WORD' => 16, 'DWORD' => 32 }.freeze
CONDITIONS = {
  'o' => 'AOT_OF', 'no' => '!AOT_OF', 'b' => 'f.cf', 'ae' => '!f.cf', 'e' => 'AOT_ZF', 'ne' => '!AOT_ZF',
  'be' => '(f.cf | AOT_ZF)', 'a' => '!(f.cf | AOT_ZF)', 's' => 'AOT_SF', 'ns' => '!AOT_SF', 'p' => 'AOT_PF', 'np' => '!AOT_PF',
  'l' => '(AOT_SF != AOT_OF)', 'ge' => '(AOT_SF == AOT_OF)', 'le' => '(AOT_ZF | (AOT_SF != AOT_OF))', 'g' => '(!AOT_ZF & (AOT_SF == AOT_OF))'
}.freeze
# The same right after a comparison, which compilers turn into one instruction.
COMPARISONS = {
  'b' => '%<x>s < %<y>s', 'ae' => '%<x>s >= %<y>s', 'be' => '%<x>s <= %<y>s', 'a' => '%<x>s > %<y>s',
  'e' => '%<x>s == %<y>s', 'ne' => '%<x>s != %<y>s',
  'l' => '%<sx>s < %<sy>s', 'ge' => '%<sx>s >= %<sy>s', 'le' => '%<sx>s <= %<sy>s', 'g' => '%<sx>s > %<sy>s'
}.freeze
# What leaves the flags as they are.
KEEPS_FLAGS = %w[cld nop endbr32 mov movzx movsx lea push pop leave not xchg cdq cwde fwait].freeze
# The flags each condition reads.
CONDITION_FLAGS = { 'o' => 0x800, 'b' => 1, 'ae' => 1, 'e' => 0x40, 'be' => 0x41, 'a' => 0x41, 's' => 0x80, 'p' => 4,
                    'l' => 0x880, 'ge' => 0x880, 'le' => 0x8c0, 'g' => 0x8c0 }.freeze
ALL_FLAGS = 0x8d5
CF = 0x1
AF = 0x10
OF = 0x800

# String instructions by their opcode, and how each treats the flags: a compare
# of nothing leaves them.
STRING_OPCODES = { 0xa4 => 'movs', 0xa6 => 'cmps', 0xaa => 'stos', 0xac => 'lods', 0xae => 'scas' }.freeze
STRING_EFFECTS = { 'movs' => [0, 0], 'stos' => [0, 0], 'lods' => [0, 0], 'cmps' => [0, 0], 'scas' => [0, 0] }.freeze

# The name of a string instruction whose only prefixes are rep, repne and the
# operand size, or nil.
def string_name(insn)
  opcode = insn.bytes.last
  STRING_OPCODES[opcode & ~1] if (insn.bytes[0..-2] - [0xf2, 0xf3, 0x66]).empty?
end

# Which flags may still be read from an address on, whoever goes on there: the
# interpreter takes over anywhere, but never misses what is written before it is
# read. Wherever this cannot tell, all are.
class Liveness
  def initialize(code)
    @code = code
    @known = {}
  end

  def at(address, depth = 0)
    return @known[address] if @known.key?(address)

    # Not remembered: another way here may look further.
    return ALL_FLAGS if depth > MAX_DEPTH

    flags = after(address, depth)
    @known[address] = flags if depth.zero?
    flags
  end

  private

  MAX_DEPTH = 24

  # [read, overwritten], or nil for what it does not know.
  def effect(insn)
    m = insn.mnemonic
    return STRING_EFFECTS[string_name(insn)] if string_name(insn)
    return x87_effect(insn) if (0xd8..0xdf).cover?(insn.bytes[0])

    case m
    when *KEEPS_FLAGS then [0, 0]
    when 'add', 'sub', 'cmp', 'and', 'or', 'xor', 'test', 'neg', 'mul', 'imul' then [0, ALL_FLAGS]
    when 'adc', 'sbb' then [CF, ALL_FLAGS]
    when 'inc', 'dec' then [0, ALL_FLAGS & ~CF]
    when 'div', 'idiv' then [0, 0]
    when 'sahf' then [0, 0xd5]
    when 'shl', 'sal', 'shr', 'sar'
      # A shift by nothing leaves them.
      count = insn.operands[1]
      [0, count != 'cl' && (count.nil? || Integer(count) & 31 != 0) ? ALL_FLAGS : 0]
    else
      name = m[/\A(?:set|cmov|j)(\w+)\z/, 1]
      flags = CONDITION_FLAGS[name] || CONDITION_FLAGS[name&.delete_prefix('n')]
      flags && [flags, 0]
    end
  end

  def x87_effect(insn)
    op = insn.bytes[0]
    modrm = insn.bytes[1] or return # cut off at the section's end
    return [0, 0] if modrm < 0xc0

    group = modrm >> 3 & 7
    return [0, 0x45] if [0xdb, 0xdf].include?(op) && [5, 6].include?(group)

    [[0xda, 0xdb].include?(op) && group < 4 ? 0x45 : 0, 0]
  end

  def after(address, depth)
    read = 0
    open = ALL_FLAGS # neither read nor overwritten yet
    until open.zero?
      insn = @code[address] or return read | open
      following = address + insn.length
      if insn.mnemonic == 'jmp' && insn.operands[0].match?(/\A0x\h+\z/)
        depth += 1
        return read | open if depth > MAX_DEPTH

        address = insn.operands[0].to_i(16)
        next
      end
      reads, writes = effect(insn)
      return read | open unless reads

      read |= reads & open
      open &= ~(reads | writes)
      if insn.mnemonic.start_with?('j')
        return read | open unless insn.operands[0].match?(/\A0x\h+\z/)

        # Costs more depth than a jump, as every branch doubles the ways.
        deeper = depth + 6
        return read | (open & (at(insn.operands[0].to_i(16), deeper) | at(following, deeper)))
      end
      address = following
    end
    read
  end
end

# Raised for what stays with the interpreter.
Unsupported = Class.new(StandardError)

Operand = Struct.new(:kind, :bits, :value) # kind: :reg, :high, :mem, :imm

# Where a block goes on: a jump within the function if the target is in it.
Edge = Struct.new(:condition, :count, :undefined, :target, :depth)

# One basic block's C. Every memory access is checked before anything it
# belongs to is changed, so a block can stop at any instruction.
#
# x87 registers are written @X<n>@, counted from the top at the block's start,
# until Region knows which variable that is.
class Block
  def initialize(pe, start, liveness)
    @pe = pe
    @liveness = liveness
    @start = start
    @depth = 0
    @compared = nil
    @x87 = false
    @lines = []
    @undefined = 0
    @done = 0
    @temporaries = 0
  end

  attr_reader :start, :done, :lines, :x87

  attr_accessor :size

  def edges = @lines.grep(Edge)

  # Adds the instruction; true if it ends the block. `following` is the one
  # after it if that will be in the block as well.
  def add(insn, following)
    @insn = insn
    @live = @liveness.at(insn.address + insn.length)
    # The branch compares by itself.
    if %w[cmp sub].include?(insn.mnemonic) && COMPARISONS[following&.mnemonic&.delete_prefix('j')] &&
       following.operands[0].match?(/\A0x\h+\z/)
      @live = @liveness.at(following.address + following.length) | @liveness.at(following.operands[0].to_i(16))
    end
    mark = @lines.size
    undefined = @undefined
    ended = (0xd8..0xdf).cover?(insn.bytes[0]) ? x87_instruction(insn) : translate(insn)
    @undefined |= ALL_FLAGS & ~@live
    @compared = nil unless KEEPS_FLAGS.include?(insn.mnemonic) || @compared_by.equal?(insn)
    @done += 1
    ended
  rescue Unsupported
    @lines.slice!(mark..)
    @undefined = undefined
    raise
  end

  def stop_before(address)
    go_on(@done, address)
  end

  private

  def emit(line) = @lines << line

  def live = format('0x%xu', @live)

  def at(address) = format('(0x%xu + delta)', address)

  def leave(count, target)
    "{ n += #{count}; u = #{@undefined}; ip = #{target}; @D#{@depth}@ goto out; }"
  end

  # The same for a fixed address, as an entry of the function's exits.
  def exit_to(count, address) = "@E#{count},#{@undefined},#{address},#{@depth}@"

  def go_on(count, target, condition = nil)
    @lines << Edge.new(condition, count, @undefined, target, @depth)
  end

  # Where the interpreter takes over for this instruction.
  def give_up = exit_to(@done, @insn.address)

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
      value = "(#{value} + delta)" if immediate_relocated?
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
      if (i = REG32.index(name)) then "#{sign} r#{i}#{" * #{scale}u" if scale}"
      elsif name == 'eiz' then nil
      elsif body.match?(/\A0x\h+\z/) then "#{sign} #{body}u#{' + delta' if displacement_relocated?}"
      else raise Unsupported, expression
      end
    end
    "0u #{terms.compact.join(' ')}"
  end

  # The pointer for a memory operand, leaving the block if it has none.
  def pointer(address, bits, store: false)
    name = "p#{@temporaries += 1}"
    emit "uint8_t* #{name};"
    emit "if (!#{store ? 'STORE' : 'LOAD'}_AT(#{name}, #{address}, #{bits / 8})) #{give_up}"
    name
  end

  # A readable view of the operand, writable too with `store`: [C to read it, ->(v) writing].
  def access(o, store: false)
    case o.kind
    when :imm then [o.value, nil]
    when :mem
      raise Unsupported, 'size' unless o.bits

      p = pointer(o.value, o.bits, store: store)
      write = ->(v) { emit "STORE(#{p}, #{v}, #{o.bits / 8});" }
      ["aot_load(#{p}, #{o.bits / 8})", store ? write : ->(_) { raise 'the operand was not opened for writing' }]
    when :high
      ["(r#{o.value} >> 8 & 0xffu)",
       ->(v) { emit "r#{o.value} = (r#{o.value} & ~0xff00u) | ((#{v}) & 0xffu) << 8;" }]
    else
      return ["r#{o.value}", ->(v) { emit "r#{o.value} = #{v};" }] if o.bits == 32

      mask = format('0x%xu', (1 << o.bits) - 1)
      ["(r#{o.value} & #{mask})",
       ->(v) { emit "r#{o.value} = (r#{o.value} & ~#{mask}) | ((#{v}) & #{mask});" }]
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
    p = pointer('r4 - 4u', 32, store: true)
    emit "STORE(#{p}, #{value}, 4);"
    emit 'r4 -= 4u;'
  end

  def pop
    p = pointer('r4', 32)
    value = temporary("aot_load(#{p}, 4)")
    emit 'r4 += 4u;'
    value
  end

  def branch_target(text)
    return at(text.to_i(16)) if text.match?(/\A0x\h+\z/)

    read, = access(operand(text, 32))
    temporary(read)
  end

  def arithmetic(mnemonic, operands)
    d, s = pair(operands)
    read, write = access(d, store: !%w[cmp test].include?(mnemonic))
    source, = access(s)
    bits = d.bits
    if %w[sub cmp].include?(mnemonic)
      mask = format('0x%xu', (1 << bits) - 1)
      read = temporary("(#{read}) & #{mask}")
      source = temporary("(#{source}) & #{mask}")
      @compared = [read, source, bits]
      @compared_by = @insn
    end
    result = case mnemonic
             when 'add' then "aot_add(&f, #{read}, #{source}, 0, #{bits}, #{live})"
             when 'adc' then "aot_add(&f, #{read}, #{source}, f.cf, #{bits}, #{live})"
             when 'sub', 'cmp' then "aot_sub(&f, #{read}, #{source}, 0, #{bits}, #{live})"
             when 'sbb' then "aot_sub(&f, #{read}, #{source}, f.cf, #{bits}, #{live})"
             when 'and', 'test' then "aot_logic(&f, (#{read}) & (#{source}), #{bits}, #{live})"
             when 'or' then "aot_logic(&f, (#{read}) | (#{source}), #{bits}, #{live})"
             when 'xor' then "aot_logic(&f, (#{read}) ^ (#{source}), #{bits}, #{live})"
             end
    @undefined = %w[and test or xor].include?(mnemonic) ? AF : 0
    value = temporary(result)
    write.call(value) unless %w[cmp test].include?(mnemonic)
  end

  def shift(mnemonic, operands)
    d = operand(operands[0])
    read, write = access(d, store: true)
    count = operands[1]
    n = case count
        when nil then '1u'
        when 'cl' then 'r1'
        else format('%du', Integer(count))
        end
    function = { 'shl' => 'aot_shl', 'sal' => 'aot_shl', 'shr' => 'aot_shr', 'sar' => 'aot_sar' }[mnemonic]
    before = count == 'cl' ? @undefined : 0 # it may shift by nothing
    @undefined = before | ([nil, '1', '0x1'].include?(count) ? AF : AF | OF)
    write.call(temporary("#{function}(&f, #{read}, #{n}, #{d.bits}, #{live})"))
  end

  # movs, stos, lods, scas and cmps, repeated or not.
  def string(name, bytes)
    size = bytes.last.even? ? 1 : bytes.include?(0x66) ? 2 : 4
    repeated = !(bytes & [0xf2, 0xf3]).empty?
    raise Unsupported, name if name == 'lods' && repeated

    count = repeated ? 'r1' : '1u'
    case name
    when 'movs', 'stos'
      source = name == 'movs' ? 'r6' : 'r0'
      emit "if (!aot_#{name}(a, r7, #{source}, #{count}, #{size})) #{give_up}"
    when 'lods'
      emit "if (!aot_stringable(a, r6, #{size})) #{give_up}"
      access(Operand.new(:reg, size * 8, 0))[1].call(temporary("aot_load(#{pointer('r6', size * 8)}, #{size})"))
    else
      return scan(name, size, count, repeated && bytes.include?(0xf3) ? 1 : 0, repeated)
    end
    emit "r7 += #{count} * #{size}u;" unless name == 'lods'
    emit "r6 += #{count} * #{size}u;" unless name == 'stos'
    emit 'r1 = 0;' if repeated
  end

  def scan(name, size, count, equal, repeated)
    left, x, y = %w[l x y].map { |v| "#{v}#{@temporaries}" }
    @temporaries += 1
    compare = name == 'cmps' ? 1 : 0
    first, = access(Operand.new(:reg, size * 8, 0))
    emit "uint32_t #{left} = #{count}, #{x} = #{compare == 1 ? '0' : first}, #{y} = 0;"
    emit "if (!aot_scan(a, #{compare}, r6, r7, &#{left}, #{size}, #{equal}, &#{x}, &#{y})) #{give_up}"
    subtract = "aot_sub(&f, #{x}, #{y}, 0, #{size * 8}, #{live});"
    emit repeated ? "if (r1) #{subtract}" : subtract
    @undefined = 0 unless repeated
    emit "r7 += (#{count} - #{left}) * #{size}u;"
    emit "r6 += (#{count} - #{left}) * #{size}u;" if compare == 1
    emit "r1 = #{left};" if repeated
  end

  def condition(name)
    return CONDITIONS[name] unless @compared && COMPARISONS[name]

    x, y, bits = @compared
    signed = ->(v) { "(int32_t)(#{v} << #{32 - bits})" }
    "(#{format(COMPARISONS[name], x: x, y: y, sx: signed.call(x), sy: signed.call(y))})"
  end

  # mul, imul, div and idiv on the accumulator.
  def wide(mnemonic, operand)
    d = operand(operand)
    y, = access(d)
    y = temporary(y)
    low, = access(Operand.new(:reg, d.bits, 0))
    high = Operand.new(d.bits == 8 ? :high : :reg, d.bits, d.bits == 8 ? 0 : 2)
    set = ->(o, v) { access(o)[1].call(v) }
    if %w[mul imul].include?(mnemonic)
      product = "t#{@temporaries += 1}"
      emit "const uint64_t #{product} = aot_#{mnemonic == 'mul' ? 'mul' : 'imul_wide'}(&f, #{low}, #{y}, #{d.bits}, #{live});"
      @undefined = 0xd4 # sf, zf, af, pf
      rest = "(uint32_t)(#{product} >> #{d.bits})"
      quotient = "(uint32_t)#{product}"
    else
      x = "((uint64_t)#{access(high)[0]} << #{d.bits} | #{low})"
      quotient = "q#{@temporaries += 1}"
      rest = "m#{@temporaries}"
      emit "uint32_t #{quotient}, #{rest};"
      emit "if (!aot_#{mnemonic}(#{x}, #{y}, #{d.bits}, &#{quotient}, &#{rest})) #{give_up}"
      @undefined |= 0x8d5
    end
    set.call(Operand.new(:reg, d.bits, 0), quotient)
    set.call(high, rest)
  end

  def translate(insn)
    m = insn.mnemonic
    o = insn.operands
    following = insn.address + insn.length
    if (name = string_name(insn))
      string(name, insn.bytes)
      return false
    end
    case m
    when 'cld' then emit 'a->eflags &= ~0x400u;'
    when 'nop', 'endbr32', 'fwait' then nil
    when 'mov'
      d, s = pair(o)
      source, = access(s)
      value = temporary(source)
      _, write = access(d, store: true)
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
      p = pointer('r5', 32)
      emit "r4 = r5 + 4u; r5 = aot_load(#{p}, 4);"
    when 'add', 'adc', 'sub', 'sbb', 'cmp', 'and', 'or', 'xor', 'test' then arithmetic(m, o)
    when 'inc', 'dec'
      d = operand(o[0])
      read, write = access(d, store: true)
      emit "const uint32_t carry#{@done} = f.cf;"
      value = temporary("aot_#{m == 'inc' ? 'add' : 'sub'}(&f, #{read}, 1u, 0, #{d.bits}, #{live})")
      emit "f.cf = carry#{@done};"
      @undefined &= CF
      write.call(value)
    when 'neg'
      d = operand(o[0])
      read, write = access(d, store: true)
      @undefined = 0
      write.call(temporary("aot_sub(&f, 0u, #{read}, 0, #{d.bits}, #{live})"))
    when 'not'
      read, write = access(operand(o[0]), store: true)
      write.call(temporary("~(#{read})"))
    when 'shl', 'sal', 'shr', 'sar' then shift(m, o)
    when 'mul', 'div', 'idiv' then wide(m, o.last)
    when 'sahf'
      emit 'f = aot_unpack((r0 >> 8 & 0xd5u) | AOT_OF << 11);'
      @undefined &= 0x800
    when 'imul'
      return wide(m, o[0]) && false if o.size < 2

      d = operand(o[0])
      x, = access(operand(o.size == 2 ? o[0] : o[1], d.bits))
      y, = access(operand(o.last, d.bits))
      @undefined = 0xd4 # sf, zf, af, pf
      access(d)[1].call(temporary("aot_imul(&f, #{x}, #{y}, #{d.bits}, #{live})"))
    when 'xchg'
      both = pair(o).map { |x| access(x, store: true) }
      x, y = both.map { |read, _| temporary(read) }
      both[0][1].call(y)
      both[1][1].call(x)
    when 'cdq' then emit 'r2 = (uint32_t)((int32_t)r0 >> 31);'
    when 'cwde' then emit 'r0 = (uint32_t)(int32_t)(int16_t)r0;'
    when 'call'
      target = branch_target(o[0])
      push(at(following))
      emit leave(@done + 1, target)
      return true
    when 'ret'
      target = pop
      emit "r4 += #{Integer(o[0])}u;" if o[0]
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
    if m.start_with?('j') && (condition = condition(m.delete_prefix('j'))) && o[0].match?(/\A0x\h+\z/)
      go_on(@done + 1, o[0].to_i(16), condition)
      go_on(@done + 1, following)
      return true
    elsif m.start_with?('set') && (condition = condition(m.delete_prefix('set')))
      access(operand(o[0], 8), store: true)[1].call(temporary(condition))
    elsif m.start_with?('cmov') && (condition = condition(m.delete_prefix('cmov')))
      d, s = pair(o)
      source, = access(s)
      read, write = access(d)
      write.call(temporary("#{condition} ? (#{source}) : (#{read})"))
    else
      raise Unsupported, m
    end
    @compared_by = @insn # they only read the flags
    false
  end

  def x(i) = "@X#{@depth + i}@"

  def set_x(i, value)
    emit "#{x(i)} = #{value}; w |= @B#{@depth + i}@;"
  end

  def push_x(value)
    value = double(value)
    @depth -= 1
    set_x(0, value)
  end

  def pop_x = @depth += 1

  def double(value)
    name = "d#{@temporaries += 1}"
    emit "const double #{name} = #{value};"
    name
  end

  # Decoded from the bytes, as assemblers disagree on fsub and fsubr's names.
  def x87_instruction(insn)
    @x87 = true
    op = insn.bytes[0] - 0xd8
    modrm = insn.bytes[1]
    group = modrm >> 3 & 7
    modrm < 0xc0 ? x87_memory(op, group, insn.operands[0]) : x87_register(op, group, modrm & 7)
    false
  end

  def x87_pointer(text, bits, store: false)
    m = text.match(/\A(?:\w+ PTR )?(?:(?:ds|ss):)?(\[.*\]|0x\h+)\z/) or raise Unsupported, text
    pointer(address_of(m[1].delete('[]')), bits, store: store)
  end

  # `to` is where the result goes, 0 or a register both operands name.
  def x87_arithmetic(group, to, a, b)
    case group
    when 2, 3
      emit "sw = aot_fcom(sw, #{a}, #{b});"
      pop_x if group == 3
    else
      set_x(to, { 0 => "#{a} + #{b}", 1 => "#{a} * #{b}", 4 => "#{a} - #{b}", 5 => "#{b} - #{a}",
                  6 => "#{a} / #{b}", 7 => "#{b} / #{a}" }[group])
    end
  end

  X87_READ = {
    [1, 32] => 'aot_f32(%s)', [5, 64] => 'aot_f64(%s)',
    [3, 32] => '(int32_t)aot_load(%s, 4)', [7, 16] => '(int16_t)aot_load(%s, 2)'
  }.freeze

  def x87_memory(op, group, text)
    bits = { 0 => 32, 1 => 32, 2 => 32, 3 => 32, 4 => 64, 5 => 64, 6 => 16, 7 => 16 }[op]
    if op.even? # arithmetic with a float, an int32, a double or an int16
      p = x87_pointer(text, bits)
      return x87_arithmetic(group, 0, x(0), double(format(X87_READ[[op + 1, bits]], p)))
    end
    case [op, group]
    in [_, 0] then push_x(format(X87_READ[[op, bits]], x87_pointer(text, bits)))
    in [1, 5] then emit "cw = aot_load(#{x87_pointer(text, 16)}, 2);"
    in [1, 7] then emit "STORE(#{x87_pointer(text, 16, store: true)}, cw, 2);"
    in [5, 7] then emit "STORE(#{x87_pointer(text, 16, store: true)}, #{status}, 2);"
    in [7, 5]
      value = "(double)aot_i64(#{x87_pointer(text, 64)})"
      value = double(value)
      emit "if (!(fabs(#{value}) < AOT_EXACT)) #{give_up}"
      push_x(value)
    in [7, 7]
      p = x87_pointer(text, 64, store: true)
      emit "if (!(fabs(#{x(0)}) < AOT_EXACT)) #{give_up}"
      emit "{ const int64_t v = (int64_t)aot_round(#{x(0)}, cw); STORING(#{p}, 4); STORING(#{p} + 4, 4); " \
           "memcpy(#{p}, &v, 8); }"
      pop_x
    in [3 | 7, 1 | 2 | 3]
      p = x87_pointer(text, bits, store: true)
      emit "STORE(#{p}, aot_int(#{group == 1 ? x(0) : "aot_round(#{x(0)}, cw)"}, #{bits}), #{bits / 8});"
      pop_x unless group == 2
    in [1 | 5, 2 | 3]
      p = x87_pointer(text, bits, store: true)
      if bits == 32
        emit "{ const float v = (float)#{x(0)}; STORING(#{p}, 4); memcpy(#{p}, &v, 4); }"
      else
        emit "{ const double v = #{x(0)}; STORING(#{p}, 4); STORING(#{p} + 4, 4); memcpy(#{p}, &v, 8); }"
      end
      pop_x if group == 3
    else raise Unsupported, 'x87'
    end
  end

  # The status word, which has the top in it.
  def status = "((sw & 0xc7ffu) | ((base + @N#{@depth}@) & 7) << 11)"

  X87_CONSTANTS = %w[1.0 3.3219280948873623478693 1.4426950408889634073605 3.141592653589793238462
                     0.30102999566398119521379 0.69314718055994530941683 0.0].freeze
  FCMOV = ['f.cf', 'AOT_ZF', '(f.cf | AOT_ZF)', 'AOT_PF'].freeze

  def x87_register(op, group, i)
    case [op, group, i]
    in [0, _, _] then x87_arithmetic(group, 0, x(0), x(i))
    in [4, _, _] then x87_arithmetic(group, i, x(0), x(i))
    in [6, _, _]
      x87_arithmetic(group, i, x(0), x(i))
      pop_x
    in [1, 0, _] then push_x(x(i))
    in [1 | 5 | 7, 1, _]
      emit "if (big) #{give_up}"
      value = double(x(0))
      set_x(0, x(i))
      set_x(i, value)
    in [1, 2, _] | [5, 0, _] then nil
    in [7, 0, _] then pop_x
    in [5, 2, _] then set_x(i, x(0))
    in [1 | 5 | 7, 3, _] | [7, 2, _]
      set_x(i, x(0))
      pop_x
    in [5, 4 | 5, _]
      x87_arithmetic(2, 0, x(0), x(i))
      pop_x if group == 5
    in [2, 5, 1]
      x87_arithmetic(2, 0, x(0), x(1))
      2.times { pop_x }
    in [2 | 3, 0 | 1 | 2 | 3, _]
      set_x(0, "#{'!' if op == 3}#{FCMOV[group]} ? #{x(i)} : #{x(0)}")
    in [3 | 7, 5 | 6, _]
      emit "aot_fcomi(&f, #{x(0)}, #{x(i)});"
      @undefined &= ~0x45
      pop_x if op == 7
    in [7, 4, 0] then emit "r0 = (r0 & ~0xffffu) | #{status};"
    in [3, 4, 2] then emit 'sw &= ~0x80ffu;'
    in [1, 5, 0..6] then push_x(X87_CONSTANTS[i])
    in [1, 4, 0] then set_x(0, "-#{x(0)}")
    in [1, 4, 1] then set_x(0, "fabs(#{x(0)})")
    in [1, 4, 4] then x87_arithmetic(2, 0, x(0), '0.0')
    in [1, 6 | 7, _] then x87_function(group * 8 + i - 48)
    else raise Unsupported, 'x87'
    end
  end

  def x87_function(number)
    top = x(0)
    clear = 'sw &= ~0x400u;'
    two = lambda do |value|
      set_x(1, value)
      pop_x
    end
    case number
    when 0 then set_x(0, "pow(2.0, #{top}) - 1")
    when 1 then two.call("#{x(1)} * log2(#{top})")
    when 2
      set_x(0, "tan(#{top})")
      push_x('1.0')
      emit clear
    when 3 then two.call("atan2(#{x(1)}, #{top})")
    when 6 then @depth -= 1
    when 7 then @depth += 1
    when 9 then two.call("#{x(1)} * log2(1.0 + #{top})")
    when 10 then set_x(0, "sqrt(#{top})")
    when 11
      cosine = double("cos(#{top})")
      set_x(0, "sin(#{top})")
      push_x(cosine)
      emit clear
    when 12 then set_x(0, "aot_round(#{top}, cw)")
    when 13 then set_x(0, "#{top} * pow(2.0, trunc(#{x(1)}))")
    when 14, 15
      set_x(0, "#{number == 14 ? 'sin' : 'cos'}(#{top})")
      emit clear
    else raise Unsupported, 'x87'
    end
  end
end

# Blocks that jump to each other, as one function: a loop then runs inside it,
# with the registers in local variables all the while.
class Region
  def initialize(name, blocks)
    @name = name
    @blocks = blocks.sort_by(&:start)
    @index = @blocks.each_with_index.to_h { |b, i| [b.start, i] }
    @x87 = @blocks.any?(&:x87)
    @depths = {}
    @exits = {}
    place_depths if @x87
  end

  attr_reader :name, :blocks

  def source
    cases = @blocks.each_index.map { |i| "    case #{i}: goto b#{i};\n" }.join
    code = @blocks.each_with_index.map { |b, i| block_source(b, i) }.join
    exits = @exits.keys.map { |target, *rest| format('{0x%xu, %s}', target, rest.join(', ')) }
    depths = @blocks.map { |b| (@depths[b.start] || 0) & 7 }
    <<~C
      uint32_t #{@name}(Aot* a, uint32_t entry) {
      #{"  static const AotExit exits[] = {#{exits.join(', ')}};" unless exits.empty?}
        AOT_ENTER
      #{"  static const uint8_t depths[] = {#{depths.join(', ')}};\n  AOT_X87_ENTER(depths[entry])" if @x87}
        switch (entry) {
      #{cases}    default: __builtin_unreachable();
        }
      #{code}#{away unless exits.empty?}out:
      #{'  AOT_X87_LEAVE' if @x87}
        AOT_LEAVE
      }
    C
  end

  private

  # How deep the x87 stack is in each block, following the jumps from one that
  # is taken as 0. Where two ways disagree, that jump leaves the function.
  def place_depths
    changes = Hash.new { |h, k| h[k] = [] }
    @blocks.each do |b|
      b.edges.each do |e|
        next unless @index[e.target]

        changes[b.start] << [e.target, e.depth]
        changes[e.target] << [b.start, -e.depth]
      end
    end
    @blocks.each do |first|
      next if @depths[first.start]

      @depths[first.start] = 0
      queue = [first.start]
      while (at = queue.shift)
        changes[at].each do |to, change|
          next if @depths[to]

          @depths[to] = @depths[at] + change
          queue << to
        end
      end
    end
  end

  def away
    "away:\n  n += exits[at].count, u = exits[at].undefined, ip = exits[at].target + delta;\n" \
      "#{"  depth = exits[at].depth;\n" if @x87}"
  end

  def exit_source(count, undefined, target, depth)
    key = [target, undefined, count, @x87 ? depth & 7 : 0]
    "EXIT(#{@exits[key] ||= @exits.size})"
  end

  def block_source(block, index)
    lines = block.lines.map { |l| l.is_a?(Edge) ? edge_source(block, l) : l }
    depth = @depths[block.start] || 0
    text = lines.map { |l| "  #{l}\n" }.join.gsub(/@([XBND])(-?\d+)@/) do
      k = (depth + Regexp.last_match(2).to_i) & 7
      { 'X' => "x#{k}", 'B' => "#{1 << k}u", 'N' => k.to_s, 'D' => @x87 ? "depth = #{k};" : '' }[Regexp.last_match(1)]
    end
    text.gsub!(/@E(\d+),(\d+),(\d+),(-?\d+)@/) do
      count, undefined, target, change = Regexp.last_match.captures.map(&:to_i)
      exit_source(count, undefined, target, depth + change)
    end
    "b#{index}: {\n#{text}  }\n"
  end

  def edge_source(block, edge)
    leave = "@E#{edge.count},#{edge.undefined},#{edge.target},#{edge.depth}@"
    to = @index[edge.target]
    if to && (!@x87 || ((@depths[block.start] + edge.depth - @depths[edge.target]) & 7).zero?)
      leave = "if (--budget > 0) { n += #{edge.count}; goto b#{to}; } #{leave}"
    end
    "#{"if (#{edge.condition}) " if edge.condition}{ #{leave} }"
  end
end

# More blocks in one function make compilers slow.
MAX_REGION = 200

def regions(blocks, prefix)
  by_start = blocks.to_h { |b| [b.start, b] }
  group = blocks.to_h { |b| [b.start, [b]] }
  blocks.each do |b|
    b.edges.each do |e|
      next unless by_start[e.target]

      one = group[b.start]
      other = group[e.target]
      next if one.equal?(other) || one.size + other.size > MAX_REGION

      one.concat(other)
      other.each { |x| group[x.start] = one }
    end
  end
  group.values.uniq(&:object_id).map { |g| Region.new(format('%s_%x', prefix, g.map(&:start).min), g) }
end

MAX_BLOCK = 64

# The blocks reachable from where code is entered, by address.
def translate_module(path)
  pe = PE.new(path)
  code = disassemble(path).to_h { |i| [i.address, i] }
  liveness = Liveness.new(code)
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

    block = Block.new(pe, start, liveness)
    address = start
    loop do
      insn = code[address]
      if !insn || block.done >= MAX_BLOCK || (address != start && leaders.include?(address))
        block.stop_before(address)
        queue << address
        break
      end
      begin
        following = address + insn.length
        last = block.done + 1 >= MAX_BLOCK || leaders.include?(following)
        break if block.add(insn, last ? nil : code[following])
      rescue Unsupported
        block.stop_before(address) if block.done.positive?
        # The interpreter runs this one; go on translating after it.
        queue << (address + insn.length)
        leaders << (address + insn.length)
        break
      end
      address += insn.length
    end
    block.size = address - start
    blocks[start] = block.done.positive? ? block : nil
  end
  [pe, blocks.compact.sort.map(&:last)]
end

# Compilers slow down badly on one huge file.
BLOCKS_PER_FILE = 500

def write_module(directory, path, index)
  pe, blocks = translate_module(path)
  functions = regions(blocks, "r#{index}")
  part = blocks_in_part = 0
  parts = functions.chunk_while do |before, _|
    blocks_in_part += before.blocks.size
    next true if blocks_in_part < BLOCKS_PER_FILE

    blocks_in_part = 0
    false
  end
  parts.each do |group|
    File.write(File.join(directory, "aot#{index}_#{part}.c"), "#include \"aot.h\"\n#{group.map(&:source).join}")
    part += 1
  end
  table = functions.map { |f| "uint32_t #{f.name}(Aot*, uint32_t);\n" }.join
  table << "static const AotBlock blocks#{index}[] = {\n"
  functions.each do |f|
    f.blocks.each_with_index { |b, i| table << format("  {0x%x, %d, %s, %d},\n", b.start - pe.base, b.size, f.name, i) }
  end
  table << "};\n"
  warn "translate.rb: #{File.basename(path)}: #{blocks.size} blocks in #{functions.size} functions"
  [table, format('  {0x%xull, blocks%d, %du},', pe.hash_value, index, blocks.size)]
end

# `items.map` with a process for each, as many at once as there are processors.
def in_processes(items)
  queue = Queue.new
  items.each_with_index { |item, i| queue << [item, i] }
  results = []
  [Etc.nprocessors, items.size].min.times.map do
    Thread.new do
      loop do
        item, i = begin
          queue.pop(true)
        rescue ThreadError
          break
        end
        reader, writer = IO.pipe(binmode: true)
        child = fork do
          reader.close
          writer.write(Marshal.dump(yield(item)))
          writer.close
          exit!(0)
        end
        writer.close
        result = reader.read
        Process.wait(child)
        abort "translate.rb: #{item[0]} failed" unless $?.success?
        results[i] = Marshal.load(result)
      end
    end
  end.each(&:join)
  results
end

if $PROGRAM_NAME == __FILE__
  abort 'usage: translate.rb <out-dir> <plugin.dll>...' if ARGV.size < 2

  directory, *paths = ARGV
  parts = in_processes(paths.each_with_index.to_a) { |path, index| write_module(directory, path, index) }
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
