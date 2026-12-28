#!/usr/bin/env bash
# scripts/lanes/worker-burn.sh — summarize token and price-weighted burn from a worker transcript or session name.
# Usage: scripts/lanes/worker-burn.sh [--raw] [--profile <name>] <transcript.jsonl|session-name>
set -u


usage() {
    echo "usage: worker-burn.sh [--raw] [--profile <name>] <transcript.jsonl|session-name>" >&2
}

RAW=0
PROFILE="${HIMMEL_WORKER_SESSION_PROFILE:-}"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --raw) RAW=1; shift ;;
        --profile)
            if [ "$#" -lt 2 ] || [ -z "$2" ]; then usage; exit 2; fi
            PROFILE="$2"; shift 2 ;;
        *) break ;;
    esac
done
case "$PROFILE" in
    *[!A-Za-z0-9._,-]*) echo "worker-burn: invalid profile name: $PROFILE" >&2; exit 2 ;;
esac
PROFILE_FIELD="${PROFILE:+ profile=$PROFILE}"
[ "${WORKER_SESSION_BURN_RAW:-0}" = "1" ] && RAW=1

if [ "$#" -ne 1 ] || [ -z "${1:-}" ]; then
    usage
    exit 2
fi

command -v jq >/dev/null 2>&1 || { echo "worker-burn: jq is required" >&2; exit 2; }

WORKER_SESSION_BURN_HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/burn-weights.sh
. "$WORKER_SESSION_BURN_HERE/lib/burn-weights.sh"

ARG="$1"
PROJECTS="${WORKER_SESSION_BURN_PROJECTS_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects}"

if [ -f "$ARG" ]; then
    TRANSCRIPT="$ARG"
else
    case "$ARG" in
        */*|*.jsonl)
            echo "worker-burn: no such transcript: $ARG" >&2
            exit 2 ;;
    esac
    if [ ! -d "$PROJECTS" ]; then
        echo "worker-burn: no transcript root to search: $PROJECTS (set WORKER_SESSION_BURN_PROJECTS_DIR)" >&2
        exit 2
    fi
    TRANSCRIPT=""
    if command -v python3 >/dev/null 2>&1 && TRANSCRIPT=$(python3 -I -c '
import mmap, os, sys
root, want = sys.argv[1], b"\"customTitle\":\"" + os.fsencode(sys.argv[2]) + b"\""
files = []
for folder, _, names in os.walk(root):
    for name in names:
        path = os.path.join(folder, name)
        try:
            if os.path.isfile(path) and not os.path.islink(path):
                info = os.stat(path)
                files.append((info.st_mtime_ns, path, info.st_size))
        except OSError:
            continue
for _, path, size in sorted(files, reverse=True):
    if size < len(want):
        continue
    try:
        handle = open(path, "rb")
    except OSError:
        continue
    try:
        with handle, mmap.mmap(handle.fileno(), 0, access=mmap.ACCESS_READ) as data:
            hit = data.find(want) >= 0
    except (OSError, ValueError):
        sys.exit(1)
    if hit:
        print(path)
        break
' "$PROJECTS" "$ARG"); then
        :
    else
        TRANSCRIPT=""
        NEWEST=0
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            mt=$(date -r "$f" +%s 2>/dev/null || stat -f %m "$f" 2>/dev/null || echo 0)
            if [ "$mt" -ge "$NEWEST" ]; then NEWEST="$mt"; TRANSCRIPT="$f"; fi
        done <<EOF
$(grep -rlF "\"customTitle\":\"$ARG\"" "$PROJECTS" 2>/dev/null)
EOF
    fi
    if [ -z "$TRANSCRIPT" ]; then
        echo "worker-burn: no transcript found for session name: $ARG (searched $PROJECTS)" >&2
        exit 2
    fi
fi

SUMMARY=$(jq -nr '
  def num(x): (x // 0);
  reduce inputs as $r (
    {calls: 0, ctx: 0, first: 0, out: 0, comp: 0, seen: {}, tooled: {},
     cr: 0, cc: 0, inp: 0, rewarmSum: 0, rewarmN: 0, afterComp: false, pm: {}};
    if ($r.type == "system" and $r.subtype == "compact_boundary") then
      .comp += 1 | .afterComp = true
    elif ($r.type == "assistant" and (($r.message.id // "") != "")) then
      ($r.message.id) as $id
      | (if ([($r.message.content // [])[]? | select(.type? == "tool_use")] | length) > 0
         then .tooled[$id] = true else . end)
      | if (.seen[$id] // false) then .
        else
          .seen[$id] = true
          | (num($r.message.usage.input_tokens)) as $i
          | (num($r.message.usage.cache_read_input_tokens)) as $crv
          | (num($r.message.usage.cache_creation_input_tokens)) as $ccv
          | ($i + $crv + $ccv) as $c
          | ($r.message.model // "") as $m
          | .pm[$m] = [((.pm[$m][0] // 0) + $crv), ((.pm[$m][1] // 0) + 1)]
          | .calls += 1
          | .ctx += $c
          | .inp += $i
          | .cr += $crv
          | .cc += $ccv
          | .out += num($r.message.usage.output_tokens)
          | (if .calls == 1 then .first = $c else . end)
          | (if .afterComp then (.rewarmSum += $c | .rewarmN += 1 | .afterComp = false) else . end)
        end
    else . end
  )
  | [.calls, .ctx, .first, .out, .comp, (.tooled | length), .cr, .cc, .inp, .rewarmSum, .rewarmN,
     ([.pm | to_entries[] | "\(.key):\(.value[0]):\(.value[1])"] | join(","))] | @tsv
' "$TRANSCRIPT") || { echo "worker-burn: cannot parse transcript: $TRANSCRIPT" >&2; exit 2; }

IFS=$'\t' read -r CALLS CTX FIRST OUT COMP TOOLED CR CC INP REWARM_SUM REWARM_N PER_MODEL <<EOF_SUMMARY
$SUMMARY
EOF_SUMMARY

if [ "${CALLS:-0}" -eq 0 ]; then
    echo "worker-burn: no assistant calls in $TRANSCRIPT (the arm never ran)" >&2
    exit 3
fi

TEXT_ONLY=$((CALLS - TOOLED))
AVG=$((CTX / CALLS))

k() { awk -v n="$1" 'BEGIN { printf (n >= 1000 ? "%.1fk" : "%d"), (n >= 1000 ? n / 1000 : n) }'; }
kf() { awk -v n="$1" 'BEGIN { printf (n >= 1000 ? "%.1fk" : "%.0f"), (n >= 1000 ? n / 1000 : n) }'; }
kr() { if [ "$RAW" -eq 1 ]; then awk -v n="$1" 'BEGIN { printf "%.0f", n }'; else "$2" "$1"; fi; }

CR_PRICED=0; UNKNOWN_CALLS=0; PRICE_MODEL=unknown; TOP_CR=-1
OLD_IFS="$IFS"; IFS=,
for ent in $PER_MODEL; do
    IFS="$OLD_IFS"
    m=${ent%%:*}; rest=${ent#*:}; mcr=${rest%%:*}; mcalls=${rest#*:}
    mw=$(burn_cache_read_weight "$m") || UNKNOWN_CALLS=$((UNKNOWN_CALLS + mcalls))
    CR_PRICED=$(awk -v a="$CR_PRICED" -v n="$mcr" -v w="$mw" 'BEGIN { printf "%.10g", a + n*w }')
    if [ "$mcr" -gt "$TOP_CR" ]; then TOP_CR="$mcr"; PRICE_MODEL="${m:-unknown}"; fi
    IFS=,
done
IFS="$OLD_IFS"
CR_WEIGHT=$(awk -v p="$CR_PRICED" -v cr="$CR" -v d="$WORKER_SESSION_BURN_W_CACHE_READ" 'BEGIN { printf "%.4g", (cr > 0 ? p / cr : d) }')
COST_EQ=$(awk -v i="$INP" -v crp="$CR_PRICED" -v cc="$CC" -v o="$OUT" \
    -v wi="$WORKER_SESSION_BURN_W_INPUT" -v wcc="$WORKER_SESSION_BURN_W_CACHE_CREATE" -v wo="$WORKER_SESSION_BURN_W_OUTPUT" \
    'BEGIN { printf "%.10g", i*wi + crp + cc*wcc + o*wo }')
FLOOR_SHARE=$(awk -v first="$FIRST" -v calls="$CALLS" -v cr="$CR" \
    'BEGIN { printf "%.1f", (cr > 0 ? first * calls / cr * 100 : 0) }')
CACHE_HEALTH=$(awk -v cr="$CR" -v inp="$INP" \
    'BEGIN { t = cr + inp; printf "%.1f", (t > 0 ? cr / t * 100 : 0) }')
COMPACTION_REWARM=$(awk -v n="$REWARM_N" -v s="$REWARM_SUM" -v comp="$COMP" \
    'BEGIN { printf "%.10g", (n > 0 ? comp * (s / n) : 0) }')

printf 'worker-burn %s: calls=%s avg-ctx=%s first-turn=%s out=%s compactions=%s text-only=%s cache-read=%s cache-create=%s input=%s cache-health=%s%% cost-eq=%s floor-share=%s%% compaction-rewarm=%s price-model=%s cr-weight=%s unknown-model-calls=%s%s\n' \
    "$(basename "$TRANSCRIPT")" "$CALLS" "$(k "$AVG")" "$(k "$FIRST")" "$(kr "$OUT" k)" "$COMP" "$TEXT_ONLY" \
    "$(kr "$CR" kf)" "$(kr "$CC" kf)" "$(kr "$INP" kf)" "$CACHE_HEALTH" "$(if [ "$RAW" -eq 1 ]; then printf '%s' "$COST_EQ"; else kf "$COST_EQ"; fi)" "$FLOOR_SHARE" "$(kf "$COMPACTION_REWARM")" \
    "$PRICE_MODEL" "$CR_WEIGHT" "$UNKNOWN_CALLS" "$PROFILE_FIELD"
