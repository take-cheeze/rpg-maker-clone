// The browser's shader pass behind Bitmap#_shader_blt and #_shade_meshes
// (include/rgss_shader.hxx): a WebGL context on a canvas of its own, driven
// from JS. The page's canvas is 2D, so it cannot host this.

#include "gl_shader.hxx"

#include <emscripten.h>

#include <vector>

#include "rgss_shader.hxx"

namespace {

// clang-format off
// names: uniform_count C-string pointers; counts: as many ints; values: the
// uniforms' floats one after another. textures: seven ints each, in
// RgssShaderTexture's order. opts: mesh_x, mesh_y, the colour mask, then
// point_count, front, blend, the picture's width and height, and whether the
// pass is the run's first and its last. dst is written after the last.
EM_JS(int, wasm_shader_run_js, (const char* vertex_ptr, const char* fragment_ptr, const int* textures,
                                int texture_count, const char* const* names, const int* counts, const float* values,
                                int uniform_count, const int* opts, const float* points_ptr,
                                unsigned char* dst), {
  var texs = [];
  for (var i = 0; i < texture_count; i++) {
    var o = (textures >> 2) + i * 7;
    texs.push({ name: UTF8ToString(HEAPU32[o]), w: HEAP32[o + 1], h: HEAP32[o + 2], pixels: HEAPU32[o + 3],
                wrapS: HEAP32[o + 4], wrapT: HEAP32[o + 5], nearest: HEAP32[o + 6] });
  }
  var opt = HEAP32.subarray(opts >> 2, (opts >> 2) + 13);
  var w = opt[9];
  var h = opt[10];
  var mesh = opt[6] > 0;
  var s = Module.rgssShader;
  if (!s) {
    var canvas = typeof OffscreenCanvas !== 'undefined' ? new OffscreenCanvas(1, 1) : document.createElement('canvas');
    var how = { premultipliedAlpha: true, antialias: false };
    var ctx = canvas.getContext('webgl2', how) || canvas.getContext('webgl', how);
    s = Module.rgssShader = { canvas: canvas, gl: ctx, programs: {}, textures: {} };
    s.modern = typeof WebGL2RenderingContext !== 'undefined' && ctx instanceof WebGL2RenderingContext;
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

  if (opt[11]) {
    if (s.canvas.width !== w) s.canvas.width = w;
    if (s.canvas.height !== h) s.canvas.height = h;
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, w, h);
    gl.disable(gl.SCISSOR_TEST);
    gl.colorMask(true, true, true, true);
    gl.depthMask(true);
    gl.depthFunc(gl.LEQUAL);
    gl.blendEquation(gl.FUNC_ADD);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.cullFace(gl.BACK);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    for (var old in s.textures) gl.deleteTexture(s.textures[old]);
    s.textures = {};
  }
  if (mesh) gl.enable(gl.DEPTH_TEST); else gl.disable(gl.DEPTH_TEST);
  if (opt[8]) gl.enable(gl.BLEND); else gl.disable(gl.BLEND);
  if (mesh && opt[7]) {
    gl.enable(gl.CULL_FACE);
    gl.frontFace(opt[7] > 0 ? gl.CW : gl.CCW);
  } else {
    gl.disable(gl.CULL_FACE);
  }

  gl.useProgram(prog);
  gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
  gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
  gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
  texs.forEach(function(t, i) {
    var filter = t.nearest ? gl.NEAREST : gl.LINEAR;
    // WebGL 1 repeats and halves only sides that are powers of two.
    var free = s.modern || (!(t.w & (t.w - 1)) && !(t.h & (t.h - 1)));
    gl.activeTexture(gl.TEXTURE0 + i);
    var fresh = !s.textures[t.pixels];
    if (fresh) s.textures[t.pixels] = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, s.textures[t.pixels]);
    if (fresh) {
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, t.w, t.h, 0, gl.RGBA, gl.UNSIGNED_BYTE,
                    HEAPU8.subarray(t.pixels, t.pixels + t.w * t.h * 4));
      if (mesh && free) gl.generateMipmap(gl.TEXTURE_2D);
    }
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER,
                     mesh && free && !t.nearest ? gl.LINEAR_MIPMAP_NEAREST : filter);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, filter);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, free ? t.wrapS : gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, free ? t.wrapT : gl.CLAMP_TO_EDGE);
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
  gl.colorMask(!!opt[2], !!opt[3], !!opt[4], !!opt[5]);
  // [name, floats, where in a point], as in src/gl_shader.cxx.
  var attributes = mesh ? [['a_position', 3, 0], ['a_tex_coord', 2, 3], ['a_normal', 3, 5], ['a_tangent', 3, 8],
                           ['a_bitangent', 3, 11]]
                        : [['a_position', 2, 0], ['a_tex_coord', 2, 2]];
  var stride = mesh ? 14 : 4;
  var points;
  if (mesh) {
    points = HEAPF32.subarray(points_ptr >> 2, (points_ptr >> 2) + opt[6] * stride);
  } else {
    var list = [];
    var point = function(x, y) {
      var s0 = x / (opt[0] - 1);
      var t0 = y / (opt[1] - 1);
      list.push(s0 * w, t0 * h, s0, t0);
    };
    for (var y = 0; y + 1 < opt[1]; y++) {
      for (var x = 0; x + 1 < opt[0]; x++) {
        point(x, y); point(x + 1, y); point(x, y + 1);
        point(x + 1, y); point(x + 1, y + 1); point(x, y + 1);
      }
    }
    points = new Float32Array(list);
  }

  var vbo = gl.createBuffer();
  gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
  gl.bufferData(gl.ARRAY_BUFFER, points, gl.STREAM_DRAW);
  var on = [];
  attributes.forEach(function(a) {
    var loc = gl.getAttribLocation(prog, a[0]);
    if (loc < 0) return;
    on.push(loc);
    gl.enableVertexAttribArray(loc);
    gl.vertexAttribPointer(loc, a[1], gl.FLOAT, false, stride * 4, a[2] * 4);
  });
  gl.drawArrays(gl.TRIANGLES, 0, points.length / stride);
  on.forEach(function(loc) { gl.disableVertexAttribArray(loc); });
  gl.deleteBuffer(vbo);
  if (!opt[12]) return 1;
  gl.colorMask(true, true, true, true);
  gl.pixelStorei(gl.PACK_ALIGNMENT, 1);
  gl.readPixels(0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, HEAPU8.subarray(dst, dst + w * h * 4));
  for (var used in s.textures) gl.deleteTexture(s.textures[used]);
  s.textures = {};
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

int run(const RgssShaderPass* passes, int count, int w, int h, uint8_t* dst) {
  for (int n = 0; n < count; ++n) {
    const RgssShaderPass& pass = passes[n];
    std::vector<const char*> names;
    std::vector<int> counts;
    std::vector<float> values;
    for (int i = 0; i < pass.uniform_count; ++i) {
      const RgssShaderUniform& u = pass.uniforms[i];
      names.push_back(u.name);
      counts.push_back(u.count);
      values.insert(values.end(), u.values, u.values + u.count);
    }
    const int* mask = pass.color_mask;
    const int opts[13] = {pass.mesh_x,
                          pass.mesh_y,
                          mask[0],
                          mask[1],
                          mask[2],
                          mask[3],
                          pass.points ? pass.point_count : 0,
                          pass.front,
                          pass.blend,
                          w,
                          h,
                          n == 0,
                          n == count - 1};
    if (!wasm_shader_run_js(pass.vertex, pass.fragment,
                            reinterpret_cast<const int*>(pass.textures),
                            pass.texture_count, names.data(), counts.data(),
                            values.data(), pass.uniform_count, opts,
                            pass.points, dst))
      return 0;
  }
  return 1;
}

const RgssShaderBackend kBackend = {run};

}  // namespace

void gl_shader_install() {
  rgss_shader_install_backend(&kBackend);
}
