#!/usr/bin/env bash
# Promise: work without a live role or a carrier is named, and a stopped audit cannot stay green.
# git-env-ok: all git operations are inside a throwaway repository.
set -uo pipefail
trap 'echo "FAIL dropped-work line $LINENO" >&2; exit 1' ERR
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/himmel-tmp.sh
. "$here/../lib/himmel-tmp.sh"
tmp="$(himmel_tmp_mkdir audit-work)"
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
if python3 "$runner" --run; then echo 'FAIL absent chief must leave a pending notice'; exit 1; fi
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
printf '#!/bin/sh\nexit 1\n' >"$tmp/forge"
rc=0
python3 scripts/audits/dropped-work.py >"$tmp/result" || rc=$?
[ "$rc" = 2 ]
jq -e '.complete == false and .unread[0] == "open pull requests"' "$tmp/result"
echo "PASS dropped work, changed heads, stale step, failed reads, delivery retry and freshness"
