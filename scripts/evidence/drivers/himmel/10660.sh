#!/usr/bin/env bash
# evidence: In a T3 Code thread the two usage-cap hooks start no terminal resume, and say that nothing resumes the thread unless T3 Code's own setting is on; in a terminal session both block once and start none either.
# verify: fix
# mutate: scripts/hooks/auto-arm-on-cap.sh::t3_say_once "$fired_marker"
# not-shown: a live T3 thread at a real usage limit; T3 Code's own resume after the reset (https://github.com/pingdotgg/t3code)
# not-shown: macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
command -v python3 >/dev/null 2>&1 || fail "python3 is not on PATH"
tmp="$(mktemp -d "${TMPDIR:?}/cap-hooks-10660.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT

unset ANTHROPIC_BASE_URL HERMES_ENGINE CODEX_ADAPTER CODEX_THREAD_ID AUTO_ARM_DISABLE AUTO_ARM_THRESHOLD AUTO_ARM_CHECK_INTERVAL AUTO_ARM_MAX_CACHE_AGE CLAUDE_CODE_ENTRYPOINT HIMMEL_ARMED_RELAUNCH
export HOME="$tmp/user" HIMMEL_QUOTA_GAUGE_LEDGER="$tmp/quota-gauge.jsonl"
export AUTO_ARM_BIN="$tmp/launcher.sh" LAUNCHES="$tmp/launches" HANDOVER_DIR="$tmp/notes-root" CLAUDE_PROJECT_DIR=""
mkdir -p "$HOME" "$HANDOVER_DIR" || fail "fixture folders"
cat >"$AUTO_ARM_BIN" <<'EOF' || fail "stand-in launcher"
#!/usr/bin/env bash
echo started >>"$LAUNCHES"
EOF
chmod +x "$AUTO_ARM_BIN" || fail "stand-in launcher mode"
printf '{"oauthAccount":{"accountUuid":"made-up-account"}}' >"$HOME/.claude.json" || fail "made-up account"
. "$repo/scripts/lib/usage-cache-identity.sh" || fail "the account reader is missing"
export AUTO_ARM_CACHE="$tmp/usage.json"
printf '{"five_hour":{"utilization":99,"resets_at":"2026-06-10T13:30:00+00:00"},"seven_day":{"utilization":10,"resets_at":"2026-06-13T09:00:00+00:00"},"account":"%s"}\n' "$(current_account_hash)" >"$AUTO_ARM_CACHE" || fail "made-up usage"

bad=""
n=0
run() {
    local where="$1" hook="$2" want_rc="$3" want_starts="$4" label="$5" rc=0 starts=0 payload="" entry=cli
    n=$((n + 1))
    [ "$where" != t3 ] || entry=t3-code
    [ "$hook" != auto-arm-on-subagent-cap.sh ] || payload='{"session_id":"thread-one","tool_name":"Agent","tool_response":{"type":"tool_result","content":"You have hit your session limit. Try again after 2026-06-10T18:00:00Z."}}'
    rm -f "$LAUNCHES"
    printf '%s\n' "$payload" | CLAUDE_CODE_ENTRYPOINT="$entry" AUTO_ARM_STATE_DIR="$tmp/state-$n" bash "$repo/scripts/hooks/$hook" >/dev/null 2>"$tmp/err" || rc=$?
    [ ! -f "$LAUNCHES" ] || starts="$(grep -c started "$LAUNCHES")"
    echo "$label: exit $rc, terminal resumes started $starts"
    [ "$rc" = "$want_rc" ] && [ "$starts" = "$want_starts" ] || bad="$bad [$label]"
    if [ "$where" = t3 ]; then
        grep -q "while it is off, nothing resumes this thread" "$tmp/err" || bad="$bad [$label: the message]"
    fi
}

mkdir -p "$tmp/state-1" "$tmp/state-2" "$tmp/state-3" "$tmp/state-4" || fail "state folders"
run t3 auto-arm-on-cap.sh 2 0 "a tool call near the limit, T3 Code thread"
run t3 auto-arm-on-subagent-cap.sh 2 0 "a subagent at the limit, T3 Code thread"
run terminal auto-arm-on-cap.sh 2 0 "a tool call near the limit, terminal session"
run terminal auto-arm-on-subagent-cap.sh 2 0 "a subagent at the limit, terminal session"

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
