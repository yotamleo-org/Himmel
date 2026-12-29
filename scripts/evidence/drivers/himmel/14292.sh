#!/usr/bin/env bash
# verify: fix
# evidence: on a scratch state database two made-up audits are copied in; after one is taken out of work-import.json and a key out of the other, the importer closes those rows with a reason and the model of the Status page, run by Bun (https://bun.com/docs/runtime), no longer holds them; while a named audit cannot be read, or the settings hold no list of audits, no row of an audit is closed
# tools: bun
# mutate: scripts/state/import-work.mjs::read.push('piece:'
# not-shown: the live audits and the cadence that copies them; the section in a browser (the Playwright suite, https://playwright.dev, drives that); the secret scan needs gitleaks on the machine (https://github.com/gitleaks/gitleaks)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
command -v gitleaks >/dev/null 2>&1 || { echo "setup: no gitleaks"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || { echo "setup: no scratch directory"; exit 2; }
a=2030-01-01-made-up-old
b=2030-02-02-made-up-new
mkdir "$w/home" "$w/lists" "$w/lists/$a" "$w/lists/$b" || { echo "setup: no scratch directories"; exit 2; }

at() { HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state" node "$@"; }
audit() {
    printf 'key\twhat\tword\tworth\n'
    for k in "$@"; do printf '%s\tPiece %s\tOPEN\t3\n' "$k" "$k"; done
}
names() { printf '{"audits":[%s]}\n' "$1" >"$w/lists/work-import.json"; }
js="$(cat <<'JS'
const { readDbFacts } = await import(`${process.env.UI}/status-db.ts`), { workOf } = await import(`${process.env.UI}/status-work.ts`);
const audit = workOf(readDbFacts(process.env).rows, [], (s) => s, Date.now())?.audit;
console.log(audit ? `${audit.pieces.map((p) => p.id.replace(/^\d{4}-\d\d-\d\d-made-up-/, "")).sort().join(" ")}, missing ${audit.missing}` : "no audit section");
JS
)"
page() { HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state" UI="$PWD/scripts/config-ui" bun -e "$js" 2>&1; }
step() {
    local out rc seen
    echo "$1"
    out="$(at scripts/state/import-work.mjs "$w/lists" 2>&1)"; rc=$?
    printf '  %s\n' "${out//"$w"/<scratch>}"
    [ "$rc" = "$2" ] || fail "the import ended with $rc, not $2"
    seen="$(page)"
    echo "  the page holds: $seen"
    [ "$seen" = "$3" ] || fail "the page should hold: $3"
}

audit K1 K2 >"$w/lists/$a/all.tsv"
audit N1 N2 >"$w/lists/$b/all.tsv"
at scripts/state/himmel-state.mjs enable >/dev/null 2>&1 || { echo "setup: no scratch database"; exit 2; }

names "\"$a/all.tsv\",\"$b/all.tsv\""
step "both audits are named" 0 "new#N1 new#N2 old#K1 old#K2, missing 0"
names "\"$a/all.tsv\",\"$b/all.tsv\",\"gone/all.tsv\""
step "a named audit cannot be read" 1 "new#N1 new#N2 old#K1 old#K2, missing 0"
printf '{}\n' >"$w/lists/work-import.json"
step "the settings are empty" 1 "new#N1 new#N2 old#K1 old#K2, missing 0"
names "\"$b/all.tsv\""
audit N1 >"$w/lists/$b/all.tsv"
step "the old audit is taken out and the new one loses a key" 0 "new#N1, missing 0"
names ''
step "the list of audits is empty" 0 "no audit section"
names "\"$a/all.tsv\""
step "the old audit is named again" 0 "old#K1 old#K2, missing 0"
echo "EVIDENCE-CLAIM holds"
