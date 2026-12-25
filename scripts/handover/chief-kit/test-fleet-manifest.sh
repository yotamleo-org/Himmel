#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()/contains(), as in test-append-results.sh
# scripts/handover/chief-kit/test-fleet-manifest.sh - suite for
# fleet-manifest.sh, the chief's one writer for its fleet
# manifest (the JSON `tick.sh --workers-from` reads every sample):
#   1. add to a missing manifest creates it (schema 1, doc + N-label entry)
#   2. add is idempotent; a second worker appends in order; list prints docs
#   3. remove by label and by doc; removing an absent worker is not an error
#   4. a relative doc is refused (tick would resolve it against a different root)
#   5. keys the writer does not own survive a rewrite (room for a wider worker manifest)
#   6. list on a missing or invalid manifest fails (a bad worker entry included);
#      add refuses to clobber an invalid one
#   6b. add refuses a doc with whitespace or a glob character (tick word-splits)
#   7. concurrent adds (two dispatches at once) lose no entry
#
# Hermetic: temp dir only. PLATFORM GUARD: the
# chief kit is Linux-only (util-linux flock). bash 3.2-safe.
KP=HIMMEL
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/fleet-manifest.sh"

if ! command -v flock >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; then
    echo "skip - test-fleet-manifest.sh: needs flock and jq (the chief kit is Linux-only)"
    exit 0
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/fleet-manifest-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd)"
fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

m="$tmp/console.fleet.json"
d1="$tmp/ACME-1-N61-a-2026-09-30-RESUME.md"
d2="$tmp/ACME-2-N65-b-2026-09-30-RESUME.md"

bash "$SCRIPT" add "$m" --lane native "$d1" >/dev/null 2>&1; rc=$?
check '1. add to a missing manifest succeeds' 0 "$rc"
check '1. the new manifest is schema 1' 1 "$(jq -r '.schema' "$m" 2>/dev/null)"
check '1. the entry carries the absolute doc' "$d1" "$(jq -r '.workers[0].doc' "$m" 2>/dev/null)"
check '1. the entry carries the worker-identity label' N61 "$(jq -r '.workers[0].label' "$m" 2>/dev/null)"
check '1. the entry carries an added timestamp' yes "$(jq -e '.workers[0].added | test("^[0-9]{4}-")' "$m" >/dev/null 2>&1 && echo yes)"

bash "$SCRIPT" add "$m" --lane native "$d1" >/dev/null 2>&1
bash "$SCRIPT" add "$m" --lane native "$d2" >/dev/null 2>&1
check '2. a repeated add does not duplicate a worker' 2 "$(jq '.workers | length' "$m" 2>/dev/null)"
check '2. list prints the docs in manifest order' "$d1
$d2" "$(bash "$SCRIPT" list "$m" 2>/dev/null)"

bash "$SCRIPT" remove "$m" N61 >/dev/null 2>&1; rc=$?
check '3. remove by label succeeds' 0 "$rc"
check '3. remove by label drops only that worker' "$d2" "$(bash "$SCRIPT" list "$m" 2>/dev/null)"
bash "$SCRIPT" remove "$m" "$d2" >/dev/null 2>&1
check '3. remove by doc empties the worker set' 0 "$(jq '.workers | length' "$m" 2>/dev/null)"
check '3. an empty manifest lists nothing and succeeds' "0:" "$(out="$(bash "$SCRIPT" list "$m" 2>/dev/null)"; echo "$?:$out")"
bash "$SCRIPT" remove "$m" N99 >/dev/null 2>&1; rc=$?
check '3. removing a worker that is not listed is not an error' 0 "$rc"

bash "$SCRIPT" add "$m" --lane native relative/ACME-3-N70-c.md >/dev/null 2>&1; rc=$?
check '4. a relative doc is a usage error (rc 2)' 2 "$rc"
check '4. and writes nothing' 0 "$(jq '.workers | length' "$m" 2>/dev/null)"

printf '{"schema":1,"chains":{"c1":["N61"]},"workers":[{"doc":"%s","label":"N61","lane":"opus"}]}\n' "$d1" > "$m"
bash "$SCRIPT" add "$m" --lane native "$d2" >/dev/null 2>&1
check '5. a top-level key the writer does not own survives' '["N61"]' "$(jq -c '.chains.c1' "$m" 2>/dev/null)"
check '5. a per-worker key the writer does not own survives' opus "$(jq -r '.workers[0].lane' "$m" 2>/dev/null)"

bash "$SCRIPT" list "$tmp/none.fleet.json" >/dev/null 2>&1; rc=$?
check '6. list on a missing manifest fails' 1 "$rc"
printf 'not json\n' > "$tmp/bad.fleet.json"
bash "$SCRIPT" list "$tmp/bad.fleet.json" >/dev/null 2>&1; rc=$?
check '6. list on an invalid manifest fails' 1 "$rc"
bash "$SCRIPT" add "$tmp/bad.fleet.json" --lane native "$d1" >/dev/null 2>&1; rc=$?
check '6. add refuses an invalid manifest' 1 "$rc"
check '6. and leaves it untouched' 'not json' "$(cat "$tmp/bad.fleet.json")"
printf '{"schema":2,"workers":[]}\n' > "$tmp/v2.fleet.json"
bash "$SCRIPT" list "$tmp/v2.fleet.json" >/dev/null 2>&1; rc=$?
check '6. an unknown schema version is refused' 1 "$rc"
for bad in '{"doc":""}' '{"doc":"rel/x.md"}' '{"doc":7}' '{}' '{"doc":"/a b.md"}' '{"doc":"/a*.md"}'; do
    printf '{"schema":1,"workers":[%s]}\n' "$bad" > "$tmp/worker.fleet.json"
    bash "$SCRIPT" list "$tmp/worker.fleet.json" >/dev/null 2>&1; rc=$?
    check "6. a worker entry $bad is refused (tick would read it as a smaller fleet)" 1 "$rc"
done

for bad in "$tmp/a b.md" "$tmp/a*.md" "$tmp/a?.md" "$tmp/a[1].md"; do
    bash "$SCRIPT" add "$m" --lane native "$bad" >/dev/null 2>&1; rc=$?
    check "6b. a doc tick cannot carry is a usage error (rc 2): $bad" 2 "$rc"
done

c="$tmp/race.fleet.json"
pids=""
i=1
while [ "$i" -le 12 ]; do
    bash "$SCRIPT" add "$c" --lane native "$tmp/ACME-$i-N$((100 + i))-r.md" >/dev/null 2>&1 &
    pids="$pids $!"
    i=$((i + 1))
done
for p in $pids; do wait "$p"; done
check '7. twelve concurrent adds keep all twelve workers' 12 "$(jq '.workers | length' "$c" 2>/dev/null)"
check '7. no temp file is left behind' 0 "$(find "$tmp" -name 'race.fleet.json.*' ! -name '*.lock' | wc -l | tr -d ' ')"

s="$tmp/stream.fleet.json"
printf '%s\n%s\n' "{\"schema\":1,\"workers\":[{\"doc\":\"$d1\"}]}" "{\"schema\":1,\"workers\":[{\"doc\":\"$d2\"}]}" > "$s"
before="$(cat "$s")"
bash "$SCRIPT" list "$s" >/dev/null 2>&1; rc=$?
check '7b. list refuses a multi-object stream (rc 1)' 1 "$rc"
bash "$SCRIPT" add "$s" --lane native "$tmp/ACME-3-N66-c.md" >/dev/null 2>&1; rc=$?
check '7b. add refuses a multi-object stream (rc 1)' 1 "$rc"
check '7b. the multi-object file is left unchanged' "$before" "$(cat "$s")"
printf '' > "$s"
bash "$SCRIPT" list "$s" >/dev/null 2>&1; rc=$?
check '7b. list refuses an empty file (rc 1)' 1 "$rc"

m5="$tmp/lane.fleet.json"
l1="$tmp/ACME-5-N70-x.md"; l2="$tmp/ACME-5-N71-y.md"; l3="$tmp/ACME-5-P01-z.md"; l4="$tmp/ACME-5-N72-w.md"
m5n="$tmp/nolane.fleet.json"
msg="$(bash "$SCRIPT" add "$m5n" "$l1" 2>&1)"; rc=$?
check '7c. add with no --lane is a usage error (rc 2)' 2 "$rc"
check '7c. and writes no manifest' absent "$([ -e "$m5n" ] && echo present || echo absent)"
case "$msg" in *--lane*native*claudex*openrouter*deepseek*) refusal=names ;; *) refusal=silent ;; esac
check '7c. and the refusal names --lane and its valid values' names "$refusal"
bash "$SCRIPT" add "$m5" --lane native "$l1" >/dev/null 2>&1; rc=$?
check '7c. add --lane native still writes (control)' 0 "$rc"
check '7c. and stores native' native "$(jq -r '.workers[0].lane' "$m5")"
check '7c. a missing --lockless stores no lockless key' null "$(jq -r '.workers[0].lockless // "null"' "$m5")"
bash "$SCRIPT" add "$m5" --lane claudex "$l2" >/dev/null 2>&1; rc=$?
check '7c. add --lane claudex succeeds' 0 "$rc"
check '7c. the lane is stored' claudex "$(jq -r --arg d "$l2" '.workers[] | select(.doc == $d) | .lane' "$m5")"
bash "$SCRIPT" add "$m5" "$l3" --lane deepseek --lockless >/dev/null 2>&1; rc=$?
check '7c. flags after the doc are accepted' 0 "$rc"
check '7c. --lockless is stored as true' true "$(jq -r --arg d "$l3" '.workers[] | select(.doc == $d) | .lockless' "$m5")"
check '7c. the lockless row also keeps its lane' deepseek "$(jq -r --arg d "$l3" '.workers[] | select(.doc == $d) | .lane' "$m5")"
bash "$SCRIPT" add "$m5" --lane 'Bad Lane' "$l4" >/dev/null 2>&1; rc=$?
check '7c. a malformed lane is a usage error (rc 2)' 2 "$rc"
check '7c. and writes nothing' 3 "$(jq '.workers | length' "$m5")"
bash "$SCRIPT" add "$m5" --lane >/dev/null 2>&1; rc=$?
check '7c. --lane with no value is a usage error (rc 2)' 2 "$rc"
m6="$tmp/old.fleet.json"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N70","added":"x"}]}\n' "$l1" > "$m6"
check '7c. an old manifest still lists' "$l1" "$(bash "$SCRIPT" list "$m6" 2>/dev/null)"
bash "$SCRIPT" add "$m6" --lane native "$l2" >/dev/null 2>&1; rc=$?
check '7c. an old manifest still takes an add' 0 "$rc"
check '7c. the old row keeps no lane key' null "$(jq -r '.workers[0].lane // "null"' "$m6")"

printf '{"schema":1,"legs":[{"doc":"%s","label":"N70","added":"x"}]}\n' "$l1" > "$m6"
m8="$tmp/workers.fleet.json"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N70","added":"x"}]}\n' "$l1" > "$m8"
check '8. a manifest with a workers array lists' "$l1" "$(bash "$SCRIPT" list "$m8" 2>/dev/null)"
m8b="$tmp/both.fleet.json"
printf '{"schema":1,"legs":[{"doc":"%s","label":"N1"}],"workers":[{"doc":"%s","label":"N70"}]}\n' "$l2" "$l1" > "$m8b"
check '8. with both arrays the workers one wins' "$l1" "$(bash "$SCRIPT" list "$m8b" 2>/dev/null)"
printf '{"schema":1,"workers":[{"doc":"relative.md"}]}\n' > "$tmp/badw.fleet.json"
bash "$SCRIPT" list "$tmp/badw.fleet.json" >/dev/null 2>&1; rc=$?
check '8. a workers array is held to the same absolute-doc rule (rc 1)' 1 "$rc"
bash "$SCRIPT" list "$m6" >/dev/null 2>&1; rc=$?
check '8. an old legs manifest is not a schema-1 manifest (rc 1)' 1 "$rc"
check '8. a workers manifest still lists' "$l1" "$(bash "$SCRIPT" list "$m8" 2>/dev/null)"
bash "$SCRIPT" add "$m8b" --lane native "$l3" >/dev/null 2>&1; rc=$?
check '8. add to a manifest holding both arrays succeeds (rc 0)' 0 "$rc"
check '8. the add lands in the workers array the readers read' 2 "$(jq '.workers | length' "$m8b")"
bash "$SCRIPT" remove "$m8" "$l1" >/dev/null 2>&1; rc=$?
check '8. remove from a workers-only manifest succeeds (rc 0)' 0 "$rc"
check '8. the remove empties the workers array and adds no legs key' "0 false" "$(jq -r '"\(.workers | length) \(has("legs"))"' "$m8")"
m8n="$tmp/new-off.fleet.json"
bash "$SCRIPT" add "$m8n" --lane native "$l1" >/dev/null 2>&1; rc=$?
check '8. a new manifest is created (rc 0)' 0 "$rc"
check '8. that new manifest says workers and no legs' "true false" "$(jq -r '"\(has("workers")) \(has("legs"))"' "$m8n")"
check '8. and it lists' "$l1" "$(bash "$SCRIPT" list "$m8n" 2>/dev/null)"
bash "$SCRIPT" add "$m6" --lane native "$l3" >/dev/null 2>&1; rc=$?
check '8. an add to an old legs manifest is refused (rc 1)' 1 "$rc"

m9c="$tmp/m1b-new.fleet.json"
bash "$SCRIPT" add "$m9c" --lane native "$l1" >/dev/null 2>&1
check '9. a new manifest has a workers array and no legs key' "true false" "$(jq -r '"\(has("workers")) \(has("legs"))"' "$m9c")"
check '9. the new manifest lists the doc' "$l1" "$(bash "$SCRIPT" list "$m9c" 2>/dev/null)"

m7="$tmp/m7.json"
bash "$SCRIPT" add "$m7" --lane native $'/a/x.md\n/b/y.md' >/dev/null 2>&1; rc=$?
check '7c. a doc argument holding a newline is refused (rc 2), not split into two rows' 2 "$rc"
check '7c. a newline-holding argument adds no row' 0 "$(jq -r '.workers | length' "$m7" 2>/dev/null || echo 0)"

m8="$tmp/m8.json"
bash "$SCRIPT" add "$m8" --lane native "$l1" >/dev/null 2>&1
bash "$SCRIPT" add "$m8" --lane claudex "$l1" >/dev/null 2>&1; rc=$?
check '7d. re-adding with a different --lane is refused (rc 1)' 1 "$rc"
check '7d. the refused re-add leaves the lane alone' native "$(jq -r '.workers[0].lane' "$m8")"
bash "$SCRIPT" add "$m8" --lane native --lockless "$l1" >/dev/null 2>&1; rc=$?
check '7d. re-adding with --lockless on a locked row is refused (rc 1)' 1 "$rc"
bash "$SCRIPT" add "$m8" --lane native "$l1" >/dev/null 2>&1; rc=$?
check '7d. re-adding with the same lane stays a no-op (rc 0)' 0 "$rc"
bash "$SCRIPT" add "$m8" "$l1" >/dev/null 2>&1; rc=$?
check '7d. re-adding a listed doc with no --lane is refused too (rc 2), no exception to the rule' 2 "$rc"
check '7d. still one row' 1 "$(jq '.workers | length' "$m8")"

m9="$tmp/m9.json"
bash "$SCRIPT" add "$m9" --lane native --arm 400k "$l1" >/dev/null 2>&1; rc=$?
check '7e. add --arm 400k (rc 0)' 0 "$rc"
check '7e. the arm is stored' 400k "$(jq -r '.workers[0].arm' "$m9")"
bash "$SCRIPT" add "$m9" --lane native "$l2" >/dev/null 2>&1
check '7e. a worker added with no --arm carries no arm key' false "$(jq '.workers[1] | has("arm")' "$m9")"
bash "$SCRIPT" add "$m9" --lane native --arm 300k "$l3" >/dev/null 2>&1; rc=$?
check '7e. a bad --arm value is a usage error (rc 2)' 2 "$rc"
bash "$SCRIPT" add "$m9" --lane native --arm 200k "$l1" >/dev/null 2>&1; rc=$?
check '7e. re-adding with a different arm is refused (rc 1)' 1 "$rc"
check '7e. the refused re-add leaves the arm alone' 400k "$(jq -r '.workers[0].arm' "$m9")"
bash "$SCRIPT" add "$m9" --lane native --arm 400k "$l1" >/dev/null 2>&1; rc=$?
check '7e. re-adding with the same arm stays a no-op (rc 0)' 0 "$rc"

m7f="$tmp/m7f.json"
bash "$SCRIPT" add "$m7f" --lane native --pending "$l1" >/dev/null 2>&1
bash "$SCRIPT" add "$m7f" --lane native --arm 200k "$l1" >/dev/null 2>&1; rc=$?
check '7f. --arm on a listed row with no arm is accepted (rc 0)' 0 "$rc"
check '7f. the arm is stored on that row' 200k "$(jq -r '.workers[0].arm' "$m7f")"
check '7f. the row keeps its lane, label and pending registration, and stays one row' "native N70 pending 1" "$(jq -r '"\(.workers[0].lane) \(.workers[0].label) \(.workers[0].registration) \(.workers | length)"' "$m7f")"
bash "$SCRIPT" add "$m7f" --lane native --arm 400k "$l1" >/dev/null 2>&1; rc=$?
check '7f. a different arm on that row is then refused (rc 1)' 1 "$rc"
check '7f. the refused re-add leaves the stored arm alone' 200k "$(jq -r '.workers[0].arm' "$m7f")"
m7g="$tmp/m7g.json"
bash "$SCRIPT" add "$m7g" --lane native "$l1" >/dev/null 2>&1
bash "$SCRIPT" add "$m7g" --lane claudex --arm 200k "$l1" >/dev/null 2>&1; rc=$?
check '7f. a different lane with an arm on a row with no arm is refused (rc 1)' 1 "$rc"
check '7f. the refused re-add stores no arm' false "$(jq '.workers[0] | has("arm")' "$m7g")"
bash "$SCRIPT" add "$m7g" --lane native --lockless --arm 200k "$l1" >/dev/null 2>&1; rc=$?
check '7f. --lockless with an arm on a locked row with no arm is refused (rc 1)' 1 "$rc"
check '7f. that refused re-add stores no arm either' false "$(jq '.workers[0] | has("arm")' "$m7g")"
bash "$SCRIPT" add "$m7g" --lane native "$l1" >/dev/null 2>&1; rc=$?
check '7f. a re-add with no --arm leaves a row with no arm alone (rc 0)' "0 false" "$rc $(jq '.workers[0] | has("arm")' "$m7g")"

m10="$tmp/m10.json"
h1=1111111111111111111111111111111111111111
h2=2222222222222222222222222222222222222222
bash "$SCRIPT" add "$m10" --lane native "$l1" >/dev/null 2>&1
bash "$SCRIPT" watch "$m10" add 4761 --head "$h1" --comments 3 --reviews 1 >/dev/null 2>&1; rc=$?
check '9. watch add (rc 0)' 0 "$rc"
check '9. the row holds the PR, head, comment and review counts' "4761 $h1 3 1" "$(jq -r '.watch[0] | "\(.pr) \(.head) \(.comments) \(.reviews)"' "$m10" 2>/dev/null)"
check '9. the row carries an added timestamp' yes "$(jq -e '.watch[0].added | test("^[0-9]{4}-")' "$m10" >/dev/null 2>&1 && echo yes)"
check '9. schema 1 is still valid: list still prints the workers' "$l1" "$(bash "$SCRIPT" list "$m10" 2>/dev/null)"
bash "$SCRIPT" watch "$m10" add 4761 --comments 5 >/dev/null 2>&1
check '9. a second add of the same PR updates the given field only, never a second row' "1 $h1 5 1" "$(jq -r '"\(.watch | length) \(.watch[0].head) \(.watch[0].comments) \(.watch[0].reviews)"' "$m10" 2>/dev/null)"
bash "$SCRIPT" watch "$m10" set 4761 --head "$h2" --comments 6 --reviews 2 >/dev/null 2>&1
check '9. watch set rewrites the row to what was last seen' "$h2 6 2" "$(jq -r '.watch[0] | "\(.head) \(.comments) \(.reviews)"' "$m10" 2>/dev/null)"
bash "$SCRIPT" watch "$m10" set 999 --head "$h1" >/dev/null 2>&1; rc=$?
check '9. watch set on a PR with no row is a no-op, not a new row' "0 1" "$rc $(jq '.watch | length' "$m10" 2>/dev/null)"
bash "$SCRIPT" add "$m10" --lane native "$l2" >/dev/null 2>&1
bash "$SCRIPT" remove "$m10" "$l1" >/dev/null 2>&1
check '9. a worker add and remove carry the watch rows through untouched' "1 $h2" "$(jq -r '"\(.watch | length) \(.watch[0].head)"' "$m10" 2>/dev/null)"
m10b="$tmp/successor.fleet.json"; cp "$m10" "$m10b"
check '9. a successor reading the inherited manifest lists the same row (no re-arm)' "4761	$h2	6	2	-	-" "$(bash "$SCRIPT" watch "$m10b" list 2>/dev/null)"
bash "$SCRIPT" watch "$m10" add 4762 --repo yotamleo-org/Himmel >/dev/null 2>&1
check '9. a row with only a PR and a repo lists a dash for what is unset' "4762	-	-	-	yotamleo-org/Himmel	-" "$(bash "$SCRIPT" watch "$m10" list 2>/dev/null | sed -n 2p)"
bash "$SCRIPT" watch "$m10" add 4762 --repo other/Repo --head "$h1" --state open >/dev/null 2>&1
check '9. the same PR number in another repository is a second row, never an overwrite' "3 yotamleo-org/Himmel:- other/Repo:$h1" "$(jq -r '"\(.watch | length) " + ([.watch[] | select(.pr == 4762) | "\(.repo):\(.head // "-")"] | join(" "))' "$m10" 2>/dev/null)"
bash "$SCRIPT" watch "$m10" set 4762 --repo other/Repo --state merged >/dev/null 2>&1
check '9. set with --repo updates that repository row only' "merged -" "$(jq -r '([.watch[] | select(.repo == "other/Repo") | .state][0]) + " " + ([.watch[] | select(.repo == "yotamleo-org/Himmel") | .state // "-"][0])' "$m10" 2>/dev/null)"
bash "$SCRIPT" watch "$m10" remove 4762 --repo other/Repo >/dev/null 2>&1
check '9. remove with --repo drops that repository row only' "2 4761,4762" "$(jq -r '"\(.watch | length) " + (.watch | map(.pr) | join(","))' "$m10" 2>/dev/null)"
bash "$SCRIPT" watch "$m10" add 4762 --state sideways >/dev/null 2>&1; rc=$?
check '9. a state that is not open, closed or merged is a usage error (rc 2)' 2 "$rc"
bash "$SCRIPT" watch "$m10" remove 4762 --repo yotamleo-org/Himmel --head "$h1" >/dev/null 2>&1; rc=$?
check '9. remove takes no seen-values (rc 2)' 2 "$rc"
bash "$SCRIPT" watch "$m10" remove 4761 >/dev/null 2>&1; rc=$?
check '9. watch remove drops one row' "0 4762" "$rc $(jq -r '.watch | map(.pr) | join(",")' "$m10" 2>/dev/null)"
bash "$SCRIPT" watch "$m10" remove 5555 >/dev/null 2>&1; rc=$?
check '9. removing a PR that is not watched is not an error' 0 "$rc"
bash "$SCRIPT" watch "$m10" add notanumber >/dev/null 2>&1; rc=$?
check '9. a non-numeric PR is a usage error (rc 2)' 2 "$rc"
bash "$SCRIPT" watch "$m10" add 4763 --head XYZ >/dev/null 2>&1; rc=$?
check '9. a head that is not lowercase hex is a usage error (rc 2)' 2 "$rc"
bash "$SCRIPT" watch "$m10" add 4763 --repo notaslug >/dev/null 2>&1; rc=$?
check '9. a repo that is not owner/name is a usage error (rc 2)' 2 "$rc"
check '9. and the refused adds wrote nothing' 4762 "$(jq -r '.watch | map(.pr) | join(",")' "$m10" 2>/dev/null)"
bash "$SCRIPT" watch "$tmp/bad.fleet.json" add 4764 >/dev/null 2>&1; rc=$?
check '9. watch refuses to rewrite an invalid manifest (rc 1)' 1 "$rc"
m11="$tmp/m11.json"
bash "$SCRIPT" watch "$m11" add 4765 >/dev/null 2>&1; rc=$?
check '9. watch add on a missing manifest creates a schema-1 one' "0 1 0 4765" "$rc $(jq -r '"\(.schema) \(.workers | length) \(.watch[0].pr)"' "$m11" 2>/dev/null)"
for i in 1 2 3 4 5 6; do bash "$SCRIPT" watch "$m11" add "50$i" >/dev/null 2>&1 & done; wait
check '9. concurrent watch adds lose no row' 7 "$(jq '.watch | length' "$m11" 2>/dev/null)"

bash "$SCRIPT" >/dev/null 2>&1; rc=$?
check '8. no verb is a usage error (rc 2)' 2 "$rc"
bash "$SCRIPT" frob "$m" >/dev/null 2>&1; rc=$?
check '8. an unknown verb is a usage error (rc 2)' 2 "$rc"

mkdir "$tmp/attempts"
am="$tmp/attempts/chief.json"
ad="$tmp/ACME-8-N81-attempt.md"
bd="$tmp/ACME-8-N82-peer.md"
bash "$SCRIPT" add "$am" --lane api "$ad" "$bd"
jq '.foreign = {keep:true} | .workers[0].foreign = ["keep"]' "$am" > "$tmp/edit.json"
cp "$tmp/edit.json" "$am"
bash "$SCRIPT" control init "$am" --target 1
bash "$SCRIPT" attempt bind "$am" "$ad" --attempt-id A1; rc=$?
check 'attempt bind attaches to registered worker' 0 "$rc"
check 'pending records exact id and observed generation' 'A1 pending 1' "$(jq -r '.workers[0].attempt | "\(.attempt_id) \(.phase) \(.control_generation)"' "$am")"
bash "$SCRIPT" control set "$am" --mode shadow --expect-gen 1
bash "$SCRIPT" attempt bind "$am" "$ad" --attempt-id A1; rc=$?
check 'same pending bind is idempotent' 0 "$rc"
check 'pending replay retains original control generation' 1 "$(jq '.workers[0].attempt.control_generation' "$am")"
bash "$SCRIPT" attempt bind "$am" "$ad" --attempt-id A2 >/dev/null 2>&1; rc=$?
check 'another pending attempt cannot replace owner' 1 "$rc"
bash "$SCRIPT" attempt bind "$am" "$tmp/unregistered.md" --attempt-id A2 >/dev/null 2>&1; rc=$?
check 'bind cannot invent worker' 1 "$rc"
bash "$SCRIPT" attempt settle "$am" "$ad" --attempt-id A2 --phase refused >/dev/null 2>&1; rc=$?
check 'stale refusal cannot remove current owner' 1 "$rc"
check 'pending worker remains visible to old readers' "$ad
$bd" "$(bash "$SCRIPT" list "$am")"
bash "$SCRIPT" attempt settle "$am" "$ad" --attempt-id A1 --phase unknown
bash "$SCRIPT" attempt bind "$am" "$ad" --attempt-id A2 >/dev/null 2>&1; rc=$?
check 'unknown stays protected from retry' 1 "$rc"
check 'unknown preserves registration and truth' unknown "$(jq -r '.workers[0].attempt.phase' "$am")"
bash "$SCRIPT" attempt settle "$am" "$ad" --attempt-id A1 --phase launched
bash "$SCRIPT" attempt settle "$am" "$ad" --attempt-id A1 --phase launched; rc=$?
check 'launched replay is idempotent' 0 "$rc"
bash "$SCRIPT" attempt settle "$am" "$ad" --attempt-id A1 --phase refused >/dev/null 2>&1; rc=$?
check 'launched cannot be downgraded to refusal' 1 "$rc"
bash "$SCRIPT" attempt settle "$am" "$ad" --attempt-id A1 --phase unknown >/dev/null 2>&1; rc=$?
check 'launched cannot be downgraded to unknown' 1 "$rc"
check 'attempt mutation preserves foreign metadata' '["keep"] true' "$(jq -r '"\(.workers[0].foreign | tojson) \(.foreign.keep)"' "$am")"
bash "$SCRIPT" attempt bind "$am" "$bd" --attempt-id B1
bash "$SCRIPT" attempt settle "$am" "$bd" --attempt-id B1 --phase refused; rc=$?
check 'definite refusal settles' 0 "$rc"
check 'refusal releases only exact active worker ownership' "$ad" "$(bash "$SCRIPT" list "$am")"
check 'refusal retains minimal typed receipt reference' 'B1 launch-attempt 2' "$(jq -r '.last_refused_attempt.receipt | "\(.attempt_id) \(.kind) \(.v)"' "$am")"
bash "$SCRIPT" attempt settle "$am" "$bd" --attempt-id B1 --phase refused; rc=$?
check 'refused replay is idempotent' 0 "$rc"
bash "$SCRIPT" add "$am" --lane api "$bd"
bash "$SCRIPT" attempt bind "$am" "$bd" --attempt-id B2
bash "$SCRIPT" attempt settle "$am" "$bd" --attempt-id B1 --phase refused >/dev/null 2>&1; rc=$?
check 'old refusal replay cannot remove retry' 1 "$rc"
check 'retry retains identity' B2 "$(jq -r '.workers[1].attempt.attempt_id' "$am")"
jq '.workers[1].attempt = {custom:"unknown"}' "$am" > "$tmp/edit.json"
cp "$tmp/edit.json" "$am"
bash "$SCRIPT" attempt bind "$am" "$bd" --attempt-id B3 >/dev/null 2>&1; rc=$?
check 'unrecognized attempt metadata is protected' 1 "$rc"
before="$(jq -Sc . "$am")"
bash "$SCRIPT" attempt bind "$am" "$bd" --attempt-id 'bad/id' >/dev/null 2>&1; rc=$?
check 'malformed attempt identity refused' 2 "$rc"
check 'refused mutation leaves metadata unchanged' "$before" "$(jq -Sc . "$am")"
jq '.workers[1] |= (del(.attempt) | .attempt_id="legacy-unverified")' "$am" > "$tmp/edit.json"
cp "$tmp/edit.json" "$am"
bash "$SCRIPT" attempt bind "$am" "$bd" --attempt-id B5 >/dev/null 2>&1; rc=$?
check 'legacy attempt identity cannot be silently adopted' 1 "$rc"
jq '.workers[1] |= (del(.attempt_id) | .label="N999")' "$am" > "$tmp/edit.json"
cp "$tmp/edit.json" "$am"
bash "$SCRIPT" attempt bind "$am" "$bd" --attempt-id B5 >/dev/null 2>&1; rc=$?
check 'mismatched registered worker label refuses bind' 1 "$rc"
bash "$SCRIPT" add "$am" --lane native "$tmp/ACME-8-N83-race.md"
cdoc="$tmp/ACME-8-N83-race.md"
bash "$SCRIPT" attempt bind "$am" "$cdoc" --attempt-id C1 > "$tmp/bind1" 2>&1 & p1=$!
bash "$SCRIPT" attempt bind "$am" "$cdoc" --attempt-id C2 > "$tmp/bind2" 2>&1 & p2=$!
wait "$p1"; r1=$?; wait "$p2"; r2=$?
check 'competing binders leave exactly one pending identity' 1 "$((r1+r2))"
winner="$(jq -r --arg d "$cdoc" '.workers[] | select(.doc==$d) | .attempt.attempt_id' "$am")"
check 'pending race keeps one intact worker row' 1 "$(jq --arg d "$cdoc" '[.workers[] | select(.doc==$d and .attempt.phase=="pending")] | length' "$am")"
mkdir "$tmp/fail-bin"
printf '#!/usr/bin/env bash\nexit 73\n' > "$tmp/fail-bin/mv"
chmod +x "$tmp/fail-bin/mv"
before="$(jq -Sc . "$am")"
PATH="$tmp/fail-bin:$PATH" bash "$SCRIPT" attempt settle "$am" "$cdoc" --attempt-id "$winner" --phase refused >/dev/null 2>&1; rc=$?
check 'failed settle is visible' 1 "$rc"
check 'failed settle retains previous owner and receipt pointer' "$before" "$(jq -Sc . "$am")"
rm "$tmp/attempts/fleet-control.json"
bash "$SCRIPT" attempt settle "$am" "$cdoc" --attempt-id "$winner" --phase unknown; rc=$?
check 'lost control still permits identity-matched unknown settlement' 0 "$rc"
bash "$SCRIPT" attempt bind "$am" "$bd" --attempt-id B4 >/dev/null 2>&1; rc=$?
check 'lost control refuses new bind' 1 "$rc"

m10="$tmp/m10/chief.fleet.json"; mkdir -p "$tmp/m10"
free="$tmp/m10/queue-lock-free"; printf '#!/bin/bash\nexit 0\n' > "$free"; chmod +x "$free"
fresh="$tmp/m10/ACME-10-N80-fresh.md"; printf '# worker\n\n## Results\n' > "$fresh"
started="$tmp/m10/ACME-11-N81-started.md"; printf '# worker\n\n## Results\n\n- 10:00 LIVE — started\n' > "$started"
TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" add "$m10" --lane native "$fresh" "$started" >/dev/null 2>&1; rc=$?
check '10. a plain add of a fresh and a started doc succeeds' 0 "$rc"
check '10. the doc with no session is written as a pending row' pending "$(jq -r --arg d "$fresh" '.workers[] | select(.doc == $d) | .registration // "live"' "$m10")"
check '10. the doc with a LIVE bullet is written as a live row' live "$(jq -r --arg d "$started" '.workers[] | select(.doc == $d) | .registration // "live"' "$m10")"
onit="$tmp/m10/ACME-12-N82-onit.md"; printf '# worker\n\n## Results\n' > "$onit"
WORKER_SESSION_DOC="$onit" python3 -c 'import ctypes,time; ctypes.CDLL(None).prctl(15,b"claude",0,0,0); time.sleep(30)' & live=$!
sleep .2
TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" add "$m10" --lane native "$onit" >/dev/null 2>&1; rc=$?
kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
check '10. a plain add of a doc a claude session is on succeeds' 0 "$rc"
check '10. the doc a claude session is on is written as a live row' live "$(jq -r --arg d "$onit" '.workers[] | select(.doc == $d) | .registration // "live"' "$m10")"

mkdir -p "$tmp/m11"
m11="$tmp/m11/chief.fleet.json"
t1="$tmp/m11/ACME-10798-N1-t3-a-2026-11-24.md"; t2="$tmp/m11/T3ASK-abcd1234-2026-11-24.md"; t3d="$tmp/m11/T3ASK-ffff0000-2026-11-24.md"
bash "$SCRIPT" add "$m11" --lane t3 --lockless --pending "$t1" "$t2" >/dev/null 2>&1; rc=$?
check '11. add --lane t3 --lockless is accepted' 0 "$rc"
check '11. the t3 lane is stored' t3 "$(jq -r --arg d "$t1" '.workers[] | select(.doc == $d) | .lane' "$m11")"
bash "$SCRIPT" t3 set "$m11" "$t1" --thread pending >/dev/null 2>&1; rc=$?
check '11. t3 set --thread pending succeeds' 0 "$rc"
check '11. t3 set stores t3_thread on that row' pending "$(jq -r --arg d "$t1" '.workers[] | select(.doc == $d) | .t3_thread' "$m11")"
check '11. t3 set leaves the other row alone' null "$(jq -r --arg d "$t2" '.workers[] | select(.doc == $d) | .t3_thread // "null"' "$m11")"
bash "$SCRIPT" t3 set "$m11" "$t2" --thread 'thr:abc_1-2' --kind ask --notice pending:0 >/dev/null 2>&1; rc=$?
check '11. t3 set takes thread, kind and notice in one write' 0 "$rc"
check '11. the three fields land together' 'thr:abc_1-2 ask pending:0' "$(jq -r --arg d "$t2" '.workers[] | select(.doc == $d) | "\(.t3_thread) \(.t3_kind) \(.t3_notice)"' "$m11")"
bash "$SCRIPT" t3 set "$m11" "$t2" --notice sent >/dev/null 2>&1; rc=$?
check '11. a later set changes only the field named' 'thr:abc_1-2 ask sent' "$(jq -r --arg d "$t2" '.workers[] | select(.doc == $d) | "\(.t3_thread) \(.t3_kind) \(.t3_notice)"' "$m11")"
before="$(cat "$m11")"
bash "$SCRIPT" t3 set "$m11" "$t3d" --thread x1 >/dev/null 2>&1; rc=$?
check '11. t3 set on an unlisted doc is refused (rc 1)' 1 "$rc"
check '11. and writes nothing' "$before" "$(cat "$m11")"
for badargs in "--thread bad/id" "--thread ''" "--kind other" "--notice pending:9" "--notice weird" "--bogus x" ""; do
    eval "bash \"\$SCRIPT\" t3 set \"\$m11\" \"\$t1\" $badargs" >/dev/null 2>&1; rc=$?
    check "11. t3 set with [$badargs] is a usage error (rc 2)" 2 "$rc"
done
bash "$SCRIPT" t3 set "$m11" "rel.md" --thread x1 >/dev/null 2>&1; rc=$?
check '11. t3 set with a relative doc is a usage error (rc 2)' 2 "$rc"
check '11. the refused sets wrote nothing' "$before" "$(cat "$m11")"
printf 'not json\n' > "$tmp/m11/bad.fleet.json"
bash "$SCRIPT" t3 set "$tmp/m11/bad.fleet.json" "$t1" --thread x1 >/dev/null 2>&1; rc=$?
check '11. t3 set refuses an invalid manifest (rc 1)' 1 "$rc"
check '11. and leaves it untouched' 'not json' "$(cat "$tmp/m11/bad.fleet.json")"
bash "$SCRIPT" t3 set "$tmp/m11/none.fleet.json" "$t1" --thread x1 >/dev/null 2>&1; rc=$?
check '11. t3 set on a missing manifest is refused (rc 1)' 1 "$rc"
bash "$SCRIPT" add "$m11" --lane t3 --lockless "$t2" >/dev/null 2>&1
check '11. a repeated add keeps the t3_* fields' 'thr:abc_1-2 ask sent' "$(jq -r --arg d "$t2" '.workers[] | select(.doc == $d) | "\(.t3_thread) \(.t3_kind) \(.t3_notice)"' "$m11")"
t3add="$tmp/m11/add.fleet.json"
bash "$SCRIPT" add "$t3add" "$t2" --lane t3 --lockless --pending --thread 'thr:abc%20_1-2' --kind ask --notice pending:0 >/dev/null 2>&1; rc=$?
check '11. add with T3 fields succeeds' 0 "$rc"
check '11. add stores the T3 fields' 'thr:abc%20_1-2 ask pending:0' "$(jq -r '.workers[0] | "\(.t3_thread) \(.t3_kind) \(.t3_notice)"' "$t3add" 2>/dev/null)"
bash "$SCRIPT" add "$t3add" "$t1" --lane t3 --lockless --pending --thread pending --kind task --notice sent >/dev/null 2>&1; rc=$?
check '11. add accepts a pending task thread' '0 pending task sent' "$rc $(jq -r '.workers[1] | "\(.t3_thread) \(.t3_kind) \(.t3_notice)"' "$t3add" 2>/dev/null)"
before="$(cat "$t3add" 2>/dev/null)"
reject_t3add() {
    local expected="$1"
    shift
    bash "$SCRIPT" add "$t3add" --lane t3 --lockless --pending "$@" >/dev/null 2>&1
    check "11. add refuses [$*]" "$expected" "$?"
    check '11. refused add leaves the manifest unchanged' "$before" "$(cat "$t3add" 2>/dev/null)"
}
reject_t3add 2 "$t3d" --thread 'bad/id'
reject_t3add 2 "$t3d" --thread ''
reject_t3add 2 "$t3d" --kind other
reject_t3add 2 "$t3d" --notice pending:4
reject_t3add 2 "$t3d" --notice
reject_t3add 2 "$t3d" --kind ask --kind task
reject_t3add 2 "$t3d" "$t1" --kind ask
reject_t3add 1 "$t3d" --thread 'thr:abc%20_1-2' --kind ask
bash "$SCRIPT" t3 unbind "$t3add" z1 >/dev/null 2>&1
before="$(cat "$t3add" 2>/dev/null)"
reject_t3add 1 "$t3d" --thread z1 --kind ask

mkdir -p "$tmp/shim"
printf '#!/bin/sh\necho x >> "%s/mv.log"\nexec /bin/mv "$@"\n' "$tmp" > "$tmp/shim/mv"; chmod +x "$tmp/shim/mv"
: > "$tmp/mv.log"
PATH="$tmp/shim:$PATH" bash "$SCRIPT" t3 unbind "$m11" 'thr:abc_1-2' >/dev/null 2>&1; rc=$?
check '11. t3 unbind succeeds' 0 "$rc"
check '11. t3 unbind removes the row' 1 "$(jq '.workers | length' "$m11")"
check '11. t3 unbind records the tombstone' 'thr:abc_1-2' "$(jq -r '.t3_tombstones[0].thread' "$m11")"
check '11. the tombstone carries a reason and a time' 'unbound yes' "$(jq -r '.t3_tombstones[0] | "\(.reason) \(if (.at | test("^[0-9]{4}-")) then "yes" else "no" end)"' "$m11")"
check '11. row removal and tombstone are one rewrite (one rename)' 1 "$(wc -l < "$tmp/mv.log" | tr -d ' ')"
bash "$SCRIPT" t3 unbind "$m11" 'thr:abc_1-2' >/dev/null 2>&1; rc=$?
check '11. a second unbind of the same thread is rc 0' 0 "$rc"
check '11. and adds no second tombstone' 1 "$(jq '.t3_tombstones | length' "$m11")"
bash "$SCRIPT" t3 unbind "$m11" thr-refused --reason refused:gitleaks >/dev/null 2>&1; rc=$?
check '11. unbind of a thread with no row writes a reasoned tombstone' 'thr-refused refused:gitleaks 1' "$(jq -r '.t3_tombstones[1] | "\(.thread) \(.reason)"' "$m11") $(jq '.workers | length' "$m11")"
for badargs in "bad/id" "x --reason 'A B'" "x --reason ''" "x extra" ""; do
    eval "bash \"\$SCRIPT\" t3 unbind \"\$m11\" $badargs" >/dev/null 2>&1; rc=$?
    check "11. t3 unbind with [$badargs] is a usage error (rc 2)" 2 "$rc"
done
check '11. the refused unbinds wrote nothing' 2 "$(jq '.t3_tombstones | length' "$m11")"
cp "$m11" "$tmp/m11/copy.fleet.json"
check '11. a cp of the manifest keeps the tombstones' "$(jq -c '.t3_tombstones' "$m11")" "$(jq -c '.t3_tombstones' "$tmp/m11/copy.fleet.json")"
check '11. and a doc that lists still lists' "$t1" "$(bash "$SCRIPT" list "$m11" 2>/dev/null)"
( flock -x 8; sleep 2 ) 8>>"$m11.lock" & holder=$!
sleep 0.4
bash "$SCRIPT" t3 set "$m11" "$t1" --thread held1 >/dev/null 2>&1 & setter=$!
sleep 0.6
check '11. t3 set waits while the manifest lock is held' pending "$(jq -r --arg d "$t1" '.workers[] | select(.doc == $d) | .t3_thread' "$m11")"
wait "$setter"; wait "$holder"
check '11. and lands once the lock is free' held1 "$(jq -r --arg d "$t1" '.workers[] | select(.doc == $d) | .t3_thread' "$m11")"
m11b="$tmp/m11/race.fleet.json"
i=1; pids=""
while [ "$i" -le 8 ]; do bash "$SCRIPT" add "$m11b" --lane t3 --lockless "$tmp/m11/T3ASK-r$i-d.md" >/dev/null 2>&1; i=$((i + 1)); done
i=1
while [ "$i" -le 8 ]; do
    bash "$SCRIPT" t3 set "$m11b" "$tmp/m11/T3ASK-r$i-d.md" --thread "t$i" >/dev/null 2>&1 &
    pids="$pids $!"; i=$((i + 1))
done
for p in $pids; do wait "$p"; done
check '11. eight concurrent t3 sets all land' 8 "$(jq '[.workers[] | select(.t3_thread != null)] | length' "$m11b")"
m11c="$tmp/m11/guard.fleet.json"
g1="$tmp/m11/G1-N1-a.md"; g2="$tmp/m11/G2-N2-b.md"
bash "$SCRIPT" add "$m11c" --lane t3 --lockless "$g1" "$g2" >/dev/null 2>&1
bash "$SCRIPT" t3 set "$m11c" "$g1" --thread uniq1 >/dev/null 2>&1; rc=$?
check '11. a first thread binds' 0 "$rc"
bash "$SCRIPT" t3 set "$m11c" "$g1" --thread uniq1 >/dev/null 2>&1; rc=$?
check '11. setting the same thread on the same row again is fine (rc 0)' 0 "$rc"
bash "$SCRIPT" t3 set "$m11c" "$g2" --thread uniq1 >/dev/null 2>&1; rc=$?
check '11. a thread another row holds is refused under the lock (rc 1)' 1 "$rc"
check '11. and the second row stays unbound' null "$(jq -r --arg d "$g2" '.workers[] | select(.doc == $d) | .t3_thread // "null"' "$m11c")"
bash "$SCRIPT" t3 set "$m11c" "$g1" --thread pending >/dev/null 2>&1
bash "$SCRIPT" t3 set "$m11c" "$g2" --thread pending >/dev/null 2>&1; rc=$?
check '11. pending is shared by path A rows (rc 0)' 0 "$rc"
bash "$SCRIPT" t3 unbind "$m11c" tomb9 --reason refused:gitleaks >/dev/null 2>&1
bash "$SCRIPT" t3 set "$m11c" "$g1" --thread tomb9 >/dev/null 2>&1; rc=$?
check '11. a tombstoned thread cannot be set again (rc 1)' 1 "$rc"
check '11. and the row keeps its value' pending "$(jq -r --arg d "$g1" '.workers[] | select(.doc == $d) | .t3_thread' "$m11c")"
usage_text="$(bash "$SCRIPT" 2>&1)"
case "$usage_text" in *'lowercase word: native, claudex, openrouter, deepseek, t3'*) usage_names=yes ;; *) usage_names=no ;; esac
check '11. the usage text names lane t3' yes "$usage_names"

d12="$tmp/m12"; mkdir -p "$d12"
m12="$d12/chief-a.fleet.json"; m12b="$d12/chief-b.fleet.json"
gone="$d12/$KP-12-N90-gone.md"
wrapped="$d12/$KP-12-N91-wrapped.md"; printf '# w\n\n## Results\n\n- 10:00 LIVE — x\n- 11:00 WRAPPED — done\n' > "$wrapped"
held="$d12/$KP-12-N92-held.md"; printf '# w\n\n## Results\n\n- 11:00 WRAPPED — done\n' > "$held"
onproc="$d12/$KP-12-N93-onproc.md"
open="$d12/$KP-12-N94-open.md"; printf '# w\n\n## Results\n\n- 10:00 LIVE — x\n' > "$open"
race="$d12/$KP-12-N95-race.md"
touch -d '2 hours ago' "$wrapped" "$held" "$open"
lock12="$d12/queue-lock"
# shellcheck disable=SC2016
printf '#!/bin/bash\ncase "$2" in\n  */'"$KP"'-12-N92-*) exit 11 ;;\n  */'"$KP"'-12-N95-*) n=$(cat "%s/n95" 2>/dev/null || echo 0); echo $((n + 1)) > "%s/n95"; [ "$n" -lt 1 ] || exit 11 ;;\nesac\nexit 0\n' "$d12" "$d12" > "$lock12"
chmod +x "$lock12"
printf '{"schema":1,"keep_me":1,"workers":[{"doc":"%s","label":"N90"},{"doc":"%s","label":"N91"},{"doc":"%s","label":"N92"}]}\n' "$gone" "$wrapped" "$held" > "$m12"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N93"},{"doc":"%s","label":"N94"},{"doc":"%s","label":"N95"}]}\n' "$onproc" "$open" "$race" > "$m12b"
before_a="$(cat "$m12")"; before_b="$(cat "$m12b")"
WORKER_SESSION_DOC="$onproc" python3 -c 'import ctypes,time; ctypes.CDLL(None).prctl(15,b"claude",0,0,0); time.sleep(60)' & live12=$!
sleep .2
dry="$(TICKET_STATUS_QUEUE_LOCK="$lock12" bash "$SCRIPT" retire "$m12" 2>/dev/null)"; rc=$?
check '12. a dry run succeeds (rc 0)' 0 "$rc"
check '12. the dry run rewrites no manifest' "$before_a|$before_b" "$(cat "$m12")|$(cat "$m12b")"
check '12. the dry run lists a gone doc with its proof' 1 "$(grep -c "^would-retire	$m12	N90	$gone	lock free, no live session, doc gone$" <<<"$dry")"
check '12. the dry run lists a wrapped doc with its proof' 1 "$(grep -c "^would-retire	$m12	N91	$wrapped	lock free, no live session, newest marker WRAPPED$" <<<"$dry")"
check '12. a row whose lock is held is kept' 1 "$(grep -c "^keep	$m12	N92	$held	lock held$" <<<"$dry")"
check '12. a row a live claude session is on is kept, though its doc is gone' 1 "$(grep -c "^keep	$m12b	N93	$onproc	live session$" <<<"$dry")"
check '12. a row whose doc is not wrapped is kept' 1 "$(grep -c "^keep	$m12b	N94	$open	newest marker LIVE, not wrapped$" <<<"$dry")"
check '12. the sibling manifest is swept too' 1 "$(grep -c "^would-retire	$m12b	N95	$race	" <<<"$dry")"
check '12. the dry run names every row once' 6 "$(grep -c . <<<"$dry")"
rm -f "$d12/n95"
out="$(TICKET_STATUS_QUEUE_LOCK="$lock12" bash "$SCRIPT" retire "$m12" --apply 2>/dev/null)"; rc=$?
kill "$live12" 2>/dev/null; wait "$live12" 2>/dev/null
check '12. the apply succeeds (rc 0)' 0 "$rc"
check '12. the apply prints each row it retired' "retired	$m12	N90	$gone	lock free, no live session, doc gone
retired	$m12	N91	$wrapped	lock free, no live session, newest marker WRAPPED" "$(grep '^retired' <<<"$out")"
check '12. the proven-gone rows leave the manifest and the held row stays' "$held" "$(jq -r '.workers[].doc' "$m12")"
check '12. a key the writer does not own survives the rewrite' 1 "$(jq -r '.keep_me' "$m12")"
check '12. the live-session and not-wrapped rows stay' "$onproc
$open
$race" "$(jq -r '.workers[].doc' "$m12b")"
check '12. a row whose lock is taken before the rewrite is kept by the re-check under the lock' 1 "$(grep -c "^keep	$m12b	N95	$race	lock held$" <<<"$out")"
TICKET_STATUS_QUEUE_LOCK="$lock12" bash "$SCRIPT" retire "$m12" --force >/dev/null 2>&1; rc=$?
check '12. an unknown retire flag is a usage error (rc 2)' 2 "$rc"
d12c="$tmp/m12c"; mkdir -p "$d12c"
m12c="$d12c/chief.fleet.json"
managed="$d12c/$KP-12-N96-managed.md"; gone2="$d12c/$KP-12-N97-gone.md"
printf '{"schema":1,"attempts":{"a1":{"doc":"%s","phase":"launched"}}}\n' "$managed" > "$d12c/fleet-control.json"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N96"},{"doc":"%s","label":"N97"}]}\n' "$managed" "$gone2" > "$m12c"
before_c="$(cat "$m12c")"
out="$(TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" retire "$m12c" 2>/dev/null)"
check '12. a managed attempt of the anchor is kept, though its doc is gone' 1 "$(grep -c "^keep	$m12c	N96	$managed	managed attempt$" <<<"$out")"
PATH="$tmp/fail-bin:$PATH" TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" retire "$m12c" --apply >"$d12c/out" 2>"$d12c/err"; rc=$?
check '12. a failed rewrite exits 1' 1 "$rc"
check '12. and says the rewrite failed' 1 "$(grep -c "^fleet-manifest: cannot write $m12c$" "$d12c/err")"
check '12. and reports no row as retired' 0 "$(grep -c '^retired' "$d12c/out")"
check '12. and leaves the manifest as it was' "$before_c" "$(cat "$m12c")"
: > "$d12c/fleet-control.json"
TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" retire "$m12c" --apply >"$d12c/out" 2>"$d12c/err"; rc=$?
check '12. an empty fleet-control.json refuses the retire (rc 1)' 1 "$rc"
check '12. and names the unread anchor' 1 "$(grep -c "^fleet-manifest: cannot read $d12c/fleet-control.json$" "$d12c/err")"
check '12. and nothing is retired' "$before_c" "$(cat "$m12c")"
printf '{"schema":1,"attempts":false}\n' > "$d12c/fleet-control.json"
TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" retire "$m12c" --apply >"$d12c/out" 2>"$d12c/err"; rc=$?
check '12. a fleet-control.json whose attempts is not an object refuses the retire (rc 1)' 1 "$rc"
check '12. and names the unread anchor too' 1 "$(grep -c "^fleet-manifest: cannot read $d12c/fleet-control.json$" "$d12c/err")"
check '12. and nothing is retired either' "$before_c" "$(cat "$m12c")"
d12d="$tmp/m12d"; mkdir -p "$d12d"
m12d="$d12d/chief.fleet.json"; late="$d12d/$KP-12-N98-late.md"
lock12d="$d12d/queue-lock"
# shellcheck disable=SC2016
printf '#!/bin/bash\nn=$(cat "%s/n" 2>/dev/null || echo 0); echo $((n + 1)) > "%s/n"\n[ "$n" -ge 1 ] || exit 0\nWORKER_SESSION_DOC="$2" python3 -c "import ctypes,time; ctypes.CDLL(None).prctl(15,b\\"claude\\",0,0,0); time.sleep(60)" & echo $! > "%s/pid"\ni=0; until [ "$(cat /proc/$!/comm 2>/dev/null)" = claude ] || [ "$i" -ge 100 ]; do i=$((i + 1)); sleep .05; done\nexit 0\n' "$d12d" "$d12d" "$d12d" > "$lock12d"
chmod +x "$lock12d"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N98"}]}\n' "$late" > "$m12d"
out="$(TICKET_STATUS_QUEUE_LOCK="$lock12d" bash "$SCRIPT" retire "$m12d" --apply 2>/dev/null)"; rc=$?
kill "$(cat "$d12d/pid" 2>/dev/null)" 2>/dev/null
check '12. the apply with a late session succeeds (rc 0)' 0 "$rc"
check '12. a session that starts on a candidate during the locked re-check keeps its row' "keep	$m12d	N98	$late	live session" "$out"
check '12. and the row stays in the manifest' "$late" "$(jq -r '.workers[].doc' "$m12d")"
mkdir -p "$d12d/real"; ln -s real "$d12d/link"
m12e="$d12d/link.fleet.json"; viaLink="$d12d/link/$KP-12-N99-late.md"
rm -f "$d12d/n" "$d12d/pid"
# shellcheck disable=SC2016
sed -e 's|WORKER_SESSION_DOC="$2"|WORKER_SESSION_DOC="'"$(cd -P "$d12d/real" && pwd -P)"'/${2##*/}"|' "$lock12d" > "$d12d/queue-lock-phys"; chmod +x "$d12d/queue-lock-phys"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N99","lane":"native"}]}\n' "$viaLink" > "$m12e"
rm -f "$m12d"
out="$(TICKET_STATUS_QUEUE_LOCK="$d12d/queue-lock-phys" bash "$SCRIPT" retire "$m12e" --apply 2>/dev/null)"; rc=$?
kill "$(cat "$d12d/pid" 2>/dev/null)" 2>/dev/null
check '12. the apply with a late session on the physical path succeeds (rc 0)' 0 "$rc"
check '12. a late session on the physical path of a candidate keeps its row' "keep	$m12e	N99	$viaLink	live session" "$out"
d12f="$tmp/m12f"; mkdir -p "$d12f/bin"
m12f="$d12f/chief.fleet.json"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N89"}]}\n' "$d12f/$KP-12-N89-gone.md" > "$m12f"
before_f="$(cat "$m12f")"
printf '#!/bin/bash\ncase " $* " in *" --arg drop "*) : > "%s/hit"; "%s" "$@" | head -c 10; exit 1 ;; esac\nexec "%s" "$@"\n' "$d12f" "$(command -v jq)" "$(command -v jq)" > "$d12f/bin/jq"
chmod +x "$d12f/bin/jq"
PATH="$d12f/bin:$PATH" TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" retire "$m12f" --apply >"$d12f/out" 2>/dev/null; rc=$?
check '12. a rewrite whose jq dies mid-output exits 1' 1 "$rc"
check '12. and the failing jq was the rewrite' yes "$([ -e "$d12f/hit" ] && echo yes)"
check '12. and leaves the manifest whole' "$before_f" "$(cat "$m12f")"
check '12. and reports no row as retired' 0 "$(grep -c '^retired' "$d12f/out")"
d12g="$tmp/m12g"; mkdir -p "$d12g"
m12g="$d12g/chief.fleet.json"; fresh12="$d12g/$KP-12-N87-fresh.md"
printf '# w\n\n## Results\n\n- 11:00 WRAPPED — done\n' > "$fresh12"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N87"}]}\n' "$fresh12" > "$m12g"
out="$(TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" retire "$m12g" --apply 2>/dev/null)"; rc=$?
check '12. the apply over a doc that just wrapped succeeds (rc 0)' 0 "$rc"
check '12. a doc that wrapped under 1 h ago keeps its row' "keep	$m12g	N87	$fresh12	doc changed under 1 h ago" "$out"
check '12. and the row stays in the manifest' "$fresh12" "$(jq -r '.workers[].doc' "$m12g")"
touch -d '2 hours ago' "$fresh12"
out="$(TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" retire "$m12g" 2>/dev/null)"
check '12. the same doc an hour older is retired' "would-retire	$m12g	N87	$fresh12	lock free, no live session, newest marker WRAPPED" "$out"
target12="$d12g/target.md"; link12="$d12g/$KP-12-N86-link.md"
printf '# w\n\n## Results\n\n- 11:00 WRAPPED — done\n' > "$target12"; touch -d '2 hours ago' "$target12"; ln -s target.md "$link12"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N86"}]}\n' "$link12" > "$m12g"
out="$(TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" retire "$m12g" 2>/dev/null)"
check '12. a doc that is a symlink keeps its row, even to an old WRAPPED target' "keep	$m12g	N86	$link12	doc is a symlink" "$out"

d13="$tmp/yotamleo/reg13"; mkdir -p "$d13" "$tmp/home13/.claude/handover" "$tmp/ghbin" "$tmp/gitrepo15/sub"
env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git init -q "$tmp/gitrepo15"
cat > "$tmp/ghbin/gh" <<'STUB'
#!/bin/bash
case "$*" in *"pr list"*) ;; *) exit 0 ;; esac
d=${0%/*}
echo "GH_REPO=${GH_REPO-unset} $(pwd -P)" >> "$d/calls"
n=$(cat "$d/count" 2>/dev/null || echo 0); echo $((n + 1)) > "$d/count"
[ ! -e "$d/fail" ] || exit 1
if [ "$n" -ge 1 ] && [ -e "$d/after" ]; then cat "$d/after"; else cat "$d/list"; fi
STUB
chmod +x "$tmp/ghbin/gh"
printf '{"repos":{"reg13":{"path":"%s","user":"yotamleo"}}}\n' "$tmp/gitrepo15" > "$tmp/home13/.claude/handover/registry.json"
real_home="$HOME"; HOME="$tmp/home13"; export HOME
real_path="$PATH"; PATH="$tmp/ghbin:$PATH"; export PATH
m13="$d13/chief.fleet.json"
mk13() { printf '# w\n\n## Results\n\n%s\n' "$2" > "$d13/$1.md"; touch -d "$3" "$d13/$1.md"; }
mk13 TKT-31-N1301-blocked '- 10:00 LIVE — x
- 11:00 BLOCKED — waiting' '5 days ago'
mk13 TKT-32-N1302-pr '- 11:00 BLOCKED — waiting' '5 days ago'
mk13 TKT-33-N1303-nomarker '' '5 days ago'
mk13 TKT-34-N1304-lock '- 11:00 BLOCKED — waiting' '5 days ago'
mk13 TKT-35-N1305-session '- 11:00 BLOCKED — waiting' '5 days ago'
mk13 TKT-36-N1306-succ '- 11:00 SUCCESSION accepted: a replaces b' '5 days ago'
mk13 TKT-37-N1307-fresh '- 11:00 BLOCKED — waiting' '1 day ago'
mk13 TKT-38-N1308-otherpr '- 11:00 LIVE — x' '9 days ago'
lock13="$d13/queue-lock"
# shellcheck disable=SC2016
printf '#!/bin/bash\ncase "$2" in\n  */TKT-34-*) exit 11 ;;\nesac\nexit 0\n' > "$lock13"; chmod +x "$lock13"
prs13="$tmp/ghbin/list"; printf 'fix/TKT-32-some-fix\nfix/tkt-381-another\nmain-x\n' > "$prs13"
: > "$d13/workers"
for n in blocked pr nomarker lock session succ fresh otherpr; do ls "$d13"/TKT-3?-N13??-"$n".md >> "$d13/workers"; done
jq -R -s '{schema:1, workers: (split("\n") | map(select(. != "")) | map({doc: ., label: (split("/")[-1] | split("-")[2])}))}' "$d13/workers" > "$m13"
WORKER_SESSION_DOC="$d13/TKT-35-N1305-session.md" python3 -c 'import ctypes,time; ctypes.CDLL(None).prctl(15,b"claude",0,0,0); time.sleep(60)' & live13=$!
sleep .2
before13="$(cat "$m13")"
dry="$(TICKET_STATUS_QUEUE_LOCK="$lock13" bash "$SCRIPT" retire "$m13" 2>/dev/null)"; rc=$?
check '13. the dry run succeeds (rc 0)' 0 "$rc"
check '13. the dry run rewrites nothing' "$before13" "$(cat "$m13")"
why13='lock free, no live session, no open PR, doc unchanged 3 days'
check '13. a BLOCKED doc untouched for days is retired with its evidence' 1 "$(grep -c "^would-retire	$m13	N1301	$d13/TKT-31-N1301-blocked.md	$why13, newest marker BLOCKED$" <<<"$dry")"
check '13. a doc with no marker untouched for days is retired' 1 "$(grep -c "^would-retire	$m13	N1303	$d13/TKT-33-N1303-nomarker.md	$why13, no marker$" <<<"$dry")"
check '13. a SUCCESSION doc untouched for days is retired' 1 "$(grep -c "^would-retire	$m13	N1306	$d13/TKT-36-N1306-succ.md	$why13, newest marker SUCCESSION$" <<<"$dry")"
check '13. a row with an open PR on its ticket is kept' 1 "$(grep -c "^keep	$m13	N1302	$d13/TKT-32-N1302-pr.md	open PR names its ticket$" <<<"$dry")"
check '13. a row whose lock is held is kept' 1 "$(grep -c "^keep	$m13	N1304	$d13/TKT-34-N1304-lock.md	lock held$" <<<"$dry")"
check '13. a row a live claude session is on is kept' 1 "$(grep -c "^keep	$m13	N1305	$d13/TKT-35-N1305-session.md	live session$" <<<"$dry")"
check '13. a BLOCKED doc changed under 3 days ago is kept' 1 "$(grep -c "^keep	$m13	N1307	$d13/TKT-37-N1307-fresh.md	newest marker BLOCKED, not wrapped$" <<<"$dry")"
check '13. an open PR on a ticket sharing only a digit prefix does not keep the row' 1 "$(grep -c "^would-retire	$m13	N1308	" <<<"$dry")"
dry="$(FLEET_RETIRE_STALE_DAYS=10 TICKET_STATUS_QUEUE_LOCK="$lock13" bash "$SCRIPT" retire "$m13" 2>/dev/null)"
check '13. a longer FLEET_RETIRE_STALE_DAYS keeps the five-day-old rows' 0 "$(grep -c '^would-retire' <<<"$dry")"
check '13. and names all eight rows as kept' 8 "$(grep -c '^keep' <<<"$dry")"
dry="$(FLEET_RETIRE_STALE_DAYS=010 TICKET_STATUS_QUEUE_LOCK="$lock13" bash "$SCRIPT" retire "$m13" 2>/dev/null)"
check '13. a zero-padded FLEET_RETIRE_STALE_DAYS counts as decimal, not octal' 0 "$(grep -c '^would-retire' <<<"$dry")"
: > "$tmp/ghbin/fail"
dry="$(TICKET_STATUS_QUEUE_LOCK="$lock13" bash "$SCRIPT" retire "$m13" 2>/dev/null)"
rm -f "$tmp/ghbin/fail"
check '13. open PRs that cannot be read keep every evidence-only row' 5 "$(grep -c "	open PRs not ruled out$" <<<"$dry")"
out="$(TICKET_STATUS_QUEUE_LOCK="$lock13" bash "$SCRIPT" retire "$m13" --apply 2>/dev/null)"; rc=$?
kill "$live13" 2>/dev/null; wait "$live13" 2>/dev/null
check '13. the apply succeeds (rc 0)' 0 "$rc"
check '13. the apply retires the four gone rows' 4 "$(grep -c '^retired' <<<"$out")"
check '13. and only the live-evidence rows stay' "N1302
N1304
N1305
N1307" "$(jq -r '.workers[].label' "$m13")"
d14="$tmp/yotamleo/other14"; mkdir -p "$d14"
m14="$d14/chief.fleet.json"
printf '# w\n\n## Results\n\n- 11:00 BLOCKED — waiting\n' > "$d14/TKT-41-N1401-pr.md"; touch -d '5 days ago' "$d14/TKT-41-N1401-pr.md"
printf '# w\n\n## Results\n\n- 11:00 WRAPPED — done\n' > "$d14/TKT-42-N1402-wrapped.md"; touch -d '5 days ago' "$d14/TKT-42-N1402-wrapped.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1401"},{"doc":"%s","label":"N1402"}]}\n' "$d14/TKT-41-N1401-pr.md" "$d14/TKT-42-N1402-wrapped.md" > "$m14"
dry="$(FLEET_RETIRE_STALE_DAYS=3 TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" retire "$m14" 2>/dev/null)"
check '14. a bucket with no registered repo keeps a row whose PRs cannot be checked' 1 "$(grep -c "^keep	$m14	N1401	$d14/TKT-41-N1401-pr.md	repo unknown$" <<<"$dry")"
check '14. and a wrapped row there is still retired by its marker' 1 "$(grep -c "^would-retire	$m14	N1402	" <<<"$dry")"
out="$(FLEET_RETIRE_STALE_DAYS=3 TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" retire "$m14" --apply 2>/dev/null)"
check '14. the apply leaves the unchecked row in the manifest' "$d14/TKT-41-N1401-pr.md" "$(jq -r '.workers[].doc' "$m14")"
HOME="$real_home"; export HOME
mkdir -p "$tmp/home15/.claude/handover" "$tmp/yotamleo/reg15a" "$tmp/yotamleo/reg15b" "$tmp/yotamleo/reg16"
printf '{"repos":{"reg15a":{"path":"%s","user":"yotamleo"},"reg15b":{"path":"%s","user":"yotamleo"},"reg16":{"path":"%s","user":"yotamleo"}}}\n' "$tmp/gitrepo15/sub" "$tmp/gitrepo15" "$tmp/gitrepo15" > "$tmp/home15/.claude/handover/registry.json"
printf 'fix/tkt-51-something\n' > "$tmp/ghbin/list"
rm -f "$tmp/ghbin/calls" "$tmp/ghbin/count"
for b in reg15a reg15b; do
    for k in 51:pr 52:gone; do
        printf '# w\n\n## Results\n\n- 11:00 BLOCKED — waiting\n' > "$tmp/yotamleo/$b/TKT-${k%%:*}-N15${k%%:*}-${k##*:}.md"; touch -d '5 days ago' "$tmp/yotamleo/$b/TKT-${k%%:*}-N15${k%%:*}-${k##*:}.md"
    done
    printf '{"schema":1,"workers":[{"doc":"%s/TKT-51-N1551-pr.md","label":"N1551"},{"doc":"%s/TKT-52-N1552-gone.md","label":"N1552"}]}\n' "$tmp/yotamleo/$b" "$tmp/yotamleo/$b" > "$tmp/yotamleo/$b/chief.fleet.json"
done
dry="$(GH_REPO=other/repo HOME="$tmp/home15" FLEET_RETIRE_STALE_DAYS=3 TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" retire "$tmp/yotamleo/reg15a/chief.fleet.json" 2>/dev/null)"
check '15. a registered path inside another checkout keeps its rows' 2 "$(grep -c "	open PRs not ruled out$" <<<"$dry")"
check '15. and asks gh nothing' no "$([ -e "$tmp/ghbin/calls" ] && echo yes || echo no)"
dry="$(GH_REPO=other/repo HOME="$tmp/home15" FLEET_RETIRE_STALE_DAYS=3 TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" retire "$tmp/yotamleo/reg15b/chief.fleet.json" 2>/dev/null)"
check '15. a registered repo root is asked, and an open PR on the ticket keeps the row' 1 "$(grep -c "^keep	.*N1551.*open PR names its ticket$" <<<"$dry")"
check '15. a ticket with no open PR there is retired' 1 "$(grep -c "^would-retire	.*N1552" <<<"$dry")"
check '15. gh never sees the inherited GH_REPO' 0 "$(grep -c -v '^GH_REPO=unset ' "$tmp/ghbin/calls")"
check '15. gh runs in the registered repo root' 0 "$(grep -c -v "^GH_REPO=unset $(cd -P "$tmp/gitrepo15" && pwd -P)\$" "$tmp/ghbin/calls")"
d16="$tmp/yotamleo/reg16"; m16="$d16/chief.fleet.json"
printf '# w\n\n## Results\n\n- 11:00 BLOCKED — waiting\n' > "$d16/TKT-61-N1661-late.md"; touch -d '5 days ago' "$d16/TKT-61-N1661-late.md"
printf '{"schema":1,"workers":[{"doc":"%s/TKT-61-N1661-late.md","label":"N1661"}]}\n' "$d16" > "$m16"
printf 'main-x\n' > "$tmp/ghbin/list"; printf 'fix/tkt-61-opened-late\n' > "$tmp/ghbin/after"
rm -f "$tmp/ghbin/count"
out="$(HOME="$tmp/home15" FLEET_RETIRE_STALE_DAYS=3 TICKET_STATUS_QUEUE_LOCK="$free" bash "$SCRIPT" retire "$m16" --apply 2>/dev/null)"
check '16. a PR opened after the first read and before the rewrite keeps the row' "keep	$m16	N1661	$d16/TKT-61-N1661-late.md	open PR names its ticket" "$out"
check '16. and the row stays in the manifest' "$d16/TKT-61-N1661-late.md" "$(jq -r '.workers[].doc' "$m16")"
check '16. the open-PR list was read twice' 2 "$(cat "$tmp/ghbin/count")"
m17="$tmp/m11/long.fleet.json"
l1="$tmp/m11/KP-1-N1-t3-long-2026-11-24.md"
id79="mcp:launch:$(printf 'a%.0s' $(seq 1 68))"
idmax="$(printf 'b%.0s' $(seq 1 256))"
idover="$(printf 'c%.0s' $(seq 1 257))"
check '17. the long id fixture is 79 characters' 79 "${#id79}"
bash "$SCRIPT" add "$m17" --lane t3 --lockless "$l1" >/dev/null 2>&1
bash "$SCRIPT" t3 set "$m17" "$l1" --thread "$id79" >/dev/null 2>&1; rc=$?
check '17. t3 set takes a 79 character thread id' "0 $id79" "$rc $(jq -r '.workers[0].t3_thread' "$m17")"
bash "$SCRIPT" t3 set "$m17" "$l1" --thread "$idmax" >/dev/null 2>&1; rc=$?
check '17. t3 set takes a 256 character thread id' "0 $idmax" "$rc $(jq -r '.workers[0].t3_thread' "$m17")"
bash "$SCRIPT" t3 set "$m17" "$l1" --thread "$idover" >/dev/null 2>&1; rc=$?
check '17. t3 set refuses a 257 character thread id (rc 2)' "2 $idmax" "$rc $(jq -r '.workers[0].t3_thread' "$m17")"
bash "$SCRIPT" t3 unbind "$m17" "$id79" >/dev/null 2>&1; rc=$?
check '17. t3 unbind takes a 79 character thread id and tombstones it' "0 $id79" "$rc $(jq -r '.t3_tombstones[0].thread' "$m17")"
bash "$SCRIPT" t3 unbind "$m17" "$idmax" >/dev/null 2>&1; rc=$?
check '17. t3 unbind takes a 256 character thread id and removes its row' "0 0" "$rc $(jq '.workers | length' "$m17")"
bash "$SCRIPT" t3 unbind "$m17" "$idover" >/dev/null 2>&1; rc=$?
check '17. t3 unbind refuses a 257 character thread id (rc 2)' "2 2" "$rc $(jq '.t3_tombstones | length' "$m17")"
PATH="$real_path"; export PATH

mkdir -p "$tmp/m18"
sdoc="$tmp/m18/ACME-1-S0a1b2c3d-sign-2026-12-09.md"; odoc="$tmp/m18/ACME-2-S0a1b2c3d-sign-2026-12-09.md"
check '18. census on a doc no session carries is dead' dead "$(bash "$SCRIPT" census "$sdoc" 2>/dev/null)"
HIMMEL_SIGNER_DOC="$sdoc" python3 -c 'import ctypes,time; ctypes.CDLL(None).prctl(15,b"claude",0,0,0); time.sleep(30)' & live18=$!
sleep .2
check '18. census on a doc a claude session carries as HIMMEL_SIGNER_DOC is live' live "$(bash "$SCRIPT" census "$sdoc" 2>/dev/null)"
check '18. census on another doc stays dead beside it' dead "$(bash "$SCRIPT" census "$odoc" 2>/dev/null)"
bash "$SCRIPT" census "$sdoc" >/dev/null 2>&1; rc=$?
check '18. census returns rc 0' 0 "$rc"
kill "$live18" 2>/dev/null; wait "$live18" 2>/dev/null
bash "$SCRIPT" census >/dev/null 2>&1; rc=$?
check '18. census with no doc is a usage error (rc 2)' 2 "$rc"
px="$tmp/m18/proc"; mkdir -p "$px/self" "$px/4242"
printf 'claude\n' > "$px/4242/comm"; printf '4242 (claude) S 1 1 1 0 0\n' > "$px/4242/stat"
check '18. census with a claude process whose environment cannot be read is unreadable' unreadable "$(FLEET_MANIFEST_PROC_ROOT="$px" bash "$SCRIPT" census "$sdoc" 2>/dev/null)"
printf '%s\0' "HIMMEL_SIGNER_DOC=$sdoc" > "$px/4242/environ"
check '18. census on a fixture proc root reads the signer doc from its environment' live "$(FLEET_MANIFEST_PROC_ROOT="$px" bash "$SCRIPT" census "$sdoc" 2>/dev/null)"

mkdir -p "$tmp/m19"
m19="$tmp/m19/x.fleet.json"; d19="$tmp/m19/ACME-1-N1-x.md"
bash "$SCRIPT" add "$m19" "$d19" --lane t3 >/dev/null 2>&1
enc="thread:delegated-task:command%3Amcp%3A5a6f6779-127c-4863-b7f7-05201043a7f4%3Adelegate-task%3A$(printf 'a%.0s' $(seq 1 60))"
bash "$SCRIPT" t3 set "$m19" "$d19" --thread "$enc" >/dev/null 2>&1; rc=$?
check '19. t3 set takes an encoded child thread id over 128 characters' "0 $enc" "$rc $(jq -r '.workers[0].t3_thread' "$m19")"
bash "$SCRIPT" t3 unbind "$m19" "$enc" >/dev/null 2>&1; rc=$?
check '19. t3 unbind takes it too' "0 0 $enc" "$rc $(jq '.workers | length' "$m19") $(jq -r '.t3_tombstones[0].thread' "$m19")"
id256="$(printf 'a%.0s' $(seq 1 256))"
bash "$SCRIPT" t3 unbind "$m19" "$id256" >/dev/null 2>&1; rc=$?
check '19. t3 unbind takes 256 characters' 0 "$rc"
bash "$SCRIPT" t3 unbind "$m19" "${id256}a" >/dev/null 2>&1; rc=$?
check '19. t3 unbind refuses 257 characters (rc 2)' 2 "$rc"
bash "$SCRIPT" t3 unbind "$m19" 'thr/slash' >/dev/null 2>&1; rc=$?
check '19. t3 unbind still refuses a slash (rc 2)' 2 "$rc"

if [ "$fails" -eq 0 ]; then
    echo "PASS - test-fleet-manifest.sh"
    exit 0
fi
echo "FAIL - test-fleet-manifest.sh ($fails failure(s))"
exit 1
