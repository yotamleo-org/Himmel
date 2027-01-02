// Which questions fit this ticket only: a program decides it, from the files named at the start and from the new files of the finished change.
import { execFileSync } from 'node:child_process';
import { isProgram } from './level.mjs';

const git = (...args) => execFileSync('git', args, { encoding: 'utf8', maxBuffer: 1 << 28, stdio: ['ignore', 'pipe', 'ignore'] }).split('\0').filter(Boolean);
const name = (path) => path.split('/').pop();
const folder = (path) => path.split('/').slice(0, -1).join('/');

const JOB = /\.(timer|service|plist)$|cadence[^/]*\.sh$/;
const NO_JOB = /(^|\/)(gen-[^/]*|[^/]*preflight[^/]*|cadence-cron\.sh)$/;
const HOOK = /^(scripts\/hooks|marketplace\/plugins\/[^/]+\/hooks)\/[^/]+(?<!-lib)\.(sh|mjs|js)$/;
const firstOfStore = (path, old) => path.endsWith('.sql') && /schema/i.test(folder(path)) && !old.some((p) => p.endsWith('.sql') && folder(p) === folder(path));

// 'runs': something new that runs again and again; 'store': a new place for data. A file whose name already stood elsewhere only moved.
function newPart(paths, ref) {
  const old = git('ls-tree', '-r', '--name-only', '-z', '--full-tree', ref);
  const names = new Set(old.map(name));
  const fresh = paths.filter((p) => isProgram(p) && !names.has(name(p)));
  if (fresh.some((p) => (JOB.test(p) && !NO_JOB.test(p)) || HOOK.test(p))) return 'runs';
  return fresh.some((p) => firstOfStore(p, old)) ? 'store' : '';
}

export const newPartNamed = (paths) => newPart(paths, 'HEAD');

export function newPartIn(base) {
  const [from] = execFileSync('git', ['merge-base', base, 'HEAD'], { encoding: 'utf8' }).split('\n');
  return newPart(git('diff', '-M', '--diff-filter=A', '--name-only', '-z', from), from);
}
