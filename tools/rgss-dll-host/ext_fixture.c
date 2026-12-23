/* Test Ruby extension for rgss-dll-emu, loaded the way LoadSo's require_so
 * loads one. Written without Ruby's headers: the declarations and macros below
 * are Ruby 1.9's for a 32-bit build, or with -DRUBY18 Ruby 1.8's (RGSS1 and
 * RGSS2), which is what such an extension has compiled in. */
#include <string.h>

typedef unsigned long VALUE;
typedef unsigned long ID;
#define RUBY __declspec(dllimport)
#define Qfalse ((VALUE)0)
#define Qtrue ((VALUE)2)
#define Qnil ((VALUE)4)
#define INT2FIX(i) ((VALUE)(((long)(i)) << 1 | 1))
#define FIX2INT(v) ((int)((long)(v) >> 1))
struct RBasic {
  VALUE flags, klass;
};
#ifdef RUBY18
struct RString {
  struct RBasic basic;
  long len;
  char* ptr;
  long capa;
};
#define RSTRING(v) ((struct RString*)(v))
#define RSTRING_PTR(v) (RSTRING(v)->ptr)
#define RSTRING_LEN(v) (RSTRING(v)->len)
struct RArray {
  struct RBasic basic;
  long len;
  long capa;
  VALUE* ptr;
};
#define RARRAY(v) ((struct RArray*)(v))
#define RARRAY_PTR(v) (RARRAY(v)->ptr)
#define RARRAY_LEN(v) (RARRAY(v)->len)
#define T_FLOAT 6
#define T_MASK 0x3f
#else
struct RString {
  struct RBasic basic;
  union {
    struct {
      long len;
      char* ptr;
      long capa;
    } heap;
    char ary[12];
  } as;
};
#define RSTRING_NOEMBED (1 << 13)
#define RSTRING(v) ((struct RString*)(v))
#define RSTRING_PTR(v)                                                 \
  (RSTRING(v)->basic.flags & RSTRING_NOEMBED ? RSTRING(v)->as.heap.ptr \
                                             : RSTRING(v)->as.ary)
#define RSTRING_LEN(v)                       \
  (RSTRING(v)->basic.flags & RSTRING_NOEMBED \
       ? RSTRING(v)->as.heap.len             \
       : (long)((RSTRING(v)->basic.flags >> 14) & 31))
struct RArray {
  struct RBasic basic;
  union {
    struct {
      long len;
      long capa;
      VALUE* ptr;
    } heap;
    VALUE ary[3];
  } as;
};
#define RARRAY_EMBED (1 << 13)
#define RARRAY(v) ((struct RArray*)(v))
#define RARRAY_PTR(v)                                        \
  (RARRAY(v)->basic.flags & RARRAY_EMBED ? RARRAY(v)->as.ary \
                                         : RARRAY(v)->as.heap.ptr)
#define RARRAY_LEN(v)                               \
  (RARRAY(v)->basic.flags & RARRAY_EMBED            \
       ? (long)((RARRAY(v)->basic.flags >> 15) & 3) \
       : RARRAY(v)->as.heap.len)
#define T_FLOAT 4
#define T_MASK 0x1f
#endif
struct RFloat {
  struct RBasic basic;
  double value;
};
struct RData {
  struct RBasic basic;
  void (*dmark)(void*);
  void (*dfree)(void*);
  void* data;
};
#define DATA_PTR(v) (((struct RData*)(v))->data)
#define TYPE_IS_FLOAT(v)                            \
  (!((v) & 1) && (v) > 6 && ((v) & 0xff) != 0x0e && \
   (((struct RBasic*)(v))->flags & T_MASK) == T_FLOAT)

RUBY extern VALUE rb_cObject, rb_eArgError, rb_eStandardError;
RUBY VALUE rb_define_class(const char*, VALUE);
RUBY VALUE rb_define_module(const char*);
RUBY void rb_define_method(VALUE, const char*, VALUE (*)(), int);
RUBY void rb_define_module_function(VALUE, const char*, VALUE (*)(), int);
RUBY void rb_define_alloc_func(VALUE, VALUE (*)(VALUE));
RUBY void rb_define_const(VALUE, const char*, VALUE);
RUBY VALUE rb_data_object_alloc(VALUE, void*, void (*)(void*), void (*)(void*));
RUBY ID rb_intern(const char*);
RUBY VALUE rb_funcall(VALUE, ID, int, ...);
RUBY VALUE rb_str_new(const char*, long);
RUBY VALUE rb_str_new2(const char*);
RUBY VALUE rb_ary_new(void);
RUBY VALUE rb_ary_push(VALUE, VALUE);
RUBY VALUE rb_float_new(double);
RUBY double rb_num2dbl(VALUE);
RUBY long rb_num2long(VALUE);
RUBY VALUE rb_int2inum(long);
RUBY void rb_raise(VALUE, const char*, ...);
RUBY VALUE rb_protect(VALUE (*)(VALUE), VALUE, int*);
#ifdef RUBY18
RUBY extern VALUE ruby_errinfo;
#define rb_errinfo() ruby_errinfo
#else
RUBY VALUE rb_errinfo(void);
#endif
RUBY VALUE rb_iterate(VALUE (*)(VALUE), VALUE, VALUE (*)(), VALUE);
RUBY VALUE rb_each(VALUE);
RUBY int rb_scan_args(int, const VALUE*, const char*, ...);
RUBY VALUE rb_yield(VALUE);
RUBY int rb_block_given_p(void);
RUBY VALUE rb_ivar_set(VALUE, ID, VALUE);
RUBY VALUE rb_ivar_get(VALUE, ID);
RUBY void* ruby_xmalloc(unsigned);

struct counter {
  long total;
};

static VALUE counter_alloc(VALUE klass) {
  struct counter* c = ruby_xmalloc(sizeof(*c));
  c->total = 0;
  return rb_data_object_alloc(klass, c, 0, 0);
}

/* Counter.new(start = 0, step = 1) */
static VALUE counter_initialize(int argc, VALUE* argv, VALUE self) {
  VALUE start, step;
  rb_scan_args(argc, argv, "02", &start, &step);
  ((struct counter*)DATA_PTR(self))->total = start == Qnil ? 0 : FIX2INT(start);
  rb_ivar_set(self, rb_intern("@step"), step == Qnil ? INT2FIX(1) : step);
  return Qnil;
}

static VALUE counter_add(VALUE self, VALUE n) {
  struct counter* c = DATA_PTR(self);
  c->total += rb_num2long(n) * FIX2INT(rb_ivar_get(self, rb_intern("@step")));
  return rb_int2inum(c->total);
}

static VALUE counter_total(VALUE self) {
  return rb_int2inum(((struct counter*)DATA_PTR(self))->total);
}

/* Yields 1..total, or raises without a block. */
static VALUE counter_each(VALUE self) {
  long i, total = ((struct counter*)DATA_PTR(self))->total;
  if (!rb_block_given_p())
    rb_raise(rb_eArgError, "no block for %ld steps", total);
  for (i = 1; i <= total; ++i)
    rb_yield(INT2FIX(i));
  return self;
}

static VALUE fixture_reverse(VALUE self, VALUE str) {
  char buffer[256];
  long i, len = RSTRING_LEN(str);
  (void)self;
  if (len > 255)
    len = 255;
  for (i = 0; i < len; ++i)
    buffer[i] = RSTRING_PTR(str)[len - 1 - i];
  return rb_str_new(buffer, len);
}

/* Writes into the caller's String. */
static VALUE fixture_upcase(VALUE self, VALUE str) {
  long i;
  (void)self;
  for (i = 0; i < RSTRING_LEN(str); ++i)
    if (RSTRING_PTR(str)[i] >= 'a' && RSTRING_PTR(str)[i] <= 'z')
      RSTRING_PTR(str)[i] -= 'a' - 'A';
  return Qnil;
}

/* [1, 2.5, ...] -> their sum as a Float, and the count pushed onto the Array.
 */
static VALUE fixture_sum(VALUE self, VALUE ary) {
  double sum = 0;
  long i, count = RARRAY_LEN(ary);
  (void)self;
  for (i = 0; i < count; ++i) {
    VALUE item = RARRAY_PTR(ary)[i];
    sum +=
        TYPE_IS_FLOAT(item) ? ((struct RFloat*)item)->value : rb_num2dbl(item);
  }
  rb_ary_push(ary, INT2FIX(count));
  return rb_float_new(sum);
}

static VALUE call_name(VALUE object) {
  return rb_funcall(object, rb_intern("name"), 0);
}

/* object.name, or the message of what it raised. */
static VALUE fixture_name_of(VALUE self, VALUE object) {
  int state = 0;
  VALUE name = rb_protect(call_name, object, &state);
  (void)self;
  return state ? rb_funcall(rb_errinfo(), rb_intern("message"), 0) : name;
}

static VALUE fixture_join(VALUE self, VALUE a, VALUE b) {
  VALUE list = rb_ary_new();
  (void)self;
  rb_ary_push(list, a);
  rb_ary_push(list, b);
  return rb_funcall(list, rb_intern("join"), 1, rb_str_new2("-"));
}

static VALUE add_scaled(VALUE item, VALUE total) {
  long* sum = (long*)total;
  *sum += FIX2INT(item) * 10;
  return Qnil;
}

/* The sum of ten times each item, through a C block. */
static VALUE fixture_scaled(VALUE self, VALUE list) {
  long sum = 0;
  (void)self;
  rb_iterate(rb_each, list, add_scaled, (VALUE)&sum);
  return rb_int2inum(sum);
}

__declspec(dllexport) void Init_ext_fixture(void) {
  VALUE counter = rb_define_class("Counter", rb_cObject);
  VALUE fixture = rb_define_module("ExtFixture");
  rb_define_alloc_func(counter, counter_alloc);
  rb_define_method(counter, "initialize", counter_initialize, -1);
  rb_define_method(counter, "add", counter_add, 1);
  rb_define_method(counter, "total", counter_total, 0);
  rb_define_method(counter, "each", counter_each, 0);
  rb_define_const(fixture, "VERSION", rb_str_new2("1.0"));
  rb_define_module_function(fixture, "reverse", fixture_reverse, 1);
  rb_define_module_function(fixture, "upcase!", fixture_upcase, 1);
  rb_define_module_function(fixture, "sum", fixture_sum, 1);
  rb_define_module_function(fixture, "name_of", fixture_name_of, 1);
  rb_define_module_function(fixture, "join", fixture_join, 2);
  rb_define_module_function(fixture, "scaled", fixture_scaled, 1);
}
