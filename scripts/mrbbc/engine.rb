# Native engine calls from Ruby lowered by mrbbc; the native gems are initialized by engine_driver.cxx.
module LCF
  def self.round_trip(n)
    bytes = write_ber(n)
    raise 'String byte hash' unless bytes.hash == String.new(bytes).hash
    raise 'native BER value' unless ber_value(bytes) == n
    read_ber(StringIO.new(bytes))
  end

  def self.text_round_trip(text)
    cp932_to_utf8(utf8_to_cp932(text))
  end
end

[-2147483648, -1, 0, 127, 128, 2147483647].each do |n|
  raise 'BER round trip' unless LCF.round_trip(n) == n
  raise 'int32 round trip' unless LCF.unpack_int32(LCF.pack_int32([n])) == [n]
end
raise 'CP932 round trip' unless LCF.text_round_trip("\xe3\x81\x82") == "\xe3\x81\x82"

begin
  LCF.read_ber(StringIO.new("\x80"))
  raise 'truncated BER accepted'
rescue RuntimeError => e
  raise 'LCF truncation error' unless e.message == 'truncated BER integer'
end
raise 'LCF byte cache' unless LCF.byte_str(255) == "\xff" && LCF.byte_str(255).frozen?
raise 'LCF empty cache' unless LCF.empty_str == '' && LCF.empty_str.frozen?
raise 'LCF byte slice' unless LCF.chunk_str('abc', 1, 1) == 'b'
raise 'LCF string pool' unless LCF.pool_str(String.new('abc')).equal?(LCF.pool_str(String.new('abc')))
raise 'LCF pooled freeze' unless LCF.pool_str('abc').frozen?
raise 'LCF unmapped stream' unless LCF.map_io(StringIO.new('bytes')).nil?
opened = nil
File.open(ARGV[0], 'rb') do |file|
  opened = file
  raise 'File path' unless file.path == ARGV[0]
  raise 'LCF file map' unless LCF.map_io(file) == 'mapped LCF bytes'
end
raise 'Closed file path' unless opened.path == ARGV[0]

schema = { elements: { 1 => { name: :value, type: :int } } }
rows = "\x02\x01\x01\x01\x0a\x00\x03\x01\x01\x1e\x00"
table = LCF::Array2D.new(rows, schema)
seen = []
table.each_peek { |id, row| seen << [id, row[:value]] }
raise 'LCF dense iteration' unless seen == [[1, 10], [3, 30]]
raise 'LCF iteration break' unless table.each_peek { break 42 } == 42
raise 'LCF table round trip' unless table.to_lcf == rows
raise 'Enumerable mixin' unless table.is_a?(Enumerable)
seen = []
table.entries.each { |pair| seen << [pair[0], pair[1][:value]] }
raise 'Enumerable entries' unless seen == [[1, 10], [3, 30]]
raise 'Enumerable to_a' unless table.to_a.size == 2

text_schema = { elements: { 130 => { name: :text, type: :string } } }
record = LCF::Array1D.new('', text_schema)
record[:text] = "\xe3\x81\x82"
encoded = record.to_lcf
decoded = LCF::Array1D.new(encoded, text_schema)
raise 'LCF text field round trip' unless decoded[:text] == "\xe3\x81\x82"
raise 'LCF text byte round trip' unless decoded.to_lcf == encoded

sparse = LCF.write_ber(35)
expected = []
35.times do |i|
  id = i * 5 + 1
  value = i + 10
  LCF.append_ber(sparse, id)
  sparse << "\x01\x01"
  LCF.append_ber(sparse, value)
  sparse << "\x00"
  expected << [id, value]
end
[LCF::Array2D.new(sparse, schema), LCF::Array2D.lazy_section(StringIO.new(sparse), schema)].each do |records|
  seen = []
  records.each_peek { |id, row| seen << [id, row[:value]] }
  raise 'LCF sparse iteration' unless seen == expected
  raise 'LCF sparse round trip' unless records.to_lcf == sparse
end

class RowCursor
  def initialize(bytes)
    @io = StringIO.new(bytes)
  end

  def eof?
    @io.eof?
  end

  def getbyte
    @io.getbyte
  end

  def read(len, buffer)
    @io.read(len, buffer)
  end
end

class EndCursor
  def eof?
    raise StopIteration, 'iteration reached an end'
  end
end

row = "\x01\x02ab\x00"
reader = LCF::Array2D.new('', schema)
raise 'LCF buffered row read' unless reader.__send__(:read_row_bytes, StringIO.new(row)) == row
raise 'LCF forward row read' unless reader.__send__(:read_row_bytes, RowCursor.new(row)) == row
raise 'LCF iterator termination' unless reader.__send__(:read_row_bytes, EndCursor.new) == ''
begin
  raise StopIteration, 'done'
rescue StopIteration => e
  raise 'StopIteration hierarchy' unless e.is_a?(IndexError)
  raise 'StopIteration default result' unless e.result.nil?
  e.result = [1, 2]
  raise 'StopIteration result accessor' unless e.result == [1, 2]
end

table = LCF::ShortArray.new(3)
table.set(0, -32768)
table.set(1, 32767)
table.set(2, -1)
raise 'native data object' unless table.get(0) == -32768 && table.get(1) == 32767
sum = 0
table.each { |n| sum += n }
raise 'native yield' unless sum == -2
raise 'native iteration break' unless table.each { break 42 } == 42
raise 'native data serialization' unless LCF::ShortArray.from_lcf(table.to_lcf).to_a == [-32768, 32767, -1]

RGSS::Profiler.enabled = true
raise 'native profiler setter' unless RGSS::Profiler.enabled?
raise 'native profiler stats' unless RGSS::Profiler.stats.is_a?(Hash)
RGSS::Profiler.reset
RGSS::Profiler.enabled = false
raise 'native profiler setter' if RGSS::Profiler.enabled?

io = StringIO.new(String.new("\x80\xffabc"))
raise 'native C getbyte' unless io.getbyte == 128 && io.getbyte == 255
raise 'native C position' unless io.pos == 2
io.ungetbyte(254)
raise 'LCF integer pushback' unless io.getbyte == 254
io.ungetc("\xff")
raise 'StringIO pushback' unless io.getbyte == 255
raise 'native C read' unless io.read(2) == 'ab'
io.seek(0)
raise 'native C seek' unless io.read == "\x80\xffabc"
raise 'native C eof' unless io.eof?
io.rewind
io.write('xy')
io.pos = 0
raise 'native C write' unless io.read == 'xyabc'
io.seek(8)
io.write('z')
io.rewind
buffer = 'old buffer'
raise 'native C resize' unless io.read(nil, buffer) == "xyabc\0\0\0z"
raise 'native C output buffer' unless buffer == "xyabc\0\0\0z"
io.close
raise 'native C close' unless io.closed?
begin
  io.read
  raise 'closed stream accepted read'
rescue IOError
end
begin
  StringIO.new('abc').seek('bad')
  raise 'invalid seek accepted'
rescue TypeError
end
begin
  StringIO.new('abc'.freeze).write('x')
  raise 'frozen stream accepted write'
rescue IOError
end
begin
  StringIO.new('abc').read(-1)
  raise 'negative read accepted'
rescue ArgumentError
end
io = StringIO.new('')
raise 'StringIO print return' unless io.print('one', 2).nil?
raise 'StringIO puts return' unless io.puts('three', "four\n", '').nil?
io.puts
raise 'StringIO formatted output' unless io.string == "one2three\nfour\n\n\n"
raise 'StringIO flush identity' unless io.flush.equal?(io)
raise 'StringIO descriptor' unless io.fileno.nil? && !io.tty? && !io.isatty
raise 'StringIO sync' unless io.sync && io.fsync == 0
raise 'StringIO sync setter' unless io.__send__(:sync=, false) == false
io = StringIO.new('abc')
raise 'StringIO readchar' unless io.readchar == 'a'
buffer = ''
raise 'StringIO sysread buffer' unless io.sysread(1, buffer).equal?(buffer) && buffer == 'b'
raise 'StringIO read_nonblock' unless io.read_nonblock(1) == 'c'
raise 'StringIO nonblocking EOF' unless io.read_nonblock(1, exception: false).nil?
%i[readchar sysread read_nonblock].each do |method|
  begin
    if method == :readchar
      io.readchar
    elsif method == :sysread
      io.sysread(1)
    else
      io.read_nonblock(1)
    end
    raise 'StringIO accepted EOF'
  rescue EOFError => e
    raise 'StringIO EOF hierarchy' unless e.is_a?(IOError)
    raise 'StringIO EOF message' unless e.message == 'end of file reached'
  end
end
begin
  io.read_nonblock
  raise 'StringIO accepted missing length'
rescue ArgumentError
end
io = StringIO.new('')
raise 'StringIO write_nonblock' unless io.write_nonblock('abc', exception: false) == 3
raise 'StringIO nonblocking output' unless io.string == 'abc'

opened = nil
returned = StringIO.open('abc', 'r') do |stream|
  opened = stream
  raise 'StringIO open reading' unless stream.read == 'abc'
  :block_value
end
raise 'StringIO open return' unless returned.equal?(opened)
raise 'StringIO open cleanup' unless opened.closed? && opened.string.nil?
opened = StringIO.open
raise 'StringIO blockless open cleanup' unless opened.closed? && opened.string.nil?

failed_stream = nil
begin
  StringIO.open('error') do |stream|
    failed_stream = stream
    raise ArgumentError, 'open block error'
  end
  raise 'StringIO open swallowed exception'
rescue ArgumentError => e
  raise 'StringIO open exception message' unless e.message == 'open block error'
end
raise 'StringIO open exception cleanup' unless failed_stream.closed? && failed_stream.string.nil?

class StringIOOpenScope
  attr_reader :stream
  def run
    StringIO.open('return') do |stream|
      @stream = stream
      return :escaped
    end
    :unreachable
  end
end
scope = StringIOOpenScope.new
raise 'StringIO open nonlocal return' unless scope.run == :escaped
raise 'StringIO open return cleanup' unless scope.stream.closed? && scope.stream.string.nil?
lines = []
StringIO.new("one\ntwo\nlast").each { |line| lines << line }
raise 'StringIO each lines' unless lines == ["one\n", "two\n", "last"]
lines = []
StringIO.new('one|two|last').each_line('|') { |line| lines << line }
raise 'StringIO each_line separator' unless lines == ['one|', 'two|', 'last']
stream = StringIO.new("one\ntwo\n")
raise 'StringIO each break' unless stream.each { |line| break line } == "one\n"
raise 'StringIO each break position' unless stream.gets == "two\n"
puts 'mrbbc engine bridge OK'
