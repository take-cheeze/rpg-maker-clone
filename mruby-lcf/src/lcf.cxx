#include <mruby.h>
#include <mruby/array.h>
#include <mruby/class.h>
#include <mruby/data.h>
#include <mruby/gc.h>
#include <mruby/string.h>
#include "cp932_lookup.hxx"
#include "lcf_file_map.h"

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <optional>
#include <string>

#include <uni_algo/conv.h>

#ifdef LCF_ROM_SCHEMA
#include "schema_rom.hxx"
#endif

namespace {

mrb_value cp932_str_to_utf8(mrb_state* M, const uint8_t* p, mrb_int l) {
  std::u32string str;
  for (const uint8_t* i = p; i < p + l; ++i) {
    const uint8_t b[2] = {i[0],
                          static_cast<uint8_t>((p + l - i) >= 2 ? i[1] : 0x00)};
    std::optional<uint16_t> u = cp932_decode(b[0] << 8 | b[1]);
    if (u) {
      str.push_back(*u);
      i += 1;
      continue;
    }
    // ASCII characters
    if (b[0] < 0x80) {
      str.push_back(b[0]);
      continue;
    }
    u = cp932_decode(b[0]);
    if (u) {
      str.push_back(*u);
      continue;
    }
    // Unmappable byte: the best-fit table (used here in reverse as a decoder)
    // does not cover every valid CP932 code, and the input may contain
    // truncated multi-byte sequences or invalid bytes. Emit U+FFFD instead of
    // aborting the whole process. When the byte is a double-byte lead byte and
    // a trailing byte follows, consume both so the stream stays in sync.
    str.push_back(0xFFFD);
    const bool is_dbcs_lead =
        (b[0] >= 0x81 and b[0] <= 0x9F) or (b[0] >= 0xE0 and b[0] <= 0xFC);
    if (is_dbcs_lead and (p + l - i) >= 2)
      i += 1;
  }
  std::string ret = una::utf32to8(str);

  return mrb_str_new(M, ret.data(), ret.size());
}

mrb_value cp932_to_utf8(mrb_state* M, mrb_value self) {
  const uint8_t* p;
  mrb_int l;
  mrb_get_args(M, "s", &p, &l);
  return cp932_str_to_utf8(M, p, l);
}

// Inverse of cp932_to_utf8. The tables live in flash, never on the heap
// A two-byte code is emitted big-endian, the order
// cp932_to_utf8 reads it in.
mrb_value utf8_to_cp932(mrb_state* M, mrb_value self) {
  const uint8_t* p;
  mrb_int l;
  mrb_get_args(M, "s", &p, &l);

  const std::u32string str =
      una::utf8to32u(std::string(reinterpret_cast<const char*>(p), l));

  std::string ret;
  for (const char32_t c : str) {
    // ASCII passes through as a single raw byte, mirroring the decoder's
    // ASCII shortcut, which takes priority over any table entry.
    if (c < 0x80) {
      ret.push_back(static_cast<char>(c));
      continue;
    }
    const std::optional<uint16_t> b =
        c <= 0xffff ? cp932_encode(static_cast<uint16_t>(c)) : std::nullopt;
    if (!b) {
      // Unmappable code point: emit '?' rather than corrupting the byte
      // stream, matching cp932_to_utf8's best-effort handling on read.
      ret.push_back('?');
      continue;
    }
    if (*b > 0xff) {
      ret.push_back(static_cast<char>((*b >> 8) & 0xff));
      ret.push_back(static_cast<char>(*b & 0xff));
    } else {
      ret.push_back(static_cast<char>(*b & 0xff));
    }
  }

  return mrb_str_new(M, ret.data(), ret.size());
}

// INT32_CODEC: the LCF integer codecs work on the low 32 bits in uint32_t, so
// no intermediate leaves 32 bits and a 32-bit mrb_int build needs no bignum.
// Every result is an int32_t, which mrb_int holds on every target.
mrb_value int32_value(mrb_state* M, uint32_t v) {
  return mrb_int_value(M, static_cast<int32_t>(v));
}

[[noreturn]] void truncated_ber(mrb_state* M) {
  mrb_raise(M, mrb_exc_get_id(M, MRB_ERROR_SYM(RuntimeError)),
            "truncated BER integer");
}

// LCF.ber_value(d): the BER integer at the start of the String d, its low 32
// bits read as signed (RPG_RT writes -1 as 8f ff ff ff 7f).
mrb_value ber_value_of(mrb_state* M, const uint8_t* p, mrb_int l) {
  uint32_t ret = 0;
  for (mrb_int i = 0;; ++i) {
    if (i >= l)
      truncated_ber(M);
    ret = (ret << 7) | (p[i] & 0x7f);
    if ((p[i] & 0x80) == 0)
      break;
  }
  return int32_value(M, ret);
}

mrb_value ber_value(mrb_state* M, mrb_value) {
  const uint8_t* p;
  mrb_int l;
  mrb_get_args(M, "s", &p, &l);
  return ber_value_of(M, p, l);
}

// CURSOR: a BER integer read at byte +pos+ of a String, so a record in memory
// is parsed through a position instead of a StringIO. +pos+ is left just past
// the integer; running off the end raises as read_ber does.
uint32_t ber_read(mrb_state* M, const uint8_t* p, mrb_int l, mrb_int& pos) {
  if (pos < 0)
    mrb_raise(M, mrb_exc_get_id(M, MRB_ERROR_SYM(ArgumentError)),
              "negative LCF position");
  uint32_t ret = 0;
  for (;;) {
    if (pos >= l)
      truncated_ber(M);
    const uint8_t b = p[pos++];
    ret = (ret << 7) | (b & 0x7f);
    if ((b & 0x80) == 0)
      return ret;
  }
}

mrb_value row_end_of(mrb_state* M, const uint8_t* p, mrb_int l, mrb_int pos) {
  while (pos < l) {
    const mrb_int idx = static_cast<int32_t>(ber_read(M, p, l, pos));
    if (idx == 0)
      break;
    const mrb_int len = static_cast<int32_t>(ber_read(M, p, l, pos));
    if (len < 0 || len > l - pos)
      mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(RuntimeError)),
                 "truncated chunk %i: %i bytes declared", idx, len);
    pos += len;
  }
  return mrb_int_value(M, pos);
}

mrb_value row_int_of(mrb_state* M,
                     const uint8_t* p,
                     mrb_int l,
                     mrb_int pos,
                     mrb_int want) {
  mrb_int found = -1, found_end = 0;
  while (pos < l) {
    const mrb_int idx = static_cast<int32_t>(ber_read(M, p, l, pos));
    if (idx == 0)
      break;
    const mrb_int len = static_cast<int32_t>(ber_read(M, p, l, pos));
    if (len < 0 || len > l - pos)
      mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(RuntimeError)),
                 "truncated chunk %i: %i bytes declared", idx, len);
    if (idx == want) {
      found = pos;
      found_end = pos + len;
    }
    pos += len;
  }
  if (found < 0)
    return mrb_nil_value();
  return int32_value(M, ber_read(M, p, found_end, found));
}

mrb_value append_ber_of(mrb_state* M, mrb_value out, mrb_int n) {
  const uint32_t v = static_cast<uint32_t>(n);
  char buf[5];
  int len = 1;
  while (len < 5 && (v >> (7 * len)) != 0)
    ++len;
  for (int i = 0; i < len; ++i) {
    const uint32_t group = (v >> (7 * (len - 1 - i))) & 0x7f;
    buf[i] = static_cast<char>(i + 1 < len ? group | 0x80 : group);
  }
  mrb_str_cat(M, out, buf, len);
  return out;
}

// LCF.ber_at(s, pos): the BER integer at byte pos of s, as read_ber reads it.
mrb_value ber_at(mrb_state* M, mrb_value) {
  const uint8_t* p;
  mrb_int l, pos;
  mrb_get_args(M, "si", &p, &l, &pos);
  return int32_value(M, ber_read(M, p, l, pos));
}

// LCF.ber_next(s, pos): the position just past the BER integer at pos.
mrb_value ber_next(mrb_state* M, mrb_value) {
  const uint8_t* p;
  mrb_int l, pos;
  mrb_get_args(M, "si", &p, &l, &pos);
  ber_read(M, p, l, pos);
  return mrb_int_value(M, pos);
}

// LCF.row_end(s, pos): the end of the table row whose chunks start at pos,
// just past its id-0 terminator (or the end of s), checking every chunk's
// length as Array2D#read_row_slice does.
mrb_value row_end(mrb_state* M, mrb_value) {
  const uint8_t* p;
  mrb_int l, pos;
  mrb_get_args(M, "si", &p, &l, &pos);
  return row_end_of(M, p, l, pos);
}

// LCF.row_int(s, pos, want): the :int chunk want of the table row whose
// chunks start at pos, or nil when the row has none; no record is built, so a
// scan of one field of every row allocates nothing. Checks chunks as row_end.
mrb_value row_int(mrb_state* M, mrb_value) {
  const uint8_t* p;
  mrb_int l, pos, want;
  mrb_get_args(M, "sii", &p, &l, &pos, &want);
  return row_int_of(M, p, l, pos, want);
}

// LAZY_RECORD: LCF.chunk_at(s, idx), the offset of the length of chunk idx in
// the record s (the last one before the id-0 terminator), or nil when s has
// none. Array1D#read_chunks has checked s's chunks when the record was built.
mrb_value chunk_at(mrb_state* M, mrb_value) {
  const uint8_t* p;
  mrb_int l, want;
  mrb_get_args(M, "si", &p, &l, &want);
  mrb_int pos = 0;
  mrb_int found = -1;
  while (pos < l) {
    const mrb_int idx = static_cast<int32_t>(ber_read(M, p, l, pos));
    if (idx == 0)
      break;
    const mrb_int at = pos;
    const mrb_int len = static_cast<int32_t>(ber_read(M, p, l, pos));
    if (len < 0 || len > l - pos)
      mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(RuntimeError)),
                 "truncated chunk %i: %i bytes declared", idx, len);
    if (idx == want)
      found = at;
    pos += len;
  }
  if (found < 0)
    return mrb_nil_value();
  return mrb_int_value(M, found);
}

// LCF.record_without(s, a, b, c): the bytes of record s up to its terminator
// but for chunks a, b and c, which tells records that differ in nothing else.
mrb_value record_without(mrb_state* M, mrb_value) {
  const uint8_t* p;
  mrb_int l, a, b, c;
  mrb_get_args(M, "siii", &p, &l, &a, &b, &c);
  std::string out;
  mrb_int pos = 0;
  while (pos < l) {
    const mrb_int from = pos;
    const mrb_int idx = static_cast<int32_t>(ber_read(M, p, l, pos));
    if (idx == 0)
      break;
    const mrb_int len = static_cast<int32_t>(ber_read(M, p, l, pos));
    if (len < 0 || len > l - pos)
      return mrb_nil_value();
    pos += len;
    if (idx != a && idx != b && idx != c)
      out.append(reinterpret_cast<const char*>(p) + from, pos - from);
  }
  return mrb_str_new(M, out.data(), out.size());
}

// EVENT_LIST: an :event_packed command list (LCF::EventList) is its LCF bytes
// plus an index String of each command's start offset, little-endian, 2 bytes
// an entry when every offset fits in 16 bits and 4 otherwise. A command is
// code, indent, string length + cp932 bytes, parameter count + parameters, each
// a BER integer, as LCF.parse_event_commands reads it.
mrb_int event_index_width(mrb_int bytes_len) {
  return bytes_len <= 0xffff ? 2 : 4;
}

// Moves pos past the command that starts there; a command cut short raises.
void event_skip(mrb_state* M, const uint8_t* p, mrb_int l, mrb_int& pos) {
  ber_read(M, p, l, pos);  // code
  ber_read(M, p, l, pos);  // indent
  const mrb_int slen = static_cast<int32_t>(ber_read(M, p, l, pos));
  if (slen > 0) {
    if (slen > l - pos)
      truncated_ber(M);
    pos += slen;
  }
  const mrb_int pcount = static_cast<int32_t>(ber_read(M, p, l, pos));
  for (mrb_int i = 0; i < pcount; ++i)
    ber_read(M, p, l, pos);
}

// LCF.event_index(bytes): the index of bytes, which is checked whole first (a
// command cut short raises, as parse_event_commands does), so the String is
// allocated at its exact size.
mrb_value event_index(mrb_state* M, mrb_value) {
  const uint8_t* p;
  mrb_int l;
  mrb_get_args(M, "s", &p, &l);
  mrb_int count = 0;
  for (mrb_int pos = 0; pos < l; ++count)
    event_skip(M, p, l, pos);
  const mrb_int width = event_index_width(l);
  mrb_value out = mrb_str_new_capa(M, count * width);
  for (mrb_int pos = 0; pos < l;) {
    char b[4];
    for (mrb_int i = 0; i < width; ++i)
      b[i] = static_cast<char>((static_cast<uint32_t>(pos) >> (8 * i)) & 0xff);
    mrb_str_cat(M, out, b, width);
    event_skip(M, p, l, pos);
  }
  return out;
}

// A String's bytes, read from the runtime once (RSTRING_PTR and RSTRING_LEN are
// a call each).
struct ByteView {
  const uint8_t* p;
  mrb_int l;
};

inline ByteView view_of(mrb_value str) {
  const char* p = nullptr;
  long n = 0;
  mrbbc_str_view(&str, &p, &n);
  return {reinterpret_cast<const uint8_t*>(p), static_cast<mrb_int>(n)};
}

mrb_int event_count_of(mrb_int bytes_len, ByteView index) {
  return index.l / event_index_width(bytes_len);
}

// DIRECT_ARGS: the arguments as given, when they have the types `spec` names
// ('S' a String, 'i' a Integer) -- the accessors' usual call. Anything else
// leaves them to mrb_get_args, which accepts more and reports the errors.
inline bool direct_args(mrb_state* M, const char* spec, const mrb_value** a) {
  mrb_int n = 0;
  for (const char* c = spec; *c; ++c)
    ++n;
  if (mrb_get_argc(M) != n)
    return false;
  *a = mrb_get_argv(M);
  for (mrb_int k = 0; k < n; ++k) {
    const bool ok =
        spec[k] == 'S' ? mrb_string_p((*a)[k]) : mrb_fixnum_p((*a)[k]);
    if (!ok)
      return false;
  }
  return true;
}

// Entry i of the index at e, whose entries are width bytes.
inline mrb_int event_index_entry(const uint8_t* e, mrb_int width, mrb_int i) {
  uint32_t at = 0;
  for (mrb_int k = width - 1; k >= 0; --k)
    at = (at << 8) | e[i * width + k];
  return static_cast<mrb_int>(at);
}

// The start offset of command i (IndexError outside the list). With an empty
// index, i is that offset already (LCF::EventCommand's COMMAND_AT).
mrb_int event_start(mrb_state* M,
                    mrb_int bytes_len,
                    ByteView index,
                    mrb_int i) {
  const mrb_int width = event_index_width(bytes_len);
  if (index.l == 0 && i >= 0 && i < bytes_len)
    return i;
  if (i < 0 || i >= event_count_of(bytes_len, index))
    mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(IndexError)),
               "event command %i outside the list", i);
  return event_index_entry(index.p, width, i);
}

// The position of field +field+ (0 code, 1 indent, 2 string length, 3
// parameter count) of command i.
mrb_int event_field(mrb_state* M,
                    ByteView bytes,
                    mrb_value index,
                    mrb_int i,
                    int field) {
  const auto [p, l] = bytes;
  mrb_int pos = event_start(M, l, view_of(index), i);
  for (int f = 0; f < field; ++f) {
    const mrb_int v = static_cast<int32_t>(ber_read(M, p, l, pos));
    if (f == 2 && v > 0)
      pos += v;
  }
  return pos;
}

mrb_value ber_field_of(mrb_state* M,
                       mrb_value bytes,
                       mrb_value index,
                       mrb_int i,
                       int field) {
  const ByteView b = view_of(bytes);
  mrb_int pos = event_field(M, b, index, i, field);
  return int32_value(M, ber_read(M, b.p, b.l, pos));
}

}  // namespace

// Frame-free bodies (lcf_direct_*): the event accessors' work, with the
// arguments already checked to be Strings ('S') and Integers ('i'). bc2cpp
// calls them directly from proven call sites (NATIVE_SINGLETON_DIRECT in
// 3rd/nfcxx/bc2cpp/tools/bc2cpp/codegen_native_singleton.rb); the registered
// functions below check the arguments and call the same bodies.
mrb_value lcf_direct_ber_value(mrb_state* M, mrb_value s) {
  const ByteView b = view_of(s);
  return ber_value_of(M, b.p, b.l);
}

mrb_value lcf_direct_ber_at(mrb_state* M, mrb_value s, mrb_value posv) {
  const ByteView b = view_of(s);
  mrb_int pos = mrb_fixnum(posv);
  return int32_value(M, ber_read(M, b.p, b.l, pos));
}

mrb_value lcf_direct_ber_next(mrb_state* M, mrb_value s, mrb_value posv) {
  const ByteView b = view_of(s);
  mrb_int pos = mrb_fixnum(posv);
  ber_read(M, b.p, b.l, pos);
  return mrb_int_value(M, pos);
}

mrb_value lcf_direct_ber_shift(mrb_state* M, mrb_value retv, mrb_value bv) {
  return int32_value(M, (static_cast<uint32_t>(mrb_fixnum(retv)) << 7) |
                            (static_cast<uint32_t>(mrb_fixnum(bv)) & 0x7f));
}

mrb_value lcf_direct_append_ber(mrb_state* M, mrb_value out, mrb_value n) {
  return append_ber_of(M, out, mrb_fixnum(n));
}

mrb_value lcf_direct_row_end(mrb_state* M, mrb_value s, mrb_value posv) {
  const ByteView b = view_of(s);
  return row_end_of(M, b.p, b.l, mrb_fixnum(posv));
}

mrb_value lcf_direct_row_int(mrb_state* M,
                             mrb_value s,
                             mrb_value posv,
                             mrb_value wantv) {
  const ByteView b = view_of(s);
  return row_int_of(M, b.p, b.l, mrb_fixnum(posv), mrb_fixnum(wantv));
}

mrb_value lcf_direct_event_count(mrb_state* M,
                                 mrb_value bytes,
                                 mrb_value index) {
  return mrb_int_value(M, event_count_of(RSTRING_LEN(bytes), view_of(index)));
}

mrb_value lcf_direct_event_code(mrb_state* M,
                                mrb_value bytes,
                                mrb_value index,
                                mrb_value i) {
  return ber_field_of(M, bytes, index, mrb_fixnum(i), 0);
}

mrb_value lcf_direct_event_indent(mrb_state* M,
                                  mrb_value bytes,
                                  mrb_value index,
                                  mrb_value i) {
  return ber_field_of(M, bytes, index, mrb_fixnum(i), 1);
}

// LCF.event_code(bytes, index, i) / LCF.event_indent(bytes, index, i).

mrb_value lcf_direct_event_string(mrb_state* M,
                                  mrb_value bytes,
                                  mrb_value index,
                                  mrb_value i) {
  const ByteView b = view_of(bytes);
  const auto [p, l] = b;
  mrb_int pos = event_field(M, b, index, mrb_fixnum(i), 2);
  const mrb_int slen = static_cast<int32_t>(ber_read(M, p, l, pos));
  if (slen <= 0)
    return mrb_nil_value();
  if (slen > l - pos)
    truncated_ber(M);
  return cp932_str_to_utf8(M, p + pos, slen);
}

mrb_value lcf_direct_event_params(mrb_state* M,
                                  mrb_value bytes,
                                  mrb_value index,
                                  mrb_value i) {
  const ByteView b = view_of(bytes);
  const auto [p, l] = b;
  mrb_int pos = event_field(M, b, index, mrb_fixnum(i), 3);
  const mrb_int pcount = static_cast<int32_t>(ber_read(M, p, l, pos));
  mrb_value out = mrb_ary_new_capa(M, pcount > 0 ? pcount : 0);
  for (mrb_int k = 0; k < pcount; ++k) {
    const int ai = mrb_gc_arena_save(M);
    mrb_ary_push(M, out, int32_value(M, ber_read(M, p, l, pos)));
    mrb_gc_arena_restore(M, ai);
  }
  return out;
}

mrb_value lcf_direct_event_param_count(mrb_state* M,
                                       mrb_value bytes,
                                       mrb_value index,
                                       mrb_value i) {
  const ByteView b = view_of(bytes);
  mrb_int pos = event_field(M, b, index, mrb_fixnum(i), 3);
  const mrb_int pcount = static_cast<int32_t>(ber_read(M, b.p, b.l, pos));
  return mrb_int_value(M, pcount > 0 ? pcount : 0);
}

mrb_value lcf_direct_event_param(mrb_state* M,
                                 mrb_value bytes,
                                 mrb_value index,
                                 mrb_value i,
                                 mrb_value kv) {
  const ByteView b = view_of(bytes);
  const auto [p, l] = b;
  mrb_int k = mrb_fixnum(kv);
  mrb_int pos = event_field(M, b, index, mrb_fixnum(i), 3);
  const mrb_int pcount = static_cast<int32_t>(ber_read(M, p, l, pos));
  if (k < 0)
    k += pcount;
  if (k < 0 || k >= pcount)
    return mrb_int_value(M, 0);
  for (mrb_int n = 0; n < k; ++n)
    ber_read(M, p, l, pos);
  return int32_value(M, ber_read(M, p, l, pos));
}

// The first command from i on at that indent with one of the codes (an Array
// of Integers), or the number of commands.
mrb_value lcf_direct_event_seek(mrb_state* M,
                                mrb_value bytes,
                                mrb_value index,
                                mrb_value iv,
                                mrb_value indentv,
                                mrb_value codes) {
  const auto [p, l] = view_of(bytes);
  const ByteView starts = view_of(index);
  const mrb_int width = event_index_width(l);
  const mrb_int count = event_count_of(l, starts);
  const mrb_int indent = mrb_fixnum(indentv);
  mrb_int i = mrb_fixnum(iv);
  if (i >= count)
    return iv;
  event_start(M, l, starts, i);  // (IndexError for a negative i)
  for (; i < count; ++i) {
    mrb_int at = event_index_entry(starts.p, width, i);
    const mrb_int code = static_cast<int32_t>(ber_read(M, p, l, at));
    if (static_cast<int32_t>(ber_read(M, p, l, at)) == indent) {
      for (mrb_int k = 0; k < RARRAY_LEN(codes); ++k) {
        const mrb_value c = mrb_ary_entry(codes, k);
        if (mrb_fixnum_p(c) && mrb_fixnum(c) == code)
          return mrb_int_value(M, i);
      }
    }
  }
  return mrb_int_value(M, count);
}

namespace {

// LCF.event_seek(bytes, index, i, indent, codes)
mrb_value event_seek(mrb_state* M, mrb_value) {
  mrb_value bytes, index, codes;
  mrb_int i, indent;
  mrb_get_args(M, "SSiiA", &bytes, &index, &i, &indent, &codes);
  return lcf_direct_event_seek(M, bytes, index, mrb_fixnum_value(i),
                               mrb_fixnum_value(indent), codes);
}

mrb_value event_count(mrb_state* M, mrb_value) {
  mrb_value bytes, index;
  const mrb_value* a;
  if (direct_args(M, "SS", &a)) {
    bytes = a[0];
    index = a[1];
  } else {
    mrb_get_args(M, "SS", &bytes, &index);
  }
  return lcf_direct_event_count(M, bytes, index);
}

// LCF.event_offset(bytes, index, i): where command i starts (COMMAND_AT).
mrb_value event_offset(mrb_state* M, mrb_value) {
  mrb_value bytes, index;
  mrb_int i;
  mrb_get_args(M, "SSi", &bytes, &index, &i);
  return mrb_int_value(M,
                       event_start(M, RSTRING_LEN(bytes), view_of(index), i));
}

mrb_value event_code(mrb_state* M, mrb_value) {
  mrb_value bytes, index, i;
  const mrb_value* a;
  if (direct_args(M, "SSi", &a)) {
    bytes = a[0];
    index = a[1];
    i = a[2];
  } else {
    mrb_int n;
    mrb_get_args(M, "SSi", &bytes, &index, &n);
    i = mrb_fixnum_value(n);
  }
  return lcf_direct_event_code(M, bytes, index, i);
}

mrb_value event_indent(mrb_state* M, mrb_value) {
  mrb_value bytes, index, i;
  const mrb_value* a;
  if (direct_args(M, "SSi", &a)) {
    bytes = a[0];
    index = a[1];
    i = a[2];
  } else {
    mrb_int n;
    mrb_get_args(M, "SSi", &bytes, &index, &n);
    i = mrb_fixnum_value(n);
  }
  return lcf_direct_event_indent(M, bytes, index, i);
}

// LCF.event_string(bytes, index, i): command i's string as UTF-8, nil when it
// is empty (the caller hands out LCF.empty_str, as parse_event_commands does).

mrb_value event_string(mrb_state* M, mrb_value) {
  mrb_value bytes, index, i;
  const mrb_value* a;
  if (direct_args(M, "SSi", &a)) {
    bytes = a[0];
    index = a[1];
    i = a[2];
  } else {
    mrb_int n;
    mrb_get_args(M, "SSi", &bytes, &index, &n);
    i = mrb_fixnum_value(n);
  }
  return lcf_direct_event_string(M, bytes, index, i);
}

// LCF.event_params(bytes, index, i): command i's parameters, a new Array.

mrb_value event_params(mrb_state* M, mrb_value) {
  mrb_value bytes, index, i;
  const mrb_value* a;
  if (direct_args(M, "SSi", &a)) {
    bytes = a[0];
    index = a[1];
    i = a[2];
  } else {
    mrb_int n;
    mrb_get_args(M, "SSi", &bytes, &index, &n);
    i = mrb_fixnum_value(n);
  }
  return lcf_direct_event_params(M, bytes, index, i);
}

// LCF.event_param_count(bytes, index, i): the number of command i's parameters.

mrb_value event_param_count(mrb_state* M, mrb_value) {
  mrb_value bytes, index, i;
  const mrb_value* a;
  if (direct_args(M, "SSi", &a)) {
    bytes = a[0];
    index = a[1];
    i = a[2];
  } else {
    mrb_int n;
    mrb_get_args(M, "SSi", &bytes, &index, &n);
    i = mrb_fixnum_value(n);
  }
  return lcf_direct_event_param_count(M, bytes, index, i);
}

// LCF.event_param(bytes, index, i, k): command i's parameter k as Array#[]
// indexes event_params' Array, but 0 where that is nil (EventCommand#param).

mrb_value event_param(mrb_state* M, mrb_value) {
  mrb_value bytes, index, i, k;
  const mrb_value* a;
  if (direct_args(M, "SSii", &a)) {
    bytes = a[0];
    index = a[1];
    i = a[2];
    k = a[3];
  } else {
    mrb_int ni, nk;
    mrb_get_args(M, "SSii", &bytes, &index, &ni, &nk);
    i = mrb_fixnum_value(ni);
    k = mrb_fixnum_value(nk);
  }
  return lcf_direct_event_param(M, bytes, index, i, k);
}

// LCF.ber_shift(ret, b): read_ber's step from its fifth byte on, where the
// accumulated value no longer fits 31 bits; ret is the step's own result.
mrb_value ber_shift(mrb_state* M, mrb_value) {
  mrb_int ret, b;
  mrb_get_args(M, "ii", &ret, &b);
  return int32_value(
      M, (static_cast<uint32_t>(ret) << 7) | (static_cast<uint32_t>(b) & 0x7f));
}

// LCF.append_ber(out, n): appends n's low 32 bits to out as BER, shortest
// form (RPG_RT's own), and returns out.
mrb_value append_ber(mrb_state* M, mrb_value) {
  mrb_value out;
  mrb_int n;
  mrb_get_args(M, "Si", &out, &n);
  return append_ber_of(M, out, n);
}

// LCF.unpack_int32(d): the little-endian signed 32-bit integers of d; a
// trailing partial group is ignored.
mrb_value unpack_int32(mrb_state* M, mrb_value) {
  const uint8_t* p;
  mrb_int l;
  mrb_get_args(M, "s", &p, &l);
  const mrb_int n = l / 4;
  mrb_value out = mrb_ary_new_capa(M, n);
  for (mrb_int i = 0; i < n; ++i) {
    const int ai = mrb_gc_arena_save(M);
    const uint8_t* b = p + i * 4;
    const uint32_t v =
        b[0] | (b[1] << 8) | (b[2] << 16) | (static_cast<uint32_t>(b[3]) << 24);
    mrb_ary_push(M, out, int32_value(M, v));
    mrb_gc_arena_restore(M, ai);
  }
  return out;
}

// LCF.unpack_int16(d, signed): the little-endian 16-bit integers of d, signed
// or unsigned. A trailing odd byte is ignored. The array is sized up front:
// String#unpack pushes one value at a time, so it grows by doubling and can
// hold twice the values it needs (see LCF.int16_format for the formats this
// serves).
mrb_value unpack_int16(mrb_state* M, mrb_value) {
  const uint8_t* p;
  mrb_int l;
  mrb_bool is_signed;
  mrb_get_args(M, "sb", &p, &l, &is_signed);
  const mrb_int n = l / 2;
  mrb_value out = mrb_ary_new_capa(M, n);
  for (mrb_int i = 0; i < n; ++i) {
    const int ai = mrb_gc_arena_save(M);
    const uint8_t* b = p + i * 2;
    const mrb_int u = b[0] | (b[1] << 8);
    const mrb_int v = is_signed && (u & 0x8000) ? u - 0x10000 : u;
    mrb_ary_push(M, out, mrb_fixnum_value(v));
    mrb_gc_arena_restore(M, ai);
  }
  return out;
}

// LCF.pack_int8(a): a.pack('C*') -- each value's low 8 bits, converted as
// Array#pack converts it -- without mruby-pack.
mrb_value pack_int8(mrb_state* M, mrb_value) {
  mrb_value a;
  mrb_get_args(M, "A", &a);
  mrb_value out = mrb_str_new_capa(M, RARRAY_LEN(a));
  // RARRAY_LEN is read each time, as Array#pack does: a to_int may resize a.
  for (mrb_int i = 0; i < RARRAY_LEN(a); ++i) {
    const int ai = mrb_gc_arena_save(M);
    const char b = static_cast<char>(mrb_as_int(M, RARRAY_PTR(a)[i]));
    mrb_gc_arena_restore(M, ai);
    mrb_str_cat(M, out, &b, 1);
  }
  return out;
}

// LCF.pack_int32(a): the inverse of unpack_int32, each value's low 32 bits.
mrb_value pack_int32(mrb_state* M, mrb_value) {
  mrb_value a;
  mrb_get_args(M, "A", &a);
  const mrb_int n = RARRAY_LEN(a);
  mrb_value out = mrb_str_new_capa(M, n * 4);
  for (mrb_int i = 0; i < n; ++i) {
    const uint32_t v =
        static_cast<uint32_t>(mrb_as_int(M, mrb_ary_ref(M, a, i)));
    const char b[4] = {static_cast<char>(v & 0xff),
                       static_cast<char>((v >> 8) & 0xff),
                       static_cast<char>((v >> 16) & 0xff),
                       static_cast<char>((v >> 24) & 0xff)};
    mrb_str_cat(M, out, b, 4);
  }
  return out;
}

#ifndef MRB_NO_FLOAT
// DOUBLE_CODEC: the save timestamp's IEEE-754 double, little-endian, read
// through its bit pattern so no 64-bit Integer is built. NaN is tested on the
// bits, which stays right under -ffinite-math-only.
constexpr uint64_t kDoubleExp = 0x7ff0000000000000ull;
constexpr uint64_t kDoubleFrac = 0x000fffffffffffffull;

// LCF.unpack_double(d): nil for nil or fewer than 8 bytes, else the double
// (any NaN as the platform's quiet NaN).
mrb_value unpack_double(mrb_state* M, mrb_value) {
  mrb_value d;
  mrb_get_args(M, "o", &d);
  if (mrb_nil_p(d))
    return mrb_nil_value();
  d = mrb_ensure_string_type(M, d);
  const char* p = RSTRING_PTR(d);
  if (RSTRING_LEN(d) < 8)
    return mrb_nil_value();
  uint64_t bits = 0;
  for (int i = 7; i >= 0; --i)
    bits = (bits << 8) | static_cast<uint8_t>(p[i]);
  if ((bits & kDoubleExp) == kDoubleExp && (bits & kDoubleFrac) != 0)
    return mrb_float_value(M, std::numeric_limits<double>::quiet_NaN());
  double v;
  std::memcpy(&v, &bits, sizeof v);
  return mrb_float_value(M, v);
}

// LCF.pack_double(v): the 8 bytes of v (an Integer is converted). Every NaN
// becomes 7ff8000000000000, both zeros and every subnormal +-0 (the sign
// kept for a subnormal), and an infinity raises FloatDomainError.
mrb_value pack_double(mrb_state* M, mrb_value) {
  mrb_float f;
  mrb_get_args(M, "f", &f);
  double v = f;
  uint64_t bits;
  std::memcpy(&bits, &v, sizeof bits);
  const uint64_t exp = bits & kDoubleExp;
  if (exp == kDoubleExp && (bits & kDoubleFrac) != 0) {
    bits = 0x7ff8000000000000ull;
  } else if (exp == kDoubleExp) {
    mrb_raise(M, mrb_exc_get_id(M, MRB_ERROR_SYM(FloatDomainError)),
              "Infinity");
  } else if (exp == 0) {
    bits &= (bits & kDoubleFrac) != 0 ? 0x8000000000000000ull : 0;
  }
  char b[8];
  for (int i = 0; i < 8; ++i)
    b[i] = static_cast<char>((bits >> (8 * i)) & 0xff);
  return mrb_str_new(M, b, 8);
}
#endif

// LCF.rom_get(node, key) / LCF.rom_keys(node): Hash#[] / Hash#keys of a ROM
// schema node (src/schema_rom.hxx). Registered in every build, so the closed
// world names the same methods with ROM_SCHEMA on or off; a build without the
// tables has no node to read. The bodies return through a call so the native
// base RBS reads no return class off a branch (base_rbs_native.rb).
#ifdef LCF_ROM_SCHEMA
mrb_value rom_get_of(mrb_state* M, mrb_value h, mrb_value key) {
  return lcf_rom::get(M, h, key);
}
mrb_value rom_keys_of(mrb_state* M, mrb_value h) {
  return lcf_rom::keys(M, h);
}
mrb_value rom_field_id_of(mrb_state* M, mrb_value t, mrb_sym name) {
  return lcf_rom::field_id(M, t, name);
}
#else
[[noreturn]] void no_rom_schema(mrb_state* M) {
  mrb_raise(M, mrb_exc_get_id(M, MRB_ERROR_SYM(NotImplementedError)),
            "this build has no ROM schema");
}
mrb_value rom_get_of(mrb_state* M, mrb_value, mrb_value) {
  no_rom_schema(M);
}
mrb_value rom_keys_of(mrb_state* M, mrb_value) {
  no_rom_schema(M);
}
mrb_value rom_field_id_of(mrb_state* M, mrb_value, mrb_sym) {
  no_rom_schema(M);
}
#endif

mrb_value rom_get(mrb_state* M, mrb_value) {
  mrb_value h, key;
  mrb_get_args(M, "oo", &h, &key);
  return rom_get_of(M, h, key);
}

mrb_value rom_keys(mrb_state* M, mrb_value) {
  mrb_value h;
  mrb_get_args(M, "o", &h);
  return rom_keys_of(M, h);
}

// LCF.rom_field_id(table, name): the chunk id of ROM table `table`'s field
// called `name` (Array1D#field_id), or nil.
mrb_value rom_field_id(mrb_state* M, mrb_value) {
  mrb_value t;
  mrb_sym name;
  mrb_get_args(M, "on", &t, &name);
  return rom_field_id_of(M, t, name);
}

// LCF::ShortArray: a fixed-size table of signed 16-bit integers, two bytes an
// element where an Array of Integers takes a word (the map layers, schema
// type :int16_packed). One allocation of exactly its size; a write outside
// the table or the int16 range raises instead of growing or truncating.
// MAPPED_LCF: a table unpacked from a String over memory that stays put (a
// mapped file's, see LCF.mapped_file) reads those bytes in place (`view`), and
// its first write copies them into a table of its own.
struct ShortArray {
  mrb_int len;
  const uint8_t* view;  // little-endian; null once the table holds elems()
  int16_t* elems() { return reinterpret_cast<int16_t*>(this + 1); }
  int16_t at(mrb_int i) {
    if (view)
      return static_cast<int16_t>(view[2 * i] | (view[2 * i + 1] << 8));
    return elems()[i];
  }
};

void short_array_free(mrb_state* M, void* p) {
  mrb_free(M, p);
}

const mrb_data_type short_array_type = {"LCF::ShortArray", short_array_free};

ShortArray* short_array_new(mrb_state* M, mrb_int len) {
  if (len < 0 ||
      len > (MRB_INT_MAX - static_cast<mrb_int>(sizeof(ShortArray))) / 2)
    mrb_raise(M, mrb_exc_get_id(M, MRB_ERROR_SYM(ArgumentError)),
              "invalid LCF::ShortArray size");
  auto* a = static_cast<ShortArray*>(
      mrb_malloc(M, sizeof(ShortArray) + sizeof(int16_t) * len));
  a->len = len;
  a->view = nullptr;
  std::memset(a->elems(), 0, sizeof(int16_t) * len);
  return a;
}

// A table over `len` elements at `bytes`, which outlive it.
ShortArray* short_array_view(mrb_state* M, const uint8_t* bytes, mrb_int len) {
  auto* a = static_cast<ShortArray*>(mrb_malloc(M, sizeof(ShortArray)));
  a->len = len;
  a->view = bytes;
  return a;
}

ShortArray* short_array_get(mrb_state* M, mrb_value self) {
  auto* a =
      static_cast<ShortArray*>(mrb_data_get_ptr(M, self, &short_array_type));
  if (!a)
    mrb_raise(M, mrb_exc_get_id(M, MRB_ERROR_SYM(TypeError)),
              "uninitialized LCF::ShortArray");
  return a;
}

// A view's first write: copies its bytes into a table of its own. Cold, so
// the Wio links it in QSPI (app/wio/qspi_xip_placement.txt, unlikely.*).
__attribute__((cold)) ShortArray* short_array_copy_view(mrb_state* M,
                                                        mrb_value self,
                                                        ShortArray* a) {
  ShortArray* own = short_array_new(M, a->len);
  for (mrb_int i = 0; i < a->len; ++i)
    own->elems()[i] = a->at(i);
  DATA_PTR(self) = own;
  mrb_free(M, a);
  return own;
}

// The table of `self` to write to.
ShortArray* short_array_own(mrb_state* M, mrb_value self) {
  ShortArray* a = short_array_get(M, self);
  return a->view ? short_array_copy_view(M, self, a) : a;
}

// ShortArray.new(n): n zeros.
mrb_value short_array_init(mrb_state* M, mrb_value self) {
  mrb_int len;
  mrb_get_args(M, "i", &len);
  ShortArray* a = short_array_new(M, len);
  if (DATA_PTR(self))
    mrb_free(M, DATA_PTR(self));
  mrb_data_init(self, a, &short_array_type);
  return self;
}

// A copy of a view is another view of the same bytes.
mrb_value short_array_init_copy(mrb_state* M, mrb_value self) {
  mrb_value src;
  mrb_get_args(M, "o", &src);
  ShortArray* from = short_array_get(M, src);
  ShortArray* a;
  if (from->view) {
    a = short_array_view(M, from->view, from->len);
  } else {
    a = short_array_new(M, from->len);
    std::memcpy(a->elems(), from->elems(), sizeof(int16_t) * from->len);
  }
  if (DATA_PTR(self))
    mrb_free(M, DATA_PTR(self));
  mrb_data_init(self, a, &short_array_type);
  return self;
}

// ShortArray.from_lcf(d): the little-endian signed 16-bit integers of d, as
// d.unpack('s<*') reads them (a trailing odd byte is ignored). A view of d's
// bytes when d is a String over memory mruby never frees (MAPPED_LCF).
mrb_value short_array_s_from_lcf(mrb_state* M, mrb_value self) {
  mrb_value str;
  mrb_get_args(M, "S", &str);
  const uint8_t* p = reinterpret_cast<const uint8_t*>(RSTRING_PTR(str));
  const mrb_int l = RSTRING_LEN(str);
  // The object first, so a failed table allocation leaks nothing.
  RData* d =
      mrb_data_object_alloc(M, mrb_class_ptr(self), nullptr, &short_array_type);
  if (RSTR_NOFREE_P(mrb_str_ptr(str))) {
    d->data = short_array_view(M, p, l / 2);
    return mrb_obj_value(d);
  }
  ShortArray* a = short_array_new(M, l / 2);
  int16_t* e = a->elems();
  for (mrb_int i = 0; i < a->len; ++i)
    e[i] = static_cast<int16_t>(p[2 * i] | (p[2 * i + 1] << 8));
  d->data = a;
  return mrb_obj_value(d);
}

// get(i), self[i] (lcf.rb): the element, nil outside the table; a negative i
// counts from the end, as Array#[] does.
mrb_value short_array_aref(mrb_state* M, mrb_value self) {
  mrb_int i;
  mrb_get_args(M, "i", &i);
  ShortArray* a = short_array_get(M, self);
  if (i < 0)
    i += a->len;
  if (i < 0 || i >= a->len)
    return mrb_nil_value();
  return mrb_fixnum_value(a->at(i));
}

// set(i, v), self[i] = v (lcf.rb): IndexError outside the table, RangeError
// outside int16.
mrb_value short_array_aset(mrb_state* M, mrb_value self) {
  mrb_int i;
  mrb_value v;
  mrb_get_args(M, "io", &i, &v);
  ShortArray* a = short_array_get(M, self);
  const mrb_int at = i < 0 ? i + a->len : i;
  if (at < 0 || at >= a->len)
    mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(IndexError)),
               "index %i outside LCF::ShortArray of size %i", i, a->len);
  if (!mrb_integer_p(v)) {
    if (mrb_obj_is_kind_of(M, v, M->integer_class))
      mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(RangeError)),
                 "%v is outside int16 (-32768..32767)", v);
    mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(TypeError)),
               "%T is not an Integer", v);
  }
  const mrb_int n = mrb_integer(v);
  if (n < -32768 || n > 32767)
    mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(RangeError)),
               "%i is outside int16 (-32768..32767)", n);
  short_array_own(M, self)->elems()[at] = static_cast<int16_t>(n);
  return v;
}

mrb_value short_array_size(mrb_state* M, mrb_value self) {
  return mrb_fixnum_value(short_array_get(M, self)->len);
}

// each { |v| }: the table is fixed-size, but the block may write to it, so
// every element is read when it is yielded.
mrb_value short_array_each(mrb_state* M, mrb_value self) {
  mrb_value blk;
  mrb_get_args(M, "&", &blk);
  if (mrb_nil_p(blk))
    mrb_raise(M, mrb_exc_get_id(M, MRB_ERROR_SYM(ArgumentError)),
              "no block given");
  for (mrb_int i = 0; i < short_array_get(M, self)->len; ++i)
    mrb_yield(M, blk, mrb_fixnum_value(short_array_get(M, self)->at(i)));
  return self;
}

mrb_value short_array_to_a(mrb_state* M, mrb_value self) {
  ShortArray* a = short_array_get(M, self);
  mrb_value out = mrb_ary_new_capa(M, a->len);
  for (mrb_int i = 0; i < a->len; ++i)
    mrb_ary_push(M, out, mrb_fixnum_value(a->at(i)));
  return out;
}

// to_lcf: the chunk bytes, little-endian, the inverse of .from_lcf; a view's
// are its own bytes, not a copy.
mrb_value short_array_to_lcf(mrb_state* M, mrb_value self) {
  ShortArray* a = short_array_get(M, self);
  if (a->view)
    return mrb_str_new_static(M, reinterpret_cast<const char*>(a->view),
                              a->len * 2);
  mrb_value out = mrb_str_new_capa(M, a->len * 2);
  for (mrb_int i = 0; i < a->len; ++i) {
    const uint16_t v = static_cast<uint16_t>(a->elems()[i]);
    const char b[2] = {static_cast<char>(v & 0xff), static_cast<char>(v >> 8)};
    mrb_str_cat(M, out, b, 2);
  }
  return out;
}

// FILE_CACHE (lcf_mapped_in_use): what still points into mapped bytes. A
// NOFREE String (mruby never frees its bytes, and its slices are NOFREE too),
// a ShortArray view, and a symbol interned from them in place (symbol.c keeps
// a read-only name's pointer).
struct InUse {
  const lcf_mapped_range* r;
  size_t n;
  bool* used;
  void mark(const void* p, size_t len) {
    const uint8_t* b = static_cast<const uint8_t*>(p);
    for (size_t i = 0; i < n; ++i) {
      const uint8_t* lo = static_cast<const uint8_t*>(r[i].p);
      if (b < lo + r[i].len && lo < b + (len ? len : 1))
        used[i] = true;
    }
  }
};

#ifdef NFCX_MRUBY_COMPAT_H
__attribute__((cold)) void in_use_str(const char* p, long len, void* data) {
  static_cast<InUse*>(data)->mark(p, static_cast<size_t>(len));
}

__attribute__((cold)) void in_use_data(void* ptr,
                                       const mrb_data_type* t,
                                       void* data) {
  const ShortArray* a = static_cast<const ShortArray*>(ptr);
  if (t == &short_array_type && a && a->view)
    static_cast<InUse*>(data)->mark(a->view, static_cast<size_t>(a->len) * 2);
}
#else
__attribute__((cold)) int in_use_object(mrb_state*, RBasic* obj, void* data) {
  InUse& u = *static_cast<InUse*>(data);
  if (obj->tt == MRB_TT_STRING) {
    RString* s = reinterpret_cast<RString*>(obj);
    if (!RSTR_EMBED_P(s) && RSTR_NOFREE_P(s))
      u.mark(s->as.heap.ptr, static_cast<size_t>(s->as.heap.len));
  } else if (obj->tt == MRB_TT_DATA) {
    RData* d = reinterpret_cast<RData*>(obj);
    const ShortArray* a = static_cast<const ShortArray*>(d->data);
    if (d->type == &short_array_type && a && a->view)
      u.mark(a->view, static_cast<size_t>(a->len) * 2);
  }
  return MRB_EACH_OBJ_OK;
}
#endif

// MAPPED_LCF (include/lcf_file_map.h).
lcf_file_map_fn g_file_map = nullptr;

// EXTERNAL_CHUNKS (include/lcf_file_map.h): what lcf_map_without left out.
constexpr size_t kMaxExternal = 4;
struct External {
  const void* bytes;  // what was mapped instead
  char path[128];
  long size;
  size_t n;
  struct {
    int id;
    long at;  // of the chunk's length
  } chunk[kMaxExternal];
  std::FILE* fp;  // unbuffered, for LCF.read_at
};
External g_external;

// A BER integer from `fp`, or -1 at the end of the file or past 31 bits.
long file_ber(std::FILE* fp) {
  long v = 0;
  for (;;) {
    const int c = std::fgetc(fp);
    if (c == EOF || v > (0x7fffffffL >> 7))
      return -1;
    v = (v << 7) | (c & 0x7f);
    if (!(c & 0x80))
      return v;
  }
}

// The spans of `fp` to keep: [from, to) pairs between the chunks of `ids`.
__attribute__((cold)) bool keep_spans(std::FILE* fp,
                                      const int* ids,
                                      size_t n,
                                      External& e,
                                      long* spans) {
  const long header = file_ber(fp);
  if (header < 0 || std::fseek(fp, header, SEEK_CUR))
    return false;
  long from = 0;
  e.n = 0;
  for (;;) {
    const long start = std::ftell(fp);
    if (start >= e.size)
      break;
    const long id = file_ber(fp);
    if (id <= 0)
      return false;
    const long at = std::ftell(fp);
    const long len = file_ber(fp);
    if (len < 0 || len > e.size - std::ftell(fp) ||
        std::fseek(fp, len, SEEK_CUR))
      return false;
    for (size_t i = 0; i < n; ++i)
      if (ids[i] == id && e.n < kMaxExternal) {
        e.chunk[e.n].id = static_cast<int>(id);
        e.chunk[e.n].at = at;
        spans[2 * e.n] = from;
        spans[2 * e.n + 1] = start;
        from = std::ftell(fp);
        ++e.n;
        break;
      }
  }
  spans[2 * e.n] = from;
  spans[2 * e.n + 1] = e.size;
  return true;
}

__attribute__((cold)) const void* map_without(const char* path,
                                              const int* ids,
                                              size_t n,
                                              size_t* len) {
  External e = {};
  if (std::strlen(path) >= sizeof(e.path))
    return nullptr;
  std::strcpy(e.path, path);
  std::FILE* fp = std::fopen(path, "rb");
  if (!fp)
    return nullptr;
  long spans[2 * (kMaxExternal + 1)];
  bool ok = !std::fseek(fp, 0, SEEK_END) && (e.size = std::ftell(fp)) > 0 &&
            !std::fseek(fp, 0, SEEK_SET) && keep_spans(fp, ids, n, e, spans);
  size_t kept = 0;
  for (size_t i = 0; ok && i <= e.n; ++i)
    kept += static_cast<size_t>(spans[2 * i + 1] - spans[2 * i]);
  char* const p = ok ? static_cast<char*>(std::malloc(kept)) : nullptr;
  ok = p != nullptr;
  for (size_t i = 0, to = 0; ok && i <= e.n; ++i) {
    const size_t part = static_cast<size_t>(spans[2 * i + 1] - spans[2 * i]);
    ok = !std::fseek(fp, spans[2 * i], SEEK_SET) &&
         std::fread(p + to, 1, part, fp) == part;
    to += part;
  }
  std::fclose(fp);
  if (!ok) {
    std::free(p);
    return nullptr;
  }
  e.bytes = p;
  if (g_external.fp)
    std::fclose(g_external.fp);
  g_external = e;
  *len = kept;
  return p;
}

// LCF.external_chunks(s): [path, file size, id, offset, ...] for the chunks
// lcf_map_without left out of the bytes `s` is over, or nil.
__attribute__((cold)) mrb_value external_chunks(mrb_state* M, mrb_value) {
  mrb_value s;
  mrb_get_args(M, "S", &s);
  if (!g_external.n || RSTRING_PTR(s) != g_external.bytes)
    return mrb_nil_value();
  mrb_value a = mrb_ary_new(M);
  mrb_ary_push(M, a, mrb_str_new_cstr(M, g_external.path));
  mrb_ary_push(M, a, mrb_fixnum_value(g_external.size));
  for (size_t i = 0; i < g_external.n; ++i) {
    mrb_ary_push(M, a, mrb_fixnum_value(g_external.chunk[i].id));
    mrb_ary_push(M, a, mrb_fixnum_value(g_external.chunk[i].at));
  }
  return a;
}

// LCF.read_at(path, at, n): up to n bytes of the file at `path` from `at`.
__attribute__((cold)) mrb_value read_at(mrb_state* M, mrb_value) {
  const char* path;
  mrb_int at, n;
  mrb_get_args(M, "zii", &path, &at, &n);
  if (at < 0 || n < 0)
    mrb_raise(M, mrb_exc_get_id(M, MRB_ERROR_SYM(ArgumentError)),
              "LCF.read_at: negative offset or size");
  std::FILE*& fp = g_external.fp;
  if (!fp && std::strcmp(path, g_external.path) == 0) {
    fp = std::fopen(path, "rb");
    if (fp)
      std::setvbuf(fp, nullptr, _IONBF, 0);
  }
  if (!fp || std::strcmp(path, g_external.path) != 0 ||
      std::fseek(fp, at, SEEK_SET))
    mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(RuntimeError)),
               "cannot read %s", path);
  // the mrbbc runtime's mrb_str_new takes no null pointer
  std::string buf(static_cast<size_t>(n), '\0');
  const size_t got = std::fread(buf.data(), 1, buf.size(), fp);
  if (std::ferror(fp))
    mrb_raisef(M, mrb_exc_get_id(M, MRB_ERROR_SYM(RuntimeError)),
               "cannot read %s", path);
  return mrb_str_new(M, buf.data(), static_cast<mrb_int>(got));
}

// LCF_MAP_FILES=1 in the environment, with no platform map installed: every
// file is mapped from a copy read once and never freed, which is what a
// platform's flash gives, so a host run takes the in-place path.
__attribute__((cold)) const void* snapshot_map(const char* path, size_t* len) {
  // LCF_EXTERNAL_CHUNKS=1 too: a database without its troops and animations.
  const size_t n = std::strlen(path);
  if (std::getenv("LCF_EXTERNAL_CHUNKS") && n >= 4 &&
      std::strcmp(path + n - 4, ".ldb") == 0) {
    static const int kTables[] = {15, 19};
    return map_without(path, kTables, 2, len);
  }
  std::FILE* fp = std::fopen(path, "rb");
  if (!fp)
    return nullptr;
  std::fseek(fp, 0, SEEK_END);
  const long sz = std::ftell(fp);
  std::fseek(fp, 0, SEEK_SET);
  void* p = sz > 0 ? std::malloc(static_cast<size_t>(sz)) : nullptr;
  const bool ok = p && std::fread(p, 1, static_cast<size_t>(sz), fp) ==
                           static_cast<size_t>(sz);
  std::fclose(fp);
  if (!ok) {
    std::free(p);
    return nullptr;
  }
  *len = static_cast<size_t>(sz);
  return p;
}

// LCF.mapped_file(path): the file's bytes in place as a NOFREE String, or nil
// when the platform does not map it (the caller reads the file). A write to
// it copies them first (mruby's str_unshare_buffer). Not frozen: a project
// native that freezes turns bc2cpp's constant-definition elision off.
__attribute__((cold)) mrb_value mapped_file(mrb_state* M, mrb_value) {
  const char* path;
  mrb_get_args(M, "z", &path);
  size_t len = 0;
  const void* p = g_file_map ? g_file_map(path, &len) : nullptr;
  if (!p || len > static_cast<size_t>(MRB_INT_MAX))
    return mrb_nil_value();
  return mrb_str_new_static(M, static_cast<const char*>(p),
                            static_cast<mrb_int>(len));
}

}  // namespace

extern "C" __attribute__((cold)) const void* lcf_map_without(const char* path,
                                                             const int* ids,
                                                             size_t n,
                                                             size_t* len) {
  return map_without(path, ids, n, len);
}

extern "C" void lcf_set_file_map(lcf_file_map_fn map) {
  g_file_map = map;
}

extern "C" __attribute__((cold)) void lcf_mapped_in_use(
    mrb_state* M,
    const lcf_mapped_range* ranges,
    size_t n,
    bool* used) {
  for (size_t i = 0; i < n; ++i)
    used[i] = false;
  InUse u{ranges, n, used};
#ifdef NFCX_MRUBY_COMPAT_H
  // mrbbc has no mruby heap to walk: it reports its borrows after a
  // collection, and copies every symbol's name.
  nfcx_each_borrowed(M, in_use_str, in_use_data, &u);
#else
  // It runs a full GC first, so only what is still reachable counts.
  mrb_objspace_each_objects(M, in_use_object, &u);
  for (mrb_sym i = 1; i <= M->symidx; ++i)
    u.mark(reinterpret_cast<const void*>(
               reinterpret_cast<uintptr_t>(M->symtbl[i]) & ~uintptr_t(1)),
           1);
#endif
}

// OWNER_CALL_DIRECT rows (NATIVE_ROWS in tools/bc2cpp/owner_call_direct.rb):
// the body of a ROM entry under an exported name, for the generated code of
// another gem; scripts/bc2cpp-rpg/owner_call_direct_native_check.rb holds them
// to the entries.
#define OWNER_ROW(wrapper, body)                    \
  mrb_value wrapper(mrb_state* M, mrb_value self) { \
    return body(M, self);                           \
  }
OWNER_ROW(lcf_row_s_utf8_to_cp932, utf8_to_cp932)
OWNER_ROW(lcf_row_utf8_to_cp932, utf8_to_cp932)
#undef OWNER_ROW

extern "C" void mrb_mruby_lcf_gem_init(mrb_state* M) {
  if (!g_file_map && std::getenv("LCF_MAP_FILES"))
    g_file_map = snapshot_map;
  RClass* mod = mrb_define_module(M, "LCF");
#define MRB_MT_CLASS LCF_singleton
  static const mrb_mt_entry mod_module_functions[] = {
      MRB_MT_ENTRY(cp932_to_utf8, MRB_SYM(cp932_to_utf8), MRB_ARGS_REQ(1))    //
      MRB_MT_ENTRY(utf8_to_cp932, MRB_SYM(utf8_to_cp932), MRB_ARGS_REQ(1))    //
      MRB_MT_ENTRY(rom_get, MRB_SYM(rom_get), MRB_ARGS_REQ(2))                //
      MRB_MT_ENTRY(rom_keys, MRB_SYM(rom_keys), MRB_ARGS_REQ(1))              //
      MRB_MT_ENTRY(rom_field_id, MRB_SYM(rom_field_id), MRB_ARGS_REQ(2))      //
      MRB_MT_ENTRY(ber_value, MRB_SYM(ber_value), MRB_ARGS_REQ(1))            //
      MRB_MT_ENTRY(ber_shift, MRB_SYM(ber_shift), MRB_ARGS_REQ(2))            //
      MRB_MT_ENTRY(ber_at, MRB_SYM(ber_at), MRB_ARGS_REQ(2))                  //
      MRB_MT_ENTRY(ber_next, MRB_SYM(ber_next), MRB_ARGS_REQ(2))              //
      MRB_MT_ENTRY(row_end, MRB_SYM(row_end), MRB_ARGS_REQ(2))                //
      MRB_MT_ENTRY(row_int, MRB_SYM(row_int), MRB_ARGS_REQ(3))                //
      MRB_MT_ENTRY(chunk_at, MRB_SYM(chunk_at), MRB_ARGS_REQ(2))              //
      MRB_MT_ENTRY(record_without, MRB_SYM(record_without), MRB_ARGS_REQ(4))  //
      MRB_MT_ENTRY(event_index, MRB_SYM(event_index), MRB_ARGS_REQ(1))        //
      MRB_MT_ENTRY(event_count, MRB_SYM(event_count), MRB_ARGS_REQ(2))        //
      MRB_MT_ENTRY(event_offset, MRB_SYM(event_offset), MRB_ARGS_REQ(3))      //
      MRB_MT_ENTRY(event_code, MRB_SYM(event_code), MRB_ARGS_REQ(3))          //
      MRB_MT_ENTRY(event_indent, MRB_SYM(event_indent), MRB_ARGS_REQ(3))      //
      MRB_MT_ENTRY(event_seek, MRB_SYM(event_seek), MRB_ARGS_REQ(5))          //
      MRB_MT_ENTRY(event_string, MRB_SYM(event_string), MRB_ARGS_REQ(3))      //
      MRB_MT_ENTRY(event_params, MRB_SYM(event_params), MRB_ARGS_REQ(3))      //
      MRB_MT_ENTRY(event_param, MRB_SYM(event_param), MRB_ARGS_REQ(4))        //
      MRB_MT_ENTRY(event_param_count, MRB_SYM(event_param_count),
                   MRB_ARGS_REQ(3))                                       //
      MRB_MT_ENTRY(append_ber, MRB_SYM(append_ber), MRB_ARGS_REQ(2))      //
      MRB_MT_ENTRY(unpack_int16, MRB_SYM(unpack_int16), MRB_ARGS_REQ(2))  //
      MRB_MT_ENTRY(unpack_int32, MRB_SYM(unpack_int32), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(pack_int8, MRB_SYM(pack_int8), MRB_ARGS_REQ(1))        //
      MRB_MT_ENTRY(pack_int32, MRB_SYM(pack_int32), MRB_ARGS_REQ(1))      //
      MRB_MT_ENTRY(mapped_file, MRB_SYM(mapped_file), MRB_ARGS_REQ(1))    //
      MRB_MT_ENTRY(external_chunks, MRB_SYM(external_chunks),
                   MRB_ARGS_REQ(1))                             //
      MRB_MT_ENTRY(read_at, MRB_SYM(read_at), MRB_ARGS_REQ(3))  //
#ifndef MRB_NO_FLOAT
      MRB_MT_ENTRY(unpack_double, MRB_SYM(unpack_double), MRB_ARGS_REQ(1))  //
      MRB_MT_ENTRY(pack_double, MRB_SYM(pack_double), MRB_ARGS_REQ(1))      //
#endif
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, mrb_singleton_class_ptr(M, mrb_obj_value(mod)),
                  mod_module_functions);
#define MRB_MT_CLASS LCF
  static const mrb_mt_entry mod_module_functions_private[] = {
      MRB_MT_ENTRY(cp932_to_utf8, MRB_SYM(cp932_to_utf8),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(utf8_to_cp932, MRB_SYM(utf8_to_cp932),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(rom_get, MRB_SYM(rom_get),
                   MRB_ARGS_REQ(2) | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(rom_keys, MRB_SYM(rom_keys),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(rom_field_id, MRB_SYM(rom_field_id),
                   MRB_ARGS_REQ(2) | MRB_MT_PRIVATE)  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, mod, mod_module_functions_private);
  // Registered here, where `mod` names LCF for the native base RBS scan.
  RClass* short_array =
      mrb_define_class_under(M, mod, "ShortArray", M->object_class);
  MRB_SET_INSTANCE_TT(short_array, MRB_TT_DATA);
#define MRB_MT_CLASS LCF__ShortArray
  static const mrb_mt_entry short_array_methods[] = {
      MRB_MT_ENTRY(short_array_init, MRB_SYM(initialize),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)  //
      MRB_MT_ENTRY(short_array_init_copy, MRB_SYM(initialize_copy),
                   MRB_ARGS_REQ(1) | MRB_MT_PRIVATE)                      //
      MRB_MT_ENTRY(short_array_aref, MRB_SYM(get), MRB_ARGS_REQ(1))       //
      MRB_MT_ENTRY(short_array_aset, MRB_SYM(set), MRB_ARGS_REQ(2))       //
      MRB_MT_ENTRY(short_array_size, MRB_SYM(size), MRB_ARGS_NONE())      //
      MRB_MT_ENTRY(short_array_each, MRB_SYM(each), MRB_ARGS_BLOCK())     //
      MRB_MT_ENTRY(short_array_to_a, MRB_SYM(to_a), MRB_ARGS_NONE())      //
      MRB_MT_ENTRY(short_array_to_lcf, MRB_SYM(to_lcf), MRB_ARGS_NONE())  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, short_array, short_array_methods);
#define MRB_MT_CLASS LCF__ShortArray_singleton
  static const mrb_mt_entry short_array_class_methods[] = {
      MRB_MT_ENTRY(short_array_s_from_lcf, MRB_SYM(from_lcf),
                   MRB_ARGS_REQ(1))  //
  };
#undef MRB_MT_CLASS
  MRB_MT_INIT_ROM(M, mrb_singleton_class_ptr(M, mrb_obj_value(short_array)),
                  short_array_class_methods);
}

extern "C" void mrb_mruby_lcf_gem_final(mrb_state* M) {}
