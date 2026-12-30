#!/usr/bin/env bash
# evidence: replaying a change that carries node_modules as a link, on a computer without the sandbox, installs the packages and leaves the folder behind the link as it was
# verify: fix
# mutate: scripts/qa/qa-replay-side.mjs::rmSync(join(dir, 'node_modules')
# not-shown: the replay inside bwrap (https://github.com/containers/bubblewrap), a TLC run, and packages fetched from a registry
set -u

setup() { echo "setup: $1"; exit 2; }
ROOT="$(cd "${EVIDENCE_REPO:-$PWD}" && pwd -P)" || setup "no tree under test"
command -v node >/dev/null 2>&1 || setup "no node"
command -v npm >/dev/null 2>&1 || setup "no npm"
work="$(mktemp -d "${TMPDIR:?}/ev-14201.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
work="$(cd "$work" && pwd -P)" || setup "no scratch directory"
mkdir -p "$work/no-sandbox" "$work/repo" "$work/target" "$work/run" || setup "no folders"
printf '#!/bin/sh\nexit 1\n' > "$work/no-sandbox/bwrap" || setup "no stand-in bwrap"
chmod +x "$work/no-sandbox/bwrap" || setup "no stand-in bwrap"
echo mine > "$work/target/keep" || setup "no file behind the link"
ln -s "$work/target" "$work/repo/node_modules" || setup "no link"
snapshot() { (cd "$work/target" && find . | LC_ALL=C sort && find . -type f -exec cksum {} + | LC_ALL=C sort); }
before="$(snapshot)" || setup "cannot read the folder behind the link"

cat > "$work/replay.mjs" <<'JS'
import { join } from 'node:path';
const [root, work] = process.argv.slice(2);
const { put, repoWith } = await import(join(root, 'scripts/qa/qa-fixtures.mjs'));
const { replayer } = await import(join(root, 'scripts/qa/qa-replay-side.mjs'));
const dependencies = { dep: 'file:dep' };
const lock = { name: 'x', version: '1.0.0', lockfileVersion: 3, packages: { '': { name: 'x', version: '1.0.0', dependencies }, dep: { version: '1.0.0' }, 'node_modules/dep': { resolved: 'dep', link: true } } };
const repo = join(work, 'repo');
put(repo, 'dep/package.json', '{"name":"dep","version":"1.0.0"}');
const [head] = repoWith(repo, [{ 'package.json': JSON.stringify({ name: 'x', version: '1.0.0', dependencies }), 'package-lock.json': JSON.stringify(lock) }]);
const replay = replayer({ repo, base: null, head, work: join(work, 'run'), settings: { breach: '^FAIL', timeout_s: 60 } });
const [step] = await replay({ replay: [{ cmd: ['test', '-e', 'node_modules/dep/package.json'], npm: true }] });
console.log(`replay: ${step.outcome}, ${step.runs[0]?.boxed === false ? 'without' : 'not without'} the sandbox`);
JS
out="$(PATH="$work/no-sandbox:$PATH" HIMMEL_SUITE_SEMAPHORE_DIR="$work/slots" node "$work/replay.mjs" "$ROOT" "$work")" || setup "the replay did not finish"
echo "$out"
behind=changed
[ "$(snapshot)" = "$before" ] && behind=same
echo "the folder behind the link: $behind"

no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ "$behind" = same ] || no "the replay changed the folder behind the link"
[ "$out" = 'replay: pass, without the sandbox' ] || no "the packages were not installed and replayed without the sandbox"
echo "EVIDENCE-CLAIM holds"
