#!/usr/bin/env bash
# Promise: the pool listing shows live builds and open PRs against pool-budget.mjs's caps, never claims a count it could not read, and lists the same rows whatever the budget says.
# Fixture only (mirror, git main, gh stub); NEXT_DISPATCH overrides the script under test. bash 3.2-safe.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${NEXT_DISPATCH:-$HERE/next-dispatchable.sh}"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi; }
KP=HIMMEL

TMP_ROOT="$(. "$HERE/../../lib/himmel-tmp.sh" && himmel_tmp_root)" && mkdir -p "$TMP_ROOT" || exit 1
WORK="$(mktemp -d "$TMP_ROOT/next-dispatch-pool-budget.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" HANDOVER_DIR="$WORK/ho" USER_SLUG=tester
mkdir -p "$HOME/.himmel" "$HANDOVER_DIR"
unset HIMMEL_CONFIG_DIR HIMMEL_BUILD_WIP_CAP HIMMEL_PARKED_PR_CAP
export TICKET_STATUS_STATE_DIR="$WORK/ts-none" HIMMEL_ADMISSIONS_LEDGER="$WORK/ledger-none.jsonl"
export NEXT_DISPATCH_BODY_CACHE=off HIMMEL_CORE_CHECK_BATCH=off NEXT_DISPATCH_NOW=1796000000

cat > "$WORK/jira.js" <<'EOF'
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else process.exit(2);
EOF
export NEXT_DISPATCH_JIRA_CLI="$WORK/jira.js"

GR="$WORK/git-main"
git init -q -b main "$GR"
git -C "$GR" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m init \
    || { echo "FAIL: could not build the fixture main"; exit 1; }
export NEXT_DISPATCH_GIT_DIR="$GR" NEXT_DISPATCH_MAIN_REF=main

M="$WORK/jira-mirror/$KP"; mkdir -p "$M"
printf 'v1.0.1\tfalse\t\n' > "$WORK/jira-mirror/$KP.versions.tsv"
printf -- '---\nkey: "%s"\ntype: "Task"\nstatus: "To Do"\nstatusCategory: "x"\npriority: "Medium"\nlabels: []\nfixVersions: ["v1.0.1"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# %s: a fresh ticket\n\n## Description\n\nEdit scripts/lib/s31.sh.\n\nDoD\n- the suite passes\nProof\nthe suite output\n' \
    "$KP-31" "$KP-31" > "$M/$KP-31.md"

cat > "$WORK/gh" <<'EOF'
#!/usr/bin/env bash
case "$*" in
    "pr list"*isCrossRepository*) [ -z "${PR_FAIL:-}" ] || exit 1; cat "$PR_ROWS" ;;
    "pr list"*) [ -z "${PR_FAIL:-}" ] || exit 1; cut -f1 "$PR_ROWS" ;;
    "api --paginate"*) exit 0 ;;
    *) exit 1 ;;
esac
EOF
cat > "$WORK/classify" <<'EOF'
#!/usr/bin/env bash
for k in "$@"; do printf '%s\tLOCAL-NATIVE\tstub\n' "$k"; done
EOF
chmod +x "$WORK/gh" "$WORK/classify"
export PR_ROWS="$WORK/prs.tsv"
printf '7\tfeat: [%s-901] a parked slice\tfeat/x\tfalse\t2026-11-01T00:00:00Z\n8\tchore: no key at all\tchore/y\tfalse\t2026-11-01T00:00:00Z\n' "$KP" > "$PR_ROWS"

run() { NEXT_DISPATCH_MIRROR="$M" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" --classify "$@" 2>/dev/null; }
pool() { run --priority-pool-only --owners "$KP-900 $KP-901" "$@"; }
budget() { printf '%s\n' "$1" | grep '^# pool-budget' || true; }
rows() { printf '%s\n' "$1" | grep -v '^#' || true; }
caps() { printf '{"policy":{"HIMMEL_BUILD_WIP_CAP":%s,"HIMMEL_PARKED_PR_CAP":%s}}\n' "$1" "$2" > "$HOME/.himmel/config.json"; }

open="$(pool)"
check "with no config the default caps show; a worker whose ticket has an open PR counts as parked, not as a build" "# pool-budget build=1/20 parked=2/30" "$(budget "$open")"
check "the budget line stands directly above the pool line" "# pool-budget" "$(printf '%s\n' "$open" | grep -B1 '^# pool=' | head -n 1 | cut -d' ' -f1-2)"
check "the fixture lists its fresh ticket" "LOCAL $KP-31" "$(rows "$open" | cut -f1,2 | tr '\t' ' ')"

caps 1 2
full="$(pool)"
check "counts at their caps read full" "# pool-budget build=1/1 parked=2/2 blocked=build-full,parked-full" "$(budget "$full")"
check "a full budget is advice: the rows are the same" "$(rows "$open")" "$(rows "$full")"
caps 1 1
check "counts above their caps read over-cap" "# pool-budget build=2/1 parked=2/1 blocked=build-over-cap,parked-over-cap" "$(budget "$(pool --owners "$KP-900 $KP-902")")"

caps 5 5
check "an unreadable PR list claims neither count" "# pool-budget build=?/5 parked=?/5" "$(budget "$(PR_FAIL=1 pool)")"
check "no worker source claims no build count" "# pool-budget build=?/5 parked=2/5" "$(budget "$(run --priority-pool-only)")"

printf '{"policy":{"workflowGuards":{"worktree_ceiling":true},"HIMMEL_BUILD_WIP_CAP":99999,"HIMMEL_PARKED_PR_CAP":99999}}\n' > "$HOME/.himmel/config.json"
refused="$(pool)"
case "$(budget "$refused")" in
    "# pool-budget unknown: pool-budget: "*) pass "caps the calculator refuses print unknown with its reason" ;;
    *) fail "caps the calculator refuses print unknown with its reason (got '$(budget "$refused")')" ;;
esac
check "a refused budget keeps the rows" "$(rows "$open")" "$(rows "$refused")"

caps 5 5
check "the plain listing prints no budget line" "" "$(budget "$(run --owners "$KP-900")")"
check "--resume-only prints no budget line" "" "$(budget "$(pool --resume-only)")"

printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
