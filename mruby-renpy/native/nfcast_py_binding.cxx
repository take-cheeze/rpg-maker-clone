// Renpy::NativePy: nfcxx's nfcast-py (3rd/nfcxx/lib/ast/py) as an mruby
// class, built only with RENPY_NATIVE_PY=1 (mrbgem.rake). Values cross by
// copy (nil, bool, int, float, str, list/tuple/set as Array, dict as Hash);
// any other Ruby object enters Python as a host object whose attribute
// reads, writes and calls go to the Ruby proc given to #host=, and comes
// back to Ruby as itself.
#include <mruby.h>
#include <mruby/array.h>
#include <mruby/class.h>
#include <mruby/data.h>
#include <mruby/error.h>
#include <mruby/hash.h>
// internal.h (the bigint API) has no C++ linkage block of its own.
MRB_BEGIN_DECL
#include <mruby/internal.h>
MRB_END_DECL
#include <mruby/presym.h>
#include <mruby/string.h>
#include <mruby/variable.h>

#include <cstdint>
#include <cstdlib>
#include <string>
#include <unordered_map>
#include <vector>

#include "nfcast_py.hpp"

namespace {

namespace py = nfcast::py;

// Containers deeper than this are refused rather than recursed into (a Ruby
// Array that holds itself would never end).
constexpr int kMaxDepth = 64;

struct Binding;

// What a host object's data points at: its slot in the owner's @roots
// Array (the Ruby GC root of every object Python holds) and its key in
// Binding::wrapped.
struct Wrapped {
  int slot;
  void* key;
};

struct RubyClass : py::HostClass {
  Binding* b = nullptr;
  RubyClass() { name = "ruby"; }
  bool getattr(py::State& S,
               py::Value self,
               std::string_view name,
               py::Value& out) override;
  bool setattr(py::State& S,
               py::Value self,
               std::string_view name,
               py::Value v) override;
  py::NRes call(py::State& S, py::Value self, const py::CallArgs& a) override;
  void finalize(void* data) override;
  std::string repr(py::State& S, py::Value self) override;
};

struct Binding {
  mrb_state* M;
  RObject* owner;  // the Renpy::NativePy object; it frees this Binding
  bool closing = false;
  py::Task* task = nullptr;
  std::string output;  // print() text not yet taken by #take_output
  std::vector<int> free_slots;
  int next_slot = 0;
  // One host object per Ruby object, so `is` and == see one value. A raw
  // Value is safe here: finalize erases the entry when Python frees it.
  std::unordered_map<void*, py::Value> wrapped;
  RubyClass cls;  // before S: a host class must outlive its State
  py::State S;

  Binding(mrb_state* m, RObject* o) : M(m), owner(o) {
    cls.b = this;
    S.out = [this](std::string_view s) { output.append(s.data(), s.size()); };
  }
  ~Binding() { closing = true; }

  mrb_value self() const { return mrb_obj_value(owner); }
  mrb_value roots() const { return mrb_iv_get(M, self(), MRB_IVSYM(roots)); }
};

void binding_free(mrb_state*, void* p) {
  Binding* b = static_cast<Binding*>(p);
  if (b == nullptr)
    return;
  // The State's destructor finalizes every host object; finalize must not
  // touch Ruby objects the sweep may already have freed.
  b->closing = true;
  delete b;
}

const mrb_data_type binding_type = {"Renpy::NativePy", binding_free};

Binding* get_binding(mrb_state* M, mrb_value self) {
  Binding* b = static_cast<Binding*>(mrb_data_get_ptr(M, self, &binding_type));
  if (b == nullptr)
    mrb_raise(M, mrb_exc_get_id(M, MRB_SYM(RuntimeError)),
              "Renpy::NativePy is not initialized");
  return b;
}

// ---- Ruby -> Python
// -----------------------------------------------------------------------------------------------

py::Value wrap(Binding* b, mrb_value v) {
  void* key = mrb_ptr(v);
  auto it = b->wrapped.find(key);
  if (it != b->wrapped.end())
    return it->second;
  int slot;
  if (b->free_slots.empty()) {
    slot = b->next_slot++;
  } else {
    slot = b->free_slots.back();
    b->free_slots.pop_back();
  }
  mrb_ary_set(b->M, b->roots(), slot, v);
  py::Value h = b->S.host_object(&b->cls, new Wrapped{slot, key});
  b->wrapped[key] = h;
  return h;
}

// Ruby value to Python. False (with ERR set) for a container too deep or a
// Hash key Python cannot hash. Raises nothing, so it is safe inside a hook.
bool to_py(Binding* b,
           mrb_value v,
           py::Value& out,
           std::string& err,
           int depth = 0) {
  mrb_state* M = b->M;
  py::State& S = b->S;
  if (depth > kMaxDepth) {
    err = "value nested deeper than 64 containers (a cycle?)";
    return false;
  }
  switch (mrb_type(v)) {
    case MRB_TT_FALSE:
      out = mrb_nil_p(v) ? py::Value::none() : py::Value::boolean(false);
      return true;
    case MRB_TT_TRUE:
      out = py::Value::boolean(true);
      return true;
    case MRB_TT_INTEGER:
      out = py::Value::integer(static_cast<std::int64_t>(mrb_integer(v)));
      return true;
#ifdef MRB_USE_BIGINT
    case MRB_TT_BIGINT: {
      // Python ints are 64-bit here. A 32-bit mrb_int makes every value past
      // 31 bits a bigint, so those must come through as ints, not floats.
#ifndef MRB_NO_FLOAT
      mrb_float f = mrb_bint_as_float(M, v);
      if (f >= -9223372036854775808.0 && f < 9223372036854775808.0) {
        out = py::Value::integer(mrb_bint_as_int64(M, v));
      } else {
        out = py::Value::number(f);
      }
#else
      out = py::Value::integer(mrb_bint_as_int64(M, v));
#endif
      return true;
    }
#endif
#ifndef MRB_NO_FLOAT
    case MRB_TT_FLOAT:
      out = py::Value::number(mrb_float(v));
      return true;
#endif
    case MRB_TT_STRING:
      out = S.str(std::string_view(RSTRING_PTR(v),
                                   static_cast<std::size_t>(RSTRING_LEN(v))));
      return true;
    case MRB_TT_SYMBOL: {
      mrb_int len;
      const char* name = mrb_sym_name_len(M, mrb_symbol(v), &len);
      out = S.str(std::string_view(name, static_cast<std::size_t>(len)));
      return true;
    }
    case MRB_TT_ARRAY: {
      py::Value list = S.list();
      for (mrb_int i = 0; i < RARRAY_LEN(v); i++) {
        py::Value e;
        if (!to_py(b, mrb_ary_ref(M, v, i), e, err, depth + 1))
          return false;
        S.list_append(list, e);
      }
      out = list;
      return true;
    }
    case MRB_TT_HASH: {
      py::Value d = S.dict();
      int ai = mrb_gc_arena_save(M);
      mrb_value keys = mrb_hash_keys(M, v);
      for (mrb_int i = 0; i < RARRAY_LEN(keys); i++) {
        mrb_value k = mrb_ary_ref(M, keys, i);
        py::Value pk, pv;
        if (!to_py(b, k, pk, err, depth + 1) ||
            !to_py(b, mrb_hash_get(M, v, k), pv, err, depth + 1)) {
          mrb_gc_arena_restore(M, ai);
          return false;
        }
        if (!S.dict_set(d, pk, pv)) {
          err = "unhashable dict key of type " + S.type_name(pk);
          mrb_gc_arena_restore(M, ai);
          return false;
        }
      }
      mrb_gc_arena_restore(M, ai);
      out = d;
      return true;
    }
    default:
      if (mrb_immediate_p(v)) {
        err = std::string("no Python value for a ") + mrb_obj_classname(M, v);
        return false;
      }
      out = wrap(b, v);
      return true;
  }
}

// ---- Python -> Ruby
// -----------------------------------------------------------------------------------------------

// Python value to Ruby. STRICT refuses what has no Ruby form (functions,
// classes, instances...); otherwise those come over as their repr. False
// with ERR set when refused. Raises nothing but NoMemoryError.
bool to_rb(Binding* b,
           py::Value v,
           mrb_value& out,
           std::string& err,
           bool strict,
           int depth = 0) {
  mrb_state* M = b->M;
  py::State& S = b->S;
  if (depth > kMaxDepth) {
    err = "value nested deeper than 64 containers (a cycle?)";
    return false;
  }
  switch (S.kind(v)) {
    case py::Kind::None:
      out = mrb_nil_value();
      return true;
    case py::Kind::Bool:
      out = mrb_bool_value(v.i != 0);
      return true;
    case py::Kind::Int:
      // On a 32-bit mrb_int (wasm, PSP, Wio) values past 31 bits never pass
      // through a C mrb_int: a bigint where the build has one, else a float.
      if (v.i >= MRB_INT_MIN && v.i <= MRB_INT_MAX) {
        out = mrb_int_value(M, static_cast<mrb_int>(v.i));
        return true;
      }
#if defined(MRB_USE_BIGINT)
      out = mrb_bint_new_int64(M, v.i);
      return true;
#elif !defined(MRB_NO_FLOAT)
      out = mrb_float_value(M, static_cast<mrb_float>(v.i));
      return true;
#else
      err = "int " + S.repr(v) + " does not fit this build's Integer";
      return false;
#endif
    case py::Kind::Float:
#ifndef MRB_NO_FLOAT
      out = mrb_float_value(M, static_cast<mrb_float>(v.d));
      return true;
#else
      err = "this build has no Float";
      return false;
#endif
    case py::Kind::Str: {
      std::string_view s = S.str_view(v);
      out = mrb_str_new(M, s.data(), static_cast<mrb_int>(s.size()));
      return true;
    }
    case py::Kind::List:
    case py::Kind::Tuple: {
      std::size_t n = S.len(v);
      mrb_value a = mrb_ary_new_capa(M, static_cast<mrb_int>(n));
      int ai = mrb_gc_arena_save(M);
      for (std::size_t i = 0; i < n; i++) {
        mrb_value e;
        if (!to_rb(b, S.item(v, i), e, err, strict, depth + 1))
          return false;
        mrb_ary_push(M, a, e);
        mrb_gc_arena_restore(M, ai);
      }
      out = a;
      return true;
    }
    case py::Kind::Set:
    case py::Kind::Dict: {
      bool is_set = S.kind(v) == py::Kind::Set;
      mrb_value r = is_set ? mrb_ary_new(M) : mrb_hash_new(M);
      int ai = mrb_gc_arena_save(M);
      bool ok = true;
      S.items(v, [&](py::Value k, py::Value e) {
        if (!ok)
          return;
        mrb_value rk, re;
        if (!to_rb(b, k, rk, err, strict, depth + 1)) {
          ok = false;
          return;
        }
        if (is_set) {
          mrb_ary_push(M, r, rk);
        } else {
          if (!to_rb(b, e, re, err, strict, depth + 1)) {
            ok = false;
            return;
          }
          mrb_hash_set(M, r, rk, re);
        }
        mrb_gc_arena_restore(M, ai);
      });
      if (!ok)
        return false;
      out = r;
      return true;
    }
    case py::Kind::Host:
      if (S.host_class(v) == &b->cls) {
        Wrapped* w = static_cast<Wrapped*>(S.host_data(v));
        out = mrb_ary_ref(M, b->roots(), w->slot);
        return true;
      }
      break;
    default:
      break;
  }
  if (strict) {
    err = "no Ruby value for a Python " + S.type_name(v);
    return false;
  }
  std::string r = S.repr(v);
  out = mrb_str_new(M, r.data(), static_cast<mrb_int>(r.size()));
  return true;
}

// ---- calling Ruby from Python
// -------------------------------------------------------------------------------------

struct HostCall {
  mrb_value proc;
  mrb_value argv[4];
  mrb_int argc;
};

mrb_value host_call_body(mrb_state* M, void* p) {
  HostCall* c = static_cast<HostCall*>(p);
  return mrb_funcall_argv(M, c->proc, MRB_SYM(call), c->argc, c->argv);
}

mrb_value message_body(mrb_state* M, void* p) {
  mrb_value exc = *static_cast<mrb_value*>(p);
  return mrb_funcall_argv(M, exc, MRB_SYM(message), 0, nullptr);
}

// Runs @host.call(op, obj, x, y) (always four arguments: a lambda checks) with
// Ruby errors caught: a Ruby exception must not unwind through the evaluator's
// frames. False with the Python RuntimeError raised when it failed.
bool host_call(Binding* b,
               mrb_sym op,
               mrb_value obj,
               mrb_value x,
               mrb_value y,
               mrb_value& out) {
  mrb_state* M = b->M;
  HostCall c;
  c.proc = mrb_iv_get(M, b->self(), MRB_IVSYM(host));
  if (mrb_nil_p(c.proc)) {
    b->S.error("RuntimeError", "Renpy::NativePy has no host proc");
    return false;
  }
  c.argv[0] = mrb_symbol_value(op);
  c.argv[1] = obj;
  c.argv[2] = x;
  c.argv[3] = y;
  c.argc = 4;
  mrb_bool failed = FALSE;
  out = mrb_protect_error(M, host_call_body, &c, &failed);
  if (!failed)
    return true;
  mrb_value exc = out;
  std::string msg = mrb_obj_classname(M, exc);
  mrb_bool bad = FALSE;
  mrb_value m = mrb_protect_error(M, message_body, &exc, &bad);
  if (!bad && mrb_string_p(m))
    msg += ": " + std::string(RSTRING_PTR(m),
                              static_cast<std::size_t>(RSTRING_LEN(m)));
  b->S.error("RuntimeError", msg);
  return false;
}

mrb_value const_of(mrb_state* M, mrb_sym name) {
  RClass* renpy = mrb_module_get_id(M, MRB_SYM(Renpy));
  RClass* cls = mrb_class_get_under_id(M, renpy, MRB_SYM(NativePy));
  return mrb_const_get(M, mrb_obj_value(cls), name);
}

bool RubyClass::getattr(py::State& S,
                        py::Value self,
                        std::string_view name,
                        py::Value& out) {
  mrb_state* M = b->M;
  int ai = mrb_gc_arena_save(M);
  mrb_value obj = mrb_ary_ref(M, b->roots(),
                              static_cast<Wrapped*>(S.host_data(self))->slot);
  mrb_value r;
  bool ok =
      host_call(b, MRB_SYM(getattr), obj,
                mrb_str_new(M, name.data(), static_cast<mrb_int>(name.size())),
                mrb_nil_value(), r);
  if (ok && mrb_obj_equal(M, r, const_of(M, MRB_SYM(NO_ATTR))))
    ok = false;  // AttributeError
  else if (ok) {
    std::string err;
    if (!to_py(b, r, out, err)) {
      S.error("TypeError", err);
      ok = false;
    }
  }
  mrb_gc_arena_restore(M, ai);
  return ok;
}

bool RubyClass::setattr(py::State& S,
                        py::Value self,
                        std::string_view name,
                        py::Value v) {
  mrb_state* M = b->M;
  int ai = mrb_gc_arena_save(M);
  mrb_value obj = mrb_ary_ref(M, b->roots(),
                              static_cast<Wrapped*>(S.host_data(self))->slot);
  std::string err;
  mrb_value rv, r;
  bool ok = to_rb(b, v, rv, err, false);
  if (!ok)
    S.error("TypeError", err);
  ok = ok &&
       host_call(b, MRB_SYM(setattr), obj,
                 mrb_str_new(M, name.data(), static_cast<mrb_int>(name.size())),
                 rv, r);
  if (ok && mrb_obj_equal(M, r, const_of(M, MRB_SYM(NO_ATTR))))
    ok = false;
  mrb_gc_arena_restore(M, ai);
  return ok;
}

py::NRes RubyClass::call(py::State& S, py::Value self, const py::CallArgs& a) {
  mrb_state* M = b->M;
  int ai = mrb_gc_arena_save(M);
  mrb_value obj = mrb_ary_ref(M, b->roots(),
                              static_cast<Wrapped*>(S.host_data(self))->slot);
  mrb_value args = mrb_ary_new_capa(M, a.npos);
  mrb_value kw = mrb_hash_new(M);
  std::string err;
  for (int i = 0; i < a.npos; i++) {
    mrb_value e;
    if (!to_rb(b, a.pos[i], e, err, false)) {
      mrb_gc_arena_restore(M, ai);
      return S.error("TypeError", err);
    }
    mrb_ary_push(M, args, e);
  }
  for (int i = 0; i < a.nkw; i++) {
    std::string_view k = S.str_view(a.kwnames[i]);
    mrb_value e;
    if (!to_rb(b, a.kwvals[i], e, err, false)) {
      mrb_gc_arena_restore(M, ai);
      return S.error("TypeError", err);
    }
    mrb_hash_set(M, kw,
                 mrb_str_new(M, k.data(), static_cast<mrb_int>(k.size())), e);
  }
  mrb_value r;
  py::NRes res = py::NRes::err();
  if (host_call(b, MRB_SYM(call), obj, args, kw, r)) {
    py::Value pv;
    if (mrb_obj_equal(M, r, const_of(M, MRB_SYM(SUSPEND))))
      res = py::NRes::suspend();
    else if (to_py(b, r, pv, err))
      res = py::NRes::ret(pv);
    else
      res = S.error("TypeError", err);
  }
  mrb_gc_arena_restore(M, ai);
  return res;
}

void RubyClass::finalize(void* data) {
  Wrapped* w = static_cast<Wrapped*>(data);
  if (!b->closing) {
    b->wrapped.erase(w->key);
    mrb_ary_set(b->M, b->roots(), w->slot, mrb_nil_value());
    b->free_slots.push_back(w->slot);
  }
  delete w;
}

std::string RubyClass::repr(py::State& S, py::Value self) {
  mrb_value obj = mrb_ary_ref(b->M, b->roots(),
                              static_cast<Wrapped*>(S.host_data(self))->slot);
  return std::string("<ruby ") + mrb_obj_classname(b->M, obj) + ">";
}

// ---- the Ruby class
// -----------------------------------------------------------------------------------------------

// [:done, value] / [:suspended] / [:error, type, message, traceback]; a
// suspended result keeps its task for #resume, #throw and #abandon.
mrb_value result_value(mrb_state* M, Binding* b, const py::Result& r) {
  b->task = nullptr;
  if (r.status == py::Result::Suspended) {
    b->task = r.task;
    mrb_value v = mrb_symbol_value(MRB_SYM(suspended));
    return mrb_ary_new_from_values(M, 1, &v);
  }
  if (r.status == py::Result::Done) {
    std::string err;
    mrb_value v[2] = {mrb_symbol_value(MRB_SYM(done)), mrb_nil_value()};
    if (!to_rb(b, r.value, v[1], err, false))
      mrb_raise(M, mrb_exc_get_id(M, MRB_SYM(RangeError)), err.c_str());
    return mrb_ary_new_from_values(M, 2, v);
  }
  mrb_value tb = mrb_ary_new(M);
  for (const std::string& line : r.traceback)
    mrb_ary_push(
        M, tb, mrb_str_new(M, line.data(), static_cast<mrb_int>(line.size())));
  mrb_value v[4] = {
      mrb_symbol_value(MRB_SYM(error)),
      mrb_str_new(M, r.exc_type.data(),
                  static_cast<mrb_int>(r.exc_type.size())),
      mrb_str_new(M, r.message.data(), static_cast<mrb_int>(r.message.size())),
      tb};
  return mrb_ary_new_from_values(M, 4, v);
}

void need_idle(mrb_state* M, Binding* b) {
  if (b->task != nullptr)
    mrb_raise(
        M, mrb_exc_get_id(M, MRB_SYM(RuntimeError)),
        "Renpy::NativePy: a task is suspended; resume or abandon it first");
}

void need_task(mrb_state* M, Binding* b) {
  if (b->task == nullptr)
    mrb_raise(M, mrb_exc_get_id(M, MRB_SYM(RuntimeError)),
              "Renpy::NativePy: no suspended task");
}

py::Value py_arg(mrb_state* M, Binding* b, mrb_value v) {
  py::Value out;
  std::string err;
  if (!to_py(b, v, out, err))
    mrb_raise(M, mrb_exc_get_id(M, MRB_SYM(TypeError)), err.c_str());
  return out;
}

mrb_value np_initialize(mrb_state* M, mrb_value self) {
  Binding* old = static_cast<Binding*>(DATA_PTR(self));
  if (old != nullptr)
    binding_free(M, old);
  mrb_data_init(self, nullptr, &binding_type);
  mrb_iv_set(M, self, MRB_IVSYM(roots), mrb_ary_new(M));
  mrb_iv_set(M, self, MRB_IVSYM(host), mrb_nil_value());
  mrb_data_init(self, new Binding(M, mrb_obj_ptr(self)), &binding_type);
  return self;
}

mrb_value np_set_host(mrb_state* M, mrb_value self) {
  mrb_value proc;
  mrb_get_args(M, "o", &proc);
  mrb_iv_set(M, self, MRB_IVSYM(host), proc);
  return proc;
}

mrb_value run_source(mrb_state* M, mrb_value self, bool expression) {
  Binding* b = get_binding(M, self);
  const char* src;
  mrb_int len;
  const char* fname = "<string>";
  mrb_int flen = 8;
  mrb_get_args(M, "s|s", &src, &len, &fname, &flen);
  need_idle(M, b);
  std::string_view s(src, static_cast<std::size_t>(len)),
      f(fname, static_cast<std::size_t>(flen));
  return result_value(M, b, expression ? b->S.eval(s, f) : b->S.exec(s, f));
}

mrb_value np_exec(mrb_state* M, mrb_value self) {
  return run_source(M, self, false);
}
mrb_value np_eval(mrb_state* M, mrb_value self) {
  return run_source(M, self, true);
}

mrb_value np_resume(mrb_state* M, mrb_value self) {
  Binding* b = get_binding(M, self);
  mrb_value v = mrb_nil_value();
  mrb_get_args(M, "|o", &v);
  need_task(M, b);
  py::Value pv = py_arg(M, b, v);
  py::Task* t = b->task;
  b->task = nullptr;
  return result_value(M, b, b->S.resume(t, pv));
}

mrb_value np_throw(mrb_state* M, mrb_value self) {
  Binding* b = get_binding(M, self);
  const char *type, *msg;
  mrb_int tlen, mlen;
  mrb_get_args(M, "ss", &type, &tlen, &msg, &mlen);
  need_task(M, b);
  py::Task* t = b->task;
  b->task = nullptr;
  return result_value(M, b,
                      b->S.throw_into(t, std::string_view(type, tlen),
                                      std::string_view(msg, mlen)));
}

mrb_value np_abandon(mrb_state* M, mrb_value self) {
  Binding* b = get_binding(M, self);
  py::Task* t = b->task;
  b->task = nullptr;
  if (t != nullptr)
    b->S.abandon(t);
  return mrb_bool_value(t != nullptr);
}

mrb_value np_suspended_p(mrb_state* M, mrb_value self) {
  return mrb_bool_value(get_binding(M, self)->task != nullptr);
}

mrb_value np_aref(mrb_state* M, mrb_value self) {
  Binding* b = get_binding(M, self);
  const char* name;
  mrb_int len;
  mrb_get_args(M, "s", &name, &len);
  py::Value v = b->S.get_global(std::string_view(name, len));
  if (v.is_null())
    return mrb_nil_value();
  mrb_value out;
  std::string err;
  if (!to_rb(b, v, out, err, false))
    mrb_raise(M, mrb_exc_get_id(M, MRB_SYM(RangeError)), err.c_str());
  return out;
}

mrb_value np_aset(mrb_state* M, mrb_value self) {
  Binding* b = get_binding(M, self);
  const char* name;
  mrb_int len;
  mrb_value v;
  mrb_get_args(M, "so", &name, &len, &v);
  b->S.set_global(std::string_view(name, len), py_arg(M, b, v));
  return v;
}

mrb_value np_key_p(mrb_state* M, mrb_value self) {
  Binding* b = get_binding(M, self);
  const char* name;
  mrb_int len;
  mrb_get_args(M, "s", &name, &len);
  return mrb_bool_value(
      !b->S.get_global(std::string_view(name, len)).is_null());
}

mrb_value np_delete(mrb_state* M, mrb_value self) {
  Binding* b = get_binding(M, self);
  const char* name;
  mrb_int len;
  mrb_get_args(M, "s", &name, &len);
  b->S.del_global(std::string_view(name, len));
  return mrb_nil_value();
}

// The globals that have a Ruby value, as a Hash (functions, classes and
// other Python-only values stay out).
mrb_value np_globals(mrb_state* M, mrb_value self) {
  Binding* b = get_binding(M, self);
  mrb_value h = mrb_hash_new(M);
  int ai = mrb_gc_arena_save(M);
  b->S.items(b->S.globals(), [&](py::Value k, py::Value v) {
    mrb_value rv;
    std::string err;
    if (b->S.kind(k) != py::Kind::Str || !to_rb(b, v, rv, err, true))
      return;
    std::string_view name = b->S.str_view(k);
    mrb_hash_set(M, h,
                 mrb_str_new(M, name.data(), static_cast<mrb_int>(name.size())),
                 rv);
    mrb_gc_arena_restore(M, ai);
  });
  return h;
}

mrb_value np_def_builtin(mrb_state* M, mrb_value self) {
  Binding* b = get_binding(M, self);
  const char* name;
  mrb_int len;
  mrb_value v;
  mrb_get_args(M, "so", &name, &len, &v);
  b->S.def_builtin(std::string_view(name, len), py_arg(M, b, v));
  return v;
}

mrb_value np_register_module(mrb_state* M, mrb_value self) {
  Binding* b = get_binding(M, self);
  const char* name;
  mrb_int len;
  mrb_value v;
  mrb_get_args(M, "so", &name, &len, &v);
  b->S.register_module(std::string_view(name, len), py_arg(M, b, v));
  return v;
}

mrb_value np_take_output(mrb_state* M, mrb_value self) {
  Binding* b = get_binding(M, self);
  mrb_value s =
      mrb_str_new(M, b->output.data(), static_cast<mrb_int>(b->output.size()));
  b->output.clear();
  return s;
}

mrb_value np_collect(mrb_state* M, mrb_value self) {
  get_binding(M, self)->S.collect();
  return mrb_nil_value();
}

// The run-time half of the switch: RENPY_NATIVE_PY=1 in the environment.
mrb_value np_s_enabled_p(mrb_state*, mrb_value) {
  const char* e = getenv("RENPY_NATIVE_PY");
  return mrb_bool_value(e != nullptr && e[0] == '1' && e[1] == '\0');
}

}  // namespace

extern "C" void mrb_mruby_renpy_gem_init(mrb_state* M) {
  RClass* renpy = mrb_define_module_id(M, MRB_SYM(Renpy));
  RClass* c =
      mrb_define_class_under_id(M, renpy, MRB_SYM(NativePy), M->object_class);
  MRB_SET_INSTANCE_TT(c, MRB_TT_DATA);
  // Returned by the host proc: the Python call waits (the task suspends),
  // or the attribute does not exist (AttributeError).
  mrb_define_const_id(M, c, MRB_SYM(SUSPEND),
                      mrb_obj_new(M, M->object_class, 0, nullptr));
  mrb_define_const_id(M, c, MRB_SYM(NO_ATTR),
                      mrb_obj_new(M, M->object_class, 0, nullptr));
  mrb_define_class_method_id(M, c, MRB_SYM_Q(enabled), np_s_enabled_p,
                             MRB_ARGS_NONE());
  mrb_define_method_id(M, c, MRB_SYM(initialize), np_initialize,
                       MRB_ARGS_NONE());
  mrb_define_method_id(M, c, MRB_SYM_E(host), np_set_host, MRB_ARGS_REQ(1));
  mrb_define_method_id(M, c, MRB_SYM(exec), np_exec, MRB_ARGS_ARG(1, 1));
  mrb_define_method_id(M, c, MRB_SYM(eval), np_eval, MRB_ARGS_ARG(1, 1));
  mrb_define_method_id(M, c, MRB_SYM(resume), np_resume, MRB_ARGS_OPT(1));
  mrb_define_method_id(M, c, MRB_SYM(throw), np_throw, MRB_ARGS_REQ(2));
  mrb_define_method_id(M, c, MRB_SYM(abandon), np_abandon, MRB_ARGS_NONE());
  mrb_define_method_id(M, c, MRB_SYM_Q(suspended), np_suspended_p,
                       MRB_ARGS_NONE());
  mrb_define_method_id(M, c, MRB_OPSYM(aref), np_aref, MRB_ARGS_REQ(1));
  mrb_define_method_id(M, c, MRB_OPSYM(aset), np_aset, MRB_ARGS_REQ(2));
  mrb_define_method_id(M, c, MRB_SYM_Q(key), np_key_p, MRB_ARGS_REQ(1));
  mrb_define_method_id(M, c, MRB_SYM(delete), np_delete, MRB_ARGS_REQ(1));
  mrb_define_method_id(M, c, MRB_SYM(globals), np_globals, MRB_ARGS_NONE());
  mrb_define_method_id(M, c, MRB_SYM(def_builtin), np_def_builtin,
                       MRB_ARGS_REQ(2));
  mrb_define_method_id(M, c, MRB_SYM(register_module), np_register_module,
                       MRB_ARGS_REQ(2));
  mrb_define_method_id(M, c, MRB_SYM(take_output), np_take_output,
                       MRB_ARGS_NONE());
  mrb_define_method_id(M, c, MRB_SYM(collect), np_collect, MRB_ARGS_NONE());
}

extern "C" void mrb_mruby_renpy_gem_final(mrb_state*) {}
