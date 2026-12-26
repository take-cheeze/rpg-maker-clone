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
// uniforms' floats one after another. textures: seven ints each, in
// RgssShaderTexture's order. opts: mesh_x, mesh_y and the colour mask.
EM_JS(int, wasm_shader_run_js, (const char* vertex_ptr, const char* fragment_ptr, const int* textures,
                                int texture_count, const char* const* names, const int* counts, const float* values,
                                int uniform_count, const int* opts, unsigned char* dst), {
  var texs = [];
  for (var i = 0; i < texture_count; i++) {
    var o = (textures >> 2) + i * 7;
    texs.push({ name: UTF8ToString(HEAPU32[o]), w: HEAP32[o + 1], h: HEAP32[o + 2], pixels: HEAPU32[o + 3],
                wrapS: HEAP32[o + 4], wrapT: HEAP32[o + 5], nearest: HEAP32[o + 6] });
  }
  var w = texs[0].w;
  var h = texs[0].h;
  var s = Module.rgssShader;
  if (!s) {
    var canvas = typeof OffscreenCanvas !== 'undefined' ? new OffscreenCanvas(1, 1) : document.createElement('canvas');
    var how = { premultipliedAlpha: true, antialias: false };
    var ctx = canvas.getContext('webgl2', how) || canvas.getContext('webgl', how);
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
      for (var k = 0; k < n; k++) {
        var info = gl.getActiveUniform(prog, k);
        prog.types[info.name.split('[')[0]] = info;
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

  gl.useProgram(prog);
  gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
  gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
  gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
  texs.forEach(function(t, i) {
    var filter = t.nearest ? gl.NEAREST : gl.LINEAR;
    t.tex = gl.createTexture();
    gl.activeTexture(gl.TEXTURE0 + i);
    gl.bindTexture(gl.TEXTURE_2D, t.tex);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, filter);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, filter);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, t.wrapS);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, t.wrapT);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, t.w, t.h, 0, gl.RGBA, gl.UNSIGNED_BYTE,
                  HEAPU8.subarray(t.pixels, t.pixels + t.w * t.h * 4));
    var loc = gl.getUniformLocation(prog, t.name);
    if (loc) gl.uniform1i(loc, i);
  });
  var at = values >> 2;
  for (var u = 0; u < uniform_count; u++) {
    var name = UTF8ToString(HEAPU32[(names >> 2) + u]);
    var count = HEAP32[(counts >> 2) + u];
    var val = Array.from(HEAPF32.subarray(at, at + count));
    at += count;
    var loc = gl.getUniformLocation(prog, name);
    var info = prog.types[name];
    if (!loc || !info) continue;
    var vec = function(width) {
      while (val.length < width) val.push(0);
      return val.slice(0, Math.min(Math.floor(val.length / width), info.size) * width);
    };
    switch (info.type) {
      case gl.FLOAT: gl.uniform1fv(loc, vec(1)); break;
      case gl.FLOAT_VEC2: gl.uniform2fv(loc, vec(2)); break;
      case gl.FLOAT_VEC3: gl.uniform3fv(loc, vec(3)); break;
      case gl.FLOAT_VEC4: gl.uniform4fv(loc, vec(4)); break;
      case gl.INT: case gl.BOOL: gl.uniform1iv(loc, vec(1)); break;
      case gl.INT_VEC2: case gl.BOOL_VEC2: gl.uniform2iv(loc, vec(2)); break;
      case gl.INT_VEC3: case gl.BOOL_VEC3: gl.uniform3iv(loc, vec(3)); break;
      case gl.INT_VEC4: case gl.BOOL_VEC4: gl.uniform4iv(loc, vec(4)); break;
      case gl.FLOAT_MAT4: gl.uniformMatrix4fv(loc, false, vec(16)); break;
      case gl.FLOAT_MAT3:
        vec(16);
        gl.uniformMatrix3fv(loc, false, [val[0], val[1], val[2], val[4], val[5], val[6], val[8], val[9], val[10]]);
        break;
      case gl.FLOAT_MAT2:
        vec(16);
        gl.uniformMatrix2fv(loc, false, [val[0], val[1], val[4], val[5]]);
        break;
      default: console.error('[RGSS] shader: uniform ' + name + ' has a type not set');
    }
  }
  var opt = HEAP32.subarray(opts >> 2, (opts >> 2) + 6);
  gl.colorMask(!!opt[2], !!opt[3], !!opt[4], !!opt[5]);
  var points = [];
  var point = function(x, y) {
    var s0 = x / (opt[0] - 1);
    var t0 = y / (opt[1] - 1);
    points.push(s0 * w, t0 * h, s0, t0);
  };
  for (var y = 0; y + 1 < opt[1]; y++) {
    for (var x = 0; x + 1 < opt[0]; x++) {
      point(x, y); point(x + 1, y); point(x, y + 1);
      point(x + 1, y); point(x + 1, y + 1); point(x, y + 1);
    }
  }

  var vbo = gl.createBuffer();
  gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(points), gl.STREAM_DRAW);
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
  gl.drawArrays(gl.TRIANGLES, 0, points.length / 4);
  gl.colorMask(true, true, true, true);
  gl.pixelStorei(gl.PACK_ALIGNMENT, 1);
  gl.readPixels(0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, HEAPU8.subarray(dst, dst + w * h * 4));

  if (pos >= 0) gl.disableVertexAttribArray(pos);
  if (tc >= 0) gl.disableVertexAttribArray(tc);
  gl.deleteBuffer(vbo);
  texs.forEach(function(t) { gl.deleteTexture(t.tex); });
  gl.activeTexture(gl.TEXTURE0);
  var err = gl.getError();
  if (err !== gl.NO_ERROR) {
    console.error('[RGSS] shader: GL error 0x' + err.toString(16));
    return 0;
  }
  return 1;
});
// clang-format on

// The JS above reads the fields as 32-bit words.
static_assert(sizeof(RgssShaderTexture) == 7 * sizeof(int));

int run(const RgssShaderPass* pass, uint8_t* dst) {
  std::vector<const char*> names;
  std::vector<int> counts;
  std::vector<float> values;
  for (int i = 0; i < pass->uniform_count; ++i) {
    const RgssShaderUniform& u = pass->uniforms[i];
    names.push_back(u.name);
    counts.push_back(u.count);
    values.insert(values.end(), u.values, u.values + u.count);
  }
  const int* mask = pass->color_mask;
  const int opts[6] = {pass->mesh_x, pass->mesh_y, mask[0],
                       mask[1],      mask[2],      mask[3]};
  return wasm_shader_run_js(pass->vertex, pass->fragment,
                            reinterpret_cast<const int*>(pass->textures),
                            pass->texture_count, names.data(), counts.data(),
                            values.data(), pass->uniform_count, opts, dst);
}

const RgssShaderBackend kBackend = {run};

}  // namespace

void gl_shader_install() {
  rgss_shader_install_backend(&kBackend);
}
