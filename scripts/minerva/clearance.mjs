#!/usr/bin/env node
// What the change will be asked for before its upload, by the files it touches: the late checks answer here with an empty text.
// clearance(files, root) -> [{what, why, doNow}]; a project without such a check gets no line for it.
import { spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const FILES = 'files';
const TEXT = 'text';
const himmel = fileURLToPath(new URL('../../', import.meta.url));

function refuses(files, program, ...args) {
  const dir = mkdtempSync(join(tmpdir(), 'clearance-'));
  try {
    writeFileSync(join(dir, 'files'), `${files.join('\n')}\n`);
    writeFileSync(join(dir, 'text'), '');
    const ran = spawnSync(program, args.map((a) => (a === FILES || a === TEXT ? join(dir, a) : a)), { encoding: 'utf8', timeout: 10000 });
    return ran.status === 0 ? '' : ran.status === 1 && ran.stdout.trim() || 'its check gave no answer here';
  } finally {
    rmSync(dir, { recursive: true });
  }
}

export function clearance(files, root) {
  const asked = [];
  const trust = join(root, 'scripts/ci/ci-trust-paths.txt');
  if (existsSync(trust)) {
    const rules = readFileSync(trust, 'utf8').split('\n').filter((l) => l.trim() && !l.startsWith('#')).map((l) => new RegExp(l));
    const file = files.find((f) => rules.some((r) => r.test(f)));
    if (file) asked.push({ what: 'a guard reader', why: `${file} is a guard or trust file`, doNow: 'plan a third reader of another model family, who only asks whether a guard gets looser' });
  }
  const shown = join(root, '.github/workflows/before-after.yml');
  const program = join(himmel, 'scripts/ci/check-before-after.mjs');
  if (existsSync(shown) && existsSync(program)) {
    const why = refuses(files, process.execPath, program, shown, FILES, TEXT, '0'.repeat(40));
    if (why) asked.push({ what: 'a before and after', why: why.split(',')[0], doNow: 'record how it is now, before the first change; if nothing can be shown, the text needs the line "Before/after: not needed, because ..."' });
  }
  const audience = join(root, 'scripts/release/audience.json');
  if (existsSync(audience)) {
    const why = refuses(files, 'python3', '-I', join(himmel, 'scripts/lib/release_note.py'), 'check', TEXT, FILES, audience);
    if (why) asked.push({ what: 'a release note', why: why.startsWith('release-note:') ? 'it touches what a user can notice' : why, doNow: 'the text needs a "## Release note" block with "- new:", "- changed:", "- update:" or "- known:", or "none, internal: <why>"' });
  }
  return asked;
}
