// Which questions fit this ticket only: a program decides it, from the files named at the start and from the lines of the finished change.
import { execFileSync } from 'node:child_process';
import { isProgram } from './level.mjs';

const git = (...args) => execFileSync('git', args, { encoding: 'utf8', maxBuffer: 1 << 28, stdio: ['ignore', 'pipe', 'ignore'] });
const name = (path) => path.split('/').pop();
const folder = (path) => path.split('/').slice(0, -1).join('/');

const RUNS_AGAIN = /(^|\/)(git-?)?hooks?\/|[-_.]hooks?[-_.]|hooks\.json$|\.(timer|service|plist)$|(^|[-_/.])(cron(tab)?|cadence|daemon|watch(er|dog)?|poll(er|ing)?|loop|heartbeat|pulse|tick)([-_/.]|$)|(^|\/)(server|middleware|handlers?|routes?)(\/|\.[jt]sx?$|\.py$|\.go$)/i;
const HELPER = /(^|[-_.])lib[-_.]/;
const CLOCK = /^\s*-?\s*cron:|\bOn(Calendar|UnitActiveSec)=|\bStartInterval\b|\bsetInterval\s*\(|\btime\.(NewTicker|Tick)\b|\binotifywait\b|\bfswatch\b|\bchokidar\b|\bfs\.watch/;
const ENDLESS = /\bwhile\s+(true|:|sleep\b)|\bwhile\s*\(\s*(true|1)\s*\)/;
const WAITS = /\bsleep\b|setTimeout|time\.Sleep/;
const HOOK_LIST = /"(Pre|Post)ToolUse"/;
const STARTS = /\$\(|\b(spawn|spawnSync|exec|execFile|execFileSync|execSync)\s*\(|subprocess\.|exec\.Command|(^|[;&|({]\s*|^\s*(if|while|until|!)\s+!?\s*)(git|gh|jq|node|python3?|bash|sh|grep|sed|awk|find|curl|date|tr|cut|sort|cat|stat)\s/g;

const starts = (lines) => lines.reduce((sum, line) => sum + (line.match(STARTS)?.length ?? 0), 0);

function runsAgain(files) {
  return files.some((f) => (f.isNew && RUNS_AGAIN.test(f.path) && !HELPER.test(name(f.path)))
      || f.added.some((l) => CLOCK.test(l))
      || (f.path.endsWith('.json') && f.added.some((l) => HOOK_LIST.test(l)))
      || (f.added.some((l) => ENDLESS.test(l)) && f.added.some((l) => WAITS.test(l))))
    || files.filter((f) => RUNS_AGAIN.test(f.path)).reduce((sum, f) => sum + starts(f.added) - starts(f.removed), 0) > 0;
}

function newPart(files) {
  return files.some(({ path, isNew, firstOfSchema }) => isNew && (
    /\.(timer|service|plist)$/.test(path)
    || (/cadence[^/]*\.sh$/.test(path) && !/(^|\/)(gen-[^/]*|[^/]*preflight[^/]*|cadence-cron\.sh)$/.test(path))
    || (/(^|\/)hooks\/[^/]+\.(sh|mjs|js)$/.test(path) && !HELPER.test(name(path)))
    || firstOfSchema));
}

const FITS = { again: runsAgain, part: newPart };
export const fitting = (questions, files) => questions.filter((q) => FITS[q.when](files));

// a file that only moved is not new
function newIn(ref) {
  const old = git('ls-tree', '-r', '--name-only', '-z', '--full-tree', ref).split('\0').filter(Boolean);
  const names = new Set(old.map(name));
  const schemas = new Set(old.filter((p) => p.endsWith('.sql')).map(folder));
  return (path) => ({
    isNew: !names.has(name(path)),
    firstOfSchema: path.endsWith('.sql') && /schema/i.test(folder(path)) && !schemas.has(folder(path)),
  });
}

export function namedFiles(paths) {
  const about = newIn('HEAD');
  return paths.filter(isProgram).map((path) => ({ path, added: [], removed: [], ...about(path) }));
}

export function changedFiles(base) {
  const from = git('merge-base', base, 'HEAD').trim();
  const about = newIn(from);
  const body = (text, sign) => text.split('\n').filter((l) => l.startsWith(sign)).map((l) => l.slice(1)).filter((l) => !/^\s*(#|\/\/|\*)/.test(l));
  return git('diff', '-M', '-U0', '--no-color', '--no-ext-diff', '--dst-prefix=b/', from).split(/^diff --git /m).slice(1).flatMap((part) => {
    const path = /^\+\+\+ b\/(.+?)\t?$/m.exec(part)?.[1];
    const text = part.slice(part.indexOf('\n@@') + 1);
    return path && isProgram(path) ? [{ path, added: body(text, '+'), removed: body(text, '-'), ...about(path) }] : [];
  });
}
