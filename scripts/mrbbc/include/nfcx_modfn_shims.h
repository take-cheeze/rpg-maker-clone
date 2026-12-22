/* The host entries of the lowering's --module-natives
 * (scripts/mrbbc/lcf_modfn.cxx), which the lowered C includes:
 * nfcx_modfn_lcf_NAME is LCF.NAME, and its arity the parameters after ret
 * (scripts/mrbbc/desktop.rb reads them here). */
#ifndef RPG_MAKER_MODFN_SHIMS_H
#define RPG_MAKER_MODFN_SHIMS_H

#include "mrbrt.h"

#ifdef __cplusplus
extern "C" {
#endif
int nfcx_modfn_lcf_ber_value(MV* ret, MV* s);
int nfcx_modfn_lcf_ber_at(MV* ret, MV* s, MV* pos);
int nfcx_modfn_lcf_ber_next(MV* ret, MV* s, MV* pos);
int nfcx_modfn_lcf_ber_shift(MV* ret, MV* acc, MV* b);
int nfcx_modfn_lcf_append_ber(MV* ret, MV* out, MV* n);
int nfcx_modfn_lcf_row_end(MV* ret, MV* s, MV* pos);
int nfcx_modfn_lcf_row_int(MV* ret, MV* s, MV* pos, MV* want);
int nfcx_modfn_lcf_event_count(MV* ret, MV* bytes, MV* index);
int nfcx_modfn_lcf_event_code(MV* ret, MV* bytes, MV* index, MV* i);
int nfcx_modfn_lcf_event_indent(MV* ret, MV* bytes, MV* index, MV* i);
int nfcx_modfn_lcf_event_param_count(MV* ret, MV* bytes, MV* index, MV* i);
int nfcx_modfn_lcf_event_param(MV* ret, MV* bytes, MV* index, MV* i, MV* k);
int nfcx_modfn_lcf_event_seek(MV* ret,
                              MV* bytes,
                              MV* index,
                              MV* i,
                              MV* indent,
                              MV* codes);
#ifdef __cplusplus
}
#endif

#endif
