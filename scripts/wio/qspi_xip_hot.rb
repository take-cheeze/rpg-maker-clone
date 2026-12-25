#!/usr/bin/env ruby
# frozen_string_literal: true

# Chooses the functions QSPI_XIP keeps in internal flash (app/wio/qspi_xip_hot.txt) from instruction traces of a
# QSPI_XIP firmware: the ones that cost the most QSPI cache misses per byte of code, until the byte budget is spent.
#
# A trace is Renode's PC trace of the game (scripts/wio/renode_game.bash --trace FILE --trace-at SECONDS): one
# executed instruction's address per line. The fetches run through a model of the SAMD51's CMCC (4 KB, 4-way,
# 16-byte lines, LRU; data reads left out), and each miss on a line of a candidate function (CANDIDATES below) is
# charged to it. Traces are weighed equally, each scaled to its own total of those misses.
#
# STABLE_GLOB: a line names a function by what survives an unrelated rebuild -- its name without its parameter
# list or LTO clone suffix (.isra.N, .constprop.N, ...) -- so it keeps matching when other code changes. A line costs
# the size of every QSPI function it matches.
#
# The mrbbc firmware's compiled Ruby (mrb_mN, mrb_bN) is numbered per build, so --world picks it by Ruby name
# (scripts/wio/mrbbc_names.rb) into app/wio/mrbbc_hot.txt instead. Other per-build numbered functions (mrb_kN,
# mrb_irep_N, outlined sequences) are left out: scripts/wio/mrbbc_names.rb pins the outlined ones a pinned function calls.
#
# Usage: ruby scripts/wio/qspi_xip_hot.rb [--world WORLD.ir --sym-map MAP --mrbbc-out FILE] [--map MAP --cold FILE] FIRMWARE.elf \
#          BUDGET_BYTES TRACE... > app/wio/qspi_xip_hot.txt          (FILE: app/wio/mrbbc_hot.txt)
#   --sym-map (mrbbc_lower --sym-map's output) names the methods of a --no-sym-names world, whose IR has only their indexes.
#   --world WORLD.ir --trim HOT_LIST MRBBC_LIST (FIRMWARE.elf of a build that has the lists, BUDGET_BYTES 0) rewrites the two
#   lists without the pins whose functions no trace executes; a line with a `# keep` comment stays (it runs before the
#   window opens, which the traces do not see).
#   --map and --cold (the link's map, app/wio/qspi_xip_cold.txt) also list the libmruby functions no trace fetched and the
#   tables none of the code it ran reads.
#        ruby scripts/wio/qspi_xip_hot.rb --stats FIRMWARE.elf TRACE...
#   --stats prints each trace's instructions, the line misses of its QSPI and internal fetches, and the cycles the
#   misses cost (QSPI_MISS_CYCLES, INTERNAL_MISS_CYCLES) on top of one cycle an instruction.
#        ruby scripts/wio/qspi_xip_hot.rb --check FIRMWARE.elf [HOT_LIST]
#   --check lists the lines that match no function of the ELF (HOT_LIST: app/wio/qspi_xip_hot.txt) and fails when
#   more than STALE_LIMIT of them do: the list needs new traces.
#   NM (default PlatformIO's arm-none-eabi-nm) lists the ELF's symbols.
require 'open3'
require 'set'
require_relative 'wio_elf'

QSPI = (0x0400_0000...0x0440_0000)
SETS = 64
WAYS = 4
STALE_LIMIT = 0.25
# A CMCC line fill from QSPI is a 0x6B read at the 60 MHz SCK of app/wio/src/wio_qspi.c: 8 command, 24 address and 8
# dummy clocks, then 32 for the 16 bytes, at F_CPU / 60 MHz = 2 CPU cycles each. Internal flash: a few wait states.
QSPI_MISS_CYCLES = (8 + 24 + 8 + 32) * 2
INTERNAL_MISS_CYCLES = 8
PER_BUILD = /\A(?:mrb_(?:k|irep_)\d+|OUTLINED_FUNCTION_\d+|outlined_ir_func_\d+)\z/

def symbols(elf)
  nm = ENV.fetch('NM', File.join(Dir.home, '.platformio/packages/toolchain-gccarmnoneeabi/bin/arm-none-eabi-nm'))
  out, err, st = Open3.capture3(nm, '-S', '--defined-only', elf)
  abort "nm failed: #{err}" unless st.success?
  out.lines.filter_map do |l|
    addr, size, type, name = l.split
    # Veneers are the linker's, not a section a placement line can name.
    next unless name && type.match?(/\A[tTwW]\z/) && !name.end_with?('_veneer')

    { name: name, addr: addr.to_i(16) & ~1, size: size.to_i(16), weight: 0.0 }
  end
end

# The <length><identifier> at +i+ of +s+: [identifier, the index after it], or nil.
def source_name(s, i)
  m = s.match(/\G(\d+)/, i) or return nil
  n = m[1].to_i
  ident = s[m.end(0), n]
  ident&.size == n ? [ident, m.end(0) + n] : nil
end

# See STABLE_GLOB.
def stable_glob(name)
  base = name.sub(/\.(?:isra|constprop|part|lto_priv|cold)\.\d+.*\z/, '')
  if (m = base.match(/\A_Z(L?)(?=\d)/))
    ident, = source_name(base, m.end(0))
    return name unless ident

    return "_Z#{m[1]}#{ident.size}#{ident}*"
  end
  if base.start_with?('_ZN')
    i = 3
    parts = []
    while (r = source_name(base, i))
      parts << r[0]
      i = r[1]
    end
    return name if parts.empty? || base[i] != 'E'

    return "_ZN#{parts.map { |p| "#{p.size}#{p}" }.join}E*"
  end
  # A C name is stable; its clones keep a suffix.
  base == name ? name : "#{base}.*"
end

CLONE = /\.(?:isra|constprop|part|lto_priv|\d+)(?:\.\d+)?(?=\.|\z)/

# The name of the function or table +name+ is a clone or a function's static of: `f.isra.0.part.1` -> `f`.
def clone_base(name) = name.sub(/(?:#{CLONE})+\z/, '')

# [functions, tables] in internal flash, from the ELF's symbols.
def internal_objects(elf)
  objects = WioElf.new(elf).objects.filter_map do |type, name, addr, size|
    addr &= ~1 if type == :func
    [type, { name: name, addr: addr, size: size }] if size.positive? && addr >= 0x4000 && addr < QSPI.begin
  end
  %i[func object].map { |t| objects.select { |type, _| type == t }.map(&:last).uniq }
end

# The names of libmruby's .text.NAME and .rodata.NAME input sections in the link's map, by prefix. A section's name is on
# its own line when it is long, and its file on the next.
def placeable_sections(map)
  placed = { '.text.' => Set.new, '.rodata.' => Set.new }
  pending = nil
  File.foreach(map) do |l|
    if (m = l.match(/\A (\.(?:text|rodata)\.)(\S+)(?:\s+0x\h+\s+0x\h+\s+(\S+))?\s*\z/))
      placed[m[1]] << m[2] if m[3]&.match?(/ltrans|libmruby\.a/)
      pending = m[3] ? nil : [m[1], m[2]]
    elsif pending && (m = l.match(/\A\s+0x\h+\s+0x\h+\s+(\S+)/))
      placed[pending[0]] << pending[1] if m[1].match?(/ltrans|libmruby\.a/)
      pending = nil
    else
      pending = nil
    end
  end
  placed
end

# Whether code a trace fetched, or other data, holds an address in +d+: a word of a literal pool counts for its
# function, a movw/movt pair for its own line.
def named_by_run_code?(d, elf, fetched)
  @namers ||= address_uses(elf)
  from = @namers.bsearch_index { |a, _, _| a >= d[:addr] } or return false
  @namers[from..].take_while { |a, _, _| a < d[:addr] + d[:size] }.any? do |_, lo, hi|
    lo.nil? || (lo >> 4..(hi - 1) >> 4).any? { |l| fetched[l] }
  end
end

# [address, from, to] sorted: a flash address that the code from..to (its function) names; nil bounds for one in data.
def address_uses(elf)
  image = WioElf.new(elf)
  funcs = image.objects.select { |type, *, size| type == :func && size.positive? }.map { |_, _, a, s| [a & ~1, (a & ~1) + s] }.uniq.sort
  uses = image.sections.values.select { |s| s.flags.anybits?(2) && s.type == 1 }.flat_map do |s|
    body = image.body(s)
    (0..body.size - 4).step(4).filter_map do |off|
      w = body.unpack1('V', offset: off)
      at = s.addr + off
      f = funcs[(funcs.bsearch_index { |a, _| a > at } || funcs.size) - 1]
      # GCC's pool follows the code inside the symbol's size; the outlined tail of clang's sits just past it.
      [w, *(f && at < f[1] + 4 && at >= f[0] ? f : [nil, nil])] if w >= 0x4000 && w < 0x80000
    end
  end
  uses.concat(movt_uses(elf, funcs)).sort_by(&:first)
end

# The movw/movt pairs clang's code loads addresses with.
def movt_uses(elf, funcs)
  objdump = ENV.fetch('NM', File.join(Dir.home, '.platformio/packages/toolchain-gccarmnoneeabi/bin/arm-none-eabi-nm')).sub(/nm\z/, 'objdump')
  low = {}
  IO.popen([objdump, '-d', '--no-show-raw-insn', elf], &:readlines).filter_map do |l|
    m = l.match(/\A\s*(\h+):\s+(movw|movt)\s+(\w+), #(\d+)/) or next
    at = m[1].to_i(16)
    low[m[3]] = m[4].to_i if m[2] == 'movw'
    # The high half of an internal-flash address is 0 to 7, and a movw alone holds one below 64 KB.
    addr = m[2] == 'movt' ? (m[4].to_i << 16) | low[m[3]].to_i : m[4].to_i
    next unless addr >= 0x4000 && addr < 0x80000

    f = funcs[(funcs.bsearch_index { |a, _| a > at } || funcs.size) - 1]
    [addr, *f]
  end
end

def check(elf, list)
  names = symbols(elf).map { |f| f[:name] }
  globs = File.foreach(list).filter_map do |l|
    where, glob = l.split('#', 2)[0].split
    glob if where == 'internal'
  end
  stale = globs.reject { |g| names.any? { |n| File.fnmatch(g, n) } }
  stale.each { |g| puts "stale: #{g}" }
  puts format('qspi_xip_hot: %d of %d lines match no function of %s', stale.size, globs.size, File.basename(elf))
  exit 1 if stale.size > globs.size * STALE_LIMIT
end

# scripts/wio/qspi_xip_hot_check.rb loads the definitions above.
return unless __FILE__ == $PROGRAM_NAME

world = sym_map = mrbbc_out = map = cold_out = trim = nil
args = ARGV.dup
while args[0]&.start_with?('--') && args[0] != '--check' && args[0] != '--stats'
  case args.shift
  when '--world' then world = args.shift
  when '--sym-map' then sym_map = args.shift
  when '--mrbbc-out' then mrbbc_out = args.shift
  when '--map' then map = args.shift
  when '--cold' then cold_out = args.shift
  when '--trim' then trim = [args.shift, args.shift]
  else abort "usage: #{$PROGRAM_NAME} [--world WORLD.ir --sym-map MAP --mrbbc-out FILE] [--map MAP --cold FILE] [--trim HOT_LIST MRBBC_LIST] FIRMWARE.elf BUDGET_BYTES TRACE..."
  end
end
abort '--world and --mrbbc-out go together' if world.nil? != mrbbc_out.nil? && !trim
abort '--map and --cold go together' if map.nil? != cold_out.nil?
abort '--trim needs --world' if trim && world.nil?

if ARGV[0] == '--check'
  abort "usage: #{$PROGRAM_NAME} --check FIRMWARE.elf [HOT_LIST]" unless ARGV[1]
  check(ARGV[1], ARGV[2] || File.expand_path('../../app/wio/qspi_xip_hot.txt', __dir__))
  exit 0
end

stats = args[0] == '--stats' && args.shift
elf, budget, *traces = stats ? [args.shift, 0, *args] : args
abort "usage: #{$PROGRAM_NAME} FIRMWARE.elf BUDGET_BYTES TRACE..." if traces.empty?
budget = Integer(budget)
# CANDIDATES: the functions in the QSPI window, so FIRMWARE.elf must be a build without the lists (WIO_QSPI_HOT=0, see
# app/wio/README.md): one with them would hide the functions they keep internal.
funcs = symbols(elf).select { |f| f[:size].positive? && QSPI.cover?(f[:addr]) }
funcs.sort_by! { |f| f[:addr] }
starts = funcs.map { |f| f[:addr] }
aliases = funcs.group_by { |f| f[:addr] }

# Instructions, and the cache misses per 16-byte line, of one trace.
def misses(path)
  tags = Array.new(SETS) { [] } # most recently used last
  per_line = Hash.new(0)
  fetched = {}
  executed = {}
  last = nil
  n = 0
  File.foreach(path) do |l|
    n += 1
    pc = l.to_i(16)
    executed[pc] = true if pc < QSPI.begin
    line = pc >> 4
    next if line == last

    last = line
    fetched[line] = true
    set = tags[line % SETS]
    if (i = set.index(line))
      set.push(set.delete_at(i))
      next
    end
    set.shift if set.size == WAYS
    set.push(line)
    per_line[line] += 1
  end
  [n, per_line, fetched.keys, executed.keys]
end

# The traces' misses, one process each: [instructions, per-line misses, fetched lines, executed internal pcs] per path.
def trace_misses(traces)
  readers = traces.map do |path|
    r, w = IO.pipe
    pid = fork do
      r.close
      w.write(Marshal.dump(misses(path)))
      w.close
      exit!(0)
    end
    w.close
    [pid, r]
  end
  readers.map do |pid, r|
    data = Marshal.load(r.read)
    Process.wait(pid)
    abort 'qspi_xip_hot: a trace reader failed' unless $?.success?
    data
  end
end

counted = trace_misses(traces)

# COLD: libmruby's functions that stay internal and that no trace fetched, and its tables that no function a trace ran
# names, from the map's input sections. The traces are only the scenes' frames, so qspi_xip_check.rb still has the last
# word on what runs before the window opens.
if cold_out
  fetched = {}
  counted.each { |_, _, lines| lines.each { |l| fetched[l] = true } }
  touched = ->(f) { (f[:addr] >> 4..(f[:addr] + f[:size] - 1) >> 4).any? { |l| fetched[l] } }
  code, data = internal_objects(elf)
  placed = placeable_sections(map)
  # A clone (.isra.0, .constprop.0, ...) is named by its function when every internal clone of it is cold.
  pick = lambda do |all, cold, section|
    cold.select { |f| placed[section].include?(f[:name]) && !f[:name].match?(PER_BUILD) && !f[:name].match?(/\Amrb_[mbk]\d+/) }.map do |f|
      base = clone_base(f[:name])
      all.all? { |g| clone_base(g[:name]) != base || cold.include?(g) } ? base : f[:name]
    end.uniq.sort
  end
  cold = code.reject(&touched).to_set
  unread = (data - data.select { |d| named_by_run_code?(d, elf, fetched) }).to_set
  text = pick.call(code, cold, '.text.')
  tables = pick.call(data, unread, '.rodata.')
  File.write(cold_out, <<~HEAD + text.map { |n| "text #{n}\n" }.join + tables.map { |n| "rodata #{n}\n" }.join)
    # libmruby functions and tables that stay in internal flash by default (qspi_xip_placement.txt) and that no Renode
    # trace of the game fetched or read: QSPI_XIP keeps them in the QSPI flash. Chosen by scripts/wio/qspi_xip_hot.rb
    # --cold; `internal` lines of the placement files win, and qspi_xip_check.rb fails a build where one of these runs
    # before the window opens. A name stands for its clones (.isra.N, ...) too.
  HEAD
  warn format('qspi_xip_hot: %d cold functions of %d bytes, %d tables of %d bytes', text.size, cold.sum { |f| f[:size] },
              tables.size, unread.sum { |f| f[:size] })
end

if trim
  require_relative 'mrbbc_names'
  ran = counted.flat_map { |c| c[3] }.uniq.sort
  internal = symbols(elf).select { |f| f[:size].positive? && f[:addr] >= 0x4000 && f[:addr] < QSPI.begin }
  executed = lambda do |fs|
    fs.any? { |f| (i = ran.bsearch_index { |pc| pc >= f[:addr] }) && ran[i] < f[:addr] + f[:size] }
  end
  names = MrbbcNames.names(File.foreach(world), sym_map)
  dropped = Hash.new(0)
  trim.zip([:glob, :ruby]).each do |path, kind|
    kept = File.readlines(path).reject do |l|
      # A Ruby name has a `#` of its own: only a whole-line comment is one there.
      body, comment = kind == :glob ? l.split('#', 2) : (l.start_with?('#') ? ['', ''] : [l, nil])
      glob = kind == :glob ? body.split.last : body.strip
      next false if glob.nil? || glob.empty? || comment.to_s.strip.start_with?('keep') || (kind == :glob && !body.start_with?('internal '))

      members = internal.select { |f| kind == :glob ? File.fnmatch(glob, f[:name]) : names[f[:name]] == glob }
      drop = !members.empty? && !executed.call(members)
      dropped[kind] += members.sum { |f| f[:size] } if drop
      drop
    end
    kept.map! { |l| kind == :ruby ? l.sub(/\A# \d+ functions/, "# #{kept.count { |k| !k.start_with?('#') }} functions") : l }
    File.write(path, kept.join)
  end
  warn format('qspi_xip_hot: --trim drops %d bytes of C pins and %d of compiled Ruby no trace executes', dropped[:glob], dropped[:ruby])
  exit 0
end

if stats
  traces.zip(counted).each do |path, (n, per_line)|
    q = per_line.select { |line, _| QSPI.cover?(line << 4) }.values.sum
    i = per_line.values.sum - q
    cycles = n + q * QSPI_MISS_CYCLES + i * INTERNAL_MISS_CYCLES
    puts format('%-14s %9d instrs  %7d QSPI misses  %6d internal misses  %6.1f Mcycles (QSPI %2.0f%%)',
                File.basename(path, '.txt'), n, q, i, cycles / 1e6, 100.0 * q * QSPI_MISS_CYCLES / cycles)
  end
  exit 0
end

# The Ruby name of each mrbbc function the world has.
ruby_names = {}
if world
  require_relative 'mrbbc_names'
  ruby_names = MrbbcNames.names(File.foreach(world), sym_map)
end
numbered = ->(f) { f[:name].match?(PER_BUILD) || (f[:name].match?(/\Amrb_[mb]\d+\z/) && !ruby_names.key?(f[:name])) }

counted.zip(traces).each do |(_, per_line), path|
  owned = per_line.filter_map do |line, n|
    i = starts.bsearch_index { |a| a > (line << 4) }
    f = funcs[(i || funcs.size) - 1]
    [f, n] if f && (line << 4) >= f[:addr] && (line << 4) < f[:addr] + f[:size]
  end
  total = owned.sum { |_, n| n }.to_f
  warn "qspi_xip_hot: #{File.basename(path)}: #{total.to_i} line misses in candidate code"
  # Identical code folding gives one section several names, and only the section's own one places it: charge each.
  owned.each { |f, n| aliases[f[:addr]].each { |a| a[:weight] += n / total } } unless total.zero?
end

# One candidate per glob of a function the traces reached, costing every QSPI function the glob matches; a compiled
# Ruby function is its own Ruby name's.
groups = funcs.select { |f| f[:weight].positive? && !numbered.call(f) }.group_by do |f|
  ruby_names.key?(f[:name]) ? [:ruby, ruby_names[f[:name]]] : [:glob, stable_glob(f[:name])]
end.map do |(kind, key), fs|
  members = kind == :ruby ? fs : funcs.select { |f| File.fnmatch(key, f[:name]) }
  { kind: kind, key: key, size: members.sum { |f| f[:size] }, weight: members.sum { |f| f[:weight] } }
end

used = 0
share = 0.0
chosen = []
groups.sort_by { |g| [-g[:weight] / g[:size], g[:key].to_s] }.each do |g|
  next if used + g[:size] > budget

  used += g[:size]
  share += g[:weight]
  chosen << g
end
names = traces.map { |t| File.basename(t) }.join(', ')
puts '# QSPI_XIP: functions kept in internal flash, chosen by scripts/wio/qspi_xip_hot.rb from Renode traces of the'
puts "# game (#{names}; #{budget}-byte budget, shared with app/wio/mrbbc_hot.txt)."
chosen.select { |g| g[:kind] == :glob }.each { |g| puts "internal #{g[:key]}" }
if mrbbc_out
  ruby = chosen.select { |g| g[:kind] == :ruby }
  File.write(mrbbc_out, <<~HEAD + ruby.map { |g| g[:key] }.sort.join("\n") + "\n")
    # The compiled Ruby functions of the Wio mrbbc firmware that stay in internal flash (QSPI_XIP): the most QSPI cache
    # misses per byte in the Renode traces first. Chosen by scripts/wio/qspi_xip_hot.rb; one Ruby name a line.
    # #{ruby.size} functions, #{ruby.sum { |g| g[:size] }} bytes.
  HEAD
end
warn format('qspi_xip_hot: %d of %d bytes keep %.0f%% of the traces\' QSPI misses internal', used, budget,
            share * 100 / traces.size)
