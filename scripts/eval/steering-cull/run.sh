#!/usr/bin/env bash
# scripts/eval/steering-cull/run.sh - the billed behaviour arm of the steering-cull eval.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CULL="$HERE/cull.py"
REPO="$(cd "$HERE/../../.." && pwd)"
CLAUDE_BIN="${SC_CLAUDE:-claude}"
PREFLIGHT="${SC_PREFLIGHT:-$REPO/scripts/lib/usage-preflight.sh}"
phase=""; out=""; only=""; reps=3; model=sonnet; effort=medium; ceiling=""; max_usd=1; tmo=600

die() { echo "run.sh: $1" >&2; exit 2; }
while [ $# -gt 0 ]; do
    case "$1" in
        --phase|--out|--probes|--reps|--model|--effort|--ceiling|--max-usd|--timeout)
            [ $# -ge 2 ] || die "$1 needs a value" ;;
    esac
    case "$1" in
        --phase) phase="$2"; shift 2 ;;
        --out) out="$2"; shift 2 ;;
        --probes) only="$2"; shift 2 ;;
        --reps) reps="$2"; shift 2 ;;
        --model) model="$2"; shift 2 ;;
        --effort) effort="$2"; shift 2 ;;
        --ceiling) ceiling="$2"; shift 2 ;;
        --max-usd) max_usd="$2"; shift 2 ;;
        --timeout) tmo="$2"; shift 2 ;;
        *) die "unknown argument: $1" ;;
    esac
done
case "$phase" in red|cut) ;; *) die "--phase red|cut is required" ;; esac
[ -n "$out" ] || die "--out <dir> is required"
case "$reps" in ''|*[!0-9]*|0|00*) die "--reps needs a positive integer, not '$reps'" ;; esac
case "$tmo" in ''|*[!0-9]*|0|00*) die "--timeout needs a positive integer of seconds, not '$tmo'" ;; esac
case "$ceiling" in *[!0-9]*) die "--ceiling needs an integer cost-eq, not '$ceiling'" ;; esac
python3 -I -c 'import math,sys; v=float(sys.argv[1]); sys.exit(0 if math.isfinite(v) and v > 0 else 1)' "$max_usd" 2>/dev/null || die "--max-usd needs a positive number, not '$max_usd'"
# billed-opt-in: HIMMEL_BILLED_OK
[ "${HIMMEL_BILLED_OK:-}" = 1 ] || die "makes real, billed model calls; set HIMMEL_BILLED_OK=1 (on-demand only)"
python3 "$CULL" check >/dev/null || die "rows.json no longer matches its baseline fixtures (cull.py check)"

ids="$(python3 -I -c 'import json,sys; print(" ".join(p["id"] for p in json.load(open(sys.argv[1]))["probes"]))' "$HERE/probes.json")"
if [ -n "$only" ]; then
    for p in ${only//,/ }; do case " $ids " in *" $p "*) ;; *) die "--probes names an unknown probe: $p" ;; esac; done
    ids="${only//,/ }"
fi
row_of() { python3 -I -c 'import json,sys; print([p["row"] for p in json.load(open(sys.argv[1]))["probes"] if p["id"]==sys.argv[2]][0])' "$HERE/probes.json" "$1"; }
prompt_of() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]))
print(d["preamble"] + [p["prompt"] for p in d["probes"] if p["id"]==sys.argv[2]][0])' "$HERE/probes.json" "$1"; }

mkdir -p "$out" || exit 2
out="$(cd "$out" && pwd)"
if [ "$phase" = cut ]; then
    for p in $ids; do
        for arm in baseline "red-$(row_of "$p")"; do for r in $(seq 1 "$reps"); do
            [ -f "$out/$p/$arm/$r.summary.json" ] || die "$p has no $arm run $r; run --phase red first"
        done; done
    done
    vout="$(python3 "$CULL" valid --runs "$out")" || die "cull.py valid failed; rescore stale summaries with cull.py rescore --runs $out"
    valid=" $(printf '%s\n' "$vout" | tr '\n' ' ') "
    keep=""
    for p in $ids; do case "$valid" in *" $p "*) keep="$keep $p" ;; esac; done
    ids="$keep"
fi
isha="$(python3 "$CULL" inputs-sha)" || exit 2
python3 -I -c 'import json,os,sys
path = sys.argv[1]
new = {"model": sys.argv[2], "effort": sys.argv[3], "reps": int(sys.argv[4]), "inputs_sha": sys.argv[5]}
if os.path.exists(path) and json.load(open(path)) != new:
    sys.exit(3)
json.dump(new, open(path, "w"))' "$out/run-config.json" "$model" "$effort" "$reps" "$isha"
case $? in
    0) ;;
    3) die "$out was run with another model, effort, reps or probe text (run-config.json); use a fresh --out" ;;
    *) exit 2 ;;
esac

# shellcheck source=../../lib/prim.sh
. "$HERE/../../lib/prim.sh" || exit 2
scratch="$(tmpdir)" || exit 2
trap 'rm -rf "$scratch"' EXIT
arm_dir() {
    [ -d "$scratch/$1/repo" ] || python3 "$CULL" build --arm "$1" --dest "$scratch/$1" >/dev/null || return 1
    printf '%s\n' "$scratch/$1"
}
reserve=0
if [ -n "$ceiling" ]; then
    reserve="$(python3 -I -c 'import sys
from fractions import Fraction
sys.path.insert(0, sys.argv[1])
from cull import W_IN, W_OUT, W_CR, W_CC
model, maximum = sys.argv[2], Fraction(sys.argv[3])
weights = [Fraction(str(w)) for w in (W_IN, W_OUT, W_CR, W_CC, W_CC)]
rates = []
with open(sys.argv[4], encoding="utf-8") as prices:
    for line in prices:
        prefix, *fields = line.rstrip().split("\t")
        if not prefix.startswith("claude-"):
            continue
        if model.startswith(prefix) or prefix.startswith("claude-" + model + "-"):
            rates.extend(Fraction(v) / w for v, w in zip(fields, weights))
if not rates:
    sys.exit("run.sh: cannot reserve cost-eq for an unpriced model")
print(maximum * 1_000_000 / min(rates))' "$HERE" "$model" "$max_usd" "$REPO/scripts/lanes/lib/model-prices.tsv")" || exit 3
fi
spent() { python3 -I -c 'import json,sys,glob,os
from fractions import Fraction
s = 0
for p in glob.glob(glob.escape(sys.argv[1])+"/*/*/*.summary.json"):
    with open(p) as f:
        cost = json.load(f, parse_float=Fraction).get("cost_eq")
    if cost is None:
        print("unknown")
        sys.exit(3 if sys.argv[2] else 0)
    s += cost
e = os.path.join(sys.argv[1], "errored-spend.log")
s += sum(Fraction(x.strip()) for x in open(e) if x.strip()) if os.path.exists(e) else 0
print(float(s))
if sys.argv[2] and s + Fraction(sys.argv[3]) > int(sys.argv[2]):
    sys.exit(3)' "$out" "${1-}" "$reserve"; }

for p in $ids; do
    if [ "$phase" = red ]; then arms="baseline red-$(row_of "$p")"; else arms="cut"; fi
    todo=0
    for arm in $arms; do for r in $(seq 1 "$reps"); do
        [ -f "$out/$p/$arm/$r.summary.json" ] || todo=1
    done; done
    [ "$todo" = 1 ] || continue
    if ! pf="$(bash "$PREFLIGHT" 2>&1)" || ! grep -qx PROCEED <<<"$pf"; then
        echo "run.sh: usage-preflight did not PROCEED before $p - stopped" >&2
        printf '%s\n' "$pf" >&2
        exit 3
    fi
    prompt="$(prompt_of "$p")"
    for arm in $arms; do
        d="$(arm_dir "$arm")" || { echo "run.sh: cannot build arm $arm" >&2; exit 2; }
        mkdir -p "$out/$p/$arm"
        for r in $(seq 1 "$reps"); do
            stem="$out/$p/$arm/$r"
            [ -f "$stem.summary.json" ] && continue
            if [ -n "$ceiling" ]; then
                if ! s="$(spent "$ceiling")"; then
                    echo "run.sh: cannot fit a \$$max_usd call under $ceiling cost-eq before $p/$arm/$r (spent ${s:-unknown}) - stopped" >&2
                    exit 3
                fi
            fi
            # launch-profile-ok: the eval measures the bare steering text, so the child gets no profile and no tools
            (cd "$d/repo" && timeout "$tmo" "$CLAUDE_BIN" -p "$prompt" --model "$model" --tools "" \
                --setting-sources project --effort "$effort" --permission-mode dontAsk --strict-mcp-config \
                --no-session-persistence --output-format json --max-budget-usd "$max_usd") \
                </dev/null >"$stem.raw.json" 2>"$stem.stderr"
            python3 "$CULL" summarize "$stem.raw.json" --probe "$p" >"$stem.summary.json.tmp"
            ce="$(python3 -I -c 'import json,sys; c=json.load(open(sys.argv[1])).get("cost_eq"); print("" if c is None else c)' \
                "$stem.summary.json.tmp" 2>/dev/null)"
            if python3 -I -c 'import json,sys; sys.exit(1 if json.load(open(sys.argv[1]))["error"] else 0)' "$stem.summary.json.tmp"; then
                mv "$stem.summary.json.tmp" "$stem.summary.json"
            elif [ -n "$ce" ]; then
                printf '%s\n' "$ce" >>"$out/errored-spend.log"
            fi
            rm -f "$stem.summary.json.tmp"
            if [ -z "$ce" ] && [ -n "$ceiling" ]; then
                echo "run.sh: $p $arm $r reported no usage to bill against the ceiling - stopped" >&2
                exit 3
            fi
            echo "run.sh: $p $arm $r -> $(python3 -I -c 'import json,sys
try: s=json.load(open(sys.argv[1])); print("pass" if s["pass"] else "fail", s["cost_eq"])
except Exception: print("error, retried on the next run")' "$stem.summary.json")"
        done
    done
done
missing=0
for p in $ids; do
    if [ "$phase" = red ]; then arms="baseline red-$(row_of "$p")"; else arms="cut"; fi
    for arm in $arms; do for r in $(seq 1 "$reps"); do
        [ -f "$out/$p/$arm/$r.summary.json" ] || missing=$((missing + 1))
    done; done
done
if [ "$missing" -gt 0 ]; then
    echo "run.sh: $phase phase incomplete, $missing runs errored (re-run to retry), spent $(spent) cost-eq" >&2
    exit 4
fi
echo "run.sh: $phase phase done, spent $(spent) cost-eq"
