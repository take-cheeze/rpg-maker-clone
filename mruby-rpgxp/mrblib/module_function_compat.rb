# In a file of its own, loaded before rgss_library.rb: an mrbbc build leaves it out, as mrbbc follows a bare
# module_function itself, and a program's own Module#private stops it from lowering `private` in `class << self`.
#
# Ruby's own bare (argument-less) `module_function` — CRuby's "declaration
# mode", where every `def` that follows in the same scope becomes both a
# private instance method and a public singleton method. This mruby version
# ships the explicit-argument form (`module_function :name`, converting an
# already-defined method — 3rd/mruby/src/class.c's `mrb_mod_module_function`)
# but the bare form is a documented no-op there: `if (argc == 0) { /* set
# MODFUNC SCOPE if implemented */ return mod; }`. A module built entirely
# under a bare declaration — e.g. a bundled error-log utility whose public
# entry point is only ever reachable as `TKG::ErrorLog.save(...)` — silently
# defines no singleton methods at all, so the first call raises NoMethodError
# and ends the whole script host.
#
# Reimplemented here without touching the vendored mruby core: mruby's
# `method_added` hook *does* fire reliably for every `def` (the VM checks
# whether it is still the built-in no-op before bothering to call it — see
# `mrb_method_added` — so overriding it here has no cost for classes that
# never trigger it), and the explicit-argument form already promotes an
# existing method correctly. So `module_function` with no arguments just
# flips a per-module flag, and `method_added` — called after the method is
# already registered — hands the newly-added name to the real
# explicit-argument path to promote it, exactly mirroring what CRuby does in
# one step. `private`/`public` with no arguments (which this mruby build
# implements correctly, via the same kind of scope tracking CRuby uses —
# `find_visibility_scope` in class.c) end the declaration the same way they
# do in CRuby, so a script that returns to normal instance methods after its
# module-function block is not stuck being module_function forever.
#
# What this does not reproduce: CRuby's version is a true lexical-scope
# state (reset on leaving the enclosing `module`/`class` body), where this is
# a per-module flag that persists until explicitly turned off. A script that
# reopens the *same* module later in the bundle, defining ordinary instance
# methods without an intervening bare `private`, would see those wrongly
# promoted too — a real gap, but a narrow one: RGSS scripts overwhelmingly
# write a `module_function` block as one contiguous run, the way the bundled
# utility this was found against does.
unless Module.method_defined?(:__mrb_native_module_function)
  class Module
    alias_method :__mrb_native_module_function, :module_function

    def module_function(*syms)
      if syms.empty?
        @__mrb_module_function_scope = true
        self
      else
        @__mrb_module_function_scope = false
        __mrb_native_module_function(*syms)
      end
    end

    alias_method :__mrb_native_private, :private
    def private(*syms)
      @__mrb_module_function_scope = false if syms.empty?
      __mrb_native_private(*syms)
    end

    alias_method :__mrb_native_public, :public
    def public(*syms)
      @__mrb_module_function_scope = false if syms.empty?
      __mrb_native_public(*syms)
    end

    def method_added(name)
      __mrb_native_module_function(name) if @__mrb_module_function_scope
    end

    # `module_function`/`private`/`public`/`method_added` are all private
    # methods on `Module` in real Ruby (so e.g. `some_mod.private(:x)` from
    # outside does not work); `def` here defaulted the overrides above to
    # public, so restore that. This call goes through the override (explicit
    # symbols, so it forwards straight to `__mrb_native_private`), which sets
    # real visibility either way — the fix applies regardless of which
    # `private` answers it.
    private :module_function, :private, :public, :method_added
  end
end
