import { spawnSync } from 'node:child_process';
import { readFileSync, readlinkSync } from 'node:fs';
import { hostname } from 'node:os';

export interface ProcessMark {
  pid: number;
  start: string | null;
  place: string;
}

const orNull = (read: () => string): string | null => {
  try {
    return read().trim() || null;
  } catch {
    return null;
  }
};

function startOf(pid: number): string | null {
  const stat = orNull(() => readFileSync(`/proc/${pid}/stat`, 'utf8'));
  if (stat !== null) {
    const fields = stat.slice(stat.lastIndexOf(')') + 2).split(' ');
    const boot = orNull(() => readFileSync('/proc/sys/kernel/random/boot_id', 'utf8'));
    return fields[0] === 'Z' || fields[0] === 'X' ? 'ended' : `${boot ?? 'boot'} ${fields[19]}`;
  }
  if (process.platform === 'linux') return null;
  const r = spawnSync('ps', ['-o', 'lstart=', '-p', String(pid)], { encoding: 'utf8', env: { ...process.env, TZ: 'UTC', LC_ALL: 'C' }, timeout: 5_000 });
  return r.status === 0 ? r.stdout.trim() || null : null;
}

const placeOf = (): string => `${hostname()} ${orNull(() => readlinkSync('/proc/self/ns/pid')) ?? ''}`.trim();

export const markOf = (pid: number): ProcessMark => ({ pid, start: startOf(pid), place: placeOf() });

export function readMark(text: string): ProcessMark | null {
  try {
    const m = JSON.parse(text) as Partial<ProcessMark> | null;
    if (!m || !Number.isSafeInteger(m.pid) || (m.pid as number) <= 0 || typeof m.place !== 'string') return null;
    return { pid: m.pid as number, start: typeof m.start === 'string' ? m.start : null, place: m.place };
  } catch {
    return null;
  }
}

/** True only when this machine can say that the marked process is over. */
export function hasEnded(m: ProcessMark): boolean {
  if (m.place !== placeOf()) return false;
  try {
    process.kill(m.pid, 0);
  } catch (e) {
    return (e as NodeJS.ErrnoException).code === 'ESRCH';
  }
  const now = startOf(m.pid);
  return m.start !== null && now !== null && now !== m.start;
}
