#!/usr/bin/env bash
# evidence: the push guard lets a branch that is behind main push, and says in one line of advice that a green PR merges as it is; it no longer stops the push.
# verify: fix
# mutate: scripts/guardrails/guard-gh.sh::A green PR merges as it is
# not-shown: the merge script on an unreadable main state, which its suite covers with a stand-in for GitHub (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
null=/dev/null
export HOME="$w" GIT_CONFIG_GLOBAL="$null" GIT_CONFIG_SYSTEM="$null"
g() { git -C "$w/work" -c user.name=t -c user.email=t@t.invalid "$@"; }

{ git init -q --bare -b main "$w/origin" && git clone -q "$w/origin" "$w/work" 2>"$null"; } || fail "no fixture"
{ g commit -q --allow-empty -m base && g push -q origin main; } || fail "no base"
{ g checkout -q -b feat/z && g checkout -q main && g commit -q --allow-empty -m advance; } || fail "no branch"
{ g push -q origin main && g checkout -q feat/z && g fetch -q origin; } || fail "no moved main"

echo "1. a branch one commit behind origin/main pushes through the guard"
out="$(cd "$w/work" && bash "$src/scripts/guardrails/guard-gh.sh" pr-push 2>&1)"
rc=$?
printf '%s\n' "$out" | cut -c1-100 | sed 's/^/   | /'
echo "   guard exit code: $rc"
[ "$rc" -eq 0 ] || fail "the push is stopped"
case "$out" in *"a green PR merges as it is"* | *"A green PR merges as it is"*) echo "EVIDENCE-CLAIM holds"; exit 0 ;; esac
fail "no advice line"
