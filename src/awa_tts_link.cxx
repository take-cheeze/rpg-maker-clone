// Compile the awa-tts engine (embedded) into this translation unit.
// Kept separate so its defines don't leak into the rest of the build.
#ifndef AWA_EMBEDDED
#define AWA_EMBEDDED 1
#endif
#ifndef AWA_VOCODER_TIER
#define AWA_VOCODER_TIER 3
#endif
#include "../3rd/awa-tts/src/awa_tts.cpp"
