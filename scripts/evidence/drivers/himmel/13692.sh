#!/usr/bin/env bash
# evidence: stricter form checks for the start of a maintainer session, and a well-formed start works as before
# verify: fix
# mutate: scripts/hooks/t3-maintainer-lib.sh::if is_declared(root + d)
# not-shown: a live Claude Code session (https://code.claude.com/docs/en/hooks) with a live T3 call, and Codex and Antigravity chains; the guard runs on a made-up home, thread database, chief registry and records
# shellcheck disable=SC1091,SC2015
set -uo pipefail
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
broken() { echo "fixture error: $1"; exit 2; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
unset HIMMEL_MAINTAINER_ACTION HIMMEL_CONSOLE HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_SIGNER T3_THREAD_TOOLS_OK T3M_DB TICKET_STATUS_STATE_DIR
. scripts/lib/prim.sh && . scripts/lib/ticket-status.sh || broken "run this driver from the repository root"
w=$(tmpdir) || broken "no scratch directory"
trap 'rm -rf "$w"' EXIT
command -v setsid >/dev/null 2>&1 && [ -r /proc/self/status ] || broken "needs Linux /proc and setsid"
export HOME="$w/h" T3CODE_HOME="$w/h/.t3" HIMMEL_PROFILE_SETTINGS_DIR="$w/lp" HANDOVER_DIR="$w/hand" USER_SLUG=u
cp_dir="$(ts_state_dir)/cp"
rel="$w/hand/u/widget/release"
ud="$w/h/.t3/userdata"
c="$w/widget/scripts"
hook="$c/hooks/guard-t3-thread-tools.sh"
mkdir -p "$c/hooks" "$c/himmelctl" "$cp_dir" "$ud" "$rel/v1" || broken "folders"
cp -R scripts/lib "$c/lib" && cp -R scripts/himmelctl/lib "$c/himmelctl/lib" && cp -R scripts/harnesses "$c/harnesses" \
    && cp scripts/hooks/guard-t3-thread-tools.sh scripts/hooks/t3-maintainer-lib.sh "$c/hooks/" || broken "copying the guard"
printf "_t3m_account_home() { printf '%%s' '%s'; }\n" "$HOME" >> "$c/hooks/t3-maintainer-lib.sh"
git init -q "$w/widget" && git -C "$w/widget" config remote.origin.url https://github.com/acme/widget.git || broken "git"

printf '{}\n' > "$w/settings"
h=$(if command -v sha256sum >/dev/null 2>&1; then sha256sum "$w/settings"; else shasum -a 256 "$w/settings"; fi | cut -c1-12)
p="$w/lp/$h"
mkdir -p "$p" && cp "$w/settings" "$p/maintainer-hooks.json" || broken "profile"
jq -n --arg a "--settings $p/maintainer-hooks.json" '{providerInstances: {
    claudeAgent: {driver: "claudeAgent", enabled: true},
    "claudeAgent_maintainer-hooks": {driver: "claudeAgent", enabled: true, config: {launchArgs: $a}}
}}' > "$ud/settings.json" || broken "instances"
paper=$(jq -cn '("abcd" * 16) as $h | {
    kind: "spec", id: "O-v1-0001", ts: "2026-12-24T01:00:00Z", mac: "m", prev: "", decision: "1", keys: ["WIDGET-1"],
    spec_path: "/s.md", spec_sha256: $h, plan_path: null, supersedes: null
}') || broken "signed record"
echo '{}' > "$rel/v1/release.json"
jq -n '{v: 1, chiefs: {now: {mode: "t3", state: "active", nwo: "acme/widget", threadId: "T-chief"}}}' > "$cp_dir/chief-target.json" || broken "registry"
python3 -I - "$ud/statev2.sqlite" <<'EOF' || broken "database"
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, provider_instance_id TEXT, payload_json TEXT, active_provider_thread_id TEXT)")
con.execute("CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, payload_json TEXT)")
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?)", ("T-chief", "claudeAgent", "{}", "P-chief"))
con.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?)", ("P-chief", json.dumps({"nativeThreadRef": {"nativeId": "S-chief"}})))
con.commit()
EOF

cp "$(command -v bash)" "$w/t3code" && cp "$(command -v bash)" "$w/claude" || broken "process copies"
printf '%s\n' "bash '$hook' < '$w/in' > /dev/null 2> '$w/err'; echo \$? > '$w/rc'" > "$w/hook.sh"
printf '%s\n' "'$w/claude' '$w/hook.sh'; :" > "$w/chain.sh"
launch() {
    local n=0 rc
    jq -cn --arg m '> **Maintainer:** hook-edit — guard rules
> RETASK (maintainer): every new instruction, a halt or a wider scope included, arrives as a message in this T3 thread
> **Signed work:** O-v1-0001 WIDGET-1' '{tool_name: "mcp__t3-code__t3_thread_launch", session_id: "S-chief",
        tool_input: {modelSelection: {instanceId: "claudeAgent_maintainer-hooks", model: "m"}, workspaceStrategy: {type: "worktree"}, message: $m}}' > "$w/in"
    rm -f "$w/rc"
    setsid -f "$w/t3code" "$w/chain.sh" </dev/null >/dev/null 2>&1
    while [ ! -s "$w/rc" ] && [ "$n" -lt 200 ]; do sleep 0.1; n=$((n+1)); done
    rc=$(cat "$w/rc" 2>/dev/null)
    case "$rc" in
        0) answer=allowed ;;
        2) grep -qF 'maintainer-chief-unsigned' "$w/err" || broken "another refusal: $(sed -n 1p "$w/err")"; answer=refused ;;
        *) broken "the guard ended with '$rc'" ;;
    esac
    echo "$1: $answer"
}

printf '%s\n' "$paper" > "$rel/v1/operator.jsonl"
launch "a well-formed start"; good=$answer

{ jq -c '.ts = "2026-12-24T01:00:00.500Z"' <<<"$paper"
  jq -cn '{kind: "spec-signer", id: "O-v1-0002", ts: "2026-12-24T01:00:00Z", mac: "m", prev: "", decision: "1", signer: "operator"}'; } > "$rel/v1/operator.jsonl" || broken "first record"
launch "stricter form check 1"; first=$answer

printf '%s\n' "$paper" > "$rel/v1/operator.jsonl"
mkdir -p "$rel/v3" && jq -c '.id = "O-v3-0001" | .supersedes = "O-v1-0001"' <<<"$paper" > "$rel/v3/operator.jsonl" \
    && ln -s "$rel/v3/nowhere" "$rel/v3/release.json" || broken "second record"
launch "stricter form check 2"; second=$answer

[ "$good" = allowed ] || fail "a well-formed start is refused"
[ "$first" = refused ] && [ "$second" = refused ] || fail "the stricter form checks are not in place"
echo "EVIDENCE-CLAIM holds"
