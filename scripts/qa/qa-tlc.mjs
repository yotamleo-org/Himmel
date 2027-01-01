import { copyFileSync, existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { cleanEnv, fail, runBounded, sha256 } from './qa-lib.mjs';
import { resolveInput } from './qa-registry.mjs';

const WITNESS_EXIT = new Set([11, 12, 13]);
const infra = (kind, detail) => ({ status: 'infra', infra: kind, detail });

export function classifyTlc({ exit, timedOut, error, logLimitHit, output }) {
  if (error) return infra('tlc-error', `java did not start (${error})`);
  if (logLimitHit) return infra('tlc-error', 'TLC hit the log limit');
  if (timedOut) return infra('tlc-timeout', 'TLC ran out of time');
  if (exit !== 0 && /java\.lang\.OutOfMemoryError|Java ran out of memory|insufficient memory for the Java Runtime/.test(output)) return infra('tlc-error', 'TLC ran out of memory');
  const violated = [...output.matchAll(/(?:Invariant|[Pp]roperty) (\S+) (?:is|was) violated/g)].map((m) => m[1]);
  const states = output.match(/([0-9,]+) distinct states found/g)?.pop()?.split(' ')[0].replaceAll(',', '') ?? null;
  if (WITNESS_EXIT.has(exit)) {
    if (violated.length === 0 && exit !== 11 && !/Temporal properties were violated/.test(output)) return infra('tlc-error', `TLC exit ${exit} without a named rule`);
    return { status: 'witness', rules: violated.length > 0 ? violated : [exit === 11 ? 'Deadlock' : 'TemporalProperty'], states };
  }
  if (exit === 0 && /No error has been found/.test(output)) return { status: 'holds', rules: [], states };
  return infra(exit === 0 ? 'tlc-incomplete' : 'tlc-error', `TLC exit ${exit}`);
}

export async function toolchain(limits, work, env = process.env) {
  const java = env.JAVA || 'java';
  const probe = await runBounded([java, '-version'], { cwd: work, env: cleanEnv(), timeoutS: 20, log: join(work, 'java-version.log') });
  if (probe.exit !== 0) return infra('java-absent', `${java} does not run`);
  const jar = env.TLA2TOOLS || join(env.HOME || homedir(), '.local/share/himmel/statechart', limits.version, 'tla2tools.jar');
  if (!existsSync(jar)) return infra('jar-absent', 'no tla2tools.jar; run scripts/machine-setup/setup-statechart.sh --install');
  const bytes = readFileSync(jar);
  if (sha256(bytes) !== limits.sha256) return infra('jar-mismatch', `tla2tools.jar is not the pinned ${limits.version}`);
  const copy = join(work, 'tla2tools.jar');
  writeFileSync(copy, bytes, { mode: 0o600 });
  return { status: 'ready', java, jar: copy };
}

export function modelInputs(model, bucket, root) {
  const files = {};
  for (const [pattern, want] of Object.entries(model.sha256)) {
    const path = resolveInput(pattern, bucket, root);
    if (path === null) return { ...infra('model-absent', `${pattern} is not on this machine`), file: pattern };
    if (sha256(readFileSync(path)) !== want) return { ...infra('model-mismatch', `${pattern} is not the registered version`), file: pattern };
    files[pattern] = path;
  }
  return { status: 'ready', files };
}

export async function runTlc({ tools, limits, spec, config, flags = [], dir, deadline }) {
  mkdirSync(join(dir, 'tmp'), { recursive: true, mode: 0o700 });
  for (const f of readdirSync(dirname(spec)).filter((n) => n.endsWith('.tla'))) copyFileSync(join(dirname(spec), f), join(dir, f));
  copyFileSync(config, join(dir, 'run.cfg'));
  const left = Math.floor((deadline - Date.now()) / 1000);
  if (left <= 0) return { ...infra('tlc-timeout', 'the total TLC budget ran out'), log: null, started: false };
  const log = join(dir, 'tlc.log');
  const cmd = [tools.java, `-Djava.io.tmpdir=${join(dir, 'tmp')}`, `-Xmx${limits.heap_mb}m`, `-XX:ActiveProcessorCount=${limits.processors}`, '-cp', tools.jar, 'tlc2.TLC',
    '-workers', String(limits.workers), '-metadir', join(dir, 'meta'), '-config', 'run.cfg', ...flags, basename(spec)];
  const r = await runBounded(cmd, { cwd: dir, env: cleanEnv(), timeoutS: Math.min(limits.jvm_timeout_s, left), log });
  return { ...classifyTlc(r), log, started: !r.error && (!r.timedOut || /^Starting\.\.\. /m.test(r.output)) };
}

export async function checkModel({ model, bucket, root, tools, limits, dir, until = Infinity }) {
  if (tools.status !== 'ready') return { ...tools, controls: [], started: false };
  const inputs = modelInputs(model, bucket, root);
  if (inputs.status !== 'ready') return { ...inputs, controls: [], started: false };
  const deadline = Math.min(Date.now() + limits.total_timeout_s * 1000, until);
  const at = (p) => inputs.files[p] ?? fail(`${model.id}: ${p} has no registered sha256`);
  const main = await runTlc({ tools, limits, spec: at(model.spec), config: at(model.config), flags: model.flags, dir: join(dir, 'main'), deadline });
  const controls = [];
  for (const [i, c] of model.controls.entries()) {
    controls.push(await runTlc({ tools, limits, spec: at(c.spec), config: at(c.config), dir: join(dir, `control-${i + 1}`), deadline }));
  }
  return { ...main, controls, started: main.started && controls.every((c) => c.started) };
}
