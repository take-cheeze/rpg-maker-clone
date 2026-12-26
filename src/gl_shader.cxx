// The desktop shader pass behind Bitmap#_shader_blt (include/rgss_shader.hxx):
// one off-screen GLES2 context from mruby-mvjs's mvgl.cxx, a quad the size of
// the picture, and a read back.

#include "gl_shader.hxx"

#if defined(RGSS_GL_SHADER) && __has_include(<GLES2/gl2.h>)

#include <GLES2/gl2.h>

#include <cstdio>
#include <cstring>
#include <map>
#include <string>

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

// The uniform's type in the program, or 0 when the program has none by the
// name (unused ones are dropped by the linker).
GLenum uniform_type(GLuint prog, const char* name) {
  GLint n = 0;
  glGetProgramiv(prog, GL_ACTIVE_UNIFORMS, &n);
  for (GLint i = 0; i < n; ++i) {
    char got[128] = "";
    GLint size = 0;
    GLenum type = 0;
    glGetActiveUniform(prog, static_cast<GLuint>(i), sizeof(got), nullptr,
                       &size, &type, got);
    if (std::strcmp(got, name) == 0)
      return type;
  }
  return 0;
}

void set_uniform(GLuint prog, const RgssShaderUniform& u) {
  const GLint loc = glGetUniformLocation(prog, u.name);
  if (loc < 0)
    return;
  float v[16] = {};
  for (int i = 0; i < u.count && i < 16; ++i)
    v[i] = u.values[i];
  switch (uniform_type(prog, u.name)) {
    case GL_FLOAT:
      glUniform1f(loc, v[0]);
      break;
    case GL_FLOAT_VEC2:
      glUniform2f(loc, v[0], v[1]);
      break;
    case GL_FLOAT_VEC3:
      glUniform3f(loc, v[0], v[1], v[2]);
      break;
    case GL_FLOAT_VEC4:
      glUniform4f(loc, v[0], v[1], v[2], v[3]);
      break;
    case GL_FLOAT_MAT4:
      glUniformMatrix4fv(loc, 1, GL_FALSE, v);
      break;
    case GL_INT:
    case GL_BOOL:
      glUniform1i(loc, static_cast<GLint>(v[0]));
      break;
    default:
      std::fprintf(stderr, "[RGSS] shader: uniform %s has a type not set\n",
                   u.name);
  }
}

int run(const char* vertex,
        const char* fragment,
        const uint8_t* src,
        int w,
        int h,
        const RgssShaderUniform* uniforms,
        int uniform_count,
        uint8_t* dst) {
  if (!mvgl::available() || w <= 0 || h <= 0)
    return 0;
  if (g_ctx == nullptr) {
    g_ctx = mvgl::create(w, h);
    if (g_ctx == nullptr)
      return 0;
  } else if (!mvgl::make_current(g_ctx) || !mvgl::resize(g_ctx, w, h)) {
    return 0;
  }
  const std::string key = std::string(vertex) + '\0' + fragment;
  auto it = g_programs.find(key);
  if (it == g_programs.end())
    it = g_programs.emplace(key, build(vertex, fragment)).first;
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

  GLuint tex = 0;
  glGenTextures(1, &tex);
  glActiveTexture(GL_TEXTURE0);
  glBindTexture(GL_TEXTURE_2D, tex);
  glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE,
               src);

  glUseProgram(prog);
  for (int i = 0; i < uniform_count; ++i)
    set_uniform(prog, uniforms[i]);
  const GLint tex0 = glGetUniformLocation(prog, "tex0");
  if (tex0 >= 0)
    glUniform1i(tex0, 0);
  // Pixels to clip space with the picture's top row at the framebuffer's
  // first, so glReadPixels hands the rows back top first.
  const float fw = static_cast<float>(w), fh = static_cast<float>(h);
  const float transform[16] = {2 / fw, 0, 0, 0, 0,  2 / fh, 0, 0,
                               0,      0, 1, 0, -1, -1,     0, 1};
  const GLint ut = glGetUniformLocation(prog, "u_transform");
  if (ut >= 0)
    glUniformMatrix4fv(ut, 1, GL_FALSE, transform);

  const float quad[] = {0,  0, 0, 0, fw, 0,  1, 0, 0, fh, 0, 1,
                        fw, 0, 1, 0, fw, fh, 1, 1, 0, fh, 0, 1};
  GLuint vbo = 0;
  glGenBuffers(1, &vbo);
  glBindBuffer(GL_ARRAY_BUFFER, vbo);
  glBufferData(GL_ARRAY_BUFFER, sizeof(quad), quad, GL_STREAM_DRAW);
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
  glDrawArrays(GL_TRIANGLES, 0, 6);
  glPixelStorei(GL_PACK_ALIGNMENT, 1);
  glReadPixels(0, 0, w, h, GL_RGBA, GL_UNSIGNED_BYTE, dst);

  if (pos >= 0)
    glDisableVertexAttribArray(static_cast<GLuint>(pos));
  if (tc >= 0)
    glDisableVertexAttribArray(static_cast<GLuint>(tc));
  glBindBuffer(GL_ARRAY_BUFFER, 0);
  glDeleteBuffers(1, &vbo);
  glDeleteTextures(1, &tex);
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
