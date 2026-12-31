#!/usr/bin/env bash
# test-mark-live-test.sh — the prompt-submit record of a live-test brief
set -uo pipefail
HERE="$(cd "${BASH_SOURCE[0]%/*}" && pwd)"
HOOK="$HERE/mark-live-test.sh"
TMP="$(mktemp -d "${TMPDIR:-$HOME}/mark-live-test.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_CONFIG_DIR="$TMP/conf"
fails=0
n=0

submit() { jq -nc --arg s "$1" --arg p "$2" '{session_id:$s, prompt:$p}' | bash "$HOOK"; }
record() { cat "$HIMMEL_CONFIG_DIR/state/live-test/$1" 2>/dev/null || echo ABSENT; }
check() {
    if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: got '$2' want '$3'"; fails=$((fails + 1)); fi
}

line='> **Live test:** jira HTEST own=ACME-1,ACME-2 — every Jira write goes to HTEST'

submit s-plain 'Implement ACME-9.'
check "an ordinary brief leaves an empty record" "$(record s-plain)" ""

submit s-inline "Do the work.
$line"
check "a live-test line in the prompt marks the session" "$(record s-inline)" "ACME-1,ACME-2"

printf '# brief\n%s\n' "$line" >"$TMP/brief.md"
submit s-file "Read \`$TMP/brief.md\`, in full."
check "a brief named by path on the first prompt marks the session" "$(record s-file)" "ACME-1,ACME-2"

tilde='~' dollar='$'
for form in "$tilde/brief.md" "${dollar}HOME/brief.md" "${dollar}{HOME}/brief.md" '@brief.md' "**$TMP/brief.md**" "**$tilde/brief.md**"; do
    sid="s-form$((n += 1))"
    jq -nc --arg s "$sid" --arg p "Read $form now." --arg c "$TMP" '{session_id:$s, prompt:$p, cwd:$c}' |
        HOME="$TMP" bash "$HOOK"
    check "a brief named as $form marks the session" "$(record "$sid")" "ACME-1,ACME-2"
done

mkdir "$TMP/a,b:c=d" && cp "$TMP/brief.md" "$TMP/a,b:c=d/"
submit s-punct "Read $TMP/a,b:c=d/brief.md in full."
check "an absolute path with punctuation marks the session" "$(record s-punct)" "ACME-1,ACME-2"

submit s-key "Read brief=$TMP/brief.md in full."
check "an absolute path after an equals sign marks the session" "$(record s-key)" "ACME-1,ACME-2"

submit s-dot "Read .$TMP/brief.md in full."
check "a relative path does not mark through the absolute file it spells" "$(record s-dot)" ""

submit s-plain "Now review $TMP/brief.md"
check "a later prompt that only names a brief does not mark" "$(record s-plain)" ""

submit s-plain "$line"
check "a later prompt carrying the line marks" "$(record s-plain)" "ACME-1,ACME-2"

submit s-empty '> **Live test:** jira HTEST own= — x'
check "an empty own list still marks" "$(record s-empty)" "invalid"

submit s-template '> **Live test:** jira <TEST> own=<keys>'
check "the template line does not mark" "$(record s-template)" ""

printf 'x' >"$TMP/notdir"
rc=0
HIMMEL_CONFIG_DIR="$TMP/notdir" submit s-ro "$line" 2>/dev/null || rc=$?
check "a live-test brief whose mark cannot be written is refused" "$rc" "2"
rc=0
HIMMEL_CONFIG_DIR="$TMP/notdir" submit s-ro 'ordinary' 2>/dev/null || rc=$?
check "an ordinary prompt passes when the record cannot be written" "$rc" "0"

rc=0
jq -nc --arg p "$line" '{hook_event_name:"UserPromptSubmit", session_id:"s-cx", prompt:$p}' |
    HIMMEL_CONFIG_DIR="$TMP/notdir" CLAUDE_PROJECT_DIR="$HERE/../.." HIMMEL_CODEX_HOOK_LIFECYCLE=1 \
        bash "$HERE/../../.codex/codex-hook-adapter.sh" mark-live-test.sh >/dev/null 2>&1 || rc=$?
check "the Codex adapter passes the prompt refusal on" "$rc" "2"

for settings in .claude/settings.json .codex/hooks.json; do
    check "$settings runs the hook on prompt submit" \
        "$(jq '[.hooks.UserPromptSubmit[]?.hooks[].command | select(contains("mark-live-test.sh"))] | length' "$HERE/../../$settings")" "1"
done

[ "$fails" = 0 ] || exit 1
