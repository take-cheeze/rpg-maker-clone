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

struct RgssShaderTexture {
  const char* name;  // the sampler's
  int width, height;
  const uint8_t* pixels;  // premultiplied RGBA, top row first
  int wrap_s, wrap_t;     // GL's own numbers
  int nearest;            // sampled without filtering
};

struct RgssShaderPass {
  const char* vertex;
  const char* fragment;
  // The first is tex0, the picture drawn; the result has its size.
  const struct RgssShaderTexture* textures;
  int texture_count;
  const struct RgssShaderUniform* uniforms;
  int uniform_count;
  int mesh_x, mesh_y;  // points across and down the grid drawn, 2 or more
  int color_mask[4];   // the channels written; the others stay 0
};

struct RgssShaderBackend {
  // Draws a pass into `dst`: premultiplied RGBA of tex0's size, *bottom* row
  // first, as GL reads a framebuffer. The backend feeds a_position (pixels),
  // a_tex_coord and the samplers; every other uniform comes from `uniforms`.
  // 1 when drawn, 0 (logged) when the program does not build or there is no
  // GL.
  int (*run)(const struct RgssShaderPass* pass, uint8_t* dst);
};

// Install (copy) the backend, or detach it by passing null.
void rgss_shader_install_backend(const struct RgssShaderBackend* backend);

#ifdef __cplusplus
}
#endif

#endif  // RGSS_SHADER_HXX
