import { afterAll, beforeEach, vi } from 'vitest';
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync, writeSync } from 'node:fs';
import { tmpdir, userInfo } from 'node:os';
import { join } from 'node:path';
import { recordLiveConfigDir } from './live/project-guard.js';

if (!process.versions.bun) {
  beforeEach(({ onTestFailed }) => {
    onTestFailed(({ task }) => {
      for (const e of task.result?.errors ?? []) writeSync(2, `\nFAILED NOW ${task.fullTestName}\n${e.stack ?? e.message}\n`);
    });
  });
}

const madeRoots: string[] = [];
const mkRoot = (prefix: string): string => {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  madeRoots.push(dir);
  return dir;
};
afterAll(() => {
  for (const dir of madeRoots) rmSync(dir, { recursive: true, force: true });
});

const liveConfigDir = recordLiveConfigDir(process.env, userInfo().homedir);
if (liveConfigDir) process.env.JIRA_LIVE_CONFIG_DIR = liveConfigDir;

process.env.HOME = mkRoot('jira-test-home-');
delete process.env.JIRA_SECTOR_FIELD;

delete process.env.HIMMEL_JIRA_LIVE_TEST;

process.env.HIMMEL_RELEASE_STATE_DIR = mkRoot('jira-test-release-');
process.env.HIMMEL_ADMISSIONS_LEDGER = join(mkRoot('jira-test-admissions-'), 'admissions-ledger.jsonl');

process.env.HIMMEL_CONFIG_DIR = mkRoot('jira-test-conf-');
process.env.HANDOVER_DIR = mkRoot('jira-test-handover-');
process.env.BRIDGE_ROOT = mkRoot('jira-test-bridge-');

const readinessStub = join(mkRoot('jira-test-readiness-'), 'next-dispatchable.sh');
writeFileSync(readinessStub, 'exit 0\n');
process.env.JIRA_READINESS_CHECK = readinessStub;
delete process.env.JIRA_READINESS_TIMEOUT_MS;
delete process.env.HIMMEL_JIRA_MIRROR;

process.env.HIMMEL_SECRETS_KEYRING = "off";
if (process.env.JIRA_LIVE_TEST !== '1') process.env.JIRA_TEST_NO_INSTALL_ENV = '1';

if (!process.versions.bun) {
  const procRoot = mkRoot('jira-test-proc-');
  const uid = process.getuid?.() ?? 0;
  const status = (ppid: number, nspid: number, u: number) => `Name:\tx\nPPid:\t${ppid}\nUid:\t${u}\t${u}\t${u}\t${u}\nNSpid:\t${nspid}\n`;
  for (const [pid, ppid, u] of [[300, 200, uid], [200, 1, uid], [1, 0, 0]] as const) {
    mkdirSync(join(procRoot, String(pid), 'ns'), { recursive: true });
    writeFileSync(join(procRoot, String(pid), 'status'), status(ppid, pid, u));
    if (pid !== 1) writeFileSync(join(procRoot, String(pid), 'environ'), 'PATH=/usr/bin\0');
  }
  writeFileSync(join(procRoot, '300', 'cmdline'), 'node\0vitest\0');
  symlinkSync('pid:[4026531836]', join(procRoot, '300', 'ns', 'pid'));
  symlinkSync('user:[4026531837]', join(procRoot, '300', 'ns', 'user'));
  symlinkSync('300', join(procRoot, 'self'));
  const hostNsPath = join(procRoot, 'host-ns');
  writeFileSync(hostNsPath, 'pid:[4026531836] user:[4026531837]\n');
  vi.doMock('./src/release/fence-ancestry.js', async (orig) => {
    const m = await orig<typeof import('./src/release/fence-ancestry.js')>();
    const walk: typeof m.walk = (o = {}) => {
      const base: typeof o = o.procRoot === undefined && o.hostNsPath === undefined ? { ...o, procRoot, hostNsPath, platform: 'linux' } : o;
      return m.walk({ ...base, execArgv: base.execArgv ?? [], env: base.env ?? {} });
    };
    const ancestorValue: typeof m.ancestorValue = (name, o = {}) => (name === 'CLAUDECODE' && o.procRoot === undefined ? null : m.ancestorValue(name, o));
    return { ...m, walk, ancestorValue };
  });
}
