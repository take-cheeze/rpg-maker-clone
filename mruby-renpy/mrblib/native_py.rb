# python blocks and `$` lines on nfcxx's nfcast-py (Renpy::NativePy, in the
# gem only when built with RENPY_NATIVE_PY=1) instead of the Ruby
# interpreter in expr.rb; RENPY_NATIVE_PY=1 at run time selects it. Every
# other piece of Python (init blocks, conditions, screens, interpolation)
# stays on the Ruby interpreter, so the store is mirrored: plain values are
# copied into the engine's globals before a block runs or resumes and back
# after; dotted names (config.x, persistent.x) and Ren'Py's functions are
# host objects that read and call into the Ruby side.
module Renpy
  # A dotted name's prefix (renpy, renpy.music, persistent, math) as a
  # Python value: attributes and calls resolve against the store and the
  # Ruby interpreter.
  class NativeNS
    attr_reader :path

    def initialize(path)
      @path = path
    end
  end

  # A screen action made in Python (MainMenu(confirm=True)): its source,
  # which renpy.run hands to the scene's text hooks.
  class NativeAction
    attr_reader :src

    def initialize(src)
      @src = src
    end
  end

  class NativeEngine
    # Returned by the scene's native_py_call when it has no handler.
    UNHANDLED = Object.new
    # Prefixes whose every attribute is a further name (a function).
    OPEN_NAMESPACES = %w[renpy math random itertools store].freeze
    # Ren'Py's callables Python reads as builtins; the Ruby interpreter
    # makes their values.
    BUILTINS = (PyRef::TRANSITION_CALLS + PyRef::CHARACTER_CALLS + %w[Solid]).freeze
    ACTIONS = %w[MainMenu Quit].freeze
    # Objects whose fields are dotted store names, there before any is set.
    HEADS = %w[config persistent preferences gui].freeze
    # Modules only the Ruby interpreter has (pylib.rb): their values cross as
    # host objects, which have no operators, so a block importing one runs there.
    RUBY_MODULES = %w[re datetime os time].freeze

    # The first module of RUBY_MODULES the source imports, else nil.
    def self.ruby_module(src)
      src.each_line do |line|
        t = line.strip
        names = if t.start_with?("import ")
                  t[7..].split(",").map { |n| n.strip.split(" ")[0].to_s }
                elsif t.start_with?("from ")
                  [t[5..].strip.split(" ")[0].to_s]
                else
                  []
                end
        names.each do |n|
          head = n.split(".")[0]
          return head if RUBY_MODULES.include?(head)
        end
      end
      nil
    end

    # Python source for a call's arguments, for the scene's text hooks.
    def self.arg_src(args, kw)
      (args.map { |a| arg_repr(a) } + kw.map { |k, v| "#{k}=#{arg_repr(v)}" }).join(", ")
    end

    def self.arg_repr(v)
      v.is_a?(NativeAction) ? v.src : Expr.repr(v)
    end

    def self.available?
      Renpy.const_defined?(:NativePy) && Renpy::NativePy.enabled?
    end

    # A block's lines ([indent, text]) as one source, dedented.
    def self.source(lines)
      base = lines.map { |l| l[0] }.min || 0
      lines.map { |ind, text| (" " * (ind - base)) + text }.join("\n") + "\n"
    end

    attr_reader :py, :store

    # scene: the RenpyVN::PlayScene whose native_py_call / native_py_say
    # handle the waiting calls; nil outside a game (tests).
    def initialize(store, scene = nil)
      @store = store
      @scene = scene
      @set = []
      @skipped = {}
      @prefixes = {}
      @heads = {}
      @py = Renpy::NativePy.new
      @py.host = lambda { |op, obj, x, y| host(op, obj, x, y) }
      @py.def_builtin("renpy", NativeNS.new("renpy"))
      (BUILTINS + ACTIONS).each { |name| @py.def_builtin(name, NativeNS.new(name)) }
      HEADS.each do |head|
        @heads[head] = true
        @py.def_builtin(head, NativeNS.new(head))
      end
      %w[math random itertools].each { |m| @py.register_module(m, NativeNS.new(m)) }
      @py.register_module("store", NativeNS.new("store"))
      @py.def_builtin("store", NativeNS.new("store"))
    end

    # Store -> globals: what changed on the Ruby side since the last pull.
    def push
      have = @py.globals
      @prefixes = {}
      @store.each do |name, v|
        dot = name.index(".")
        if dot.nil?
          next if have.key?(name) && have[name] == v
          begin
            @py[name] = v
            @skipped.delete(name)
          rescue TypeError, RangeError => e
            @skipped[name] = true
            $stderr.puts "[RENPY-NATIVE] #{name} stays out of Python: #{e.message}"
          end
        else
          head = name[0...dot]
          unless @heads.key?(head) || @store.key?(head)
            @heads[head] = true
            @py.def_builtin(head, NativeNS.new(head))
          end
          p = name
          while (d = p.rindex("."))
            p = p[0...d]
            @prefixes[p] = true
          end
        end
      end
    end

    # Globals -> store; the names that changed go to assigned.
    def pull(assigned)
      sync(assigned)
      assigned.concat(@set)
      @set = []
    end

    def sync(assigned)
      g = @py.globals
      g.each do |name, v|
        next if v.is_a?(NativeNS) || (@store.key?(name) && @store[name] == v)
        @store[name] = v
        assigned.push(name)
      end
      @store.keys.each do |name|
        next if name.include?(".") || @skipped.key?(name) || @py.key?(name)
        @store.delete(name)
        assigned.push(name)
      end
    end

    # print() output, logged as the Ruby interpreter logs it.
    def flush_output
      @py.take_output.split("\n").each { |line| $stderr.puts "[RENPY-PY] print: #{line}" }
    end

    def host(op, obj, x, y)
      case op
      when :getattr then getattr(obj, x)
      when :setattr then setattr(obj, x, y)
      else call(obj, x, y)
      end
    end

    def getattr(obj, name)
      return Python.getattr(obj, name) unless obj.is_a?(NativeNS)
      if obj.path == "store"
        return @store[name] if @store.key?(name)
        return NativePy::NO_ATTR
      end
      path = "#{obj.path}.#{name}"
      return @store[path] if @store.key?(path)
      head = obj.path.split(".")[0]
      return NativeNS.new(path) if @prefixes.key?(path) || OPEN_NAMESPACES.include?(head)
      # An unset persistent field is None in Ren'Py; on the other heads an
      # unknown name is a method (preferences.set_volume).
      return nil if head == "persistent"
      return NativeNS.new(path) if HEADS.include?(head)
      NativePy::NO_ATTR
    rescue ExprError
      NativePy::NO_ATTR
    end

    def setattr(obj, name, v)
      unless obj.is_a?(NativeNS)
        Python.setattr(obj, name, v)
        return nil
      end
      if obj.path == "store"
        # The global too, or the pull after the block would put back the old one.
        @py[name] = v
        @store[name] = v
        @set.push(name)
        return nil
      end
      path = "#{obj.path}.#{name}"
      @store[path] = v
      @set.push(path)
      @scene.native_py_assigned(path) unless @scene.nil?
      nil
    rescue ExprError
      NativePy::NO_ATTR
    end

    # The Ruby side reads the store (a say's [beats]) and may change it, so
    # it is synced both ways around the call.
    def call(obj, args, kw)
      sync(@set)
      r = ruby_call(obj, args, kw)
      push
      r
    end

    def ruby_call(obj, args, kw)
      return NativeAction.new("#{obj.path}(#{NativeEngine.arg_src(args, kw)})") if obj.is_a?(NativeNS) && ACTIONS.include?(obj.path)
      if obj.is_a?(NativeNS)
        unless @scene.nil?
          r = @scene.native_py_call(obj.path, args, kw)
          return r unless r.equal?(UNHANDLED)
        end
        return Expr.call(obj.path, args, @store, kw.to_a)
      end
      return @scene.native_py_say(obj, args, kw) if !@scene.nil? && obj.is_a?(PyRef) && obj.character?
      Python.call_value(obj, args, kw.to_a, @store)
    end
  end

  # A python block on the engine, with PyTask's interface (resume, abandon,
  # assigned) so the scene drives either the same way. A block the engine
  # cannot compile runs on the Ruby interpreter instead (fallback).
  class NativeTask
    def initialize(engine, lines, fallback)
      @engine = engine
      @src = NativeEngine.source(lines)
      @fallback = fallback
      @assigned = []
      @state = :new
      @ruby = nil
    end

    def assigned
      @ruby.nil? ? @assigned : @ruby.assigned
    end

    # Runs the block on to its next wait; true while it waits. value: what
    # the call it waits at returns.
    def resume(value = nil)
      return @ruby.resume(value) unless @ruby.nil?
      return false if @state == :done
      py = @engine.py
      if @state == :new
        return to_ruby("another block is waiting", value) if py.suspended?
        mod = NativeEngine.ruby_module(@src)
        return to_ruby("imports #{mod}", value) unless mod.nil?
        @engine.push
        @state = :running
        r = py.exec(@src, "<python block>")
        return to_ruby("#{r[1]}: #{r[2]}", value) if r[0] == :error && r[1] == "SyntaxError"
      else
        @engine.push
        r = py.resume(value)
      end
      finish(r)
    end

    # Drops the block where it waits: its finally blocks and with exits run.
    def abandon(why)
      return @ruby.abandon(why) unless @ruby.nil?
      if @state == :running && @engine.py.suspended?
        $stderr.puts "[RENPY-NATIVE] python block abandoned (#{why})"
        @engine.py.abandon
        @engine.flush_output
        @engine.pull(@assigned)
      end
      @state = :done
    end

    def to_ruby(why, value)
      $stderr.puts "[RENPY-NATIVE] #{why}; the block runs on the Ruby interpreter"
      @state = :done
      @ruby = @fallback.call
      @ruby.resume(value)
    end

    def finish(r)
      @engine.flush_output
      @engine.pull(@assigned)
      return true if r[0] == :suspended
      @state = :done
      if r[0] == :error
        $stderr.puts "[RENPY-NATIVE] python block stopped: #{r[1]}: #{r[2]}"
        r[3].each { |line| $stderr.puts "[RENPY-NATIVE]   #{line}" }
      else
        $stderr.puts "[RENPY-NATIVE] python block done"
      end
      false
    end
  end
end

class RenpyVN
  class PlayScene
    # The task for a python block on the native engine, or nil for the Ruby
    # interpreter (ruby_task makes that one; a block the engine cannot
    # compile falls back to it).
    def native_py_task(lines, ruby_task)
      return nil unless Renpy::NativeEngine.available?
      # A new store (restart, load) starts a new engine: the old globals hold
      # names the new store does not.
      @native_py = nil if !@native_py.nil? && !@native_py.store.equal?(@store)
      @native_py = Renpy::NativeEngine.new(@store, self) if @native_py.nil?
      Renpy::NativeTask.new(@native_py, lines, ruby_task)
    end

    # The waiting calls of a native block: SUSPEND while the call waits;
    # UNHANDLED for one the Ruby interpreter's own call path takes.
    def native_py_call(path, args, kw)
      case path
      when "renpy.pause"
        delay = kw.key?("delay") ? kw["delay"] : args[0]
        src = delay.nil? ? "" : Renpy::Expr.repr(delay)
        return run_pause(src, "renpy.pause(#{src})", Renpy::Expr.truthy?(kw["hard"])) ? Renpy::NativePy::SUSPEND : false
      when "renpy.say"
        who = kw.key?("who") ? kw.delete("who") : args[0]
        what = kw.key?("what") ? kw.delete("what") : args[1]
        return python_line(native_speaker(who), what, kw, @store) ? Renpy::NativePy::SUSPEND : nil
      when "renpy.jump"
        label = args[0]
        unless label.is_a?(String) && @project.labels.key?(label)
          $stderr.puts "[RENPY] renpy.jump: no label #{Renpy::Expr.repr(label)}"
          return nil
        end
        @py_jump = label
        return Renpy::NativePy::SUSPEND
      end
      hook = python_hook("#{path}(#{Renpy::NativeEngine.arg_src(args, kw)})", @store)
      return Renpy::NativeEngine::UNHANDLED if hook.nil?
      hook.call ? Renpy::NativePy::SUSPEND : nil
    end

    # preferences.x = v from a native block, as run_python does it.
    def native_py_assigned(path)
      pref_assigned(path) if path.start_with?("preferences.")
    end

    # A Character called as a function in a native block.
    def native_py_say(ch, args, kw)
      character_call(ch, args, kw, @store).call ? Renpy::NativePy::SUSPEND : nil
    end

    def native_speaker(who)
      return speaker_of(nil) if who.nil?
      return character_speaker(who) if who.is_a?(Renpy::PyRef) && who.character?
      { name: Renpy::Expr.to_str(who), kind: "adv" }
    end
  end
end
