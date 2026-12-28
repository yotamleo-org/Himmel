#!/usr/bin/env bash
# verify: fix
# evidence: the statechart signal test's scan for a drawn chart answers not yet when a draft folder vanishes during it, and the model check wrapper's pinned sum matches the statechart tree that holds the test.
# mutate: scripts/handover/chief-kit/model-check-report.sh:101
# not-shown: the statechart command, TLC and Java (the scan is taken from the test file and run alone against a folder read that fails once), the model check wrapper itself, the other repaired waits, and any host other than Linux (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout."
src="marketplace/plugins/pstack/skills/statechart/scripts/test/cli.test.ts"
[ -f "$src" ] || fail "cli.test.ts is absent."
command -v node >/dev/null 2>&1 || fail "node is missing."

w="$(mktemp -d "${TMPDIR:?}/ev-scan.XXXXXX")" || fail "no scratch folder." # prim-ok: standalone driver in sandbox
trap 'rm -rf "$w"' EXIT

scan="$(sed -n '/^        reached: (parent) => {$/,/^        },$/{p;/^        },$/q;}' "$src" | sed '1d;$d')"
[ -n "$scan" ] || fail "the test has no scan for the chart."

{
    cat <<'TS'
import path from "node:path";
const fs = {
  readdirSync: (_parent: string, _options: object): string[] => {
    throw Object.assign(new Error("a draft folder vanished"), { code: "ENOENT" });
  },
  statSync: (_file: string, _options: object): { size: number } | undefined => undefined,
};
const reached = (parent: string) => {
TS
    printf '%s\n' "$scan"
    cat <<'TS'
};
try {
  const got = reached("parent");
  console.log(`2. The scan answered ${got}.`);
  process.exitCode = got === false ? 0 : 1;
} catch (error) {
  console.log(`2. The scan threw: ${(error as NodeJS.ErrnoException).code ?? "error"}.`);
  process.exitCode = 1;
}
TS
} > "$w/run.ts"

echo "1. A draft folder vanishes while the test scans for the chart."
timeout 30 node "$w/run.ts" || fail "the scan did not answer not yet."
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
