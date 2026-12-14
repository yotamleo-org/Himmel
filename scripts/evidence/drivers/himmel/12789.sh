#!/usr/bin/env bash
# evidence: a text finding with no ledger row makes file-deferred-issues.sh exit 4, naming file:line and never its text; after --import and a verdict it exits 0 and files nothing.
# not-shown: the Jira and forge tracker modes, and review-round.sh defer posting no note (covered by the suites)
# not-shown: macOS
set -u

if [ ! -f scripts/cr/file-deferred-issues.sh ]; then
    echo "EVIDENCE-CLAIM fails: file-deferred-issues.sh is absent at this commit"
    exit 1
fi
tree="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-nits.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
if ! { git init -q "$w/repo" && git -C "$w/repo" -c user.email=d@example.invalid -c user.name=d commit -q --allow-empty -m init \
    && git -C "$w/repo" checkout -q -b feat/demo; }; then
    echo "EVIDENCE-CLAIM fails: no scratch repository"
    exit 1
fi
printf 'src/c.ts:3: DEFERRED: DEMO-TEXT the guard is bypassed by a trailing slash. normalise it.\n' > "$w/review.txt"

nits() {
    (cd "$w/repo" && HOME="$w" HIMMEL_CONFIG_DIR="$w/config" TRACKER=local CR_LEDGER="$w/ledger.jsonl" \
        bash "$tree/scripts/cr/file-deferred-issues.sh" "$@" --input "$w/review.txt" 2>&1)
}
bad=""

echo "1. step 7 on a finding the ledger does not hold"
out="$(nits --pr 1)"
rc=$?
printf '%s\n' "$out"
echo "exit code: $rc"
[ "$rc" -eq 4 ] || bad="$bad step7-exit-$rc-not-4"
case "$out" in *DEMO-TEXT*) bad="$bad finding-text-printed" ;; esac

echo "2. step 4.5 imports it, and a verdict is recorded"
out="$(nits --import)"
rc=$?
printf '%s\n' "$out"
echo "exit code: $rc"
[ "$rc" -eq 0 ] || bad="$bad import-exit-$rc"
id="$(sed -n 's/.*"finding_id":"\(rt-[0-9a-f]*\)".*/\1/p' "$w/ledger.jsonl" 2>/dev/null | head -n 1)"
if [ -n "$id" ]; then
    (cd "$w/repo" && HOME="$w" CR_LEDGER="$w/ledger.jsonl" bash "$tree/scripts/cr/ledger-append.sh" amend --branch feat/demo \
        --head "$(git rev-parse HEAD)" --id "$id" --set verdict=disproved --set reason_code=wrong --set class=unattributed \
        --reason demo >/dev/null 2>&1) || bad="$bad amend-failed"

    echo "3. step 7 again"
    out="$(nits --pr 1)"
    rc=$?
    printf '%s\n' "$out"
    echo "exit code: $rc"
    [ "$rc" -eq 0 ] || bad="$bad final-exit-$rc"
else
    bad="$bad no-imported-row"
fi

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
