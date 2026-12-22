// The lowered code's own entries to LCF's event accessors (the lowering's
// --module-natives, whose table scripts/mrbbc/desktop.rb writes from the
// signatures in nfcx_modfn_shims.h): the interpreter reads each command
// through them, and the registered natives cost it a call frame and the
// argument checks each time. 0 leaves the call to the registered native, which
// converts or reports what these do not take.
#include <mruby.h>
#include <mruby/array.h>
#include <mruby/string.h>

#include "nfcx_modfn_shims.h"

mrb_value lcf_direct_ber_value(mrb_state*, mrb_value);
mrb_value lcf_direct_ber_at(mrb_state*, mrb_value, mrb_value);
mrb_value lcf_direct_ber_next(mrb_state*, mrb_value, mrb_value);
mrb_value lcf_direct_ber_shift(mrb_state*, mrb_value, mrb_value);
mrb_value lcf_direct_append_ber(mrb_state*, mrb_value, mrb_value);
mrb_value lcf_direct_row_end(mrb_state*, mrb_value, mrb_value);
mrb_value lcf_direct_row_int(mrb_state*, mrb_value, mrb_value, mrb_value);
mrb_value lcf_direct_event_count(mrb_state*, mrb_value, mrb_value);
mrb_value lcf_direct_event_code(mrb_state*, mrb_value, mrb_value, mrb_value);
mrb_value lcf_direct_event_indent(mrb_state*, mrb_value, mrb_value, mrb_value);
mrb_value lcf_direct_event_param_count(mrb_state*,
                                       mrb_value,
                                       mrb_value,
                                       mrb_value);
mrb_value lcf_direct_event_param(mrb_state*,
                                 mrb_value,
                                 mrb_value,
                                 mrb_value,
                                 mrb_value);
mrb_value lcf_direct_event_seek(mrb_state*,
                                mrb_value,
                                mrb_value,
                                mrb_value,
                                mrb_value,
                                mrb_value);

namespace {

bool event_args(const MV* bytes, const MV* index) {
  return mrb_string_p(*bytes) && mrb_string_p(*index);
}

}  // namespace

extern "C" {

int nfcx_modfn_lcf_ber_value(MV* ret, MV* s) {
  if (!mrb_string_p(*s))
    return 0;
  nfcx_direct_native(ret, [&] { return lcf_direct_ber_value(nfcx_M, *s); });
  return 1;
}

int nfcx_modfn_lcf_ber_at(MV* ret, MV* s, MV* pos) {
  if (!mrb_string_p(*s) || !mrb_fixnum_p(*pos))
    return 0;
  nfcx_direct_native(ret, [&] { return lcf_direct_ber_at(nfcx_M, *s, *pos); });
  return 1;
}

int nfcx_modfn_lcf_ber_next(MV* ret, MV* s, MV* pos) {
  if (!mrb_string_p(*s) || !mrb_fixnum_p(*pos))
    return 0;
  nfcx_direct_native(ret,
                     [&] { return lcf_direct_ber_next(nfcx_M, *s, *pos); });
  return 1;
}

int nfcx_modfn_lcf_ber_shift(MV* ret, MV* acc, MV* b) {
  if (!mrb_fixnum_p(*acc) || !mrb_fixnum_p(*b))
    return 0;
  nfcx_direct_native(ret,
                     [&] { return lcf_direct_ber_shift(nfcx_M, *acc, *b); });
  return 1;
}

int nfcx_modfn_lcf_append_ber(MV* ret, MV* out, MV* n) {
  if (!mrb_string_p(*out) || !mrb_fixnum_p(*n))
    return 0;
  nfcx_direct_native(ret,
                     [&] { return lcf_direct_append_ber(nfcx_M, *out, *n); });
  return 1;
}

int nfcx_modfn_lcf_row_end(MV* ret, MV* s, MV* pos) {
  if (!mrb_string_p(*s) || !mrb_fixnum_p(*pos))
    return 0;
  nfcx_direct_native(ret, [&] { return lcf_direct_row_end(nfcx_M, *s, *pos); });
  return 1;
}

int nfcx_modfn_lcf_row_int(MV* ret, MV* s, MV* pos, MV* want) {
  if (!mrb_string_p(*s) || !mrb_fixnum_p(*pos) || !mrb_fixnum_p(*want))
    return 0;
  nfcx_direct_native(
      ret, [&] { return lcf_direct_row_int(nfcx_M, *s, *pos, *want); });
  return 1;
}

int nfcx_modfn_lcf_event_count(MV* ret, MV* bytes, MV* index) {
  if (!event_args(bytes, index))
    return 0;
  nfcx_direct_native(
      ret, [&] { return lcf_direct_event_count(nfcx_M, *bytes, *index); });
  return 1;
}

int nfcx_modfn_lcf_event_code(MV* ret, MV* bytes, MV* index, MV* i) {
  if (!event_args(bytes, index) || !mrb_fixnum_p(*i))
    return 0;
  nfcx_direct_native(
      ret, [&] { return lcf_direct_event_code(nfcx_M, *bytes, *index, *i); });
  return 1;
}

int nfcx_modfn_lcf_event_indent(MV* ret, MV* bytes, MV* index, MV* i) {
  if (!event_args(bytes, index) || !mrb_fixnum_p(*i))
    return 0;
  nfcx_direct_native(
      ret, [&] { return lcf_direct_event_indent(nfcx_M, *bytes, *index, *i); });
  return 1;
}

int nfcx_modfn_lcf_event_param_count(MV* ret, MV* bytes, MV* index, MV* i) {
  if (!event_args(bytes, index) || !mrb_fixnum_p(*i))
    return 0;
  nfcx_direct_native(ret, [&] {
    return lcf_direct_event_param_count(nfcx_M, *bytes, *index, *i);
  });
  return 1;
}

int nfcx_modfn_lcf_event_param(MV* ret, MV* bytes, MV* index, MV* i, MV* k) {
  if (!event_args(bytes, index) || !mrb_fixnum_p(*i) || !mrb_fixnum_p(*k))
    return 0;
  nfcx_direct_native(ret, [&] {
    return lcf_direct_event_param(nfcx_M, *bytes, *index, *i, *k);
  });
  return 1;
}

int nfcx_modfn_lcf_event_seek(MV* ret,
                              MV* bytes,
                              MV* index,
                              MV* i,
                              MV* indent,
                              MV* codes) {
  if (!event_args(bytes, index) || !mrb_fixnum_p(*i) ||
      !mrb_fixnum_p(*indent) || !mrb_array_p(*codes))
    return 0;
  nfcx_direct_native(ret, [&] {
    return lcf_direct_event_seek(nfcx_M, *bytes, *index, *i, *indent, *codes);
  });
  return 1;
}
}
