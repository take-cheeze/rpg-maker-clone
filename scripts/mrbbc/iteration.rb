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
