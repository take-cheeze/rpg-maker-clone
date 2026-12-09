# frozen_string_literal: true

require 'zlib'
require_relative 'pickle_writer'

# An RPA-3.0 archive as Ren'Py's archiver writes it: a fixed-width header, the members XORed with the key's low byte,
# then the zlib'd protocol-4 pickle of {name: [(offset, length, prefix)]}.
module RpaWriter
  KEY = 0x4242424242424242
  HEADER_LEN = 42 # "RPA-3.0 %016x %016x\n"
  EMPTY_PREFIX = Pickle::Bytes.new(''.b) # b"" is a singleton in CPython, so every entry shares it in the memo

  def self.archive(members)
    data = ''.b
    index = {}
    members.each do |name, blob|
      index[name] = [Pickle.tuple(HEADER_LEN + data.bytesize, blob.bytesize, EMPTY_PREFIX)]
      data << blob
    end
    packed = Zlib::Deflate.deflate(Pickle.dumps(index, 4))
    header = format("RPA-3.0 %016x %016x\n", HEADER_LEN + data.bytesize, KEY)
    raise 'bad RPA header length' unless header.bytesize == HEADER_LEN

    mask = KEY & 0xff
    header.b + data.bytes.map { |b| b ^ mask }.pack('C*') + packed
  end
end
