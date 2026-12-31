#!/usr/bin/env bash
# evidence: a session backfill told to stop after a set time stops between two sessions with exit 3 and says how far it got, the same command goes on from there and writes nothing twice, and the same command started in another repository keeps its own place.
# verify: feature
# mutate: scripts/luna/backfill-sessions.sh::from="$PWD"
set -u
# not-shown: the real clock, since a stepping clock stands in through BACKFILL_NOW_CMD so that the cut falls after the same session every time
# not-shown: the claude and antigravity sources and the --all scope

w="$(mktemp -d "${TMPDIR:?}/ev-12874.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
backfill="$PWD/scripts/luna/backfill-sessions.sh"
[ -f "$backfill" ] || { echo "setup: backfill-sessions.sh is absent"; exit 2; }
export HOME="$w/home" HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A
unset LUNA_VAULT_PATH CLAUDE_GLM_CONFIG_DIR

mkdir -p "$HOME" "$w/codex"
for r in a b; do
    mkdir -p "$w/repo-$r/.claude" "$w/vault-$r"
    printf '{"enabled":true,"vault_path":"%s"}\n' "$w/vault-$r" > "$w/repo-$r/.claude/end-session-wiki.json"
done
n=0
for r in b b a a; do
    n=$((n + 1))
    {
        printf '{"timestamp":"2026-06-20T06:00:00Z","type":"session_meta","payload":{"id":"ev-codex-%s","timestamp":"2026-06-20T06:00:00Z","originator":"codex_cli_rs","cwd":"%s"}}\n' "$n" "$w/repo-$r"
        printf '%s\n' '{"timestamp":"2026-06-20T06:02:00Z","type":"response_item","payload":{"type":"custom_tool_call","name":"exec","input":"const result = await tools.exec_command({cmd:\"git status\"});","call_id":"call_fixture"}}'
        printf '%s\n' '{"timestamp":"2026-06-20T06:05:00Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Codex fixture reply."}],"phase":"final_answer"}}'
    } > "$w/codex/rollout-2026-06-20T06-00-00-ev-codex-$n.jsonl"
done
printf '0\n' > "$w/clock"
jq -cn --arg a "$w/vault-a" --arg b "$w/vault-b" '{vaults:{a:$a,b:$b}}' > "$w/vaults.json"
cat > "$w/step-clock" <<EOF
#!/usr/bin/env bash
now="\$(cat "$w/clock")"
printf '%s\n' "\$now"
printf '%s\n' "\$((now + 10))" > "$w/clock"
EOF
chmod 755 "$w/step-clock"

run_in_repo() {
    out="$(cd "$w/repo-$1" && BACKFILL_NOW_CMD="$w/step-clock" \
        bash "$backfill" --source codex --codex-sessions-dir "$w/codex" --state-file "$w/state.json" \
        --vault-registry "$w/vaults.json" --time-box "$2" 2>&1)"
    rc=$?
    printf '%s\n' "$out" | grep -E '^backfill: (resumed|partial|complete)' | sed 's/ (re-run.*//'
    echo "   exit $rc, notes: first repository $(notes a), second repository $(notes b)"
}
notes() { find "$w/vault-$1/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' '; }
bad=""

echo "== first repository, stop after 25 seconds, 4 sessions of two repositories"
run_in_repo a 25
[ "$rc" = 3 ] && [ "$(notes a)" = 1 ] || bad="$bad no-stop-between-sessions"

echo "== the same command in the second repository"
run_in_repo b 1000
case "$out" in *"resumed after"*) bad="$bad other-repository-state-taken" ;; esac
[ "$rc" = 0 ] && [ "$(notes b)" = 2 ] || bad="$bad second-repository-not-imported"

echo "== the same command again in the first repository"
run_in_repo a 1000
case "$out" in *"resumed after 3 session(s)"*) ;; *) bad="$bad not-resumed" ;; esac
[ "$rc" = 0 ] && [ "$(notes a)" = 2 ] || bad="$bad first-repository-not-completed"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
