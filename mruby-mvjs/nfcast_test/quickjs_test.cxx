// The QuickJS API mruby-mvjs uses, as mruby-mvjs/src/nfcast/quickjs.h gives it
// over nfcast-js: each check is a call pattern of the host sources (mvjs.cxx,
// mvcanvas.cxx, mvwebgl.cxx, mvefk.cxx). Built and run by ctest when the nfcxx
// checkout has nfcast-js (CMakeLists.txt, nfcast_quickjs).
#include <cstdio>
#include <cstring>
#include <map>
#include <string>

#include <quickjs.h>

static int failures = 0, checks = 0;
#define CHECK(cond, what)                                            \
  do {                                                               \
    checks++;                                                        \
    if (!(cond)) {                                                   \
      failures++;                                                    \
      fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, what); \
    }                                                                \
  } while (0)

static std::string eval_str(JSContext* ctx, const char* src) {
  JSValue r = JS_Eval(ctx, src, strlen(src), "<test>", JS_EVAL_TYPE_GLOBAL);
  std::string out;
  if (JS_IsException(r)) {
    JSValue exc = JS_GetException(ctx);
    const char* s = JS_ToCString(ctx, exc);
    out = std::string("!") + (s ? s : "");
    if (s)
      JS_FreeCString(ctx, s);
    JS_FreeValue(ctx, exc);
  } else {
    const char* s = JS_ToCString(ctx, r);
    out = s ? s : "";
    if (s)
      JS_FreeCString(ctx, s);
  }
  JS_FreeValue(ctx, r);
  return out;
}

static JSValue js_add(JSContext* ctx,
                      JSValueConst,
                      int argc,
                      JSValueConst* argv) {
  int32_t a = 0;
  double b = 0;
  if (argc < 2)
    return JS_ThrowTypeError(ctx, "add needs %d arguments", 2);
  JS_ToInt32(ctx, &a, argv[0]);
  JS_ToFloat64(ctx, &b, argv[1]);
  return JS_NewFloat64(ctx, a + b);
}
static JSValue js_greet(JSContext* ctx, JSValueConst, int, JSValueConst* argv) {
  size_t len = 0;
  const char* s = JS_ToCStringLen(ctx, &len, argv[0]);
  if (!s)
    return JS_EXCEPTION;
  std::string out = "hello " + std::string(s, len);
  JS_FreeCString(ctx, s);
  return JS_NewStringLen(ctx, out.data(), out.size());
}
// The bytes of a typed array or an ArrayBuffer, as mvwebgl.cxx's buffer_of
// reads them.
static JSValue js_sum_bytes(JSContext* ctx,
                            JSValueConst,
                            int,
                            JSValueConst* argv) {
  size_t off = 0, len = 0, bpe = 0, size = 0;
  uint8_t* p = nullptr;
  JSValue ab = JS_GetTypedArrayBuffer(ctx, argv[0], &off, &len, &bpe);
  if (JS_IsException(ab)) {
    JS_FreeValue(ctx, JS_GetException(ctx));
    p = JS_GetArrayBuffer(ctx, &size, argv[0]);
    if (!p)
      return JS_EXCEPTION;
    len = size;
  } else {
    p = JS_GetArrayBuffer(ctx, &size, ab);
    JS_FreeValue(ctx, ab);
    if (!p)
      return JS_EXCEPTION;
    p += off;
  }
  int sum = 0;
  for (size_t i = 0; i < len; i++)
    sum += p[i];
  return JS_NewInt32(ctx, sum * 10 + static_cast<int>(bpe));
}
static JSValue js_make_buffer(JSContext* ctx,
                              JSValueConst,
                              int,
                              JSValueConst*) {
  const uint8_t bytes[] = {1, 2, 3, 4};
  return JS_NewArrayBufferCopy(ctx, bytes, sizeof bytes);
}

static std::map<std::string, std::string> g_files;
static JSModuleDef* load_module(JSContext* ctx, const char* name, void*) {
  auto it = g_files.find(name);
  if (it == g_files.end()) {
    JS_ThrowReferenceError(ctx, "could not load module filename '%s'", name);
    return nullptr;
  }
  JSValue f = JS_Eval(ctx, it->second.data(), it->second.size(), name,
                      JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
  if (JS_IsException(f))
    return nullptr;
  auto* m = static_cast<JSModuleDef*>(JS_VALUE_GET_PTR(f));
  JS_FreeValue(ctx, f);
  return m;
}

int main() {
  JSRuntime* rt = JS_NewRuntime();
  JS_SetModuleLoaderFunc(rt, nullptr, load_module, nullptr);
  JSContext* ctx = JS_NewContext(rt);
  ctx->S.gc_stress = true;  // collect at every safe point: a value the host
                            // holds must have been pinned

  JSValue global = JS_GetGlobalObject(ctx);
  JS_SetPropertyStr(ctx, global, "add", JS_NewCFunction(ctx, js_add, "add", 2));
  JS_SetPropertyStr(ctx, global, "greet",
                    JS_NewCFunction(ctx, js_greet, "greet", 1));
  JS_SetPropertyStr(ctx, global, "sumBytes",
                    JS_NewCFunction(ctx, js_sum_bytes, "sumBytes", 1));
  JS_SetPropertyStr(ctx, global, "makeBuffer",
                    JS_NewCFunction(ctx, js_make_buffer, "makeBuffer", 0));
  JS_SetPropertyStr(ctx, global, "answer", JS_NewInt32(ctx, 42));

  CHECK(eval_str(ctx, "add(1, 2.5) + answer") == "45.5",
        "natives and a global");
  CHECK(eval_str(ctx, "greet('MV')") == "hello MV", "strings both ways");
  CHECK(eval_str(ctx, "add(1)") == "!TypeError: add needs 2 arguments",
        "a native's TypeError");
  CHECK(eval_str(ctx, "try { add(1) } catch (e) { e instanceof TypeError }") ==
            "true",
        "caught in JavaScript");
  CHECK(eval_str(ctx, "sumBytes(new Uint8Array([1, 2, 3]))") == "61",
        "a typed array's bytes");
  CHECK(eval_str(ctx, "sumBytes(new Uint16Array([1, 2]).subarray(1))") == "22",
        "a view with an offset");
  CHECK(eval_str(ctx, "sumBytes(new Uint8Array([5, 6]).buffer)") == "110",
        "an ArrayBuffer's bytes");
  CHECK(eval_str(ctx, "sumBytes({})") == "!TypeError: ArrayBuffer expected",
        "neither");
  CHECK(eval_str(ctx, "Array.from(new Uint8Array(makeBuffer())).join()") ==
            "1,2,3,4",
        "JS_NewArrayBufferCopy");
  CHECK(eval_str(ctx, "nope()").find("!ReferenceError") == 0,
        "an uncaught error");
  CHECK(eval_str(ctx, "var kept = 1; kept") == "1" &&
            eval_str(ctx, "kept + 1") == "2",
        "globals persist between evals");

  // exception_detail: the message, and the stack property
  const char* thrower = "function boom() { throw new Error('bang') } boom()";
  JSValue bad =
      JS_Eval(ctx, thrower, strlen(thrower), "game.js", JS_EVAL_TYPE_GLOBAL);
  CHECK(JS_IsException(bad), "JS_Eval's exception");
  JSValue exc = JS_GetException(ctx);
  JSValue stack = JS_GetPropertyStr(ctx, exc, "stack");
  const char* st = JS_ToCString(ctx, stack);
  CHECK(st && strstr(st, "boom") && strstr(st, "game.js"),
        "the stack names the function and the file");
  if (st)
    JS_FreeCString(ctx, st);
  JS_FreeValue(ctx, stack);
  JS_FreeValue(ctx, exc);
  JS_FreeValue(ctx, bad);

  // js_pump: a function looked up and called, then the jobs
  eval_str(
      ctx,
      "var frames = [], settled = 0; function __mv_runFrame(now) { "
      "frames.push(now); Promise.resolve().then(function () { settled++ }) }");
  JSValue fn = JS_GetPropertyStr(ctx, global, "__mv_runFrame");
  JSValue arg = JS_NewFloat64(ctx, 16.5);
  JSValue r = JS_Call(ctx, fn, global, 1, &arg);
  CHECK(!JS_IsException(r), "JS_Call");
  JS_FreeValue(ctx, arg);
  JS_FreeValue(ctx, fn);
  JS_FreeValue(ctx, r);
  CHECK(eval_str(ctx, "settled") == "0",
        "a promise job waits for JS_ExecutePendingJob");
  JSContext* job_ctx = nullptr;
  int status;
  while ((status = JS_ExecutePendingJob(rt, &job_ctx)) > 0) {
  }
  CHECK(
      status == 0 && eval_str(ctx, "frames.join() + '/' + settled") == "16.5/1",
      "the frame ran and its promise job");

  // values the host builds and keeps across runs
  JSValue obj = JS_NewObject(ctx), arr = JS_NewArray(ctx);
  JS_SetPropertyUint32(ctx, arr, 0, JS_NewString(ctx, "zero"));
  JS_SetPropertyUint32(ctx, arr, 1, JS_NewBool(ctx, 1));
  JS_SetPropertyStr(ctx, obj, "list", JS_DupValue(ctx, arr));
  eval_str(ctx,
           "var junk = []; for (var i = 0; i < 100; i++) junk.push({ i: i }); "
           "junk.length");
  JS_SetPropertyStr(ctx, global, "held", JS_DupValue(ctx, obj));
  CHECK(eval_str(ctx, "held.list.join() + held.list.length") == "zero,true2",
        "an object built by the host, kept across a run");
  JSValue first = JS_GetPropertyUint32(ctx, arr, 0);
  JSValue len = JS_GetPropertyStr(ctx, arr, "length");
  int64_t n = 0;
  JS_ToInt64(ctx, &n, len);
  CHECK(n == 2 && JS_IsNumber(len) && !JS_IsNumber(first) &&
            JS_ToBool(ctx, first) == 1,
        "JS_GetPropertyUint32, JS_ToInt64, JS_ToBool");
  JS_FreeValue(ctx, len);
  JS_FreeValue(ctx, first);
  JS_FreeValue(ctx, arr);
  JS_FreeValue(ctx, obj);
  JSValue missing = JS_GetPropertyStr(ctx, global, "no_such_global");
  CHECK(JS_IsUndefined(missing) && !JS_IsNull(missing) && JS_IsNull(JS_NULL) &&
            JS_IsBool(JS_NewBool(ctx, 0)),
        "the value tests");
  JS_FreeValue(ctx, missing);

  // modules: import() from a script, through the host's loader (relative to the
  // importing file)
  g_files["js/plugins/a.js"] =
      "import { b } from './lib/b.js'; export const a = 'a' + b;";
  g_files["js/plugins/lib/b.js"] =
      "import { c } from '../c.js'; export const b = 'b' + c;";
  g_files["js/plugins/c.js"] = "export const c = 'c';";
  const char* importer =
      "var got; import('./plugins/a.js').then(function (m) { got = m.a }, "
      "function (e) { got = String(e) })";
  JSValue started = JS_Eval(ctx, importer, strlen(importer), "js/main.js",
                            JS_EVAL_TYPE_GLOBAL);
  CHECK(!JS_IsException(started), "import() in a script");
  JS_FreeValue(ctx, started);
  JS_ExecutePendingJob(rt, &job_ctx);
  CHECK(eval_str(ctx, "got") == "abc", "a module graph through the loader");
  eval_str(ctx,
           "var lost; import('./absent.js').catch(function (e) { lost = "
           "String(e) })");
  JS_ExecutePendingJob(rt, &job_ctx);
  CHECK(eval_str(ctx, "lost")
                .find("ReferenceError: could not load module filename") == 0,
        "the loader's error rejects the import");

  JS_FreeValue(ctx, global);
  CHECK(ctx->held.empty(), "every reference the host took was released");
  JS_FreeRuntime(rt);
  printf("%d checks, %d failed\n", checks, failures);
  return failures ? 1 : 0;
}
