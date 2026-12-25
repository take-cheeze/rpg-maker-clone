#pragma once

// Installs the FFmpeg video decoder behind RGSS.video_* (include/
// rgss_video.hxx). Does nothing in a build configured without FFmpeg
// (RGSS_FFMPEG_VIDEO undefined, CMakeLists.txt).
void ffmpeg_video_install();
