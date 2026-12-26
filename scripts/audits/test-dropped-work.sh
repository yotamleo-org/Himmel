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
printf '#!/bin/sh\necho %s\n' "'[{\"number\":7,\"headRefOid\":\"$held\"},{\"number\":8,\"headRefOid\":\"$held\"}]'" >"$tmp/forge"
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
    (.report.worst[0][2] == "save working changes") and
    (.report.worst | tostring | contains("refs/mac/feature") and contains("PR #8") and
      contains("unchanged next step") and (contains("squashed") or contains("PR #7") | not))' "$report"
printf '%s\n' '{"chiefs":{"a":{"mode":"t3","state":"active","primary":true,"threadId":"busy","nwo":"example/project"}}}' >"$HOME/.himmel/state/cp/chief-target.json"
python3 "$runner" --watch
python3 "$runner" --watch
[ "$(grep -c '^abc' "$tmp/sends")" = 1 ]
jq '.attempt=1 | .report.steps[] |= (.[1]=1)' "$report" >"$tmp/edit"
mv "$tmp/edit" "$report"
python3 "$runner" --run
jq -e '.count == 7 and .previous == 6' "$report"
jq '.complete=1 | .state="ok" | .count=0' "$report" >"$tmp/edit"
mv "$tmp/edit" "$report"
python3 "$runner" --watch
grep -q 'no complete run in two days' "$tmp/sends"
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
[ "$rc" = 2 ]
jq -e '.complete == false and (.unread | index("a worktree") != null)' "$tmp/result"
git worktree prune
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
printf '%s\n' 'print("{\"count\": 0, \"complete\": true}")' >scripts/audits/dropped-work.py
jq -n --argjson t "$(($(date +%s) - 90000))" '{complete:$t,attempt:1,state:"found",count:4,report:{}}' >"$report"
mv "$HOME/.himmel/state/cp/chief-target.json" "$tmp/target"
rm -rf "$HOME/.himmel/state/cadence-alert-sent"
: >"$tmp/sends"
rc=0
python3 "$runner" --run || rc=$?
[ "$rc" = 1 ]
mv "$tmp/target" "$HOME/.himmel/state/cp/chief-target.json"
python3 "$runner" --watch
grep -q 'nobody received from 1 daily checks' "$tmp/sends"
jq -es 'length == 1 and .[0].count == 4' "${report%.json}".missed-*.json
rm "${report%.json}".missed-*.json
rm -rf "$HOME/.himmel/state/cadence-alert-sent"
mv "$HOME/.himmel/state/cp/chief-target.json" "$tmp/target"
for day in 1 2 3 4; do
    jq --argjson t "$(($(date +%s) - 90000))" --argjson d "$day" \
        '.complete=$t | .attempt=($d*86400) | .state="found" | .count=$d' "$report" >"$tmp/edit"
    mv "$tmp/edit" "$report"
    python3 "$runner" --run || :
done
jq -es 'map(.count) == [2,3,4]' "${report%.json}".missed-*.json
mv "$tmp/target" "$HOME/.himmel/state/cp/chief-target.json"
: >"$tmp/sends"
python3 "$runner" --watch
grep -q 'nobody received from 4 daily checks' "$tmp/sends"
rm "$report" "${report%.json}".missed-*.json
rm -rf "$HOME/.himmel/state/cadence-alert-sent"
mv "$HOME/.himmel/state/cp/chief-target.json" "$tmp/target"
python3 "$runner" --watch || :
python3 "$runner" --run || :
mv "$tmp/target" "$HOME/.himmel/state/cp/chief-target.json"
: >"$tmp/sends"
python3 "$runner" --watch
grep -q 'nobody received' "$tmp/sends"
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
