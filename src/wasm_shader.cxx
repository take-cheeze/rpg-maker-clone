// The browser's shader pass behind Bitmap#_shader_blt (include/
// rgss_shader.hxx): a WebGL context on a canvas of its own, driven from JS.
// The page's canvas is 2D, so it cannot host this.

#include "gl_shader.hxx"

#include <emscripten.h>

#include <vector>

#include "rgss_shader.hxx"

namespace {

// clang-format off
// names: uniform_count C-string pointers; counts: as many ints; values: the
// uniforms' floats one after another.
EM_JS(int, wasm_shader_run_js, (const char* vertex_ptr, const char* fragment_ptr, const unsigned char* src,
                                int w, int h, const char* const* names, const int* counts, const float* values,
                                int uniform_count, unsigned char* dst), {
  var s = Module.rgssShader;
  if (!s) {
    var canvas = typeof OffscreenCanvas !== 'undefined' ? new OffscreenCanvas(1, 1) : document.createElement('canvas');
    var ctx = canvas.getContext('webgl', { premultipliedAlpha: true, antialias: false });
    s = Module.rgssShader = { canvas: canvas, gl: ctx, programs: {} };
    if (!ctx) console.error('[RGSS] shader: this browser gives no WebGL context');
  }
  var gl = s.gl;
  if (!gl || w <= 0 || h <= 0) return 0;
  var vertex = UTF8ToString(vertex_ptr);
  var fragment = UTF8ToString(fragment_ptr);
  var key = vertex + '\0' + fragment;
  var prog = s.programs[key];
  if (prog === undefined) {
    var compile = function(type, text, what) {
      var sh = gl.createShader(type);
      gl.shaderSource(sh, text);
      gl.compileShader(sh);
      if (gl.getShaderParameter(sh, gl.COMPILE_STATUS)) return sh;
      console.error('[RGSS] shader: ' + what + ' shader does not compile: ' + gl.getShaderInfoLog(sh));
      gl.deleteShader(sh);
      return null;
    };
    prog = null;
    var v = compile(gl.VERTEX_SHADER, vertex, 'vertex');
    var f = v && compile(gl.FRAGMENT_SHADER, fragment, 'fragment');
    if (v && f) {
      prog = gl.createProgram();
      gl.attachShader(prog, v);
      gl.attachShader(prog, f);
      gl.linkProgram(prog);
      if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) {
        console.error('[RGSS] shader: program does not link: ' + gl.getProgramInfoLog(prog));
        gl.deleteProgram(prog);
        prog = null;
      }
    }
    if (prog) {
      prog.types = {};
      var n = gl.getProgramParameter(prog, gl.ACTIVE_UNIFORMS);
      for (var i = 0; i < n; i++) {
        var info = gl.getActiveUniform(prog, i);
        prog.types[info.name] = info.type;
      }
    }
    s.programs[key] = prog;
  }
  if (!prog) return 0;

  if (s.canvas.width !== w) s.canvas.width = w;
  if (s.canvas.height !== h) s.canvas.height = h;
  gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  gl.viewport(0, 0, w, h);
  gl.disable(gl.BLEND);
  gl.disable(gl.DEPTH_TEST);
  gl.disable(gl.SCISSOR_TEST);
  gl.disable(gl.CULL_FACE);
  gl.clearColor(0, 0, 0, 0);
  gl.clear(gl.COLOR_BUFFER_BIT);

  var tex = gl.createTexture();
  gl.activeTexture(gl.TEXTURE0);
  gl.bindTexture(gl.TEXTURE_2D, tex);
  gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
  gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
  gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, HEAPU8.subarray(src, src + w * h * 4));

  gl.useProgram(prog);
  var at = values >> 2;
  for (var u = 0; u < uniform_count; u++) {
    var name = UTF8ToString(HEAPU32[(names >> 2) + u]);
    var count = HEAP32[(counts >> 2) + u];
    var val = [];
    for (var k = 0; k < 16; k++) val.push(k < count ? HEAPF32[at + k] : 0);
    at += count;
    var loc = gl.getUniformLocation(prog, name);
    if (!loc) continue;
    switch (prog.types[name]) {
      case gl.FLOAT: gl.uniform1f(loc, val[0]); break;
      case gl.FLOAT_VEC2: gl.uniform2f(loc, val[0], val[1]); break;
      case gl.FLOAT_VEC3: gl.uniform3f(loc, val[0], val[1], val[2]); break;
      case gl.FLOAT_VEC4: gl.uniform4f(loc, val[0], val[1], val[2], val[3]); break;
      case gl.FLOAT_MAT4: gl.uniformMatrix4fv(loc, false, val); break;
      case gl.INT: case gl.BOOL: gl.uniform1i(loc, val[0] | 0); break;
      default: console.error('[RGSS] shader: uniform ' + name + ' has a type not set');
    }
  }
  var tex0 = gl.getUniformLocation(prog, 'tex0');
  if (tex0) gl.uniform1i(tex0, 0);
  // The picture's top row at the framebuffer's first: see src/gl_shader.cxx.
  var ut = gl.getUniformLocation(prog, 'u_transform');
  if (ut) gl.uniformMatrix4fv(ut, false, [2 / w, 0, 0, 0, 0, 2 / h, 0, 0, 0, 0, 1, 0, -1, -1, 0, 1]);

  var vbo = gl.createBuffer();
  gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
  gl.bufferData(gl.ARRAY_BUFFER,
                new Float32Array([0, 0, 0, 0, w, 0, 1, 0, 0, h, 0, 1, w, 0, 1, 0, w, h, 1, 1, 0, h, 0, 1]),
                gl.STREAM_DRAW);
  var pos = gl.getAttribLocation(prog, 'a_position');
  var tc = gl.getAttribLocation(prog, 'a_tex_coord');
  if (pos >= 0) {
    gl.enableVertexAttribArray(pos);
    gl.vertexAttribPointer(pos, 2, gl.FLOAT, false, 16, 0);
  }
  if (tc >= 0) {
    gl.enableVertexAttribArray(tc);
    gl.vertexAttribPointer(tc, 2, gl.FLOAT, false, 16, 8);
  }
  gl.drawArrays(gl.TRIANGLES, 0, 6);
  gl.pixelStorei(gl.PACK_ALIGNMENT, 1);
  gl.readPixels(0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, HEAPU8.subarray(dst, dst + w * h * 4));

  if (pos >= 0) gl.disableVertexAttribArray(pos);
  if (tc >= 0) gl.disableVertexAttribArray(tc);
  gl.deleteBuffer(vbo);
  gl.deleteTexture(tex);
  var err = gl.getError();
  if (err !== gl.NO_ERROR) {
    console.error('[RGSS] shader: GL error 0x' + err.toString(16));
    return 0;
  }
  return 1;
});
// clang-format on

int run(const char* vertex,
        const char* fragment,
        const uint8_t* src,
        int w,
        int h,
        const RgssShaderUniform* uniforms,
        int uniform_count,
        uint8_t* dst) {
  std::vector<const char*> names;
  std::vector<int> counts;
  std::vector<float> values;
  for (int i = 0; i < uniform_count; ++i) {
    names.push_back(uniforms[i].name);
    counts.push_back(uniforms[i].count);
    values.insert(values.end(), uniforms[i].values,
                  uniforms[i].values + uniforms[i].count);
  }
  return wasm_shader_run_js(vertex, fragment, src, w, h, names.data(),
                            counts.data(), values.data(), uniform_count, dst);
}

const RgssShaderBackend kBackend = {run};

}  // namespace

void gl_shader_install() {
  rgss_shader_install_backend(&kBackend);
}
