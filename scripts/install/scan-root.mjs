#!/usr/bin/env node
/*
# standalone-cli: operator — asking whether a directory may be scanned
*/
import { lstatSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

export const NONCANONICAL = 'scan-root-noncanonical';

export function checkScanRoot(root) {
  const refused = { ok: false, reason: NONCANONICAL, root };
  if (typeof root !== 'string' || !root.startsWith('/') || root.includes('\0')) return refused;
  const components = root.slice(1).split('/');
  if (components.some((c) => c === '' || c === '.' || c === '..')) return refused;

  let path = '';
  for (const component of components) {
    path += `/${component}`;
    let stat;
    try {
      stat = lstatSync(path);
    } catch {
      return { ok: false, reason: 'skipped: unreadable', root };
    }
    if (stat.isSymbolicLink()) return { ok: false, reason: 'skipped: symlink', root };
    if (!stat.isDirectory()) return { ok: false, reason: 'skipped: not a directory', root };
  }
  return { ok: true, root, components };
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const args = process.argv.slice(2);
  if (args.length !== 1) {
    console.error('usage: scan-root.mjs <absolute-dir>');
    process.exit(2);
  }
  const result = checkScanRoot(args[0]);
  if (!result.ok) {
    console.error(`scan-root: ${result.reason}`);
    process.exit(1);
  }
  console.log('scan-root: ok');
}
