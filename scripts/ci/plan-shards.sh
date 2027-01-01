#!/usr/bin/env bash
# scripts/ci/plan-shards.sh — how many shell-unit shards, out of at most <n>,
# the current selection needs, and which of them have a suite to run.
# Platform guard: bash 3.2+; Linux CI is the only caller.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
plan-shards.sh: how many shell-unit shards, at most <n>, the selection needs, and which have work.
Usage: plan-shards.sh <n> [<scan root>] [-- <runner args>]    (root defaults .)
Prints shards=[..], absent_shards=.. and shard_total=.. lines. When the listing or the ledger cannot
be read it plans all <n> and probes each shard.
Variables: SUITE_DURATIONS (ledger file).
Exit: 0 plan printed, 2 usage (this text too) or no scratch directory.
EOF
  exit 2 ;;
esac

TARGET_S=90
LANES=4

n="${1:-}"
case "$n" in ''|*[!0-9]*|0*) echo "usage: plan-shards.sh <n> [<root>] [-- <runner args>] (n is CI_MAX_SHARDS: a positive integer)" >&2; exit 2 ;; esac
MAX_SHARDS=64
if [ "${#n}" -gt 3 ] || [ "$n" -gt "$MAX_SHARDS" ]; then
  echo "plan-shards.sh: CI_MAX_SHARDS=$n exceeds the cap of $MAX_SHARDS; planning at $MAX_SHARDS" >&2
  n=$MAX_SHARDS
fi
shift
root=.
if [ "$#" -gt 0 ] && [ "$1" != "--" ]; then root="$1"; shift; fi
[ "${1:-}" = "--" ] && shift
here="$(cd "$(dirname "$0")" && pwd)"

# prim-ok: test-plan-shards.sh runs copies of this script beside stubs outside the tree (no ../lib), so it cannot source prim.sh
tmp=$(mktemp -d "${TMPDIR:-/tmp}/plan-shards.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT

ledger="${SUITE_DURATIONS:-$here/suite-durations.tsv}"
[ -r "$ledger" ] || ledger=/dev/null
total=""
tier_line=""
if bash "$here/run-shell-tests.sh" --list "$@" "$root" > "$tmp/list" 2>/dev/null \
   && grep -q '^== Summary ==$' "$tmp/list"; then
  if grep -qx 'selection: tier pr' "$tmp/list"; then tier_line="tier_mode=pr"; fi
  sed -n 's/^\[RUN \] //p' "$tmp/list" > "$tmp/suites"
  : > "$tmp/alone"
  deny="${SUITE_PARALLEL_DENY:-$here/parallel-deny.txt}"
  if [ -r "$deny" ]; then
    globs=()
    while read -r g _ || [ -n "$g" ]; do
      case "$g" in ''|'#'*) continue ;; esac
      globs+=("$g")
    done < "$deny"
    while IFS= read -r s; do
      for g in ${globs[@]+"${globs[@]}"}; do
        # shellcheck disable=SC2254  # the list entries are patterns
        case "/$s" in $g) printf '%s\n' "$s" >> "$tmp/alone"; break ;; esac
      done
    done < "$tmp/suites"
  fi
  total=$(LC_ALL=C awk -F'\t' -v n="$n" -v target="$TARGET_S" -v lanes="$LANES" '
    phase == 2 { alone[$0] = 1; next }
    phase == 1 {
      if ($1 !~ /^[[:space:]]*#/ && $1 != "" && $2 ~ /^[0-9]+$/) { dur[$1] = $2 + 0; vals[++nv] = $2 + 0 }
      next
    }
    { suite[++m] = $0 }
    END {
      for (i = 2; i <= nv; i++) { v = vals[i]; j = i - 1; while (j >= 1 && vals[j] > v) { vals[j + 1] = vals[j]; j-- }; vals[j + 1] = v }
      med = (nv > 0) ? vals[int((nv + 1) / 2)] : 1
      if (med < 1) med = 1
      for (i = 1; i <= m; i++) { d = (suite[i] in dur) ? dur[suite[i]] : med; c[i] = (d < 1) ? 1 : d; if (suite[i] in alone) c[i] *= lanes }
      for (i = 2; i <= m; i++) { v = c[i]; j = i - 1; while (j >= 1 && c[j] < v) { c[j + 1] = c[j]; j-- }; c[j + 1] = v }
      if (m == 0) { print 0; exit }
      if (nv == 0) exit
      for (k = 1; k <= n; k++) {
        for (b = 0; b < k; b++) load[b] = 0
        for (i = 1; i <= m; i++) { best = 0; for (b = 1; b < k; b++) if (load[b] < load[best]) best = b; load[best] += c[i] }
        span[k] = 0
        for (b = 0; b < k; b++) if (load[b] > span[k]) span[k] = load[b]
      }
      limit = (span[n] > target) ? span[n] : target
      for (k = 1; k <= n; k++) if (span[k] <= limit) { r = (k < m) ? k : m; print r " " span[k]; exit }
    }
  ' phase=1 "$ledger" phase=2 "$tmp/alone" phase=3 "$tmp/suites")
fi

case "$total" in
  [1-9]*" "*)
    echo "plan-shards.sh: predicted longest shard ${total#* }s at N=${total%% *} of $n" >&2
    total=${total%% *} ;;
esac

case "$total" in
  0) printf 'shards=[]\nabsent_shards=1\nshard_total=1\n%s' "${tier_line:+$tier_line
}"; exit 0 ;;
  [1-9]*)
    list="" k=1
    while [ "$k" -le "$total" ]; do list="${list:+$list,}$k"; k=$((k + 1)); done
    printf 'shards=[%s]\nabsent_shards=\nshard_total=%s\n%s' "$list" "$total" "${tier_line:+$tier_line
}"
    exit 0 ;;
esac

k=1
while [ "$k" -le "$n" ]; do
  if [ "$#" -gt 0 ]; then
    ( bash "$here/shard-has-work.sh" "$k/$n" "$root" -- "$@" > "$tmp/$k.out" 2>/dev/null; echo $? > "$tmp/$k.rc" ) &
  else
    ( bash "$here/shard-has-work.sh" "$k/$n" "$root" > "$tmp/$k.out" 2>/dev/null; echo $? > "$tmp/$k.rc" ) &
  fi
  k=$((k + 1))
done
wait

list="" absent=""
k=1
while [ "$k" -le "$n" ]; do
  if [ "$(cat "$tmp/$k.rc" 2>/dev/null)" = "0" ] && [ "$(cat "$tmp/$k.out" 2>/dev/null)" = "has_work=false" ]; then
    absent="${absent:+$absent }$k"
  else
    list="${list:+$list,}$k"
  fi
  k=$((k + 1))
done
printf 'shards=[%s]\nabsent_shards=%s\nshard_total=%s\n' "$list" "$absent" "$n"
