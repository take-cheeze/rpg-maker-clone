/* What translate.rb turns into C: every kind of arithmetic with awkward
 * values, as a sum that the interpreter and translated code must agree on. */
#include <stdint.h>

static const uint32_t integers[] = {
    0,          1,          2,          7,          127,       128,
    255,        256,        32767,      32768,      65535,     0x12345678,
    0x7FFFFFFF, 0x80000000, 0x80000001, 0xFFFFFFFE, 0xFFFFFFFF};
#define INTEGERS (sizeof(integers) / sizeof(*integers))
static uint32_t sum;

static void add(uint32_t value) {
  sum = (sum << 5 | sum >> 27) ^ value;
}

/* Flags: only those the instruction defines. */
#define FLAGS(insn, mask, ...)                                                \
  do {                                                                        \
    uint32_t flags;                                                           \
    __asm__ volatile(insn "\n\tpushf\n\tpop %0" : "=&r"(flags), __VA_ARGS__); \
    add(flags & (mask));                                                      \
  } while (0)

static void multiply(uint32_t x, uint32_t y) {
  uint32_t a = x, d = 0;
  FLAGS("mull %3", 0x801, "+a"(a), "=d"(d) : "r"(y) : "cc");
  add(a), add(d);
  a = x;
  FLAGS("imull %3", 0x801, "+a"(a), "=d"(d) : "r"(y) : "cc");
  add(a), add(d);
  a = x, d = 0xAAAA5555;
  FLAGS("mulw %w3", 0x801, "+a"(a), "+d"(d) : "r"(y) : "cc");
  add(a), add(d);
  a = x, d = 0xAAAA5555;
  FLAGS("imulw %w3", 0x801, "+a"(a), "+d"(d) : "r"(y) : "cc");
  add(a), add(d);
  a = x;
  FLAGS("mulb %b2", 0x801, "+a"(a) : "c"(y) : "cc");
  add(a);
  a = x;
  FLAGS("imulb %b2", 0x801, "+a"(a) : "c"(y) : "cc");
  add(a);
}

static void divide(uint32_t x, uint32_t y) {
  uint32_t a = x, d = 0;
  if (!y)
    return;
  __asm__ volatile("divl %2" : "+a"(a), "+d"(d) : "r"(y) : "cc");
  add(a), add(d);
  if (y > 1) {
    a = x, d = y - 1; /* the largest that fits */
    __asm__ volatile("divl %2" : "+a"(a), "+d"(d) : "r"(y) : "cc");
    add(a), add(d);
  }
  if (x != 0x80000000 || y != 0xFFFFFFFF) {
    a = x;
    __asm__ volatile("cltd\n\tidivl %2" : "+a"(a), "=&d"(d) : "r"(y) : "cc");
    add(a), add(d);
  }
  if (y & 0xFFFF) {
    a = x, d = 0xAAAA0000;
    __asm__ volatile("divw %w2" : "+a"(a), "+d"(d) : "r"(y) : "cc");
    add(a), add(d);
    if ((x & 0xFFFF) != 0x8000 || (y & 0xFFFF) != 0xFFFF) {
      a = x, d = (x & 0x8000) ? 0xFFFF : 0;
      __asm__ volatile("idivw %w2" : "+a"(a), "+d"(d) : "r"(y) : "cc");
      add(a), add(d);
    }
  }
  if (y & 0xFF) {
    a = x & 0xFFFF00FF;
    __asm__ volatile("divb %b1" : "+a"(a) : "c"(y) : "cc");
    add(a);
    if ((x & 0xFF) != 0x80 || (y & 0xFF) != 0xFF) {
      a = (x & 0xFFFF0000) | (uint16_t)(int8_t)x;
      __asm__ volatile("idivb %b1" : "+a"(a) : "c"(y) : "cc");
      add(a);
    }
  }
}

/* String instructions: repeated and not, each size, odd addresses, over a
 * page's end, onto themselves, and compares that end early, late or never. */
static uint8_t text[3 * 4096];

#define STRING(insn, to, from, count, value)                                   \
  {                                                                            \
    uint32_t a = (value), c = (count), d = (uint32_t)(to),                     \
             s = (uint32_t)(from), flags;                                      \
    __asm__ volatile("cld\n\tcmpl %%eax, %%ecx\n\t" insn "\n\tpushf\n\tpop %4" \
                     : "+a"(a), "+c"(c), "+D"(d), "+S"(s), "=&d"(flags)        \
                     :                                                         \
                     : "cc", "memory");                                        \
    add(a), add(c), add(d - (uint32_t)text), add(s - (uint32_t)text);          \
    add(flags & 0x8D5);                                                        \
  }

static void strings(uint32_t offset, uint32_t count) {
  uint8_t* const page = text + 4096 - ((uint32_t)text & 4095) + 4096;
  uint8_t *const to = page - offset, *const from = page - 2048 + offset % 3;
  for (uint32_t i = 0; i < sizeof(text); ++i)
    text[i] = (uint8_t)(i * 7 >> 3);
#define SIZES_OF(insn, value)                      \
  STRING(insn "b", to, from, count, value);        \
  STRING(insn "w", to, from, count, value);        \
  STRING(insn "l", to, from, count, value);        \
  STRING("rep " insn "b", to, from, count, value); \
  STRING("rep " insn "w", to, from, count, value); \
  STRING("rep " insn "l", to, from, count, value)
  SIZES_OF("movs", 1);
  SIZES_OF("cmps", 2); /* equal to the end, as just copied */
  SIZES_OF("stos", 0x81828384);
  SIZES_OF("scas", 0x81828384);
  STRING("rep movsb", to + 1, to, count, 0); /* repeats the first */
  STRING("rep movsl", to + 4, to, count, 0);
  STRING("rep movsb", to, to + 1, count, 0);
  STRING("lodsb", to, from, count, 0x11223344);
  STRING("lodsw", to, from, count, 0x11223344);
  STRING("lodsl", to, from, count, 0x11223344);
  to[count / 2] = 0;
  STRING("repne scasb", to, from, count, 0);
  STRING("repne scasb", to, from, 0xFFFFFFFF, 0);
  STRING("repne cmpsb", to, from, count, 0);
  STRING("repe cmpsb", to, to + 1, count, 0);
  STRING("xchgl %%eax, (%%edi)", to, from, count, 0x55667788);
  STRING("xchgb %%ah, (%%edi)", to, from, count, 0x55667788);
  for (uint32_t i = 0; i < sizeof(text); ++i)
    add(text[i]);
}

/* Every condition after a comparison, in each size, and after an addition. */
static void compare(uint32_t x, uint32_t y) {
#define CONDITION(name, op, type)                 \
  {                                               \
    uint8_t is;                                   \
    __asm__ volatile(op "\n\tset" name " %0"      \
                     : "=&a"(is)                  \
                     : "c"((type)x), "d"((type)y) \
                     : "cc");                     \
    add(is);                                      \
  }
#define CONDITIONS(op, type) \
  CONDITION("o", op, type);  \
  CONDITION("no", op, type); \
  CONDITION("b", op, type);  \
  CONDITION("ae", op, type); \
  CONDITION("e", op, type);  \
  CONDITION("ne", op, type); \
  CONDITION("be", op, type); \
  CONDITION("a", op, type);  \
  CONDITION("s", op, type);  \
  CONDITION("ns", op, type); \
  CONDITION("p", op, type);  \
  CONDITION("np", op, type); \
  CONDITION("l", op, type);  \
  CONDITION("ge", op, type); \
  CONDITION("le", op, type); \
  CONDITION("g", op, type);
  CONDITIONS("cmpl %2, %1", uint32_t);
  CONDITIONS("cmpw %w2, %w1", uint32_t);
  CONDITIONS("cmpb %b2, %b1", uint32_t);
  CONDITIONS("push %%ecx\n\taddl %2, %%ecx\n\tpop %%ecx", uint32_t);
  CONDITIONS("cmpl %2, %1\n\tpush %%ecx\n\tincl %%ecx\n\tpop %%ecx", uint32_t);
  CONDITIONS("movb %%cl, %%ah\n\tsahf", uint32_t);
}

static const double reals[] = {
    0.0,     -0.0,    1.0,      -1.0,         0.5,           1.5,
    2.5,     -2.5,    3.7,      -3.7,         1e-3,          100.25,
    32767.5, 32768.0, -32769.0, 2147483647.5, -2147483648.5, 4e9,
    1e18,    1e300,   1e-310,   1.0 / 0.0,    -1.0 / 0.0,    0.0 / 0.0};
#define REALS (sizeof(reals) / sizeof(*reals))

/* NaN's sign and payload are the CPU's own business. */
static void add_real(double value) {
  union {
    double real;
    uint32_t half[2];
  } u = {value};
  if (value != value)
    add(0x7FF80000);
  else
    add(u.half[0]), add(u.half[1]);
}

#define X87_1(insn)                            \
  {                                            \
    double r;                                  \
    __asm__ volatile(insn : "=t"(r) : "0"(x)); \
    add_real(r);                               \
  }
#define X87_2(insn)                                              \
  {                                                              \
    double r;                                                    \
    __asm__ volatile(insn : "=t"(r) : "0"(x), "u"(y) : "st(1)"); \
    add_real(r);                                                 \
  }
#define X87_COMPARE(insn)                          \
  {                                                \
    uint32_t r = 0;                                \
    __asm__ volatile("fldl %1\n\tfldl %2\n\t" insn \
                     : "+a"(r)                     \
                     : "m"(y), "m"(x)              \
                     : "cc", "st");                \
    add(r & 0x4500);                               \
  }
#define X87_FLAGS(insn)                                    \
  {                                                        \
    uint32_t r;                                            \
    __asm__ volatile("fldl %1\n\tfldl %2\n\t" insn         \
                     "\n\tpushf\n\tpop %0\n\tfstp %%st(0)" \
                     : "=r"(r)                             \
                     : "m"(y), "m"(x)                      \
                     : "cc", "st");                        \
    add(r & 0x45);                                         \
  }

static void real_pair(double x, double y) {
  float f = (float)y;
  int32_t i = (int32_t)integers[(uint32_t)(sum % INTEGERS)];
  int16_t s = (int16_t)i;
  X87_2("faddp");
  X87_2("fmulp");
  X87_2("fsubp");
  X87_2("fsubrp");
  X87_2("fdivp");
  X87_2("fdivrp");
  X87_2("fadd %%st(1)\n\tfstp %%st(1)");
  X87_2("fsub %%st(1)\n\tfstp %%st(1)");
  X87_2("fsubr %%st(1)\n\tfstp %%st(1)");
  X87_2("fdivr %%st(1)\n\tfstp %%st(1)");
  X87_2("fadd %%st, %%st(1)\n\tfxch\n\tfstp %%st(1)");
  X87_2("fsub %%st, %%st(1)\n\tfxch\n\tfstp %%st(1)");
  X87_2("fdiv %%st, %%st(1)\n\tfxch\n\tfstp %%st(1)");
  X87_COMPARE("fcompp\n\tfnstsw %%ax");
  X87_COMPARE("fucompp\n\tfnstsw %%ax");
  X87_COMPARE("fcomp %%st(1)\n\tfnstsw %%ax\n\tfstp %%st(0)");
  X87_COMPARE("fcoml %1\n\tfnstsw %%ax\n\tfcompp");
  X87_FLAGS("fcomip");
  X87_FLAGS("fucomip");
#define X87_MEMORY(insn, operand)                                  \
  {                                                                \
    double r;                                                      \
    __asm__ volatile(insn " %2" : "=t"(r) : "0"(x), "m"(operand)); \
    add_real(r);                                                   \
  }
  X87_MEMORY("fadds", f);
  X87_MEMORY("fmull", y);
  X87_MEMORY("fsubrs", f);
  X87_MEMORY("fdivl", y);
  X87_MEMORY("fiaddl", i);
  X87_MEMORY("fimuls", s);
  X87_MEMORY("fisubrl", i);
  X87_MEMORY("fidivrs", s);
}

static void real(double x) {
  X87_1("fchs");
  X87_1("fabs");
  X87_1("fsqrt");
  {
    float f;
    __asm__ volatile("fsts %0" : "=m"(f) : "t"(x));
    add_real(f);
  }
  /* Conversions, in every rounding mode. */
  for (uint32_t mode = 0; mode < 4; ++mode) {
    uint16_t before, control;
    int16_t i16;
    int32_t i32;
    int64_t i64;
    double r;
    __asm__ volatile("fnstcw %0" : "=m"(before));
    control = (uint16_t)((before & ~0xC00) | mode << 10);
    __asm__ volatile(
        "fldcw %4\n\tfld %%st\n\tfistps %0\n\tfistl %1\n\t"
        "fld %%st\n\tfistpll %2\n\tfrndint\n\tfldcw %5"
        : "=m"(i16), "=m"(i32), "=m"(i64), "=t"(r)
        : "m"(control), "m"(before), "3"(x));
    add((uint32_t)i16), add((uint32_t)i32);
    add((uint32_t)i64), add((uint32_t)(i64 >> 32));
    add_real(r);
  }
}

/* Functions whose last bits differ between maths libraries. */
static void rounded(double value) {
  add((uint32_t)(int32_t)(value * 1e6));
}

static void functions(double x) {
  double r;
#define FUNCTION(insn, first, second)                            \
  __asm__ volatile(insn                                          \
                   : "=t"(r)                                     \
                   : "0"((double)(first)), "u"((double)(second)) \
                   : "st(1)");                                   \
  rounded(r);
#define FUNCTION_1(insn)                     \
  __asm__ volatile(insn : "=t"(r) : "0"(x)); \
  rounded(r);
  FUNCTION_1("fsin");
  FUNCTION_1("fcos");
  FUNCTION_1("fptan\n\tfstp %%st(0)");
  FUNCTION_1("fsincos\n\tfaddp");
  FUNCTION_1("f2xm1");
  FUNCTION("fpatan", x, 0.75);
  FUNCTION("fyl2x", x + 1, 1.5);
  FUNCTION("fyl2xp1", x / 8, 1.5);
  FUNCTION("fscale\n\tfstp %%st(1)", x, 3.0);
  FUNCTION_1("fldpi\n\tfmulp");
  FUNCTION_1("fldl2e\n\tfaddp");
  FUNCTION_1("fldln2\n\tfaddp");
  FUNCTION_1("fldl2t\n\tfaddp");
  FUNCTION_1("fldlg2\n\tfaddp");
}

/* 64-bit integers through x87, which has more bits for them than a double. */
static void copy_integers(void) {
  for (uint32_t i = 0; i < INTEGERS; ++i) {
    const uint64_t from = (uint64_t)integers[i] << 32 | integers[16 - i];
    uint64_t to, swapped[2];
    __asm__ volatile("fildll %1\n\tfistpll %0" : "=m"(to) : "m"(from) : "st");
    add((uint32_t)to), add((uint32_t)(to >> 32));
    __asm__ volatile(
        "fildll %1\n\tfld1\n\tfxch\n\tfistpll %0\n\t"
        "fistpll 8%0"
        : "=o"(swapped)
        : "m"(from)
        : "st");
    add((uint32_t)swapped[0]), add((uint32_t)(swapped[0] >> 32));
  }
}

__declspec(dllexport) uint32_t __stdcall Arithmetic(int which) {
  sum = 1;
  for (uint32_t i = 0; i < INTEGERS && which == 0; ++i)
    for (uint32_t j = 0; j < INTEGERS; ++j) {
      multiply(integers[i], integers[j]);
      divide(integers[i], integers[j]);
      compare(integers[i], integers[j]);
    }
  for (uint32_t i = 0; i < REALS && which == 1; ++i) {
    real(reals[i]);
    for (uint32_t j = 0; j < REALS; ++j)
      real_pair(reals[i], reals[j]);
  }
  for (int i = -8; i <= 8 && which == 2; ++i)
    functions(i / 10.0);
  if (which == 3)
    copy_integers();
  for (uint32_t i = 0; i < 9 && which == 4; ++i)
    for (uint32_t count = 0; count < 40; count += 13)
      strings(i, count);
  if (which == 4)
    strings(4000, 1024);
  return sum;
}

/* Raised in translated code, so that the interpreter has to take over. */
__declspec(dllexport) int __stdcall Divide(int x, int y) {
  return x / y;
}

/* Code that changes itself, in a loop and in a function called again. Only the
 * emulator lets it: Windows maps code read-only. */
__declspec(dllexport) int __stdcall Patch(void) {
  extern uint8_t patched[] __asm__("patched");
  int sum = 0, count = 3;
  __asm__ volatile(
      "1:\taddl $1, %0\n\tmovb $5, 1b+2\n\tdecl %1\n\tjnz 1b\n\t"
      "movb $1, 1b+2"
      : "+a"(sum), "+c"(count)
      :
      : "cc", "memory");
  for (int i = 1; i <= 3; ++i) {
    int value;
    patched[1] = (uint8_t)i;
    __asm__ volatile("call patched" : "=a"(value) : : "memory");
    sum = sum * 10 + value;
  }
  return sum;
}
__asm__(".text\npatched:\tmovl $9, %eax\n\tret\n");
