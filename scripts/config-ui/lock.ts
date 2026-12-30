// one write at a time, machine-wide for UI servers.
// A lock file holding "<owner pid> <token> [<child pgid>]" (Bun has no flock,
// macOS no flock(1)), created by link(2) from a temp file that already holds
// it, so it is never visible empty. The lock is live while the owner pid OR
// the action's process group exists: a crashed server's orphaned child keeps
// it. A stale lock is replaced only by whoever holds the breaker file
// (`<lock>.break`, also created by link(2)), so exactly one taker wins; a
// breaker left by a dead taker fails closed with a remedy. Each child runs as
// its own process-group leader, the whole group is killed on every finish, and
// the result waits until the group is gone.
import { spawn } from "node:child_process";
import { linkSync, mkdirSync, readFileSync, renameSync, unlinkSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
import { StringDecoder } from "node:string_decoder";

const alive = (pid: number) => {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try { process.kill(pid, 0); return true; } catch (e) { return (e as NodeJS.ErrnoException).code === "EPERM"; }
};
export const groupAlive = (pgid: number) => {
  if (!Number.isInteger(pgid) || pgid <= 1) return false;
  try { process.kill(-pgid, 0); return true; } catch (e) { return (e as NodeJS.ErrnoException).code === "EPERM"; }
};
const parse = (s: string) => { const [pid, token = "", pgid] = s.trim().split(/\s+/); return { pid: Number(pid), token, pgid: Number(pgid) }; };
const live = (s: string) => { const o = parse(s); return alive(o.pid) || groupAlive(o.pgid); };
const read = (p: string): string | null => {
  try { return readFileSync(p, "utf8"); } catch (e) { if ((e as NodeJS.ErrnoException).code === "ENOENT") return null; throw e; }
};
const link = (from: string, to: string) => {
  try { linkSync(from, to); return true; } catch (e) { if ((e as NodeJS.ErrnoException).code === "EEXIST") return false; throw e; }
};
const uniq = () => `${process.pid}.${Buffer.from(crypto.getRandomValues(new Uint8Array(6))).toString("hex")}`;

export type Lock = { token: string; setGroup(pgid: number): void; release(): void };
export const releaseLock = (path: string, token: string): void => {
  const s = read(path);
  if (s !== null && parse(s).token === token) try { unlinkSync(path); } catch { }
};
export type Busy = { busy: string };
const BUSY: Busy = { busy: "another action is running" };

export const lockLive = (path: string): boolean => { const s = read(path); return s !== null && live(s); };

export function acquireLock(path: string): Lock | Busy {
  mkdirSync(dirname(path), { recursive: true });
  const token = uniq();
  const mine = `${process.pid} ${token}`;
  const tmp = `${path}.${token}.tmp`;
  writeFileSync(tmp, mine, { mode: 0o600 });
  try {
    for (let attempt = 0; attempt < 3; attempt++) {
      if (link(tmp, path)) return held(path, mine);
      const seen = read(path);
      if (seen === null) continue;
      if (live(seen)) return { busy: `another action is running: if no config-ui server is running, remove ${path}` };
      const breaker = `${path}.break`;
      if (!link(tmp, breaker)) {
        const b = read(breaker);
        if (b === null) continue;
        if (alive(parse(b).pid)) return BUSY;
        return { busy: `a stale-lock takeover was interrupted: remove ${breaker} if no config-ui server is running` };
      }
      try {
        const now = read(path);
        if (now !== null && (now !== seen || live(now))) return BUSY;
        if (now !== null) unlinkSync(path);
        return link(tmp, path) ? held(path, mine) : BUSY;
      } finally { if (read(breaker) === mine) unlinkSync(breaker); }
    }
    return BUSY;
  } finally { try { unlinkSync(tmp); } catch { } }
}

function held(path: string, mine: string): Lock {
  const token = parse(mine).token;
  const ours = () => { const s = read(path); return s !== null && parse(s).token === token; };
  let pgid = 0, done = false;
  return {
    token,
    setGroup(g: number) {
      if (done || !ours()) return;
      pgid = g;
      const t = `${path}.${uniq()}.tmp`;
      writeFileSync(t, `${mine} ${g}`, { mode: 0o600 });
      try { renameSync(t, path); } catch (e) { try { unlinkSync(t); } catch { } throw e; }
    },
    release() {
      if (done) return;
      done = true;
      if (groupAlive(pgid)) return;
      if (ours()) try { unlinkSync(path); } catch { }
    },
  };
}

export type ChildResult = { rc: number | null; stdout: string; stderr: string; timedOut: boolean };
const MAX_OUT = 256 * 1024;
const CLOSE_GRACE_MS = 2000;
const REAP_WAIT_MS = 5000;

export function runChild(argv: string[], o: { cwd: string; env: Record<string, string | undefined>; timeoutMs: number; onSpawn?: (pgid: number) => void }): Promise<ChildResult> {
  return new Promise((done, fail) => {
    const c = spawn(argv[0], argv.slice(1), { cwd: o.cwd, env: o.env as NodeJS.ProcessEnv, detached: true, shell: false, stdio: ["ignore", "pipe", "pipe"] });
    let stdout = "", stderr = "", timedOut = false, finished = false;
    const outDec = new StringDecoder("utf8"), errDec = new StringDecoder("utf8");
    c.stdout!.on("data", (d) => { if (stdout.length < MAX_OUT) stdout += outDec.write(d); });
    c.stderr!.on("data", (d) => { if (stderr.length < MAX_OUT) stderr += errDec.write(d); });
    const killGroup = () => {
      if (c.pid === undefined) return;
      try { process.kill(-c.pid, "SIGKILL"); } catch { try { c.kill("SIGKILL"); } catch { } }
    };
    const reaped = async () => {
      if (c.pid === undefined) return;
      for (const end = Date.now() + REAP_WAIT_MS; groupAlive(c.pid) && Date.now() < end;) await Bun.sleep(20);
    };
    if (c.pid !== undefined) {
      try { o.onSpawn?.(c.pid); } catch (e) {
        c.on("error", () => { });
        c.stdout!.destroy(); c.stderr!.destroy();
        killGroup();
        void reaped().then(() => fail(e));
        return;
      }
    }
    let grace: ReturnType<typeof setTimeout> | undefined;
    const timer = setTimeout(() => { timedOut = true; killGroup(); }, o.timeoutMs);
    const finish = (rc: number | null) => {
      if (finished) return;
      finished = true;
      clearTimeout(timer); clearTimeout(grace);
      killGroup();
      c.stdout!.destroy(); c.stderr!.destroy();
      void reaped().then(() => done({ rc, stdout: stdout + outDec.end(), stderr: stderr + errDec.end(), timedOut }));
    };
    c.on("error", (e) => { stderr += String(e.message); finish(null); });
    c.on("close", (code) => finish(timedOut ? null : code));
    c.on("exit", (code) => { grace = setTimeout(() => finish(timedOut ? null : code), timedOut ? 0 : CLOSE_GRACE_MS); });
  });
}
