// The part of QuickJS's C API that mruby-mvjs uses, over nfcast-js
// (3rd/nfcxx/lib/ast/js): the build picks this directory in place of
// 3rd/quickjs when the MV/MZ host is built with nfcast-js
// (RPGMAKER_MVJS_ENGINE=nfcast), so the host sources are the same for both
// engines.
//
// A JSValue is not reference counted underneath: nfcast-js collects at the
// start of a run, so a heap value the host holds is pinned while it has
// references. JS_DupValue and every call that returns a value add one,
// JS_FreeValue drops one.
#pragma once

#include <cmath>
#include <cstdarg>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <string>
#include <unordered_map>
#include <vector>

#include <nfcast_js.hpp>

struct JSModuleDef {
  std::string name, source;
};

struct JSValue {
  nfcast::js::Value v;
  void* ptr = nullptr;  // a compiled module (JS_EVAL_FLAG_COMPILE_ONLY), for
                        // JS_VALUE_GET_PTR
};
typedef JSValue JSValueConst;

struct JSContext;
typedef JSModuleDef* JSModuleLoaderFunc(JSContext* ctx,
                                        const char* module_name,
                                        void* opaque);
typedef JSValue JSCFunction(JSContext* ctx,
                            JSValueConst this_val,
                            int argc,
                            JSValueConst* argv);

struct JSRuntime {
  JSModuleLoaderFunc* loader = nullptr;
  void* loader_opaque = nullptr;
  JSContext* ctx = nullptr;
};

struct JSContext {
  nfcast::js::State S;
  JSRuntime* rt = nullptr;
  struct Held {
    int slot, count;
  };
  std::unordered_map<void*, Held>
      held;  // the heap values the host has references to, pinned
  nfcast::js::Value exception;  // what the last failed call threw
  int exception_slot = -1;
  std::deque<JSModuleDef> modules;
};

enum {
  JS_EVAL_TYPE_GLOBAL = 0,
  JS_EVAL_TYPE_MODULE = 1,
  JS_EVAL_FLAG_COMPILE_ONLY = 1 << 5,
};

static inline JSValue js_nfcast_value(nfcast::js::Value v) {
  JSValue r;
  r.v = v;
  return r;
}
#define JS_UNDEFINED (js_nfcast_value(nfcast::js::Value()))
#define JS_NULL (js_nfcast_value(nfcast::js::Value::null()))
// An exception is the value no script can make.
#define JS_EXCEPTION (js_nfcast_value(nfcast::js::Value::uninit()))
#define JS_VALUE_GET_PTR(val) \
  ((val).ptr ? (val).ptr : static_cast<void*>((val).v.p))

static inline bool js_nfcast_heap(nfcast::js::Value v) {
  return v.t >= nfcast::js::T_STR;
}

static inline JSValue JS_DupValue(JSContext* ctx, JSValueConst val) {
  if (js_nfcast_heap(val.v)) {
    auto it = ctx->held.find(val.v.p);
    if (it != ctx->held.end())
      it->second.count++;
    else
      ctx->held[val.v.p] = JSContext::Held{ctx->S.pin(val.v), 1};
  }
  return val;
}
static inline void JS_FreeValue(JSContext* ctx, JSValue val) {
  if (!js_nfcast_heap(val.v))
    return;
  auto it = ctx->held.find(val.v.p);
  if (it == ctx->held.end())
    return;
  if (--it->second.count == 0) {
    ctx->S.unpin(it->second.slot);
    ctx->held.erase(it);
  }
}
// A value the caller now owns.
static inline JSValue js_nfcast_own(JSContext* ctx, nfcast::js::Value v) {
  return JS_DupValue(ctx, js_nfcast_value(v));
}

// The engine's pending error becomes the context's exception (JS_GetException),
// and the call's result JS_EXCEPTION.
static inline JSValue js_nfcast_fail(JSContext* ctx, nfcast::js::Value thrown) {
  if (ctx->exception_slot >= 0)
    ctx->S.unpin(ctx->exception_slot);
  ctx->exception = thrown;
  ctx->exception_slot = ctx->S.pin(thrown);
  return JS_EXCEPTION;
}
static inline JSValue js_nfcast_pending(JSContext* ctx) {
  return js_nfcast_fail(ctx, ctx->S.take_error().value);
}

inline std::unordered_map<nfcast::js::State*, JSContext*>& js_nfcast_contexts();

static inline JSRuntime* JS_NewRuntime(void) {
  return new JSRuntime;
}
static inline void JS_FreeContext(JSContext* ctx) {
  if (!ctx)
    return;
  if (ctx->rt)
    ctx->rt->ctx = nullptr;
  js_nfcast_contexts().erase(&ctx->S);
  delete ctx;
}
static inline void JS_FreeRuntime(JSRuntime* rt) {
  if (!rt)
    return;
  JS_FreeContext(rt->ctx);
  delete rt;
}
static inline void JS_SetModuleLoaderFunc(JSRuntime* rt,
                                          void* /*normalize*/,
                                          JSModuleLoaderFunc* loader,
                                          void* opaque) {
  rt->loader = loader;
  rt->loader_opaque = opaque;
}

static inline JSContext* JS_NewContext(JSRuntime* rt) {
  JSContext* ctx = new JSContext;
  ctx->rt = rt;
  rt->ctx = ctx;
  js_nfcast_contexts()[&ctx->S] = ctx;
  ctx->S.jobs_on_return =
      false;  // as in QuickJS, promise jobs wait for JS_ExecutePendingJob
  // An import: the specifier relative to the importing file (as QuickJS's
  // default normalizer does), then the host's loader, which reads the file and
  // hands its text back through JS_Eval(..., COMPILE_ONLY).
  ctx->S.module_loader = [ctx](const std::string& specifier,
                               const std::string& referrer, std::string& name,
                               std::string& source) {
    if (!ctx->rt->loader)
      return false;
    std::string joined = specifier;
    if (!specifier.empty() && specifier[0] == '.') {
      std::size_t slash = referrer.rfind('/');
      std::string dir = slash == std::string::npos
                            ? std::string()
                            : referrer.substr(0, slash + 1);
      joined = dir + specifier;
      for (;;) {  // drop "./" and resolve "x/../"
        std::size_t at = joined.find("/./");
        if (at != std::string::npos) {
          joined.erase(at, 2);
          continue;
        }
        if (joined.compare(0, 2, "./") == 0) {
          joined.erase(0, 2);
          continue;
        }
        at = joined.find("/../");
        if (at == std::string::npos || at == 0)
          break;
        std::size_t prev = joined.rfind('/', at - 1);
        std::size_t from = prev == std::string::npos ? 0 : prev + 1;
        if (joined.compare(from, at - from, "..") == 0)
          break;
        joined.erase(from, at + 4 - from);
      }
    }
    JSModuleDef* m =
        ctx->rt->loader(ctx, joined.c_str(), ctx->rt->loader_opaque);
    if (!m) {
      // The loader threw through this context: hand that error to the import.
      if (ctx->exception_slot >= 0) {
        ctx->S.raise(ctx->exception);
        ctx->S.unpin(ctx->exception_slot);
        ctx->exception_slot = -1;
      }
      return false;
    }
    name = m->name;
    source = m->source;
    return true;
  };
  return ctx;
}

static inline JSValue JS_Eval(JSContext* ctx,
                              const char* input,
                              size_t input_len,
                              const char* filename,
                              int flags) {
  if (flags &
      JS_EVAL_FLAG_COMPILE_ONLY) {  // a module's text, for the loader to return
    ctx->modules.push_back(
        JSModuleDef{filename ? filename : "", std::string(input, input_len)});
    JSValue r = JS_UNDEFINED;
    r.ptr = &ctx->modules.back();
    return r;
  }
  if (flags & JS_EVAL_TYPE_MODULE) {  // the host only compiles modules (for its
                                      // loader): they run when imported
    ctx->S.error("TypeError", "JS_Eval: a module is run by importing it");
    return js_nfcast_fail(ctx, ctx->S.take_error().value);
  }
  nfcast::js::Result r = ctx->S.exec(std::string_view(input, input_len),
                                     filename ? filename : "<eval>");
  if (!r.ok())
    return js_nfcast_fail(ctx, r.value);
  return js_nfcast_own(ctx, r.value);
}

static inline JSValue JS_Call(JSContext* ctx,
                              JSValueConst func,
                              JSValueConst this_val,
                              int argc,
                              JSValueConst* argv) {
  std::vector<nfcast::js::Value> args;
  for (int i = 0; i < argc; i++)
    args.push_back(argv[i].v);
  nfcast::js::Result r = ctx->S.call(func.v, this_val.v, args);
  if (!r.ok())
    return js_nfcast_fail(ctx, r.value);
  return js_nfcast_own(ctx, r.value);
}

// Runs every queued promise job. Never an error: a job's failure is its
// promise's rejection.
static inline int JS_ExecutePendingJob(JSRuntime* rt, JSContext** pctx) {
  if (pctx)
    *pctx = rt->ctx;
  if (rt->ctx)
    rt->ctx->S.run_jobs();
  return 0;
}

static inline JSValue JS_GetException(JSContext* ctx) {
  JSValue r = js_nfcast_own(ctx, ctx->exception);
  if (ctx->exception_slot >= 0)
    ctx->S.unpin(ctx->exception_slot);
  ctx->exception_slot = -1;
  ctx->exception = nfcast::js::Value();
  return r;
}

static inline JSValue js_nfcast_throw(JSContext* ctx,
                                      const char* type,
                                      const char* fmt,
                                      va_list ap) {
  char buf[512];
  vsnprintf(buf, sizeof buf, fmt, ap);
  ctx->S.error(type, buf);
  return js_nfcast_pending(ctx);
}
static inline JSValue JS_ThrowTypeError(JSContext* ctx, const char* fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  JSValue r = js_nfcast_throw(ctx, "TypeError", fmt, ap);
  va_end(ap);
  return r;
}
static inline JSValue JS_ThrowReferenceError(JSContext* ctx,
                                             const char* fmt,
                                             ...) {
  va_list ap;
  va_start(ap, fmt);
  JSValue r = js_nfcast_throw(ctx, "ReferenceError", fmt, ap);
  va_end(ap);
  return r;
}

static inline bool JS_IsException(JSValueConst v) {
  return v.v.is_uninit();
}
static inline bool JS_IsUndefined(JSValueConst v) {
  return v.v.t == nfcast::js::T_UNDEF;
}
static inline bool JS_IsNull(JSValueConst v) {
  return v.v.t == nfcast::js::T_NULL;
}
static inline bool JS_IsNumber(JSValueConst v) {
  return v.v.t == nfcast::js::T_NUM;
}
static inline bool JS_IsBool(JSValueConst v) {
  return v.v.t == nfcast::js::T_BOOL;
}

static inline JSValue JS_NewInt32(JSContext*, int32_t v) {
  return js_nfcast_value(nfcast::js::Value::number(v));
}
static inline JSValue JS_NewUint32(JSContext*, uint32_t v) {
  return js_nfcast_value(nfcast::js::Value::number(v));
}
static inline JSValue JS_NewFloat64(JSContext*, double v) {
  return js_nfcast_value(nfcast::js::Value::number(v));
}
static inline JSValue JS_NewBool(JSContext*, int v) {
  return js_nfcast_value(nfcast::js::Value::boolean(v != 0));
}
static inline JSValue JS_NewStringLen(JSContext* ctx,
                                      const char* s,
                                      size_t len) {
  return js_nfcast_own(ctx, ctx->S.str(std::string_view(s, len)));
}
static inline JSValue JS_NewString(JSContext* ctx, const char* s) {
  return JS_NewStringLen(ctx, s, strlen(s));
}
static inline JSValue JS_NewObject(JSContext* ctx) {
  return js_nfcast_own(ctx, ctx->S.object());
}
static inline JSValue JS_NewArray(JSContext* ctx) {
  return js_nfcast_own(ctx, ctx->S.array());
}
static inline JSValue JS_GetGlobalObject(JSContext* ctx) {
  return js_nfcast_own(ctx, ctx->S.global());
}
static inline JSValue JS_NewArrayBufferCopy(JSContext* ctx,
                                            const uint8_t* buf,
                                            size_t len) {
  return js_nfcast_own(ctx, ctx->S.array_buffer(buf, len));
}

// The context a State belongs to, for the natives (which are given the State).
inline std::unordered_map<nfcast::js::State*, JSContext*>&
js_nfcast_contexts() {
  static std::unordered_map<nfcast::js::State*, JSContext*> map;
  return map;
}

// The native a JS_NewCFunction value calls: the host's function is its data.
static inline nfcast::js::NRes js_nfcast_native(nfcast::js::State& S,
                                                const nfcast::js::CallArgs& a,
                                                void* data) {
  JSContext* ctx = js_nfcast_contexts()[&S];
  std::vector<JSValue> argv(static_cast<std::size_t>(a.argc) + 1);
  for (int i = 0; i < a.argc; i++)
    argv[static_cast<std::size_t>(i)].v = a.argv[i];
  JSValue r = reinterpret_cast<JSCFunction*>(data)(
      ctx, js_nfcast_value(a.this_val), a.argc, argv.data());
  if (JS_IsException(r)) {
    nfcast::js::Value thrown = ctx->exception;
    if (ctx->exception_slot >= 0)
      ctx->S.unpin(ctx->exception_slot);
    ctx->exception_slot = -1;
    ctx->exception = nfcast::js::Value();
    return S.raise(thrown);
  }
  JS_FreeValue(ctx, r);  // the engine takes the result over
  return nfcast::js::NRes::ret(r.v);
}
static inline JSValue JS_NewCFunction(JSContext* ctx,
                                      JSCFunction* func,
                                      const char* name,
                                      int length) {
  return js_nfcast_own(ctx,
                       ctx->S.native(name ? name : "", js_nfcast_native,
                                     reinterpret_cast<void*>(func), length));
}

static inline JSValue JS_GetPropertyStr(JSContext* ctx,
                                        JSValueConst obj,
                                        const char* prop) {
  nfcast::js::Value out;
  if (!ctx->S.get(obj.v, prop, &out))
    return js_nfcast_pending(ctx);
  return js_nfcast_own(ctx, out);
}
static inline JSValue JS_GetPropertyUint32(JSContext* ctx,
                                           JSValueConst obj,
                                           uint32_t idx) {
  nfcast::js::Value out;
  if (!ctx->S.get_index(obj.v, idx, &out))
    return js_nfcast_pending(ctx);
  return js_nfcast_own(ctx, out);
}
// As in QuickJS, both take over the caller's reference to VAL. 1 on success, -1
// with an exception.
static inline int JS_SetPropertyStr(JSContext* ctx,
                                    JSValueConst obj,
                                    const char* prop,
                                    JSValue val) {
  bool ok = ctx->S.set(obj.v, prop, val.v);
  JS_FreeValue(ctx, val);
  if (ok)
    return 1;
  js_nfcast_pending(ctx);
  return -1;
}
static inline int JS_SetPropertyUint32(JSContext* ctx,
                                       JSValueConst obj,
                                       uint32_t idx,
                                       JSValue val) {
  bool ok = ctx->S.set_index(obj.v, idx, val.v);
  JS_FreeValue(ctx, val);
  if (ok)
    return 1;
  js_nfcast_pending(ctx);
  return -1;
}

static inline const char* JS_ToCStringLen(JSContext* ctx,
                                          size_t* plen,
                                          JSValueConst val) {
  std::string s;
  if (!ctx->S.to_string(val.v, &s)) {
    js_nfcast_pending(ctx);
    return nullptr;
  }
  char* out = new char[s.size() + 1];
  memcpy(out, s.data(), s.size());
  out[s.size()] = 0;
  if (plen)
    *plen = s.size();
  return out;
}
static inline const char* JS_ToCString(JSContext* ctx, JSValueConst val) {
  return JS_ToCStringLen(ctx, nullptr, val);
}
static inline void JS_FreeCString(JSContext*, const char* s) {
  delete[] s;
}

static inline int JS_ToFloat64(JSContext* ctx, double* out, JSValueConst val) {
  if (ctx->S.to_number(val.v, out))
    return 0;
  js_nfcast_pending(ctx);
  return -1;
}
static inline int JS_ToInt32(JSContext* ctx, int32_t* out, JSValueConst val) {
  double d;
  if (JS_ToFloat64(ctx, &d, val))
    return -1;
  // ToInt32: modulo 2^32
  if (d != d || d - d != 0) {
    *out = 0;
    return 0;
  }
  double m = std::fmod(std::trunc(d), 4294967296.0);
  if (m < 0)
    m += 4294967296.0;
  *out = static_cast<int32_t>(static_cast<uint32_t>(m));
  return 0;
}
// As QuickJS's JS_ToInt64: truncated, and clamped to the int64 range.
static inline int JS_ToInt64(JSContext* ctx, int64_t* out, JSValueConst val) {
  double d;
  if (JS_ToFloat64(ctx, &d, val))
    return -1;
  if (d != d)
    *out = 0;
  else if (d >= 9223372036854775807.0)
    *out = INT64_MAX;
  else if (d <= -9223372036854775808.0)
    *out = INT64_MIN;
  else
    *out = static_cast<int64_t>(d);
  return 0;
}
static inline int JS_ToBool(JSContext* ctx, JSValueConst val) {
  return ctx->S.truthy(val.v) ? 1 : 0;
}

// The bytes of an ArrayBuffer (not of a view): null with an exception for
// anything else.
static inline uint8_t* JS_GetArrayBuffer(JSContext* ctx,
                                         size_t* psize,
                                         JSValueConst obj) {
  int bpe = -1;
  std::size_t size = 0;
  uint8_t* p = ctx->S.buffer_bytes(obj.v, &size, &bpe);
  bool is_buffer = false;
  if (obj.v.t == nfcast::js::T_OBJ) {
    // buffer_bytes takes views too: an ArrayBuffer is what has a byteLength and
    // no `buffer`.
    nfcast::js::Value own, length;
    if (ctx->S.get(obj.v, "buffer", &own) &&
        ctx->S.get(obj.v, "byteLength", &length))
      is_buffer = own.t == nfcast::js::T_UNDEF && length.t == nfcast::js::T_NUM;
    else
      ctx->S.take_error();
  }
  if (!is_buffer) {
    ctx->S.error("TypeError", "ArrayBuffer expected");
    js_nfcast_pending(ctx);
    if (psize)
      *psize = 0;
    return nullptr;
  }
  if (psize)
    *psize = size;
  static uint8_t empty[1];
  return p ? p
           : empty;  // QuickJS gives a non-null pointer for an empty buffer too
}
// A typed array's buffer, with the view's offset, length in bytes and element
// size.
static inline JSValue JS_GetTypedArrayBuffer(JSContext* ctx,
                                             JSValueConst obj,
                                             size_t* pbyte_offset,
                                             size_t* pbyte_length,
                                             size_t* pbytes_per_element) {
  nfcast::js::Value buffer, off, len, bpe;
  double o = 0, l = 0, b = 0;
  bool typed =
      obj.v.t == nfcast::js::T_OBJ && ctx->S.get(obj.v, "buffer", &buffer) &&
      buffer.t == nfcast::js::T_OBJ && ctx->S.get(obj.v, "byteOffset", &off) &&
      ctx->S.get(obj.v, "byteLength", &len) &&
      ctx->S.get(obj.v, "BYTES_PER_ELEMENT", &bpe) &&
      bpe.t == nfcast::js::T_NUM && ctx->S.to_number(off, &o) &&
      ctx->S.to_number(len, &l) && ctx->S.to_number(bpe, &b);
  if (!typed) {
    ctx->S.take_error();
    ctx->S.error("TypeError", "not a TypedArray");
    return js_nfcast_pending(ctx);
  }
  if (pbyte_offset)
    *pbyte_offset = static_cast<size_t>(o);
  if (pbyte_length)
    *pbyte_length = static_cast<size_t>(l);
  if (pbytes_per_element)
    *pbytes_per_element = static_cast<size_t>(b);
  return js_nfcast_own(ctx, buffer);
}
