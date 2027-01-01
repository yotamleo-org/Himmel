#!/usr/bin/env bash
# feature: evidence
# evidence: a recording starts on the paid InstaBox plan's allowance when the next start is free, and on nothing beyond it.
# verify: fix
# mutate: scripts/evidence/record-on-boat.sh::[ -z "$why" ] || { say
# not-shown: a real InstaBox account; gh and instabox here are fixtures, with an answer shaped like the plan's real one.
# shellcheck disable=SC2016
set -u
umask 022
tree="$PWD"
broken() { echo "set-up: $1"; exit 3; }
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
d="$(mktemp -d "${TMPDIR:?}/ev-14687.XXXXXX")" || broken "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$d"' EXIT
r="$d/repo"
export HOME="$d/home" D="$d"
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
    usage) cat "$D/usage" ;;
    create) echo started >"$D/started"; exit 6 ;;
esac
SH
chmod +x "$d/bin/gh" "$d/bin/instabox" || broken "cannot mark the fixtures"

bad=""
ask() {
    rm -rf "$d/rec" "$d/started"
    jq -cn '{cost: {allowanceUSD: 100, costUSD: 1.2, overageUSD: 0, creditsUSD: 0, creditsUsedUSD: 9.86,
        starts: {enforced: true, extraStarts: "pay", nextStartUSD: 0, extraStartUSD: 0.05, extraDayCapUSD: 15, extraDayUSD: 0, extraMonthUSD: 0}}}' | jq -c "$3" >"$d/usage"
    [ -s "$d/usage" ] || broken "no usage answer"
    (cd "$r" && PATH="$d/bin:$PATH" bash scripts/evidence/record-on-boat.sh --ticket TEST-1 --pr 7 --slug fixture-org/fixture-repo --out "$d/rec" --place instabox) >"$d/log" 2>&1
    got=refused
    [ ! -e "$d/started" ] || got=starts
    grep -qx 'EVIDENCE-REFUSED no-sandbox-available' "$d/log" || broken "the recorder stopped before the money check: $(tail -n 1 "$d/log")"
    printf '%-52s %s\n' "$1" "$got"
    [ "$got" = "$2" ] || bad="${bad:-$1: $got, not $2}"
}
echo "Plan: 100 dollars, no prepaid credit, next start free"
ask "98.80 dollars of the allowance left" starts .
ask "2 dollars left, the reserve" refused '.cost.costUSD = 98'
ask "allowance used up" refused '.cost.costUSD = 100'
ask "the next start costs 0.05 dollars" refused '.cost.starts.nextStartUSD = 0.05'
ask "0.10 dollars of overage" refused '.cost.overageUSD = 0.1'
[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
