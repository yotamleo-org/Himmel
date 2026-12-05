#!/usr/bin/env bash
# test-checks-batch2.sh — the second batch of check scripts under scripts/proof/checks: the file
# contract of each and one fixture run of each per outcome.
# Exit: 0 = all pass, 1 = a case failed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REAL="$(cd "$HERE/../.." && pwd)"
SRC="$HERE/checks"
FAILED=0
check() {
    if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (want '$2', got '$3')"; FAILED=$((FAILED + 1)); fi
}

# shellcheck source=../lib/git-clean.sh
. "$REAL/scripts/lib/git-clean.sh"
git_env_scrub
# shellcheck source=../lib/timeout-bin.sh
. "$REAL/scripts/lib/timeout-bin.sh"
[ -n "$_TIMEOUT_BIN" ] || { echo "SKIP no GNU timeout: the runner runs no check without one"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP no jq"; exit 0; }

W="$(mktemp -d -t proof-checks.XXXXXX)" || exit 1
W="$(cd "$W" && pwd -P)" || exit 1
trap 'rm -rf "$W"' EXIT
unset HANDOVER_DIR USER_SLUG HIMMEL_BUCKET_DIR HIMMEL_PROOF_STATE_DIR

shopt -s nullglob
FILES=("$SRC"/*/*.sh)
[ "${#FILES[@]}" -gt 0 ] || { echo "FAIL scripts/proof/checks holds a check"; exit 1; }

for f in "${FILES[@]}"; do
    name="$(basename "$(dirname "$f")")/$(basename "$f")"
    check "$name is named for a project and a number" 1 "$(printf '%s\n' "$name" | grep -c -E '^[a-z][a-z0-9]*/[0-9]+\.sh$')"
    check "$name opens with the env bash line" '#!/usr/bin/env bash' "$(sed -n 1p "$f")"
    check "$name has one expires day" 1 "$(grep -c -E '^# expires: [0-9]{4}-[0-9]{2}-[0-9]{2}$' "$f")"
    check "$name needs the station" 1 "$(grep -c -E '^# needs: station$' "$f")"
    check "$name parses" 0 "$(bash -n "$f" >/dev/null 2>&1; echo $?)"
    check "$name names no ticket key" 0 "$(grep -c -E '[A-Z][A-Z0-9]+-[0-9]+' "$f")"
    check "$name has no tmp literal" 0 "$(grep -c -F -- "$(printf '/%s' tmp)" "$f")"
    check "$name starts no Claude session" 0 "$(grep -c -E '(^|[^a-z])claude( |$)' "$f")"
done

one() { if [ -f "$SRC/himmel/$1.sh" ]; then printf '%s' "$SRC/himmel/$1.sh"; fi; }
key_of() { printf '%s-%s' "$(basename "$(dirname "$1")" | tr '[:lower:]' '[:upper:]')" "$(basename "$1" .sh)"; }
JQDIR="$(dirname "$(command -v jq)")"
PATHX="$JQDIR:/usr/bin:/bin"

run_check() {
    local f="$1" cwd="$2" home="$3" bucket="$4" path="$5" tmp
    tmp="$(mktemp -d "$W/run.XXXXXX")" || return 99
    (cd "$cwd" && env -i PATH="$path" HOME="$home" LANG=C TMPDIR="$tmp" PROOF_BUCKET="$bucket" \
        "$_TIMEOUT_BIN" -k 5 60 bash "$f" < /dev/null > "$W/out" 2>&1)
}
rc_of() { run_check "$@"; echo "$?"; }
out_has() { grep -c -F -- "$1" "$W/out"; }

F="$(one 7971)"
if [ -n "$F" ]; then
    FH="$W/h71"; FB="$W/b71"; FC="$W/c71"
    mkdir -p "$FH" "$FB" "$FC/scripts"
    put_doctor() {
        printf '#!/usr/bin/env bash\ncat "%s"\nexit %s\n' "$FH/rows.json" "${2:-0}" > "$FC/scripts/himmel-doctor.sh"
        printf '%s' "$1" > "$FH/rows.json"
    }
    OKROW='{"sev":"OK","id":"C40-qmd-vec","msg":"qmd vector search served a probe query in 6s","remedy":"","scope":"shared"}'
    put_doctor "$OKROW"
    check "doctor C40: an OK row alone passes" 0 "$(rc_of "$F" "$FC" "$FH" "$FB" "$PATHX")"
    check "doctor C40: the evidence says no pending row" 1 "$(out_has 'no pending embedding row')"
    put_doctor "$(printf '%s\n' "$OKROW"; printf '%s\n' '{"sev":"INFO","id":"C40-qmd-vec","msg":"12 documents are not yet embedded","remedy":"qmd embed"}')"
    check "doctor C40: a few pending documents are not yet" 2 "$(rc_of "$F" "$FC" "$FH" "$FB" "$PATHX")"
    put_doctor "$(printf '%s\n' "$OKROW"; printf '%s\n' '{"sev":"WARN","id":"C40-qmd-vec","msg":"400 docs not embedded, invisible to vec search","remedy":"x"}')"
    check "doctor C40: a warning of unembedded documents fails" 1 "$(rc_of "$F" "$FC" "$FH" "$FB" "$PATHX")"
    put_doctor '{"sev":"INFO","id":"C40-qmd-vec","msg":"no qmd server answering","remedy":""}'
    check "doctor C40: a qmd that does not answer is not yet" 2 "$(rc_of "$F" "$FC" "$FH" "$FB" "$PATHX")"
    put_doctor '{"sev":"OK","id":"C41-other","msg":"another row","remedy":""}'
    check "doctor C40: no C40 row is not yet" 2 "$(rc_of "$F" "$FC" "$FH" "$FB" "$PATHX")"
    put_doctor "$OKROW" 5
    check "doctor C40: a doctor that crashes is not yet" 2 "$(rc_of "$F" "$FC" "$FH" "$FB" "$PATHX")"
    rm "$FC/scripts/himmel-doctor.sh"
    check "doctor C40: no doctor script is not yet" 2 "$(rc_of "$F" "$FC" "$FH" "$FB" "$PATHX")"
fi

F="$(one 12220)"
if [ -n "$F" ]; then
    FH="$W/h20"; FB="$W/b20"
    mkdir -p "$FH" "$FB"
    YDAY="$(jq -nr '(now - 86400) | strftime("%Y-%m-%d")')"
    put_rows() {
        local n="$1" day="$2" text="$3" i=1
        while [ "$i" -le "$n" ]; do
            printf '{"op":"add","id":"o%s","ts":"%sT10:00:00Z","epoch":1,"chief":"t","kind":"step","text":"%s","key":"TEST-1"}\n' "$i" "$day" "$text"
            i=$((i + 1))
        done
    }
    check "ledger: no ledger file is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    put_rows 5 "$YDAY" "plain row" > "$FB/owed.jsonl"
    check "ledger: 5 rows without a pull request pass" 0 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    check "ledger: the evidence counts them" 1 "$(out_has '5 name no pull request')"
    { put_rows 19 "$YDAY" "plain row"; put_rows 40 "$YDAY" "work after PR #6597 merged"; } > "$FB/owed.jsonl"
    check "ledger: 19 bare rows beside many pull request rows pass" 0 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    put_rows 20 "$YDAY" "plain row" > "$FB/owed.jsonl"
    check "ledger: 20 rows without a pull request fail" 1 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    put_rows 3 "2026-12-01" "plain row" > "$FB/owed.jsonl"
    check "ledger: only rows of the fix day are not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    put_rows 5 "2026-12-02" "plain row" > "$FB/owed.jsonl"
    check "ledger: a day with no add row is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    printf '{"op":"close","ref":"o1","ts":"%sT10:00:00Z","epoch":1,"chief":"","key":"x"}\n' "$YDAY" > "$FB/owed.jsonl"
    check "ledger: a close row alone is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
fi

[ "$FAILED" -eq 0 ] || { echo "$FAILED case(s) failed"; exit 1; }
echo "all cases passed"
