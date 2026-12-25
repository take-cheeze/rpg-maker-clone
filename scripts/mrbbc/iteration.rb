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

blockless_stream = StringIO.new("first\nsecond\n")
blockless = blockless_stream.each_line
raise 'StringIO each_line returns Enumerator' unless blockless.is_a?(Enumerator)
raise 'StringIO each_line is lazy' unless blockless_stream.pos == 0
raise 'StringIO each_line first line' unless blockless.next == "first\n"
raise 'StringIO enum_for uses current position' unless blockless_stream.enum_for.next == "second\n"

cursor_stream = StringIO.new('one|two|last')
cursor = cursor_stream.to_enum(:each_line, '|')
raise 'Enumerator construction is lazy' unless cursor_stream.pos == 0
raise 'Enumerator peek' unless cursor.peek == 'one|'
raise 'Enumerator peek does not advance' unless cursor.peek_values == ['one|'] && cursor_stream.pos == 4
raise 'Enumerator consumes peeked value' unless cursor.next == 'one|'
raise 'Enumerator next values' unless cursor.next_values == ['two|']
raise 'Enumerator final line' unless cursor.next == 'last'
first_stop = nil
2.times do
  begin
    cursor.next
    raise 'Enumerator accepted next after exhaustion'
  rescue StopIteration => error
    raise 'Enumerator exhaustion message' unless error.message == 'iteration reached an end'
    raise 'Enumerator exhaustion result' unless error.result.nil?
    raise 'Enumerator exhaustion identity' if first_stop && !error.equal?(first_stop)
    first_stop = error
  end
end
raise 'Enumerator rewind identity' unless cursor.rewind.equal?(cursor)
raise 'Enumerator rewind position' unless cursor_stream.pos == 0 && cursor.next == 'one|'

class BridgeCursorSource
  def each
    yield
    yield nil
    yield :left, :right
  end
end

fed = Enumerator.new(BridgeCursorSource.new, :each)
raise 'Enumerator zero values' unless fed.next_values == []
raise 'Enumerator yields a single nil' unless fed.next_values == [nil]
raise 'Enumerator multiple values' unless fed.next == [:left, :right]
fed.feed(:returned)
raise 'Enumerator feed becomes exhaustion result' unless loop { fed.next } == :returned

class BridgeKeywordCursor
  def each(value, prefix:)
    yield prefix + value
  end
end

keyword_cursor = BridgeKeywordCursor.new.to_enum(:each, 'line', prefix: 'first ')
raise 'Enumerator forwards keywords' unless keyword_cursor.next == 'first line'

def bridge_generated_cursor(prefix, observed)
  Enumerator.new do |yielder|
    observed << prefix
    yielder << prefix
    yielder.yield(:left, :right)
    :finished
  end
end

generated_observations = []
generated = bridge_generated_cursor('captured', generated_observations)
raise 'Generator construction is lazy' unless generated_observations.empty?
raise 'Generator retains captured values' unless generated.next == 'captured'
raise 'Yielder forwards multiple values' unless generated.next_values == [:left, :right]
raise 'Generator preserves result' unless loop { generated.next } == :finished

produced_inputs = []
produced = Enumerator.produce(2) do |previous|
  produced_inputs << previous
  raise StopIteration if previous == 4

  previous + 1
end
raise 'produce does not call its block during construction' unless produced_inputs.empty?
raise 'produce yields the seed first' unless produced.next == 2 && produced_inputs.empty?
raise 'produce uses the previous value' unless produced.next == 3 && produced.peek == 4 && produced.next == 4
raise 'produce stops on StopIteration' unless loop { produced.next }.nil? && produced_inputs == [2, 3, 4]

unseeded = Enumerator.produce { |previous| previous.nil? ? 1 : previous + 1 }
raise 'produce starts with nil without a seed' unless unseeded.next == 1 && unseeded.next == 2

begin
  Enumerator.produce
  raise 'produce accepted a missing block'
rescue ArgumentError => error
  raise 'produce missing block message' unless error.message == 'no block given'
end

object_stream = StringIO.new("first\nsecond\n")
object_index = []
paired = object_stream.each_line.with_object(object_index)
raise 'with_object construction is lazy' unless object_stream.pos == 0
line, object = paired.next
raise 'with_object pairs the value with the original object' unless line == "first\n" && object.equal?(object_index)
line, object = paired.next
raise 'with_object reuses the original object' unless line == "second\n" && object.equal?(object_index)
raise 'with_object preserves its result' unless loop { paired.next }.equal?(object_index)

object_stream.rewind
result = object_stream.each_line.with_object(object_index) { |line, entries| entries << line }
raise 'with_object passes pairs to the block' unless object_index == ["first\n", "second\n"]
raise 'with_object returns the supplied object' unless result.equal?(object_index)

indexed_stream = StringIO.new("first\nsecond\n")
indexed = indexed_stream.each_line.with_index(-2.5)
raise 'with_index construction is lazy' unless indexed_stream.pos == 0
raise 'with_index truncates a float offset' unless indexed.next_values == ["first\n", -2]
raise 'with_index increments its offset' unless indexed.next == ["second\n", -1]

def bridge_indexed_source
  Enumerator.new do |yielder|
    yielder.yield
    yielder.yield(:left, :right)
  end
end

indexed_values = []
bridge_indexed_source.with_index(nil) { |value, index| indexed_values << [value, index] }
raise 'with_index packs zero and multiple yielded values' unless indexed_values == [[nil, 0], [[:left, :right], 1]]

begin
  bridge_indexed_source.with_index('1').next
  raise 'with_index accepted a string offset'
rescue TypeError => error
  raise 'with_index invalid offset message' unless error.message == 'no implicit conversion of String into Integer'
end

each_index_stream = StringIO.new("first\nsecond\n")
each_index = each_index_stream.each_line.each_with_index
raise 'each_with_index construction is lazy' unless each_index_stream.pos == 0
raise 'each_with_index starts at zero' unless each_index.next == ["first\n", 0]
raise 'each_with_index advances the index' unless each_index.next == ["second\n", 1]

each_index_values = []
bridge_indexed_source.each_with_index { |value, index| each_index_values << [value, index] }
raise 'each_with_index forwards packed values to the block' unless each_index_values == [[nil, 0], [[:left, :right], 1]]

each_index_array = [:left, :right]
each_index_result = []
returned_array = each_index_array.each_with_index { |value, index| each_index_result << [value, index] }
raise 'Array each_with_index still yields and returns the array' unless returned_array.equal?(each_index_array) &&
  each_index_result == [[:left, 0], [:right, 1]]

metadata_array = [1, 2, 3]
metadata_enum = metadata_array.to_enum
raise 'Enumerator size uses the receiver size' unless metadata_enum.size == 3
raise 'Enumerator inspect shows the receiver and method' unless metadata_enum.inspect == '#<Enumerator: [1, 2, 3]:each>'
raise 'Enumerator inspect includes arguments' unless metadata_array.to_enum(:each, 7, 9).inspect == '#<Enumerator: [1, 2, 3]:each(7, 9)>'
raise 'Generator has no known size' unless Enumerator.new { |yielder| yielder << :item }.size.nil?

class BridgeCursorArguments
  def each(*values)
    values.each { |value| yield value }
  end
end

copy_source = BridgeCursorArguments.new.to_enum(:each, :original)
copy_cursor = copy_source.dup
raise 'Enumerator dup returns a separate object' if copy_cursor.equal?(copy_source)
raise 'Enumerator dup preserves its target and arguments' unless copy_cursor.next == :original
raise 'Enumerator dup starts a separate cursor' unless copy_source.next == :original

begin
  copy_source.dup
  raise 'Enumerator dup copied an active execution context'
rescue TypeError => error
  raise 'Enumerator dup active context error' unless error.message == "can't copy execution context"
end

argument_cursor = BridgeCursorArguments.new.to_enum(:each, :original)
appended_cursor = argument_cursor.each(:extra)
raise 'Enumerator each appends arguments to a copy' unless appended_cursor.to_a == [:original, :extra]
raise 'Enumerator each leaves original arguments alone' unless argument_cursor.to_a == [:original]

zipped_left = StringIO.new("one\ntwo\n")
zipped_right = StringIO.new("paired\n")
raise 'Enumerable zip pads an exhausted input' unless zipped_left.each_line.zip(zipped_right) == [["one\n", "paired\n"], ["two\n", nil]]

zipped_rows = []
zipped_result = BridgeCursorArguments.new.to_enum(:each, :left, :right).zip(Enumerator.produce(1) { |value| value + 1 }) do |row|
  zipped_rows << row
end
raise 'Enumerable zip consumes only the required values from an infinite input' unless zipped_rows == [[:left, 1], [:right, 2]]
raise 'Enumerable zip returns nil when yielding rows' unless zipped_result.nil?

array_zip = [1, 2].zip([:value])
raise 'Array zip keeps its own behavior' unless array_zip == [[1, :value], [2, nil]]
array_zip_rows = []
array_zip_result = [1, 2].zip([:value]) { |row| array_zip_rows << row }
raise 'Array zip still yields rows and returns nil' unless array_zip_result.nil? && array_zip_rows == array_zip

chunk_inputs = []
chunks = BridgeCursorArguments.new.to_enum(:each, 1, 3, 2, 4).chunk do |value|
  chunk_inputs << value
  value % 2
end
raise 'Enumerable chunk is lazy' unless chunk_inputs.empty?
raise 'Enumerable chunk groups adjacent equal keys' unless chunks.next == [1, [1, 3]] && chunks.next == [0, [2, 4]]

special_chunks = BridgeCursorArguments.new.to_enum(:each, 1, 0, 2, 9, 3).chunk do |value|
  if value == 0
    :_separator
  elsif value == 9
    :_alone
  else
    :group
  end
end
raise 'Enumerable chunk handles separators and singletons' unless special_chunks.to_a ==
  [[:group, [1]], [:group, [2]], [:_alone, [9]], [:group, [3]]]

adjacent_chunks = BridgeCursorArguments.new.to_enum(:each, 1, 2, 4, 5).chunk_while { |left, right| right == left + 1 }
raise 'Enumerable chunk_while groups adjacent values' unless adjacent_chunks.to_a == [[1, 2], [4, 5]]

class BridgeEnumValue
  include Enumerable

  def initialize(values)
    @values = values
  end

  def each(&block)
    @values.each(&block)
  end
end

bridge_enum = BridgeEnumValue.new([3, 1, 2])
raise 'Enumerable entries' unless bridge_enum.entries == [3, 1, 2]
raise 'Enumerable to_a' unless bridge_enum.to_a == [3, 1, 2]
raise 'Enumerable all true' unless bridge_enum.all? { |value| value > 0 }
raise 'Enumerable all false' if bridge_enum.all? { |value| value > 2 }
raise 'Enumerable any true' unless bridge_enum.any? { |value| value == 2 }
raise 'Enumerable any false' if bridge_enum.any? { |value| value == 9 }
raise 'Enumerable collect' unless bridge_enum.collect { |value| value + 1 } == [4, 2, 3]
raise 'Enumerable detect' unless bridge_enum.detect { |value| value.even? } == 2
raise 'Enumerable select' unless bridge_enum.select { |value| value.odd? } == [3, 1]
raise 'Enumerable reject' unless bridge_enum.reject { |value| value.odd? } == [2]
raise 'Enumerable include' unless bridge_enum.include?(2)
raise 'Enumerable inject sum' unless bridge_enum.inject(0) { |sum, value| sum + value } == 6
raise 'Enumerable max' unless bridge_enum.max == 3
raise 'Enumerable min' unless bridge_enum.min == 1
mapped = []
each_index_return = bridge_enum.each_with_index { |value, index| mapped << [value, index] }
raise 'Enumerable each_with_index yields' unless mapped == [[3, 0], [1, 1], [2, 2]]
raise 'Enumerable each_with_index returns self' unless each_index_return.equal?(bridge_enum)

raise 'Enumerable partition' unless bridge_enum.partition { |value| value.odd? } == [[3, 1], [2]]
