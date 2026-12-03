# frozen_string_literal: true

# DEVICE_RUN: one unattended run on a Wio Terminal. Flashes the card loader, uploads the QSPI image and a scenario
# file (/rpg2k/wio_scenario.txt, see app/wio/README.md), programs the QSPI flash, flashes the game, captures the
# serial log for SECONDS and prints a summary: scenario lines, scene entries, frame rates and out-of-memory stops.
#
#   ruby scripts/wio/device_run.rb --loader wio_sd_upload.uf2 --qspi-uf2 wio_qspi_flash.uf2 \
#     --qspi firmware_qspi.bin --game firmware.uf2 --scenario SCN.txt --log LOG --seconds 150
require 'optparse'
require 'rbconfig'

options = { seconds: 150 }
OptionParser.new do |o|
  o.banner = 'usage: device_run.rb --loader U --qspi-uf2 U --qspi BIN --game U --scenario TXT --log LOG [--seconds N]'
  o.on('--loader PATH') { |v| options[:loader] = v }
  o.on('--qspi-uf2 PATH') { |v| options[:qspi_uf2] = v }
  o.on('--qspi PATH') { |v| options[:qspi] = v }
  o.on('--game PATH') { |v| options[:game] = v }
  o.on('--scenario PATH') { |v| options[:scenario] = v }
  o.on('--log PATH') { |v| options[:log] = v }
  o.on('--seconds N', Integer) { |v| options[:seconds] = v }
end.parse!
%i[loader qspi_uf2 qspi game scenario log].each do |k|
  abort "device_run.rb: --#{k.to_s.tr('_', '-')} is required" unless options[k]
end

here = __dir__
ruby = RbConfig.ruby
flash = ->(uf2) { system(ruby, File.join(here, 'wio_flash.rb'), uf2) }

ok = false
3.times do
  if flash.call(options[:loader]) &&
     system('python3', File.join(here, 'sd_upload.py'), "#{options[:qspi]}:/qspi.bin", "#{options[:scenario]}:/rpg2k/wio_scenario.txt")
    ok = true
    break
  end
  sleep 8
end
abort 'UPLOAD FAILED' unless ok

abort 'QSPI PROGRAM FAILED' unless flash.call(options[:qspi_uf2])
# The programmer reports DONE on success and FAIL/ERR otherwise; it can take a few minutes.
require_relative 'wio_serial'
ser = WioSerial.new
verified = false
deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 240
while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
  line = ser.readline(5).to_s
  if line.include?('DONE')
    verified = true
    break
  end
  break if line.match?(/FAIL|ERR/)
end
ser.close
abort 'QSPI NOT VERIFIED' unless verified

abort 'GAME FLASH FAILED' unless flash.call(options[:game])
system(ruby, File.join(here, 'wio_capture.rb'), options[:log], options[:seconds].to_s)

scenario = File.read(options[:scenario]).lines.map(&:strip).reject(&:empty?).join('; ')
log = File.readlines(options[:log], chomp: true)
puts "== scenario: #{scenario}"
log.grep(/SCENARIO|STOPPED|RPG2k-MAP|RPG2k-BATTLE/).tally.sort_by { |line, n| [-n, line] }.first(8).each do |line, n|
  puts format('%6d %s', n, line[0, 160])
end
fps = log.grep(/^\[Wio\] 600 frames/).map { |l| Float(l[/\(([\d.]+) fps\)/, 1]) }
puts "fps blocks: #{fps.size}"
puts format('mean %.1f fps, worst %.1f fps', fps.sum / fps.size, fps.min) unless fps.empty?
puts "out-of-memory stops: #{log.count { |l| l.include?('Out of memory') }}"
