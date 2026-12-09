# frozen_string_literal: true

# VENEER_PLACE: internal flash (0x0) and the QSPI window (0x04000000) are 64 MB apart, past a Thumb-2 bl's reach, so
# each call across goes through an 8-byte linker veneer: one per target symbol (IPA-ICF aliases each get their own)
# and per calling output section. scripts/wio/exidx_merge.rb links twice; between the links plan reads the first one
# and moves single functions across where that removes more veneer bytes than it adds:
#   down  a libmruby function in internal flash that only QSPI code calls and whose address is never stored, when
#         neither region grows: it is no bigger than the QSPI veneers it saves, so no real code leaves internal flash.
#   up    a QSPI function, when internal flash shrinks by more than a quarter of what QSPI grows (QSPI_WEIGHT).
# The second link puts the moves in the internal pin list (internal_fragment); verify checks each one landed.
# WIO_VENEER_PLACE=0 leaves the placement alone.
require 'open3'
require_relative 'wio_elf'

module VeneerPlace
  VENEER = 8
  QSPI_START = 0x0400_0000
  QSPI_WEIGHT = 0.25
  # The output sections code lands in (app/wio/qspi_xip.ld): pins, then QSPI, then the internal catch-all.
  OUTPUTS = { '.text' => 'T', '.qspi_text' => 'Q', '.text_rest' => 'R' }.freeze
  LIBMRUBY = /\.ltrans\.o\z|libmruby\.a\(/
  # fnmatch.fnmatchcase's rules: no escapes, a leading dot is not special.
  FNM = File::FNM_NOESCAPE | File::FNM_DOTMATCH

  Section = Struct.new(:name, :addr, :size, :file, :group, :stmt, :syms)
  Plan = Struct.new(:up, :down, :sections, :statements, :before, :after, :veneers)

  module_function

  def region(group) = group == 'Q' ? 'Q' : 'I'

  # The input sections of OUTPUTS, each with the index of the `*(...)` statement of .text that took it (nil
  # elsewhere), and the number of those statements.
  def parse_map(path)
    out = []
    group = nil
    stmt = -1
    pending = nil
    File.binread(path).split("\n", -1).each do |line|
      if !line.empty? && !line.start_with?(' ')
        group = OUTPUTS[line.split[0]]
        pending = nil
        next
      end
      next if group.nil?

      if line.start_with?(' *(') && group == 'T'
        stmt += 1
        next
      end
      if (m = /\A (\.\S+)\s*\z/.match(line))
        pending = m[1]
        next
      end
      m = /\A (\.\S+)?\s+0x([0-9a-f]+)\s+0x([0-9a-f]+)\s+(\S.*)\z/.match(line)
      if m && (m[1] || pending) && !m[4].start_with?('linker stubs')
        out << Section.new(m[1] || pending, m[2].to_i(16), m[3].to_i(16), m[4].strip, group,
                           group == 'T' ? stmt : nil, [])
      end
      pending = nil
    end
    [out, stmt + 1]
  end

  # FUNC symbols: address -> names (an address with several is ICF's aliases).
  def symbols(elf)
    out = {}
    elf.functions.each do |name, value, _, shndx|
      (out[value & ~1] ||= []) << name if shndx != 0
    end
    out.each_value(&:uniq!)
    out
  end

  # Every word the image holds, in code and data: a function whose address is among them may be called through it.
  def words(elf)
    words = Hash.new(0)
    elf.sections.each_value do |s|
      next unless s.type == 1 && s.flags.anybits?(2) && s.size.positive? # PROGBITS, SHF_ALLOC

      body = elf.body(s)
      first = s.addr & 1
      last = body.bytesize - 4 # the last offset a whole word starts at
      next if last < first

      # The words at every second byte: the even (or odd) ones and those 2 bytes on.
      [first, first + 2].each do |start|
        next if start > last

        n = ((last - start) / 4) + 1
        body.unpack("V#{n}", offset: start).each { |w| words[w] += 1 }
      end
    end
    words
  end

  HDR = /\A([0-9a-f]+) <(.*)>:\z/
  BR = /\A\s+([0-9a-f]+):\s+(?:bl|b[a-z]*\.w)\s+([0-9a-f]+) <([^>+]+)>\z/
  MOVT = /\A\s+[0-9a-f]+:\s+movt/
  WORD = /\A\s+[0-9a-f]+:\s+\.word\s+0x([0-9a-f]+)/

  # [site, target address, symbol name, via a veneer] of each direct branch out of a function, veneers followed.
  def branches(elf_path, objdump)
    veneer = {}
    raw = []
    pend = nil
    movt = false
    dis, st = Open3.capture2(objdump, '-d', '--no-show-raw-insn', elf_path)
    abort "veneer_place: #{objdump} -d #{elf_path} failed" unless st.success?
    dis.split("\n", -1).each do |line|
      if (m = HDR.match(line))
        pend = m[2].end_with?('_veneer') ? m[1].to_i(16) : nil
        veneer[pend] = [nil, m[2][2...-'_veneer'.size]] unless pend.nil?
        next
      end
      unless pend.nil?
        if (m = WORD.match(line))
          veneer[pend][0] = m[1].to_i(16) & ~1
          pend = nil
        end
        next
      end
      movt ||= MOVT.match?(line)
      m = BR.match(line)
      raw << [m[1].to_i(16), m[2].to_i(16), m[3]] if m
    end
    # A veneer's own literal is its target's address: not a pointer anything else calls through.
    targets = veneer.values.map { |t, _| t | 1 }
    out = raw.map do |site, target, name|
      via = veneer.key?(target)
      target, name = veneer[target] if via
      [site, target, name, via]
    end
    [out, targets, movt]
  end

  # [file glob, [section globs]] of qspi_xip_text.ld's statements.
  def qspi_globs(path)
    File.readlines(path).filter_map do |line|
      m = /\A(\S+)\((.*)\)\s*\z/.match(line.strip)
      [m[1], m[2].split] if m
    end
  end

  def goes_to_qspi?(sec, globs)
    f = sec.file.sub(/\(([^()]*)\)\z/) { ":#{::Regexp.last_match(1)}" }
    globs.any? { |fg, ss| File.fnmatch(fg, f, FNM) && ss.any? { |s| File.fnmatch(s, sec.name, FNM) } }
  end

  # A minimal binary min-heap of [score, unit] (heapq's order: the pops follow the keys alone).
  class Heap
    def initialize(items)
      @a = []
      items.each { |x| push(x) }
    end

    def empty? = @a.empty?

    def push(x)
      @a << x
      i = @a.size - 1
      while i.positive?
        p = (i - 1) / 2
        break if (@a[p] <=> @a[i]) <= 0

        @a[p], @a[i] = @a[i], @a[p]
        i = p
      end
    end

    def pop
      top = @a[0]
      last = @a.pop
      return top if @a.empty?

      @a[0] = last
      i = 0
      loop do
        l = (2 * i) + 1
        break if l >= @a.size

        c = l + 1 < @a.size && (@a[l + 1] <=> @a[l]).negative? ? l + 1 : l
        break if (@a[i] <=> @a[c]) <= 0

        @a[i], @a[c] = @a[c], @a[i]
        i = c
      end
      top
    end
  end

  def plan(elf_path, map_path, objdump, text_fragment)
    every, statements = parse_map(map_path)
    secs = every.select { |s| s.name.start_with?('.text') && s.size.positive? }
                .each_with_index.sort_by { |s, i| [s.addr, i] }.map(&:first)
    starts = secs.map(&:addr)
    counts = secs.map(&:name).tally

    unit = lambda do |addr|
      i = (starts.bsearch_index { |a| a > addr } || starts.size) - 1
      i if i >= 0 && addr < secs[i].addr + [secs[i].size, 1].max
    end

    elf = WioElf.new(elf_path)
    syms = symbols(elf)
    words = words(elf)
    # The words are the only way an address is stored unless the code builds one with movw/movt.
    branches, veneer_words, movt = branches(elf_path, objdump)
    veneer_words.each { |w| words[w] -= 1 }
    veneers = veneer_words.size
    # A call names its target by one of the target's symbols; through a veneer the name is the veneer's. A direct
    # call to an address with several names may use any, so it counts as its own name (an upper bound on veneers).
    callers = {} # [unit, name] -> {caller unit => sites}
    calls = {} # caller unit -> keys
    branches.each do |site, target, name, via|
      cu = unit.call(site)
      tu = unit.call(target)
      next if cu.nil? || tu.nil? || cu == tu

      name = [:direct, cu] if !via && syms.fetch(target, []).size > 1
      key = [tu, name]
      (callers[key] ||= Hash.new(0))[cu] += 1
      (calls[cu] ||= []) << key unless calls[cu]&.include?(key)
    end
    keys_of = {}
    callers.each_key { |key| (keys_of[key[0]] ||= []) << key }
    group = secs.map(&:group)
    orig = group.dup

    veneer_bytes = lambda do |key|
      here = region(group[key[0]])
      out = { 'I' => 0, 'Q' => 0 }
      callers[key].keys.map { |c| group[c] }.uniq.each { |g| out[region(g)] += VENEER if region(g) != here }
      out
    end

    local = lambda do |u|
      t = { 'I' => 0, 'Q' => 0 }
      t[region(group[u])] += secs[u].size
      (keys_of.fetch(u, []) + calls.fetch(u, [])).each do |key|
        veneer_bytes.call(key).each { |r, n| t[r] += n }
      end
      t
    end

    delta = lambda do |u|
      b = local.call(u)
      o = group[u]
      group[u] = o == 'Q' ? 'T' : 'Q'
      a = local.call(u)
      group[u] = o
      [a['I'] - b['I'], a['Q'] - b['Q']]
    end

    globs = qspi_globs(text_fragment)

    movable = lambda do |u|
      s = secs[u]
      next false if group[u] != orig[u] || counts[s.name] != 1 || !s.name.start_with?('.text.')
      next true if group[u] == 'Q'

      !movt && group[u] == 'T' && !s.stmt.nil? && s.stmt >= 2 && LIBMRUBY.match?(s.file) &&
        keys_of.key?(u) && words[s.addr | 1].zero? && goes_to_qspi?(s, globs) &&
        keys_of[u].all? { |key| callers[key].each_key.all? { |c| group[c] == 'Q' } }
    end

    score = lambda do |u|
      di, dq = delta.call(u)
      v = di + (QSPI_WEIGHT * dq)
      if group[u] == 'Q'
        v if di.negative? && v.negative?
      elsif di <= 0 && dq <= 0 && (di != 0 || dq != 0)
        v
      end
    end

    total = lambda do
      callers.sum do |key, cs|
        here = region(group[key[0]])
        cs.keys.map { |c| group[c] }.uniq.count { |g| region(g) != here }
      end
    end

    result = Plan.new
    result.before = total.call
    heap = Heap.new(secs.each_index.filter_map { |u| (v = score.call(u)) && [v, u] if movable.call(u) })
    until heap.empty?
      v, u = heap.pop
      next unless movable.call(u)

      nv = score.call(u)
      next if nv.nil?

      if nv > v
        heap.push([nv, u])
        next
      end
      group[u] = group[u] == 'Q' ? 'T' : 'Q'
      near = calls.fetch(u, []).map { |key| key[0] }
      (keys_of.fetch(u, []) + calls.fetch(u, [])).each { |key| near.concat(callers[key].keys) }
      near.uniq.each do |n|
        next unless movable.call(n)

        x = score.call(n)
        heap.push([x, n]) unless x.nil?
      end
    end
    result.after = total.call
    result.sections = every
    result.statements = statements
    result.veneers = veneers
    result.up = secs.each_index.select { |u| orig[u] == 'Q' && group[u] != 'Q' }.map { |u| secs[u] }
    result.down = secs.each_index.select { |u| orig[u] != 'Q' && group[u] == 'Q' }.map { |u| secs[u] }
    (result.up + result.down).each { |s| s.syms = syms.fetch(s.addr & ~1, []).sort }
    result
  end

  # qspi_xip_internal.ld with each statement that matches a `down` section spelled out as the sections it took in the
  # first link, less those, and the `up` sections pinned after it.
  def internal_fragment(fragment, plan)
    lines = File.read(fragment).split("\n").reject { |ln| ln.strip.empty? }
    # The first two statements of .text are .sketch_boot's and .isr_vector's; the fragment's lines follow.
    if plan.statements != lines.size + 2
      abort "veneer_place: the map has #{plan.statements} statements in .text, #{fragment} has #{lines.size} lines"
    end
    down = plan.down.map(&:name).uniq
    took = {}
    plan.sections.each { |s| (took[s.stmt - 2] ||= []) << s.name if !s.stmt.nil? && s.stmt >= 2 }
    out = []
    lines.each_with_index do |line, i|
      names = took.fetch(i, [])
      # A later statement whose globs match a `down` section would take it once the earlier one no longer does.
      m = /\A\S+\((.*)\)\z/.match(line.strip)
      pats = m ? m[1].split : []
      if down.any? { |n| pats.any? { |g| File.fnmatch(g, n, FNM) } }
        kept = names.reject { |n| down.include?(n) }
        out << "*(#{kept.join(' ')})" unless kept.empty?
      else
        out << line
      end
    end
    out += plan.up.map { |s| "*(#{s.name})" }
    "#{out.join("\n")}\n"
  end

  # Each moved function landed where the plan put it.
  def verify(elf_path, plan)
    by_name = {}
    symbols(WioElf.new(elf_path)).each { |addr, names| names.each { |n| (by_name[n] ||= []) << addr } }
    bad = [[false, plan.up], [true, plan.down]].flat_map do |want_q, moved|
      moved.select do |s|
        addrs = s.syms.flat_map { |n| by_name.fetch(n, []) }
        addrs.empty? || addrs.any? { |a| (a >= QSPI_START) != want_q }
      end.map(&:name)
    end
    abort "veneer_place: #{bad.size} moved sections did not land as planned: #{bad.first(5)}" unless bad.empty?
  end
end
