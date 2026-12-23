/* Host entries for --untyped-natives (scripts/wio/untyped_natives.txt). */
#ifndef RPG_MAKER_TYPED_SHIMS_H
#define RPG_MAKER_TYPED_SHIMS_H

#include "mrbrt.h"

#ifdef __cplusplus
extern "C" {
#endif
void nfcx_shim_rgss_sprite_bitmap_set(MV* ret, MV* self, MV* bmp);
#ifdef __cplusplus
}
#endif

#endif
