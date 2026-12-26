// Shader pass interface shared between the mruby-rgss gem and the executable,
// the split rgss_video.hxx makes: Bitmap#_shader_blt (mruby-rgss/src/lib.cxx)
// calls through this table, and the program installs a GL one at startup
// (src/gl_shader.cxx on the desktop, src/wasm_shader.cxx in the browser). With
// no backend installed the method answers false and the caller draws unshaded.
//
// Plain C types only, so both sides include it without mruby or GL.

#ifndef RGSS_SHADER_HXX
#define RGSS_SHADER_HXX

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct RgssShaderUniform {
  const char* name;
  int count;  // values given; the program's own type for the name decides
  const float* values;
};

struct RgssShaderBackend {
  // Draws the width x height picture `src` (premultiplied RGBA, top row first)
  // into `dst`, same layout, through a GLSL ES 1.00 program. The backend feeds
  // a_position (pixels), a_tex_coord, tex0 and u_transform; every other
  // uniform comes from `uniforms`. 1 when drawn, 0 (logged) when the program
  // does not build or there is no GL.
  int (*run)(const char* vertex,
             const char* fragment,
             const uint8_t* src,
             int width,
             int height,
             const struct RgssShaderUniform* uniforms,
             int uniform_count,
             uint8_t* dst);
};

// Install (copy) the backend, or detach it by passing null.
void rgss_shader_install_backend(const struct RgssShaderBackend* backend);

#ifdef __cplusplus
}
#endif

#endif  // RGSS_SHADER_HXX
