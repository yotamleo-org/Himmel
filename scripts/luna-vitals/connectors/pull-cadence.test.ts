/**
 * pull-cadence.sh with the real pull replaced through PULL_CMD: no network, no
 * connector, and a home folder and alert sender of its own.
 */
import { test, expect } from 'bun:test';
import { mkdtempSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';

const SCRIPT = join(import.meta.dir, 'pull-cadence.sh');
const BASH = Bun.which('bash') ?? 'bash';
const twoDaysAgo = () => new Date(Date.now() - 2 * 86400000).toISOString().slice(0, 10);

async function run(rc: number, to: string | undefined, ownDir: boolean) {
  const home = mkdtempSync(join(tmpdir(), 'pull-cadence-home-')).replace(/\\/g, '/');
  const env: Record<string, string | undefined> = {
    ...process.env,
    PULL_CMD: `exit ${rc}`,
    HOME: home,
    HIMMEL_FLOW_RUNS_LEDGER: join(home, 'flow-runs.jsonl'),
    CADENCE_ALERT_SEND_CMD: 'true',
    CADENCE_ALERT_FILE: join(home, 'alerts.log'),
    CADENCE_ALERT_DEDUPE_DIR: join(home, 'alert-sent'),
    CADENCE_ALERT_STREAK_DIR: join(home, 'alert-streak'),
    CADENCE_ALERT_SEND_FAILED_MARK: join(home, 'alert-send-failed'),
    FROM: to && '2024-01-01',
    TO: to,
    LUNA_VITALS_ARTIFACT_DIR: ownDir ? `${home}/own` : undefined,
  };
  for (const name of Object.keys(env)) if (env[name] === undefined) delete env[name];
  const proc = Bun.spawn([BASH, SCRIPT], { env, stdout: 'pipe', stderr: 'pipe' });
  const [code, stdout, stderr] = await Promise.all([
    proc.exited,
    new Response(proc.stdout).text(),
    new Response(proc.stderr).text(),
  ]);
  return { code, stdout, stderr, dir: ownDir ? `${home}/own` : `${home}/.claude/gh-vitals` };
}

test("law: the exit code is the pull's, success names exactly the dated artifact, and only a consent failure asks to re-consent", async () => {
  for (const rc of [0, 1, 74, 75, 76, 127]) {
    for (const to of [undefined, '2026-06-29', '2024-02-29']) {
      for (const ownDir of [true, false]) {
        const before = twoDaysAgo();
        const got = await run(rc, to, ownDir);
        const label = `rc=${rc} TO=${to} ownDir=${ownDir}`;
        const dates = to ? [to] : [before, twoDaysAgo()];
        expect(got.code, label).toBe(rc);
        expect(rc === 0 ? dates.map((d) => `${got.dir}/gh-${d}.json\n`) : [''], label).toContain(got.stdout);
        expect(/re-consent/i.test(got.stderr), label).toBe(rc === 75);
        expect(got.stderr.includes('auth-url'), label).toBe(rc === 75);
      }
    }
  }
}, 120_000);
