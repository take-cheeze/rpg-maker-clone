# frozen_string_literal: true

# Ruby 1.8's green threads, as far as a game's scripts go: the runtime has one thread, so a script's is a Fiber. It gets a
# turn at each Graphics.update of the main program (world_eval.rb), and gives it up when it sleeps, passes, waits for
# another thread or draws a frame. One that never does so is not interrupted, unlike 1.8's. Thread.exit is left out: once a
# program defines a method `exit`, a script's own `exit` no longer reaches the runtime's.
class Thread
  MAIN = Object.new
  @running = []
  @current = nil

  class << self
    def start(*args, &block) = new(*args, &block)
    def fork(*args, &block) = new(*args, &block)
    def main = (@main ||= new(MAIN) {})
    def current = @current || main
    def add(thread) = @running << thread
    def remove(thread) = @running.delete(thread)
    def list = [main] + @running

    def pass
      @current ? Fiber.yield : run_all
      nil
    end

    def stop
      raise ThreadError, "stopping only thread\n\tnote: use sleep to stop forever" unless @current

      @current.__send__(:park, nil)
      nil
    end

    def kill(thread) = thread.kill
    def critical = @critical ? true : false

    def critical=(value)
      @critical = value
    end

    def abort_on_exception = false

    def abort_on_exception=(value)
      value
    end

    # One turn for every thread that is due. Not from inside a thread, whose turn it is already.
    def run_all
      return if @current || @critical || @running.empty?

      @running.dup.each { |thread| run(thread) }
    end

    def run(thread)
      return unless thread.__send__(:due?)

      @current = thread
      begin
        thread.__send__(:turn)
      ensure
        @current = nil
        @running.delete(thread) unless thread.alive?
      end
    end

    # The main program waiting for a thread.
    def wait_turn
      @critical = false
      run_all
      RGSS._sleep(0.001) if @running.none? { |thread| thread.__send__(:due?) }
    end

    # Kernel#sleep: a thread gives up its turns until then, and the main program gives them to the threads meanwhile.
    def doze(seconds)
      return @current.__send__(:park, seconds) if @current
      raise ThreadError, "stopping only thread\n\tnote: use sleep to stop forever" if seconds.nil?

      wake = Time.now.to_f + seconds
      while (left = wake - Time.now.to_f) > 0
        run_all
        RGSS._sleep(@running.empty? || left < 0.005 ? left : 0.005)
      end
    end
  end

  def initialize(*args, &block)
    raise ArgumentError, "must be called with a block" unless block

    @locals = {}
    @state = :alive
    return if args[0].equal?(MAIN)

    @fiber = Fiber.new { @value = block.call(*args) }
    Thread.add(self)
  end

  def [](name) = @locals[name.to_sym]

  def []=(name, value)
    @locals[name.to_sym] = value
  end

  def key?(name) = @locals.key?(name.to_sym)
  def alive? = @state != :dead
  def stop? = @state == :dead || !@wake.nil?
  def status = @state == :dead ? (@error ? nil : false) : @wake.nil? ? "run" : "sleep"
  def priority = 0

  def priority=(value)
    value
  end

  def abort_on_exception = false

  def abort_on_exception=(value)
    value
  end

  def wakeup
    @wake = nil
    self
  end

  def run
    wakeup
    Thread.run_all
    self
  end

  def join(limit = nil)
    deadline = limit && Time.now.to_f + limit
    while alive?
      return nil if deadline && Time.now.to_f >= deadline

      if equal?(Thread.current) || equal?(Thread.main)
        raise ThreadError, "thread tried to join itself"
      end
      # The others get their turns too: this one may be waiting for them.
      Thread.current.equal?(Thread.main) ? Thread.wait_turn : Fiber.yield
    end
    raise @error if @error

    self
  end

  def value
    join
    @value
  end

  def kill
    main = equal?(Thread.main)
    Kernel.exit if main
    current = equal?(Thread.current)
    @state = :dead
    Thread.remove(self)
    Fiber.yield if current
    self
  end
  alias terminate kill

  private

  def due? = @state == :alive && (@wake.nil? || (@wake != :never && Time.now.to_f >= @wake))

  def turn
    @wake = nil
    @fiber.resume
    @state = :dead unless @fiber.alive?
  rescue StandardError, ScriptError => e
    @state = :dead
    @error = e
    $stderr.puts "[RGSS] a script's thread ended with #{e.class}: #{e.message}"
  end

  def park(seconds)
    @wake = seconds ? Time.now.to_f + seconds : :never
    Fiber.yield
  end
end

class ThreadError < StandardError; end unless Object.const_defined?(:ThreadError)

module Kernel
  def sleep(seconds = nil)
    started = Time.now.to_f
    Thread.doze(seconds)
    (Time.now.to_f - started).round
  end
end
