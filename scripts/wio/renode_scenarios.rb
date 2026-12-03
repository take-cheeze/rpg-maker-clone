# frozen_string_literal: true

# RENODE_SCENARIOS: the device scenarios (scenario files for /rpg2k/wio_scenario.txt, run on a real board) as
# regression runs on Renode. Each one plays the same map or battle through scripts/wio/renode_game.bash on the
# real board's layout (see its --board real), with the --expect lines the board's log shows for it.
#
#   ruby scripts/wio/renode_scenarios.rb ELF GAME_DIR [--seconds N] [--only NAME] [--log DIR]
#
# ELF is firmware/wio_renode_game/firmware.elf from `pio run -e wio_renode_game`; GAME_DIR is a game folder (Nepheshel
# for the device numbers). Not every device scenario has an emulated form: `shot N` needs the LCD (Renode has no LCD
# output) and `mute` needs the buzzer (no audio in Renode), so they are not run here; the board runs them.
require 'open3'
require 'optparse'
require 'fileutils'
require 'etc'

# The device scenario, as the Renode config and the expectations the board's log gave for it.
SCENARIOS = [
  { name: 'map371', config: 'preview_map=371;frames=1800;new_game=1',
    expects: ['\\[RPG2k-MAP\\] map=371'] },
  { name: 'map372', config: 'preview_map=372;frames=1800;new_game=1',
    expects: ['\\[RPG2k-MAP\\] map=372'] },
  { name: 'map526', config: 'preview_map=526;frames=1800;new_game=1',
    expects: ['\\[RPG2k-MAP\\] map=526'] },
  # An event starts the battle on map entry (touch-triggered Enemy Encounter), no input: the map's own battle path.
  { name: 'event_battle3', config: 'preview_map=3;frames=300;new_game=1',
    expects: ['\\[RPG2k-ENCOUNTER\\] troop=1'] },
  { name: 'battle1', config: 'preview_map=371;battle_troop=1;battle_play=0;frames=1200;new_game=1',
    expects: ['\\[RPG2k-MAP\\] map=371', '\\[RPG2k-BATTLE\\] troop=1'] }
].freeze

# Virtual seconds per run: the game ends at its frame count (about 20 frames a virtual second), and renode_game.bash
# runs the whole budget regardless, so a budget well past that is wasted wall time.
options = { seconds: 120, only: nil, log: nil, jobs: Etc.sysconf(Etc::SC_NPROCESSORS_ONLN) }
OptionParser.new do |o|
  o.banner = 'usage: renode_scenarios.rb ELF GAME_DIR [--seconds N] [--only NAME] [--log DIR] [--jobs N]'
  o.on('--seconds N', Integer, 'virtual seconds per run (default 120)') { |v| options[:seconds] = v }
  o.on('--only NAME') { |v| options[:only] = v }
  o.on('--log DIR') { |v| options[:log] = v }
  o.on('--jobs N', Integer, 'scenarios run at once (default: the online CPU count)') { |v| options[:jobs] = v }
end.parse!
abort 'usage: renode_scenarios.rb ELF GAME_DIR [...]' unless ARGV.size == 2
elf, game = ARGV
abort "no such ELF: #{elf}" unless File.file?(elf)
abort "no such game folder: #{game}" unless File.directory?(game)

script = File.join(__dir__, 'renode_game.bash')
chosen = SCENARIOS.select { |s| options[:only].nil? || s[:name] == options[:only] }
# Each run has its own work directory (renode_game.bash mktemp's it), so the runs share nothing but the CPUs.
results = {}
queue = Queue.new
chosen.each { |s| queue << s }
workers = Array.new([options[:jobs], chosen.size].min) do
  Thread.new do
    until queue.empty?
      s = queue.pop(true) rescue break
      args = [script, elf, game, '--board', 'real', '--sd', 'pack', '--config', s[:config], '--seconds', options[:seconds].to_s]
      s[:expects].each { |e| args += ['--expect', e] }
      if options[:log]
        FileUtils.mkdir_p(options[:log])
        args += ['--log', File.join(options[:log], "#{s[:name]}.log")]
      end
      out, status = Open3.capture2e(*args)
      results[s[:name]] = [status.success?, out]
    end
  end
end
workers.each(&:join)

failed = []
chosen.each do |s|
  ok, out = results.fetch(s[:name])
  failed << s[:name] unless ok
  puts format('%-8s %s', s[:name], ok ? 'pass' : 'FAIL')
  puts out.lines.last(3).join.gsub(/^/, '  ') unless ok
end
abort "failed: #{failed.join(', ')}" unless failed.empty?
