#!/usr/bin/env node
import { spawn } from 'node:child_process';
import { lookup } from 'node:dns';
import { closeSync, openSync, rmSync } from 'node:fs';
import { createServer as createHttpServer } from 'node:http';
import { BlockList, connect, createServer } from 'node:net';
import { join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';

export const SELF = fileURLToPath(import.meta.url);
export const REGISTRY_HOST = 'registry.npmjs.org';
const SOCKET = 'proxy.sock';

const PRIVATE = new BlockList();
for (const [net, bits] of [['0.0.0.0', 8], ['10.0.0.0', 8], ['100.64.0.0', 10], ['127.0.0.0', 8], ['169.254.0.0', 16], ['172.16.0.0', 12], ['192.0.0.0', 24], ['192.168.0.0', 16], ['198.18.0.0', 15], ['224.0.0.0', 3]]) PRIVATE.addSubnet(net, bits, 'ipv4'); // leak-allow: private-lan-ip the RFC 1918 ranges the proxy refuses
for (const [net, bits] of [['::', 127], ['64:ff9b::', 96], ['fc00::', 7], ['fe80::', 10], ['fec0::', 10], ['ff00::', 8]]) PRIVATE.addSubnet(net, bits, 'ipv6');

const publicOnly = (resolve) => (host, options, done) => resolve(host, { all: true }, (err, found) => {
  if (err) return done(err);
  if (found.length === 0 || found.some((a) => PRIVATE.check(a.address, a.family === 6 ? 'ipv6' : 'ipv4'))) return done(new Error(`${host} does not resolve to a public address`));
  return options.all ? done(null, found) : done(null, found[0].address, found[0].family);
});

export async function serveProxy(dir, { resolve = lookup, dial = connect } = {}) {
  const open = new Set();
  const track = (s) => { open.add(s); s.on('error', () => s.destroy()).on('close', () => open.delete(s)); return s; };
  const server = createHttpServer((req, res) => { res.writeHead(403); res.end(); });
  server.on('connection', track);
  server.on('connect', (req, client, early) => {
    const refuse = () => client.end('HTTP/1.1 403 Forbidden\r\n\r\n');
    if (req.url !== `${REGISTRY_HOST}:443`) return refuse();
    const up = track(dial({ host: REGISTRY_HOST, port: 443, lookup: publicOnly(resolve) }));
    const unreachable = () => refuse();
    up.once('error', unreachable);
    up.once('connect', () => {
      up.off('error', unreachable);
      client.write('HTTP/1.1 200 Connection Established\r\n\r\n');
      up.write(early);
      client.pipe(up);
      up.pipe(client);
      up.once('close', () => client.destroy());
      client.once('close', () => up.destroy());
    });
  });
  const fd = openSync(dir, 'r');
  await new Promise((ok, no) => server.once('error', no).listen(`/proc/self/fd/${fd}/${SOCKET}`, ok));
  return {
    socket: join(dir, SOCKET),
    close() {
      server.close();
      for (const s of open) s.destroy();
      rmSync(join(dir, SOCKET), { force: true });
      closeSync(fd);
    },
  };
}

async function forward(socket, [cmd, ...args]) {
  const near = relative(process.cwd(), socket);
  const server = createServer((c) => {
    const far = connect({ path: near });
    c.on('error', () => far.destroy());
    far.on('error', () => c.destroy());
    c.pipe(far).pipe(c);
  });
  await new Promise((ok) => server.listen(0, '127.0.0.1', ok));
  const url = `http://127.0.0.1:${server.address().port}`;
  const child = spawn(cmd, args, { stdio: 'inherit', env: { ...process.env, npm_config_proxy: url, npm_config_https_proxy: url } });
  process.exitCode = await new Promise((done) => {
    child.once('error', () => done(127));
    child.once('exit', (code) => done(code ?? 1));
  });
  process.exit();
}

if (process.argv[1] === SELF && process.argv[2] === 'forward') await forward(process.argv[3], process.argv.slice(4));
