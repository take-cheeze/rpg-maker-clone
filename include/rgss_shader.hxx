// Shader pass interface shared between the mruby-rgss gem and the executable,
// the split rgss_video.hxx makes: Bitmap#_shader_blt and #_shade_meshes
// (mruby-rgss/src/lib.cxx) call through this table, and the program installs a
// GL one at startup (src/gl_shader.cxx on the desktop, src/wasm_shader.cxx in
// the browser). With no backend installed the method answers false and the
// caller draws unshaded.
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
  // The first is tex0, the picture drawn.
  const struct RgssShaderTexture* textures;
  int texture_count;
  const struct RgssShaderUniform* uniforms;
  int uniform_count;
  int mesh_x, mesh_y;  // points across and down the grid drawn, 2 or more
  int color_mask[4];   // the channels written; the others stay 0
  // Triangles to draw instead of the grid, null for none: each point's
  // a_position, a_tex_coord, a_normal, a_tangent and a_bitangent, of 3, 2, 3,
  // 3 and 3 floats. They share one depth buffer over the run, and their
  // textures are read from halved copies where drawn small.
  const float* points;
  int point_count;
  int front;  // the side drawn, 1: clockwise on the screen, -1: the other, 0:
              // both
  int blend;  // over what is there, else in its place
};

struct RgssShaderBackend {
  // Draws the passes one over the other into `dst`: premultiplied RGBA of
  // width x height, *bottom* row first, as GL reads a framebuffer. The
  // backend feeds the attributes and the samplers; every other uniform comes
  // from `uniforms`. 1 when drawn, 0 (logged) when a program does not build
  // or there is no GL. Textures with the same pixels are the same.
  int (*run)(const struct RgssShaderPass* passes,
             int count,
             int width,
             int height,
             uint8_t* dst);
};

// Install (copy) the backend, or detach it by passing null.
void rgss_shader_install_backend(const struct RgssShaderBackend* backend);

#ifdef __cplusplus
}
#endif

#endif  // RGSS_SHADER_HXX
