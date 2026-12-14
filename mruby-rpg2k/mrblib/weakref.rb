# WeakRef for the builds that have none. mrbbc has a builtin WeakRef (a reference counter, which needs the reference to be
# weak to free a cycle); the closed build and the plain mruby VM trace their objects, so a cycle is freed without one, and
# the reference there holds its object. The same API everywhere: __getobj__ answers the object, weakref_alive? is true.
unless defined?(WeakRef)
  class WeakRef
    def initialize(obj)
      @obj = obj
    end

    def __getobj__
      @obj
    end

    def weakref_alive?
      true
    end
  end
end
