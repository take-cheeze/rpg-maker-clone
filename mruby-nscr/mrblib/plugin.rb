module NScr
  # A game's own plugin DLLs, run outside the engine by tools/rgss-dll-host
  # (docs/nscr-dll.md): nothing here loads one.
  #   exec_dll  int NScrPlugInMain(instance, window, args, int *n, char *text)
  #   setlayer  Initialize(args), Timer(), Draw(pixels, RECT *),
  #             Message(text, int *n, char *text)
  #   NSDCall   void any(pixels, w, h, param)
  #   effect    Effect(...), see the host's `S` request
  class Plugins
    # The text a plugin may write back.
    TEXT_SIZE = 4096

    # `transport` answers `request(line)` with the host's reply, or nil when
    # there is no host.
    def initialize(transport = nil)
      @transport = transport
      # layer number => [interval in ms, DLL, when its Timer last ran]
      @layers = {}
      @said = {}
    end

    # `dll\\name.dll/args` -> ["dll\\name.dll", "args"]
    def self.split(call)
      slash = call.index("/")
      slash.nil? ? [call, ""] : [call[0, slash], call[slash + 1, call.size - slash - 1]]
    end

    # exec_dll: [number, text], or nil when no host has the DLL. The plugin
    # sees, and may leave, the values of the call before.
    def run_main(call, number, text)
      dll, args = Plugins.split(call)
      reply = answer(dll, "NScrPlugInMain", "i0 i0 #{Plugins.text(args)}", number, text)
      reply.nil? ? nil : [reply[1], reply[2]]
    end

    # setlayer: whether a host has the DLL.
    def set_layer(no, interval, call)
      dll, args = Plugins.split(call)
      # a layer may keep the pointer to its arguments, so they stay shared
      shared = request("P 0 #{Plugins.hex(args)}")
      return false if shared.nil? || !shared.start_with?("R i")
      at = shared[3, shared.size - 3].to_i
      return false if call_dll(dll, "Initialize", "i#{at}").nil?
      @layers[no] = [interval, dll, 0]
      true
    end

    def layer?(no)
      @layers.key?(no)
    end

    # layermessage: [number, text, whether the layer changed], or nil.
    def message(no, text, number, answer_text)
      layer = @layers[no]
      return nil if layer.nil?
      reply = answer(layer[1], "Message", Plugins.text(text), number, answer_text)
      reply.nil? ? nil : [reply[1], reply[2], reply[0] != 0]
    end

    # Whether the layer's Timer was due and changed its picture.
    def tick(no, now)
      layer = @layers[no]
      return false if layer.nil? || layer[0] <= 0 || now - layer[2] < layer[0]
      layer[2] = now
      result = call_dll(layer[1], "Timer", "")
      !result.nil? && result[0] != 0
    end

    # The layer drawn over the picture beneath it, both R, G, B, A rows; nil
    # for `rgba` is the one it got last. nil when it cannot draw.
    def draw(no, w, h, rgba)
      layer = @layers[no]
      return nil if layer.nil?
      line = "D #{no} #{Plugins.escape(layer[1])} #{w} #{h}"
      line += " " + rgba.unpack("H*")[0] unless rgba.nil?
      out = pixels(request(line))
      if out.nil?
        say("layer #{no}: #{layer[1]} cannot draw")
        @layers.delete(no)
      end
      out
    end

    # NSDCall: the B, G, R, A bytes the DLL left, or nil when no host has it.
    def paint(dll, function, w, h, bgra, param)
      argument = param.nil? ? "i0" : Plugins.text(param)
      out = call_dll(dll, function, "p#{bgra.unpack("H*")[0]} i#{w} i#{h} #{argument}")
      out.nil? ? nil : out[1][0]
    end

    # Starts a plugin effect; false when no host can run it.
    def start_effect(call, w, h, ms, old, new)
      dll, args = Plugins.split(call)
      reply = request("S #{Plugins.escape(dll)} #{Plugins.hex(args)}00 #{w} #{h} #{ms} " \
                      "#{old.unpack("H*")[0]} #{new.unpack("H*")[0]}")
      !reply.nil? && reply.start_with?("R")
    end

    # The effect's screen, :same as last time, or nil when it has ended.
    def effect_frame
      reply = request("S")
      return :same if !reply.nil? && reply.start_with?("R u")
      pixels(reply)
    end

    def self.hex(text)
      LCF.utf8_to_cp932(text).unpack("H*")[0]
    end

    # A C string argument; the host adds its NUL.
    def self.text(text)
      "p" + hex(text)
    end

    def self.escape(name)
      out = ""
      LCF.utf8_to_cp932(name).each_byte do |b|
        plain = b > 0x20 && b < 0x7f && b != 0x25
        out += plain ? b.chr : "%" + b.to_s(16).rjust(2, "0")
      end
      out
    end

    private

    # The reply, or nil without one. A failed call is logged and is nil too.
    def request(line)
      reply = @transport.nil? ? nil : @transport.request(line)
      return nil if reply.nil?
      reply.split("\n").each { |l| say(l[2, l.size - 2]) if l.start_with?("E ") }
      reply.start_with?("U") || reply.start_with?("E") ? nil : reply
    end

    def say(message)
      return if @said.key?(message)
      @said[message] = true
      $stderr.puts "[NSCR] plugin: #{message}"
    end

    def pixels(reply)
      return nil if reply.nil? || !reply.start_with?("R s")
      [reply[3, reply.size - 3].chomp].pack("H*")
    end

    # [result, { argument index => the bytes the DLL left there }], or nil.
    def call_dll(dll, function, args)
      reply = request("X #{Plugins.escape(dll)} #{function} l #{args}")
      return nil if reply.nil?
      result = 0
      buffers = {}
      reply.split("\n").each do |line|
        if line.start_with?("R ")
          result = Plugins.signed(line[2, line.size - 2].to_i)
        elsif line.start_with?("B ")
          _b, index, bytes = line.split(" ")
          buffers[index.to_i] = [bytes].pack("H*")
        end
      end
      [result, buffers]
    end

    # A call whose last two arguments are the number and text it answers with:
    # [result, number, text].
    def answer(dll, function, args, number, text)
      bytes = LCF.utf8_to_cp932(text)
      bytes = bytes.byteslice(0, TEXT_SIZE - 1) if bytes.bytesize >= TEXT_SIZE
      room = bytes.unpack("H*")[0] + "00" * (TEXT_SIZE - bytes.bytesize)
      at = args.split(" ").size
      out = call_dll(dll, function, "#{args} p#{Plugins.number_hex(number)} p#{room}")
      return nil if out.nil?
      left = out[1][at]
      number = Plugins.number_of(left) unless left.nil?
      left = out[1][at + 1]
      unless left.nil?
        stop = 0
        stop += 1 while stop < left.bytesize && left.getbyte(stop) != 0
        text = LCF.cp932_to_utf8(left.byteslice(0, stop))
      end
      [out[0], number, text]
    end

    def self.signed(v)
      v >= 0x8000_0000 ? v - 0x1_0000_0000 : v
    end

    # A C int's four bytes, low one first.
    def self.number_hex(v)
      out = ""
      4.times { |i| out += ((v >> (8 * i)) & 0xff).to_s(16).rjust(2, "0") }
      out
    end

    def self.number_of(bytes)
      v = 0
      4.times { |i| v += bytes.getbyte(3 - i) << (8 * (3 - i)) }
      signed(v)
    end
  end
end
