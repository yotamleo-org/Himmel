#!/usr/bin/env bash
# scripts/eval/lane-quality/stage.sh - the stage driver of the Opus-or-Sonnet eval.
#
#   stage.sh run --cells <model>:<effort>,<model>:<effort> --quote <cell>=<usd>... --cap <usd>
#                --grant-file <path> --timeout <class>=<seconds>... --out <dir>
#
# Runs one task at a time, every cell of a task back to back, the four classes in turn (many-file,
# spec-backed, bug-fix, ordinary; tasks are the folders under tasks/ whose task.json carries a class).
# Each call is `run.sh run --lane api --no-judge --on-timeout record` for one cell and one task: it
# offers no other lane and no judge. Money:
#   - a call's cap is twice the dearest quote, never above what is left, where what is left is the smaller
#     of --cap less this stage's spend and the grant's amount less its spend file (which run.sh keeps:
#     a reservation before each call, the real cost or the reserved budget after);
#   - before each task the stage stops if what is left is under twice the dearest run so far (twice the
#     dearest quote before any run), or under twice the dearest quote plus every cell's quote less the cheapest (any one cell
#     timing out at its cap and the others run at their quotes), so a stop leaves whole tasks;
#   - a spend file with fewer lines than <grant>.spent.jsonl.floor records (run.sh writes it after each
#     append) stops the stage: a deleted or cut spend file never resets the count;
#   - after the third task, six runs, it stops when the mean cost of a cell is above 1.2 times its quote.
# <out>/<class>/<task>/<model>_<effort>/ holds each call's runs.jsonl; <out>/stage.jsonl holds one event
# per call and a last one for the end. The last line printed is `complete` (exit 0) or `partial <reason>`
# (exit 3). Exit 64 is a refusal before any call.
# A call the provider refused (run.sh's last row has status api-error, exit 78) ends the stage at once, the first
# such call: `partial credit-exhausted ...` for "Credit balance is too low", else `partial api-error <status> ...`.
#
# Test seams (env): LQ_STAGE_RUN (the run.sh to call), LQ_STAGE_TASKS (the tasks directory).
# shellcheck disable=SC2016
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="${LQ_STAGE_RUN:-$HERE/run.sh}"
TASKS="${LQ_STAGE_TASKS:-$HERE/tasks}"
CLASSES="many-file spec-backed bug-fix ordinary"
die() { echo "stage: $*" >&2; exit 64; }
usage() { sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
command -v jq >/dev/null 2>&1 || die "jq is required"
isnum() { awk -v v="$1" 'BEGIN{exit !(v ~ /^([0-9]+\.?[0-9]*|\.[0-9]+)$/ && v + 0 > 0)}'; }
kv_get() { printf '%s\n' "$1" | awk -F= -v k="$2" '$1 == k {print $2; exit}'; }

[ "${1:-}" = run ] || usage
shift
CELLS=""; CAP=""; GRANT=""; BUCKET=""; OUT=""; QUOTES=""; TIMEOUTS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --cells|--cap|--grant-file|--grant-bucket|--out|--quote|--timeout)
      [ $# -ge 2 ] || die "$1 needs a value"
      case "$1" in
        --cells) CELLS="$2" ;; --cap) CAP="$2" ;; --grant-file) GRANT="$2" ;; --grant-bucket) BUCKET="$2" ;;
        --out) OUT="$2" ;; --quote) QUOTES="$QUOTES$2"$'\n' ;; --timeout) TIMEOUTS="$TIMEOUTS$2"$'\n' ;;
      esac
      shift 2 ;;
    *) die "unknown argument '$1'" ;;
  esac
done

[ -n "$CELLS" ] || die "--cells is required"
[ -n "$OUT" ] || die "--out is required"
isnum "$CAP" || die "--cap must be a positive number"
[ -r "$GRANT" ] || die "grant file '$GRANT' is missing or unreadable"
GRANT_USD="$(jq -rs 'if length == 1 and (.[0].usd | type == "number" and . > 0) then .[0].usd else empty end' "$GRANT" 2>/dev/null)" || GRANT_USD=""
[ -n "$GRANT_USD" ] || die "grant file '$GRANT' must be JSON with a positive usd"
SPEND="$GRANT.spent.jsonl"

IFS=, read -r -a CELL <<<"$CELLS"
MAXQUOTE=0
SUMQUOTE=0
MINQUOTE=""
SLUGS=""
slug_of() { printf '%s_%s' "${1%%:*}" "${1#*:}" | tr -c 'A-Za-z0-9._\n-' '_'; }
for c in "${CELL[@]}"; do
  case "$c" in ?*:?*) ;; *) die "a cell is <model>:<effort>; got '$c'" ;; esac
  case "$SLUGS" in *"|$(slug_of "$c")|"*) die "cell $c shares its folder name with another cell" ;; esac
  SLUGS="$SLUGS|$(slug_of "$c")|"
  q="$(kv_get "$QUOTES" "$c")"
  isnum "$q" || die "cell $c needs a quote: --quote $c=<usd>"
  MAXQUOTE="$(awk -v a="$MAXQUOTE" -v b="$q" 'BEGIN{print (b + 0 > a + 0) ? b : a}')"
  SUMQUOTE="$(awk -v a="$SUMQUOTE" -v b="$q" 'BEGIN{print a + b}')"
  MINQUOTE="$(awk -v a="$MINQUOTE" -v b="$q" 'BEGIN{print (a == "" || b + 0 < a + 0) ? b : a}')"
done

list_tasks() {
  local c f d
  for c in $CLASSES; do
    for f in "$TASKS"/*/task.json; do
      [ -f "$f" ] || continue
      d="$(basename "$(dirname "$f")")"
      [ "$(jq -r '.class // ""' "$f")" = "$c" ] && echo "$c $d"
    done | sort -k2
  done | awk 'BEGIN{o["many-file"] = 1; o["spec-backed"] = 2; o["bug-fix"] = 3; o["ordinary"] = 4}
              {n[$1]++; printf "%d %d %s %s\n", n[$1], o[$1], $1, $2}' | sort -k1,1n -k2,2n | awk '{print $3, $4}'
}
ORDER="$(list_tasks)"
[ -n "$ORDER" ] || die "no task with a class under $TASKS"
for c in $(printf '%s\n' "$ORDER" | awk '{print $1}' | sort -u); do
  t="$(kv_get "$TIMEOUTS" "$c")"
  case "$t" in ''|*[!0-9]*) die "class $c needs a timeout in whole seconds: --timeout $c=<seconds>" ;; esac
  [ "$((10#$t))" -gt 0 ] || die "class $c needs a timeout above zero: --timeout $c=<seconds>"
done

mkdir -p "$(dirname "$OUT")" || die "cannot create the folder holding $OUT"
mkdir "$OUT" 2>/dev/null || die "$OUT already exists; each stage takes a new output folder"
mkdir "$OUT/logs" || die "cannot create $OUT/logs"
EVENTS="$OUT/stage.jsonl"; : >"$EVENTS" || die "cannot create $EVENTS"

spent_sum() {
  local floor=0 have=0
  [ ! -f "$SPEND.floor" ] || floor="$(tr -d ' \n' <"$SPEND.floor")"
  [ ! -f "$SPEND" ] || have="$(wc -l <"$SPEND" | tr -d ' ')"
  case "$floor" in ''|*[!0-9]*) return 1 ;; esac
  [ "$have" -ge "$floor" ] || return 1
  [ -s "$SPEND" ] || { echo 0; return 0; }
  jq -s 'if all(.[]; (.id | type == "string") and (.usd | type == "number" and . >= 0))
         then (reduce .[] as $r ({}; .[$r.id] = $r.usd) | add // 0) else error("a spend row has no id or no usd of zero or more") end' "$SPEND"
}
record() { jq -nc "$@" >>"$EVENTS" || { echo "partial the stage cannot record to $EVENTS"; exit 3; }; }
stage_spent() { jq -s 'map(select(.event == "run") | .cost_usd) | add // 0' "$EVENTS"; }
dearest_run() { jq -s 'map(select(.event == "run") | .cost_usd) | max // 0' "$EVENTS"; }
remaining() {
  local gs ss
  gs="$(spent_sum)" || { echo "stage: the spend file '$SPEND' is unreadable" >&2; return 1; }
  ss="$(stage_spent)" || { echo "stage: the events file '$EVENTS' is unreadable" >&2; return 1; }
  awk -v c="$CAP" -v ss="$ss" -v u="$GRANT_USD" -v gs="$gs" 'BEGIN{a = c - ss; b = u - gs; r = (a < b) ? a : b; printf "%.2f", (r > 0) ? int(r * 100 + 0.000001) / 100 : 0}'
}
finish() {
  record --arg r "$1" --arg why "${2:-}" '{event: "end", result: $r, reason: (if $why == "" then null else $why end)}'
  if [ "$1" = complete ]; then echo complete; exit 0; fi
  echo "partial $2"; exit 3
}

done_tasks=0
while read -r class task; do
  rem="$(remaining)" || finish partial "the spend file is unreadable"
  dearest="$(dearest_run)" || finish partial "the events file is unreadable"
  [ "$dearest" != 0 ] || dearest="$MAXQUOTE"
  need="$(awk -v d="$dearest" -v m="$MAXQUOTE" -v s="$SUMQUOTE" -v n="$MINQUOTE" 'BEGIN{a = 2 * d; b = 2 * m + s - n; printf "%.2f", (a > b) ? a : b}')"
  if awk -v r="$rem" -v n="$need" 'BEGIN{exit !(r + 0 < n + 0)}'; then
    finish partial "budget: $rem USD left under the stage cap and the grant, under the $need USD a task needs (twice the dearest run, $dearest USD, or any one cell at its cap, twice the dearest quote, and every other cell at its quote), before $task"
  fi
  tmo="$(kv_get "$TIMEOUTS" "$class")"
  for cell in "${CELL[@]}"; do
    model="${cell%%:*}"; effort="${cell#*:}"
    rem="$(remaining)" || finish partial "the spend file is unreadable"
    cap="$(awk -v r="$rem" -v q="$MAXQUOTE" 'BEGIN{c = 2 * q; printf "%.2f", (r + 0 < c) ? r : c}')"
    awk -v c="$cap" 'BEGIN{exit !(c + 0 >= 0.01)}' || finish partial "budget: nothing left for $cell on $task"
    slug="$(slug_of "$cell")"
    dir="$OUT/$class/$task/$slug"
    echo "stage: $task $cell (cap $cap USD)"
    bash "$RUN" run --lane api --no-judge --model "$model" --effort "$effort" --tasks "$task" --max-usd "$cap" \
      --timeout "$tmo" --on-timeout record --grant-file "$GRANT" ${BUCKET:+--grant-bucket "$BUCKET"} --out "$dir" \
      </dev/null >"$OUT/logs/$class--$task--$slug.log" 2>&1
    rc=$?
    row=""; [ ! -s "$dir/runs.jsonl" ] || row="$(tail -n 1 "$dir/runs.jsonl")"
    if [ -n "$row" ] && [ "$(jq -r '.status // ""' <<<"$row" 2>/dev/null)" = api-error ]; then
      est="$(jq -r '.api_error_status // "?"' <<<"$row")"; emsg="$(jq -r '.api_error_message // ""' <<<"$row")"
      case "$emsg" in *[Cc]redit\ balance\ is\ too\ low*) why="credit-exhausted: the provider answered $est \"$emsg\" for $task on $cell" ;;
        *) why="api-error $est: the provider refused $task on $cell: $emsg" ;; esac
      record --arg c "$class" --arg t "$task" --arg cell "$cell" --argjson rc "$rc" --arg why "$why" --argjson row "$row" \
        '{event: "run", class: $c, task: $t, cell: $cell, rc: $rc, status: "api-error", cost_usd: ($row.cost_usd // 0), accepted: false, reason: $why}'
      finish partial "$why"
    fi
    if [ "$rc" -ne 0 ] || [ -z "$row" ]; then
      cost="$cap"
      record --arg c "$class" --arg t "$task" --arg cell "$cell" --argjson rc "$rc" --argjson cost "$cost" \
        '{event: "run", class: $c, task: $t, cell: $cell, rc: $rc, status: "error", cost_usd: $cost, accepted: false}'
      finish partial "run.sh exited $rc for $task on $cell; see $OUT/logs/$class--$task--$slug.log"
    fi
    record --arg c "$class" --arg t "$task" --arg cell "$cell" --argjson cap "$cap" --argjson row "$row" \
      '{event: "run", class: $c, task: $t, cell: $cell, rc: 0, status: ($row.status // "ok"), cost_usd: ($row.cost_usd // $cap),
        accepted: (($row.accept_ok == true) and ($row.status != "timeout"))}'
  done
  done_tasks=$((done_tasks + 1))
  if [ "$done_tasks" -eq 3 ]; then
    for cell in "${CELL[@]}"; do
      q="$(kv_get "$QUOTES" "$cell")"
      mean="$(jq -s --arg cell "$cell" 'map(select(.event == "run" and .cell == $cell) | .cost_usd) | add / length' "$EVENTS")" || finish partial "the events file is unreadable"
      if awk -v m="$mean" -v q="$q" 'BEGIN{exit !(m + 0 > 1.2 * q)}'; then
        finish partial "price probe: $cell cost a mean of $mean USD over three tasks, above 1.2 times its quote of $q USD"
      fi
    done
  fi
done <<<"$ORDER"
finish complete
