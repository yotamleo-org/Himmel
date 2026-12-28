#!/usr/bin/env bash
# verify: fix
# evidence: the statechart signal test's wait gets the stand-in program's process number when the number is written one second late, and the model check wrapper's pinned sum matches the statechart tree that holds the test.
# mutate: scripts/handover/chief-kit/model-check-report.sh:101
# not-shown: the statechart command, TLC and Java (the wait and the stand-in program are taken from the test file and run alone), the other repaired waits, and any host other than Linux (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout."
src="marketplace/plugins/pstack/skills/statechart/scripts/test/cli.test.ts"
[ -f "$src" ] || fail "cli.test.ts is absent."
command -v node >/dev/null 2>&1 || fail "node is missing."

w="$(mktemp -d "${TMPDIR:?}/ev-pid.XXXXXX")" || fail "no scratch folder." # prim-ok: standalone driver in sandbox
trap 'rm -rf "$w"' EXIT

helper="$(sed -n '/^function sleepyJava(/,/^}/p' "$src" | sed 's/(fakes: string)/(fakes)/')"
[ -n "$helper" ] || fail "the test has no sleepyJava."
wait_lines="$(sed -n '/const child = startCommand(path.join(corpus, "DieHard")/,/child.kill("SIGKILL")/{p;/child.kill("SIGKILL")/q;}' "$src" | sed '1d;$d' | grep -v 'const exited')"
IFS= read -r write <<'JS'
fs.writeFileSync(${JSON.stringify(pidFile)}, String(process.pid));\n
JS
IFS= read -r late <<'JS'
fs.writeFileSync(${JSON.stringify(pidFile)}, "");\nsetTimeout(() => fs.writeFileSync(${JSON.stringify(pidFile)}, String(process.pid)), 1000);\n
JS
case "$helper" in *"$write"*) ;; *) fail "the stand-in no longer writes its number the way this script delays." ;; esac
helper="${helper/"$write"/"$late"}"

{
    cat <<'JS'
import fs from "node:fs";
import path from "node:path";
import { spawn } from "node:child_process";
import { setTimeout as sleep } from "node:timers/promises";
const read = (file) => fs.readFileSync(file, "utf8");
JS
    printf '%s\n' "$helper"
    cat <<'JS'
const { java, pidFile } = sleepyJava(process.argv[2]);
const child = spawn(process.execPath, [java], { stdio: "ignore" });
try {
JS
    printf '%s\n' "$wait_lines"
    cat <<'JS'
  const got = Number(read(pidFile));
  console.log(got === child.pid ? "2. The wait ended with the number of the running stand-in." : `2. The wait ended with ${got}, not the number of the running stand-in.`);
  process.exitCode = got === child.pid ? 0 : 1;
} catch (error) {
  console.log(`2. The number could not be read: ${error.code ?? error.message}.`);
  process.exitCode = 1;
} finally {
  child.kill("SIGKILL");
}
JS
} > "$w/run.mjs"

echo "1. The stand-in creates its number file empty and writes the number one second later."
mkdir "$w/fakes" || fail "cannot build the scratch folder."
timeout 30 node "$w/run.mjs" "$w/fakes" || fail "the test's wait did not get the process number."
wrap="scripts/handover/chief-kit/model-check-report.sh"
pin="$(sed -n '/skills\/statechart\/scripts\/statechart)$/{n;s/^ *approved_tree=\([0-9a-f]*\) ;;$/\1/p;}' "$wrap")"
[ -n "$pin" ] || fail "the model check wrapper names no sum for the statechart tree."
tree="$(python3 -I - marketplace/plugins/pstack/skills/statechart/scripts <<'PY'
import hashlib, pathlib, sys
root = pathlib.Path(sys.argv[1])
h = hashlib.sha256()
for p in sorted(root.rglob('*')):
    if p.is_file():
        h.update(p.relative_to(root).as_posix().encode() + b'\0')
        h.update(hashlib.sha256(p.read_bytes()).digest())
print(h.hexdigest())
PY
)" || fail "cannot sum the statechart tree."
[ "$tree" = "$pin" ] || fail "the model check wrapper's sum does not match the statechart tree."
echo "3. The model check wrapper's sum matches the statechart tree."
echo "EVIDENCE-CLAIM holds"
