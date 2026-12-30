#!/usr/bin/env bash
# scripts/ci/ledger-drift.sh — does scripts/ci/suite-durations.tsv still balance
# the shell-unit shards against what CI measured lately?
#
# Reads the per-suite seconds from the last <runs> green main ci.yml runs, packs
# those suites into <shards> bins with the committed ledger the way
# run-shell-tests.sh --shard does (longest ledger duration first, ties by path,
# each suite to the lightest bin, ties to the lowest index; a suite the ledger
# lacks costs the ledger's median; durations floored at 1s), then sums the
# MEASURED seconds per bin. Prints
#   slowest/floor   slowest bin over max(total/shards, longest single suite):
#                   the best any split could do
#   max/min         slowest bin over fastest bin
# and exits 1 when slowest/floor passes <threshold> (default 1.3).
#
# Every run first prints the tracked suites with no row in suite-tiers.tsv or no
# row in the ledger, and their count. A suite with no tier row reads as tier pr
# and its seconds are its ledger row or the median, so the cost of untiered
# suites shows. The list never changes the exit code. One refresh PR adds the
# rows in a batch (REFRESH recipe in the ledger's header).
#
# Usage: ledger-drift.sh [--no-row] [--logs <dir>] [--ledger <file>] [--tiers <file>] [--renew <file>]
#                        [--tracked <file>] [--shards <n>] [--threshold <x>] [--runs <k>]
#   --no-row      print that list and stop: read-only, needs no gh. Exit 0, or 2
#                 when the list cannot be computed, never a false zero.
#   --logs <dir>  read every <dir>/*.log (gh run view --log output) instead of
#                 fetching: the test's input. Without it the last <k> green
#                 main ci.yml runs are fetched with gh (GH_TOKEN, and -R from
#                 $GITHUB_REPOSITORY when set).
#   --tiers <f>   default suite-tiers.tsv beside this script.
#   --tracked <f> tracked paths, one per line: the test's input. Default git ls-files.
#   --shards <n>  default: the highest shard index in the logs (20 on a PR run), else 8.
#   --runs <k>    default 3; 5 with --renew <file>, which writes a renewed list to <file>.
# Exit: 0 balanced (--renew: 0 the list was written, balanced or not), 1 drift, 2 no usable input, a list that cannot be written or a usage error.
#
# Platform guard: bash + awk; Linux CI is the only caller.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
logs=""
ledger="$here/suite-durations.tsv"
shards=0
threshold=1.3
runs=3
tiers="$here/suite-tiers.tsv"
tracked=""
no_row_only=0
runs_given=0
renew=""

usage() { echo "usage: ledger-drift.sh [--no-row] [--logs <dir>] [--ledger <file>] [--tiers <file>] [--tracked <file>] [--shards <n>] [--threshold <x>] [--runs <k>] [--renew <file>]" >&2; exit 2; }
while [ "$#" -gt 0 ]; do
  if [ "$1" = "--no-row" ]; then no_row_only=1; shift; continue; fi
  [ "$#" -ge 2 ] || usage
  case "$1" in
    --logs) logs="$2" ;;
    --ledger) ledger="$2" ;;
    --tiers) tiers="$2" ;;
    --tracked) tracked="$2" ;;
    --shards) shards="$2" ;;
    --threshold) threshold="$2" ;;
    --runs) runs="$2"; runs_given=1 ;;
    --renew) renew="$2"; [ -n "$renew" ] || usage ;;
    *) usage ;;
  esac
  shift 2
done
if [ -n "$renew" ]; then
  [ "$no_row_only" -eq 0 ] || usage
  [ "$runs_given" -eq 1 ] || runs=5
  if [ -d "$renew" ] || [ "$renew" -ef "$ledger" ] || [ "$renew" -ef "$here/suite-durations.tsv" ]; then
    echo "ledger-drift: renew: $renew is a directory, the input ledger or the repository's ledger, which are never written over" >&2
    exit 2
  fi
  if [ -d "$ledger" ]; then
    echo "ledger-drift: renew: the ledger cannot be read" >&2
    exit 2
  fi
fi
case "$shards" in 0) ;; ''|*[!0-9]*|0*) usage ;; esac
case "$runs" in ''|*[!0-9]*|0*) usage ;; esac
case "$threshold" in ''|*[!0-9.]*|.|*.*.*) usage ;; esac
[ -r "$ledger" ] || { echo "ledger-drift: ledger $ledger is not readable" >&2; exit 2; }

# shellcheck source=../lib/prim.sh
# shellcheck disable=SC1091
. "$here/../lib/prim.sh"
tmp=$(tmpdir) || exit 2
trap 'rm -rf "$tmp"' EXIT

no_row_report() {
  local list="$tracked"
  if [ -z "$list" ]; then
    list="$tmp/tracked"
    git -C "$here/../.." ls-files > "$list" || { echo "ledger-drift: no-row list not computed: git ls-files failed"; return 2; }
  fi
  if [ ! -r "$list" ] || [ ! -r "$tiers" ]; then
    echo "ledger-drift: no-row list not computed: $list or $tiers is not readable"
    return 2
  fi
  LC_ALL=C awk -F'\t' -v ledger="$ledger" -v tiers="$tiers" '
    BEGIN {
      while ((getline line < ledger) > 0) {
        if (line ~ /^[[:space:]]*#/) continue
        split(line, f, "\t")
        if (f[1] != "" && f[2] ~ /^[0-9]+$/) { cost[f[1]] = f[2] + 0; vals[++nv] = f[2] + 0 }
      }
      close(ledger)
      for (i = 2; i <= nv; i++) { v = vals[i]; j = i - 1; while (j >= 1 && vals[j] > v) { vals[j + 1] = vals[j]; j-- }; vals[j + 1] = v }
      med = (nv > 0) ? vals[int((nv + 1) / 2)] : 1
      if (med < 1) med = 1
      while ((getline line < tiers) > 0) {
        if (line ~ /^#/) continue
        split(line, f, "\t")
        if (f[1] != "") tier[f[1]] = f[2]
      }
      close(tiers)
    }
    {
      n = split($0, p, "/")
      if (p[n] !~ /^test-.*\.sh$/) next
      suites++
      has_tier = ($0 in tier); has_dur = ($0 in cost)
      if (has_tier && has_dur) next
      sec = has_dur ? cost[$0] : med
      listed++
      if (!has_tier) { no_tier++; untiered += sec }
      if (!has_dur) no_dur++
      printf "ledger-drift: no-row %s tier=%s tier-row=%s duration-row=%s seconds=%d\n", $0, (has_tier ? tier[$0] : "pr"), (has_tier ? "yes" : "no"), (has_dur ? "yes" : "no"), sec
    }
    END {
      if (suites == 0) { print "ledger-drift: no-row list not computed: the tracked list names no suite"; exit 2 }
      printf "ledger-drift: no-row count=%d no-tier-row=%d no-duration-row=%d untiered-seconds=%d\n", listed, no_tier, no_dur, untiered
    }
  ' "$list"
}

if [ "$no_row_only" -eq 1 ]; then
  no_row_report
  exit $?
fi
[ -n "$renew" ] || no_row_report

if [ -z "$logs" ]; then
  logs="$tmp/logs"
  mkdir -p "$logs"
  repo_args=()
  [ -n "${GITHUB_REPOSITORY:-}" ] && repo_args=(-R "$GITHUB_REPOSITORY")
  ids=$(gh run list ${repo_args[@]+"${repo_args[@]}"} --workflow ci.yml --branch main --status success \
    --limit "$((runs + 50))" --json databaseId,event --jq '.[] | select(.event != "pull_request") | .databaseId' | sed -n "1,${runs}p") || { echo "ledger-drift: gh run list failed" >&2; exit 2; }
  [ -z "$renew" ] || [ "$(grep -c . <<<"$ids")" -eq "$runs" ] || { echo "ledger-drift: fewer than $runs green main runs that are not pull requests" >&2; exit 2; }
  for id in $ids; do
    gh run view ${repo_args[@]+"${repo_args[@]}"} "$id" --log > "$logs/run-$id.log" || { echo "ledger-drift: gh run view $id failed" >&2; exit 2; }
  done
fi

IFS= read -r -d '' timings <<'AWK'
  FNR == 1 { nlogs++ }
  match($1, /^shell-unit-shard \(ubuntu-latest, [0-9]+\)/) {
    idx = substr($1, RSTART, RLENGTH); sub(/^.*, /, "", idx); sub(/\)$/, "", idx)
    if (idx + 0 > maxidx) maxidx = idx + 0
  }
  $1 ~ /^shell-unit-shard \(ubuntu-latest, / && (match($0, /\[(PASS|FAIL)\] [^ ]+ \([0-9]+s\)/) || match($0, /\[FLAKE\] [^ ]+ \(first run rc=[0-9]+, passed on retry, [0-9]+s\)/) || match($0, /\[QUARANTINE\] [^ ]+ \(rc=[0-9]+, [0-9]+s\)/)) {
    s = substr($0, RSTART, RLENGTH)
    sub(/^\[(PASS|FAIL|FLAKE|QUARANTINE)\] /, "", s)
    path = s; sub(/ \(.*$/, "", path)
    sec = s; sub(/^.*[ (]/, "", sec); sub(/s\)$/, "", sec)
    seen[FILENAME SUBSEP path] = sec + 0
    if (!(path in known)) { known[path] = 1; order[++m] = path }
    logsof[path] = 1
    if ($0 ~ /\[FLAKE\] /) flake[FILENAME SUBSEP path] = 1
  }
AWK

renew_list() {
  LC_ALL=C awk -F'\t' -v ledger="$ledger" -v keep="$1" -v out="$tmp/renewed" -v header="$2" "$timings"'
    END {
      for (k in seen) {
        split(k, p, SUBSEP)
        if (p[2] !~ /\.sh$/) continue
        val[p[2], ++nv[p[2]]] = seen[k]
      }
      n = 0
      for (s in nv) { v = s; j = n++; while (j >= 1 && name[j] > v) { name[j + 1] = name[j]; j-- }; name[j + 1] = v }
      if (n == 0) { print "ledger-drift: renew: no suite timings from shell-unit-shard in the logs" > "/dev/stderr"; exit 2 }
      if (keep != "") while ((getline line < keep) > 0) { split(line, f, "\t"); kept[f[1]] = 1 }
      while ((got = (getline line < ledger)) > 0) {
        if (line ~ /^#   Renewed [0-9-]+ by ledger-drift\.sh --renew:/) continue
        row[++rows] = line
        if (line ~ /^[[:space:]]*#/) continue
        split(line, f, "\t")
        if (f[1] != "" && f[2] ~ /^[0-9]+$/) old[f[1]] = f[2] + 0
      }
      if (got < 0) { print "ledger-drift: renew: the ledger cannot be read" > "/dev/stderr"; exit 2 }
      close(ledger)
      changed = 0
      for (i = 1; i <= n; i++) {
        s = name[i]; c = nv[s]
        if (c < 3) { printf "ledger-drift: renew too-few %s values=%d\n", s, c; continue }
        for (x = 1; x <= c; x++) { v = val[s, x]; j = x - 1; while (j >= 1 && a[j] > v) { a[j + 1] = a[j]; j-- }; a[j + 1] = v }
        raw = (c % 2) ? a[(c + 1) / 2] : (a[c / 2] + a[c / 2 + 1]) / 2
        med = int(raw + 0.5)
        limit = (s == "scripts/eval/review-panel/test-review-panel.sh") ? 1350 : 900
        target = (med > limit) ? limit : med
        was = (s in old) ? old[s] : "none"
        change = 1
        if (s in old) {
          d = raw - old[s]; if (d < 0) d = -d
          change = (d * 4 > old[s] && d > 15 && target != old[s])
        }
        if (change && (s in kept)) {
          printf "ledger-drift: renew kept-case22w %s row=%s median=%d\n", s, was, med
          change = 0
        }
        if (med > limit) printf "ledger-drift: renew above-limit %s median=%d limit=%d row=%s\n", s, med, limit, (change ? target : was)
        if (change) {
          printf "ledger-drift: renew changed %s old=%s new=%d\n", s, was, target
          new[s] = target; changed++
        }
      }
      printf "ledger-drift: renew changed-rows=%d\n", changed
      first = 1
      if (row[1] ~ /^#/) { print row[1] > out; first = 2 }
      print header > out
      for (i = first; i <= rows; i++) {
        split(row[i], f, "\t")
        if (row[i] !~ /^[[:space:]]*#/ && (f[1] in new)) print f[1] "\t" new[f[1]] > out
        else print row[i] > out
      }
      for (i = 1; i <= n; i++) if ((name[i] in new) && !(name[i] in old)) print name[i] "\t" new[name[i]] > out
    }
  ' "$logs"/*.log
}

case22w_inputs() {
  local runner="$here/run-shell-tests.sh" table="$here/test-run-shell-tests-ledger-fresh.sh" deny="$here/parallel-deny.txt"
  local suite glob rest
  [ -r "$runner" ] && [ -r "$table" ] && [ -r "$deny" ] || return 1
  awk '/^cat .*FIXEOF.$/ { f = 1; next } f && /^FIXEOF$/ { exit } f' "$table" > "$tmp/22w-table" || return 1
  awk '/^SKIP_LIST="$/ { f = 1; next } f && /^"$/ { exit } f && /^scripts\// { print $1 }' "$runner" > "$tmp/22w-skip" || return 1
  awk '/^SKIP_LIST_NON_LINUX="$/ { f = 1; next } f && /^"$/ { exit } f && /^scripts\// { print $1 }' "$runner" > "$tmp/22w-nonlinux" || return 1
  [ -s "$tmp/22w-table" ] || return 1
  : > "$tmp/22w-denied"
  while IFS=$'\t' read -r suite _; do
    while read -r glob rest; do
      case "$glob" in ''|'#'*) continue ;; esac
      # shellcheck disable=SC2254
      case "/$suite" in $glob) printf '%s\n' "$suite" >> "$tmp/22w-denied"; break ;; esac
    done < "$deny"
  done < "$tmp/22w-table"
}

case22w_over() {
  LC_ALL=C awk -F'\t' -v ledger="$1" -v dir="$tmp" '
    BEGIN {
      while ((getline line < ledger) > 0) {
        if (line ~ /^[[:space:]]*#/) continue
        split(line, f, "\t")
        if (f[1] != "" && f[2] ~ /^[0-9]+$/) { cost[f[1]] = f[2] + 0; vals[++nv] = f[2] + 0 }
      }
      for (i = 2; i <= nv; i++) { v = vals[i]; j = i - 1; while (j >= 1 && vals[j] > v) { vals[j + 1] = vals[j]; j-- }; vals[j + 1] = v }
      med = (nv > 0) ? vals[int((nv + 1) / 2)] : 1
      while ((getline line < (dir "/22w-table")) > 0) { split(line, f, "\t"); sec[f[1]] = f[2] + 0; suite[++n] = f[1] }
      while ((getline line < (dir "/22w-skip")) > 0) skip[line] = 1
      while ((getline line < (dir "/22w-nonlinux")) > 0) nonlinux[line] = 1
      while ((getline line < (dir "/22w-denied")) > 0) alone[line] = 1
      for (i = 1; i <= n; i++) {
        s = suite[i]
        c = (s in cost) ? cost[s] : med
        if (c < 1) c = 1
        if (s in alone) c *= 4
        v = sprintf("%010d\t%s", 1000000000 - c, s)
        j = i - 1; while (j >= 1 && key[j] > v) { key[j + 1] = key[j]; j-- }; key[j + 1] = v
      }
      for (darwin = 0; darwin <= 1; darwin++) for (notool = 0; notool <= 1; notool++) {
        for (b = 0; b < 8; b++) { plan[b] = 0; real[b] = 0 }
        total = 0; longest = 0
        for (i = 1; i <= n; i++) {
          split(key[i], kf, "\t"); s = kf[2]
          if ((s in skip) || (darwin && (s in nonlinux))) continue
          if (notool && s == "scripts/handover/chief-kit/test-worker-doc-lock.sh") continue
          best = 0
          for (b = 1; b < 8; b++) if (plan[b] < plan[best]) best = b
          plan[best] += 1000000000 - (kf[1] + 0)
          t = (s in alone) ? sec[s] * 4 : sec[s]
          real[best] += t; total += t
          if (t > longest) longest = t
        }
        slowest = 0
        for (b = 0; b < 8; b++) if (real[b] > slowest) slowest = real[b]
        floor = int(total / 8); if (longest > floor) floor = longest
        if (slowest > int(floor * 105 / 100)) exit 0
      }
      exit 1
    }
  '
}

balance() {
  "$BASH" "$here/ledger-drift.sh" --logs "$logs" --ledger "$2" --shards "$shards" --threshold "$threshold" 2>/dev/null |
    grep -E '^ledger-drift: (logs=|slowest/floor=)' | sed "s|^ledger-drift: |ledger-drift: renew $1 |"
}

if [ -n "$renew" ]; then
  ids=""
  for f in "$logs"/*.log; do
    [ -f "$f" ] && [ -r "$f" ] || { echo "ledger-drift: renew: $f is not a readable log" >&2; exit 2; }
    id=${f##*/}; id=${id%.log}
    ids="$ids ${id#run-}"
  done
  header="#   Renewed $(date -u +%Y-%m-%d) by ledger-drift.sh --renew: a row off by more than 25% and 15 s carries the median of runs$ids."
  case22w_inputs || { echo "ledger-drift: renew: the Case 22w inputs beside this script cannot be read" >&2; exit 2; }
  renew_list "" "$header" > "$tmp/report" || exit 2
  if case22w_over "$tmp/renewed"; then
    renew_list "$tmp/22w-table" "$header" > "$tmp/report" || exit 2
    if case22w_over "$tmp/renewed"; then
      echo "ledger-drift: renew case22w is over its bound with the table rows kept" >> "$tmp/report"
    fi
  fi
  cp "$tmp/renewed" "$renew" || { echo "ledger-drift: renew: cannot write $renew" >&2; exit 2; }
  echo "ledger-drift: renew runs=${ids# }"
  cat "$tmp/report"
  balance before "$ledger"
  balance after "$renew"
  exit 0
fi

LC_ALL=C awk -F'\t' -v shards="$shards" -v threshold="$threshold" -v ledger="$ledger" '
  BEGIN {
    while ((getline line < ledger) > 0) {
      if (line ~ /^[[:space:]]*#/) continue
      split(line, f, "\t")
      if (f[1] != "" && f[2] ~ /^[0-9]+$/) { cost[f[1]] = f[2] + 0; vals[++nv] = f[2] + 0 }
    }
    close(ledger)
    for (i = 2; i <= nv; i++) { v = vals[i]; j = i - 1; while (j >= 1 && vals[j] > v) { vals[j + 1] = vals[j]; j-- }; vals[j + 1] = v }
    med = (nv > 0) ? vals[int((nv + 1) / 2)] : 1
    if (med < 1) med = 1
  }
'"$timings"'
  END {
    if (m == 0) { print "ledger-drift: no [PASS]/[FAIL] suite timings from shell-unit-shard in the logs" > "/dev/stderr"; exit 2 }
    if (shards + 0 == 0) shards = (maxidx > 0) ? maxidx : 8
    for (k in seen) {
      split(k, p, SUBSEP); sum[p[2]] += seen[k]; cnt[p[2]]++
      if (k in flake) { retries++; c0 = (p[2] in cost) ? cost[p[2]] : med; if (seen[k] > c0) retry_sec += seen[k] - c0 }
    }
    n = 0
    for (i = 1; i <= m; i++) {
      path = order[i]
      c = (path in cost) ? cost[path] : med
      if (c < 1) c = 1
      key[++n] = sprintf("%010d\t%s", 1000000000 - c, path)
    }
    for (i = 2; i <= n; i++) { v = key[i]; j = i - 1; while (j >= 1 && key[j] > v) { key[j + 1] = key[j]; j-- }; key[j + 1] = v }
    for (b = 0; b < shards; b++) { plan[b] = 0; real[b] = 0 }
    total = 0; longest = 0
    for (i = 1; i <= n; i++) {
      split(key[i], kf, "\t")
      path = kf[2]
      c = 1000000000 - (kf[1] + 0)
      best = 0
      for (b = 1; b < shards; b++) if (plan[b] < plan[best]) best = b
      plan[best] += c
      meas = sum[path] / cnt[path]
      real[best] += meas
      total += meas
      if (meas > longest) longest = meas
    }
    slowest = 0; fastest = real[0]
    for (b = 0; b < shards; b++) { if (real[b] > slowest) slowest = real[b]; if (real[b] < fastest) fastest = real[b] }
    floor = total / shards; if (longest > floor) floor = longest
    r_floor = (floor > 0) ? slowest / floor : 0
    r_minmax = (fastest > 0) ? slowest / fastest : 0
    printf "ledger-drift: logs=%d suites=%d shards=%d slowest=%.0fs fastest=%.0fs floor=%.0fs\n", nlogs, m, shards, slowest, fastest, floor
    printf "ledger-drift: retries=%d retry-seconds=%.0fs\n", retries, retry_sec
    printf "ledger-drift: slowest/floor=%.3f max/min=%.3f threshold=%s\n", r_floor, r_minmax, threshold
    if (r_floor > threshold + 0) { print "ledger-drift: DRIFT — refresh scripts/ci/suite-durations.tsv (REFRESH recipe in its header)"; exit 1 }
    print "ledger-drift: OK"
  }
' "$logs"/*.log
