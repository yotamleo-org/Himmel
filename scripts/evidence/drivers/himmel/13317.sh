#!/usr/bin/env bash
# evidence: the session backfill reads no Hermes store, its old Hermes options are silent (finalize and a Hermes-only source write nothing, the two value options change nothing), and Claude, Codex and Antigravity are captured as before.
# verify: feature
# mutate: scripts/luna/backfill-sessions.sh::hermes)      HERMES_ASKED=true ;;
# not-shown: a real Hermes finalize hook calling the script (https://hermes-agent.nousresearch.com/docs/user-guide/features/hooks; the old hook command is replayed here with an invented event and store)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
backfill="$repo/scripts/luna/backfill-sessions.sh"
[ -f "$backfill" ] || fail "no backfill at this ref"

. scripts/lib/prim.sh || fail "no prim"
fx="$(tmpdir)" || fail "no scratch"
trap 'rm -rf -- "$fx"' EXIT
fx="$(cd "$fx" && pwd -P)" || fail "no scratch"
export HOME="$fx/home" HERMES_HOME="$fx/home/.hermes/profiles/agent"
unset CODEX_HOME T3CODE_HOME
work="$fx/work" vault="$fx/vault" ledger="$fx/ledger.json"
brain="$fx/agy/$(printf '%s' antigravity | { sha256sum 2>/dev/null || shasum -a 256; } | awk '{print $1}')/antigravity-acp/brain/agy-one/.system_generated/logs"
mkdir -p "$HERMES_HOME" "$work" "$vault/sessions/2026/01" "$fx/projects/p" "$fx/codex/2026" "$brain"

python3 -I - "$HERMES_HOME/state.db" "$work" <<'PY' || fail "cannot build the invented store"
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
with db:
    db.execute("CREATE TABLE sessions (id TEXT PRIMARY KEY, cwd TEXT, profile_name TEXT, started_at REAL, ended_at REAL, git_repo_root TEXT)")
    db.execute("CREATE TABLE messages (id INTEGER PRIMARY KEY, session_id TEXT, role TEXT, content TEXT, timestamp REAL, active INTEGER DEFAULT 1, tool_calls TEXT)")
    db.execute("INSERT INTO sessions VALUES ('old-one', ?, 'agent', 1700000000, 1700001000, NULL)", (sys.argv[2],))
    db.execute("INSERT INTO messages (session_id, role, content, timestamp) VALUES ('old-one', 'assistant', 'Invented store reply', 1700000900)")
db.close()
PY
sed "s|__CWD_PLACEHOLDER__|$work|g" scripts/luna/testdata/fixture-normal.jsonl > "$fx/projects/p/claude-one.jsonl"
jq -cn --arg cwd "$work" '
    {timestamp: "2026-06-20T06:00:00Z", type: "session_meta", payload: {id: "codex-one", cwd: $cwd}},
    {timestamp: "2026-06-20T06:05:00Z", type: "response_item", payload: {type: "message", role: "assistant", content: [{type: "output_text", text: "Invented codex reply."}]}}
' > "$fx/codex/2026/rollout-one.jsonl"
jq -cn --arg cwd "$work" '
    {created_at: "2026-06-20T06:00:00Z", type: "USER_INPUT", source: "USER_EXPLICIT", status: "DONE", step_index: 0, content: "Invented prompt.", cwd: $cwd},
    {created_at: "2026-06-20T06:05:00Z", type: "PLANNER_RESPONSE", source: "MODEL", status: "DONE", step_index: 1, content: "Invented agy reply."}
' > "$brain/transcript_full.jsonl"
printf -- '---\nsession_id: earlier-hermes\nsource: hermes\ncrystallized: false\n---\nEarlier Hermes note.\n' > "$vault/sessions/2026/01/earlier.md"
printf 'aaaaaaaaaaaaaaaa:earlier-hermes\n' > "$ledger"

common=(--state-file "$ledger" --vault-registry /dev/null --luna-vault-path "$vault" --projects-dir "$fx/projects"
    --codex-sessions-dir "$fx/codex" --antigravity-dir "$fx/agy")
event='{"hook_event_name":"on_session_finalize","session_id":"old-one","profile":"agent"}'
state() { find "$fx/home" "$vault" "$ledger" -type f -exec cksum {} + | sort; }

echo "1. a finalize call or a Hermes-only source exits 0, prints nothing and writes nothing"
before="$(state)"
quiet() {
    local label="$1" rc=0; shift
    printf '%s\n' "$event" | bash "$backfill" "$@" >"$fx/out" 2>"$fx/err" || rc=$?
    echo "$label: rc=$rc stdout=$(wc -c < "$fx/out") stderr=$(wc -c < "$fx/err") bytes"
    [ "$rc" = 0 ] || fail "$label exited $rc: $(cat "$fx/err")"
    [ ! -s "$fx/out" ] && [ ! -s "$fx/err" ] || fail "$label printed: $(cat "$fx/out" "$fx/err")"
    [ "$(state)" = "$before" ] || fail "$label changed the vault, the ledger or the Hermes folder"
}
quiet "old hook command" --hermes-finalize --hermes-profile agent "${common[@]}"
quiet "old hook with a store root" --hermes-finalize --hermes-dir "$fx/home/.hermes" --hermes-profile agent "${common[@]}"
quiet "bare finalize" --hermes-finalize
quiet "source hermes" --source hermes --all --hermes-profile agent "${common[@]}"
plain="$(bash "$backfill" --dry-run --all "${common[@]}" 2>&1)" || fail "plain dry run failed: $plain"
grep -q '^backfill\[claude\]: new=1 ' <<< "$plain" || fail "the plain run does not see the Claude session"
for option in "--hermes-dir $fx/home/.hermes" "--hermes-profile agent"; do
    read -r flag value <<< "$option"
    out="$(bash "$backfill" "$flag" "$value" --dry-run --all "${common[@]}" 2>&1)" || fail "$flag failed: $out"
    [ "$out" = "$plain" ] || fail "$flag changes the result: $out"
    echo "$flag: same result as without it"
done

for flag in --hermes-dir --hermes-profile; do
    out="$(bash "$backfill" --dry-run --all "${common[@]}" "$flag" 2>&1)" || fail "$flag without a value failed: $out"
    [ "$out" = "$plain" ] || fail "$flag without a value changes the result: $out"
    out="$(bash "$backfill" --dry-run --all "${common[@]}" "$flag" "" 2>&1)" || fail "$flag with an empty value failed: $out"
    [ "$out" = "$plain" ] || fail "$flag with an empty value changes the result: $out"
    echo "$flag: a missing or empty value counts like no option"
done
out="$(bash "$backfill" --all "${common[@]}" --hermes-dir --dry-run 2>&1)" || fail "--hermes-dir --dry-run failed: $out"
[ "$out" = "$plain" ] && [ "$(state)" = "$before" ] || fail "--hermes-dir swallows --dry-run: $out"
echo "--hermes-dir --dry-run: nothing written"
echo "2. claude,hermes captures Claude and says nothing about Hermes"
out="$(bash "$backfill" --source claude,hermes --all --hermes-profile agent "${common[@]}" 2>&1)" || fail "claude,hermes failed: $out"
echo "$out"
grep -q '^backfill\[claude\]: new=1 ' <<< "$out" || fail "Claude was not captured"
! grep -qi hermes <<< "$out" || fail "claude,hermes mentions Hermes"

echo "3. all means Claude, Codex and Antigravity, one note each"
out="$(bash "$backfill" --source all --all "${common[@]}" 2>&1)" || fail "source all failed: $out"
echo "$out"
! grep -qi hermes <<< "$out" || fail "source all mentions Hermes"
heads="$(grep -E '^backfill[^:]*: (new=|outcomes )' <<< "$out" | sed 's/:.*//' | tr '\n' ' ')"
[ "$heads" = 'backfill[claude] backfill[codex] backfill[antigravity] backfill backfill ' ] || fail "counter lines are: $heads"
for source in claude codex antigravity; do
    n="$(grep -rl "^source: $source-backfill\$" "$vault/sessions" | wc -l | tr -d ' ')"
    echo "$source notes: $n"
    [ "$n" = 1 ] || fail "$n notes from $source"
done

echo "4. an earlier Hermes note and ledger line are untouched"
grep -qx 'Earlier Hermes note.' "$vault/sessions/2026/01/earlier.md" || fail "the earlier note changed"
grep -qx 'aaaaaaaaaaaaaaaa:earlier-hermes' "$ledger" || fail "the earlier ledger line is gone"
! grep -rq 'Invented store reply' "$vault" || fail "a Hermes store was read"
echo "both kept, no store reply in the vault"

echo "5. the maintenance lock knows the QMD family only"
printf '' > "$fx/index.sqlite"
rc=0; bash scripts/luna/index-maintenance-fence.sh lock --family hermes --db "$fx/index.sqlite" -- true >/dev/null 2>&1 || rc=$?
echo "family hermes: rc=$rc"
[ "$rc" = 2 ] || fail "family hermes exited $rc"
rc=0; QMD_MAINTENANCE_MARKER="$fx/qmd.marker" bash scripts/luna/index-maintenance-fence.sh lock --family qmd --db "$fx/index.sqlite" -- true || rc=$?
echo "family qmd: rc=$rc"
[ "$rc" = 0 ] || fail "family qmd exited $rc"
echo "EVIDENCE-CLAIM holds"
