# Native engine calls from Ruby lowered by mrbbc; the native gems are initialized by engine_driver.cxx.
module LCF
  def self.round_trip(n)
    bytes = append_ber('', n)
    ber_value(bytes)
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

table = LCF::ShortArray.new(3)
table.set(0, -32768)
table.set(1, 32767)
table.set(2, -1)
raise 'native data object' unless table.get(0) == -32768 && table.get(1) == 32767
sum = 0
table.each { |n| sum += n }
raise 'native yield' unless sum == -2
raise 'native iteration break' unless table.each { break 42 } == 42
raise 'native data serialization' unless LCF::ShortArray.unpack(table.to_lcf).to_a == [-32768, 32767, -1]

RGSS::Profiler.enabled = true
raise 'native profiler setter' unless RGSS::Profiler.enabled?
raise 'native profiler stats' unless RGSS::Profiler.stats.is_a?(Hash)
RGSS::Profiler.reset
RGSS::Profiler.enabled = false
raise 'native profiler setter' if RGSS::Profiler.enabled?

io = StringIO.new("\x80\xffabc")
raise 'native C getbyte' unless io.getbyte == 128 && io.getbyte == 255
raise 'native C position' unless io.pos == 2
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
puts 'mrbbc engine bridge OK'
