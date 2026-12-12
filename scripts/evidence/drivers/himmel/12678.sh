#!/usr/bin/env bash
# evidence: the CR training-data export includes the rows held in a compacted ledger archive, each once, and refuses when it cannot read that archive.
# not-shown: the real station ledger (a five-finding fixture ledger and archive stand in)
# not-shown: the Colab bundle (the export runs with --no-gitleaks, so it stops after the local splits); a station without zstd; macOS
set -u

tree="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-arch.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/repo/scripts" "$w/ledger" || { echo "EVIDENCE-CLAIM fails: no scratch directories"; exit 1; }
export HOME="$w/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

g() { git -C "$w/repo" -c user.name=ev -c user.email=ev@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
printf 'def allow(role):\n    return role == "admin"\n' > "$w/repo/scripts/demo.py"
{ g init -q . && g add . && g commit -q -m base; } || { echo "EVIDENCE-CLAIM fails: no fixture repository"; exit 1; }
head="$(g rev-parse HEAD)" || { echo "EVIDENCE-CLAIM fails: no fixture head"; exit 1; }

row() {
    printf '{"kind":"finding","ts":"2026-10-0%sT00:00:00Z","branch":"feat/demo","head":"%s","model":"codex","finding_id":"codex-%s","severity":"imp","verdict":"agreed","file":"scripts/demo.py","line":2,"text":"Claim number %s about the role check."}\n' "$1" "$head" "$1" "$1"
}
ledger="$w/ledger/cr-critic-scores.jsonl"
archive="$w/ledger/cr-critic-scores.2026-10-archive.jsonl.zst"
for i in 1 2 3 4; do row "$i"; done > "$w/old.jsonl"
for i in 3 4 5; do row "$i"; done > "$ledger"
zstd -q -o "$archive" -- "$w/old.jsonl" || { echo "EVIDENCE-CLAIM fails: no fixture archive"; exit 1; }

export_run() {
    python3 -I "$tree/scripts/cr/export-cr-training-data.py" --repo "$w/repo" --ledger "$ledger" \
        --seeds-key "$tree/scripts/eval/review-panel/key/seeds.json" --known-findings "$tree/scripts/cr/known-findings.json" \
        --out-dir "$1" --no-gitleaks > "$w/export.log" 2>&1
}
count() { cat "$1"/*.jsonl 2>/dev/null | wc -l | tr -d ' '; }
bad=""

echo "1. archive holds findings 1-4, live ledger holds findings 3-5 (5 distinct, 2 in both)"
export_run "$w/out"
rc=$?
rows="$(count "$w/out")"
distinct="$(cat "$w"/out/*.jsonl 2>/dev/null | grep -o '"finding_id": *"codex-[0-9]*"' | sort -u | wc -l | tr -d ' ')"
echo "   export exit $rc, labelled rows: $rows, distinct findings: $distinct"
[ "$rows" = 5 ] && [ "$distinct" = 5 ] || bad="$bad archive-rows-missing-or-duplicated"

echo "2. the same export with a corrupt archive"
printf 'not a zstd frame' > "$archive"
export_run "$w/out-corrupt"
rc=$?
rows="$(count "$w/out-corrupt")"
echo "   export exit $rc, labelled rows written: $rows"
grep -o 'cannot read ledger archive.*' "$w/export.log" | sed 's/^/   /'
[ "$rc" = 2 ] && [ "$rows" = 0 ] && grep -q 'cannot read ledger archive' "$w/export.log" || bad="$bad corrupt-archive-not-refused"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
