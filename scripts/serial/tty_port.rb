# frozen_string_literal: true

require 'io/console'

# A serial port for the board uploaders, with the stdlib only. stty configures the descriptor this object holds
# (stty on stdin, so it works on Linux and macOS), which keeps the port open the whole time: a separate open and
# close by `stty -F` would pulse DTR, and that resets a K210. Settings: raw 8N1, no flow control, CLOCAL (so neither
# open nor a dropped carrier blocks).
class TtyPort
  def initialize(path, baud: nil)
    @io = File.new(path, File::RDWR | File::NOCTTY | File::NONBLOCK)
    @io.binmode
    @io.sync = true
    args = [*(baud && baud.to_s), 'raw', '-echo', '-echoe', '-echok', '-echoctl', '-echoke', '-iexten', '-onlcr',
            'cs8', '-parenb', '-cstopb', '-crtscts', 'clocal', 'cread']
    raise "stty could not set #{path}" unless system('stty', *args, in: @io)

    @pending = +''.b
  end

  def close
    @io.close
  end

  def write(bytes)
    @io.write(bytes)
  end

  # Drops whatever the board has sent and not yet been read (tcflush TCIFLUSH).
  def iflush
    @pending.clear
    @io.iflush
  end

  # Drops both directions' unsent and unread bytes (tcflush TCIOFLUSH).
  def ioflush
    @pending.clear
    @io.ioflush
  end

  # One line with its "\n", or nil (with the partial line in #pending) after `timeout` seconds.
  def readline(timeout)
    fill_until(timeout) { @pending.include?("\n") } or return nil
    @pending.slice!(0..@pending.index("\n"))
  end

  # Exactly `size` bytes, or nil if the board goes quiet first.
  def read_exact(size, timeout)
    fill_until(timeout) { @pending.bytesize >= size } or return nil
    @pending.slice!(0, size)
  end

  # Waits for `marker` and drops everything up to and including it; false on a timeout.
  def skip_past(marker, timeout)
    fill_until(timeout) { @pending.include?(marker) } or return false
    @pending.slice!(0, @pending.index(marker) + marker.bytesize)
    true
  end

  # Up to `max` bytes ready within `wait` seconds, or nil.
  def read_some(max, wait)
    return @pending.slice!(0, max) unless @pending.empty?

    read_some_raw(wait, max)
  end

  def pending
    @pending.dup
  end

  private

  def fill_until(timeout)
    deadline = now + timeout
    until yield
      chunk = read_some_raw(deadline - now) or return false
      @pending << chunk
    end
    true
  end

  # nil on a timeout or at EOF; "" when select woke up with nothing to read.
  def read_some_raw(wait, max = 4096)
    return nil if wait <= 0 || !IO.select([@io], nil, nil, wait)

    case (data = @io.read_nonblock(max, exception: false))
    when String then data
    when :wait_readable then +''.b
    end
  end

  def now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
