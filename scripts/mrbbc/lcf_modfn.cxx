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
