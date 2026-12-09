# frozen_string_literal: true

require 'zlib'
require_relative 'pickle_writer'

# An RPA-3.0 archive as Ren'Py's archiver (launcher/game/archiver.rpy) writes it: a fixed-width header, the members
# plain, then the zlib'd protocol-4 pickle of {name: [(offset ^ key, length ^ key, prefix)]}.
module RpaWriter
  KEY = 0x42424242
  HEADER_LEN = 34 # "RPA-3.0 %016x %08x\n"
  EMPTY_PREFIX = Pickle::Bytes.new(''.b) # b"" is a singleton in CPython, so every entry shares it in the memo

  def self.archive(members)
    data = ''.b
    index = {}
    members.each do |name, blob|
      index[name] = [Pickle.tuple((HEADER_LEN + data.bytesize) ^ KEY, blob.bytesize ^ KEY, EMPTY_PREFIX)]
      data << blob
    end
    packed = Zlib::Deflate.deflate(Pickle.dumps(index, 4))
    header = format("RPA-3.0 %016x %08x\n", HEADER_LEN + data.bytesize, KEY)
    raise 'bad RPA header length' unless header.bytesize == HEADER_LEN

    header.b + data + packed
  end
end
