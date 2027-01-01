#!/usr/bin/env bash
# Retries a failing bun suite once, preserving the caller's working directory.
# Exit: 0 passed on the first try, 1 passed only on the retry, or merge or setup failed, 2 usage, 86 live state write, 124 no time, else bun's.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
run-bun-tests.sh: run a bun suite and retry a failing one once.
Usage: run-bun-tests.sh <suite-name> [bun test arguments...]
The name labels the run and sets its default time limits; what to test stands in the bun arguments. A directory there with several
test files runs as concurrent buckets; other flags than --dots,
--reporter=junit, --reporter-outfile and --path-ignore-patterns run serially.
Variables: BUN_TEST_JOBS (default 4, cap 8; 1 runs serially).
Exit: 0 passed on the first try, 1 passed only on the retry (FLAKE), or reports could not be merged or setup failed, 2 usage or a
refused exempt file, 124 no time left, 86 a write into live himmel state (never retried on the first
attempt), else the failing retry's bun code.
EOF
  exit 2 ;;
esac
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
if [ "$#" -lt 1 ]; then
  printf 'usage: run-bun-tests.sh <suite> [bun test arguments...]\n' >&2
  exit 2
fi
suite="$1"; shift
# shellcheck source=scripts/lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
# shellcheck source=scripts/lib/portable-timeout.sh
. "$ROOT/scripts/lib/portable-timeout.sh" || exit 1
LOOK="$ROOT/scripts/lib/look-timeout.sh"
logs=$(tmpdir) || exit 1
trap 'rm -rf "$logs"' EXIT
jobs=${BUN_TEST_JOBS:-4}
case "$jobs" in ''|*[!0-9]*) jobs=1 ;; esac
[ "$jobs" -le 8 ] || jobs=8
[ "$jobs" -ge 1 ] || jobs=1
limit=360
total=650
[ "$suite" != scripts/telegram ] || { limit=600; total=840; }
case "${BUN_TEST_LIMIT_S:-}" in
  ''|0*|*[!0-9]*) ;;
  *) limit=$BUN_TEST_LIMIT_S
     [ $((limit * 2)) -le "$total" ] || total=$((limit * 2)) ;;
esac
case "${BUN_TEST_TOTAL_S:-}" in ''|0*|*[!0-9]*) ;; *) total=$BUN_TEST_TOTAL_S ;; esac
mark_no_result() {
  [ -n "${NO_RESULT_DIR:-}" ] || return 0
  if ! { mkdir -p "$NO_RESULT_DIR" && printf '%s\n' "$suite" >> "$NO_RESULT_DIR/no-result.txt"; }; then
    printf 'WARN: could not write %s/no-result.txt\n' "$NO_RESULT_DIR" >&2
  fi
}
case "${BUN_JOB_STARTED:-}" in
  ''|0*|*[!0-9]*) ;;
  *) left=$((BUN_JOB_STARTED + 1500 - $(date +%s)))
     if [ "$left" -le 0 ]; then
       printf '[TIMEOUT] %s — the job has used its 25 minutes, no bun process was started\n' "$suite"
       mark_no_result
       exit 124
     fi
     [ "$left" -ge "$total" ] || total=$left ;;
esac
cat > "$logs/trace.ts" <<'TS'
import { beforeEach } from "bun:test";
import { writeFileSync } from "node:fs";
const to = process.env.BUN_TEST_TRACE;
let last = "";
beforeEach(() => { if (to && Bun.main !== last) writeFileSync(to, (last = Bun.main)); });
TS
nb=1
dir="" outfile="" junit=0 eligible=1
flags=()
ignores=()
orig=("$@")
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dots) flags+=("$1") ;;
    --reporter=junit) junit=1 ;;
    --reporter-outfile=*) outfile="${1#*=}" ;;
    --reporter-outfile) if [ "$#" -ge 2 ]; then outfile="$2"; shift; else eligible=0; fi ;;
    --path-ignore-patterns=*) ignores+=("${1#*=}"); flags+=("$1") ;;
    --path-ignore-patterns) if [ "$#" -ge 2 ]; then ignores+=("$2"); flags+=("$1" "$2"); shift; else eligible=0; fi ;;
    -*) eligible=0 ;;
    *) if [ -z "$dir" ] && [ -d "$1" ]; then dir="${1%/}"; else eligible=0; fi ;;
  esac
  shift
done
[ "$junit" -eq 0 ] && [ -z "$outfile" ] || { [ "$junit" -eq 1 ] && [ -n "$outfile" ]; } || eligible=0
if [ "$eligible" -eq 1 ] && [ -n "$dir" ] && [ "$jobs" -gt 1 ]; then
  : > "$logs/sizes"
  : > "$logs/split"
  if find "$dir" \( -name node_modules -o -name '.?*' \) -prune -o -type f \( -name '*.test.*' -o -name '*_test.*' -o -name '*.spec.*' -o -name '*_spec.*' \) -print > "$logs/found"; then
  while IFS= read -r f; do
    case "${f##*.}" in ts|tsx|js|jsx|mjs|cjs|mts|cts) ;; *) continue ;; esac
    skip=0
    for pat in ${ignores[@]+"${ignores[@]}"}; do
      # shellcheck disable=SC2254
      case "$f" in $pat) skip=1 ;; esac
    done
    [ "$skip" -eq 0 ] || continue
    parts=$(sed -n 's/^const RUN_PARTS = \([2-8]\);$/\1/p' "$f" | head -n 1)
    if [ -n "$parts" ]; then
      printf '%s %s\n' "$parts" "$f" >> "$logs/split"
    else
      printf '%s %s\n' "$(($(wc -c < "$f")))" "$f" >> "$logs/sizes"
    fi
  done < "$logs/found"
  fi
  nfiles=$(wc -l < "$logs/sizes")
  if [ "$nfiles" -ge 2 ] || [ -s "$logs/split" ]; then
    nb=$jobs
    [ "$nb" -le "$nfiles" ] || nb=$nfiles
    sort -k1,1nr -k2 "$logs/sizes" | awk -v n="$nb" -v d="$logs" '
      { sz = $1; sub(/^[0-9]+ /, ""); best = 1
        for (i = 2; i <= n; i++) if (load[i] < load[best]) best = i
        load[best] += sz + 1; print (substr($0, 1, 1) == "/" ? "" : "./") $0 > (d "/files." best) }'
    while read -r parts f; do
      case "$f" in /*) ;; *) f="./$f" ;; esac
      for p in $(seq 1 "$parts"); do
        nb=$((nb + 1))
        printf '%s\n' "$f" > "$logs/files.$nb"
        printf '%s/%s\n' "$p" "$parts" > "$logs/part.$nb"
      done
    done < "$logs/split"
  fi
fi
if [ "$nb" -eq 1 ]; then
  : > "$logs/args.1"
  [ "${#orig[@]}" -eq 0 ] || printf '%s\n' "${orig[@]}" > "$logs/args.1"
else
  i=1
  while [ "$i" -le "$nb" ]; do
    {
      cat "$logs/files.$i"
      [ "${#flags[@]}" -eq 0 ] || printf '%s\n' "${flags[@]}"
      [ -z "$outfile" ] || printf '%s\n' "--reporter=junit" "--reporter-outfile=$logs/$i.xml"
    } > "$logs/args.$i"
    i=$((i + 1))
  done
fi
run_bucket() {
  local i="$1" a="$2" l rc began=$SECONDS lim most file said
  local args=() look=()
  most=$((total - SECONDS + started))
  [ "$most" -ge 1 ] || most=1
  lim=$most
  [ "$lim" -le "$limit" ] || lim=$limit
  look=(bash "$LOOK" --name "$suite attempt $a" --log "$logs/$i.$a.log" --report "$logs/$i.$a.look" --limit "$lim" --most "$most" --grace 0 --)
  export BUN_TEST_TRACE="$logs/$i.$a.file"
  export BUN_TEST_PART=1/1
  [ ! -s "$logs/part.$i" ] || BUN_TEST_PART=$(<"$logs/part.$i")
  rm -f "$logs/$i.xml"
  while IFS= read -r l; do [ "$a$l" = 2--dots ] || args+=("$l"); done < "$logs/args.$i"
  if [ "$nb" -eq 1 ]; then
    bash "$ROOT/scripts/ci/live-witness.sh" run --label "bun:$suite" -- "${look[@]}" bun test --preload "$logs/trace.ts" ${args[@]+"${args[@]}"} 2>&1 | tee "$logs/$i.$a.log"
    rc=${PIPESTATUS[0]}
  else
    bash "$ROOT/scripts/ci/live-witness.sh" run --label "bun:$suite" -- "${look[@]}" bun test --preload "$logs/trace.ts" ${args[@]+"${args[@]}"} > "$logs/$i.$a.log" 2>&1
    rc=$?
  fi
  if [ "$nb" -eq 1 ]; then
    tee -a "$logs/$i.$a.log" < "$logs/$i.$a.look"
  else
    cat "$logs/$i.$a.look" >> "$logs/$i.$a.log"
  fi
  if [ "$rc" -eq 124 ] && [ $((SECONDS - began)) -ge "$lim" ] && grep -q ', stopping it\. Its processes:$' "$logs/$i.$a.look"; then
    file="none (no test had started)"
    [ ! -s "$logs/$i.$a.file" ] || file=$(<"$logs/$i.$a.file")
    said="[TIMEOUT] $suite — attempt $a: a bun process reached the $lim s limit and was stopped; last test file started: ${file#"$PWD"/}"
    : > "$logs/$i.$a.stopped"
    if [ "$nb" -eq 1 ]; then
      printf '\n%s\n' "$said" | tee -a "$logs/$i.$a.log"
    else
      printf '\n%s\n' "$said" >> "$logs/$i.$a.log"
    fi
  fi
  if [ "$rc" -eq 0 ] && ! grep -Eq 'Ran [0-9]+ tests? across [0-9]+ files?' "$logs/$i.$a.log"; then
    printf 'attempt %s: bun exited 0 without a "Ran N tests" line, counted as a failure\n' "$a" >&2
    return 1
  fi
  return "$rc"
}
run_round() {
  local a="$1" i k n=$jobs
  shift
  local round=("$@")
  [ "$n" -le "$#" ] || n=$#
  for ((k = 0; k < n; k++)); do
    ( for ((i = k; i < ${#round[@]}; i += n)); do
        ( run_bucket "${round[i]}" "$a"; echo $? > "$logs/${round[i]}.$a.rc" )
      done ) &
  done
  wait
  if [ "$nb" -gt 1 ]; then
    for i in "$@"; do cat "$logs/$i.$a.log"; done
  fi
}
witness_hit() {
  awk -v p="[LIVE-STATE] bun:$suite — " 'index($0, p) > 0 { f = 1 } END { exit !f }' "$logs/$1.$2.log"
}
bucket_rc() {
  local v=1
  if [ -s "$logs/$1.$2.rc" ]; then
    v=$(<"$logs/$1.$2.rc")
  elif witness_hit "$1" "$2"; then
    v=86
  fi
  case "$v" in ''|*[!0-9]*) v=1 ;; esac
  printf '%s' "$v"
}
only_time() {
  local i a found
  for i in "$@"; do
    [ "$(bucket_rc "$i" 2)" -ne 0 ] || continue
    for a in 1 2; do
      [ -e "$logs/$i.$a.stopped" ] || return 1
      grep -Eq '\(fail\)|^# Unhandled error between tests' "$logs/$i.$a.log"; found=$?
      [ "$found" -eq 1 ] || return 1
    done
  done
}
join_junit() {
  local to="$1"
  shift
  awk '
    FNR == 1 { next }
    /^<testsuites / {
      s = $0
      while (match(s, /[a-z]+="[0-9.]+"/)) {
        kv = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
        k = kv; sub(/=.*/, "", k); v = kv; sub(/^[a-z]+="/, "", v); sub(/"$/, "", v)
        sum[k] += v
      }
      next
    }
    /^<\/testsuites>/ { next }
    { body = body $0 "\n" }
    END {
      printf "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
      printf "<testsuites name=\"bun test\" tests=\"%d\" assertions=\"%d\" failures=\"%d\" skipped=\"%d\" time=\"%s\">\n", sum["tests"], sum["assertions"], sum["failures"], sum["skipped"], sum["time"]
      printf "%s</testsuites>\n", body
    }' "$@" > "$logs/merged.xml" && cp "$logs/merged.xml" "$to"
}
merge_junit() {
  [ "$nb" -gt 1 ] && [ -n "$outfile" ] || return 0
  local i present=()
  for i in $(seq 1 "$nb"); do
    [ -s "$logs/$i.xml" ] || return 1
    present+=("$logs/$i.xml")
  done
  mkdir -p "$(dirname "$outfile")" || return 1
  join_junit "$outfile" "${present[@]}"
}
finish() {
  merge_junit
  exit "$1"
}
buckets=()
for i in $(seq 1 "$nb"); do buckets+=("$i"); done
started=$SECONDS
run_round 1 "${buckets[@]}"
failed=()
first_rc=0
: > "$logs/1.log"
for i in "${buckets[@]}"; do
  rc=$(bucket_rc "$i" 1)
  [ "$rc" -ne 0 ] || continue
  failed+=("$i")
  [ "$first_rc" -ne 0 ] || first_rc=$rc
  if [ "$rc" -eq 86 ] && witness_hit "$i" 1; then
    printf '[FAIL] %s — live-state write (not retried)\n' "$suite"
    finish 86
  fi
  cat "$logs/$i.1.log" >> "$logs/1.log"
done
if [ "${#failed[@]}" -eq 0 ]; then
  if ! merge_junit; then
    printf '[FAIL] %s — could not merge the bucket JUnit reports\n' "$suite"
    exit 1
  fi
  printf '[PASS] %s\n' "$suite"
  exit 0
fi
record_flake() {
  local cases="$1" title="$2" ledger repo sha escaped retry_elapsed_ms=$(( (SECONDS - start) * 1000 ))
  ledger="${SUITE_FLAKE_LEDGER:-${HOME:+$HOME/.himmel/suite-flake-ledger.jsonl}}"
  repo="${SUITE_FLAKE_REPO_ID:-}"
  if [ -z "$repo" ] && [ -r "$ROOT/scripts/lib/flake-repo-id.sh" ]; then
    # shellcheck source=scripts/lib/flake-repo-id.sh
    . "$ROOT/scripts/lib/flake-repo-id.sh"
    repo=$(_flake_repo_id "$ROOT")
  fi
  sha=$(git -C "$ROOT" rev-parse HEAD)
  if [ -n "$ledger" ] && [ -n "$repo" ] && [ ! -L "$ledger" ]; then
    if ! { mkdir -p "$(dirname "$ledger")" && jq -cn \
        --arg host "$(hostname)" --arg suite "$suite" --arg repo "$repo" \
        --arg case "${cases:0:1000}" --arg sha "$sha" --arg run "${GITHUB_RUN_ID:-}" \
        --argjson ts "$(date +%s)" --argjson rc "$first_rc" --argjson retry_elapsed_ms "$retry_elapsed_ms" \
        '{v:1,ts:$ts,host:$host,source:"run-bun-tests",kind:"flake",suite:$suite,repo:$repo,case:$case,rc:$rc,sha:$sha,run:$run,retry_elapsed_ms:$retry_elapsed_ms}' >> "$ledger"; }; then
      printf 'WARN: could not append flake ledger: %s\n' "$ledger" >&2
    fi
  else
    printf 'WARN: flake not recorded: missing ledger/repo or symlink ledger\n' >&2
  fi
  if [ "${GITHUB_ACTIONS:-}" = true ]; then
    escaped="${suite//%/%25}"
    escaped="${escaped//$'\r'/%0D}"
    escaped="${escaped//$'\n'/%0A}"
    printf '::warning title=FLAKE::%s\n' "$escaped"
  fi
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ] && [ ! -L "$GITHUB_STEP_SUMMARY" ]; then
    # shellcheck disable=SC2016 # Markdown backticks are literal.
    printf '\n### FLAKE: %s\n\n- `%s` (first rc=%s, retry_ms=%s)\n' "$title" "$suite" "$first_rc" "$retry_elapsed_ms" >> "$GITHUB_STEP_SUMMARY" || true
  fi
}
recovered_cases() {
  local i
  for i in "${failed[@]}"; do
    [ ! -e "$logs/$i.2.stopped" ] || continue
    grep -Eq 'Ran [0-9]+ tests? across' "$logs/$i.2.log" || continue
    awk '
      /[._](test|spec)\.[cm]?[jt]sx?:$/ { file = $0; next }
      !/^\((pass|fail)\) / { next }
      { key = file substr($0, 7); sub(/ \[[0-9.]+m?s\]$/, "", key) }
      FILENAME == ARGV[1] { if (/^\(pass/) passed[key]; else again[key]; next }
      /^\(fail/ && (key in passed) && !(key in again) { print substr(file, 1, 300); print substr($0, 1, 300) }
    ' "$logs/$i.2.log" "$logs/$i.1.log"
  done | head -n 6
}
start=$SECONDS
report_of() { if [ "$nb" -eq 1 ]; then printf '%s' "$outfile"; else printf '%s' "$logs/$1.xml"; fi; }
for i in "${failed[@]}"; do
  report=$(report_of "$i")
  [ -z "$report" ] || ! grep -q ' failures="[1-9]' "$report" || mv "$report" "$logs/$i.first.xml"
done
run_round 2 "${failed[@]}"
for i in "${failed[@]}"; do
  [ -s "$logs/$i.first.xml" ] || continue
  report=$(report_of "$i")
  if [ "$(bucket_rc "$i" 2)" -ne 0 ] && [ -s "$report" ]; then
    join_junit "$report" "$logs/$i.first.xml" "$report" || rm -f "$report"
  else
    cp "$logs/$i.first.xml" "$report"
  fi
done
for i in "${failed[@]}"; do
  if [ "$(bucket_rc "$i" 2)" -eq 86 ] && witness_hit "$i" 2; then
    printf '[FAIL] %s — live-state write on the retry\n' "$suite"
    finish 86
  fi
done
for i in "${failed[@]}"; do
  rc=$(bucket_rc "$i" 2)
  [ "$rc" -ne 0 ] || continue
  if only_time "${failed[@]}"; then mark_no_result; fi
  recovered=$(recovered_cases)
  if [ -n "$recovered" ]; then
    printf '[FLAKE] %s — these passed on the single retry, others failed twice:\n%s\n' "$suite" "$recovered"
    record_flake "$recovered" "some tests passed on the single retry, others failed twice"
  fi
  printf '[FAIL] %s — failed both attempts (first rc=%s, retry rc=%s)\n' "$suite" "$(bucket_rc "$i" 1)" "$rc"
  finish "$rc"
done
retry_elapsed_ms=$(( (SECONDS - start) * 1000 ))
if ! merge_junit; then
  printf '[FAIL] %s — could not merge the bucket JUnit reports\n' "$suite"
  exit 1
fi
printf '[FLAKE] %s — passed on single retry (first rc=%s, retry_ms=%s)\n' "$suite" "$first_rc" "$retry_elapsed_ms"
cases=$(awk '/^\[TIMEOUT\]/ {hung=hung substr($0,1,300) "\n"; next} /\.test\.[cm]?[jt]sx?:/ {file=$0} /\(fail\)|^[[:space:]]*(not ok|FAIL|\[FAIL\])/ {if (++n <= 3) rows=rows substr(file,1,300) "\n" substr($0,1,300) "\n"} END {printf "%s%s", hung, rows}' "$logs/1.log")
record_flake "$cases" "suite passed on single retry"
exit 1
