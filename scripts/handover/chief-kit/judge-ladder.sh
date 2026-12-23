#!/usr/bin/env bash
# judge-ladder.sh — convene a judge at the cheapest tier that can rule.
#
#   next-tier <cheap|mid|top|sonnet|opus|fable>
#                                   the tier a judge escalates to when it returns above-my-tier
#   convene <seat> <mid|top|opus|fable>
#                                   spend one convening from the seat's per-window class budget
#   convene <seat> <cheap|sonnet> --delta finding
#                                   a cheap/Sonnet seat: only the re-judge of a push whose
#                                   delta-class.sh printed finding. An ordinary first or trust
#                                   judge starts at mid/opus.
#   resolve <provider> <cheap|mid|top|sonnet|opus|fable>
#                                   print `<model> <effort>` for that configured T3 provider
#                                   and calibrated class tier; refuses unranked providers/tiers
#   breakglass <finding-class>      route a substrate-lying finding class straight to the operator
#
# Exit: 0 ok · 2 bad usage, unranked provider/tier or ordinary class · 3 refused: budget exhausted, state lock busy or budget uncountable (refusing is fail-safe).
# State: one "<epoch> <seat> <class>" line per convening in $JUDGE_LADDER_STATE (default
# <handover_root>/.judge-ladder). Legacy sonnet/opus/fable aliases share the same per-seat
# per-window class budget as cheap/mid/top so mixed callers cannot double-spend.
# Knobs: JUDGE_LADDER_{CHEAP,MID,TOP}_CAP (fallback JUDGE_LADDER_{SONNET,OPUS,FABLE}_CAP) per seat per
# JUDGE_LADDER_WINDOW seconds; JUDGE_LADDER_NOW pins the clock for tests. bash 3.2-safe.
#
set -u

CHEAP_CAP="${JUDGE_LADDER_CHEAP_CAP:-${JUDGE_LADDER_SONNET_CAP:-20}}"
MID_CAP="${JUDGE_LADDER_MID_CAP:-${JUDGE_LADDER_OPUS_CAP:-10}}"
TOP_CAP="${JUDGE_LADDER_TOP_CAP:-${JUDGE_LADDER_FABLE_CAP:-2}}"
WINDOW="${JUDGE_LADDER_WINDOW:-3600}"
NOW="${JUDGE_LADDER_NOW:-$(date +%s)}"

for v in "$CHEAP_CAP" "$MID_CAP" "$TOP_CAP" "$WINDOW" "$NOW"; do
  case "$v" in '' | *[!0-9]*) echo "judge-ladder: non-numeric cap, window or clock '$v'" >&2; exit 2 ;; esac
done
[ "$WINDOW" -gt 0 ] || { echo "judge-ladder: JUDGE_LADDER_WINDOW must be positive" >&2; exit 2; }

state_file() {
  if [ -n "${JUDGE_LADDER_STATE:-}" ]; then printf '%s\n' "$JUDGE_LADDER_STATE"; return 0; fi
  # shellcheck source=/dev/null
  . "$(cd "$(dirname "$0")/../../lib" && pwd)/handover-path.sh" || return 2
  # shellcheck source=/dev/null
  . "$(cd "$(dirname "$0")/../../lib" && pwd)/load-dotenv.sh" || return 2
  load_dotenv --root "$(_load_dotenv_primary_for "$(cd "$(dirname "$0")/../../.." && pwd)" 2>/dev/null)" HANDOVER_DIR 2>/dev/null || true # swallow-ok: an unreadable .env leaves the resolver's own fallback, as before
  local root
  root="$(handover_root)" || return 2
  printf '%s/.judge-ladder\n' "$root"
}

tier_class() {
  case "$1" in
    cheap|sonnet) echo cheap ;;
    mid|opus) echo mid ;;
    top|fable) echo top ;;
    *) return 1 ;;
  esac
}

cap_for() {
  case "$1" in
    cheap|sonnet) echo "$CHEAP_CAP" ;;
    mid|opus) echo "$MID_CAP" ;;
    top|fable) echo "$TOP_CAP" ;;
    *) return 1 ;;
  esac
}

resolve_provider_tier() {
  local prov="$1" cls="$2" lib_dir
  lib_dir="$(cd "$(dirname "$0")/../../lib" && pwd)"
  node "$lib_dir/judge-calibration.mjs" resolve "$prov" "$cls"
}

cmd="${1:-}"
case "$cmd" in
  next-tier)
    case "${2:-}" in
      sonnet) echo opus ;;
      opus) echo fable ;;
      fable) echo operator ;;
      cheap) echo mid ;;
      mid) echo top ;;
      top) echo operator ;;
      *) echo "judge-ladder: unknown tier '${2:-}' (cheap|mid|top|sonnet|opus|fable)" >&2; exit 2 ;;
    esac
    ;;
  route)
    [ "$#" -ge 3 ] && [ "$#" -le 4 ] || { echo "usage: judge-ladder.sh route <first|re-judge> <trust|non-trust|finding|none> [<head>]" >&2; exit 2; }
    case "$2" in first | re-judge) ;; *) echo "judge-ladder: route phase must be first or re-judge, not '$2'" >&2; exit 2 ;; esac
    case "$3" in trust | non-trust | finding | none) ;; *) echo "judge-ladder: route delta class must be trust, non-trust, finding or none, not '$3'" >&2; exit 2 ;; esac
    case "${4:-}" in *[!0-9a-f]*) echo "judge-ladder: route head must be lowercase hex" >&2; exit 2 ;; esac
    root="$(cd "$(dirname "$0")/../../.." && pwd)"
    ans="$(node "$root/scripts/lanes/route.mjs" ask --kind judge --phase "$2" --delta-class "$3" --no-lanes 2>&1)" \
      || { echo "judge-ladder: the router refused a judge ask ($2 $3): $ans" >&2; exit 3; }
    shape="$(printf '%s' "$ans" | python3 -I -c 'import json,re,sys
d = json.load(sys.stdin)
word = re.compile(r"[A-Za-z0-9._-]+\Z")
for k in ("rule", "alias", "effort"):
    if not isinstance(d.get(k), str) or not word.match(d[k]):
        sys.exit(1)
if d["effort"] not in ("low", "medium", "high", "xhigh", "max"): sys.exit(1)
print(d["rule"], d["alias"], d["effort"])' 2>/dev/null)" \
      || { echo "judge-ladder: the router answered a judge ask ($2 $3) with a missing or malformed rule, alias or effort, or an unknown effort; refusing" >&2; exit 3; }
    printf 'ROUTE: judge %s %s%s\n%s\n' "$2" "$3" "${4:+ $4}" "$shape"
    ;;
  resolve)
    [ "$#" -eq 3 ] || { echo "usage: judge-ladder.sh resolve <provider> <cheap|mid|top|sonnet|opus|fable>" >&2; exit 2; }
    cls="$(tier_class "$3")" || { echo "judge-ladder: unknown tier '$3'" >&2; exit 2; }
    resolve_provider_tier "$2" "$cls" || exit $?
    ;;
  convene)
    seat="${2:-}"; tier="${3:-}"
    case "$seat" in '' | *[[:space:]]*) echo "judge-ladder: convene needs a seat without whitespace" >&2; exit 2 ;; esac
    cls="$(tier_class "$tier")" || { echo "judge-ladder: unknown tier '$tier'" >&2; exit 2; }
    cap="$(cap_for "$cls")" || { echo "judge-ladder: unknown tier '$tier'" >&2; exit 2; }
    delta=""
    if [ "$#" -gt 3 ]; then
      [ "$4" = --delta ] && [ "$#" -eq 5 ] || { echo "judge-ladder: convene takes only --delta finding after the tier" >&2; exit 2; }
      delta="$5"
    fi
    if [ "$cls" = cheap ] && [ "$delta" != finding ]; then
      echo "judge-ladder: a $tier (cheap/Sonnet) judge seat is only for the re-judge of a push whose delta-class.sh printed finding: convene <seat> $tier --delta finding. An ordinary first or trust judge starts at opus/mid." >&2
      exit 2
    fi
    if [ "$cls" != cheap ] && [ -n "$delta" ]; then
      echo "judge-ladder: --delta finding is only for a cheap/Sonnet seat; convene <seat> $tier takes no delta" >&2
      exit 2
    fi
    state="$(state_file)" || { echo "judge-ladder: no state dir" >&2; exit 2; }
    mkdir -p "$(dirname "$state")" || exit 2
    lock="$state.lock"
    tries=0
    # prim-ok: a bounded ~10 s try that refuses with exit 3; with_lock waits without a deadline
    until mkdir "$lock" 2>/dev/null; do
      tries=$((tries + 1))
      [ "$tries" -lt 100 ] || { echo "judge-ladder: state lock busy; refusing" >&2; exit 3; }
      sleep 0.1
    done
    trap 'rmdir "$lock" 2>/dev/null' EXIT
    used=0
    if [ -f "$state" ]; then
      # ENVIRON, not -v: awk -v would interpret backslash escapes in the seat.
      used="$(JL_SEAT="$seat" awk -v now="$NOW" -v win="$WINDOW" -v c="$cls" '
        function norm(x) {
          if (x == "sonnet" || x == "cheap") return "cheap"
          if (x == "opus"   || x == "mid")   return "mid"
          if (x == "fable"  || x == "top")   return "top"
          return x
        }
        $2 == ENVIRON["JL_SEAT"] && norm($3) == c && now - $1 < win { n++ }
        END { print n + 0 }
      ' "$state")" \
        || { echo "judge-ladder: cannot count the budget; refusing" >&2; exit 3; }
    fi
    if [ "$used" -ge "$cap" ]; then
      echo "judge-ladder: convening budget exhausted for seat $seat at $tier ($used/$cap in ${WINDOW}s); refusing" >&2
      exit 3
    fi
    printf '%s %s %s\n' "$NOW" "$seat" "$cls" >> "$state" || exit 2
    echo "convened $tier for seat $seat ($((used + 1))/$cap)"
    ;;
  breakglass)
    case "${2:-}" in
      guard-no-fire | invariant-regression)
        echo "operator: finding class '$2' means the enforcement substrate is lying; no tier rules on it, no budget applies"
        ;;
      *) echo "judge-ladder: '${2:-}' does not break glass (guard-no-fire|invariant-regression)" >&2; exit 2 ;;
    esac
    ;;
  *)
    echo "usage: judge-ladder.sh next-tier <tier> | resolve <provider> <tier> | route <phase> <delta-class> [head] | convene <seat> <mid|top|opus|fable> | convene <seat> sonnet --delta finding | convene <seat> cheap --delta finding | breakglass <class>" >&2
    exit 2
    ;;
esac
