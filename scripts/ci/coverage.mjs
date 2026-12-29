// Join by tracked path and line. Only the inventory supplies public names.
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import { join, relative, resolve } from 'node:path';

function product(path) {
  return /\.(?:[cm]?[jt]sx?|py|go|sh)$/.test(path) &&
    !/(^|\/)(?:tests?|__tests__|fixtures?|testdata|dist|vendor|node_modules|e2e|[^/]*-fixtures)\//.test(path) &&
    !/(^|\/)test[-_]|[._](?:test|spec|d)\.[^.]+$|\/vitest\./.test(path);
}

function feature(path) {
  const parts = path.split('/');
  const depth = /^(core|controlplane|marketplace)$/.test(parts[0]) ? 3 : 2;
  return parts.slice(0, Math.min(depth, parts.length - 1)).join('/') || 'Root';
}

export function mergeCoverage(root, dir, paths) {
  const sources = new Map(paths.filter(product).map(path => [path, new Map()]));
  const read = name => readFileSync(join(dir, name), 'utf8');
  const lookup = (path, cwd = root) => sources.get(relative(root, resolve(cwd, path)));
  function record(lines, line, hit) {
    lines.set(line, hit || lines.get(line) || false);
  }

  for (const runner of ['node', 'vitest', 'bun', 'python']) {
    const cwd = runner === 'vitest' ? join(root, 'scripts/himmel-run') : root;
    let lines;
    let hits = 0;
    for (const line of read(runner + '.info').split(/\r?\n/)) {
      if (line.startsWith('SF:')) lines = lookup(line.slice(3), cwd);
      if (line === 'end_of_record') lines = undefined;
      if (!lines || !line.startsWith('DA:')) continue;
      const match = /^DA:([1-9]\d*),(\d+)(?:,.*)?$/.exec(line);
      if (!match) throw new Error('Invalid line counts from ' + runner);
      const hit = Number(match[2]) > 0;
      record(lines, Number(match[1]), hit);
      if (hit) hits++;
    }
    if (!hits) throw new Error('No matching product lines from ' + runner);
  }

  let goHits = 0;
  for (const line of read('go.out').split('\n')) {
    if (!line || line.startsWith('mode:')) continue;
    const match = /^himmel\/(.+):(\d+)\.\d+,(\d+)\.\d+ (\d+) (\d+)$/.exec(line);
    if (!match) throw new Error('Invalid Go coverage block');
    const [, path, start, end, statements, count] = match;
    const lines = sources.get(path);
    if (!lines || !Number(statements)) continue;
    for (let n = Number(start); n <= Number(end); n++) record(lines, n, Number(count) > 0);
    if (Number(count)) goHits++;
  }
  if (!goHits) throw new Error('No matching Go blocks');

  let scripts = 0;
  for (const path of read('shell.paths').split('\0')) {
    const lines = lookup(path);
    if (lines && path.endsWith('.sh')) {
      record(lines, 1, true);
      scripts++;
    }
  }
  if (!scripts) throw new Error('No matching shell scripts');

  const files = Array.from(sources, ([path, lines]) => ({
    path, feature: feature(path), hit: [...lines.values()].filter(Boolean).length,
    total: path.endsWith('.sh') ? 1 : lines.size,
  }));
  return { date: new Date().toISOString().slice(0, 10), files };
}

if (import.meta.main) {
  const paths = execFileSync('git', ['ls-files', '-z', '--', 'core', 'controlplane', 'scripts', 'plugins', 'marketplace/plugins', 'site/src'],
    { encoding: 'utf8', maxBuffer: 8 * 1024 * 1024 }).split('\0');
  const dir = process.argv[2];
  writeFileSync(join(dir, 'report.json'), JSON.stringify(mergeCoverage(process.cwd(), dir, paths)));
}
