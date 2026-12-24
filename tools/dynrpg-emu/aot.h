/* What translated code (translate.rb) and the host share. */
#ifndef DYNRPG_AOT_H
#define DYNRPG_AOT_H
#include <math.h>
#include <stdint.h>
#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Bytes a block overwrote, kept only when it is being checked. */
typedef struct {
  uint8_t* at;
  uint32_t old, size;
} AotWrite;

/* The x87 registers as translated code works on them, by physical number. */
typedef struct {
  double st[8];
  uint32_t top, sw, cw;
  uint32_t written; /* a bit for each register that was set */
  uint32_t big;     /* a register may hold an integer a double cannot */
} AotFpu;

struct FPU;

typedef struct {
  uint32_t* r; /* the CPU's eight registers */
  uint32_t eflags;
  uint8_t* physical; /* guest memory */
  /* Per guest page, what to add to an address in it for where that is here.
   * AOT_NONE leaves the access to the interpreter: unmapped, or a store to
   * translated code. */
  const uintptr_t* loads;
  const uintptr_t* stores;
  uint32_t delta;     /* how far the DLL was moved */
  uint32_t count;     /* instructions the run completed */
  int32_t budget;     /* blocks it may still go on to; 1 stops after one */
  uint32_t undefined; /* flags it left undefined */
  uint8_t* written;   /* set for each physical page stored to */
  AotWrite* log;      /* null unless checking */
  uint32_t logged;
  struct FPU* core_fpu;
  uint32_t fpu_loaded; /* `fpu` is what counts, not core_fpu */
  AotFpu fpu;
} Aot;

#define AOT_NONE 1

typedef struct {
  uint32_t rva, size;
  uint32_t (*run)(Aot*, uint32_t entry); /* returns where to go on */
  uint32_t entry;                        /* which of run's blocks this is */
} AotBlock;

typedef struct {
  uint64_t hash; /* FNV-1a of the DLL file the blocks were translated from */
  const AotBlock* blocks;
  uint32_t count;
} AotModule;

extern const AotModule aot_modules[];
extern const uint32_t aot_module_count;

/* The CPU's state, for running blocks in place of the interpreter. */
struct CPUI386;
uint32_t* aot_registers(struct CPUI386* cpu);
uint32_t aot_flags(struct CPUI386* cpu);
void aot_set_flags(struct CPUI386* cpu, uint32_t flags);
uint32_t aot_ip(struct CPUI386* cpu);
void aot_set_ip(struct CPUI386* cpu, uint32_t ip);
/* Where the instruction that raised starts. */
uint32_t aot_fault_ip(struct CPUI386* cpu);
struct FPU* aot_core_fpu(struct CPUI386* cpu);

/* Between the core's x87 registers and translated code's. */
void aot_fpu_load(struct FPU* from, AotFpu* to);
void aot_fpu_store(struct FPU* to, const AotFpu* from);
/* The core's whole x87 state, for going back to it. */
#define AOT_FPU_STATE 1024
void aot_fpu_save(const struct FPU* fpu, void* state);
void aot_fpu_restore(struct FPU* fpu, const void* state);

static inline uint32_t aot_load(const uint8_t* at, uint32_t size) {
  uint32_t value = 0;
  memcpy(&value, at, size);
  return value;
}

/* Out of the way: only checking logs. */
void aot_log(Aot* a, uint8_t* at, uint32_t size);

/* What a function of translated code (one or more blocks) starts and ends
 * with. Everything it works on is in locals, which the compiler can keep in
 * registers; nothing else reads the CPU's state meanwhile. */
#define AOT_ENTER                                                        \
  uint32_t r0 = a->r[0], r1 = a->r[1], r2 = a->r[2], r3 = a->r[3],       \
           r4 = a->r[4], r5 = a->r[5], r6 = a->r[6], r7 = a->r[7];       \
  AotF f = aot_unpack(a->eflags);                                        \
  uint8_t* const physical = a->physical;                                 \
  uint8_t* const written = a->written;                                   \
  const uintptr_t* const loads = a->loads;                               \
  const uintptr_t* const stores = a->stores;                             \
  const uint32_t delta = a->delta;                                       \
  const int logging = a->log != 0;                                       \
  int32_t budget = a->budget;                                            \
  uint32_t ip, n = 0, u = 0, at = 0;                                     \
  (void)physical, (void)written, (void)loads, (void)stores, (void)delta, \
      (void)logging;

#define AOT_LEAVE                                         \
  a->r[0] = r0, a->r[1] = r1, a->r[2] = r2, a->r[3] = r3; \
  a->r[4] = r4, a->r[5] = r5, a->r[6] = r6, a->r[7] = r7; \
  a->eflags = aot_pack(a->eflags, f);                     \
  a->budget = budget;                                     \
  a->count = n;                                           \
  a->undefined = u;                                       \
  return ip;

/* The same for x87: x0..x7 are the registers counted from `base`, and `depth`
 * is where the top is among them. The translator knows every block's depth, so
 * that a stack slot is a plain variable. */
#define AOT_X87_ENTER(offset)                                            \
  if (!a->fpu_loaded) {                                                  \
    aot_fpu_load(a->core_fpu, &a->fpu);                                  \
    a->fpu_loaded = 1;                                                   \
  }                                                                      \
  const uint32_t base = a->fpu.top - (offset);                           \
  double x0 = a->fpu.st[base & 7], x1 = a->fpu.st[(base + 1) & 7],       \
         x2 = a->fpu.st[(base + 2) & 7], x3 = a->fpu.st[(base + 3) & 7], \
         x4 = a->fpu.st[(base + 4) & 7], x5 = a->fpu.st[(base + 5) & 7], \
         x6 = a->fpu.st[(base + 6) & 7], x7 = a->fpu.st[(base + 7) & 7]; \
  uint32_t sw = a->fpu.sw, cw = a->fpu.cw, depth = 0, w = 0;             \
  const uint32_t big = a->fpu.big;                                       \
  (void)big;

#define AOT_X87_LEAVE                                                 \
  a->fpu.st[base & 7] = x0, a->fpu.st[(base + 1) & 7] = x1;           \
  a->fpu.st[(base + 2) & 7] = x2, a->fpu.st[(base + 3) & 7] = x3;     \
  a->fpu.st[(base + 4) & 7] = x4, a->fpu.st[(base + 5) & 7] = x5;     \
  a->fpu.st[(base + 6) & 7] = x6, a->fpu.st[(base + 7) & 7] = x7;     \
  a->fpu.written |= (w << (base & 7) | w >> (8 - (base & 7))) & 0xFF; \
  a->fpu.top = (base + depth) & 7, a->fpu.sw = sw, a->fpu.cw = cw;

/* Where a function can stop: nearly every access can, so an exit is only the
 * number of one of these. */
typedef struct {
  uint32_t target;
  uint16_t undefined;
  uint8_t count, depth;
} AotExit;

#define EXIT(number) \
  {                  \
    at = number;     \
    goto away;       \
  }

/* Finds an address here; 0 for what a block leaves to the interpreter, which
 * includes accesses split across pages. */
#define LOAD_AT(p, address, size) aot_at(loads, &p, address, size)
#define STORE_AT(p, address, size) aot_at(stores, &p, address, size)
static inline int aot_at(const uintptr_t* table,
                         uint8_t** p,
                         uint32_t address,
                         uint32_t size) {
  const uintptr_t offset = table[address >> 12];
  if (offset == AOT_NONE || (address & 0xFFF) > 0x1000 - size)
    return 0;
  *p = (uint8_t*)(offset + address);
  return 1;
}

#define STORING(at, size)           \
  if (__builtin_expect(logging, 0)) \
    aot_log(a, at, size);           \
  written[(size_t)((at) - physical) >> 12] = 1

#define STORE(at, value, size)     \
  do {                             \
    const uint32_t stored = value; \
    STORING(at, size);             \
    memcpy(at, &stored, size);     \
  } while (0)

/* The functions that set flags take `live`, those anything may still read: the
 * interpreter can take over at nearly every instruction, so the compiler cannot
 * tell. The others are left as they were.
 *
 * Flags as what they are worked out from, so that one nobody reads costs
 * nothing: zf is zr == 0, sf and of are the top bits of sr and ov, pf is the
 * parity of pr's low byte and af is bit 4 of ax. Only cf is itself. */
typedef struct {
  uint32_t cf, pr, ax, zr, sr, ov;
} AotF;

#define AOT_PF (!__builtin_parity(f.pr & 0xFF))
#define AOT_ZF (f.zr == 0)
#define AOT_SF (f.sr >> 31)
#define AOT_OF (f.ov >> 31)

static inline AotF aot_unpack(uint32_t e) {
  AotF f = {e & 1, ~e >> 2 & 1, e, ~e & 0x40, e << 24, e << 20};
  return f;
}

static inline uint32_t aot_pack(uint32_t e, AotF f) {
  return (e & ~0x8D5u) | f.cf | (uint32_t)AOT_PF << 2 | (f.ax & 0x10) |
         (uint32_t)AOT_ZF << 6 | AOT_SF << 7 | AOT_OF << 11;
}

static inline uint32_t aot_mask(int bits) {
  return 0xFFFFFFFFu >> (32 - bits);
}

static inline void aot_result(AotF* f, uint32_t r, int bits, uint32_t live) {
  if (live & 0x40)
    f->zr = r;
  if (live & 4)
    f->pr = r;
  if (live & 0x80)
    f->sr = r << (32 - bits);
}

static inline uint32_t aot_add(AotF* f,
                               uint32_t x,
                               uint32_t y,
                               uint32_t carry,
                               int bits,
                               uint32_t live) {
  const uint32_t mask = aot_mask(bits);
  const uint64_t wide = (uint64_t)(x & mask) + (y & mask) + carry;
  const uint32_t r = (uint32_t)wide & mask;
  if (live & 1)
    f->cf = (uint32_t)(wide >> bits) & 1;
  if (live & 0x10)
    f->ax = x ^ y ^ r;
  if (live & 0x800)
    f->ov = (~(x ^ y) & (x ^ r)) << (32 - bits);
  aot_result(f, r, bits, live);
  return r;
}

static inline uint32_t aot_sub(AotF* f,
                               uint32_t x,
                               uint32_t y,
                               uint32_t borrow,
                               int bits,
                               uint32_t live) {
  const uint32_t mask = aot_mask(bits);
  const uint32_t r = (x - y - borrow) & mask;
  if (live & 1)
    f->cf = (uint64_t)(x & mask) < (uint64_t)(y & mask) + borrow;
  if (live & 0x10)
    f->ax = x ^ y ^ r;
  if (live & 0x800)
    f->ov = ((x ^ y) & (x ^ r)) << (32 - bits);
  aot_result(f, r, bits, live);
  return r;
}

static inline uint32_t aot_logic(AotF* f, uint32_t r, int bits, uint32_t live) {
  r &= aot_mask(bits);
  if (live & 1)
    f->cf = 0;
  if (live & 0x800)
    f->ov = 0;
  if (live & 0x10)
    f->ax = 0;
  aot_result(f, r, bits, live);
  return r;
}

static inline uint32_t aot_shl(AotF* f,
                               uint32_t x,
                               uint32_t n,
                               int bits,
                               uint32_t live) {
  x &= aot_mask(bits);
  n &= 31;
  if (!n)
    return x;
  const uint32_t r = (x << n) & aot_mask(bits);
  if (live & 1)
    f->cf = n <= (uint32_t)bits ? x >> (bits - n) & 1 : 0;
  if (live & 0x800)
    f->ov = (r >> (bits - 1) ^ (n <= (uint32_t)bits ? x >> (bits - n) & 1 : 0))
            << 31;
  aot_result(f, r, bits, live);
  return r;
}

static inline uint32_t aot_shr(AotF* f,
                               uint32_t x,
                               uint32_t n,
                               int bits,
                               uint32_t live) {
  x &= aot_mask(bits);
  n &= 31;
  if (!n)
    return x;
  const uint32_t r = x >> n;
  if (live & 1)
    f->cf = x >> (n - 1) & 1;
  if (live & 0x800)
    f->ov = x << (32 - bits);
  aot_result(f, r, bits, live);
  return r;
}

static inline uint32_t aot_sar(AotF* f,
                               uint32_t x,
                               uint32_t n,
                               int bits,
                               uint32_t live) {
  const int32_t s = (int32_t)(x << (32 - bits)) >> (32 - bits);
  n &= 31;
  if (!n)
    return x & aot_mask(bits);
  const uint32_t r = (uint32_t)(s >> n) & aot_mask(bits);
  if (live & 1)
    f->cf = (uint32_t)(s >> (n - 1)) & 1;
  if (live & 0x800)
    f->ov = 0;
  aot_result(f, r, bits, live);
  return r;
}

static inline uint32_t aot_imul(AotF* f,
                                uint32_t x,
                                uint32_t y,
                                int bits,
                                uint32_t live) {
  const int64_t a = (int32_t)(x << (32 - bits)) >> (32 - bits);
  const int64_t b = (int32_t)(y << (32 - bits)) >> (32 - bits);
  const uint32_t r = (uint32_t)(a * b) & aot_mask(bits);
  const uint32_t over = a * b != (int32_t)(r << (32 - bits)) >> (32 - bits);
  if (live & 1)
    f->cf = over;
  if (live & 0x800)
    f->ov = over << 31;
  aot_result(f, r, bits, live);
  return r;
}

/* One-operand mul and imul: the double-width product. */
static inline uint64_t aot_mul(AotF* f,
                               uint32_t x,
                               uint32_t y,
                               int bits,
                               uint32_t live) {
  const uint64_t r = (uint64_t)(x & aot_mask(bits)) * (y & aot_mask(bits));
  const uint32_t over = r >> bits != 0;
  if (live & 1)
    f->cf = over;
  if (live & 0x800)
    f->ov = over << 31;
  aot_result(f, (uint32_t)r & aot_mask(bits), bits, live);
  return r;
}

static inline uint64_t aot_imul_wide(AotF* f,
                                     uint32_t x,
                                     uint32_t y,
                                     int bits,
                                     uint32_t live) {
  const int64_t a = (int32_t)(x << (32 - bits)) >> (32 - bits);
  const int64_t b = (int32_t)(y << (32 - bits)) >> (32 - bits);
  aot_imul(f, x, y, bits, live);
  return (uint64_t)(a * b);
}

/* False for what raises, which is left to the interpreter. */
/* A string instruction, its count given for a `rep` and 1 without; what it
 * moves its registers by is in the block. Returns 0, having done nothing, when
 * a page it reaches is the interpreter's, when it goes downwards, or when the
 * log is too short for it. Units have to stay in one page.
 * `fill` and `move` come after the check of all the pages they touch. */
static inline int aot_pages(const uintptr_t* table,
                            uint32_t address,
                            uint32_t bytes) {
  if (!bytes)
    return 1;
  if (bytes > 0x1000000 || address + bytes - 1 < address)
    return 0;
  for (uint32_t page = address >> 12; page <= (address + bytes - 1) >> 12;
       ++page)
    if (table[page] == AOT_NONE)
      return 0;
  return 1;
}

static inline int aot_stringable(const Aot* a,
                                 const uint32_t address,
                                 uint32_t size) {
  return !(a->eflags & 0x400) && address % size == 0;
}

static inline void aot_stored(Aot* a,
                              uint8_t* at,
                              uint32_t bytes,
                              uint32_t size) {
  if (__builtin_expect(a->log != 0, 0))
    for (uint32_t i = 0; i < bytes; i += size)
      aot_log(a, at + i, size);
  a->written[(size_t)(at - a->physical) >> 12] = 1;
}

/* From `at` to its page's end, or all of `bytes`. */
static inline uint32_t aot_chunk(uint32_t at, uint32_t bytes) {
  const uint32_t rest = 0x1000 - (at & 0xFFF);
  return bytes < rest ? bytes : rest;
}

#define AOT_LONGEST_LOGGED 48

static inline int aot_stos(Aot* a,
                           uint32_t to,
                           uint32_t value,
                           uint32_t count,
                           uint32_t size) {
  if (count > 0x1000000 || !aot_stringable(a, to, size) ||
      (a->log && count > AOT_LONGEST_LOGGED) ||
      !aot_pages(a->stores, to, count * size))
    return 0;
  for (uint32_t left = count * size; left;) {
    const uint32_t bytes = aot_chunk(to, left);
    uint8_t* const p = (uint8_t*)(a->stores[to >> 12] + to);
    aot_stored(a, p, bytes, size);
    if (size == 1)
      memset(p, (int)(value & 0xFF), bytes);
    else
      for (uint32_t i = 0; i < bytes; i += size)
        memcpy(p + i, &value, size);
    to += bytes;
    left -= bytes;
  }
  return 1;
}

static inline int aot_movs(Aot* a,
                           uint32_t to,
                           uint32_t from,
                           uint32_t count,
                           uint32_t size) {
  if (count > 0x1000000 || !aot_stringable(a, to, size) || from % size ||
      (a->log && count > AOT_LONGEST_LOGGED) ||
      !aot_pages(a->stores, to, count * size) ||
      !aot_pages(a->loads, from, count * size))
    return 0;
  for (uint32_t left = count * size; left;) {
    const uint32_t bytes = aot_chunk(from, aot_chunk(to, left));
    uint8_t* const p = (uint8_t*)(a->stores[to >> 12] + to);
    const uint8_t* const q = (const uint8_t*)(a->loads[from >> 12] + from);
    aot_stored(a, p, bytes, size);
    /* Copying onto what is still to be read repeats it. */
    if (p > q && p < q + bytes)
      for (uint32_t i = 0; i < bytes; i += size)
        memcpy(p + i, q + i, size);
    else
      memmove(p, q, bytes);
    to += bytes;
    from += bytes;
    left -= bytes;
  }
  return 1;
}

/* scas compares `value`, cmps what is at `from` (`compare`). Goes on while the
 * two are equal (`equal` 1) or differ (0). `count` becomes what is left, `x`
 * and `y` the last two compared; those are untouched when count is 0. */
static inline int aot_scan(const Aot* a,
                           int compare,
                           uint32_t from,
                           uint32_t to,
                           uint32_t* count,
                           uint32_t size,
                           int equal,
                           uint32_t* x,
                           uint32_t* y) {
  if (!aot_stringable(a, to, size) || (compare && from % size))
    return 0;
  for (uint32_t left = *count; left;) {
    uint8_t *p, *q = 0;
    if (!aot_at(a->loads, &p, to, size) ||
        (compare && !aot_at(a->loads, &q, from, size)))
      return 0;
    uint32_t units = (0x1000 - (to & 0xFFF)) / size;
    if (compare && units > (0x1000 - (from & 0xFFF)) / size)
      units = (0x1000 - (from & 0xFFF)) / size;
    if (units > left)
      units = left;
    for (uint32_t i = 0; i < units; ++i) {
      if (compare)
        *x = aot_load(q + i * size, size);
      *y = aot_load(p + i * size, size);
      --left;
      if ((*x == *y) != equal || !left) {
        *count = left;
        return 1;
      }
    }
    to += units * size;
    from += units * size;
  }
  return 1;
}

static inline int aot_div(uint64_t x,
                          uint32_t y,
                          int bits,
                          uint32_t* quotient,
                          uint32_t* rest) {
  y &= aot_mask(bits);
  if (!y || x >> bits >= y)
    return 0;
  *quotient = (uint32_t)(x / y);
  *rest = (uint32_t)(x % y);
  return 1;
}

static inline int aot_idiv(uint64_t x,
                           uint32_t y,
                           int bits,
                           uint32_t* quotient,
                           uint32_t* rest) {
  const int64_t a = (int64_t)(x << (64 - 2 * bits)) >> (64 - 2 * bits);
  const int64_t b = (int32_t)(y << (32 - bits)) >> (32 - bits);
  if (!b || a == INT64_MIN)
    return 0;
  const int64_t q = a / b;
  if (q != (int32_t)((uint32_t)q << (32 - bits)) >> (32 - bits))
    return 0;
  *quotient = (uint32_t)q;
  *rest = (uint32_t)(a % b);
  return 1;
}

/* x87, to the bit what 3rd/tiny386/fpu.c does. */
static inline double aot_f32(const uint8_t* at) {
  float value;
  memcpy(&value, at, 4);
  return value;
}

static inline double aot_f64(const uint8_t* at) {
  double value;
  memcpy(&value, at, 8);
  return value;
}

static inline int64_t aot_i64(const uint8_t* at) {
  int64_t value;
  memcpy(&value, at, 8);
  return value;
}

/* The integers below this are the same in a double. */
#define AOT_EXACT 9007199254740992.0

static inline double aot_round(double x, uint32_t cw) {
  switch (cw >> 10 & 3) {
    case 0:
      return nearbyint(x);
    case 1:
      return floor(x);
    case 2:
      return ceil(x);
    default:
      return trunc(x);
  }
}

static inline uint32_t aot_int(double x, int bits) {
  const double limit = bits == 16 ? 32768.0 : 2147483648.0;
  return x < limit && x >= -limit ? (uint32_t)(int32_t)x : 1u << (bits - 1);
}

static inline uint32_t aot_fcom(uint32_t sw, double x, double y) {
  return (sw & ~0x4500u) | (x > y    ? 0
                            : x < y  ? 0x100u
                            : x == y ? 0x4000u
                                     : 0x4500u);
}

static inline void aot_fcomi(AotF* f, double x, double y) {
  const int unordered = isunordered(x, y);
  f->cf = unordered | (x < y);
  f->zr = !(unordered | (x == y));
  f->pr = !unordered;
}

#ifdef __cplusplus
}
#endif
#endif
