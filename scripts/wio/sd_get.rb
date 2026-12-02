# frozen_string_literal: true

# SD_GET: download a file from a Wio Terminal's microSD card. The card loader (app/wio/src/sd_upload_main.cxx)
# answers GET; flash that firmware first (wio_flash.rb, or `pio run -e wio_sd_upload -t upload`).
#
#   ruby scripts/wio/sd_get.rb [--port /dev/ttyACM0] /rpg2k/shot_300.bmp OUT_PATH
require 'optparse'
require_relative 'wio_serial'

port = '/dev/ttyACM0'
OptionParser.new do |o|
  o.banner = 'usage: sd_get.rb [--port PATH] REMOTE LOCAL'
  o.on('--port PATH') { |p| port = p }
end.parse!
abort 'usage: sd_get.rb [--port PATH] REMOTE LOCAL' unless ARGV.size == 2
remote, local = ARGV

ser = WioSerial.new(port)
begin
  sleep 0.5
  ser.write("GET #{remote}\n")
  head = ser.readline(10).to_s.strip
  abort "card loader: #{head.empty? ? 'no answer' : head}" unless head.start_with?('OK ')

  size = Integer(head[3..])
  data = ser.read_exact(size, 10) or abort "timed out before #{size} bytes"
  File.binwrite(local, data)
  puts "saved #{size} bytes to #{local}"
ensure
  ser.close
end
