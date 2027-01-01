#!/usr/bin/env bash
# feature: evidence
# evidence: when InstaBox's included starts are used up, the test pool and the recorder say so and when new ones come, and a start InstaBox refuses for that is a plain no for the pool.
# verify: fix
# mutate: scripts/vm/boat/lib/provider-instabox.sh::if why=$(instabox_used_up
# not-shown: that the run then goes on to Boat; the suite of the pool checks it.
# not-shown: a real used-up account; instabox and gh here are fixtures, with answers shaped like the service's own.
# shellcheck disable=SC2016,SC2034
set -u
umask 022
tree="$PWD"
broken() { echo "set-up: $1"; exit 3; }
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
d="$(mktemp -d "${TMPDIR:?}/ev-14689.XXXXXX")" || broken "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$d"' EXIT
r="$d/repo"
export HOME="$d/home"
mkdir -p "$HOME" "$d/bin" "$r/scripts/evidence" "$r/scripts/vm/google" "$r/scripts/vm/boat" "$r/scripts/vm/ci-runner" "$r/.github/ci-image" || broken setup
cp "$tree/scripts/evidence/record-on-boat.sh" "$tree/scripts/evidence/compose.mjs" "$r/scripts/evidence/" || broken copy
cp "$tree/scripts/evidence/instabox-usage.jq" "$r/scripts/evidence/" 2>/dev/null
{ mkdir -p "$r/scripts/lib" && cp "$tree/scripts/lib/prim.sh" "$r/scripts/lib/"; } || broken copy
printf '#!/bin/sh\necho 999\n' >"$r/scripts/vm/google/google-pool.sh"
printf '#!/bin/sh\nexit 0\n' >"$r/scripts/vm/boat/boat-pool.sh"
sum="$(printf 'a%.0s' $(seq 64))"
printf 'GITLEAKS_VERSION=9.9.9\nGITLEAKS_SHA256=%s\nNODE_VERSION=7.7.7\nNODE_SHA256=%s\nBUN_VERSION=8.8.8\nBUN_SHA256=%s\n' "$sum" "$sum" "$sum" >"$r/scripts/vm/ci-runner/check25-tools.sh"
printf 'ARG SHFMT_VERSION=6.6.6\nARG SHFMT_SHA256=%s\n' "$sum" >"$r/.github/ci-image/Dockerfile"
g() { git -C "$r" -c user.name=t -c user.email=t "$@"; }
{ git -C "$d" init -q -b main repo && g add -A && g commit -q -m base && g update-ref refs/remotes/origin/main HEAD; } || broken "no fixture repository"
export SHA
SHA="$(g rev-parse HEAD)" || broken "no fixture commit"

cat >"$d/bin/gh" <<'SH'
#!/usr/bin/env bash
n=100
title="fix: [HIMMEL-$n] fixture"
case "$*" in
    "pr view "*) jq -cn --arg s "$SHA" --arg t "$title" --arg b "fix/himmel-$n" '{number: 7, url: "u", state: "OPEN", isCrossRepository: false, baseRefOid: $s, headRefOid: $s, mergeCommit: null, title: $t, headRefName: $b}' ;;
    *"/commits?"*) jq -cn --arg s "$SHA" --arg t "$title" '[{sha: $s, commit: {message: $t}}]' ;;
    *) echo '{"commits":1}' ;;
esac
SH
cat >"$d/bin/instabox" <<'SH'
#!/usr/bin/env bash
case "$1" in
    usage) cat "$HOME/usage" ;;
    create) [ ! -e "$HOME/after" ] || cp "$HOME/after" "$HOME/usage"; cat "$HOME/answer"; exit 5 ;;
    rm) exit 4 ;;
    ls) echo "[]" ;;
esac
SH
chmod +x "$d/bin/gh" "$d/bin/instabox" || broken "cannot mark the fixtures"

free='{org: {id: "demo"}, machines: 0, limits: {maxMachines: 9}, cost: {allowanceUSD: 100, costUSD: 1.2, overageUSD: 0, creditsUSD: 0, creditsUsedUSD: 9.86,
    starts: {enforced: true, extraStarts: "fail", nextStartUSD: 0, extraMonthUSD: 0,
        windows: [{window: "day", used: 9, included: 2500, max: 2500}, {window: "hour", used: 9, included: 700, max: 700}, {window: "minute", used: 1, included: 50, max: 50}]}}}'
day='.cost.starts |= (.nextStartUSD = null | .windows[0] |= (.used = 2500 | .freesAt = "2027-01-02T00:00:00Z"))'
hour='.cost.starts |= (.nextStartUSD = null | .windows[1] |= (.used = 700 | .freesAt = "2027-01-01T18:40:12Z"))'
usage() { jq -cn "$free | $1" >"$HOME/$2" && [ -s "$HOME/$2" ] || broken "no usage answer"; }
SCRATCH="$d" TIMEOUT=60
PATH="$d/bin:$PATH"
HERE="$tree/scripts/vm/boat"
log() { echo "  $*"; }
now() { NOW=$(date +%s); }
cp "$tree"/scripts/vm/boat/lib/provider-instabox.sh "$d/pool.sh" || broken copy
. "$d/pool.sh" || broken "no pool code"
bad=""
want() { grep -qF -- "$2" <<<"$out" || bad="${bad:-$1}"; printf '%s\n%s\n' "$1" "$out"; }
pool() {
    out="$(instabox_start pool-x demo clean '{"org":"demo","atOnce":9,"startsPerDay":2500,"maxCredit":50}')"
    case "$?" in 1) out+=$'\n  -> a plain no' ;; 2) out+=$'\n  -> stops, start unclear' ;; *) broken "the pool started a machine" ;; esac
}
today="the included starts for today are used up; new ones from 2027-01-02 00:00:00 UTC"
echo '{"error":{"code":"rate_limited","status":429}}' >"$HOME/answer"
usage "$day" usage; pool; want "Pool, the day's starts are used up" "$today"
usage "$hour" usage; pool; want "Pool, the hour's starts are used up" "the included starts for this hour are used up; new ones from 2027-01-01 18:40:12 UTC"
usage . usage; usage "$day" after; pool; want "Pool, another run took the last start" "a plain no"
rm "$HOME/after"; usage . usage; echo '{"error":{"code":"internal"}}' >"$HOME/answer"; pool; want "Pool, a start that failed in another way" "stops, start unclear"
usage "$day" usage
(cd "$r" && bash scripts/evidence/record-on-boat.sh --ticket TEST-1 --pr 7 --slug fixture-org/fixture-repo --out "$d/rec" --place instabox) >"$d/log" 2>&1
grep -qx 'EVIDENCE-REFUSED no-sandbox-available' "$d/log" || broken "the recorder stopped before the check"
out="$(grep -o 'InstaBox: .*' "$d/log")" || out="no reason given"
out="  refused; $out"
want "Recorder, the day's starts are used up" "$today"
[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
