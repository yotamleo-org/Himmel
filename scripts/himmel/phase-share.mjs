// How many seconds of an entry the program may use: read from the SHARES line of phase-entry.sh, the one place that holds the numbers.
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

export const BEFORE_CALL = new Set(['PreToolUse', 'PermissionRequest']);

const ENTRY = join(dirname(fileURLToPath(import.meta.url)), 'phase-entry.sh');
let shares;

function readShares() {
  const line = readFileSync(ENTRY, 'utf8').match(/^SHARES='((?:[\w-]+=\d+-\d+ ?)+)'$/m);
  if (!line) throw new Error('phase-share: phase-entry.sh has no readable SHARES line');
  return new Map(line[1].trim().split(' ').map((part) => {
    const [name, span] = part.split('=');
    return [name, span.split('-').map(Number)];
  }));
}

export function shareSeconds(event, name, limit) {
  shares ??= readShares();
  const [least, most] = shares.get(name) ?? shares.get(BEFORE_CALL.has(event) ? 'before' : 'other');
  return Math.min(most, Math.max(least, Math.floor(limit / 3)));
}

export function declaredSeconds(event, name, limit) {
  return BEFORE_CALL.has(event) ? limit + shareSeconds(event, name, limit) + 2 : limit;
}
