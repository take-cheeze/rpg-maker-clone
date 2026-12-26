// The desktop shader pass behind Bitmap#_shader_blt (include/rgss_shader.hxx):
// one off-screen GLES context from mruby-mvjs's mvgl.cxx, a grid the size of
// the picture, and a read back.

#include "gl_shader.hxx"

#if defined(RGSS_GL_SHADER) && __has_include(<GLES2/gl2.h>)

#include <GLES2/gl2.h>

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "../mruby-mvjs/src/mvgl.hxx"
#include "rgss_shader.hxx"

namespace {

// Never shared with an MZ game's context: one process runs one engine.
mvgl::Context* g_ctx = nullptr;
// By both sources; 0 for a program that failed, so it is reported once.
std::map<std::string, GLuint> g_programs;

GLuint compile(GLenum type, const char* src) {
  const GLuint sh = glCreateShader(type);
  glShaderSource(sh, 1, &src, nullptr);
  glCompileShader(sh);
  GLint ok = GL_FALSE;
  glGetShaderiv(sh, GL_COMPILE_STATUS, &ok);
  if (ok)
    return sh;
  char log[1024] = "";
  glGetShaderInfoLog(sh, sizeof(log), nullptr, log);
  std::fprintf(stderr, "[RGSS] shader: %s shader does not compile: %s\n",
               type == GL_VERTEX_SHADER ? "vertex" : "fragment", log);
  glDeleteShader(sh);
  return 0;
}

GLuint build(const char* vertex, const char* fragment) {
  const GLuint v = compile(GL_VERTEX_SHADER, vertex);
  const GLuint f = v ? compile(GL_FRAGMENT_SHADER, fragment) : 0;
  GLuint prog = 0;
  if (v && f) {
    prog = glCreateProgram();
    glAttachShader(prog, v);
    glAttachShader(prog, f);
    glLinkProgram(prog);
    GLint ok = GL_FALSE;
    glGetProgramiv(prog, GL_LINK_STATUS, &ok);
    if (!ok) {
      char log[1024] = "";
      glGetProgramInfoLog(prog, sizeof(log), nullptr, log);
      std::fprintf(stderr, "[RGSS] shader: program does not link: %s\n", log);
      glDeleteProgram(prog);
      prog = 0;
    }
  }
  if (v)
    glDeleteShader(v);
  if (f)
    glDeleteShader(f);
  return prog;
}

// Finds the uniform in the program, an array's by its bare name; false when
// it has none (the linker drops unused ones).
bool find_uniform(GLuint prog, const char* name, GLenum* type, GLint* size) {
  GLint n = 0;
  glGetProgramiv(prog, GL_ACTIVE_UNIFORMS, &n);
  for (GLint i = 0; i < n; ++i) {
    char got[256] = "";
    glGetActiveUniform(prog, static_cast<GLuint>(i), sizeof(got), nullptr, size,
                       type, got);
    if (char* at = std::strchr(got, '['))
      *at = 0;
    if (std::strcmp(got, name) == 0)
      return true;
  }
  return false;
}

void set_uniform(GLuint prog, const RgssShaderUniform& u) {
  const GLint loc = glGetUniformLocation(prog, u.name);
  GLenum type = 0;
  GLint size = 0;
  if (loc < 0 || !find_uniform(prog, u.name, &type, &size))
    return;
  std::vector<float> f(u.values, u.values + u.count);
  // Missing components are 0; an array takes as many elements as were given.
  const auto elements = [&](size_t width) {
    f.resize(std::max(f.size(), width));
    return static_cast<GLsizei>(
        std::min(f.size() / width, static_cast<size_t>(size)));
  };
  const auto whole = [&] { return std::vector<GLint>(f.begin(), f.end()); };
  switch (type) {
    case GL_FLOAT:
      glUniform1fv(loc, elements(1), f.data());
      break;
    case GL_FLOAT_VEC2:
      glUniform2fv(loc, elements(2), f.data());
      break;
    case GL_FLOAT_VEC3:
      glUniform3fv(loc, elements(3), f.data());
      break;
    case GL_FLOAT_VEC4:
      glUniform4fv(loc, elements(4), f.data());
      break;
    case GL_INT:
    case GL_BOOL:
      glUniform1iv(loc, elements(1), whole().data());
      break;
    case GL_INT_VEC2:
    case GL_BOOL_VEC2:
      glUniform2iv(loc, elements(2), whole().data());
      break;
    case GL_INT_VEC3:
    case GL_BOOL_VEC3:
      glUniform3iv(loc, elements(3), whole().data());
      break;
    case GL_INT_VEC4:
    case GL_BOOL_VEC4:
      glUniform4iv(loc, elements(4), whole().data());
      break;
    case GL_FLOAT_MAT4:
      elements(16);
      glUniformMatrix4fv(loc, 1, GL_FALSE, f.data());
      break;
    case GL_FLOAT_MAT3: {
      // The upper left of a Matrix, which is 4x4.
      elements(16);
      const float m[9] = {f[0], f[1], f[2], f[4], f[5],
                          f[6], f[8], f[9], f[10]};
      glUniformMatrix3fv(loc, 1, GL_FALSE, m);
      break;
    }
    case GL_FLOAT_MAT2: {
      elements(16);
      const float m[4] = {f[0], f[1], f[4], f[5]};
      glUniformMatrix2fv(loc, 1, GL_FALSE, m);
      break;
    }
    default:
      std::fprintf(stderr, "[RGSS] shader: uniform %s has a type not set\n",
                   u.name);
  }
}

// x, y, u, v of two triangles for each cell of the grid.
std::vector<float> grid(int w, int h, int nx, int ny) {
  std::vector<float> out;
  const auto point = [&](int x, int y) {
    const float u = static_cast<float>(x) / (nx - 1);
    const float v = static_cast<float>(y) / (ny - 1);
    out.insert(out.end(), {u * w, v * h, u, v});
  };
  for (int y = 0; y + 1 < ny; ++y) {
    for (int x = 0; x + 1 < nx; ++x) {
      point(x, y);
      point(x + 1, y);
      point(x, y + 1);
      point(x + 1, y);
      point(x + 1, y + 1);
      point(x, y + 1);
    }
  }
  return out;
}

int run(const RgssShaderPass* pass, uint8_t* dst) {
  const int w = pass->textures[0].width, h = pass->textures[0].height;
  if (!mvgl::available() || w <= 0 || h <= 0)
    return 0;
  if (g_ctx == nullptr) {
    g_ctx = mvgl::create(w, h);
    if (g_ctx == nullptr)
      return 0;
  } else if (!mvgl::make_current(g_ctx) || !mvgl::resize(g_ctx, w, h)) {
    return 0;
  }
  const std::string key = std::string(pass->vertex) + '\0' + pass->fragment;
  auto it = g_programs.find(key);
  if (it == g_programs.end())
    it = g_programs.emplace(key, build(pass->vertex, pass->fragment)).first;
  const GLuint prog = it->second;
  if (prog == 0)
    return 0;

  glBindFramebuffer(GL_FRAMEBUFFER, mvgl::default_framebuffer(g_ctx));
  glViewport(0, 0, w, h);
  glDisable(GL_BLEND);
  glDisable(GL_DEPTH_TEST);
  glDisable(GL_SCISSOR_TEST);
  glDisable(GL_CULL_FACE);
  glClearColor(0, 0, 0, 0);
  glClear(GL_COLOR_BUFFER_BIT);

  glUseProgram(prog);
  glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
  std::vector<GLuint> tex(static_cast<size_t>(pass->texture_count));
  glGenTextures(pass->texture_count, tex.data());
  for (int i = 0; i < pass->texture_count; ++i) {
    const RgssShaderTexture& t = pass->textures[i];
    const GLint filter = t.nearest ? GL_NEAREST : GL_LINEAR;
    glActiveTexture(GL_TEXTURE0 + static_cast<GLenum>(i));
    glBindTexture(GL_TEXTURE_2D, tex[static_cast<size_t>(i)]);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, filter);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, filter);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, t.wrap_s);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, t.wrap_t);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, t.width, t.height, 0, GL_RGBA,
                 GL_UNSIGNED_BYTE, t.pixels);
    const GLint loc = glGetUniformLocation(prog, t.name);
    if (loc >= 0)
      glUniform1i(loc, i);
  }
  for (int i = 0; i < pass->uniform_count; ++i)
    set_uniform(prog, pass->uniforms[i]);
  const int* mask = pass->color_mask;
  glColorMask(mask[0] != 0, mask[1] != 0, mask[2] != 0, mask[3] != 0);

  const std::vector<float> points = grid(w, h, pass->mesh_x, pass->mesh_y);
  GLuint vbo = 0;
  glGenBuffers(1, &vbo);
  glBindBuffer(GL_ARRAY_BUFFER, vbo);
  glBufferData(GL_ARRAY_BUFFER,
               static_cast<GLsizeiptr>(points.size() * sizeof(float)),
               points.data(), GL_STREAM_DRAW);
  const GLint pos = glGetAttribLocation(prog, "a_position");
  const GLint tc = glGetAttribLocation(prog, "a_tex_coord");
  if (pos >= 0) {
    glEnableVertexAttribArray(static_cast<GLuint>(pos));
    glVertexAttribPointer(static_cast<GLuint>(pos), 2, GL_FLOAT, GL_FALSE,
                          4 * sizeof(float), nullptr);
  }
  if (tc >= 0) {
    glEnableVertexAttribArray(static_cast<GLuint>(tc));
    glVertexAttribPointer(static_cast<GLuint>(tc), 2, GL_FLOAT, GL_FALSE,
                          4 * sizeof(float),
                          reinterpret_cast<const void*>(2 * sizeof(float)));
  }
  glDrawArrays(GL_TRIANGLES, 0, static_cast<GLsizei>(points.size() / 4));
  glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
  glPixelStorei(GL_PACK_ALIGNMENT, 1);
  glReadPixels(0, 0, w, h, GL_RGBA, GL_UNSIGNED_BYTE, dst);

  if (pos >= 0)
    glDisableVertexAttribArray(static_cast<GLuint>(pos));
  if (tc >= 0)
    glDisableVertexAttribArray(static_cast<GLuint>(tc));
  glBindBuffer(GL_ARRAY_BUFFER, 0);
  glDeleteBuffers(1, &vbo);
  glDeleteTextures(pass->texture_count, tex.data());
  glActiveTexture(GL_TEXTURE0);
  const GLenum err = glGetError();
  if (err != GL_NO_ERROR) {
    std::fprintf(stderr, "[RGSS] shader: GL error 0x%x\n", err);
    return 0;
  }
  return 1;
}

const RgssShaderBackend kBackend = {run};

}  // namespace

void gl_shader_install() {
  rgss_shader_install_backend(&kBackend);
}

#elif !defined(__EMSCRIPTEN__)  // there: src/wasm_shader.cxx

void gl_shader_install() {}

#endif
