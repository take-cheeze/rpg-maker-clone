#pragma once

// Installs the browser's video decoder behind RGSS.video_* (include/
// rgss_video.hxx): a <video> element per file. Emscripten build only.
void wasm_video_install();
