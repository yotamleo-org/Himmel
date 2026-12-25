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
for i in $(seq 1 20); do
    mkdir -p "$w/projects/proj-$((i % 5))" || fail "no fixture"
    printf -- '---\nsession_id: walk-%s\n---\n' "$i" > "$w/vault/sessions/$i.md"
    cp "$data/transcripts/normal.jsonl" "$w/projects/proj-$((i % 5))/walk-$i.jsonl" || fail "no fixture"
done

run() {
    HOME="$w/home" CRYSTALLIZE_CLAUDE_BIN="$data/bin/claude-stub.sh" STUB_MODE=success \
        CRYSTALLIZE_PID_DIR="$w/pids" bash "$backfill" --recrystallize --dry-run \
        --projects-dir "$w/projects" --luna-vault-path "$w/vault" \
        --state-file "$w/state.json" --vault-registry /dev/null 2>&1
}

echo "1. 20 notes, 5 project folders"
out="$(run)"
grep -E '^recrystallize:' <<<"$out" | sed 's/^/   /'
grep -qF 'recrystallize: crystallized=20 skipped=0' <<<"$out" || fail "the 20 notes are not all found"
grep -qF 'recrystallize: folder-walks=1 index-miss=0' <<<"$out" || fail "the folders are not walked exactly once"

echo "2. one more note without a transcript"
printf -- '---\nsession_id: walk-absent\n---\n' > "$w/vault/sessions/absent.md"
out="$(run)"
grep -E '^recrystallize:' <<<"$out" | sed 's/^/   /'
grep -qF 'recrystallize: folder-walks=2 index-miss=1' <<<"$out" || fail "the miss is not counted with one more walk"
echo "EVIDENCE-CLAIM holds"
