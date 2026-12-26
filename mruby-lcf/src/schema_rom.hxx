// ROM_SCHEMA: LCF::Schema's Hashes as constant tables
// (mruby-lcf/gen_schema_rom.rb writes them and describes the format). Ruby
// holds a node as its handle, a negative Integer; LCF.rom_get / LCF.rom_keys
// answer Hash#[] / Hash#keys for it, so no schema Hash is ever built.
//
// Included by lcf.cxx and by scripts/bc2cpp-rpg/lcf_schema_rom_check.rb.
#pragma once

#include <mruby.h>
#include <mruby/array.h>
#include <mruby/string.h>
#include <mruby/variable.h>

#include <cstdint>

struct lcf_rom_ext_entry {
  uint8_t kind;
  uint32_t a;
  uint32_t b;
};

extern const unsigned lcf_rom_node_count;
extern const unsigned lcf_rom_ext_count;
extern const uint16_t lcf_rom_node_first[];
extern const uint8_t lcf_rom_node_shape[];
extern const uint16_t lcf_rom_shape_first[];
extern const uint16_t lcf_rom_keys[];
extern const uint16_t lcf_rom_values[];
extern const lcf_rom_ext_entry lcf_rom_ext[];
extern const uint16_t lcf_rom_words[];
extern const double lcf_rom_doubles[];
// lcf_rom_doubles in 1/1024 units, as a no-Float build holds a :double.
extern const int32_t lcf_rom_doubles_fixed[];
extern const char lcf_rom_pool[];

// A word holds a Symbol as its presym id. lcf_schema_rom_check.rb links a
// libmruby without the schema's presyms and maps the words to its own ids.
#ifndef LCF_ROM_WORD_SYM
#define LCF_ROM_WORD_SYM(w) static_cast<mrb_sym>(w)
#define LCF_ROM_SYM_WORD(s) ((s) < 0x8000 ? static_cast<uint16_t>(s) : 0)
#define LCF_ROM_LEAVES_SYM(M) MRB_SYM(__lcf_rom_leaves)
#define LCF_ROM_NAME_SYM(M) MRB_SYM(name)
#endif

namespace lcf_rom {

// The check collects before each ext value is built (-DLCF_SCHEMA_STRESS), so
// a value not rooted while it is made is swept and the comparison fails.
#ifdef LCF_SCHEMA_STRESS
#define LCF_ROM_GC(M) mrb_full_gc(M)
#else
#define LCF_ROM_GC(M) ((void)0)
#endif

inline unsigned node_of(mrb_state* M, mrb_value h) {
  if (!mrb_integer_p(h)) {
    mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(TypeError)),
               "schema node handle is %T, not Integer", h);
  }
  const mrb_int v = mrb_integer(h);
  if (v >= 0 || static_cast<mrb_uint>(-(v + 1)) >= lcf_rom_node_count) {
    mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(IndexError)),
               "no schema node %i", v);
  }
  return static_cast<unsigned>(-(v + 1));
}

mrb_value word_value(mrb_state* M, uint16_t w);

// One object per ext entry and mrb_state, as one Hash held one: the first read
// builds it, later reads return it. The slots hang off LCF under a name no
// Ruby ivar can spell, which also roots them.
inline mrb_value ext_value(mrb_state* M, unsigned i) {
  const lcf_rom_ext_entry& e = lcf_rom_ext[i];
  if (e.kind == 0) {
    return mrb_int_value(M, static_cast<int32_t>(e.a));
  }
  // the module's value, not an RObject cast: mruby_compat (the mrbbc build) has
  // no RObject behind a class
  const mrb_value lcf = mrb_obj_value(mrb_module_get(M, "LCF"));
  mrb_value slots = mrb_iv_get(M, lcf, LCF_ROM_LEAVES_SYM(M));
  if (mrb_nil_p(slots)) {
    slots = mrb_ary_new_capa(M, static_cast<mrb_int>(lcf_rom_ext_count));
    mrb_iv_set(M, lcf, LCF_ROM_LEAVES_SYM(M), slots);
  }
  mrb_value v = mrb_ary_entry(slots, static_cast<mrb_int>(i));
  if (!mrb_nil_p(v)) {
    return v;
  }
  LCF_ROM_GC(M);
  switch (e.kind) {
    case 1:
      v = mrb_str_new(M, lcf_rom_pool + e.a, e.b);
      break;
    case 2:
#if !defined(MRB_NO_FLOAT) && !defined(LCF_FIXED_DOUBLE)
      v = mrb_float_value(M, lcf_rom_doubles[e.a]);
#else
      // Every Float in the schema is a :double default, which the no-Float
      // codec holds in 1/1024 units (LCF.double_default). LCF_FIXED_DOUBLE:
      // that codec's Ruby on a runtime that has Float.
      v = mrb_fixnum_value(lcf_rom_doubles_fixed[e.a]);
#endif
      break;
    default: {
      v = mrb_ary_new_capa(M, static_cast<mrb_int>(e.b));
      const int ai = mrb_gc_arena_save(M);
      for (uint32_t k = 0; k < e.b; ++k) {
        mrb_ary_push(M, v, word_value(M, lcf_rom_words[e.a + k]));
        mrb_gc_arena_restore(M, ai);
      }
    }
  }
  mrb_ary_set(M, slots, static_cast<mrb_int>(i), v);
  return v;
}

inline mrb_value word_value(mrb_state* M, uint16_t w) {
  if (!(w & 0x8000)) {
    return mrb_symbol_value(LCF_ROM_WORD_SYM(w));
  }
  const unsigned op = w & 0xfff;
  switch ((w >> 12) & 7) {
    case 0:
      return mrb_fixnum_value(-static_cast<mrb_int>(op) - 1);
    case 1:
      return mrb_fixnum_value(op & 0x800 ? static_cast<mrb_int>(op) - 0x1000
                                         : static_cast<mrb_int>(op));
    case 2:
      return ext_value(M, op);
    default:
      return op == 0 ? mrb_nil_value() : mrb_bool_value(op == 1);
  }
}

// A node's pairs: its shape's key words and its own value words, in parallel.
struct Pairs {
  const uint16_t* keys;
  const uint16_t* values;
  unsigned n;
};
inline Pairs pairs_of(unsigned node) {
  const unsigned s = lcf_rom_node_shape[node];
  const unsigned first = lcf_rom_shape_first[s];
  return {lcf_rom_keys + first, lcf_rom_values + lcf_rom_node_first[node],
          static_cast<unsigned>(lcf_rom_shape_first[s + 1]) - first};
}

// The key word Hash#[] would match, or 0 (no pair has it) for a key no schema
// Hash holds: only Symbols and Integers 0 .. 0x7fff are keys, and eql? never
// matches another class.
inline uint16_t key_word(mrb_value key) {
  if (mrb_symbol_p(key)) {
    return LCF_ROM_SYM_WORD(mrb_symbol(key));
  }
  if (mrb_integer_p(key)) {
    const mrb_int i = mrb_integer(key);
    return i >= 0 && i <= 0x7fff ? static_cast<uint16_t>(0x8000 | i) : 0;
  }
  return 0;
}

// Hash#[] of node `h`: the value of `key`, or nil.
inline mrb_value get(mrb_state* M, mrb_value h, mrb_value key) {
  const unsigned n = node_of(M, h);
  const uint16_t k = key_word(key);
  if (k == 0) {
    return mrb_nil_value();
  }
  const Pairs pairs = pairs_of(n);
  for (unsigned p = 0; p < pairs.n; ++p) {
    if (pairs.keys[p] == k) {
      return word_value(M, pairs.values[p]);
    }
  }
  return mrb_nil_value();
}

// Array1D#field_id over ROM table `t`: the chunk id of the field named
// `name`, the last one when two share it (as a Hash built in key order
// keeps), or nil. A field's :name is its first key, so this reads about one
// pair a field and needs no lookup table on the heap.
// FIELD_MEMO: the ROM never changes, so a (node, name) answer is fixed. A
// record access by name (rec[:hp]) asks the same few again and again, and
// each uncached answer scans every field of its schema: a direct-mapped
// cache of 64 answers, -1 for "no such field".
struct FieldMemo {
  uint16_t node, want;  // want 0 (never stored) marks an empty entry
  int16_t value;        // 15-bit LCF field id (k & 0x7fff), or -1
};
inline FieldMemo g_field_memo[64];

inline mrb_value field_id(mrb_state* M, mrb_value t, mrb_sym name) {
  const unsigned n = node_of(M, t);
  const uint16_t want = LCF_ROM_SYM_WORD(name);
  if (want == 0) {
    return mrb_nil_value();
  }
  FieldMemo& memo = g_field_memo[(n * 31u + want) & 63u];
  if (memo.node == n && memo.want == want) {
    return memo.value < 0 ? mrb_nil_value() : mrb_fixnum_value(memo.value);
  }
  const uint16_t name_key = LCF_ROM_SYM_WORD(LCF_ROM_NAME_SYM(M));
  mrb_value found = mrb_nil_value();
  if (want == 0 || name_key == 0) {
    return found;
  }
  const Pairs fields = pairs_of(n);
  for (unsigned p = 0; p < fields.n; ++p) {
    const uint16_t k = fields.keys[p];
    const uint16_t v = fields.values[p];
    if (!(k & 0x8000) || (v & 0xf000) != 0x8000) {
      continue;  // a field is an Integer key whose value is a node (tag 0)
    }
    const Pairs field = pairs_of(v & 0xfff);
    for (unsigned q = 0; q < field.n; ++q) {
      if (field.keys[q] == name_key) {
        if (field.values[q] == want) {
          found = mrb_fixnum_value(k & 0x7fff);
        }
        break;
      }
    }
  }
  memo = FieldMemo{static_cast<uint16_t>(n), want,
                   mrb_nil_p(found) ? static_cast<int16_t>(-1)
                                    : static_cast<int16_t>(mrb_fixnum(found))};
  return found;
}

// Hash#keys of node `h`: a new Array, in insertion (source) order.
inline mrb_value keys(mrb_state* M, mrb_value h) {
  const unsigned n = node_of(M, h);
  const Pairs pairs = pairs_of(n);
  mrb_value out = mrb_ary_new_capa(M, static_cast<mrb_int>(pairs.n));
  for (unsigned p = 0; p < pairs.n; ++p) {
    const uint16_t k = pairs.keys[p];
    mrb_ary_push(M, out,
                 k & 0x8000 ? mrb_fixnum_value(k & 0x7fff)
                            : mrb_symbol_value(LCF_ROM_WORD_SYM(k)));
  }
  return out;
}

}  // namespace lcf_rom
