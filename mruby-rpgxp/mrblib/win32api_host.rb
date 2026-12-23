# frozen_string_literal: true

# Win32API's DLLs in an external host (docs/rgss-dll.md): desktop builds only, since nothing else can start one.
class Win32API
  # The DLLs that run outside the engine (RGSS.dll_host_request -> tools/rgss-dll-host).
  module Host
    @transport = nil
    @available = nil

    class << self
      # Replaces RGSS as the object answering `dll_host_request`, for tests.
      def transport=(transport)
        @transport = transport
        @available = nil
      end

      # Whether a host answers at all, asked once.
      def available?
        @available = !exchange('H').nil? if @available.nil?
        @available
      end

      # One line to the host; its reply, or nil when there is no host.
      def exchange(line)
        transport = @transport || RGSS
        transport.respond_to?(:dll_host_request) ? transport.dll_host_request("#{line}\n") : nil
      end

      # The call's result; UNSERVED when no host has the function.
      def call(dllname, funcname, export, args)
        line = +"X #{escape(dllname)} #{escape(funcname)} #{export}"
        args.each do |arg|
          # A String is a buffer the function may write to; anything else is the 32-bit value itself.
          line << (arg.is_a?(String) ? " p#{arg.unpack('H*')[0]}" : " i#{arg.to_i & 0xffff_ffff}")
        end
        reply = Ext.request(line)
        Bitmaps.collect
        reply ? result(reply, dllname, funcname, export, args) : UNSERVED
      end

      private

      def escape(text)
        out = +''
        text.to_s.each_byte { |b| out << (b > 0x20 && b < 0x7f && b != 0x25 ? b.chr : format('%%%02X', b)) }
        out
      end

      def result(reply, dllname, funcname, export, args)
        value = 0
        reply.each_line do |line|
          line = line.chomp
          case line[0]
          when 'U' then return UNSERVED
          when 'B'
            index, hex = line[2..-1].split(' ')
            buffer = args[index.to_i]
            buffer.replace([hex.to_s].pack('H*')) if buffer.is_a?(String) && !buffer.frozen?
          when 'R' then value = line[2..-1]
          when 'E' then $stderr.puts "[RGSS] Win32API #{dllname}.#{funcname} failed: #{line[2..-1]}"
          end
        end
        return 0 if value == 0 || export == 'v'
        return value == 'n' ? nil : [value[1..-1]].pack('H*') if export == 'p'

        value = value.to_i
        value >= 0x8000_0000 ? value - 0x1_0000_0000 : value
      end
    end
  end

  # Bitmaps a DLL draws on. A script hands the DLL `bitmap.object_id`, and the DLL reads RGSS's memory behind it; the
  # host keeps a copy of the pixels laid out that way (tools/rgss-dll-host/protocol.hpp).
  module Bitmaps
    @numbers = {}
    @lent = []

    class << self
      # What `bitmap.object_id` is to a DLL: half the address of the bitmap's copy in the host, which gets the
      # pixels now. nil without a host.
      def object_id_of(bitmap)
        return nil unless Host.available? && RGSS.respond_to?(:bitmap_rgba)

        number = (@numbers[bitmap.__id__] ||= @numbers.size + 1)
        reply = Host.exchange("W #{number} #{bitmap.width} #{bitmap.height} #{RGSS.bitmap_rgba(bitmap).unpack('H*')[0]}")
        return nil unless reply && reply.start_with?('R i')

        @lent << [number, bitmap] unless @lent.any? { |lent| lent[0] == number }
        reply[3..-1].to_i >> 1
      end

      # After a DLL call: what it drew goes back into the bitmaps it was handed.
      def collect
        return if @lent.empty?

        lent = @lent
        @lent = []
        lent.each do |number, bitmap|
          reply = Host.exchange("F #{number}")
          next unless reply && reply.start_with?('R s') && !bitmap.disposed?

          RGSS.bitmap_set_rgba(bitmap, [reply[3..-1].chomp].pack('H*'))
        end
      end
    end
  end

  # Ruby extensions in the host (tools/rgss-dll-host/ruby_api.hpp): the engine's side of the host's `Q` questions.
  # An object the host has seen is numbered and kept for good, since the extension may hold on to it.
  module Ext
    @objects = {}
    @ids = {}
    @allocators = {}
    @addresses = false
    @adopted = nil

    class << self
      # Sends a request and answers the host's questions until its reply comes; nil without a host.
      def request(line)
        reply = Host.exchange(line)
        while reply
          question = nil
          reply.each_line { |l| question = l.chomp[2..-1] if l[0] == 'Q' }
          return reply unless question

          answer = begin
            "= #{encode(perform(question.split(' ')))}"
          rescue StandardError, ScriptError => e
            # The extension sees it (rb_protect, rb_rescue) or hands it back to its caller.
            "! #{encode(e)}"
          end
          reply = Host.exchange(answer)
        end
        nil
      end

      # Runs the C function behind a method the extension defined.
      def invoke(function, argc, receiver, block, args)
        line = +"M #{function} #{argc} #{encode(receiver)} #{encode(block)}"
        args.each { |arg| line << ' ' << encode(arg) }
        finish(request(line), args)
      end

      def yield_to(block, value)
        finish(request("K #{block} #{encode(value)}"), [])
      end

      # Kernel#load_so of LoadSo: runs an extension's Init function.
      def load(file, init)
        reply = request("L #{file.to_s.unpack('H*')[0]} #{init.to_s.unpack('H*')[0]}")
        raise LoadError, "Can't load: #{file} (not among RGSS_DLLS, or no DLL host)" if reply.nil? || reply.start_with?('U')

        finish(reply, [])
      end

      # What a script takes for the module handle of the RGSS DLL `name`; nil without a host.
      def rgss_base(name)
        reply = request("H #{name.unpack('H*')[0]}")
        return nil unless reply && reply.start_with?('R')

        use_addresses
        reply[3..-1].to_i
      end

      # Where the host mirrors `object`: what MRI's `object_id * 2` is.
      def address(object)
        reply = request("A #{encode(object)}")
        reply && reply.start_with?('R') ? reply[3..-1].to_i : nil
      end

      # The object mirrored at `address`, as ObjectSpace._id2ref finds it.
      def at(address)
        reply = request("I #{address}")
        raise RangeError, "#{address} is not an object's address" unless reply && reply.start_with?('R')

        finish(reply, [])
      end

      # An instance from the extension's allocator for `klass`, or a plain one.
      def allocate(klass)
        function = allocator_of(klass)
        function ? invoke(function, 0, klass, nil, []) : klass.allocate
      end

      # Scripts hand a DLL `object_id * 2` and read results back with ObjectSpace._id2ref.
      def use_addresses
        return if @addresses

        @addresses = true
        space = Object.const_defined?(:ObjectSpace) ? ObjectSpace : Object.const_set(:ObjectSpace, Module.new)
        space.define_singleton_method(:_id2ref) { |id| Win32API::Ext.at(id << 1) }
        Object.define_method(:object_id) do
          case self
          when Integer, Symbol, nil, true, false then __id__
          else (Win32API::Ext.address(self) || __id__ * 2) >> 1
          end
        end
      rescue NotImplementedError, NoMethodError => e
        $stderr.puts "[RGSS] objects have no addresses to give a DLL here: #{e.message}"
      end

      private

      def finish(reply, args)
        raise "[RGSS] the DLL host is gone" unless reply

        value = nil
        reply.each_line do |line|
          line = line.chomp
          case line[0]
          when 'B'
            words = line[2..-1].split(' ')
            target = args[words[0].to_i]
            target.replace(decode(words, [1])) unless target.frozen?
          when 'R' then value = decode(line[2..-1].split(' '), [0])
          when 'T' then raise decode(line[2..-1].split(' '), [0])
          when 'E' then raise "extension DLL fault: #{line[2..-1]}"
          when 'U' then raise "the DLL host does not have that function"
          end
        end
        value
      end

      def allocator_of(klass)
        return nil if @allocators.empty?

        owner = klass.ancestors.find { |a| @allocators.key?(a) }
        owner && @allocators[owner]
      end

      def id_of(object)
        key = object.__id__
        id = @ids[key]
        return id if id

        # An object `new` made of a class with an allocator: the allocator now makes its data, and the host's
        # `alloc` question gets this object instead of a new one.
        function = object.is_a?(Module) ? nil : allocator_of(object.class)
        if function
          @adopted = object
          invoke(function, 0, object.class, nil, [])
          return @ids[key] if @ids[key]
        end
        number(object)
      end

      def number(object)
        id = @ids[object.__id__] = @objects.size + 1
        @objects[id] = object
        id
      end

      def encode(object)
        case object
        when nil then 'n'
        when true then 't'
        when false then 'f'
        when Integer then "i#{object}"
        when Float then "d#{[object].pack('E').unpack('H*')[0]}"
        when String then "s#{object.unpack('H*')[0]}"
        when Symbol then "y#{object.to_s.unpack('H*')[0]}"
        when Array
          out = +"a#{object.size}"
          object.each { |item| out << ' ' << encode(item) }
          out
        when Class then "o#{id_of(object)}:c:0"
        when Module then "o#{id_of(object)}:m:0"
        else "o#{id_of(object)}:#{object.is_a?(Hash) ? 'h' : 'o'}:#{id_of(object.class)}"
        end
      end

      # The value at words[at[0]], moving at[0] past it.
      def decode(words, at)
        word = words[at[0]]
        at[0] += 1
        rest = word[1..-1]
        case word[0]
        when 'n', 'u' then nil
        when 't' then true
        when 'f' then false
        when 'i' then rest.to_i
        when 'd' then [rest].pack('H*').unpack('E')[0]
        when 's' then [rest].pack('H*')
        when 'y' then [rest].pack('H*').to_sym
        when 'a' then Array.new(rest.to_i) { decode(words, at) }
        when 'o' then @objects[rest.to_i]
        else raise ArgumentError, "malformed value #{word.inspect} from the DLL host"
        end
      end

      def name_at(words, index)
        [words[index]].pack('H*')
      end

      def perform(words)
        at = [1]
        case words[0]
        when 'call'
          receiver = decode(words, at)
          name = name_at(words, at[0]).to_sym
          at[0] += 1
          block = decode(words, at)
          args = []
          args << decode(words, at) while at[0] < words.size
          return allocate(receiver) if name == :allocate && receiver.is_a?(Class)

          block ? receiver.__send__(name, *args, &block) : receiver.__send__(name, *args)
        when 'class'
          outer = decode(words, at) || Object
          name = name_at(words, at[0])
          at[0] += 1
          parent = decode(words, at) || Object
          outer.const_defined?(name) ? outer.const_get(name) : outer.const_set(name, Class.new(parent))
        when 'module'
          outer = decode(words, at) || Object
          name = name_at(words, at[0])
          outer.const_defined?(name) ? outer.const_get(name) : outer.const_set(name, Module.new)
        when 'def'
          owner = decode(words, at)
          define(owner, words[at[0]], name_at(words, at[0] + 1), words[at[0] + 2].to_i, words[at[0] + 3].to_i)
        when 'allocf'
          klass = decode(words, at)
          @allocators[klass] = words[at[0]].to_i
          nil
        when 'proc'
          block = words[1]
          # A block written in C: it gets what was yielded.
          proc { |*args| Win32API::Ext.yield_to(block, args.size > 1 ? args : args[0]) }
        when 'alloc'
          object = @adopted || decode(words, at).allocate
          @adopted = nil
          number(object)
          object
        when 'path'
          name_at(words, 1).split('::').inject(Object) { |scope, name| scope && scope.const_defined?(name) ? scope.const_get(name) : nil }
        when 'eval' then eval(name_at(words, 1))
        else raise ArgumentError, "unknown question #{words[0].inspect} from the DLL host"
        end
      end

      def define(owner, kind, name, function, argc)
        body = proc { |*args, &block| Win32API::Ext.invoke(function, argc, self, block, args) }
        # Explicit receivers: the runtime's define_method takes its class from the receiver, not from a block's self.
        owner.define_singleton_method(name, &body) if kind == 's' || kind == 'm'
        target = kind == 'g' ? Kernel : owner
        return nil if kind == 's'

        target.define_method(name, &body)
        target.__send__(:private, name.to_sym) unless kind == 'i'
        nil
      end
    end
  end

  # The host's answer to this call; UNSERVED when it has no such function.
  def hosted_call(args)
    if @hosted.nil?
      @hosted = true
      @export = @export.start_with?('p') ? 'p' : @export.start_with?('v') ? 'v' : 'l'
      key = Win32API.key(@dllname)
      # What scripts do to load Ruby extensions.
      @special = if key.include?('ruby') && @funcname == 'Init_LoadSo' then :load_so
                 elsif key == 'kernel32' && %w[GetModuleHandle GetModuleHandleA LoadLibrary LoadLibraryA].include?(@funcname) then :module
                 end
    end
    if @special == :load_so
      Ext.use_addresses
      return 0
    elsif @special == :module && args[0].is_a?(String) && Win32API.key(args[0].delete("\0")).start_with?('rgss')
      base = Ext.rgss_base(args[0].delete("\0"))
      return base if base
    end
    return UNSERVED unless @hosted

    value = Host.call(@dllname, @funcname, @export, args)
    # Not asked again: scripts poll functions like GetAsyncKeyState every frame.
    @hosted = false if value == UNSERVED
    value
  end
end


# A DLL that draws on a bitmap is handed its `object_id` (Win32API::Bitmaps).
class RGSS::Bitmap
  def object_id
    Win32API::Bitmaps.object_id_of(self) || __id__
  end
end

module Kernel
  # LoadSo's loader of a Ruby extension, which a game's load_so.rb calls from `require_so`.
  def load_so(file, init)
    Win32API::Ext.load(file, init)
  end
end
