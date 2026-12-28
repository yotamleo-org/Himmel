#!/usr/bin/env bash
# evidence: reheal and recrystallize walk the project folders once for all notes; a note whose transcript the index does not hold is counted and searched for once more.
# verify: fix
# mutate: scripts/luna/backfill-sessions.sh::[ -n "$cand" ] && [ -f "$cand" ]
# not-shown: the time a real run over a large vault takes; only fixture notes and transcripts are read (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
root="$PWD"
backfill="$root/scripts/luna/backfill-sessions.sh"
data="$root/scripts/hooks/testdata"
[ -f "$backfill" ] && [ -f "$data/transcripts/normal.jsonl" ] || fail "the script or its fixture is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-12875.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/vault/sessions" "$w/projects" "$w/home" || fail "no fixture"
note() { printf -- '---\nsession_id: %s\n---\n_Transcript unavailable._\n\n## Files Touched\n\n_None._\n' "$1"; }
for i in $(seq 1 20); do
    mkdir -p "$w/projects/proj-$((i % 5))" || fail "no fixture"
    note "walk-$i" > "$w/vault/sessions/$i.md"
    cp "$data/transcripts/normal.jsonl" "$w/projects/proj-$((i % 5))/walk-$i.jsonl" || fail "no fixture"
done

run() {
    HOME="$w/home" CRYSTALLIZE_CLAUDE_BIN="$data/bin/claude-stub.sh" STUB_MODE=success \
        CRYSTALLIZE_PID_DIR="$w/pids" bash "$backfill" "--$1" --dry-run \
        --projects-dir "$w/projects" --luna-vault-path "$w/vault" \
        --state-file "$w/state.json" --vault-registry /dev/null 2>&1
}

echo "1. 20 notes, 5 project folders"
for mode in recrystallize reheal; do
    out="$(run "$mode")" || fail "$mode exits non-zero"
    grep -E "^$mode:" <<<"$out" | sed 's/^/   /'
    grep -qE "^$mode: (crystallized=20 skipped=0|healed=20 inert=0 non-husk-skip=0)" <<<"$out" || fail "$mode does not find all 20 notes"
    grep -qF "$mode: folder-walks=1 index-miss=0" <<<"$out" || fail "$mode does not walk the folders exactly once"
done

echo "2. one more note without a transcript"
note walk-absent > "$w/vault/sessions/absent.md"
for mode in recrystallize reheal; do
    out="$(run "$mode")" || fail "$mode exits non-zero"
    grep -E "^$mode:" <<<"$out" | sed 's/^/   /'
    grep -qF "$mode: folder-walks=2 index-miss=1" <<<"$out" || fail "$mode does not count the miss with one more walk"
done
echo "EVIDENCE-CLAIM holds"
