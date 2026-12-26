#pragma once

// Installs the GL shader pass behind Bitmap#_shader_blt (include/
// rgss_shader.hxx): surfaceless EGL on the desktop, WebGL in the browser. A
// no-op in a build with neither.
void gl_shader_install();
