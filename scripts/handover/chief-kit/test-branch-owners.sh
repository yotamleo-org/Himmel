#!/usr/bin/env bash
# Promise: a local branch with unshipped work that nobody owns reaches the next chief by name or by count, a source that was not read is named, and the list never stops a hand-over.
# shellcheck disable=SC2015,SC2016
# git-env-ok: every git call here runs in a scratch fixture repo under this suite's own temp dir
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY
HERE="$(cd "$(dirname "$0")" && pwd -P)"
REPO_REAL="$(cd "$HERE/../../.." && pwd -P)"
# shellcheck source=../../lib/himmel-tmp.sh
. "$REPO_REAL/scripts/lib/himmel-tmp.sh"
# shellcheck source=../../lib/flock.sh
. "$REPO_REAL/scripts/lib/flock.sh"
tmp="$(himmel_tmp_mkdir branch-owners)" || { echo "test-branch-owners: himmel_tmp_mkdir failed" >&2; exit 1; }
tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" TMPDIR="$tmp/tmp" HIMMEL_WORKTREE_LOG_DIR="$tmp/worktree-logs"; mkdir -p "$HOME" "$TMPDIR"
unset T3CODE_HOME T3_USERDATA CLAUDE_CONFIG_DIR HIMMEL_INSTALLED_PLUGINS_JSON
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY HIMMEL_BUS_NAME CHIEF_CONTEXT CHIEF_CTL_ROLE_OK HIMMEL_CP_TOKEN_FILE INVOCATION_ID
export HIMMELCTL_CACHE_DIR="$tmp/himmelctl-cache" HANDOVER_REGISTRY="$tmp/no-registry.json" BRIDGE_ROOT="$tmp/bridge"
printf '#!/usr/bin/env bash\necho "bank-preflight: worker=unknown five_hour=9.0 seven_day=91.0 extra_usage=n/a"\necho PROCEED\n' > "$tmp/facts-bank.sh"
printf '#!/usr/bin/env bash\necho "#5 [DEMO-1] stub pr (feat/x)"\n' > "$tmp/facts-prs.sh"
export HANDOFF_FACTS_BANK="$tmp/facts-bank.sh" HANDOFF_FACTS_PRS="$tmp/facts-prs.sh"
printf '[]\n' > "$tmp/no-prs.json"
export ORPHAN_PR_CHECK_PRS="$tmp/no-prs.json" CHIEF_DUTY_SWEEP_PRS="$tmp/no-prs.json"
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/must-resume-rows.sh"
mkdir -p "$tmp/no-mirror" "$tmp/releases"
export CHIEF_MUST_RESUME_ROWS="$tmp/must-resume-rows.sh" NEXT_DISPATCH_MIRROR="$tmp/no-mirror" HIMMEL_JIRA_MIRROR="$tmp/no-jira-mirror"
printf '#!/usr/bin/env bash\necho "# open-notes: complete n=0 unverified=0 merge_hidden=0 mirror_cursor_age_min=0"\n' > "$tmp/open-notes-none.sh"
printf '#!/usr/bin/env bash\necho "== STUB action-zero"\n' > "$tmp/az-stub.sh"
export HIMMEL_TEST_FIXTURE=1 CHIEF_OPEN_NOTES="$tmp/open-notes-none.sh" ACTION_ZERO_SCRIPT="$tmp/az-stub.sh"
export HIMMEL_RELEASE_STATE_DIR="$tmp/releases" HIMMEL_CONFIG_DIR="$tmp/config" TICKET_STATUS_STATE_DIR="$tmp/ticket-status-state"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t.example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t.example.invalid GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

cat > "$tmp/gh.py" <<'PY'
import json, os, re, sys
d = os.environ['FAKE_GH']
if os.path.exists(d + '/down'):
    sys.exit('HTTP 502')
a = sys.argv[1:]
if a[:2] == ['pr', 'list']:
    print(open(d + '/open.json').read())
else:
    prs = {}
    for line in open(d + '/commits'):
        if line.strip():
            head, kind, number, merge, base = line.split()
            prs.setdefault(head, []).append({'number': int(number), 'merged': kind == 'merged', 'state': 'MERGED' if kind == 'merged' else 'OPEN',
                                             'isCrossRepository': kind == 'fork', 'baseRefName': base, 'mergeCommit': {'oid': merge} if merge != '-' else None})
    asked = re.findall(r'(c\d+): object\(oid: "([0-9a-f]+)"\)', a[-1])
    with open(d + '/asked', 'a') as f:
        f.write(''.join(oid + '\n' for _, oid in asked))
    print(json.dumps({'data': {'repository': {alias: {'associatedPullRequests': {'nodes': prs.get(oid, [])}} for alias, oid in asked}}}))
PY
printf '#!/usr/bin/env bash\n[ ! -e "$FAKE_GH/jira-down" ] || { echo "jira: 503" >&2; exit 1; }\n[ ! -e "$FAKE_GH/jira-none" ] || exit 0\ncase "$*" in *"!= Done"*) [ ! -e "$FAKE_GH/jira-all-done" ] || exit 0 ;; esac\nprintf "DEMO-101\\tTask\\tTo Do\\topen one\\nDEMO-103\\tTask\\tTo Do\\topen two\\n"\n' > "$tmp/jira.sh"
printf '#!/bin/sh\n[ "$1" != owners ] || [ "$2" = --census ] || { echo "asked without delegated threads" >&2; exit 2; }\n[ ! -e "$FAKE_GH/threads-down" ] || { echo "no thread list" >&2; exit 2; }\ncat "$FAKE_GH/threads.json"\n' > "$tmp/tl.sh"
export FAKE_GH="$tmp/gh" BRANCH_OWNERS_GH="python3 $tmp/gh.py" BRANCH_OWNERS_JIRA="bash $tmp/jira.sh" BRANCH_OWNERS_THREADS="sh $tmp/tl.sh owners"
export CHIEF_TARGET_THREAD_LIST="sh $tmp/tl.sh" HIMMEL_STATE_DIR="$tmp/state" JIRA_PROJECT_KEY=DEMO
mkdir -p "$FAKE_GH"
printf '{"threads":[{"threadId":"thr-a","state":"running"},{"threadId":"thr-idle","state":"waiting"},{"threadId":"thr-old","state":"settled"}],"owned":[]}\n' > "$FAKE_GH/threads.json"
printf '[]\n' > "$FAKE_GH/open.json"; : > "$FAKE_GH/commits"; : > "$FAKE_GH/asked"

fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
has() { grep -cF -- "$1" <<< "$out" | awk '{ print ($1 > 0) ? "yes" : "no" }'; }

R="$tmp/repo"
mkdir -p "$R/scripts" "$R/docs"
git init -q -b main "$R"
for _e in "$REPO_REAL"/scripts/* "$REPO_REAL"/docs/*; do
    case "$_e" in
        "$REPO_REAL/scripts/handover"|"$REPO_REAL/scripts/lib") cp -R "$_e" "$R/scripts/" ;;
        "$REPO_REAL/docs/handover") cp -R "$_e" "$R/docs/" ;;
        "$REPO_REAL"/scripts/*) ln -s "$_e" "$R/scripts/${_e##*/}" ;;
        *) ln -s "$_e" "$R/docs/${_e##*/}" ;;
    esac
done
mkdir -p "$R/.git/info"
printf '/scripts/\n/docs/\n' >> "$R/.git/info/exclude"
BO="$R/scripts/handover/branch-owners.py"
root="$tmp/handovers"; mkdir -p "$root"
export HANDOVER_DIR="$root"

S="$R"
s() { git -C "$S" "$@"; }
publish() { s update-ref refs/remotes/origin/main main; }
base() { echo base > "$S/base.txt"; s add base.txt; GIT_COMMITTER_DATE='@1600000000 +0000' s commit -qm base; publish; }
mk() { S="$1"; git init -q -b main "$S"; base; }
sc() { printf 'x\n' >> "$S/$1.txt"; s add "$1.txt"; s commit -qm "work $1"; }
sb() { s checkout -q -b "$1" main; sc "${1##*/}"; s checkout -q main; }
sha() { s rev-parse "$1"; }
names="$tmp/names.tsv"
result() { python3 - "$BO" "$S" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location('bo', sys.argv[1]); bo = importlib.util.module_from_spec(spec); spec.loader.exec_module(bo)
print(bo.result_base(sys.argv[2]) + '.json')
PY
}
col() { crc=0; python3 "$BO" collect --repo "$S" 2>"$tmp/err" || crc=$?; }
rep() { rm -f "$names"; rc=0; out="$(python3 "$BO" report --repo "$S" --names "$names" 2>"$tmp/err")" || rc=$?; }
scan() { col; rep; }
row() { awk -F'\t' -v b="$1" '$3 == b { print $1 " " $7 }' "$names"; }
prs() { printf '[%s]\n' "$1" > "$FAKE_GH/open.json"; }
pr() { printf '{"headRefName":"%s","headRefOid":"%s","isCrossRepository":false}' "$1" "$2"; }
inpr() { printf '%s\n' "$*" > "$FAKE_GH/commits"; }
aged() { python3 - "$(result)" "$1" "${2:-$1}" <<'PY'
import json, sys, time
value = json.load(open(sys.argv[1]))
value.update(at=int(time.time()) - int(sys.argv[2]) * 3600, tried=int(time.time()) - int(sys.argv[3]) * 3600)
json.dump(value, open(sys.argv[1], 'w'))
PY
}
field() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get(sys.argv[2]))' "$(result)" "$1" 2>/dev/null; }
wait_for() { local n=0; while [ "$n" -lt 100 ]; do eval "$1" && return 0; sleep 0.2; n=$((n + 1)); done; return 1; }
settle() { ( exec 7>>"$(result | sed 's/json$/lock/')"; himmel_flock -w 20 7 ); }
renewed() { wait_for '[ "$(field at)" != "$before" ]' && settle && echo made; }

mk "$tmp/s"
rep
check "1 no list yet: the report goes on, says so and says where it will be" "$rc $(has 'is still being made') $(has "$(result)")" "0 yes yes"
check "1 and started one run in the background" "$(wait_for '[ -s "$(result)" ]' && settle && echo made)" made
rep
check "1 the next report reads it" "$(has 'is still being made') $(has 'The list is of')" "no yes"

sb feat/demo-101-alpha; sb feat/demo-101-beta; sb feat/demo-101-gamma; sb feat/demo-101-delta; sb feat/demo-101-eps
printf 'feat/demo-101-alpha\tteam a\t2026-01-01\nfeat/demo-101-beta\tteam old\nfeat/demo-101-gamma\tteam nowhere\nfeat/demo-101-eps\tteam idle\n' > "$root/branch-owners.tsv"
printf 'team a\tthr-a\nteam old\tthr-old\nteam idle\tthr-gone\nteam idle\tthr-idle\n' > "$root/branch-teams.tsv"
scan
check "2 an owner with a running thread owns" "$(row feat/demo-101-alpha)" "OWNED no"
check "2 an owner with a waiting thread owns" "$(row feat/demo-101-eps)" "OWNED no"
check "2 an owner with a settled thread is a proposal" "$(row feat/demo-101-beta)" "PROPOSED no"
check "2 an owner without a thread line is a proposal" "$(row feat/demo-101-gamma)" "PROPOSED no"
check "2 a branch without a line has no owner" "$(row feat/demo-101-delta)" "NO-OWNER no"
check "2 the section names the one without a proposal" "$(has 'feat/demo-101-delta')" yes
check "2 the section counts the proposals and names no such branch" "$(has 'team old 1') $(has 'feat/demo-101-beta')" "yes no"
check "2 the section does not name an owned branch" "$(has 'feat/demo-101-alpha')" no
printf 'feat/demo-101-delta\tteam b\n' > "$root/branch-owners-proposed.tsv"; rep
check "2 a line of the proposals file is a proposal" "$(row feat/demo-101-delta) $(has 'team b 1')" "PROPOSED no yes"
rm -f "$root/branch-owners-proposed.tsv"
s checkout -q feat/demo-101-alpha; sc again; s checkout -q main; scan
check "3 an owner line counts after a new commit" "$(row feat/demo-101-alpha)" "OWNED no"

: > "$FAKE_GH/threads-down"; rep
check "4 the thread list is not read: its last good reading counts" "$rc $(row feat/demo-101-alpha) $(row feat/demo-101-beta)" "0 OWNED no PROPOSED no"
check "4 and it is named, with its last reading and the command" "$(has 'the T3 thread list could not be read (no thread list); last read: 20') $(has 'Read it again: `python3')" "yes yes"
rm -f "$(result | sed 's/\.json$/-threads.json/')"; rep
check "4 never read: neither owned nor ownerless" "$(row feat/demo-101-alpha) $(has 'whether that owner runs is not known')" "UNCHECKED no yes"
check "4 and never is said" "$(has 'last read: never')" yes
rm -f "$FAKE_GH/threads-down"

aged 2; sb feat/demo-101-later
for down in down:GitHub jira-down:Jira; do
    : > "$FAKE_GH/${down%:*}"; col; rep
    check "5 ${down#*:} is not read: said by the run, and the report goes on" "$crc $rc" "3 0"
    check "5 ${down#*:}: the last good list stays" "$(row feat/demo-101-alpha)/$(row feat/demo-101-later) $(has '2 hours old')" "OWNED no/ yes"
    check "5 ${down#*:} is named with its last reading and the command" "$(has "${down#*:} could not be read") $(has 'last read: 20') $(has " collect --repo $S")" "yes yes yes"
    rm -f "$FAKE_GH/${down%:*}"
done
s update-ref -d refs/remotes/origin/main; col; rep
check "5 git gives no trunk: named, and the last good list stays" "$crc $(has 'git could not be read (no trunk') $(row feat/demo-101-alpha)" "3 yes OWNED no"
publish; scan
check "5 all sources read again: the new branch is there and no source is named" "$crc $(row feat/demo-101-later) $(has 'could not be read')" "0 NO-OWNER no no"
mk "$tmp/first"; sb feat/demo-101-one; : > "$FAKE_GH/down"; scan
check "5 GitHub down at the first run: listed, and the list says that a source is missing" "$(row feat/demo-101-one) $(has 'A source was missing')" "NO-OWNER no yes"
check "5 and GitHub was never read" "$(has 'GitHub could not be read (HTTP 502); last read: never')" yes
rm -f "$FAKE_GH/down"
S="$tmp/s"

scan; aged 27; before="$(field at)"; rep
check "6 a list older than 26 hours: its age is said, it is shown, and a new one is on its way" "$rc $(has '27 hours old') $(has 'A new one is still being made') $(row feat/demo-101-delta)" "0 yes yes NO-OWNER no"
check "6 and a run was started" "$(renewed)" made
scan; aged 25; before="$(field at)"; rep
check "6 a list of 25 hours is not old" "$(has 'is still being made')" no
file="$(result)"; cp "$file" "$tmp/good.json"
for broken in '{"at": 1, "rows": [["DEMO-1' '{"at": "x", "rows": 5}'; do
    printf '%s' "$broken" > "$file"; rep
    check "7 an unreadable result counts as missing" "$rc $(has 'is still being made')" "0 yes"
    wait_for '[ "$(field complete)" = True ]'; settle
done
check "7 no half-written file is left beside the result" "$(find "$tmp/state" -name '*.json.*' | wc -l | tr -d ' ')" 0

lock="${file%.json}.lock"
( exec 7>>"$lock"; himmel_flock -n 7 || exit 1; : > "$tmp/held"; exec sleep 60 ) & holder=$!
wait_for '[ -e "$tmp/held" ]'; aged 30; before="$(field at)"; col
check "8 a second run while one holds the lock makes nothing" "$crc $(grep -c 'another run' "$tmp/err") $([ "$(field at)" = "$before" ] && echo same)" "0 1 same"
kill -9 "$holder"; wait "$holder" 2>/dev/null; col
check "8 a lock whose process is gone does not block" "$crc $([ "$(field at)" = "$before" ] || echo new)" "0 new"

bg() { python3 "$BO" collect --background --repo "$S"; }
scan; aged 23; check "9 the daily start leaves a list of 23 hours" "$(bg)" "branch-owners: not due"
aged 25; before="$(field at)"
check "9 and renews one of 25 hours" "$(bg) $(renewed)" "branch-owners: a run was started made"
aged 25 0; check "9 a run that failed less than an hour ago is not repeated" "$(bg)" "branch-owners: not due"
mkdir -p "$tmp/unit"; printf '#!/bin/sh\necho "$*" >> "%s/unit/args"\n' "$tmp" > "$tmp/unit/systemd-run"; chmod +x "$tmp/unit/systemd-run"
aged 25; INVOCATION_ID=x PATH="$tmp/unit:$PATH" bg >/dev/null
check "9 inside a systemd unit the run gets a unit of its own" "$(grep -c -- '--user --collect .*nice -n 19 .*branch-owners.py collect --repo' "$tmp/unit/args")" 1

mk "$tmp/v"
sb feat/demo-101-squashed; s merge -q --squash feat/demo-101-squashed >/dev/null; s commit -qm squashed; publish
sb feat/demo-101-merged; sb feat/demo-101-stacked; sb feat/demo-101-fork; sb feat/demo-101-before-rename; sb feat/demo-101-held; sb feat/demo-101-forked; sb feat/demo-103-open; sb feat/demo-101-pushed
inpr "$(sha feat/demo-101-merged) merged 7 $(sha main) main
$(sha feat/demo-101-stacked) merged 8 $(sha main) feat/other
$(sha feat/demo-101-fork) fork 9 - main
$(sha feat/demo-101-held) open 10 - main"
prs "$(pr feat/demo-103-open "$(sha feat/demo-103-open)"),$(pr feat/demo-101-other-name "$(sha feat/demo-101-before-rename)"),$(pr feat/demo-101-pushed "$(sha feat/demo-101-pushed)"),$(pr feat/demo-101-forked "$(sha feat/demo-101-forked)" | sed 's/false/true/')"
s checkout -q feat/demo-101-pushed; sc pushed; s checkout -q main
sb feat/demo-102-closed; sb feat/newdemo-102-other; sb chore/no-ticket
s checkout -q -b fix/demo-103-clash main; echo theirs >> "$S/base.txt"; s commit -qam theirs; s checkout -q main; echo ours >> "$S/base.txt"; s commit -qam ours; publish
loose="$(s count-objects | cut -d' ' -f1)"; : > "$FAKE_GH/asked"; scan
check "10 squash-merged: not listed" "$(row feat/demo-101-squashed)" ""
check "10 inside a merged PR: not listed" "$(row feat/demo-101-merged)" ""
check "10 merged into another branch: listed" "$(row feat/demo-101-stacked)" "NO-OWNER no"
check "10 only in a fork's PR: listed" "$(row feat/demo-101-fork)" "NO-OWNER no"
check "10 a fork's open PR with the branch's name: listed" "$(row feat/demo-101-forked)" "NO-OWNER no"
check "10 GitHub finds the head in an open PR: not listed" "$(row feat/demo-101-held)" ""
check "10 open PR: not listed" "$(row feat/demo-103-open)" ""
check "10 a renamed branch whose head an open PR holds: not listed" "$(row feat/demo-101-before-rename)" ""
check "10 commits after the push of an open PR: listed" "$(row feat/demo-101-pushed)" "NO-OWNER no"
check "10 no ticket: listed" "$(row chore/no-ticket)" "NO-OWNER no"
check "10 another project's key that ends in ours is no closed ticket" "$(row feat/newdemo-102-other)" "NO-OWNER no"
check "10 a conflicting branch: listed" "$(row fix/demo-103-clash)" "NO-OWNER no"
check "10 the merge test writes no object into the repository" "$(s count-objects | cut -d' ' -f1)" "$loose"
check "10 d a branch of a closed ticket is named in the names file and only counted in the section" "$(row feat/demo-102-closed) $(has 'feat/demo-102-closed') $(has '1 more belong to closed tickets')" "CLOSED no no yes"
check "10 the first run asks GitHub about the merged head" "$(grep -c "$(sha feat/demo-101-merged)" "$FAKE_GH/asked")" 1
first="$(cat "$names")"; : > "$FAKE_GH/asked"; scan
check "10 a second run from the cache gives the same list and asks no more about the merged head" "$([ "$(cat "$names")" = "$first" ] && echo same) $(grep -c "$(sha feat/demo-101-merged)" "$FAKE_GH/asked")" "same 0"
: > "$FAKE_GH/jira-all-done"; scan
check "10 no open ticket in the project: read, and its branches are closed" "$crc $(row feat/demo-101-stacked)" "0 CLOSED no"
rm -f "$FAKE_GH/jira-all-done"; : > "$FAKE_GH/jira-none"; col
check "10 no ticket at all: Jira counts as not read" "$crc $(grep -c 'NOT READ: Jira' "$tmp/err")" "3 1"
rm -f "$FAKE_GH/jira-none"
JIRA_PROJECT_KEY='' scan
check "10 no Jira key: a note, no source missing, no branch closed" "$crc $(has 'JIRA_PROJECT_KEY is not set') $(row feat/demo-102-closed)" "0 yes NO-OWNER no"
s worktree add -q "$tmp/wt-open" feat/demo-103-open; echo x > "$tmp/wt-open/new.txt"; scan
check "10 uncommitted work behind an open PR: listed" "$(row feat/demo-103-open)" "NO-OWNER yes"
prs ''; : > "$FAKE_GH/commits"

mk "$tmp/a"
sb feat/demo-101-back; s merge -q --squash feat/demo-101-back >/dev/null; s commit -qm 'back (#21)'; squash="$(sha main)"
sb feat/demo-101-numbered; s merge -q --squash feat/demo-101-numbered >/dev/null; s commit -qm 'numbered (#22)'
sb feat/demo-101-true; s merge -q --no-ff -m 'Merge pull request #23' feat/demo-101-true; true_merge="$(sha main)"
sb feat/demo-101-kept; s merge -q --no-ff -m 'Merge pull request #24' feat/demo-101-kept
sb feat/demo-101-forward; s merge -q --ff-only feat/demo-101-forward; forward="$(sha main)"
publish
inpr "$(sha feat/demo-101-back) merged 21 $squash main
$(sha feat/demo-101-numbered) merged 22 $(s rev-parse "$true_merge^") main"
scan
check "11 a merged PRs: none is listed" "$(row feat/demo-101-back)$(row feat/demo-101-numbered)$(row feat/demo-101-true)$(row feat/demo-101-kept)" ""
s revert --no-edit "$squash" >/dev/null; reverting="$(sha main)"
s rm -q demo-101-numbered.txt; s commit -qm 'Revert "numbered (#22)" (#25)'
s revert --no-edit -m 1 "$true_merge" >/dev/null; s revert --no-edit "$forward" >/dev/null; publish; scan
check "11 a taken back by its squash commit: listed" "$(row feat/demo-101-back)" "NO-OWNER no"
check "11 a taken back by its number: listed" "$(row feat/demo-101-numbered)" "NO-OWNER no"
check "11 a taken back merge commit: listed" "$(row feat/demo-101-true)" "NO-OWNER no"
check "11 a taken back after a fast-forward: listed" "$(row feat/demo-101-forward)" "NO-OWNER no"
check "11 a the merge that stayed: not listed" "$(row feat/demo-101-kept)" ""
s revert --no-edit "$reverting" >/dev/null; sc demo-101-back; publish; scan
check "11 a the taking back was taken back, and the trunk went on: not listed" "$(row feat/demo-101-back)" ""

mk "$tmp/w"
declare -a at=(); heads=''; for n in 31 32 33 34 35 36 37; do
    sb "feat/demo-101-r$n"; s merge -q --squash "feat/demo-101-r$n" >/dev/null; s commit -qm "r$n (#$n)"
    at[n]="$(sha main)"; heads="$heads$(sha "feat/demo-101-r$n") merged $n $(sha main) main
"
done
inpr "$heads"; publish; scan
check "11 b merged PRs: none is listed" "$(grep -c 'demo-101-r3' "$names")" 0
taken() { s rm -q "$1"; s commit -qm "$2" -m "$3"; }
taken demo-101-r31.txt 'revert(app): [DEMO-101] withdraw r31 (#41)' "What was merged in #31 (\`${at[31]:0:9}\`) is withdrawn.

This reverts the whole squash."
taken demo-101-r32.txt 'chore: two back (#42)' "Reverts #99 and #32"
taken demo-101-r33.txt 'chore: ids (#43)' "This reverts commits ${at[32]:0:10} and ${at[33]}."
taken demo-101-r34.txt 'chore: from the PR page (#44)' "Reverts acme/app#34

This reverts commit $(sha feat/demo-101-r34)."
taken demo-101-r35.txt 'Revert "r35 (#35)" (#45)' "Reverts acme/app#35"
sc demo-101-r35; s commit -q --allow-empty -m 'Revert "Revert "r35 (#35)" (#45)" (#46)' -m "Reverts acme/app#45"
s commit -q --allow-empty -m 'fix: the revert notice names #36 (#47)' -m 'It mentions a revert, and takes nothing back.'
s commit -q --allow-empty -m 'chore: follow upstream (#48)' -m 'Reverts other/lib#41'
publish; scan
check "11 b a title 'revert(...)' that names the PR in prose: listed" "$(row feat/demo-101-r31)" "NO-OWNER no"
check "11 b the second number on the line: listed" "$(row feat/demo-101-r32)" "NO-OWNER no"
check "11 b the second commit on the line: listed" "$(row feat/demo-101-r33)" "NO-OWNER no"
check "11 b a number, and further down an inner commit: listed" "$(row feat/demo-101-r34)" "NO-OWNER no"
check "11 b a revert that was reverted on the PR page: not listed" "$(row feat/demo-101-r35)" ""
check "11 b a commit that only speaks of a revert takes nothing back" "$(row feat/demo-101-r36)$(row feat/demo-101-r37)" ""

mk "$tmp/w2"
s remote add origin https://github.com/acme/app.git
sb feat/demo-101-m50; s merge -q --no-ff -m 'Merge pull request #50' feat/demo-101-m50
sb feat/demo-101-ff51; s merge -q --ff-only feat/demo-101-ff51; ff51="$(sha main)"
sb feat/demo-101-keep52; s merge -q --squash feat/demo-101-keep52 >/dev/null; s commit -qm 'keep52 (#52)'; keep52="$(sha main)"
echo later >> "$S/demo-101-keep52.txt"; s commit -qam 'edit keep52'
sb feat/demo-101-conv53; s merge -q --squash feat/demo-101-conv53 >/dev/null; s commit -qm 'conv53 (#53)'; conv53="$(sha main)"
sb feat/demo-101-moved59; s merge -q --squash feat/demo-101-moved59 >/dev/null; s commit -qm 'moved59 (#59)'; moved59="$(sha main)"
sb feat/demo-101-lower63; s merge -q --squash feat/demo-101-lower63 >/dev/null; s commit -qm 'lower63 (#63)'; lower63="$(sha main)"
inpr "$(sha feat/demo-101-ff51) merged 51 $ff51 main
$(sha feat/demo-101-keep52) merged 52 $keep52 main
$(sha feat/demo-101-conv53) merged 53 $conv53 main
$(sha feat/demo-101-moved59) merged 59 $moved59 main
$(sha feat/demo-101-lower63) merged 63 $lower63 main"
taken demo-101-moved59.txt 'chore: undo moved (#60)' 'Reverts oldacme/app#59'
taken demo-101-lower63.txt 'chore: undo lower (#64)' 'Reverts #63'
s commit -q --allow-empty -m 'chore: prose (#65)' -m 'reverts #64 only in part'
taken demo-101-m50.txt 'chore: undo merge (#54)' 'Reverts #50'
taken demo-101-ff51.txt 'chore: undo ff (#55)' 'Reverts #51'
s commit -q --allow-empty -m 'chore: upstream note (#56)' -m 'Reverts other/lib#52'
taken demo-101-conv53.txt 'Revert "conv53 (#53)" (#57)' 'Reverts acme/app#53'
printf 'reapplied\n' > "$S/demo-101-conv53.txt"; s add demo-101-conv53.txt
s commit -qm 'revert(app): take back #57 (#58)' -m 'Reverts acme/app#57'
sb feat/demo-101-m66; s merge -q --no-ff -m 'Merge pull request #66' feat/demo-101-m66
sb feat/demo-101-undo67; s merge -q --no-ff -m 'Merge pull request #67' -m 'Reverts #66' feat/demo-101-undo67
s commit -q --allow-empty -m 'chore: restore (#68)' -m 'Reverts #67'
sb feat/demo-101-talk71; s merge -q --no-ff -m 'chore: notes on Merge pull request #71' feat/demo-101-talk71
s commit -q --allow-empty -m 'chore: drop (#72)' -m 'Reverts #71'
publish; scan
check "11 c a merge-commit revert that was itself taken back: not listed" "$(row feat/demo-101-m66)" ""
check "11 c a merge subject that only mentions a merged PR takes no branch with it" "$(row feat/demo-101-talk71)" ""
check "11 c merge commit reverted by PR number only: listed" "$(row feat/demo-101-m50)" "NO-OWNER no"
check "11 c fast-forward reverted by PR number only: listed" "$(row feat/demo-101-ff51)" "NO-OWNER no"
check "11 c foreign owner/repo#n revert does not list our PR" "$(row feat/demo-101-keep52)" ""
check "11 c conventional revert with own repo prefix voids earlier revert" "$(row feat/demo-101-conv53)" ""
check "11 c a revert under the repository's former owner still counts" "$(row feat/demo-101-moved59)" "NO-OWNER no"
check "11 c prose that starts with a lowercase 'reverts' takes no revert back" "$(row feat/demo-101-lower63)" "NO-OWNER no"
prs ''; : > "$FAKE_GH/commits"

mk "$tmp/b"
s checkout -q -b feat/demo-101-old main; printf 'x\n' > "$S/old.txt"; s add old.txt; GIT_COMMITTER_DATE='@1650000000 +0000' s commit -qm old
s checkout -q -b feat/demo-101-setback main; sc newer; printf 'y\n' > "$S/back.txt"; s add back.txt; GIT_COMMITTER_DATE='@1000000000 +0000' s commit -qm setback; s checkout -q main
s branch feat/demo-103-trunk main; s worktree add -q "$tmp/wt-trunk" feat/demo-103-trunk; echo x > "$tmp/wt-trunk/new.txt"
s checkout -q -b feat/demo-103-shipped main; s checkout -q main; s worktree add -q "$tmp/wt-shipped" feat/demo-103-shipped; echo more >> "$tmp/wt-shipped/base.txt"
s worktree add -q --detach "$tmp/wt-dirty" main; echo x > "$tmp/wt-dirty/new.txt"
s worktree add -q --detach "$tmp/wt-clean" main
s worktree add -q --detach "$tmp/wt-det" main; echo x > "$tmp/wt-det/det.txt"; git -C "$tmp/wt-det" add det.txt; git -C "$tmp/wt-det" commit -qm detached
s config status.showUntrackedFiles no; s tag feat/demo-103-trunk main; scan
check "12 b uncommitted work on a branch that is on the trunk: listed" "$(row feat/demo-103-shipped)" "NO-OWNER yes"
check "12 b an untracked file, hidden by a setting, on a branch with a tag of its name: listed" "$(row feat/demo-103-trunk)" "NO-OWNER yes"
check "12 b uncommitted work in a detached worktree on the trunk: listed" "$(row "detached:$tmp/wt-dirty")" "NO-OWNER yes"
check "12 b the section says that it is uncommitted" "$(has 'feat/demo-103-trunk (uncommitted work)')" yes
check "12 a clean detached worktree on the trunk: not listed" "$(row "detached:$tmp/wt-clean")" ""
check "12 commits in a clean detached worktree: listed" "$(row "detached:$tmp/wt-det")" "NO-OWNER no"
check "12 c an old branch: listed like a new one" "$(row feat/demo-101-old)" "NO-OWNER no"
check "12 c a commit date that was set back: listed" "$(row feat/demo-101-setback)" "NO-OWNER no"
bad="$(git -C "$tmp/wt-trunk" rev-parse --absolute-git-dir)/index"; mv "$bad" "$tmp/index.kept"; printf 'broken\n' > "$bad"; scan
check "12 git status fails in a worktree: its branch is listed and says so" "$crc $(row feat/demo-103-trunk) $(has '(uncommitted work could not be read)')" "0 NO-OWNER unread yes"
mv "$tmp/index.kept" "$bad"
mv "$tmp/wt-shipped" "$tmp/gone-shipped"; mv "$tmp/wt-det" "$tmp/gone-det"; scan
check "12 a worktree whose folder is out of reach: its branch is listed and says so" "$crc $(row feat/demo-103-shipped)" "0 NO-OWNER unread"
check "12 and so are the commits of a detached one" "$(row "detached:$tmp/wt-det")" "NO-OWNER unread"
mv "$tmp/gone-shipped" "$tmp/wt-shipped"; mv "$tmp/gone-det" "$tmp/wt-det"
s checkout -q -b chore/odd-title main; echo x > "$S/odd.txt"; s add odd.txt; s commit -q -m "$(printf 'odd\342\200\250title')"; s checkout -q main; scan
check "12 a line separator in a title does not stop the list" "$crc $(row chore/odd-title)" "0 NO-OWNER no"
sc trunkonly; scan
check "12 commits on the local trunk that origin lacks: listed" "$(row main)" "NO-OWNER no"

S="$tmp/dev";git init -q -b develop "$S"; echo base > "$S/base.txt"; s add base.txt; s commit -qm base; s update-ref refs/remotes/origin/develop develop
s symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/develop
s checkout -q -b feat/demo-101-dev develop; sc dev; s checkout -q develop; scan
check "13 a trunk with another name" "$crc $(row feat/demo-101-dev)/$(row develop)" "0 NO-OWNER no/"

S="$R"; base
sb feat/demo-101-mine; sb feat/demo-101-nobody
printf 'feat/demo-101-mine\tteam a\n' > "$root/branch-owners.tsv"
C="$R/scripts/handover/chief/chief.sh"
chief() { ( cd "$R" && USER_SLUG=tester CHIEF_WORK_DIR="$tmp/work" bash "$C" "$@" ); }
CT="$R/scripts/handover/chief-kit/chief-target.sh"
newdoc() { bucket="$1"; chief new --bucket "$bucket" >/dev/null 2>&1; dir="$root/tester/$bucket"; doc="$(ls "$dir"/DEMO-nextleg-*A-chief.md)"; }
next() { rc=0; out="$(chief next --bucket "${2:-$bucket}" --doc "$doc" 2>&1)" || rc=$?; succ="$(ls "$root/tester/${2:-$bucket}"/DEMO-nextleg-*B-chief.md 2>/dev/null)"; }
reg() { rc=0; out="$(CP_STATE_DIR="$tmp/cp-$1" bash "$CT" register --chief c1 --nwo acme/app --mode t3 --thread thr-a --doc "$doc" 2>&1)" || rc=$?; }
names_in() { grep -c "$1" "$2" 2>/dev/null | awk '{ print ($1 > 0) ? "yes" : "no" }'; }

newdoc one; next
check "14 next goes on while there is no list yet" "$rc $([ -n "$succ" ] && echo doc)" "0 doc"
check "14 the first task of the successor says that the list is still coming" "$(names_in '^## First task: give these branches an owner' "$succ") $(names_in 'is still being made' "$succ")" "yes yes"
wait_for '[ -s "$(result)" ]'; settle
newdoc two; next two dst
check "15 next goes on with a branch nobody owns" "$rc" 0
check "15 the successor's document names it, also in another bucket" "$(names_in '  - feat/demo-101-nobody' "$succ")" yes
check "15 the HANDOFF names it" "$(names_in '  - feat/demo-101-nobody' "$dir"/*A-chief-HANDOFF.md)" yes
check "15 neither names the owned one" "$(names_in 'feat/demo-101-mine' "$succ") $(names_in 'feat/demo-101-mine' "$dir"/*A-chief-HANDOFF.md)" "no no"
check "15 the names file is beside the record and holds both" "$(awk -F'\t' '/feat\/demo-101/ { print $1 }' "$dir"/*-BRANCHES.tsv | sort | tr '\n' ' ')" "NO-OWNER OWNED "
check "15 the first task stands before the current direction" "$(grep -E '^## (First task|Current direction)' "$succ" | head -n 1)" "## First task: give these branches an owner"
reg two
check "16 registration goes on and prints the section" "$rc $(has 'registered c1') $(has '  - feat/demo-101-nobody')" "0 yes yes"
check "16 e registration reads the same owner file as next" "$(has 'feat/demo-101-mine')" no
printf 'feat/demo-101-nobody\tteam a\n' >> "$root/branch-owners.tsv"; reg three
check "16 e one line in the handover root answers registration" "$(has 'feat/demo-101-nobody') $(has '0 of 2 local branches')" "no yes"
newdoc three; next
check "16 e and next" "$rc $(names_in 'feat/demo-101-nobody' "$succ") $(names_in '^## Local branches with unshipped work' "$succ")" "0 no yes"

g_origin() { git -C "$R" remote remove origin 2>/dev/null; git -C "$R" remote add origin "$1"; publish; }
g_origin https://github.com/other/thing.git; reg four
check "17 a foreign --nwo gets no list" "$rc $(has 'local branches: skipped') $(has '## ')" "0 yes no"
g_origin https://github.com/Acme/App.git; reg five
check "17 the repository that --nwo names gets it" "$rc $(has '## Local branches')" "0 yes"
git -C "$R" remote remove origin; publish

mv "$BO" "$tmp/bo.kept"; printf 'raise SystemExit(5)\n' > "$BO"
newdoc four; next
check "18 the script fails: next warns and goes on" "$rc $(has 'warning: the list of local branches could not be made')" "0 yes"
check "18 and the successor learns it, with the command" "$(names_in '^The list could not be made' "$succ") $(names_in 'branch-owners.py report --repo' "$succ")" "yes yes"
reg six
check "18 the script fails: registration warns and goes on" "$rc $(has 'registered c1') $(has 'warning: the list of local branches could not be made')" "0 yes yes"
mv "$tmp/bo.kept" "$BO"

mk "$tmp/rows"
for b in held gone-thread merged-row; do sb "feat/demo-101-$b"; done
for b in held gone-thread; do
    s worktree add -q "$tmp/tree-$b" "feat/demo-101-$b"
    printf 'thread %s\n' "$([ "$b" = held ] && echo thr-a || echo thr-old)" > "$(git -C "$tmp/tree-$b" rev-parse --absolute-git-dir)/himmel-owner"
done
rm -f "$root/branch-owners.tsv" "$root/branch-teams.tsv" "$root/branch-owners-proposed.tsv"
scan
check "19 no database: the rows change nothing" "$(row feat/demo-101-held) $(row feat/demo-101-gone-thread)" "NO-OWNER no NO-OWNER no"
dbenv() { HIMMEL_TMP_ROOT="$tmp" HIMMEL_STATE_DB_DIR="$tmp/db" "$@"; }
dbenv node "$REPO_REAL/scripts/state/himmel-state.mjs" enable >/dev/null
check "19 the fixture database is there" "$([ -s "$tmp/db/himmel-state.db" ] && echo yes)" yes
dbenv rep
check "19 an empty database changes nothing" "$(row feat/demo-101-held) $(row feat/demo-101-gone-thread)" "NO-OWNER no NO-OWNER no"
dbenv node --input-type=module -e '
const [, tool, repo, head] = process.argv.slice(1);
const { sync } = await import(tool);
sync({ repo, seed: new Map([["feat/demo-101-merged-row", { head, state: "merged" }]]), scan: () => {} });
' "$tmp" "$R/scripts/state/tree-rows.mjs" "$S" "$(sha feat/demo-101-merged-row)"
check "19 the row of unshipped work says merged" "$(dbenv node "$R/scripts/state/tree-rows.mjs" list --state merged | cut -f 3 | grep -cx feat/demo-101-merged-row)" 1
dbenv scan
check "19 a row whose thread runs owns the branch without a line" "$(row feat/demo-101-held)" "OWNED no"
check "19 a row whose thread is settled does not" "$(row feat/demo-101-gone-thread)" "NO-OWNER no"
check "19 a row that says merged does not take unshipped work off the list" "$(row feat/demo-101-merged-row)" "NO-OWNER no"
sb feat/demo-101-landed
for b in landed merged-row; do s worktree add -q "$tmp/tree-$b" "feat/demo-101-$b"; done
s remote add origin https://github.com/Acme/Rows.git
printf '# nwo=Acme/Rows\n# scope=all\nAcme/Rows\tfeat/demo-101-landed\tmerged\t%s\n# complete rows=1\n' "$(sha feat/demo-101-landed)" > "$tmp/pr-cache"
prc=0; (cd "$S" && GIT_ALLOW_PROTOCOL="file" dbenv bash "$R/scripts/worktree.sh" prune --pr-cache "$tmp/pr-cache" --apply) >"$tmp/prune.out" 2>&1 || prc=$?
s remote remove origin; publish
check "19 the clean-up removes the tree whose pull request is merged" "$prc $([ -d "$tmp/tree-landed" ] && echo kept || echo gone)" "0 gone"
check "19 and keeps the tree and branch whose row alone says merged" "$(s rev-parse -q --verify feat/demo-101-merged-row >/dev/null && echo kept) $([ -d "$tmp/tree-merged-row" ] && echo kept)" "kept kept"
[ -d "$tmp/tree-landed" ] && cat "$tmp/prune.out"
touch "$FAKE_GH/threads-down"; rm -f "$(result | sed 's/\.json$/-threads.json/')"
dbenv rep
check "19 the threads were never read: a held branch is unchecked" "$(row feat/demo-101-held)" "UNCHECKED no"
rm -f "$FAKE_GH/threads-down"
printf 'not a database\n' > "$tmp/db/himmel-state.db"
dbenv rep
check "19 an unreadable database changes nothing" "$rc $(row feat/demo-101-held)" "0 NO-OWNER no"

OLD_BO="$R/scripts/handover/chief-kit/branch-owners.py"
fwd_rep_rc=0
fwd_rep_out="$(python3 "$OLD_BO" report --repo "$S" --names "$names" 2>"$tmp/err")" || fwd_rep_rc=$?
check "20 old chief-kit/branch-owners.py CLI works through the forwarder" "$fwd_rep_rc $(grep -c '^## ' <<<"$fwd_rep_out")" "0 1"
fwd_imp="$(python3 - "$OLD_BO" "$S" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location('bo_old', sys.argv[1]); bo = importlib.util.module_from_spec(spec); spec.loader.exec_module(bo)
print(bo.result_base(sys.argv[2]) + '.json')
PY
)"
check "20 old chief-kit/branch-owners.py module import exposes result_base" "$fwd_imp" "$(result)"
mkdir -p "$tmp/fwd/chief-kit"
cp "$OLD_BO" "$tmp/fwd/chief-kit/branch-owners.py"
printf '%s\n' 'import sys; print("forwarded:" + "|".join(sys.argv[1:]), end=""); sys.exit(7)' > "$tmp/fwd/branch-owners.py"
fwd_rc=0; fwd_out="$(python3 "$tmp/fwd/chief-kit/branch-owners.py" report --repo 'x y' 2>&1)" || fwd_rc=$?
check "20 chief-kit/branch-owners.py forwards arguments and exit to ../branch-owners.py" "$fwd_rc:$fwd_out" "7:forwarded:report|--repo|x y"
mv "$tmp/fwd/branch-owners.py" "$tmp/outside-bo.py"
ln -s "$tmp/outside-bo.py" "$tmp/fwd/branch-owners.py"
esc_rc=0; esc_out="$(python3 "$tmp/fwd/chief-kit/branch-owners.py" report --repo "$S" 2>&1)" || esc_rc=$?
check "20 chief-kit/branch-owners.py refuses a ../branch-owners.py symlink outside its folder" "$esc_rc:$(grep -cF 'is not a file beside chief-kit' <<<"$esc_out")" "1:1"

echo
[ "$fails" -eq 0 ] && echo "test-branch-owners: all rows ok" || { echo "test-branch-owners: $fails FAILED"; exit 1; }
