#!/usr/bin/env bash
# evidence: a session whose brief carries the Live test line is recorded as a live test by the wired prompt hook, and an ordinary session is not.
# verify: fix
# mutate: scripts/hooks/mark-live-test.sh::text="$prompt"
# not-shown: the Jira tool refusing a write under that record, which live-test-guard.test.ts and live-test.test.ts cover (https://github.com/yotamleo-org/Himmel)
# not-shown: a thread started by T3 itself, which needs the wiring merged (https://github.com/yotamleo-org/Himmel)
set -u

setup() { echo "setup: $1"; exit 2; }
[ -f .claude/settings.json ] || setup "the settings file is absent"
command -v jq >/dev/null 2>&1 || setup "no jq"
src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13612.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

wired="$(jq -r '.hooks.UserPromptSubmit // [] | .[].hooks[].command' .claude/settings.json)" || setup "the settings file is not JSON"

submit() {
    [ -n "$wired" ] || return 0
    jq -nc --arg s "$1" --arg p "$2" '{hook_event_name:"UserPromptSubmit", session_id:$s, prompt:$p}' |
        HOME="$w" HIMMEL_CONFIG_DIR="$w/conf" CLAUDE_PROJECT_DIR="$src" bash -c "$wired"
}

echo "== a live-test brief, then an ordinary brief, through the prompt hook the settings wire"
submit s-live '> **Live test:** jira HTEST own=ACME-1 — every Jira write goes to HTEST' || setup "the hook refused the live-test brief"
submit s-plain 'Implement ACME-2.' || setup "the hook refused the ordinary brief"
live="$(cat "$w/conf/state/live-test/s-live" 2>/dev/null)"
plain="$(cat "$w/conf/state/live-test/s-plain" 2>/dev/null)"
echo "   live-test brief: record=(${live})"
echo "   ordinary brief: record=(${plain})"

if [ "$live" = ACME-1 ] && [ -z "$plain" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails: the live-test session is not marked, or the ordinary one is"
exit 1
