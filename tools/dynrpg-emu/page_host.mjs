#!/usr/bin/env node
// The browser's DLL host (page.bash) as a command like the native hosts, for page_test.bash:
//   DLL_HOST_JS=dll-host.js DLL_HOST_KIND=dynrpg|rgss page_host.mjs --serve FILE...
import { createRequire } from 'node:module';
import { readdirSync, readFileSync, statSync, writeSync } from 'node:fs';
import { basename, dirname, resolve } from 'node:path';

const files = process.argv.slice(3);
const createDllHost = createRequire(import.meta.url)(resolve(process.env.DLL_HOST_JS));
// The game's files are in another module's file system, as in the page.
const { FS } = await createDllHost();
FS.mkdir('/game');
const dir = dirname(files[0]);
for (const name of readdirSync(dir))
  if (/\.(dll|so|ini|bmp|png)$/i.test(name) && statSync(`${dir}/${name}`).isFile()) FS.writeFile(`/game/${name}`, readFileSync(`${dir}/${name}`));
const ask = (await createDllHost()).start(process.env.DLL_HOST_KIND === 'dynrpg', files.map((f) => basename(f)), FS);
const answer = (request) => {
  let reply = ask(request);
  if (!reply) process.exit(1);
  while (reply.length) {
    try {
      reply = reply.subarray(writeSync(1, reply));
    } catch (e) {
      if (e.code !== 'EAGAIN') throw e;
    }
  }
};
for await (const request of process.stdin) answer(request);
answer(null);
