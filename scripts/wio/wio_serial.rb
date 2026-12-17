# frozen_string_literal: true

# WIO_SERIAL: the Wio Terminal's USB-CDC port for the device scripts (wio_capture.rb, sd_get.rb,
# device_run.rb). Stdlib only: the port is put in raw 8N1 with stty, then read and written as a file.
# Any read that waits longer than its timeout returns nil, so a silent board never hangs a script.
class WioSerial
  # WIO_PORT, else the Wio Terminal's own /dev/serial/by-id entry (another board's CDC port can take ttyACM0 and
  # move the Wio to ttyACM1), else /dev/ttyACM0.
  def self.port
    return ENV['WIO_PORT'] if ENV['WIO_PORT']

    found = Dir['/dev/serial/by-id/usb-Seeed_Seeed_Wio_Terminal*'].first
    found ? File.realpath(found) : '/dev/ttyACM0'
  end

  def initialize(path = WioSerial.port, baud: 115_200)
    raise "stty could not set #{path}" unless system('stty', '-F', path, baud.to_s, 'raw', '-echo')

    @io = File.open(path, 'r+b')
    @io.sync = true
  end

  def close
    @io.close
  end

  def write(bytes)
    @io.write(bytes)
  end

  # One line without its newline, or nil after `timeout` seconds of silence.
  def readline(timeout)
    line = +''.b
    deadline = now + timeout
    loop do
      byte = read_some(1, deadline - now) or return nil
      return line if byte == "\n"

      line << byte
    end
  end

  # Exactly `size` bytes, or nil if the board goes quiet first.
  def read_exact(size, timeout)
    data = +''.b
    deadline = now + timeout
    while data.bytesize < size
      chunk = read_some(size - data.bytesize, deadline - now) or return nil
      data << chunk
    end
    data
  end

  # Reads up to `max` bytes that are ready within `wait` seconds, or nil.
  def read_some(max, wait)
    return nil if wait <= 0
    return nil unless IO.select([@io], nil, nil, wait)

    @io.readpartial(max)
  rescue EOFError
    nil
  end

  private

  def now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
