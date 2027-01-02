// Builds the awa-tts hot kernels (SIMD/math/vocoder) as part of this target.
// Kept separate from awa_tts_link.cxx to match upstream's cold/hot split.
#ifndef AWA_EMBEDDED
#define AWA_EMBEDDED 1
#endif
#ifndef AWA_VOCODER_TIER
#define AWA_VOCODER_TIER 3
#endif
#include "../3rd/awa-tts/src/awa_hot.cpp"
