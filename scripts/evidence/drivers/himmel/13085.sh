#!/usr/bin/env bash
# evidence: lines.mjs, run by Node (https://nodejs.org/api/), moves the lines of the order of work in the state database: a shift puts its line first, a sixth line can join the front and an explicit step back must name another line there, a parked line leaves the front, and the order of an earlier time can be read back; after the switch to lines the dispatcher lists tickets in the order of the lines, follows a reorder, holds a parked or waiting line, and a role as owner or a wait in prose is refused
# not-shown: the lines on the Status page (the status suites and the Playwright suite, https://playwright.dev, show those), the live state database, and the live switch by the chief; the dispatcher runs here on an invented ticket mirror with a stub for GitHub
# verify: feature
# mutate: scripts/state/lines.mjs::--owner is a thread id, never a role
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: ${1//$'\n'/ }"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/state/lines.mjs ] || fail "no order of work lines at this ref"
command -v node >/dev/null 2>&1 || fail "no node"
w="$(mktemp -d "${TMPDIR:?}/ev-13085.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
mkdir "$w/home" || fail "no scratch directory"
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state"
node scripts/state/himmel-state.mjs enable >/dev/null || fail "no state database"

order() { node scripts/state/lines.mjs "$@"; }
front() { order shift --front "$1" --by chief --why asked --owner mcp:lead "${@:2}"; }

for what in a b c d e f; do front "$what" >/dev/null || fail "line $what was not taken"; done
rc=0
reason="$(front g --back l-99999 2>&1)" || rc=$?
[[ "$rc" == 4 && "$reason" == *"l-99999 is not another line in front:"* ]] || fail "expected the invalid step back refusal, got $rc: $reason"
last="$(order at 2100-01-01 | sed -n 's/^  [0-9]*\. \(l-[0-9]*\) a$/\1/p')"
[ -n "$last" ] || fail "the first line is not to be found"
front g --back "$last" >/dev/null || fail "line g was not taken"
before="$(order log | tail -n 1 | cut -d' ' -f1)"
moved="$(order at 2100-01-01 | sed -n 's/^  [0-9]*\. \(l-[0-9]*\) g$/\1/p')"
sleep 1
now="$(order shift --park "$moved" --by chief --why later --runs word:operator)" || fail "line g was not parked"
now="$(printf '%s\n' "$now" | sed 's/l-[0-9]* //')"
earlier="$(order at "$before" | sed 's/l-[0-9]* //')" || fail "the earlier order cannot be read"
printf 'now\n%s\nearlier\n%s\n' "$now" "$earlier"
[ "$now" = "front:
  1. f
  2. e
  3. d
  4. c
  5. b
behind:
  1. a
parked:
  1. g" ] || fail "the order after the shifts is not what was asked for"
[ "$earlier" = "front:
  1. g
  2. f
  3. e
  4. d
  5. c
  6. b
behind:
  1. a" ] || fail "the earlier order is not the one that stood then"

export HIMMEL_STATE_DB_DIR="$w/state-switched" TICKET_STATUS_STATE_DIR="$w/none" HIMMEL_ADMISSIONS_LEDGER="$w/none.jsonl"
export NEXT_DISPATCH_BODY_CACHE=off NEXT_DISPATCH_PR_SNAPSHOT=off HIMMEL_CORE_CHECK_BATCH=off
node scripts/state/himmel-state.mjs enable >/dev/null || fail "no second state database"
m="$w/mirror" lists="$w/lists"
mkdir "$m" "$lists" "$w/git" || fail "no scratch directory"
for key in DEMO-1 DEMO-2 DEMO-3; do
    printf -- '---\nkey: "%s"\ntype: "Task"\nstatus: "To Do"\nstatusCategory: "x"\npriority: "Medium"\nlabels: []\nfixVersions: ["v1.0.1"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# %s: invented\n\n## Description\n\nEdit %s.txt.\n\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n' "$key" "$key" "$key" >"$m/$key.md"
done
git -C "$w/git" init -q -b main || fail "no fixture main"
git -C "$w/git" -c user.name=t -c user.email=t -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m init || fail "no fixture main"
cat >"$w/gh" <<'EOF' || fail "no stubs"
#!/bin/sh
case "$1 $2" in "pr list") exit 0 ;; esac
exit 64
EOF
cat >"$w/status" <<'EOF' || fail "no stubs"
#!/bin/sh
[ "$1" = get ] || exit 2
printf '%s\tTask\tTo Do\tstub\n' "$2"
EOF
chmod +x "$w/gh" "$w/status" || fail "no stubs"
printf 'const a = process.argv.slice(2);\nfor (const k of a.slice(a.indexOf("--key") + 1)) console.log("NOT-CORE " + k);\n' >"$w/jira.js" || fail "no stubs"
export NEXT_DISPATCH_JIRA_CLI="$w/jira.js" NEXT_DISPATCH_JIRA_CMD="$w/status"
printf 'v1.0.1\tfalse\t\n' >"$m.versions.tsv" || fail "no version list"
printf '{"order":"order.md","needs":"needs.md"}' >"$lists/work-import.json"
printf '### In front\n| What | Tickets |\n|---|---|\n| Bind | DEMO-1 |\n| Print | DEMO-2 |\n\n### Behind\n| What | Tickets |\n|---|---|\n| File | DEMO-3 |\n' >"$lists/order.md"
order cutover "$lists" --by first --owner desk >"$w/taken" || fail "cannot switch to lines"
export NEXT_DISPATCH_MIRROR="$m"
export NEXT_DISPATCH_GH_CMD="$w/gh"
export NEXT_DISPATCH_GIT_DIR="$w/git"
export NEXT_DISPATCH_MAIN_REF='main'
kit='scripts/handover/chief-kit'
listed() {
    bash "$kit/next-dispatchable.sh" --mirror "$m" 2>/dev/null | awk '$1 == "LOCAL" { printf "%s ", $2 }'
}
[ "$(listed)" = "DEMO-1 DEMO-2 DEMO-3 " ] || fail "the dispatcher does not follow the lines: $(listed)"
ids="$(sed 's/},{/}\n{/g' "$w/taken" | sed -n 's/.*"id":"\(l-[0-9]*\)".*/\1/p' | tr '\n' ' ')"
read -r bind print_line file_line <<<"$ids"
order shift --front "$print_line" --by first --why asked >/dev/null || fail "the reorder was not taken"
[ "$(listed)" = "DEMO-2 DEMO-1 DEMO-3 " ] || fail "the dispatcher does not follow the reorder: $(listed)"
order shift --park "$bind" --by first --why later --runs word:operator >/dev/null || fail "the park was not taken"
order state "$file_line" 'after the print' --by first --runs merged:DEMO-2 >/dev/null || fail "the wait was not taken"
[ "$(listed)" = "DEMO-2 " ] || fail "a parked or waiting line is still listed: $(listed)"
for refused in '--owner lead' '--runs soon'; do
    rc=0
    # shellcheck disable=SC2086
    reason="$(order state "$file_line" x --by first $refused 2>&1)" || rc=$?
    [[ "$rc" == 2 && "$reason" == "${refused%% *} is "* ]] || fail "not refused for its value: $refused gave $rc: $reason"
done
order state "$file_line" x --by first --owner 0A1B2C3D-0000-4000-8000-00000000ABCD >/dev/null || fail "an uppercase thread id was refused"
order rollback "$lists" --by first >/dev/null || fail "the return to the file was not taken"
[ "$(listed)" = "DEMO-1 DEMO-2 DEMO-3 " ] || fail "the lines still hold after the return to the file: $(listed)"
echo "EVIDENCE-CLAIM holds"
