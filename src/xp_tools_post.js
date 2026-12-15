// The XP / VX script compiler's JavaScript side (scripts/mrbbc/xp_tools.rb's module, --post-js): compile runs mrbc_rb and
// then mrbbc_lower on a script section, as the desktop's PipelineCompiler runs the two programs, with their files in the
// module's own file system and their output captured (xp_tools_pre.js's print and printErr). It returns {ir} or
// {error, syntax}.
Module['compile'] = (source, filename, methodBase, blockBase, externNames) => {
  const out = [];
  const err = [];
  Module['xpToolsSink'] = { out, err };
  const run = (entry, args) => {
    const sp = stackSave();
    try {
      const argv = stackAlloc(4 * (args.length + 1));
      args.forEach((a, i) => { HEAPU32[(argv >> 2) + i] = stringToUTF8OnStack(a); });
      HEAPU32[(argv >> 2) + args.length] = 0;
      return Module[entry](args.length, argv);
    } finally {
      stackRestore(sp);
    }
  };
  FS.writeFile('/m.rb', source);
  FS.writeFile('/m.names', externNames.join('\n') + '\n');
  out.length = 0;
  err.length = 0;
  if (run('_mrbc_rb_main', ['mrbc_rb', '-o', '/m.rite', '/m.rb']) !== 0) {
    const msg = err.concat(out).join('\n').split('/m.rb').join(filename) || 'mrbc failed';
    return { error: msg, syntax: /parse error|syntax error/.test(msg) };
  }
  out.length = 0;
  err.length = 0;
  // the World's interpreted flags (nfcast_rb_world.cpp), for the browser's runtime (4-byte values and pointers)
  const flags = ['--value=4', '--pointer=4', '--no-ic', '--no-flt-inline', '--no-enter-inline', '--no-send-ic-inline',
                 `--module=${methodBase},${blockBase}`, '--native-methods=/m.names', '/m.rite'];
  if (run('_xp_lower_main', ['mrbbc_lower', ...flags]) !== 0) {
    return { error: err.join('\n') || 'mrbbc_lower failed', syntax: false };
  }
  return { ir: out.join('\n') + '\n' };
};
