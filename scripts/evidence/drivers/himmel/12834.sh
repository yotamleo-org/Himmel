#!/usr/bin/env bash
# evidence: a backfill dry run decides "already captured" before it parses a transcript, prints progress on stderr, and reports each outcome in its own counter.
# not-shown: a real Claude Code project store (https://code.claude.com/docs/en/settings), which a synthetic one stands in for; the full-store run time, measured later on the station; macOS
# verify: refactor
# mutate: scripts/luna/backfill-sessions.sh::EARLY_VAULT_ROOT="$vault_root"
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
backfill="$PWD/scripts/luna/backfill-sessions.sh"
fixture="$PWD/scripts/luna/testdata/fixture-normal.jsonl"
[ -f "$backfill" ] && [ -f "$fixture" ] || { echo "setup: backfill script or fixture absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-12834.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
repo="$w/repo"
proj="$w/projects/$(printf '%s' "$repo" | sed 's/[^a-zA-Z0-9]/-/g')"
mkdir -p "$w/home" "$w/vault/sessions/2026/06" "$repo/.claude" "$proj" || { echo "setup: no fixture dirs"; exit 2; }
git init -q "$repo" || { echo "setup: git init failed"; exit 2; }
printf '{"enabled":true,"vault_path":"%s"}\n' "$w/vault" >"$repo/.claude/end-session-wiki.json"

for id in captured-001 captured-002; do
    printf '{"cwd":"%s"}\nnot a transcript\n' "$repo" >"$proj/$id.jsonl"
    printf -- '---\nsession_id: %s\n---\nnote\n' "$id" >"$w/vault/sessions/2026/06/$id.md"
done
sed "s|__CWD_PLACEHOLDER__|$repo|g" "$fixture" >"$proj/fresh-001.jsonl"

echo "== --project <repo> --dry-run"
out="$(HOME="$w/home" LUNA_VAULT_PATH="$w/vault" BACKFILL_PROGRESS_SECS=0 timeout 120 bash "$backfill" --dry-run \
    --projects-dir "$w/projects" --state-file "$w/state.json" --vault-registry /dev/null \
    --project "$repo" 2>"$w/err")" || fail "the run exited non-zero"
printf '%s\n' "$out" | grep '^backfill'
grep '^backfill: progress' "$w/err"

grep -q '^backfill: new=1 already-in-ledger=0 already-in-vault=2 .* scope-skip=0$' <<<"$out" \
    || fail "the two captured sessions were not counted as already-in-vault, or one was opened and counted out of scope"
grep -q '^backfill: outcomes captured=2 .* unparsed=2$' <<<"$out" \
    || fail "the summary does not show 2 captured sessions left unparsed"
grep -q '^backfill: progress 3/3 .*new=1' "$w/err" || fail "no progress line on stderr"
echo "EVIDENCE-CLAIM holds"
