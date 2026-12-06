class BridgeIterationDone < StopIteration
end

def bridge_iteration_end
  raise BridgeIterationDone, 'done'
rescue BridgeIterationDone => e
  e.result = ['finished', [1, 2]]
  raise e
ensure
  20.times { [] }
end

raise 'Kernel loop default result' unless loop { raise StopIteration, 'done' }.nil?
raise 'Kernel loop carried result' unless loop { bridge_iteration_end } == ['finished', [1, 2]]
raise 'Kernel loop break' unless loop { break 42 } == 42

class BridgeIterationScope
  def run
    loop { return :escaped }
    :unreachable
  end
end
raise 'Kernel loop nonlocal return' unless BridgeIterationScope.new.run == :escaped
begin
  loop { raise ArgumentError, 'other error' }
  raise 'Kernel loop swallowed error'
rescue ArgumentError => e
  raise 'Kernel loop error message' unless e.message == 'other error'
end

root_fiber = Fiber.current
raise 'Fiber root identity' unless root_fiber.equal?(Fiber.current) && root_fiber.alive?
bridge_fiber = nil
bridge_fiber = Fiber.new do
  raise 'Fiber running identity' unless Fiber.current.equal?(bridge_fiber)
  Fiber.yield(Fiber.current)
  20.times { [] }
  raise 'Fiber resumed identity' unless Fiber.current.equal?(bridge_fiber)
  :done
end
raise 'Fiber yield identity' unless bridge_fiber.resume.equal?(bridge_fiber)
raise 'Fiber caller identity' unless Fiber.current.equal?(root_fiber)
raise 'Fiber resumed result' unless bridge_fiber.resume == :done
raise 'Fiber termination' if bridge_fiber.alive?
raise 'Fiber root liveness' unless Fiber.current.equal?(root_fiber) && root_fiber.alive?

def bridge_named_each(target, name, &block)
  target.__send__(name, &block)
end
named_values = LCF::ShortArray.new(2)
named_values.set(0, 7)
named_values.set(1, -3)
named_sum = 0
named_result = bridge_named_each(named_values, :each) do |value|
  20.times { [] }
  named_sum += value
end
raise 'Dynamic native iterator result' unless named_result.equal?(named_values) && named_sum == 4
raise 'Dynamic native iterator break' unless bridge_named_each(named_values, 'each') { break 42 } == 42
class BridgeNamedScope
  def run(values)
    bridge_named_each(values, :each) { return :escaped }
    :unreachable
  end
end
raise 'Dynamic native iterator return' unless BridgeNamedScope.new.run(named_values) == :escaped

def bridge_public_each(target, name, &block)
  target.public_send(name, &block)
end
public_sum = 0
bridge_public_each(named_values, :each) { |value| public_sum += value }
raise 'Dynamic public native iterator' unless public_sum == 4

def bridge_keyword_send(target, name, args, options, &block)
  target.__send__(name, *args, **options, &block)
end

keyword_stream = StringIO.new("abc")
raise 'Dynamic StringIO nonblocking read' unless bridge_keyword_send(keyword_stream, :read_nonblock, [3], { exception: false }) == 'abc'
raise 'Dynamic StringIO nonblocking EOF' unless bridge_keyword_send(keyword_stream, 'read_nonblock', [1], { exception: false }).nil?
keyword_stream.rewind
raise 'Dynamic StringIO each break' unless bridge_keyword_send(keyword_stream, :each_line, [], {}) { |line| break line } == 'abc'

eval_stream = StringIO.new('abc')
eval_source = eval_stream.instance_eval { @string }
raise 'StringIO instance_eval reads receiver state' unless eval_source.equal?(eval_stream.string)
replacement = 'xyz'
eval_stream.instance_eval { @string = replacement }
raise 'StringIO instance_eval writes receiver state' unless eval_stream.read == 'xyz'

exhausted = BridgeIterationDone.new('iteration reached an end')
exhausted.result = ['finished', 42]
raise 'Constructed StopIteration message' unless exhausted.message == 'iteration reached an end'
raise 'Constructed StopIteration result' unless loop { raise exhausted } == ['finished', 42]
