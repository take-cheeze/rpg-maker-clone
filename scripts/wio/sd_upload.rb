# frozen_string_literal: true

# SD_UPLOAD: pushes files onto a Wio Terminal's microSD card over USB-CDC serial. Talks to the `wio_sd_upload`
# PlatformIO environment (app/wio/src/sd_upload_main.cxx), a throwaway firmware whose only job is to receive files
# and write them to the card. Flash that first (wio_flash.rb, or `pio run -e wio_sd_upload -t upload`), run this,
# then reflash the firmware you want running.
#
#   ruby scripts/wio/sd_upload.rb [--port /dev/ttyACM0] LOCAL:REMOTE [LOCAL:REMOTE ...]
#
# LOCAL is a file or a directory; a directory is copied whole, its contents going under REMOTE. Names may be
# Japanese (UTF-8). Missing directories on the card are made. Example:
#   ruby scripts/wio/sd_upload.rb GAME_DIR:/rpg2k .pio/build/wio/firmware_qspi.bin:/qspi.bin
require 'optparse'
require 'find'
require_relative 'wio_serial'

CHUNK = 4096 # the loader's receive buffer (sd_upload_main.cxx)
REPLY_TIMEOUT = 60

def read_reply(ser)
  ser.readline(REPLY_TIMEOUT) or raise 'timed out waiting for a reply'
end

def put_file(ser, local, remote)
  data = File.binread(local)
  ser.write("PUT #{data.bytesize} #{remote}\n")
  reply = read_reply(ser)
  raise "PUT #{remote} rejected: #{reply}" unless reply == 'OK'

  # one chunk at a time, each acknowledged: the board's receive buffer is small and the card can stall for seconds
  off = 0
  while off < data.bytesize
    n = [CHUNK, data.bytesize - off].min
    # a short transfer ending on a 64-byte USB packet boundary can stall on the board; the loader expects it one
    # byte short (sd_upload_main.cxx)
    n -= 1 if n < CHUNK && (n % 64).zero?
    ser.write(data.byteslice(off, n))
    reply = read_reply(ser)
    raise "PUT #{remote} failed at byte #{off}: #{reply}" unless reply == '+'

    off += n
  end

  reply = read_reply(ser)
  raise "PUT #{remote} failed: #{reply}" unless reply.start_with?('DONE')

  written = Integer(reply.split[1])
  raise "PUT #{remote}: wrote #{written} of #{data.bytesize} bytes" unless written == data.bytesize

  written
end

# (local file, remote path) pairs; a directory yields every file under it, sorted as the Python tool sorted them.
def expand(local, remote)
  return [[local, remote]] unless File.directory?(local)

  base_remote = remote.chomp('/')
  files = []
  Find.find(local) do |path|
    files << path if File.file?(path)
  end
  files.sort.map do |path|
    rel = path.delete_prefix("#{local.chomp('/')}/")
    [path, "#{base_remote}/#{rel}"]
  end
end

port = '/dev/ttyACM0'
OptionParser.new do |o|
  o.banner = 'usage: sd_upload.rb [--port PATH] LOCAL:REMOTE [LOCAL:REMOTE ...]'
  o.on('--port PATH') { |p| port = p }
end.parse!
abort 'usage: sd_upload.rb [--port PATH] LOCAL:REMOTE ...' if ARGV.empty?

pairs = ARGV.flat_map do |spec|
  local, sep, remote = spec.rpartition(':')
  abort "expected LOCAL:/REMOTE, got #{spec.inspect}" unless sep.size.positive? && !local.empty? && remote.start_with?('/')
  abort "no such file or directory: #{local}" unless File.exist?(local)

  expand(local, remote)
end
total = pairs.sum { |local, _| File.size(local) }

ser = WioSerial.new(port)
begin
  # end any half-sent command a failed run left behind
  ser.write("\n")
  sleep 0.3
  ser.write("PING\n")
  reply = ser.readline(REPLY_TIMEOUT).to_s
  abort "board did not report a usable SD card: #{reply.inspect}" unless reply == 'PONG SD_OK'

  done = 0
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  pairs.each_with_index do |(local, remote), i|
    done += put_file(ser, local, remote)
    elapsed = [Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, 0.001].max
    puts format('[%d/%d] %d%% %.0f KB/s  %s', i + 1, pairs.size, done * 100 / [total, 1].max,
                done / elapsed / 1024, remote)
    $stdout.flush
  end
ensure
  ser.close
end
