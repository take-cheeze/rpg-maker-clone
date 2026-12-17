#!/usr/bin/env ruby
# frozen_string_literal: true

# Push files onto a Wio Terminal's microSD card over USB-CDC serial.
#
# Talks to the `wio_sd_upload` PlatformIO environment (app/wio/src/sd_upload_main.cxx), a throwaway firmware that
# receives files over Serial and writes them to SD, for a dev machine with a board but no card reader. Flash that
# environment first (`pio run -e wio_sd_upload -t upload`), run this, then reflash the real firmware (`wio`).
#
# Usage:
#   scripts/wio/sd_upload.rb [--port /dev/ttyACM0] [--baud 115200] LOCAL:REMOTE [LOCAL:REMOTE ...]
#
# LOCAL is a file or a directory; a directory is copied whole, its contents going under REMOTE. Names may be Japanese
# (UTF-8). Missing directories on the card are made.
#
# Example (a game for the `wio` firmware):
#   scripts/wio/sd_upload.rb GAME_DIR:/rpg2k .pio/build/wio/firmware_qspi.bin:/qspi.bin
require 'optparse'
require_relative '../serial/tty_port'
require_relative 'wio_serial'

CHUNK = 4096 # the loader's receive buffer (sd_upload_main.cxx)

def read_line(ser, timeout = 60)
  line = ser.readline(timeout) or raise "timed out waiting for a reply, got #{ser.pending.inspect}"
  line.force_encoding(Encoding::UTF_8).scrub.strip
end

def put_file(ser, local_path, remote_path)
  data = File.binread(local_path)

  ser.write("PUT #{data.bytesize} #{remote_path}\n".b)
  reply = read_line(ser)
  raise "PUT #{remote_path} rejected: #{reply}" unless reply == 'OK'

  # One chunk at a time, each acknowledged: the board's receive buffer is small and the card can stall for seconds.
  off = 0
  while off < data.bytesize
    n = [CHUNK, data.bytesize - off].min
    # A short transfer ending on a 64-byte USB packet boundary can stall on the board; the loader expects it one byte
    # short (sd_upload_main.cxx).
    n -= 1 if n < CHUNK && (n % 64).zero?
    ser.write(data.byteslice(off, n))
    reply = read_line(ser)
    raise "PUT #{remote_path} failed at byte #{off}: #{reply}" unless reply == '+'

    off += n
  end

  reply = read_line(ser)
  raise "PUT #{remote_path} failed: #{reply}" unless reply.start_with?('DONE')

  written = Integer(reply.split[1], 10)
  raise "PUT #{remote_path}: wrote #{written} of #{data.bytesize} bytes" unless written == data.bytesize

  written
end

# (local file, remote path) pairs; a directory yields every file under it, each directory's files before its
# subdirectories, both sorted. Symlinked directories are not followed.
def expand(local, remote)
  return [[local, remote]] unless File.directory?(local)

  base = remote.sub(%r{/+\z}, '')
  children = Dir.children(local).sort
  dirs, files = children.partition { |n| File.directory?(File.join(local, n)) }
  files.map { |n| [File.join(local, n), "#{base}/#{n}"] } +
    dirs.reject { |n| File.symlink?(File.join(local, n)) }.flat_map { |n| expand(File.join(local, n), "#{base}/#{n}") }
end

port = WioSerial.port
baud = 115_200
parser = OptionParser.new do |o|
  o.banner = 'usage: sd_upload.rb [--port PORT] [--baud BAUD] LOCAL:REMOTE [LOCAL:REMOTE ...]'
  o.on('--port PORT') { |v| port = v }
  o.on('--baud BAUD', Integer) { |v| baud = v }
end
parser.parse!
usage_error = lambda do |message|
  warn parser.banner
  warn "sd_upload.rb: error: #{message}"
  exit 2
end
usage_error.call('the following arguments are required: LOCAL:REMOTE') if ARGV.empty?

pairs = ARGV.flat_map do |spec|
  sep = spec.rindex(':')
  local = sep && spec[0...sep]
  remote = sep && spec[(sep + 1)..]
  usage_error.call("expected LOCAL:/REMOTE, got #{spec.inspect}") if !sep || local.empty? || !remote.start_with?('/')
  usage_error.call("no such file or directory: #{local}") unless File.exist?(local)
  expand(local, remote)
end

total = pairs.sum { |local, _| File.size(local) }
ser = TtyPort.new(port, baud: baud)
begin
  # End any half-sent command a failed run left behind, then drop its replies.
  ser.write("\n")
  sleep 0.3
  ser.iflush
  ser.write("PING\n")
  reply = read_line(ser)
  abort "board did not report a usable SD card: #{reply.inspect}" unless reply == 'PONG SD_OK'

  done = 0
  start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  pairs.each.with_index(1) do |(local, remote), i|
    done += put_file(ser, local, remote)
    rate = done / [Process.clock_gettime(Process::CLOCK_MONOTONIC) - start, 1e-3].max / 1024
    puts format('[%<i>d/%<n>d] %<pct>d%% %<rate>.0f KB/s  %<remote>s',
                i: i, n: pairs.size, pct: done * 100 / [total, 1].max, rate: rate, remote: remote)
    $stdout.flush
  end
ensure
  ser.close
end
