# frozen_string_literal: true

# A writer for the subset of Python's pickle format the Ren'Py fixtures need, emitting the same bytes CPython's C
# pickler (_pickle.c) does for the same object graph, protocols 2 and 4-5.
#
# The Python object model is mapped onto Ruby values:
#   nil/true/false/Integer -> None/bool/int; String -> str; Array -> list; Hash -> dict;
#   Pickle::Tuple -> tuple; Pickle::Bytes -> bytes; Pickle::Global -> a class saved by reference;
#   Pickle::Reduced -> an object pickled through copyreg.__newobj__ (NEWOBJ, then BUILD when it has state).
#
# Memoisation decides the bytes as much as the values do, and it is by object identity in CPython. A frozen String
# stands for a Python constant: CPython merges equal constants within a module and interns identifiers, so every
# equal constant is one object, and frozen Strings are memoised by value to match. An unfrozen String is a string
# built at run time and is memoised by identity, like every other container.
module Pickle
  Tuple = Struct.new(:items)
  Bytes = Struct.new(:data)
  Global = Struct.new(:module_name, :name)
  # `args` are the NEWOBJ arguments after the class; `state` is BUILD's argument, or NO_STATE.
  Reduced = Struct.new(:cls, :args, :state)
  NO_STATE = Object.new.freeze

  def self.tuple(*items) = Tuple.new(items)

  def self.dumps(obj, protocol)
    Writer.new(protocol).dump(obj)
  end

  class Writer
    # _pickle.c's FRAME_SIZE_TARGET: a larger pickle would be split into several frames, which this does not do.
    FRAME_SIZE_TARGET = 64 * 1024

    def initialize(protocol)
      raise ArgumentError, "protocol #{protocol} is not supported" unless [2, 4, 5].include?(protocol)

      @proto = protocol
      @memo = {}.compare_by_identity
      @const_memo = {}
      @out = ''.b
    end

    def dump(obj)
      save(obj)
      @out << '.'
      return "\x80".b + @proto.chr + @out if @proto < 4
      raise 'pickle exceeds one frame' if @out.bytesize >= FRAME_SIZE_TARGET

      "\x80".b + @proto.chr + "\x95".b + [@out.bytesize].pack('Q<') + @out
    end

    private

    def save(obj)
      case obj
      when nil then @out << 'N'
      when true then @out << "\x88".b
      when false then @out << "\x89".b
      when Integer then save_int(obj)
      else
        index = memo_index(obj)
        return memo_get(index) if index

        save_object(obj)
      end
    end

    def save_object(obj)
      case obj
      when String then save_str(obj)
      when Bytes then save_bytes(obj)
      when Tuple then save_tuple(obj)
      when Array then save_list(obj)
      when Hash then save_dict(obj)
      when Global then save_global(obj)
      when Reduced then save_reduced(obj)
      else raise ArgumentError, "cannot pickle #{obj.class}"
      end
    end

    def memo_index(obj)
      obj.is_a?(String) && obj.frozen? ? @const_memo[obj] : @memo[obj]
    end

    def memo_put(obj)
      index = @memo.size + @const_memo.size
      if obj.is_a?(String) && obj.frozen?
        @const_memo[obj] = index
      else
        @memo[obj] = index
      end
      if @proto >= 4
        @out << "\x94".b
      elsif index < 256
        @out << 'q' << index.chr
      else
        @out << 'r' << [index].pack('L<')
      end
    end

    def memo_get(index)
      @out << (index < 256 ? 'h' + index.chr : 'j' + [index].pack('L<'))
    end

    def save_int(value)
      if value.between?(0, 0xff)
        @out << 'K' << value.chr
      elsif value.between?(0, 0xffff)
        @out << 'M' << [value].pack('S<')
      elsif value.between?(-0x8000_0000, 0x7fff_ffff)
        @out << 'J' << [value].pack('l<')
      else
        encoded = long_bytes(value)
        raise ArgumentError, 'LONG4 is not needed here' if encoded.bytesize > 255

        @out << "\x8a".b << encoded.bytesize.chr << encoded
      end
    end

    # pickle's encode_long: little-endian two's complement in the fewest bytes that keep the sign.
    def long_bytes(value)
      nbytes = 1
      nbytes += 1 until value.between?(-(1 << (8 * nbytes - 1)), (1 << (8 * nbytes - 1)) - 1)
      Array.new(nbytes) { |i| (value >> (8 * i)) & 0xff }.pack('C*')
    end

    def save_str(str)
      utf8 = str.encode('UTF-8').b
      @out << if @proto >= 4 && utf8.bytesize < 256
                "\x8c".b + utf8.bytesize.chr
              else
                'X' + [utf8.bytesize].pack('L<')
              end
      @out << utf8
      memo_put(str)
    end

    def save_bytes(bytes)
      raise ArgumentError, 'bytes need protocol 3+' if @proto < 3
      raise ArgumentError, 'BINBYTES is not needed here' if bytes.data.bytesize >= 256

      @out << 'C' << bytes.data.bytesize.chr << bytes.data.b
      memo_put(bytes)
    end

    def save_tuple(tuple)
      items = tuple.items
      return @out << ')' if items.empty?

      if items.size <= 3
        items.each { |item| save(item) }
        @out << ["\x85", "\x86", "\x87"][items.size - 1].b
      else
        @out << '('
        items.each { |item| save(item) }
        @out << 't'
      end
      memo_put(tuple)
    end

    def save_list(list)
      @out << ']'
      memo_put(list)
      append_items(list)
    end

    # batch_list: one item takes APPEND, more a MARK ... APPENDS (in batches of 1000, never reached here).
    def append_items(items)
      return if items.empty?
      raise ArgumentError, 'batches of 1000+ are not needed here' if items.size > 1000
      if items.size == 1
        save(items.first)
        return @out << 'a'
      end

      @out << '('
      items.each { |item| save(item) }
      @out << 'e'
    end

    def save_dict(dict)
      @out << '}'
      memo_put(dict)
      return if dict.empty?
      raise ArgumentError, 'batches of 1000+ are not needed here' if dict.size > 1000

      @out << '(' if dict.size > 1
      dict.each do |k, v|
        save(k)
        save(v)
      end
      @out << (dict.size == 1 ? 's' : 'u')
    end

    def save_global(global)
      if @proto >= 4
        save(global.module_name)
        save(global.name)
        @out << "\x93".b
      else
        @out << "c#{global.module_name}\n#{global.name}\n"
      end
      memo_put(global)
    end

    def save_reduced(obj)
      save(obj.cls)
      save(Tuple.new(obj.args))
      @out << "\x81".b
      memo_put(obj)
      return if obj.state.equal?(NO_STATE)

      save(obj.state)
      @out << 'b'
    end
  end
end
