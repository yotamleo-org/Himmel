#!/usr/bin/env bash
# evidence: a backfill dry run with --project, and one in the default scope, count the transcript in a project folder that keeps its leading dash.
# not-shown: a real Claude Code project store (https://code.claude.com/docs/en/settings), which a synthetic one stands in for; macOS
# verify: refactor
# mutate: scripts/luna/backfill-sessions.sh::            slug="$(_path_to_slug "$repo_path")"
# mutate: scripts/luna/backfill-sessions.sh::        slug="$(_path_to_slug "$current_repo")"
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
backfill="$PWD/scripts/luna/backfill-sessions.sh"
fixture="$PWD/scripts/luna/testdata/fixture-normal.jsonl"
[ -f "$backfill" ] && [ -f "$fixture" ] || { echo "setup: backfill script or fixture absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-12833.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
repo="$w/repo"
proj="$w/projects/$(printf '%s' "$repo" | sed 's/[^a-zA-Z0-9]/-/g')"
mkdir -p "$w/home" "$w/vault" "$repo/.claude" "$proj" || { echo "setup: no fixture dirs"; exit 2; }
git init -q "$repo" || { echo "setup: git init failed"; exit 2; }
printf '{"enabled":true,"vault_path":"%s"}\n' "$w/vault" >"$repo/.claude/end-session-wiki.json"
sed "s|__CWD_PLACEHOLDER__|$repo|g" "$fixture" >"$proj/session-001.jsonl"

run() {
    HOME="$w/home" LUNA_VAULT_PATH="$w/vault" timeout 120 bash "$backfill" --dry-run --projects-dir "$w/projects" \
        --state-file "$w/state.json" --vault-registry /dev/null "$@" 2>&1
}

echo "== --project <repo> --dry-run"
out="$(run --project "$repo")" || fail "the --project run exited non-zero"
printf '%s\n' "$out" | grep '^backfill: new='
grep -q '^backfill: new=1 ' <<<"$out" || fail "--project did not count the transcript"

echo "== default scope, run from inside the repo"
out="$(cd "$repo" && run)" || fail "the default-scope run exited non-zero"
printf '%s\n' "$out" | grep '^backfill: new='
grep -q '^backfill: new=1 ' <<<"$out" || fail "the default scope did not count the transcript"
echo "EVIDENCE-CLAIM holds"
