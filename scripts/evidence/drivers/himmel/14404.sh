#!/usr/bin/env bash
# verify: fix
# evidence: the statechart signal test's scan for a drawn chart answers not yet when a draft folder vanishes during it, and the vendored file list records the sum of that test.
# mutate: marketplace/plugins/pstack/vendor-hashes.json::"vendored": "0de94616a505
# not-shown: the statechart command, TLC and Java (the scan is taken from the test file and run alone against a folder read that fails once), the model check wrapper, the other repaired waits, and any host other than Linux (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout."
src="marketplace/plugins/pstack/skills/statechart/scripts/test/cli.test.ts"
[ -f "$src" ] || fail "cli.test.ts is absent."
command -v node >/dev/null 2>&1 || fail "node is missing."

command -v sha256sum >/dev/null 2>&1 || fail "sha256sum is missing."
pin="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["files"]["skills/statechart/scripts/test/cli.test.ts"].get("vendored", ""))' marketplace/plugins/pstack/vendor-hashes.json)" || fail "cannot read the vendored file list."
[ -n "$pin" ] || fail "the vendored file list records no sum for the test."
tree="$(sha256sum "$src")" || fail "cannot sum the test."
[ "${tree%% *}" = "$pin" ] || fail "the vendored file list records another sum for the test."
echo "The vendored file list records the sum of the test as it is."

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
  console.log(`The scan answered ${got}.`);
  process.exitCode = got === false ? 0 : 1;
} catch (error) {
  console.log(`The scan threw: ${(error as NodeJS.ErrnoException).code ?? "error"}.`);
  process.exitCode = 1;
}
TS
} > "$w/run.ts"

echo "A draft folder vanishes while the test scans for the chart."
timeout 30 node "$w/run.ts" || fail "the scan did not answer not yet."
echo "EVIDENCE-CLAIM holds"
