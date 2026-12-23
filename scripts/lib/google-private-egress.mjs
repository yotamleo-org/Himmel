import { spawnSync } from 'node:child_process';
import { appendFileSync, closeSync, constants, fstatSync, openSync } from 'node:fs';
import { hostname } from 'node:os';
import { isAbsolute, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { evaluateOnStation, loadMatrix, stationHome } from '../guardrails/egress-matrix-eval.mjs';

export const DEFAULT_BASE_URL = 'https://generativelanguage.googleapis.com/v1beta';
const classifier = fileURLToPath(new URL('../handover/chief-kit/salus_marked.py', import.meta.url));
const CLASSIFIER_TIMEOUT_MS = 10000;

export function stationEgressEnv(env, baseUrl, refuse, passwdHome) {
  const home = stationHome(env, baseUrl, passwdHome);
  if (!home || !isAbsolute(home) || home.includes('\0')) refuse('egress: invalid station home');
  return { ...env, HOME: home };
}

export function admitPrivate({ corpora, provider, purpose, account, bytes, items, jobId, baseUrl, inputDirs, env, passwdHome, refuse }) {
  const stationEnv = stationEgressEnv(env, baseUrl, refuse, passwdHome);
  const classifierEnv = { ...stationEnv };
  delete classifierEnv.CLAUDE_GLM_CONFIG_DIR;
  const marked = spawnSync('python3', ['-I', classifier, 'salus', ...inputDirs], {
    env: classifierEnv, stdio: 'ignore', timeout: CLASSIFIER_TIMEOUT_MS, killSignal: 'SIGKILL',
  });
  if (marked.status === 0 && !corpora.includes('salus')) refuse('egress: marked input requires --corpus salus');
  if (marked.status !== 0 && marked.status !== 10) refuse('egress: marked-input classifier failed');
  if (purpose !== 'inference') refuse('egress: Gemini senders require purpose inference');
  if (corpora.includes('voice-audio')) refuse('egress: Gemini text senders refuse corpus voice-audio');

  let matrix;
  try { matrix = loadMatrix(); } catch { refuse('egress: matrix is unreadable'); }
  let log = false;
  for (const corpus of corpora) {
    if (!Object.hasOwn(matrix.corpora, corpus)) refuse(`egress: unknown corpus ${corpus}`);
    const { verdict, note } = evaluateOnStation(matrix, corpus, provider, purpose, stationEnv.HOME);
    if (verdict === 'allow+log') log = true;
    else if (verdict !== 'allow') refuse(`egress denied: ${corpus} x ${provider} x ${purpose} is ${verdict}${note ? ` (${note})` : ''}`);
  }
  if (!log) return;
  if (baseUrl !== DEFAULT_BASE_URL && stationHome(env, baseUrl, null) === null) {
    refuse('egress: base URL for private sends must be the built-in Google endpoint or the loopback test seam');
  }

  const entry = {
    v: 1, ts: new Date().toISOString(), host: hostname(), source: 'google-private-egress', kind: 'attempt',
    corpora, provider, purpose, account, bytes, items, job_id: jobId,
  };
  try {
    const file = join(stationEnv.HOME, '.himmel', 'google-private-egress.jsonl');
    const fd = openSync(file, constants.O_WRONLY | constants.O_APPEND | constants.O_CREAT | constants.O_NOFOLLOW | constants.O_NONBLOCK, 0o600);
    try {
      const st = fstatSync(fd);
      if (!st.isFile()) throw new Error('audit ledger is not a regular file');
      if ((st.mode & 0o077) !== 0 || st.uid !== process.getuid()) throw new Error('audit ledger is open to other users');
      appendFileSync(fd, `${JSON.stringify(entry)}\n`);
    } finally {
      closeSync(fd);
    }
  } catch {
    refuse('egress: cannot append the Google private egress ledger');
  }
}
