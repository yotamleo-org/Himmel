#!/usr/bin/env bash
# test-core-bare-notice.sh: the core.bare warning at session start
# shellcheck disable=SC2015 # compact status assertions
set -uo pipefail
unset WORKER_SESSION_LANE WORKER_SESSION_CONTEXT WORKER_SESSION_REPO WORKER_SESSION_EFFORT HEADED_ARM_LAUNCHER HEADED_ARM_LAUNCHER_ENV HEADED_ARM_RECORDER IMPL_GUARD_OK INLINE_IMPL_OK HIMMEL_CONSOLE_LEG HIMMEL_LEAN_WORKER_SESSION WORKER_SESSION_PROFILE WORKER_SESSION_PROFILE_SETTINGS WORKER_SESSION_PROFILE_PREFACE WORKER_SESSION_PROFILE_MCP_CONFIG 2>/dev/null || true
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$HERE/core-bare-notice.sh"
PASS=0; FAIL=0
pass() { echo "PASS $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL $1"; FAIL=$((FAIL+1)); }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/gfa-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

cb="$tmp/corebare"; mkdir -p "$cb"
git -C "$cb" init -q . && git -C "$cb" -c user.email=t@t -c user.name=t commit -q --allow-empty -m x
git -C "$cb" worktree add -q "$cb-wt" -b wt 2>/dev/null
git -C "$cb" config --unset core.bare
out=$(CLAUDE_PROJECT_DIR="$cb-wt" bash "$HOOK"); rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && pass "T10a core.bare unset is silent rc0" || fail "T10a: rc=$rc out='$out'"
git -C "$cb" config core.bare false
out=$(CLAUDE_PROJECT_DIR="$cb-wt" bash "$HOOK"); rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && pass "T10b core.bare=false is silent rc0" || fail "T10b: rc=$rc out='$out'"
git -C "$cb" config core.bare true
sum_before="$(cksum < "$cb/.git/config")"
out=$(CLAUDE_PROJECT_DIR="$cb-wt" bash "$HOOK"); rc=$?
[ "$rc" -eq 0 ] && pass "T10c core.bare=true still exits 0" || fail "T10c rc=$rc"
case "$out" in *"core.bare"*) pass "T10c names the key";; *) fail "T10c key missing: $out";; esac
case "$out" in *"$cb/.git/config"*) pass "T10c names the shared config file";; *) fail "T10c file missing: $out";; esac
case "$out" in *"git config --local --unset core.bare"*) pass "T10c names the one-command fix";; *) fail "T10c fix missing: $out";; esac
case "$out" in *"plain git reset"*"NEVER"*) pass "T10c names the bogus-index trap (plain reset, never the hard form)";; *) fail "T10c bogus-index trap missing: $out";; esac
case "$out" in *"extensions.worktreeConfig"*) pass "T10c warns to leave extensions.worktreeConfig set";; *) fail "T10c worktreeConfig note missing: $out";; esac
[ "$sum_before" = "$(cksum < "$cb/.git/config")" ] && pass "T10c never touches the config" || fail "T10c config was modified"
out=$(HIMMEL_LEAN_WORKER_SESSION=1 CLAUDE_PROJECT_DIR="$cb-wt" bash "$HOOK"); rc=$?
case "$out" in *"core.bare"*) pass "T10d lean worker still hears core.bare";; *) fail "T10d lean worker silenced: $out";; esac
out=$(CLAUDE_PROJECT_DIR="$tmp/not-a-repo" bash "$HOOK"); rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && pass "T10e non-repo project dir is silent rc0" || fail "T10e: rc=$rc out='$out'"

echo "---"; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
