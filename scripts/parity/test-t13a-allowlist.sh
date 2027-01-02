#!/usr/bin/env bash
# Control for T13(a) of test-ws5-invariants.sh: only the allowlisted (path, event) hook registration passes.
# Platform guard: any POSIX bash 3.2+.
# Usage: bash scripts/parity/test-t13a-allowlist.sh; exit 0 if all cases pass, 1 otherwise.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/../.." && pwd)"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/t13a-allow.XXXXXX")" || { echo "FAIL: mktemp failed" >&2; exit 1; }
trap 'rm -rf "$TMP_ROOT"' EXIT

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

SESSION='{"hooks":{"SessionStart":[{"matcher":"startup","hooks":[{"type":"command","command":"x"}]}]}}'
PRE='{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"y"}]}]}}'
BOTH='{"hooks":{"SessionStart":[{"matcher":"startup","hooks":[{"type":"command","command":"x"}]}],"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"y"}]}]}}'

run_case() {
    local name="$1" expect="$2" hpath="$3" body="$4" before="${5:-}" list="${6:-}" list_before="${7:-}"
    local dir="$TMP_ROOT/$name"
    mkdir -p "$dir/scripts/parity" "$dir/scripts/lib" "$dir/scripts/himmel" "$dir/scripts/codex" "$dir/docs/internals" "$dir/src"
    cp "$REPO/scripts/parity/test-ws5-invariants.sh" "$REPO/scripts/parity/t12-no-bloat-lib.sh" "$dir/scripts/parity/"
    cp "$REPO/scripts/himmel/go-phase.mjs" "$REPO/scripts/himmel/registry-effective.mjs" "$REPO/scripts/himmel/phase-share.mjs" "$REPO/scripts/himmel/phase-entry.sh" "$dir/scripts/himmel/"
    cp "$REPO/scripts/codex/hook-chains.mjs" "$dir/scripts/codex/"
    if [ -n "$before" ]; then
        mkdir -p "$dir/$(dirname "$hpath")"
        printf '%s\n' "$before" > "$dir/$hpath"
    fi
    [ -z "$list_before" ] || printf '%s\n' "$list_before" > "$dir/.codex/hook-chains.conf"
    printf '| copilot | deferred |\n' > "$dir/docs/internals/lane-parity.md"
    printf '# fixture\n' > "$dir/CLAUDE.md"
    printf 'export const x = 1;\n' > "$dir/src/a.ts"
    local g=(git -C "$dir" -c user.name=t -c user.email=t@t -c commit.gpgsign=false -c core.hooksPath=/dev/null)
    "${g[@]}" init -q -b main >/dev/null 2>&1 || { fail "$name: fixture git init failed"; return; }
    "${g[@]}" add -A >/dev/null 2>&1
    "${g[@]}" commit -q -m base >/dev/null 2>&1 || { fail "$name: fixture base commit failed"; return; }
    "${g[@]}" checkout -q -b feat >/dev/null 2>&1
    mkdir -p "$dir/$(dirname "$hpath")"
    printf '%s\n' "$body" > "$dir/$hpath"
    [ -z "$list" ] || printf '%s\n' "$list" > "$dir/.codex/hook-chains.conf"
    printf '# vendored\n' > "$dir/$(dirname "$hpath")/VENDORED.md"
    "${g[@]}" add -A >/dev/null 2>&1
    "${g[@]}" commit -q -m feat >/dev/null 2>&1 || { fail "$name: fixture feat commit failed"; return; }

    local out rc
    out="$(bash "$dir/scripts/parity/test-ws5-invariants.sh" --base main 2>&1)"; rc=$?
    local ok=0
    if [ "$expect" = "PASS" ]; then
        case "$out" in *"PASS T13 no-always-on"*) [ "$rc" -eq 0 ] && ok=1 ;; esac
    else
        case "$out" in *"FAIL T13(a)"*) [ "$rc" -eq 1 ] && ok=1 ;; esac
    fi
    if [ "$ok" -eq 1 ]; then
        pass "$name -> $expect (rc=$rc)"
    else
        fail "$name -> expected $expect, got rc=$rc: $(printf '%s' "$out" | grep -E 'T13|FAIL' | tr '\n' '|')"
    fi
}

echo "== T13(a): the one allowlisted (path, event) pair =="
run_case listed-pre-tool-use PASS marketplace/plugins/himmel-guard/hooks/hooks.json "$PRE"

echo "== T13(a): anything else still FAILS =="
run_case listed-path-extra-event FAIL marketplace/plugins/himmel-guard/hooks/hooks.json "$BOTH"
run_case unlisted-vendored-path FAIL marketplace/plugins/other-vendored/hooks/hooks.json "$SESSION"

table() {
    node --input-type=module - "$1" "$REPO/scripts/himmel/go-phase.mjs" <<'TABLE'
import { pathToFileURL } from 'node:url';

const [kind, lib] = process.argv.slice(-2);
const { wrap, declaredSeconds } = await import(pathToFileURL(lib).href);
const run = '"$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh"';
const runner = '"$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js"';
const chain = (...names) => {
  const args = ` --chain --entry-timeout-s=180${names.map((n) => ` "$CLAUDE_PROJECT_DIR/scripts/hooks/${n}.sh"`).join('')}`;
  return `if [ -f ${run} ]; then command -p sh ${run} ${runner}${args}; else node ${runner}${args}; fi`;
};
const start = (...names) => chain(...names).replaceAll('--entry-timeout-s=180', '--lifecycle');
const wrapped = wrap('PreToolUse', 'shell-chain', 180, chain('one', 'two'));
const entry = (command, matcher = 'Bash', timeout = 180) => ({ matcher, hooks: [{ type: 'command', command, timeout }] });
const outer = (command, matcher) => entry(command, matcher, declaredSeconds('PreToolUse', 'shell-chain', 180));
const tables = {
  base: [entry(chain('one', 'two'))],
  wrapped: [outer(wrapped)],
  short: [entry(wrapped)],
  fewer: [entry(chain('one'))],
  second: [outer(wrapped), outer(wrapped)],
  wider: [outer(wrapped, 'Bash|Write')],
  more: [outer(wrap('PreToolUse', 'shell-chain', 180, chain('one', 'two', 'three')))],
  front: [outer(`evil.sh; ${wrapped}`)],
  startBase: [entry(start('one', 'two'))],
  startFewer: [entry(start('one'))],
  startOther: [entry(start('one', 'three'))],
  startMore: [entry(start('one', 'two', 'three'))],
  startRecorder: [entry(start('record-hook-integrity', 'one', 'two'))],
  startFront: [entry(`evil.sh; ${start('one')}`)],
  misnamed: [outer(wrap('PreToolUse', 'other', 180, chain('one', 'two')))],
  diskBase: [entry(chain('one', 'two')), entry(chain('one', 'two'), 'Read|Grep')],
  disk: [entry(chain('one', 'two', 'block-whole-disk-search')), entry(chain('one', 'two'), 'Read|Grep')],
  diskWrapped: [outer(wrap('PreToolUse', 'shell-chain', 180, chain('one', 'two', 'block-whole-disk-search'))), entry(chain('one', 'two'), 'Read|Grep')],
  diskProbe: [entry(chain('one', 'two', 'block-whole-disk-search', 'block-t13a-probe')), entry(chain('one', 'two'), 'Read|Grep')],
  diskOther: [entry(chain('one', 'two')), entry(chain('one', 'two', 'block-whole-disk-search'), 'Read|Grep')],
  diskLone: [entry(chain('one', 'block-whole-disk-search'))],
};
process.stdout.write(JSON.stringify({ hooks: { PreToolUse: tables[kind] } }, null, 2));
TABLE
}

echo "== T13(a): the table is compared, not searched for the event's name =="
project=.claude/settings.json
base="$(table base)"
[ -n "$base" ] || fail "the base table was not written"
for kind in wrapped fewer; do
    run_case "table-$kind" PASS "$project" "$(table "$kind")" "$base"
done
for kind in short second wider more front misnamed; do
    run_case "table-$kind" FAIL "$project" "$(table "$kind")" "$base"
done
start="$(table startBase)"
[ -n "$start" ] || fail "the session-start table was not written"
run_case start-to-startFewer PASS "$project" "$(table startFewer)" "$start"
for kind in startOther startMore startFront base; do
    run_case "start-to-$kind" FAIL "$project" "$(table "$kind")" "$start"
done
run_case guards-to-start-chain FAIL "$project" "$start" "$base"
run_case table-unreadable FAIL "$project" '{' "$base"

echo "== T13(a): the pin recorder may join a session-start entry the base has =="
codex=.codex/hooks.json
codex_full="$TMP_ROOT/codex-hooks.json"
node "$REPO/scripts/codex/hook-chains.mjs" "$REPO/$codex" > "$codex_full" || fail "the checks of the Codex table cannot be read"
codex_table() { jq -c "{hooks: {SessionStart: .hooks.SessionStart}} | .hooks.SessionStart[0].hooks |= ($1)" "$codex_full"; }
session() { table "$1" | jq -c '{hooks: {SessionStart: .hooks.PreToolUse}}'; }
recorded="$(codex_table .)"
unrecorded="$(codex_table 'map(.command |= sub("record-hook-integrity\\.sh\\+"; ""))')"
[ "$unrecorded" != "$recorded" ] || fail "the Codex table without the recorder was not written"
run_case recorder-codex PASS "$codex" "$recorded" "$unrecorded"
run_case recorder-claude PASS "$project" "$(session startRecorder)" "$(session startBase)"
run_case recorder-and-member FAIL "$codex" "$(codex_table 'map(.command += "+other.sh")')" "$unrecorded"
run_case recorder-and-entry FAIL "$codex" "$(codex_table '. + [.[0] | .command = "other.sh"]')" "$unrecorded"
run_case recorder-other-event FAIL "$project" "$(table startRecorder)" "$start"
run_case recorder-unlisted-table FAIL marketplace/plugins/other/hooks/hooks.json "$recorded" "$unrecorded"
antigravity=.agents/hooks.json
run_case antigravity-new-entry FAIL "$antigravity" "$(jq -c '.[].SessionStart += [{type: "command", command: "other.sh"}]' "$REPO/$antigravity")" "$(cat "$REPO/$antigravity")"
run_case antigravity-changed-entry FAIL "$antigravity" "$(jq -c '.[].SessionStart[0].command |= "other.sh; " + .' "$REPO/$antigravity")" "$(cat "$REPO/$antigravity")"
run_case antigravity-other-event PASS "$antigravity" "$(jq -c '.[].Stop[0].timeout = 20' "$REPO/$antigravity")" "$(cat "$REPO/$antigravity")"

echo "== T13(a): the disk search guard may join the Bash chain, and nothing else may =="
disk_base="$(table diskBase)"
run_case disk-bash-chain PASS "$project" "$(table disk)" "$disk_base"
run_case disk-wrapped PASS "$project" "$(table diskWrapped)" "$disk_base"
run_case disk-and-probe FAIL "$project" "$(table diskProbe)" "$disk_base"
run_case disk-other-matcher FAIL "$project" "$(table diskOther)" "$disk_base"
run_case disk-lone-chain FAIL "$project" "$(table diskLone)" "$(table fewer)"
run_case disk-session-start FAIL "$project" "$(session disk)" "$(session diskBase)"
codex_pre() { jq -c '{hooks: {PreToolUse: .hooks.PreToolUse}} | walk(if type == "object" and has("command") then .command |= sub("\\+block-whole-disk-search\\.sh"; "") else . end) | '"$1" "$codex_full"; }
codex_base="$(codex_pre .)"
codex_disk() { codex_pre "(.hooks.PreToolUse[] | select(.matcher == \"$1\") | .hooks[] | select(.command | $2) | .command) += \"$3\""; }
for c in 'disk Bash test("\\.sh\\+") +block-whole-disk-search.sh' \
    'disk-and-probe Bash test("\\.sh\\+") +block-whole-disk-search.sh+block-t13a-probe.sh' \
    'disk-lone-hook Bash test("\\.sh\\+")|not +block-whole-disk-search.sh' \
    'disk-read-grep Read|Grep test("\\.sh$") +block-whole-disk-search.sh'; do
    read -r c_name c_matcher c_pick c_add <<< "$c"
    c_body="$(codex_disk "$c_matcher" "$c_pick" "$c_add")"
    [ -n "$c_body" ] && [ "$c_body" != "$codex_base" ] || fail "codex-$c_name: the Codex table was not changed"
    c_expect=FAIL
    [ "$c_name" = disk ] && c_expect=PASS
    run_case "codex-$c_name" "$c_expect" "$codex" "$c_body" "$codex_base"
done

echo "== T13(a): a check in the chain list counts like one in the table =="
named="$(cat "$REPO/$codex")"
list="$(cat "$REPO/.codex/hook-chains.conf")"
run_case codex-names-instead-of-files PASS "$codex" "$named" "$(cat "$codex_full")" "$list"
older="$(jq -c 'walk(if type == "object" and has("command") then .command |= sub("^sh -c .r="; "sh -c \u0027: older; r=") else . end)' "$codex_full")"
[ "$older" != "$(jq -c . "$codex_full")" ] || fail "the Codex table with the older start was not written"
run_case codex-other-start PASS "$codex" "$named" "$older" "$list"
run_case codex-other-start-and-check FAIL "$codex" "$named" "$older" "$(sed 's/^before 60 Bash: .*/& block-t13a-probe.sh/' "$REPO/.codex/hook-chains.conf")" "$list"
run_case codex-check-in-the-start FAIL "$codex" "$(jq -c '.hooks.PreToolUse[0].hooks[0].command |= "sh other.sh; " + .' <<< "$named")" "$older" "$list"
run_case codex-list-more FAIL "$codex" "$named" "$named" "$(sed 's/^before 60 Bash: .*/& block-t13a-probe.sh/' "$REPO/.codex/hook-chains.conf")" "$list"
run_case codex-list-swapped FAIL "$codex" "$named" "$named" "$(sed 's/^before 60 Read|Grep: .*/before 60 Read|Grep: block-t13a-probe.sh/' "$REPO/.codex/hook-chains.conf")" "$list"
run_case codex-list-unreadable FAIL "$codex" "$named" "$named" "$(sed 's/^before 60 Read|Grep: /before 60 Read|Grep:/' "$REPO/.codex/hook-chains.conf")" "$list"

if [ "$failures" -ne 0 ]; then
    echo "FAIL: $failures case(s) failed"
    exit 1
fi
echo "PASS: T13(a) control (43 cases)"
exit 0
