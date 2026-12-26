#!/usr/bin/env bash
# scripts/lib/test-claude-version.sh - suite for scripts/lib/claude-version.sh and
# chief_context_model_takes_1m_suffix.
#
# Fixtures: `claude --version` prints `2.1.296 (Claude Code)` on the station that
# wrote this (copied from the real binary, not hand-written); the stub claude
# below reproduces that shape with a version swapped in.
# shellcheck disable=SC2015,SC2016  # `A && ok || fail` is the suite's check idiom; the stub body is a literal
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/claude-version-test.XXXXXX")" || { echo "FAIL: mktemp" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

# shellcheck source=claude-version.sh
. "$HERE/claude-version.sh"
# shellcheck source=chief-context.sh
. "$HERE/chief-context.sh"

check "bare: real --version shape" "$(claude_version_bare '2.1.296 (Claude Code)')" "2.1.296"
check "bare: npm view shape" "$(claude_version_bare '2.1.296')" "2.1.296"
check "bare: garbage -> empty" "$(claude_version_bare 'command not found')" ""
rc=0; claude_version_lt 2.1.279 2.1.280 || rc=$?; check "lt: 2.1.279 < 2.1.280" "$rc" "0"
rc=0; claude_version_lt 2.1.280 2.1.280 || rc=$?; check "lt: equal is not below" "$rc" "1"
rc=0; claude_version_lt 2.1.296 2.1.280 || rc=$?; check "lt: newer is not below" "$rc" "1"
rc=0; claude_version_lt 2.1.1000 2.1.280 || rc=$?; check "lt: numeric not lexical (1000 > 280)" "$rc" "1"
rc=0; claude_version_lt 2.0.999 2.1.0 || rc=$?; check "lt: minor dominates patch" "$rc" "0"
rc=0; claude_version_lt 2.1.280-rc1 2.1.280 || rc=$?; check "lt: prerelease below its release" "$rc" "0"
rc=0; claude_version_lt custom 2.1.280 || rc=$?; check "lt: non-numeric -> cannot compare (2)" "$rc" "2"
rc=0; claude_version_lt "" 2.1.280 || rc=$?; check "lt: empty -> cannot compare (2)" "$rc" "2"

mkstub() {
  printf '#!/bin/sh\n[ "$1" = "--version" ] && printf "%%s\\n" "%s"\nexit %s\n' "$2" "${3:-0}" > "$tmp/$1"
  chmod 755 "$tmp/$1"
}
mkstub old "2.1.200 (Claude Code)"
mkstub exact "2.1.280 (Claude Code)"
mkstub cur "2.1.296 (Claude Code)"
mkstub junk "not a version"
rc=0; claude_floor_check "$tmp/old" || rc=$?
check "floor: 2.1.200 is below (rc 1)" "$rc" "1"
check "floor: installed version recorded" "$CLAUDE_FLOOR_INSTALLED" "2.1.200"
rc=0; claude_floor_check "$tmp/exact" || rc=$?; check "floor: exactly the floor passes" "$rc" "0"
rc=0; claude_floor_check "$tmp/cur" || rc=$?; check "floor: 2.1.296 passes" "$rc" "0"
rc=0; claude_floor_check "$tmp/junk" || rc=$?; check "floor: unreadable version is rc 2, not a refusal" "$rc" "2"
rc=0; claude_floor_check "$tmp/absent" || rc=$?; check "floor: absent binary is rc 2" "$rc" "2"
chain_at() { mkstub "$1" "$3"; rc=0; chain_floor_check "$2" "$tmp/$1" || rc=$?; check "chain floor: $3 for $2" "$rc" "$4"; }
chain_at ca claude "2.1.294 (Claude Code)" 1
chain_at cb claude "2.1.295 (Claude Code)" 0
chain_at cc claude "no version" 2
msg="$(chain_floor_message claude)"
case "$msg" in *"cannot be read"*"claude --version"*) echo "ok - chain floor names the way out of an unreadable version" ;; *) echo "FAIL - chain floor message: [$msg]"; fails=$((fails+1)) ;; esac
case "$(chain_floor_message claude "run the same install command again")" in *"run the same install command again"*) echo "ok - chain floor takes the caller's next step" ;; *) echo "FAIL - chain floor next step (unreadable)"; fails=$((fails+1)) ;; esac
chain_at cg claude "2.1.294 (Claude Code)" 1
case "$(chain_floor_message claude "run the same install command again")" in *"--only clis, then run the same install command again."*) echo "ok - too-old text takes the caller's next step" ;; *) echo "FAIL - chain floor next step (old)"; fails=$((fails+1)) ;; esac
chain_at cd codex "codex-cli 0.172.9" 1
msg="$(chain_floor_message codex)"
case "$msg" in *0.172.9*"$CHAIN_MIN_CODEX"*"--only clis"*) echo "ok - chain floor names both versions" ;; *) echo "FAIL - chain floor message: [$msg]"; fails=$((fails+1)) ;; esac
chain_at ce codex "codex-cli 0.173.0" 0
chain_at cf codex "" 2
rc=0; chain_floor_check claude "$tmp/absent" || rc=$?; check "chain floor: not installed has a code of its own" "$rc" "3"
gate_at() {
    mkdir -p "$tmp/$1"
    mkstub "$1/claude" "$2"
    rc=0; msg="$(PATH="$tmp/$1:$PATH"; chain_floor_install_gate some-installer.sh "$3" 2>&1)" || rc=$?
}
for v in "gate-old:2.1.294 (Claude Code)" "gate-junk:no version"; do
    gate_at "${v%%:*}" "${v#*:}" 1
    check "install gate, dry run, ${v#*:}: exit 0" "$rc" "0"
    case "$msg" in "WARN some-installer.sh: "*"(dry run: continuing)") echo "ok - install gate, dry run, ${v#*:}: warns with the caller's name" ;; *) echo "FAIL - install gate dry-run text (${v#*:}): [$msg]"; fails=$((fails+1)) ;; esac
    case "$msg" in *ERROR*) echo "FAIL - install gate dry run prints an ERROR line (${v#*:}): [$msg]"; fails=$((fails+1)) ;; *) echo "ok - install gate, dry run, ${v#*:}: no ERROR line" ;; esac
    gate_at "${v%%:*}" "${v#*:}" 0
    check "install gate, real run, ${v#*:}: exit 1" "$rc" "1"
done
gate_at gate-exact "2.1.295 (Claude Code)" 0
check "install gate, exactly the floor: exit 0" "$rc" "0"
msg="$(claude_floor_message 2.1.200)"
case "$msg" in *2.1.200*"$CLAUDE_MIN_VERSION"*"claude update"*) echo "ok - message names versions and the remedy" ;; *) echo "FAIL - message: [$msg]"; fails=$((fails+1)) ;; esac

yes_model() { chief_context_model_takes_1m_suffix "$2" && echo "ok - $1" || { echo "FAIL - $1: [$2] should take [1m]"; fails=$((fails+1)); }; }
no_model()  { chief_context_model_takes_1m_suffix "$2" && { echo "FAIL - $1: [$2] must NOT take [1m]"; fails=$((fails+1)); } || echo "ok - $1"; }
yes_model "opus 4.6 full id"            claude-opus-4-6
yes_model "sonnet 4.6 full id"          claude-sonnet-4-6
yes_model "sonnet 4.6 mixed case"       Claude-Sonnet-4-6
no_model  "opus 5.5 is native 1M"       claude-opus-5-5
no_model  "opus alias is native 1M"     opus
no_model  "sonnet 5.5 is native 1M"     claude-sonnet-5-5
no_model  "haiku 5.5 is native 1M"      claude-haiku-5-5
no_model  "fable is native"             claude-fable-5-1
no_model  "gpt id never suffixed"       gpt-6-astra
no_model  "glm id never suffixed"       glm-5
no_model  "deepseek id never suffixed"  deepseek-v4
no_model  "slash id never suffixed"     anthropic/claude-opus-4-6
no_model  "non-claude id embedding the family" gpt-opus-4-6
no_model  "empty model"                 ""

[ "$fails" -eq 0 ] && echo "all passed" && exit 0
echo "$fails FAILED"; exit 1
