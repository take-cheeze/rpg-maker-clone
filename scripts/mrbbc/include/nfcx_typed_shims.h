/* Host entries for --untyped-natives (scripts/wio/untyped_natives.txt). */
#ifndef RPG_MAKER_TYPED_SHIMS_H
#define RPG_MAKER_TYPED_SHIMS_H

#include "mrbrt.h"

#ifdef __cplusplus
extern "C" {
#endif
void nfcx_shim_rgss_sprite_bitmap_set(MV* ret, MV* self, MV* bmp);
void nfcx_shim_rgss_bitmap_text_size(MV* ret, MV* self, MV* str);
void nfcx_shim_rgss_bitmap_fill_rect_5(MV* ret,
                                       MV* self,
                                       MV* x,
                                       MV* y,
                                       MV* w,
                                       MV* h,
                                       MV* col);
void nfcx_shim_rgss_bitmap_blt_4(MV* ret,
                                 MV* self,
                                 MV* x,
                                 MV* y,
                                 MV* src,
                                 MV* srect);
void nfcx_shim_rgss_bitmap_blt_5(MV* ret,
                                 MV* self,
                                 MV* x,
                                 MV* y,
                                 MV* src,
                                 MV* srect,
                                 MV* opacity);
void nfcx_shim_rgss_bitmap_draw_text_5(MV* ret,
                                       MV* self,
                                       MV* x,
                                       MV* y,
                                       MV* w,
                                       MV* h,
                                       MV* text);
void nfcx_shim_rgss_bitmap_draw_text_6(MV* ret,
                                       MV* self,
                                       MV* x,
                                       MV* y,
                                       MV* w,
                                       MV* h,
                                       MV* text,
                                       MV* align);
void nfcx_shim_rgss_bitmap_stretch_blt_3(MV* ret,
                                         MV* self,
                                         MV* drect,
                                         MV* src,
                                         MV* srect);
void nfcx_shim_rgss_bitmap_stretch_blt_4(MV* ret,
                                         MV* self,
                                         MV* drect,
                                         MV* src,
                                         MV* srect,
                                         MV* opacity);
#ifdef __cplusplus
}
#endif

#endif
