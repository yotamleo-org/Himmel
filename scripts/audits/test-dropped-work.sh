#!/usr/bin/env bash
# Promise: work without a live role or a carrier is named, and a stopped audit cannot stay green.
# git-env-ok: all git operations are inside a throwaway repository.
set -uo pipefail
red=0
trap 'echo "FAIL dropped-work line $LINENO" >&2; red=1' ERR
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_DEFAULT_HASH
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/himmel-tmp.sh
. "$here/../lib/himmel-tmp.sh" || exit 1
tmp="$(himmel_tmp_mkdir audit-work)" || exit 1
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" STATION_CHECK_SEND="$tmp/send" BRANCH_OWNERS_GH="$tmp/forge" BRANCH_OWNERS_THREADS="$tmp/threads"
unset CADENCE_ALERT_FILE CADENCE_ALERT_DEDUPE_DIR CADENCE_ALERT_STREAK_DIR
mkdir -p "$HOME/.himmel/state/cp" "$tmp/status/ledger" "$tmp/status/state" "$tmp/repo"
cd "$tmp/repo" || exit 1
git init -q
git config user.name example
git config user.email example@example.invalid
git remote add origin https://github.com/example/project.git
mkdir -p scripts/audits scripts/lib scripts/luna scripts/handover/chief-kit
cp "$here"/nightly.py "$here"/dropped-work.py "$here"/chief-alert.sh scripts/audits/
cp "$here/../handover/chief-kit/branch-owners.py" scripts/handover/chief-kit/
cp "$here/../lib/git-clean.sh" scripts/lib/
cp "$here/../luna/cadence-alert.sh" scripts/luna/
git add scripts
git commit -qm base
mkdir -p .git/info
echo scripts/ >>.git/info/exclude
git switch -qc squashed
echo landed >landed
git add landed
git commit -qm change
git switch -qc trunk HEAD^
echo landed >landed
echo more >extra
git add landed extra
git commit -qm squash
git update-ref refs/remotes/origin/main HEAD
git switch -qc viapr HEAD^
echo other >other
git add other
git commit -qm viapr
git rev-parse HEAD >"$tmp/merged"
git switch -q trunk
git switch -qc held
echo open >open
git add open
git commit -qm held
held="$(git rev-parse HEAD)"
git switch -q --detach
echo mac >mac
git add mac
git commit -qm missing
lost="$(git rev-parse HEAD)"
git update-ref refs/mac/feature "$lost"
git switch -q held
echo unsaved >unsaved

printf '#!/bin/sh\necho abc >>"%s"\ncat >>"%s"\n' "$tmp/sends" "$tmp/sends" >"$tmp/send"
printf '[{"number":7,"headRefOid":"%s"},{"number":8,"headRefOid":"%s"}]\n' "$held" "$held" >"$tmp/prs"
cat >"$tmp/forge" <<'STUB'
#!/usr/bin/env python3
import json, os, re, sys
here = os.path.dirname(__file__)
if sys.argv[1] != "api":
    print(open(here + "/prs").read())
    sys.exit()
done = open(here + "/merged").read().split()
pr = {"number": 3, "merged": True, "state": "MERGED", "isCrossRepository": False,
      "baseRefName": "main", "mergeCommit": {"oid": "0" * 40}}
asked = re.findall(r'(c\d+): object\(oid: "([0-9a-f]+)"\)', sys.argv[-1])
print(json.dumps({"data": {"repository": {name: {"associatedPullRequests": {"nodes": [pr] if oid in done else []}}
                                          for name, oid in asked}}}))
STUB
printf '%s\n' '#!/bin/sh' 'echo '\''{"threads":[{"threadId":"old","state":"settled"},{"threadId":"busy","state":"running"}]}'\''' >"$tmp/threads"
chmod +x "$tmp/forge" "$tmp/threads"
printf '{"roles":{"Desk":["old"],"Build":["busy"]},"status":"%s"}\n' "$tmp/status" >"$HOME/.himmel/dropped-work.json"
printf '%s\n' '{"id":"a","owner":"Desk","state":"running"}' '{"id":"b","owner":"busy","state":"open"}' \
    '{"id":"c","owner":"Build","state":"waiting","next":"sign","ts":1}' '{"id":"d","state":"done"}' >"$tmp/status/ledger/ledger.jsonl"
printf 'pr\thead\twho\n7\t%s\tBuild\n8\t%s\tBuild\n' "$held" "$lost" >"$tmp/status/state/open-prs.tsv"
printf 'rows\thead\tfinished\tnext\nR\t%s\tyes\treview\n' "$lost" >"$tmp/status/state/finished-branches.tsv"

runner=scripts/audits/nightly.py
report="$HOME/.himmel/state/station-checks/nightly/dropped-work.json"
if python3 "$runner" --run 2>"$tmp/err"; then echo 'FAIL absent chief must leave a pending notice'; exit 1; fi
grep -q 'chief delivery pending' "$tmp/err"
jq -e '.state == "found" and .count == 6 and .report.unowned_rows == 2 and
    (.report.kinds["working copies"].first[0][1] == "save working changes") and
    (.report.kinds | tostring | contains("refs/mac/feature") and contains("PR #8") and
      contains("unchanged next step") and (contains("squashed") or contains("viapr") or contains("PR #7") | not))' "$report"
grep -q 'refs/mac/feature' "${report%.json}-all.txt"
printf '%s\n' '{"chiefs":{"a":{"mode":"t3","state":"active","primary":true,"threadId":"busy","nwo":"example/project"}}}' >"$HOME/.himmel/state/cp/chief-target.json"
python3 "$runner" --watch
python3 "$runner" --watch
[ "$(grep -c '^abc' "$tmp/sends")" = 1 ]
jq '.attempt=1 | .report.steps[] |= (.[1]=1)' "$report" >"$tmp/edit"
mv "$tmp/edit" "$report"
python3 "$runner" --run
jq -e '.count == 7 and .previous == 6' "$report"
jq -e '.report.kinds.stalled.new == 1 and ([.report.kinds[].new] | add) == 1' "$report"
jq '.complete=1 | .state="ok" | .count=0' "$report" >"$tmp/edit"
mv "$tmp/edit" "$report"
python3 "$runner" --watch
grep -q 'no complete run in two days' "$tmp/sends"

tip_tree="$(git rev-parse "$lost^{tree}")"
make_tip() {
    GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1" git commit-tree "$tip_tree" -p "$held" -p trunk -m "$2"
}
base="$(make_tip 2000-01-01T00:00:00Z 'review-round increment base')"
offset_base="$(make_tip 2000-01-01T01:00:00+01:00 'review-round increment base')"
git_version="$(git --version)"
echo "$git_version, review base $(git log -1 --format=%cI "$base")"
other_date="$(make_tip 2000-01-02T00:00:00Z 'review-round increment base')"
other_title="$(make_tip 2000-01-01T00:00:00Z 'review-round increment base revised')"
next_check() {
    jq '.attempt=1' "$report" >"$tmp/edit"
    mv "$tmp/edit" "$report"
    python3 "$runner" --run
}
jq --arg h "$held" '. + [range(10;35) | {number: ., headRefOid: $h}]' "$tmp/prs" >"$tmp/many"
mv "$tmp/many" "$tmp/prs"
next_check
all="${report%.json}-all.txt"
jq -e '.count == 34 and .report.kinds["missing work"].count == 1 and
    .report.kinds["unreferenced commits"].new == 2 and .report.kinds.unowned.new == 25' "$report"
grep -q '34 findings, 27 new: 25 unowned, 2 unreferenced commits on' "$tmp/sends"
if grep -q -e "$base" -e "$offset_base" "$all"; then echo "FAIL counted review base ($git_version)"; red=1; fi
grep -q "^unreferenced commits.*@$other_date" "$all"
grep -q "^unreferenced commits.*@$other_title" "$all"
cp "$all" "$tmp/baseline"
mv "$tmp/prs" "$tmp/saved-prs"
next_check
jq -e '.state == "incomplete"' "$report"
cmp "$tmp/baseline" "$all"
jq --arg h "$held" '. + [{number: 99, headRefOid: $h}]' "$tmp/saved-prs" >"$tmp/prs"
next_check
jq -e '.count == 35 and .previous == 34 and ([.report.kinds[].new] | add) == 1 and
    (.report.kinds.unowned | .new == 1 and (.first | length) == 20 and (.first[0][0] | startswith("PR #99 @")))' "$report"
grep -q '35 findings, 1 new: 1 unowned on' "$tmp/sends"
next_check
jq -e '([.report.kinds[].new] | add) == 0' "$report"
grep -q '35 findings, 0 new on' "$tmp/sends"

mkdir "$tmp/fsck"
cat >"$tmp/fsck/git" <<'STUB'
#!/bin/sh
if [ "$2" = fsck ]; then
    echo attempt >>"$HOME/attempts"
    if [ ! -e "$HOME/retried" ] || [ -e "$HOME/persistent" ]; then
        touch "$HOME/retried"
        exit 1
    fi
fi
exec "$REAL_GIT" "$@"
STUB
chmod +x "$tmp/fsck/git"
real_git="$(command -v git)"
rc=0
REAL_GIT="$real_git" PATH="$tmp/fsck:$PATH" python3 scripts/audits/dropped-work.py >"$tmp/result" || rc=$?
[ "$rc" = 1 ]
jq -e '.complete and .count == 35' "$tmp/result"
[ "$(grep -c attempt "$HOME/attempts")" = 2 ]
: >"$HOME/persistent"
: >"$HOME/attempts"
rc=0
REAL_GIT="$real_git" PATH="$tmp/fsck:$PATH" python3 scripts/audits/dropped-work.py >"$tmp/result" || rc=$?
[ "$rc" = 2 ]
jq -e '.complete == false and (.unread | index("Git inventory") != null)' "$tmp/result"
[ "$(grep -c attempt "$HOME/attempts")" = 2 ]

printf '%s\n' '{"id":"e","owner":"Build","state":"waiting","ts":1}' >>"$tmp/status/ledger/ledger.jsonl"
git switch -q --detach "$lost"
echo more >later
git add later
git commit -qm later
git update-ref refs/mac/feature HEAD
git switch -q held
rc=0
python3 scripts/audits/dropped-work.py >"$tmp/result" || rc=$?
[ "$rc" = 1 ]
jq -e '.steps | has("ledger:e")' "$tmp/result"
jq -e --arg head "$lost" '.steps | has($head)' "$tmp/result"
git switch -q --detach squashed
echo top >top
git add top
git commit -qm top
git update-ref refs/heads/onsquash HEAD
git switch -q held
cp "$tmp/status/state/finished-branches.tsv" "$tmp/finished"
printf 'S\t%s\tyes\treview\n' "$(git rev-parse squashed)" >>"$tmp/status/state/finished-branches.tsv"
rc=0
python3 scripts/audits/dropped-work.py >"$tmp/result" || rc=$?
[ "$rc" = 1 ]
jq -e --arg head "$(git rev-parse squashed)" '.steps | has($head) | not' "$tmp/result"
mv "$tmp/finished" "$tmp/status/state/finished-branches.tsv"
git worktree add -q --detach "$tmp/gone"
rm -rf "$tmp/gone"
rc=0
python3 scripts/audits/dropped-work.py >"$tmp/result" || rc=$?
[ "$rc" = 1 ]
jq -e '.complete and (.kinds["working copies"] | tostring | contains("prune or restore"))' "$tmp/result"
git worktree prune
git worktree add -q --detach "$tmp/bad"
echo junk >"$tmp/bad/.git"
rc=0
python3 scripts/audits/dropped-work.py >"$tmp/result" || rc=$?
[ "$rc" = 2 ]
jq -e '.complete == false and (.unread | index("a worktree") != null)' "$tmp/result"
rm -rf "$tmp/bad"
git worktree prune
for n in {10..34}; do
    printf '{"id":"n%s","owner":"nobody","state":"open"}\n' "$n" >>"$tmp/status/ledger/ledger.jsonl"
done
rc=0
python3 scripts/audits/dropped-work.py >"$tmp/result" || rc=$?
[ "$rc" = 1 ]
jq -e '.kinds.unowned | .count > 25 and (.first | length) == 20' "$tmp/result"
[ "$(grep -c '^unowned' "${report%.json}-all.txt")" = "$(jq .kinds.unowned.count "$tmp/result")" ]
tree="$(git rev-parse "HEAD^{tree}")"
behind="$(git commit-tree "$tree" -p "$held" -m 'only behind a review base')"
GIT_AUTHOR_DATE=2000-01-01T00:00:00Z GIT_COMMITTER_DATE=2000-01-01T00:00:00Z \
    git commit-tree "$tree" -p "$behind" -p trunk -m 'review-round increment base' >/dev/null
git worktree add -q --detach "$tmp/loop/w"
rm -rf "$tmp/loop"
ln -s loop "$tmp/loop"
rc=0
python3 scripts/audits/dropped-work.py >"$tmp/result" || rc=$?
[ "$rc" = 2 ]
jq -e '.complete == false and (.unread | index("a worktree") != null)' "$tmp/result"
grep -q "@$behind" "${report%.json}-partial.txt"
rm "$tmp/loop"
git worktree prune
python3 -c 'import fcntl,sys,time; f=open(sys.argv[1],"a"); fcntl.flock(f,fcntl.LOCK_EX); open(sys.argv[2],"w").close(); time.sleep(6)' "${report%.json}-scan.lock" "$tmp/scanning" &
tries=0
while [ ! -e "$tmp/scanning" ] && [ "$tries" -lt 100 ]; do
    sleep 0.1
    tries=$((tries + 1))
done
rc=0
timeout 3 python3 scripts/audits/dropped-work.py >"$tmp/result" || rc=$?
[ "$rc" = 124 ]
wait
mv "${report%.json}-all.txt" "$tmp/list"
mkdir "${report%.json}-all.txt"
rc=0
python3 scripts/audits/dropped-work.py >"$tmp/result" || rc=$?
[ "$rc" = 2 ]
jq -e '.complete == false and (.unread | index("findings list") != null)' "$tmp/result"
rmdir "${report%.json}-all.txt"
mv "$tmp/list" "${report%.json}-all.txt"
mv "$HOME/.himmel/dropped-work.json" "$tmp/config"
rc=0
python3 scripts/audits/dropped-work.py >"$tmp/result" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ]
jq -e '.complete == false' "$tmp/result"
found=0
grep -q 'not set up' "$tmp/result" "$tmp/err" || found=$?
[ "$found" = 1 ]
rm "$report"
python3 scripts/audits/dropped-work.py >"$tmp/result" 2>"$tmp/err"
grep -qx 'not set up' "$tmp/err"
jq -e '.setup == false and .complete and .count == 0' "$tmp/result"
echo '{"complete":1,"report":{"setup":false}}' >"$report"
: >"$tmp/sends"
jq '.attempt=1' "$report" >"$tmp/edit"
mv "$tmp/edit" "$report"
python3 "$runner" --run
jq -e '.state == "unset"' "$report"
[ ! -s "$tmp/sends" ]
mv "$tmp/config" "$HOME/.himmel/dropped-work.json"
printf '#!/bin/sh\nexit 1\n' >"$tmp/forge"
rc=0
python3 scripts/audits/dropped-work.py >"$tmp/result" || rc=$?
[ "$rc" = 2 ]
jq -e '.complete == false and .unread[0] == "open pull requests"' "$tmp/result"
echo '{"complete":1,"attempt":null}' >"$report"
python3 "$runner" --run
jq -e '.attempt > 1' "$report"
jq '.attempt=1' "$report" >"$tmp/edit"
mv "$tmp/edit" "$report"
python3 -c 'import fcntl,sys,time; f=open(sys.argv[1],"a"); fcntl.flock(f,fcntl.LOCK_EX); open(sys.argv[2],"w").close(); time.sleep(3)' "${report%.json}.lock" "$tmp/locked" &
tries=0
while [ ! -e "$tmp/locked" ] && [ "$tries" -lt 100 ]; do
    sleep 0.1
    tries=$((tries + 1))
done
[ -e "$tmp/locked" ] || exit 1
python3 "$runner" --run
jq -e '.attempt > 1' "$report"
wait
cat >scripts/audits/dropped-work.py <<'STUB'
import json, sys
mode = open(".mode").read().strip()
done = mode.isdigit()
print(json.dumps({"count": int(mode) if done else 0, "complete": done}))
sys.exit(int(int(mode) > 0) if done else 2)
STUB
runday() {
    echo "$1" >.mode
    python3 -c 'import runpy,sys,time; real=time.time; day=int(sys.argv[2]); time.time=lambda: real()+day*86400; sys.argv=[sys.argv[1],sys.argv[3]]; runpy.run_path(sys.argv[0], run_name="__main__")' "$runner" "$2" "${3:---run}"
}
rm -rf "$report" "$HOME/.himmel/state/cadence-alert-sent"
: >"$tmp/sends"
runday 1 10
runday incomplete 11
runday 1 12
runday incomplete 13
[ "$(grep -c 'read incomplete on' "$tmp/sends")" = 2 ]
rm -rf "$report" "$HOME/.himmel/state/cadence-alert-sent"
mv "$HOME/.himmel/state/cp/chief-target.json" "$tmp/target"
for day in 1 2 3 4 5; do
    runday "$day" "$((day + 20))" || :
done
jq -es 'map(.count) == [2,3,4]' "${report%.json}".missed-*.json
mv "$tmp/target" "$HOME/.himmel/state/cp/chief-target.json"
: >"$tmp/sends"
runday 5 25 --watch
grep -q 'nobody received from 4 daily checks on' "$tmp/sends"
rm "$report" "${report%.json}".missed-*.json
: >"$tmp/sends"
python3 "$runner" --watch
[ ! -s "$tmp/sends" ]
[ ! -e "$report" ]
echo listed >"$tmp/full"
printf '{"complete":1,"attempt":86400,"unsent":true,"report":{"all":"%s"}}\n' "$tmp/full" >"$report"
runday 1 30
echo changed >"$tmp/full"
grep -qx listed "${report%.json}.missed-1970-01-02.txt"
echo '{"complete":1,"attempt":172800,"unsent":true}' >"$report"
runday 1 31
[ -f "${report%.json}.missed-1970-01-03.json" ]
opened() {
    : >"$tmp/sends"
    rm -rf "$HOME/.himmel/state/cadence-alert-sent"
    rc=0
    python3 "$runner" --run 2>"$tmp/err" || rc=$?
    [ "$rc" = 1 ] || return 1
    grep -q 'report or lock could not be opened' "$tmp/sends" || return 1
    found=0
    grep -q Traceback "$tmp/err" || found=$?
    [ "$found" = 1 ]
}
rm "$report"
ln -s "${report##*/}" "$report"
opened
[ -L "$report" ]
rm "$report" "${report%.json}.lock"
mkdir "${report%.json}.lock"
opened
rmdir "${report%.json}.lock"
rm -f "${report%.json}".missed-*
mkdir "$tmp/bin"
printf '#!/bin/sh\nexit 1\n' >"$tmp/bin/cksum"
chmod +x "$tmp/bin/cksum"
: >"$tmp/sends"
rc=0
PATH="$tmp/bin:$PATH" bash scripts/audits/chief-alert.sh message || rc=$?
[ "$rc" != 0 ]
[ ! -s "$tmp/sends" ]
git remote set-url origin https://github.com/example/project.git/
bash scripts/audits/chief-alert.sh message
grep -q message "$tmp/sends"
[ "$red" = 0 ] || exit 1
echo "PASS dropped work, changed heads, stale step, failed reads, delivery retry and freshness"
