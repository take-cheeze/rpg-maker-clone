# frozen_string_literal: true

# Ruby 1.9's DL as far as VX Ace scripts use it (docs/rgss-dll.md): pointers, and functions of DLLs called by address.
# The memory is Win32API's: strings and bitmaps have addresses there, and nothing else can be read.
module DL
  class DLError < StandardError; end

  TYPE_VOID = 0
  TYPE_VOIDP = 1
  TYPE_CHAR = 2
  TYPE_SHORT = 3
  TYPE_INT = 4
  TYPE_LONG = 5
  SIZEOF_VOIDP = 4
  SIZEOF_CHAR = 1
  SIZEOF_SHORT = 2
  SIZEOF_INT = 4
  SIZEOF_LONG = 4

  class << self
    # Memory that stays until it is freed.
    def malloc(size)
      Win32API::Pointers.keep("\0".b * size)
    end

    def free(address)
      Win32API::Pointers.release(address)
      nil
    end

    def dlopen(name) = Handle.new(name)
  end

  # A DLL. Its functions' addresses only lead back to their names.
  class Handle
    FUNCTIONS = 0x7100_0000
    STEP = 16
    @functions = []

    class << self
      def address(dll, name)
        at = @functions.index([dll, name])
        unless at
          at = @functions.size
          @functions << [dll, name]
        end
        FUNCTIONS + at * STEP
      end

      # The DLL and the name; nil for any other address.
      def function(address)
        address >= FUNCTIONS ? @functions[(address - FUNCTIONS) / STEP] : nil
      end
    end

    def initialize(name)
      @name = name.to_s
    end

    def [](name) = Handle.address(@name, name.to_s)
    alias sym []
    def close = 0
  end

  class CFunc
    attr_reader :name, :ptr, :ctype, :calltype

    def initialize(address, type = TYPE_VOID, name = nil, calltype = :cdecl)
      dll, function = Handle.function(address.to_i)
      raise DLError, "no function at 0x#{address.to_i.to_s(16)}" unless function

      @ptr = address.to_i
      @ctype = type
      @name = name || function
      @calltype = calltype
      @api = Win32API.new(dll, function, nil, type == TYPE_VOID ? 'v' : 'l')
    end

    # The arguments are C ints: a negative one may come as its unsigned self, the way a pointer has it.
    def call(arguments)
      result = @api.call(*arguments.map { |argument| [argument.to_i & 0xFFFF_FFFF].pack('V').unpack('l')[0] })
      @ctype == TYPE_VOID ? nil : result
    end
    alias [] call
    def to_i = @ptr
  end

  class CPtr
    attr_accessor :size

    class << self
      # A pointer to a String's own bytes, or the pointer an Integer stands for.
      def [](value)
        return value if value.is_a?(CPtr)
        return new(Win32API::Pointers.address(value), value.bytesize) if value.is_a?(String)

        new(value.to_i)
      end
      alias to_ptr []

      def malloc(size) = new(DL.malloc(size), size)
    end

    def initialize(address, size = 0)
      @address = address.to_i & 0xFFFF_FFFF
      @size = size
    end

    def to_i = @address
    alias to_int to_i
    def null? = @address == 0
    def +(other) = CPtr.new(@address + other, @size - other)
    def -(other) = CPtr.new(@address - other, @size + other)
    def ==(other) = other.is_a?(CPtr) && other.to_i == @address

    # The pointer stored here.
    def ptr = CPtr.new(read(0, 4).unpack('V')[0])
    alias +@ ptr

    # One byte, signed as C's char is, or `length` of them as a String.
    def [](at, length = nil)
      return read(at, length) if length

      byte = read(at, 1).getbyte(0)
      byte > 127 ? byte - 256 : byte
    end

    def []=(at, *rest)
      value = rest.last
      bytes = rest.size == 1 ? [value & 255].pack('C') : value.b.byteslice(0, rest[0])
      Win32API::Pointers.write(@address + at, bytes)
    end

    # Up to the NUL, or `length` bytes.
    def to_s(length = nil) = length ? read(0, length) : text
    # The whole of it, NULs too.
    def to_str(length = nil) = read(0, length || @size)
    def inspect = "#<DL::CPtr:0x#{@address.to_s(16)} size=#{@size}>"

    private

    def read(at, length)
      bytes = Win32API::Pointers.read(@address + at, length)
      raise DLError, "nothing known at 0x#{(@address + at).to_s(16)}" if bytes.nil? || bytes.bytesize < length

      bytes
    end

    def text
      bytes = Win32API::Pointers.read(@address)
      raise DLError, "no text at 0x#{@address.to_s(16)}" unless bytes

      bytes
    end
  end
end unless Object.const_defined?(:DL)
