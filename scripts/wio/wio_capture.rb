# frozen_string_literal: true

# WIO_CAPTURE: copies the Wio's serial output to a file for SECONDS, reopening the port whenever it drops (a reset,
# a USB re-enumeration). Stop any other reader of the port first: two readers split the bytes.
#
#   ruby scripts/wio/wio_capture.rb LOG SECONDS
require_relative 'wio_serial'

abort 'usage: wio_capture.rb LOG SECONDS' unless ARGV.size == 2
log, seconds = ARGV[0], Float(ARGV[1])
out = File.open(log, 'ab')
out.sync = true
deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
  begin
    ser = WioSerial.new
    while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      bytes = ser.read_some(4096, 0.2)
      out.write(bytes) if bytes
    end
    ser.close
  rescue SystemCallError, RuntimeError
    sleep 0.01
  end
end
out.close
