import { execFileSync } from 'node:child_process';
import { existsSync, readdirSync, rmSync, statSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const pkg = dirname(fileURLToPath(import.meta.url));

const sources = (): string[] =>
  (readdirSync(join(pkg, 'src'), { recursive: true }) as string[])
    .filter((f) => f.endsWith('.ts') && !f.endsWith('.test.ts'));

const srcNewest = (files: string[]): number =>
  Math.max(statSync(join(pkg, 'tsconfig.json')).mtimeMs, ...files.map((f) => statSync(join(pkg, 'src', f)).mtimeMs));

const current = (): boolean => {
  const files = sources();
  const newest = srcNewest(files);
  return files.every((f) => {
    const out = join(pkg, 'dist', f.replace(/\.ts$/, '.js'));
    return existsSync(out) && statSync(out).mtimeMs >= newest;
  });
};

const scratchRunDir = (): string => {
  const lib = join(pkg, '..', 'lib', 'himmel-tmp.sh');
  try {
    return execFileSync('bash', ['-c', '. "$1" && himmel_tmp_mkdir run', '_', lib],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], timeout: 30_000 }).trim();
  } catch (e) {
    throw new Error(`jira vitest: no usable disk temp root for the test scratch (${(e as Error).message})`);
  }
};

const inheritedScratch = (): string | undefined => {
  const t = process.env.TMPDIR;
  return t && /\/himmel_tmp\/(run|session)\.[^/]+/.test(t) && existsSync(t) ? t : undefined;
};

export default function setup(): () => void {
  if (inheritedScratch()) {
    buildDist();
    return () => {};
  }
  const run = scratchRunDir();
  if (!run) throw new Error('jira vitest: himmel_tmp_mkdir printed no run dir');
  process.env.TMPDIR = run;
  process.env.HIMMEL_TMP_ROOT = run;
  const teardown = (): void => rmSync(run, { recursive: true, force: true });
  buildDist();
  return teardown;
}

function buildDist(): void {
  if (current()) return;
  try {
    execFileSync(process.execPath, [join(pkg, 'node_modules', 'typescript', 'bin', 'tsc'), '-p', pkg, '--noEmitOnError'],
      { cwd: pkg, stdio: 'pipe', timeout: 120_000 });
  } catch (e) {
    const err = e as { stdout?: Buffer; stderr?: Buffer; message: string };
    throw new Error(`jira vitest: dist/ is missing or older than src/, and tsc failed:\n${err.stdout?.toString() ?? ''}${err.stderr?.toString() ?? ''}${err.message}`);
  }
}
