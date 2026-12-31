#!/usr/bin/env bash
# Integration test for the commit-msg gate THROUGH the real pre-commit
# commit-msg shim.
#
# The cases in test-check-commit-msg.sh invoke check-commit-msg.sh directly with
# a message file, which BYPASSES the pre-commit framework entirely. They were
# GREEN for the whole life of the gate while the gate enforced nothing on a real
# `git commit`: .pre-commit-config.yaml wired the hook with `pass_filenames:
# false`, so pre-commit never handed it the message path, `$1` was empty, `cat
# ""` failed, and the script exited 0 under a "Passed" line. Three must-fail
# arms — including `zzzz totally invalid message`, which is not even a
# conventional commit — all committed rc=0 on the Linux matrix.
#
# This test therefore drives `git commit` through a REAL
# `pre-commit install --hook-type commit-msg`, using the conventional-commit-msg
# entry EXTRACTED FROM fixtures/former-commit-checks.yaml — so re-adding
# `pass_filenames: false` to that file turns this suite red rather than
# silently restoring the vacuous gate.
#
# It also pins the coupling with the loader's comment-stripping. Two separate `.env` sources cover
# two separate claims: `example` copies the repo's CURRENTLY SHIPPED
# .env.example verbatim, proving that file works end to end through the real
# hook today; `legacy-example` writes the PRE-FIX .env.example line as a
# literal in this test file (comment on the same line, wide gutter and all),
# so the coupling case cannot be disarmed by a later edit to .env.example
# itself (codex-1: the comment moved off that file's JIRA_PROJECT_KEY line,
# which had silently made the `example` arm stop exercising comment-stripping
# at all). Before load-dotenv.sh stripped a trailing comment, fixing the
# wiring alone made every machine installed from that shape un-committable.
#
# Exits non-zero where pre-commit or git is missing: a suite that tested nothing
# must not read as a pass. The runner skips it by name on a host without the tool.
# `pre-commit` can also be present but off the NON-LOGIN PATH (measured on
# ubuntu_new: lives at /home/osboxes/.local/bin/pre-commit, rc=127 under a
# bare ssh exec, fine under `bash -lc`) — the same shape. Drive
# this suite through a LOGIN shell on a remote guest or you bank a non-result.
#
# Platform guard: test fixture for the commit-msg gate; runs wherever the gate
# runs (any POSIX bash).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$REPO_ROOT/.." && pwd)"
HOOK="$SCRIPT_DIR/check-commit-msg.sh"
LOADER="$REPO_ROOT/scripts/lib/load-dotenv.sh"
MODE_LIB="$REPO_ROOT/scripts/lib/project-mode.sh"
CONFIG="$REPO_ROOT/scripts/hooks/fixtures/former-commit-checks.yaml"
ENV_EXAMPLE="$REPO_ROOT/.env.example"
KEY_PFX=HIMMEL

PASS=0
FAIL=0
TMP_ROOT=""
# shellcheck disable=SC2329,SC2317  # invoked via trap; body reachable through it
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT
pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1" >&2; FAIL=$((FAIL+1)); }

command -v pre-commit >/dev/null 2>&1 || { echo "FAIL: pre-commit not installed - nothing was tested" >&2; exit 1; }
command -v git >/dev/null 2>&1 || { echo "FAIL: git not installed - nothing was tested" >&2; exit 1; }
for required in "$HOOK" "$LOADER" "$CONFIG" "$ENV_EXAMPLE"; do
    [ -f "$required" ] || { echo "FAIL: missing fixture input $required" >&2; exit 1; }
done

tmp_raw=$(mktemp -d "${TMPDIR:-/tmp}/cr-commit-msg.XXXXXX") || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
if command -v cygpath >/dev/null 2>&1; then TMP_ROOT=$(cygpath -m "$tmp_raw"); else TMP_ROOT="$tmp_raw"; fi

: > "$TMP_ROOT/gitconfig-empty"
export GIT_CONFIG_GLOBAL="$TMP_ROOT/gitconfig-empty"
export GIT_CONFIG_SYSTEM="$TMP_ROOT/gitconfig-empty"
export HIMMEL_CONFIG_DIR="$TMP_ROOT/himmel-config"
unset JIRA_PROJECT_KEY

extract_entry() {
    awk '
        /^      - id: conventional-commit-msg$/ { grab = 1; print; next }
        grab && /^      - id: / { exit }
        grab { print }
    ' "$CONFIG"
}

ENTRY=$(extract_entry)
if [ -z "$ENTRY" ]; then
    echo "FAIL: could not extract the conventional-commit-msg entry from $CONFIG" >&2
    exit 1
fi

build_repo() {
    local env_source="$1"
    REPO="$TMP_ROOT/repo"
    rm -rf "$REPO"
    mkdir -p "$REPO/scripts/hooks" "$REPO/scripts/lib"
    git init -q -b main "$REPO"
    git -C "$REPO" config user.email t@t
    git -C "$REPO" config user.name t
    git -C "$REPO" config commit.gpgsign false
    cp "$HOOK" "$REPO/scripts/hooks/check-commit-msg.sh"
    cp "$LOADER" "$REPO/scripts/lib/load-dotenv.sh"
    cp "$MODE_LIB" "$REPO/scripts/lib/project-mode.sh"
    {
        printf 'repos:\n'
        printf '  - repo: local\n'
        printf '    hooks:\n'
        printf '%s\n' "$ENTRY"
    } > "$REPO/.pre-commit-config.yaml"
    rm -rf "$HIMMEL_CONFIG_DIR"
    mkdir -p "$HIMMEL_CONFIG_DIR"
    case "$env_source" in
        example)        cp "$ENV_EXAMPLE" "$REPO/.env"
                        printf 'JIRA_PROJECT_KEY=%s\n' "$KEY_PFX" > "$HIMMEL_CONFIG_DIR/himmel.conf" ;;
        legacy-example) printf 'JIRA_PROJECT_KEY=HIMMEL                            # default project for jira ops\n' > "$REPO/.env" ;;
        plain)          printf 'JIRA_PROJECT_KEY=HIMMEL\n' > "$REPO/.env" ;;
        *) echo "FAIL: unknown env source $env_source" >&2; exit 1 ;;
    esac
    install_out=$( cd "$REPO" && pre-commit install --hook-type commit-msg 2>&1 ) || {
        install_rc=$?
        echo "FAIL: pre-commit install failed in the fixture (rc=$install_rc): $install_out" >&2
        exit 1
    }
    [ -f "$REPO/.git/hooks/commit-msg" ] \
        || { echo "FAIL: pre-commit did not write .git/hooks/commit-msg" >&2; exit 1; }
}

try_commit() {
    local message="$1"
    printf '%s\n' "$RANDOM-$(date +%s)" >> "$REPO/payload.txt"
    git -C "$REPO" add payload.txt
    ( cd "$REPO" && git commit -m "$message" 2>&1 )
}

head_sha() { git -C "$REPO" rev-parse --verify -q HEAD 2>/dev/null || echo "<none>"; }

expect_rejected() {
    local label="$1" message="$2" needle="${3:-}"
    local before after out rc=0
    before=$(head_sha)
    out=$(try_commit "$message") || rc=$?
    after=$(head_sha)
    git -C "$REPO" reset -q HEAD -- payload.txt 2>/dev/null || true
    git -C "$REPO" checkout -q -- payload.txt 2>/dev/null || true
    if [ "$rc" -eq 0 ]; then
        fail "$label — git commit returned 0 (the gate did not fire)"
        return
    fi
    if [ "$before" != "$after" ]; then
        fail "$label — HEAD moved despite a non-zero rc"
        return
    fi
    if [ -n "$needle" ]; then
        case "$out" in
            *"$needle"*) : ;;
            *) fail "$label — rejected, but the output never mentioned '$needle'"; return ;;
        esac
    fi
    pass "$label"
}

expect_committed() {
    local label="$1" message="$2"
    local before after out rc=0
    before=$(head_sha)
    out=$(try_commit "$message") || rc=$?
    after=$(head_sha)
    if [ "$rc" -ne 0 ]; then
        fail "$label — git commit returned $rc: $(printf '%s' "$out" | tail -6 | tr '\n' ' ')"
        return
    fi
    if [ "$before" = "$after" ]; then
        fail "$label — rc=0 but HEAD did not move"
        return
    fi
    pass "$label"
}

echo "== a failed pre-commit install prints pre-commit's own output and exit code =="
FAIL_BIN="$TMP_ROOT/failbin"
mkdir -p "$FAIL_BIN"
printf '#!/bin/sh\necho "boom: cowardly refusing to install hooks" >&2\nexit 3\n' > "$FAIL_BIN/pre-commit"
chmod +x "$FAIL_BIN/pre-commit"
forced_out=$( PATH="$FAIL_BIN:$PATH" build_repo plain 2>&1 ); forced_rc=$?
case "$forced_out" in
    *"(rc=3): boom: cowardly refusing to install hooks"*)
        if [ "$forced_rc" -ne 0 ]; then
            pass "a forced pre-commit install failure prints pre-commit's stderr and exit code, and still fails"
        else
            fail "a forced pre-commit install failure printed its cause but did not fail"
        fi ;;
    *) fail "a forced pre-commit install failure hid its cause: $forced_out" ;;
esac
quiet_out=$( build_repo plain 2>&1 ); quiet_rc=$?
if [ "$quiet_rc" -eq 0 ] && [ -z "$quiet_out" ]; then
    pass "a passing pre-commit install stays quiet"
else
    fail "a passing pre-commit install was not quiet (rc=$quiet_rc): $quiet_out"
fi

echo "== real pre-commit commit-msg path, the CURRENTLY SHIPPED .env.example =="
build_repo example
expect_committed "seed commit passes the installed gate" "chore: [${KEY_PFX}-2461] seed"

expect_rejected "a non-conventional message is REJECTED through the real hook" \
    "zzzz totally invalid message" "COMMIT REJECTED"
expect_rejected "a conventional message with no ticket is REJECTED through the real hook" \
    "chore: no ticket id here" "COMMIT REJECTED"

echo "== real pre-commit commit-msg path, legacy comment-bearing .env (2461+2462 coupling) =="
build_repo legacy-example
expect_committed "seed commit passes with a comment-bearing .env" "chore: [${KEY_PFX}-2461] seed"
expect_committed "a correct message COMMITS with a comment-bearing .env (2461+2462 coupling)" \
    "chore: [${KEY_PFX}-2461] coupled"
expect_rejected "a conventional message with no ticket is REJECTED with a comment-bearing .env" \
    "feat(ci): missing ticket" "no ticket reference matched: ${KEY_PFX}-"

echo "== real pre-commit commit-msg path, minimal .env =="
build_repo plain
expect_committed "seed commit passes with a comment-free .env" "chore: [${KEY_PFX}-2461] seed"
expect_rejected "a non-conventional message is REJECTED with a comment-free .env" \
    "zzzz totally invalid message" "COMMIT REJECTED"
expect_rejected "a conventional message with no ticket is REJECTED with a comment-free .env" \
    "feat(ci): missing ticket" "no ticket reference matched: ${KEY_PFX}-"

echo "== a trailer no gate accepts is refused through the real wiring =="
build_repo plain
expect_committed "seed commit passes before the trailer rows" "chore: [${KEY_PFX}-2461] seed"
expect_rejected "a bad Security reviewed token is REFUSED through the real hook" \
    "chore: [${KEY_PFX}-2461] bad token

Security reviewed: outbound write is one PR comment" "COMMIT REJECTED: 'Security reviewed:'"
good_before=$(head_sha)
good_out=$(try_commit "chore: [${KEY_PFX}-2461] good token

Platforms tested: linux
Security reviewed: ad-hoc — reason") && good_rc=0 || good_rc=$?
good_after=$(head_sha)
if [ "$good_rc" -eq 0 ] && [ "$good_before" != "$good_after" ]; then
    case "$good_out" in
        *WARN*) fail "a conforming trailer pair committed, but the hook warned: $good_out" ;;
        *) pass "a conforming trailer pair COMMITS through the real hook with no WARN" ;;
    esac
else
    fail "a conforming trailer pair was refused through the real hook (rc=$good_rc): $good_out"
fi

echo "== fail-closed when the hook is handed no message =="
NOGIT="$TMP_ROOT/nogit"
mkdir -p "$NOGIT"
no_msg_rc=0
no_msg_out=$( cd "$NOGIT" && bash "$HOOK" "" 2>&1 ) || no_msg_rc=$?
no_msg_hit=0
case "$no_msg_out" in *"COMMIT REJECTED"*) no_msg_hit=1 ;; esac
if [ "$no_msg_rc" -ne 0 ] && [ "$no_msg_hit" -eq 1 ]; then
    pass "empty \$1 with no COMMIT_EDITMSG fallback fails closed and names the wiring"
else
    fail "empty \$1 fails open (rc=$no_msg_rc) — the signature"
fi

missing_rc=0
missing_out=$( cd "$NOGIT" && bash "$HOOK" "$TMP_ROOT/no-such-message-file" 2>&1 ) || missing_rc=$?
missing_hit=0
case "$missing_out" in *"COMMIT REJECTED"*) missing_hit=1 ;; esac
if [ "$missing_rc" -ne 0 ] && [ "$missing_hit" -eq 1 ]; then
    pass "a \$1 naming a missing file fails closed"
else
    fail "a \$1 naming a missing file fails open (rc=$missing_rc)"
fi

DIR_AS_MSG="$TMP_ROOT/a-directory-not-a-file"
mkdir -p "$DIR_AS_MSG"
dir_rc=0
dir_out=$( cd "$NOGIT" && bash "$HOOK" "$DIR_AS_MSG" 2>&1 ) || dir_rc=$?
dir_hit=0
case "$dir_out" in *"COMMIT REJECTED"*) dir_hit=1 ;; esac
if [ "$dir_rc" -ne 0 ] && [ "$dir_hit" -eq 1 ]; then
    pass "a \$1 naming a directory fails closed"
else
    fail "a \$1 naming a directory fails open (rc=$dir_rc)"
fi

echo "== the COMMIT_EDITMSG fallback RECOVERS an ordinary commit, not just fails closed =="
NOARG_REPO="$TMP_ROOT/noarg-repo"
rm -rf "$NOARG_REPO"
git init -q -b main "$NOARG_REPO"
git -C "$NOARG_REPO" config user.email t@t
git -C "$NOARG_REPO" config user.name t
git -C "$NOARG_REPO" config commit.gpgsign false
printf 'JIRA_PROJECT_KEY=HIMMEL\n' > "$NOARG_REPO/.env"
mkdir -p "$NOARG_REPO/.git/hooks"
{
    printf '#!/usr/bin/env bash\n'
    printf 'exec bash "%s"\n' "$HOOK"
} > "$NOARG_REPO/.git/hooks/commit-msg"
chmod +x "$NOARG_REPO/.git/hooks/commit-msg"
[ -x "$NOARG_REPO/.git/hooks/commit-msg" ] \
    || { echo "FAIL: no-argument shim not installed at $NOARG_REPO/.git/hooks/commit-msg" >&2; FAIL=$((FAIL+1)); }
REPO="$NOARG_REPO"
expect_committed "no-argument shim: COMMIT_EDITMSG fallback recovers a real commit" \
    "chore: [${KEY_PFX}-2461] fallback"
expect_rejected "no-argument shim: an invalid message still REJECTS through the fallback" \
    "zzzz totally invalid message" "COMMIT REJECTED"

echo "== a real merge commit still commits through the installed pre-commit shim =="
build_repo plain
expect_committed "seed commit for merge fixture" "chore: [${KEY_PFX}-2461] seed"
git -C "$REPO" checkout -q -b feature
printf 'feature\n' >> "$REPO/feature.txt"
git -C "$REPO" add feature.txt
git -C "$REPO" commit -q -m "chore: [${KEY_PFX}-2461] feature change"
git -C "$REPO" checkout -q main
printf 'main\n' >> "$REPO/mainline.txt"
git -C "$REPO" add mainline.txt
git -C "$REPO" commit -q -m "chore: [${KEY_PFX}-2461] main change"
before=$(head_sha)
merge_out=$( cd "$REPO" && git merge --no-edit feature 2>&1 )
merge_rc=$?
after=$(head_sha)
if [ "$merge_rc" -eq 0 ] && [ "$before" != "$after" ]; then
    pass "a real merge commit lands through the installed shim"
else
    fail "a real merge commit did not land (rc=$merge_rc): $(printf '%s' "$merge_out" | tail -6 | tr '\n' ' ')"
fi

echo
echo "== Summary =="
echo "  passed: $PASS"
echo "  failed: $FAIL"
[ "$FAIL" -eq 0 ] || exit 1
