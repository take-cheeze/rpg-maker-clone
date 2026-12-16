# frozen_string_literal: true

# STACK_FLOOR: the call chain that set the heap's ceiling. _sbrk refuses growth past the lowest stack pointer it has been
# called from (minus the reserve, app/wio/src/wio_sbrk.cxx), so the deepest growth fixes the heap's size for the rest of
# the run. This plays one map under Renode with a hook at every _sbrk (scripts/wio/stack_floor_hook.py), and prints the
# live stack at the lowest one: each saved return address with its symbol and its depth below the stack top, so the
# gaps between lines are the frames' sizes. The run is slow (the hook is Python), so keep --seconds small.
#
#   ruby scripts/wio/stack_floor.rb ELF GAME_DIR MAP [--seconds N] [--names WORLD.ir]
# WORLD.ir is BUILD_DIR/mrbbc/world.ir of the build, to name the lowered Ruby methods (scripts/wio/mrbbc_names.rb).
require 'open3'
require 'optparse'
require 'tmpdir'
require_relative 'mrbbc_names'

seconds = 60
ir = nil
OptionParser.new do |o|
  o.on('--seconds N', Integer) { |v| seconds = v }
  o.on('--names IR') { |v| ir = v }
end.parse!
elf, game, map = ARGV
abort 'usage: stack_floor.rb ELF GAME_DIR MAP [--seconds N] [--names WORLD.ir]' unless map

nm = ENV.fetch('ARM_NM', 'arm-none-eabi-nm')
top = 0x20030000
sbrk = IO.popen([nm, elf], &:read)[/^(\h+) \w __wrap__sbrk$/, 1] or abort 'no __wrap__sbrk in the ELF'
Dir.mktmpdir do |dir|
  raw = File.join(dir, 'raw')
  hook = File.join(__dir__, 'stack_floor_hook.py')
  env = { 'RENODE_GAME_RAW' => raw,
          'RENODE_GAME_EXTRA' => "cpu0 AddHook 0x#{sbrk} \"exec(open('#{hook}').read())\"" }
  card = File.join(dir, 'card.img')
  out, st = Open3.capture2e(env, File.join(__dir__, 'renode_game.bash'), elf, game, '--board', 'real', '--sd', 'pack',
                            '--card', card, '--fast-flash', '--config', "preview_map=#{map};frames=30;new_game=1",
                            '--seconds', seconds.to_s, '--step', '1')
  text = File.binread(raw)
  sp = text.scan(/SBRKSP (\h+)/).flatten.last&.to_i(16) or abort "no _sbrk call was seen (#{st.exitstatus}):\n#{out.lines.last(5).join}"
  words = text.scan(/SBRKW ([\h ]+)/).flatten.last.split.map { |h| h.to_i(16) }
  names = ir ? MrbbcNames.names(File.readlines(ir)) : {}
  syms = IO.popen([nm, '-C', '-n', '--defined-only', elf], &:readlines).filter_map do |l|
    a, t, n = l.chomp.split(' ', 3)
    [a.to_i(16), n] if %w[t T w W].include?(t)
  end
  addrs = syms.map(&:first)
  puts format('lowest _sbrk call: sp 0x%08x, %d bytes below the stack top', sp, top - sp)
  words.each_with_index do |w, i|
    next unless w.odd? && (w < 0x80000 || (w >= 0x04000000 && w < 0x06000000))

    j = addrs.bsearch_index { |a| a > w } || addrs.size
    s = syms[j - 1] or next
    next if w - s[0] > 0x4000 || s[1].include?('OUTLINED')

    puts format('%6d  %s+0x%x', top - (sp + i * 4), names[s[1]] || s[1][0, 100], w - s[0])
  end
end
