#!/usr/bin/env bash
# Promise: the real himmel-doctor stops reporting a real fault planted in a real HOME
# Usage: bash scripts/test-himmel-doctor-t1.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if ! command -v bwrap >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1 \
    || ! bwrap --ro-bind / / --unshare-all true >/dev/null 2>&1; then
    echo "SKIP test-himmel-doctor-t1: needs jq and a working unprivileged bwrap"
    exit 0
fi

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

WORK="$(mktemp -d "${TMPDIR:-$HOME}/himmel-doctor-t1.XXXXXX")" || { echo "FAIL: mktemp -d failed"; exit 1; }
trap 'rm -rf "$WORK"' EXIT
GITDIR="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)" || { echo "FAIL: not a git checkout"; exit 1; }
REAL_HOME="$(cd "${HOME:?}" && pwd -P)"
SB="$REAL_HOME/himmel-doctor-t1-sandbox"
SANDBOX_PATH=/usr/local/bin:/usr/bin:/bin

sandbox() {
    local dir="$1"; shift
    local args=(--die-with-parent --unshare-all --ro-bind / / --proc /proc --dev /dev)
    [ -d "/run/user/$(id -u)" ] && args+=(--tmpfs "/run/user/$(id -u)")
    args+=(--tmpfs "$REAL_HOME" --ro-bind "$ROOT" "$ROOT" --ro-bind "$GITDIR" "$GITDIR" --bind "$dir" "$SB")
    [ -f "$ROOT/.env" ] && args+=(--ro-bind /dev/null "$ROOT/.env")
    bwrap "${args[@]}" --clearenv \
        --setenv PATH "$SANDBOX_PATH" --setenv LANG C.UTF-8 \
        --setenv HOME "$SB/home" --setenv TMPDIR "$SB/tmp" \
        --setenv HIMMEL_SECRETS_KEYRING off --setenv HIMMEL_DOCTOR_ENV_FILE "$SB/env" \
        --chdir "$SB" "$@"
}

new_home() {
    mkdir -p "$1/home/.claude" "$1/home/.codex" "$1/home/.himmel" "$1/tmp"
    : > "$1/env"
    printf '{}\n' > "$1/home/.claude/settings.json"
}

doctor() {
    sandbox "$1" bash "$ROOT/scripts/himmel-doctor.sh" --root "$ROOT" --json \
        > "$WORK/$2.json" 2> "$WORK/$2.err"
    echo $? > "$WORK/$2.rc"
}

row() {
    jq -e -s --arg s "$2" --arg i "$3" --arg m "${4:-}" \
        'any(.[]; .sev == $s and .id == $i and (.msg | contains($m)))' "$WORK/$1.json" >/dev/null 2>&1
}
show() { jq -r --arg i "$2" 'select(.id == $i) | "\(.sev) \(.msg)"' "$WORK/$1.json" 2>/dev/null | head -3; }

new_home "$WORK/clean"
new_home "$WORK/rogue"
R="$WORK/rogue/home"
KEY_VALUE='NOT-A-REAL-VALUE-t1q7'
printf '[mcp_servers.tokensave]\ncommand = "tokensave"\nargs = ["serve"]\n\n[mcp_servers.vault.env]\nOBSIDIAN_API_KEY = "%s"\n' "$KEY_VALUE" > "$R/.codex/config.toml"
printf '{"mcpServers":{"fc":{"command":"npx","args":["some-mcp","--api-key","%s"]}}}\n' "$KEY_VALUE" > "$R/.claude.json"
cat > "$R/.claude/settings.json" <<'JSON'
{"env":{"CLAUDE_CODE_EFFORT_LEVEL":"max"},
 "permissions":{"allow":["Bash(*)"]},
 "hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"rtk hook claude"}]}]}}
JSON
printf '{"mcpOAuth":{}}\n' > "$R/.claude/.credentials.json"
mkdir -p "$WORK/rogue/tmp/.git"
git init -q "$R/.hermes/hermes-agent" && git -C "$R/.hermes/hermes-agent" remote add origin git@github.com:NousResearch/hermes-agent.git
mkdir -p "$R/.claude/channels/telegram"
printf 'TELEGRAM_GROUP_CHAT_ID=-100123\n' > "$R/.claude/channels/telegram/.env"
printf 'himmel_agent\n' > "$R/.hermes/active_profile"
git init -q "$WORK/rogue/repo"
sandbox "$WORK/rogue" env HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=auto HIMMEL_API_JOB_ID=job-t1 HIMMEL_API_ALERT_CMD=/usr/bin/true \
    env -C "$SB/repo" bash "$ROOT/scripts/api-lane/claude-api.sh" \
    -p 'say hi' --model claude-haiku-5-5 --permission-mode plan --max-budget-usd 0.10 >/dev/null 2>&1

echo "== T1 clean HOME =="
doctor "$WORK/clean" clean

mkdir -p "$WORK/rogue/bin"
for p in /usr/bin/* /usr/local/bin/*; do
    case "${p##*/}" in shfmt|uv) continue ;; esac
    ln -sfn "$p" "$WORK/rogue/bin/${p##*/}"
done
echo "== T1 seeded HOME =="
SANDBOX_PATH="$SB/bin"
doctor "$WORK/rogue" rogue

for l in clean rogue; do
    n="$(jq -s length "$WORK/$l.json" 2>/dev/null || echo 0)"
    if [ "$n" -ge 80 ] && [ "$(cat "$WORK/$l.rc")" -le 1 ]; then
        pass "$l: full run emitted $n JSON rows, exit $(cat "$WORK/$l.rc")"
    else
        fail "$l: $n rows, exit $(cat "$WORK/$l.rc"): $(tail -5 "$WORK/$l.err")"
    fi
    crash="$(grep -E 'himmel-doctor\.sh: line [0-9]+:|unbound variable|syntax error|command not found' "$WORK/$l.err" | head -3)"
    if [ -z "$crash" ]; then pass "$l: no shell error on stderr"; else fail "$l: $crash"; fi
done

while IFS='|' read -r id sev msg; do
    if row rogue "$sev" "$id" "$msg"; then
        pass "$id seeded fault -> $sev"
    else
        fail "$id seeded fault: want $sev '$msg', got: $(show rogue "$id")"
    fi
    tool=''
    case "$id" in C38-*) tool=uv ;; C78-*) tool=shfmt ;; esac
    if [ -n "$tool" ] && ! sandbox "$WORK/clean" /usr/bin/env PATH=/usr/local/bin:/usr/bin:/bin sh -c "command -v $tool" </dev/null >/dev/null 2>&1; then
        pass "$id clean-HOME check skipped: $tool is not on the sandbox PATH"
    elif row clean "$sev" "$id" "$msg"; then
        fail "$id fires on the clean HOME too: $(show clean "$id")"
    else
        pass "$id quiet on the clean HOME"
    fi
done <<'EOF'
C31-tokensave-dropped|WARN|
C36-stray-tmp-git|WARN|
C41-mcp-argv-key|WARN|--api-key
C43-rtk-hook|WARN|
C60-hermes-origin|WARN|ssh
C72-design-mcp-auth|WARN|login missing
C90-effort-pin|WARN|CLAUDE_CODE_EFFORT_LEVEL
C91-api-policy-refusals|WARN|refused in the last 48 h
C97-codex-mcp-literal-key|WARN|
C117-telegram-old-keys|WARN|TELEGRAM_GROUP_CHAT_ID
C122-user-scope|WARN|Bash(*)
C38-uv-graphify|WARN|
C78-shfmt|WARN|
EOF

if grep -qF "$KEY_VALUE" "$WORK/rogue.json" "$WORK/rogue.err"; then
    fail "a planted key value reached the doctor output"
else
    pass "planted key values never reach the doctor output"
fi

if [ "$failures" -eq 0 ]; then echo "ALL PASS"; exit 0; else echo "$failures FAILURE(S)"; exit 1; fi
