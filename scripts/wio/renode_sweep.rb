# frozen_string_literal: true

# RENODE_SWEEP: plays many maps of a game on the Wio's real board layout (scripts/wio/renode_game.bash --board real) and
# reports, per map, the heap peak, the least room left and any out-of-memory or error.
#
#   ruby scripts/wio/renode_sweep.rb ELF GAME_DIR [--maps 1,5,10-20 | --all | --sample N] [--frames N] [--menu]
#                                    [--keys 'F:KEY,..'] [--jobs N] [--out DIR] [--resume]
#
# ELF is firmware/wio_renode_game/firmware.elf. A map costs about 20 s of wall time, mostly Renode's and the game's own
# start-up, because --fast-flash (the QSPI flash erases in no virtual time) and a few frames are enough: the heap's
# high-water mark is set while the map loads and its first frames draw. The SD card image is built once and copied per run.
#   peak   the heap's high-water mark (sbrk) in bytes
#   free   the least room a later allocation has over the probes: the gap between the heap's top and the stack plus the
#          heap's free blocks, less the stack's deepest use and its reserve (the stack that is still to come)
#   --menu opens the menu from the map and each of its screens (MENU_KEYS), the probes then see the screens' heaps
# A map is LOW with under --low bytes (default 10240) free, OOM when the firmware ran out of memory, ERR on any other
# stop, a missing [RPG2k-MAP] line or an uncaught exception, NOMENU when --menu never reached the menu scene (an event
# held the map).
require 'etc'
require 'fileutils'
require 'open3'
require 'optparse'

# The menu's rows are Item, Skill, Equipment, Save, End Game (RPG2000's default). Each is opened from the map with B, DOWN
# to the row, C (Skill and Equipment ask for an actor first: another C) and left with B to the menu and B to the map, so
# a screen that opened or did not leaves the next one on the map. The keys are 30 frames apart: a screen takes a few
# frames to build. A map an event holds at its start needs --menu-start later than the first frames.
def menu_keys(start, only = nil)
  seq = []
  f = start
  tap = lambda do |key|
    seq << "#{f}:#{key}"
    f += 30
  end
  [[0, 0], [1, 1], [2, 1], [3, 0]].each_with_index do |(down, actor), row|
    next if only && row != only

    tap.call('B')
    down.times { tap.call('DOWN') }
    tap.call('C')
    actor.times { tap.call('C') }
    tap.call('B')
    tap.call('B')
  end
  [seq.join(','), f + 30]
end

# The map files' tile area and event count, from Map####.lmu's chunks (2 width, 3 height, 81 events; 20x15 and none when
# absent).
def ber(s, pos)
  v = 0
  loop do
    b = s.getbyte(pos) or return [0, pos]
    pos += 1
    v = (v << 7) | (b & 0x7f)
    return [v, pos] if b < 0x80
  end
end

def map_size(path)
  s = File.binread(path)
  n, pos = ber(s, 0)
  pos += n
  h = {}
  while pos < s.bytesize
    id, pos = ber(s, pos)
    break if id.zero?

    len, pos = ber(s, pos)
    h[id] = s.byteslice(pos, len)
    pos += len
  end
  g = ->(k, d) { h[k] ? ber(h[k], 0).first : d }
  [g.call(2, 20) * g.call(3, 15), h[81] ? ber(h[81], 0).first : 0]
end

options = { frames: 30, jobs: [Etc.sysconf(Etc::SC_NPROCESSORS_ONLN) / 2, 12].min, out: nil, low: 10_240, maps: nil,
            sample: nil, menu: false, menu_start: 30, menu_row: nil, skip: 0, extra: nil, keys: nil, resume: false, seconds: 300 }
OptionParser.new do |o|
  o.banner = 'usage: renode_sweep.rb ELF GAME_DIR [options]'
  o.on('--maps LIST') { |v| options[:maps] = v }
  o.on('--all') { options[:maps] = 'all' }
  o.on('--sample N', Integer, 'N maps: the biggest by tile area and events first, the rest evenly spread') { |v| options[:sample] = v }
  o.on('--frames N', Integer, 'frames to play (default 30)') { |v| options[:frames] = v }
  o.on('--menu') { options[:menu] = true }
  o.on('--menu-row N', Integer, 'with --menu: only row N (0 Item, 1 Skill, 2 Equipment, 3 Save), from a fresh boot') { |v| options[:menu_row] = v }
  o.on('--skip-events N', Integer, 'with --menu: tap C every 15 frames up to frame N first (messages an event shows), menu from N') { |v| options[:skip] = v }
  o.on('--menu-start N', Integer, 'first menu key at this frame (default 30)') { |v| options[:menu_start] = v }
  o.on('--keys KEYS') { |v| options[:keys] = v }
  o.on('--config-extra K=V;..', 'more of the run config, e.g. release_map_view=0') { |v| options[:extra] = v }
  o.on('--jobs N', Integer) { |v| options[:jobs] = v }
  o.on('--out DIR') { |v| options[:out] = v }
  o.on('--low N', Integer, 'LOW under N bytes free (default 10240)') { |v| options[:low] = v }
  o.on('--seconds N', Integer, 'virtual seconds per run, an upper bound (default 300)') { |v| options[:seconds] = v }
  o.on('--resume', 'keep the logs of finished maps') { options[:resume] = true }
end.parse!
abort 'usage: renode_sweep.rb ELF GAME_DIR [options]' unless ARGV.size == 2
elf, game = ARGV.map { |p| File.expand_path(p) }
abort "no such ELF: #{elf}" unless File.file?(elf)
abort "no such game folder: #{game}" unless File.directory?(game)

all = Dir.children(game).filter_map { |f| f[/\AMap(\d+)\.lmu\z/i, 1]&.to_i }.sort
ids = case options[:maps]
      when nil, 'all' then all
      else
        options[:maps].split(',').flat_map do |part|
          a, b = part.split('-').map(&:to_i)
          (a..(b || a)).to_a
        end
      end
if options[:sample] && options[:maps].nil?
  sized = all.map { |i| [i, *map_size(File.join(game, format('Map%04d.lmu', i)))] }
  big = sized.sort_by { |_, area, ev| [-area, -ev] }.first(options[:sample] / 2).map(&:first)
  busy = sized.sort_by { |_, area, ev| [-ev, -area] }.first(options[:sample] / 4).map(&:first)
  rest = (all - big - busy)
  step = rest.size.to_f / [options[:sample] - big.size - busy.size, 1].max
  ids = (big + busy + Array.new([options[:sample] - big.size - busy.size, 0].max) { |k| rest[(k * step).floor] }).uniq.sort
elsif options[:maps].nil?
  ids = all
end
ids &= all
abort 'no maps' if ids.empty?

out = File.expand_path(options[:out] || 'renode_sweep_out')
FileUtils.mkdir_p(out)
if options[:menu]
  keys, min_frames = menu_keys([options[:menu_start], options[:skip]].max, options[:menu_row])
  keys = "#{(15..options[:skip] - 15).step(15).map { |f| "#{f}:C" }.join(',')},#{keys}" if options[:skip] > 15
else
  keys = options[:keys]
  min_frames = 0
end
frames = [options[:frames], min_frames].max
card = File.join(out, 'card.img')
unless File.file?(card)
  _, st = Open3.capture2e(File.join(__dir__, 'renode_card.bash'), game, card, 'pack')
  abort 'renode_card.bash failed' unless st.success?
end

script = File.join(__dir__, 'renode_game.bash')
# One map's run: its log, the wall seconds and the exit status.
run = lambda do |id|
  log = File.join(out, format('map%04d.log', id))
  return [id, 0.0, true] if options[:resume] && File.size?(log)

  mine = File.join(out, format('card%04d.img', id))
  FileUtils.cp(card, mine)
  config = "preview_map=#{id};frames=#{frames};new_game=1"
  config += ";keys=#{keys}" if keys
  config += ";#{options[:extra]}" if options[:extra]
  t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  args = [script, elf, game, '--board', 'real', '--sd', 'pack', '--card', mine, '--fast-flash', '--config', config,
          '--seconds', options[:seconds].to_s, '--step', '1', '--log', log]
  _, st = Open3.capture2e(*args)
  FileUtils.rm_f(mine)
  [id, Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0, st.success?]
end

queue = Queue.new
ids.each { |i| queue << i }
done = Queue.new
workers = Array.new([options[:jobs], ids.size].min) do
  Thread.new do
    loop do
      i = begin
        queue.pop(true)
      rescue ThreadError
        break
      end
      done << run.call(i)
    end
  end
end
walls = {}
ids.size.times do
  id, wall, = done.pop
  walls[id] = wall
  warn format('map %d done (%.0f s), %d of %d', id, wall, walls.size, ids.size)
end
workers.each(&:join)

# The log's probes. free is sp_gap plus malloc's free blocks (the heap's own holes) less what the stack still needs: its
# deepest use so far and the reserve wio_sbrk keeps for it (STACK_RESERVE).
Row = Struct.new(:id, :area, :events, :peak, :free, :stack, :scene_peaks, :status, :notes, :wall)
rows = ids.map do |id|
  text = File.read(File.join(out, format('map%04d.log', id)), mode: 'rb').force_encoding('UTF-8').scrub
  reserve = text[/\(reserve (\d+)\)/, 1].to_i
  probes = text.lines.filter_map do |l|
    m = l.match(/\AP (\S+) f=(\d+) sbrk=(\d+) inuse=(\d+) free=(\d+) sp_gap=(\d+) stack_max=(\d+)/) or next
    { phase: m[1], sbrk: m[3].to_i, free: m[5].to_i + m[6].to_i - m[7].to_i - reserve, stack: m[7].to_i }
  end
  notes = []
  status = 'ok'
  status = 'ERR' unless text.include?('RESULT 0x6A6E00D0')
  status = 'ERR' unless text.match?(/\[RPG2k-MAP\] map=#{id}\b/)
  oom = text.match?(/OOM operator new|=== NOMEMORY|NoMemoryError|failed to allocate|RESULT 0x6A6EBAD5/)
  status = 'OOM' if oom
  status = 'NOMENU' if status == 'ok' && options[:menu] && !text.include?('Scene::Menu')
  notes << 'heap growth refused' if text.include?('[Wio] heap:')
  text.each_line do |l|
    notes << l.strip[0, 100] if l.match?(/=== |STOP frame|Error|exception|RESULT 0x6A6EBAD/) && !l.include?('RESULT 0x6A6E00D0')
  end
  peak = probes.map { |p| p[:sbrk] }.max.to_i
  free = probes.map { |p| p[:free] }.min.to_i
  status = 'LOW' if status == 'ok' && free < options[:low]
  scenes = probes.select { |p| p[:phase].start_with?('scene:') }.map { |p| [p[:phase].sub('scene:RPG2k::Scene::', ''), p[:sbrk]] }
  area, ev = map_size(File.join(game, format('Map%04d.lmu', id)))
  Row.new(id, area, ev, peak, free, probes.map { |p| p[:stack] }.max.to_i, scenes, status, notes.uniq.first(3), walls[id])
end

File.open(File.join(out, 'summary.tsv'), 'w') do |f|
  f.puts %w[map tiles events peak_bytes min_free_bytes stack_max status wall_s scenes notes].join("\t")
  rows.each do |r|
    f.puts [r.id, r.area, r.events, r.peak, r.free, r.stack, r.status, r.wall.round,
            r.scene_peaks.map { |n, b| "#{n}=#{b}" }.join(' '), r.notes.join(' | ')].join("\t")
  end
end
puts format('%-5s %7s %6s %9s %9s %7s %-4s %s', 'map', 'tiles', 'events', 'peak', 'min_free', 'stack', 'stat', 'notes')
rows.sort_by { |r| -r.peak }.each do |r|
  puts format('%-5d %7d %6d %9d %9d %7d %-4s %s', r.id, r.area, r.events, r.peak, r.free, r.stack, r.status,
              r.notes.join(' | '))
end
if options[:menu]
  puts "\nheap (sbrk) when each scene opened:"
  rows.each { |r| puts "#{r.id}: #{r.scene_peaks.map { |n, b| "#{n}=#{b}" }.join(' ')}" }
end
bad = rows.reject { |r| r.status == 'ok' }
puts "#{rows.size} maps, #{bad.size} not ok (#{bad.group_by(&:status).map { |s, v| "#{s} #{v.size}" }.join(', ')})"
puts "LOW/OOM/ERR maps: #{bad.map(&:id).join(' ')}" unless bad.empty?
exit(bad.empty? ? 0 : 1)
