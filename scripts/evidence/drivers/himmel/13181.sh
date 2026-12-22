#!/usr/bin/env bash
# evidence: four shell suites keep their verdict on a loaded or unluckily named host: a 1688 ms hook run passes, a 3500 s marker stays fresh in a slow run, a temp path holding N7 closes only worker N7, and a cache swap is never read half-written.
# verify: fix
# mutate: scripts/telegram/test-break-glass.sh::case "${3##*/}" in ACME-1-N7-*) exit 0
# not-shown: the full suite runs, which take minutes and are quoted in the PR body (https://github.com/yotamleo-org/Himmel)
# shellcheck disable=SC2016
set -u

cd "${EVIDENCE_REPO:-.}" || exit 2
set -- \
    scripts/hooks/test-block-chokepoint-env-prefix.sh \
    scripts/handover/chief-kit/test-auto-go.sh \
    scripts/telegram/test-break-glass.sh \
    scripts/lib/test-bank-preflight.sh
for f in "$@"; do
    [ -f "$f" ] || { echo "setup: $f is absent"; exit 2; }
done
hook=$1 auto=$2 glass=$3 bank=$4
command -v jq >/dev/null 2>&1 || { echo "setup: jq is absent"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-13181.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""

echo "== 1. the 200-redirect latency row, replayed on a simulated clock"
at="$(grep -nF "rep_text 'echo x >f; ' 200" "$hook" | cut -d: -f1)"
case "$at" in ''|*[!0-9]*) echo "setup: the latency row is missing or repeated"; exit 2 ;; esac
{
    printf '%s\n' 'unset EPOCHREALTIME; EPOCHREALTIME=1000.000000; CASES=0 FAILED=0' \
        'j() { :; }; rep_text() { :; }; run() { RC=0; EPOCHREALTIME=$ENDS; }'
    awk -v s="$((at - 1))" 'NR >= s { print } NR > s && /^    fi$/ { exit }' "$hook"
} > "$w/latency.sh"
fast="$(ENDS=1001.688000 "$BASH" "$w/latency.sh" 2>&1)"
slow="$(ENDS=1003.100000 "$BASH" "$w/latency.sh" 2>&1)"
echo "   a 1688 ms run: ${fast%% *}; a 3100 ms run: ${slow%% *}"
[ "${fast%% *}" = PASS ] || bad="$bad latency-1688ms"
[ "${slow%% *}" = FAIL ] || bad="$bad latency-unbounded"

echo "== 2. the 3500 s marker rows, 200 s into the suite"
{
    cat <<'EOF'
tmp="$1" SHA=0123456789 PNOW=$(( $(date +%s) - 200 ))
gofresh() { :; }
pending() { MARK=$3; }
run() {
    local age=$(( $(date +%s) - MARK ))
    OUT="ESCALATE auto-go 5 judge-pending: judge qp"
    [ "$age" -lt 3600 ] || OUT="$OUT; stale past 60 min"
}
contains() { case "$2" in *"$3"*) echo "ok" ;; *) echo "FAIL $1" ;; esac; }
lacks() { case "$2" in *"$3"*) echo "FAIL $1" ;; *) echo "ok" ;; esac; }
EOF
    sed -n '/^REAL_DATE=/,/^PE=/p' "$auto"
    printf '%s\n' 'date() { case "$PATH" in "$tmp/dateshim":*) "$BASH" "$tmp/dateshim/date" "$@" ;; *) command date "$@" ;; esac; }'
    grep -A2 -F -- '- 3500))"' "$auto"
} > "$w/marker.sh"
"$BASH" "$w/marker.sh" "$w" > "$w/marker.out" 2>&1
sed 's/^/   /' "$w/marker.out"
[ "$(grep -c '^ok$' "$w/marker.out")" -eq 2 ] && [ "$(wc -l < "$w/marker.out")" -eq 2 ] || bad="$bad marker-aged"

echo "== 3. the stub closer under a temp path that holds N7"
sed -n '/^cat > "\$TMP\/bin\/closer" <</,/^EOF$/p' "$glass" | sed '1d;$d' > "$w/closer"
[ -s "$w/closer" ] || { echo "setup: the stub closer is missing"; exit 2; }
for d in plain run.xN7x; do
    b="$w/$d/bucket"
    for n in N7 N8; do
        CLOSE_LOG="$w/close.log" "$BASH" "$w/closer" --fleet "$b/f.json" "$b/ACME-1-$n-x-2026-10-09.md" 2>/dev/null
        rc=$?
        echo "   $d, worker $n: exit $rc"
        case "$n:$rc" in N7:0|N8:3) ;; *) bad="$bad closer-$d-$n" ;; esac
    done
done

echo "== 4. each cache swap, read in the middle of its copy"
grep -F 'case "$*" in ' "$bank" | grep -F ' cp "$W/sc-' > "$w/swaps"
swaps="$(wc -l < "$w/swaps" | tr -d ' ')"
[ "$swaps" -eq 3 ] || bad="$bad swap-count-$swaps"
cat > "$w/swap.sh" <<'EOF'
W="$1"
cp() {
    : > "$2"
    jq -e .v "$W/sc.json" > /dev/null 2>&1 || echo torn
    command cp "$1" "$2"
}
set -- '.extra_usage.utilization then .account else empty'
EOF
n=0
while IFS= read -r line; do
    n=$((n + 1))
    mkdir "$w/s$n"
    echo '{"v":"old"}' > "$w/s$n/sc.json"
    echo '{"v":"new"}' | tee "$w/s$n/sc-next.json" > "$w/s$n/sc-other.json"
    { cat "$w/swap.sh"; printf '%s\n' "$line"; } > "$w/s$n/run.sh"
    mid="$("$BASH" "$w/s$n/run.sh" "$w/s$n" 2>&1)"
    end="$(jq -r .v "$w/s$n/sc.json" 2>/dev/null)"
    echo "   swap $n: mid-copy read ${mid:-whole}, afterwards ${end:-unreadable}"
    [ -z "$mid" ] && [ "$end" = new ] || bad="$bad swap-$n"
done < "$w/swaps"

echo "== 5. the two swaps beside a live preflight finish before the jq answer is out"
awk -v d="$w" '
    /^  jq\(\) \{$/ { b = ""; on = 1 }
    on { b = b $0 "\n" }
    on && /^  \}$/ { on = 0; if (b ~ /extra_usage\.utilization.*sc-next/) print b > (d "/stub" ++n) }' "$bank"
for n in 1 2; do
    [ -s "$w/stub$n" ] || { echo "setup: jq stub $n is missing"; exit 2; }
    mkdir "$w/o$n"
    echo '{"v":"old"}' > "$w/o$n/sc.json"
    echo '{"v":"new"}' > "$w/o$n/sc-next.json"
    {
        printf '%s\n' 'W="$1"; late() { [ ! -s "$W/out" ] || echo late > "$W/late"; }' \
            'cp() { late; command cp "$@"; }; mv() { late; command mv "$@"; }'
        cat "$w/stub$n"
        printf '%s\n' 'jq -nr "1 # .extra_usage.utilization" > "$W/out"'
    } > "$w/o$n/run.sh"
    "$BASH" "$w/o$n/run.sh" "$w/o$n" || bad="$bad stub-exit-$n"
    got="answer $(cat "$w/o$n/out"), cache $(jq -r .v "$w/o$n/sc.json"), swap $([ -e "$w/o$n/late" ] && echo after || echo before) the answer"
    echo "   stub $n: $got"
    [ "$got" = "answer 1, cache new, swap before the answer" ] || bad="$bad order-$n"
done

echo
if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; else echo "EVIDENCE-CLAIM fails:$bad"; exit 1; fi
