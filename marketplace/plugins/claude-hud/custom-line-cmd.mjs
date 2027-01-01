// himmel delta: runs display.customLineCommand. Its output becomes the HUD's last lines (up to 10).
// Loaded by collector.mjs, never by logic. src/extra-cmd.ts cleans and cuts what it prints.
import { spawn } from 'node:child_process';

const MAX_BUFFER = 10 * 1024;
const TIMEOUT_MS = 3000;

// The direct child is a shell; the command runs below it. Killing only the shell would leave a slow
// command behind as an orphan.
function killChildTree(child) {
  if (child.pid === undefined) return;
  if (process.platform === 'win32') {
    const killer = spawn('taskkill', ['/pid', String(child.pid), '/t', '/f'], { windowsHide: true });
    killer.on('error', () => child.kill());
    return;
  }
  try {
    process.kill(-child.pid, 'SIGKILL'); // the child leads its own group (detached)
  } catch {
    child.kill('SIGKILL');
  }
}

/** Pipes `stdinJson` to the shell command and resolves with its stdout, or null on failure, timeout or too much output. */
export function runCustomLineCommand(cmd, stdinJson, { cwd, timeout = TIMEOUT_MS } = {}) {
  return new Promise((resolve) => {
    let child;
    try {
      child = spawn(cmd, { shell: true, cwd, windowsHide: true, detached: process.platform !== 'win32', stdio: ['pipe', 'pipe', 'ignore'] });
    } catch {
      return resolve(null);
    }
    let stdout = '';
    let bytes = 0;
    const finish = (result) => {
      clearTimeout(timer);
      resolve(result);
    };
    const giveUp = () => {
      killChildTree(child);
      finish(null);
    };
    const timer = setTimeout(giveUp, timeout);
    child.stdout.setEncoding('utf8'); // keeps a character split across two chunks whole
    child.stdout.on('data', (chunk) => {
      bytes += Buffer.byteLength(chunk);
      if (bytes > MAX_BUFFER) giveUp();
      else stdout += chunk;
    });
    child.on('error', () => finish(null));
    child.on('close', (code) => finish(code === 0 && stdout ? stdout : null));
    child.stdin.on('error', () => {}); // a command may close stdin without reading it
    child.stdin.end(stdinJson);
  });
}
