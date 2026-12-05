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
