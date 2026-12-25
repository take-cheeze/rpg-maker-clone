// The browser DLL host's JavaScript side (page.cpp): start() runs a host on the
// game's files and returns the function that gives it a request's bytes and
// returns its reply's, or null once the host has stopped. A null request ends
// the host, whose last words are the reply.
Module['start'] = (dynrpg, files, gameFS) => {
  FS.mkdir('/game');
  FS.mount(PROXYFS, { root: '/game', fs: gameFS }, '/game');
  FS.chdir('/game');
  let output = [];
  const stdout = FS.getStream(1);
  stdout.stream_ops = Object.assign({}, stdout.stream_ops, {
    write: (stream, buffer, offset, length) => {
      output.push(buffer.slice(offset, offset + length));
      return length;
    },
  });
  // Runs until the host waits for a request again.
  const run = (step) => {
    Module['resume'] = null;
    try {
      step();
    } catch (e) {
      Module['resume'] = null;
      err('DLL host: ' + e);
    }
  };
  const list = stringToNewUTF8(files.join('\n'));
  run(() => _serve(dynrpg ? 1 : 0, list));
  return (request) => {
    const resume = Module['resume'];
    if (!resume) return null;
    let text = 0;
    if (request) {
      text = _malloc(request.length + 1);
      HEAPU8.set(request, text);
      HEAPU8[text + request.length] = 0;
    }
    run(() => resume(text));
    const size = output.reduce((sum, part) => sum + part.length, 0);
    const reply = new Uint8Array(size);
    let at = 0;
    for (const part of output) {
      reply.set(part, at);
      at += part.length;
    }
    output = [];
    return reply;
  };
};
