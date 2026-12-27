// NScripter's Lua (nslua.dll) on nfcast, nfcxx's Lua interpreter, in its
// Lua 5.1 mode. mrblib/lua.rb has the NS.. functions; every one of them comes
// back to it through one block.
#include <mruby.h>
#include <mruby/array.h>
#include <mruby/string.h>
#include <mruby/variable.h>

#include <cmath>
#include <memory>
#include <string>
#include <vector>

#include "nfcast_impl.hpp"

namespace {

using nfcast::Args;
using nfcast::Closure;
using nfcast::Native;
using nfcast::Rets;
using nfcast::State;
using nfcast::Table;
using nfcast::Thrown;
using nfcast::Value;

struct Lua {
  State state;
  mrb_state* mrb = nullptr;
};
std::unique_ptr<Lua> lua;

RClass* lua_module(mrb_state* M) {
  return mrb_module_get(M, "NSLua");
}

mrb_value to_ruby(mrb_state* M, const Value& v, int depth) {
  switch (v.t) {
    case nfcast::T_FALSE:
      return mrb_false_value();
    case nfcast::T_TRUE:
      return mrb_true_value();
    case nfcast::T_INT:
    case nfcast::T_FLT: {
      const double d = v.t == nfcast::T_INT ? double(v.i) : v.d;
      // 31 bits: a small integer in every build
      if (d == std::floor(d) && std::fabs(d) < 0x40000000)
        return mrb_fixnum_value(mrb_int(d));
      return mrb_float_value(M, d);
    }
    case nfcast::T_STR:
      return mrb_str_new(M, v.s()->data(), v.s()->len);
    case nfcast::T_TAB: {
      // the arrays of NSDefSpline; nothing takes a deeper table
      const mrb_value out = mrb_ary_new(M);
      const std::int64_t n = depth > 0 ? 0 : v.tab()->length();
      for (std::int64_t i = 1; i <= n; ++i)
        mrb_ary_push(M, out, to_ruby(M, v.tab()->get_int(i), depth + 1));
      return out;
    }
    default:
      return mrb_nil_value();
  }
}

Value to_lua(State& S, mrb_state* M, mrb_value v) {
  if (mrb_nil_p(v))
    return Value();
  if (mrb_string_p(v))
    return S.strv(std::string(RSTRING_PTR(v), RSTRING_LEN(v)));
  if (mrb_integer_p(v))
    return Value::number(double(mrb_integer(v)));
  if (mrb_float_p(v))
    return Value::number(mrb_float(v));
  return Value::boolean(mrb_test(v));
}

// Any NS.. function: the block's answer is an Array of results, or a String to
// raise as a Lua error. The block rescues everything itself, so no Ruby
// exception goes through the interpreter's frames.
void host_call(State& S, Args a, Rets& r, Native& self) {
  mrb_state* M = lua->mrb;
  const mrb_value args = mrb_ary_new(M);
  for (int i = 0; i < a.n; ++i)
    mrb_ary_push(M, args, to_ruby(M, a.v[i], 0));
  const mrb_value argv[] = {mrb_str_new_cstr(M, self.name), args};
  const mrb_value block = mrb_iv_get(M, mrb_obj_value(lua_module(M)),
                                     mrb_intern_lit(M, "@lua_block"));
  const mrb_value out = mrb_yield_argv(M, block, 2, argv);
  if (mrb_string_p(out))
    S.rt_error(std::string(RSTRING_PTR(out), RSTRING_LEN(out)));
  for (mrb_int i = 0; i < RARRAY_LEN(out); ++i)
    r.push(to_lua(S, M, mrb_ary_ref(M, out, i)));
}

mrb_value message(mrb_state* M, const std::string& text) {
  return mrb_str_new(M, text.data(), mrb_int(text.size()));
}

// _lua_open(names) { |name, args| ... }: a new Lua with those functions.
mrb_value lua_open(mrb_state* M, mrb_value self) {
  mrb_value names, block;
  mrb_get_args(M, "A&", &names, &block);
  mrb_iv_set(M, self, mrb_intern_lit(M, "@lua_block"), block);
  lua.reset(new Lua);
  lua->mrb = M;
  lua->state.lua51 = true;
  // LuaJIT's words, such as `continue`, stay names
  lua->state.ext_syntax = false;
  lua->state.open_libs();
  for (mrb_int i = 0; i < RARRAY_LEN(names); ++i) {
    const mrb_value name = mrb_ary_ref(M, names, i);
    nfcast::register_function(
        lua->state, lua->state.globals, "",
        std::string(RSTRING_PTR(name), RSTRING_LEN(name)).c_str(), host_call);
  }
  return mrb_nil_value();
}

// _lua_run(source, chunk name): nil, or the error.
mrb_value lua_run(mrb_state* M, mrb_value) {
  mrb_value source, name;
  mrb_get_args(M, "SS", &source, &name);
  std::string error;
  {
    State& S = lua->state;
    Closure* chunk =
        S.load(std::string(RSTRING_PTR(source), RSTRING_LEN(source)),
               std::string(RSTRING_PTR(name), RSTRING_LEN(name)), &error);
    if (chunk) {
      try {
        Rets out;
        S.call(Value::function(chunk), nullptr, 0, out);
        return mrb_nil_value();
      } catch (const Thrown& e) {
        error = S.tostring(e.v);
      }
    }
  }
  return message(M, error);
}

// _lua_call(function, args): [true, results..], [false, error], or nil without
// such a function.
mrb_value lua_call(mrb_state* M, mrb_value) {
  mrb_value name, args;
  mrb_get_args(M, "SA", &name, &args);
  State& S = lua->state;
  const Value function = S.globals->get_str(
      S.str(std::string(RSTRING_PTR(name), RSTRING_LEN(name))));
  if (function.t != nfcast::T_FUN)
    return mrb_nil_value();
  const mrb_value out = mrb_ary_new(M);
  // the arguments are roots until the call has them on its stack
  const std::size_t roots = S.extra_roots.size();
  const mrb_int n = RARRAY_LEN(args);
  for (mrb_int i = 0; i < n; ++i)
    S.extra_roots.push_back(to_lua(S, M, mrb_ary_ref(M, args, i)));
  std::string error;
  bool ok = true;
  try {
    std::vector<Value> argv(S.extra_roots.begin() + roots, S.extra_roots.end());
    Rets results;
    S.call(function, argv.data(), int(argv.size()), results);
    mrb_ary_push(M, out, mrb_true_value());
    for (int i = 0; i < results.n; ++i)
      mrb_ary_push(M, out, to_ruby(M, results.p[i], 0));
  } catch (const Thrown& e) {
    error = S.tostring(e.v);
    ok = false;
  }
  S.extra_roots.resize(roots);
  if (!ok) {
    mrb_ary_push(M, out, mrb_false_value());
    mrb_ary_push(M, out, message(M, error));
  }
  return out;
}

}  // namespace

void nscr_init_draw(mrb_state* M);  // nsdraw.cxx

extern "C" void mrb_mruby_nscr_gem_init(mrb_state* M) {
  nscr_init_draw(M);
  RClass* module = mrb_define_module(M, "NSLua");
  mrb_define_module_function(M, module, "_lua_open", lua_open,
                             MRB_ARGS_REQ(1) | MRB_ARGS_BLOCK());
  mrb_define_module_function(M, module, "_lua_run", lua_run, MRB_ARGS_REQ(2));
  mrb_define_module_function(M, module, "_lua_call", lua_call, MRB_ARGS_REQ(2));
}
