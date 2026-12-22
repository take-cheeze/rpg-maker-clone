/* What translated code (translate.rb) and the host share. */
#ifndef DYNRPG_AOT_H
#define DYNRPG_AOT_H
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

typedef struct {
  uint32_t* r; /* the CPU's eight registers */
  uint32_t eflags;
  uint8_t* physical;     /* guest memory */
  const uint32_t* pages; /* guest page -> physical page, 0 if unmapped */
  uint32_t delta;        /* how far the DLL was moved */
  uint32_t count;        /* instructions the block completed */
  uint32_t undefined;    /* flags it left undefined */
  uint8_t* written;      /* set for each physical page stored to */
  AotWrite* log;         /* null unless checking */
  uint32_t logged;
} Aot;

typedef struct {
  uint32_t rva;
  uint32_t (*run)(Aot*); /* returns where to go on */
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

/* Null for what a block leaves to the interpreter: unmapped, or split across
 * pages. */
static inline uint8_t* aot_at(Aot* a, uint32_t address, uint32_t size) {
  const uint32_t page = a->pages[address >> 12];
  if (!page || (address & 0xFFF) + size > 0x1000)
    return 0;
  return a->physical + (size_t)page * 0x1000 + (address & 0xFFF);
}

static inline uint32_t aot_load(const uint8_t* at, uint32_t size) {
  uint32_t value = 0;
  memcpy(&value, at, size);
  return value;
}

static inline void aot_store(Aot* a,
                             uint8_t* at,
                             uint32_t value,
                             uint32_t size) {
  if (a->log) {
    AotWrite* w = &a->log[a->logged++];
    w->at = at;
    w->old = aot_load(at, size);
    w->size = size;
  }
  memcpy(at, &value, size);
  a->written[(size_t)(at - a->physical) >> 12] = 1;
}

/* Flags are kept apart so that the compiler drops the ones nobody reads. */
typedef struct {
  uint32_t cf, pf, af, zf, sf, of;
} AotF;

static inline AotF aot_unpack(uint32_t e) {
  AotF f = {e & 1, e >> 2 & 1, e >> 4 & 1, e >> 6 & 1, e >> 7 & 1, e >> 11 & 1};
  return f;
}

static inline uint32_t aot_pack(uint32_t e, AotF f) {
  return (e & ~0x8D5u) | f.cf | f.pf << 2 | f.af << 4 | f.zf << 6 | f.sf << 7 |
         f.of << 11;
}

static inline uint32_t aot_mask(int bits) {
  return 0xFFFFFFFFu >> (32 - bits);
}

static inline void aot_result(AotF* f, uint32_t r, int bits) {
  f->zf = r == 0;
  f->sf = r >> (bits - 1) & 1;
  f->pf = !__builtin_parity(r & 0xFF);
}

static inline uint32_t aot_add(AotF* f,
                               uint32_t x,
                               uint32_t y,
                               uint32_t carry,
                               int bits) {
  const uint32_t mask = aot_mask(bits);
  const uint64_t wide = (uint64_t)(x & mask) + (y & mask) + carry;
  const uint32_t r = (uint32_t)wide & mask;
  f->cf = (uint32_t)(wide >> bits) & 1;
  f->af = (x ^ y ^ r) >> 4 & 1;
  f->of = (~(x ^ y) & (x ^ r)) >> (bits - 1) & 1;
  aot_result(f, r, bits);
  return r;
}

static inline uint32_t aot_sub(AotF* f,
                               uint32_t x,
                               uint32_t y,
                               uint32_t borrow,
                               int bits) {
  const uint32_t mask = aot_mask(bits);
  const uint64_t wide = (uint64_t)(x & mask) - (y & mask) - borrow;
  const uint32_t r = (uint32_t)wide & mask;
  f->cf = (uint32_t)(wide >> 63);
  f->af = (x ^ y ^ r) >> 4 & 1;
  f->of = ((x ^ y) & (x ^ r)) >> (bits - 1) & 1;
  aot_result(f, r, bits);
  return r;
}

static inline uint32_t aot_logic(AotF* f, uint32_t r, int bits) {
  r &= aot_mask(bits);
  f->cf = f->of = f->af = 0;
  aot_result(f, r, bits);
  return r;
}

static inline uint32_t aot_shl(AotF* f, uint32_t x, uint32_t n, int bits) {
  x &= aot_mask(bits);
  n &= 31;
  if (!n)
    return x;
  const uint32_t r = (x << n) & aot_mask(bits);
  f->cf = n <= (uint32_t)bits ? x >> (bits - n) & 1 : 0;
  f->of = (r >> (bits - 1) ^ f->cf) & 1;
  aot_result(f, r, bits);
  return r;
}

static inline uint32_t aot_shr(AotF* f, uint32_t x, uint32_t n, int bits) {
  x &= aot_mask(bits);
  n &= 31;
  if (!n)
    return x;
  const uint32_t r = x >> n;
  f->cf = x >> (n - 1) & 1;
  f->of = x >> (bits - 1) & 1;
  aot_result(f, r, bits);
  return r;
}

static inline uint32_t aot_sar(AotF* f, uint32_t x, uint32_t n, int bits) {
  const int32_t s = (int32_t)(x << (32 - bits)) >> (32 - bits);
  n &= 31;
  if (!n)
    return x & aot_mask(bits);
  const uint32_t r = (uint32_t)(s >> n) & aot_mask(bits);
  f->cf = (uint32_t)(s >> (n - 1)) & 1;
  f->of = 0;
  aot_result(f, r, bits);
  return r;
}

static inline uint32_t aot_imul(AotF* f, uint32_t x, uint32_t y, int bits) {
  const int64_t a = (int32_t)(x << (32 - bits)) >> (32 - bits);
  const int64_t b = (int32_t)(y << (32 - bits)) >> (32 - bits);
  const uint32_t r = (uint32_t)(a * b) & aot_mask(bits);
  f->cf = f->of = a * b != (int32_t)(r << (32 - bits)) >> (32 - bits);
  aot_result(f, r, bits);
  return r;
}

#ifdef __cplusplus
}
#endif
#endif
