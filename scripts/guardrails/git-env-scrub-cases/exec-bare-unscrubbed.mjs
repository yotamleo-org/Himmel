import { exec } from 'node:child_process';

export function status(cb) {
  exec('git status', { encoding: 'utf8' }, cb);
}
