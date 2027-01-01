#!/usr/bin/env bash
# scripts/ci/check-flags.sh — the feature-flag registry check. Fails on:
#   expired      a scripts/lib/flags.tsv row whose expires date has passed (14 days from birth)
#   unregistered a flag read in code (himmel_flag <n>, himmel_flag("n"), himmelFlag('n'),
#                HIMMEL_FLAG_<N>) that the registry does not list
#   unread       a registered flag that no code reads
#   forbidden    a behaviour flag read on a trust path or one of its literal helpers,
#                an operator flag read via env, or a behaviour flag read via policy
#   malformed / duplicate   invalid lifecycle, expiry, scope, name, default or duplicate
#
# Usage: check-flags.sh [--root DIR] [--today YYYY-MM-DD]
# Not a read: the readers (scripts/lib/flags.{sh,py,mjs}), the registry, this script, markdown,
# and test files (test-*, *.test.*, fixtures/, tests/): a suite sets a flag to exercise both states.
#
#
# A flag with 3 days or fewer left prints `WARN flag <name> expires <date> (in <n> days)` and does not fail.
#
# Exit: 0 clean; 1 findings (one `FAIL <class>: ...` line each); 2 usage or unreadable registry.
# Platform guard: POSIX bash 3.2+, git or find, grep, awk, xargs.
set -uo pipefail
export LC_ALL=C

usage() { echo "usage: check-flags.sh [--root DIR] [--today YYYY-MM-DD]" >&2; exit 2; }

ROOT="" TODAY=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --root) ROOT="${2:-}"; shift 2 || usage ;;
    --today) TODAY="${2:-}"; shift 2 || usage ;;
    *) usage ;;
  esac
done
[ -n "$ROOT" ] || ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
[ -n "$TODAY" ] || TODAY="$(date +%F)"
case "$TODAY" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;; *) usage ;; esac

REG="$ROOT/scripts/lib/flags.tsv"
[ -r "$REG" ] || { echo "check-flags: cannot read the registry $REG (fail-closed)" >&2; exit 2; }

# shellcheck source=../lib/prim.sh
. "$(dirname "$0")/../lib/prim.sh" || { echo "check-flags: cannot load prim.sh (fail-closed)" >&2; exit 2; }
SCRATCH="$(tmpdir)" || { echo "check-flags: cannot allocate scratch (fail-closed)" >&2; exit 2; }
trap 'rm -rf "$SCRATCH"' EXIT
findings=0
real_date() {
  local y="${1%%-*}" m d max
  m=$((10#${1:5:2})); d=$((10#${1:8:2}))
  [ "$m" -ge 1 ] && [ "$m" -le 12 ] && [ "$d" -ge 1 ] || return 1
  case "$m" in
    4|6|9|11) max=30 ;;
    2) max=28; y=$((10#$y)); { [ $((y % 400)) = 0 ] || { [ $((y % 4)) = 0 ] && [ $((y % 100)) != 0 ]; }; } && max=29 ;;
    *) max=31 ;;
  esac
  [ "$d" -le "$max" ]
}
finding() { printf 'FAIL %s\n' "$1"; findings=$((findings + 1)); }
day_num() {
  local y m d
  y=$((10#${1:0:4})); m=$((10#${1:5:2})); d=$((10#${1:8:2}))
  if [ "$m" -le 2 ]; then y=$((y - 1)); m=$((m + 12)); fi
  echo $((365 * y + y / 4 - y / 100 + y / 400 + (153 * (m - 3) + 2) / 5 + d))
}

NAMES="$SCRATCH/names"; : > "$NAMES"
OPERATORS="$SCRATCH/operators"; : > "$OPERATORS"
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in ''|'#'*) continue ;; esac
  name="$(printf '%s' "$line" | cut -f1)"
  ncols="$(printf '%s' "$line" | awk -F'\t' '{print NF}')"
  default="$(printf '%s' "$line" | cut -f2)"
  kind="$(printf '%s' "$line" | cut -f3)"
  expires="$(printf '%s' "$line" | cut -f4)"
  scope="$(printf '%s' "$line" | cut -f5)"
  case "$ncols:$kind" in
    5:feature|5:content) kind=rollout; scope=behaviour ;;
    6:rollout|6:permanent) ;;
    *) kind=invalid ;;
  esac
  if ! grep -Eq '^[a-z][a-z0-9_]*$' <<< "$name" \
     || { [ "$default" != on ] && [ "$default" != off ]; } \
     || { [ "$scope" != operator ] && [ "$scope" != behaviour ]; } \
     || [ "$kind" = invalid ] || { [ "$kind" = permanent ] && [ "$expires" != - ]; } \
     || { [ "$kind" = rollout ] && { ! grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' <<< "$expires" || ! real_date "$expires"; }; }; then
    finding "malformed: ${name:-?} (want name, on|off, rollout|permanent, YYYY-MM-DD|-, operator|behaviour, description)"
    continue
  fi
  if grep -qxF "$name" "$NAMES"; then finding "duplicate: $name"; continue; fi
  printf '%s\n' "$name" >> "$NAMES"
  [ "$scope" != operator ] || printf '%s\n' "$name" >> "$OPERATORS"
  [ "$kind" != permanent ] || continue
  [ "$expires" \< "$TODAY" ] && finding "expired: $name (expires $expires, today $TODAY; remove the flag or file the flip)"
  left=$(($(day_num "$expires") - $(day_num "$TODAY")))
  [ "$left" -le 14 ] || finding "expiry: $name (rollout exceeds 14 days)"
  if [ "$left" -ge 0 ] && [ "$left" -le 3 ]; then printf 'WARN flag %s expires %s (in %d days)\n' "$name" "$expires" "$left"; fi
done < "$REG"

FILES="$SCRATCH/files"
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  git -C "$ROOT" ls-files -z -co --exclude-standard
else
  (cd "$ROOT" && find . -type f -not -path './.git/*' -print0)
fi | while IFS= read -r -d '' f; do
    f="${f#./}"
    case "$f" in *"
"*) : > "$SCRATCH/newline-name"; continue ;; esac
    [ -d "$ROOT/$f" ] || printf '%s\n' "$f"
  done \
  | grep -Ev '^scripts/lib/flags\.(sh|py|mjs|tsv)$|^scripts/ci/(check-flags|test-check-flags)\.sh$|^scripts/lib/test-flags\.sh$|\.md$|(^|/)test-[^/]*$|\.test\.[a-z]+$|(^|/)(fixtures|tests|test|node_modules)/' > "$FILES"
[ ! -e "$SCRATCH/newline-name" ] || { echo "check-flags: a file name holds a newline and cannot be scanned (fail-closed)" >&2; exit 2; }

READS="$SCRATCH/reads"; : > "$READS"
if [ -s "$FILES" ]; then
  PATS="$SCRATCH/patterns"; RAW="$SCRATCH/raw"
  printf '%s\n' \
    '(himmel_flag|policy_feature)[[:space:]]+["'"'"']?[a-z][a-z0-9_]*' \
    '(himmel_?[fF]lag|policyFeature)\([[:space:]]*["'"'"'][a-z][a-z0-9_]*' \
    'HIMMEL_FLAG_[A-Z][A-Z0-9_]*' > "$PATS"
  # shellcheck disable=SC2016  # the sh -c body is literal; $0 and "$@" expand in the child
  tr '\n' '\0' < "$FILES" | (cd "$ROOT" && xargs -0 sh -c 'grep -IHoE -f "$0" -- "$@"; [ "$?" -le 1 ]' "$PATS") > "$RAW" \
    || { echo "check-flags: the source scan failed (an unreadable file?) (fail-closed)" >&2; exit 2; }
  awk -F: '{
      file = $1; m = substr($0, length(file) + 2)
      source = (m ~ /^HIMMEL_FLAG_/ ? "env" : (m ~ /^policy/ ? "policy" : "reader"))
      if (m ~ /^HIMMEL_FLAG_/) { sub(/^HIMMEL_FLAG_/, "", m); n = tolower(m) }
      else { sub(/^(himmel_?[fF]lag|policy_feature|policyFeature)/, "", m); sub(/^[^a-z]+/, "", m); n = m }
      print n "\t" file "\t" source
    }' "$RAW" | sort -u > "$READS"
fi

TRUST="$SCRATCH/trust"
{ for f in "$ROOT/scripts/ci/ci-trust-paths.txt" "$ROOT/scripts/ci/ci-trust-paths-core.txt"; do
    [ -r "$f" ] || { echo "check-flags: cannot read $f (fail-closed)" >&2; exit 2; }
    grep -Ev '^[[:space:]]*(#|$)' "$f"
  done; } > "$TRUST"
GATE_RE='^scripts/hooks/|^scripts/cr/|^scripts/handover/cr-scores\.sh$|^scripts/handover/cr-tune\.sh$|^scripts/handover/coderabbit-count\.mjs$|^scripts/handover/standards-cadence\.sh$|^scripts/handover/known-findings\.sh$|^scripts/handover/known-findings\.json$|^scripts/handover/critics\.json$|^scripts/handover/perspectives/evidence-claim\.md$|^scripts/handover/perspectives/outside-security\.md$|^scripts/handover/install-cr-gate\.sh$|^scripts/handover/set-impl-family\.sh$|^scripts/handover/blast-scope\.cjs$|^scripts/handover/critic-pair\.cjs$|^scripts/handover/single-family\.sh$|^scripts/handover/claude-floor\.mjs$|(^|/)merge-on-green\.sh$|(^|/)go\.sh$|(^|/)merge-forward-check\.sh$'
GATES="$SCRATCH/gates"
{ grep -E "$GATE_RE" "$FILES"; [ -s "$TRUST" ] && grep -E -f "$TRUST" "$FILES"; } | sort -u > "$GATES"

while IFS="$(printf '\t')" read -r name file source; do
  [ -n "$name" ] || continue
  if ! grep -qxF "$name" "$NAMES"; then
    finding "unregistered: $name read in $file (add a row to scripts/lib/flags.tsv)"
  fi
  if grep -qxF "$name" "$OPERATORS"; then
    [ "$source" != env ] || finding "forbidden: $name read in $file (operator flags require the policy reader)"
    continue
  fi
  if [ "$source" = policy ] || grep -Eq "$GATE_RE" <<< "$file" \
     || { [ -s "$TRUST" ] && grep -Eq -f "$TRUST" <<< "$file"; }; then
    finding "forbidden: $name read in $file (behaviour flags cannot control policy or trust paths)"
  fi
done < "$READS"

norm_path() {
  local IFS=/ p o=""
  for p in $1; do
    case "$p" in ''|.) ;; ..) case "$o" in */*) o="${o%/*}" ;; *) o="" ;; esac ;; *) o="${o:+$o/}$p" ;; esac
  done
  printf '%s' "$o"
}
# shellcheck disable=SC2094  # $GATES is only read here; the pipeline writes $SCRATCH/reached
while IFS= read -r gate; do
  [ -r "$ROOT/$gate" ] || continue
  gdir="$(dirname "$gate")"
  grep -vE '^[[:space:]]*"Bash\(' "$ROOT/$gate" 2>/dev/null \
    | grep -oE '(^|[;&|({[:space:]])((\.|source|bash|sh|exec|python3)([[:space:]]+-[A-Za-z]+)*[[:space:]]+)+"?(\$\{?[A-Za-z_][A-Za-z0-9_]*\}?/)?[A-Za-z0-9_./-]+' \
    | sed -E 's/.*[[:space:]]"?//' | sort -u | while IFS= read -r ref; do
    case "$ref" in
      '$'*) cands="$(norm_path "$gdir/${ref#*/}") $(norm_path "${ref#*/}")" ;;
      scripts/*) cands="$(norm_path "$ref")" ;;
      *) cands="$(norm_path "$gdir/$ref")" ;;
    esac
    for helper in $cands; do
      [ "$helper" != "$gate" ] || continue
      grep -qxF "$helper" "$GATES" && continue
      awk -F'\t' -v f="$helper" '$2 == f {print $1}' "$READS" | while IFS= read -r name; do
        grep -qxF "$name" "$OPERATORS" && continue
        printf 'forbidden: %s read in %s (reached from %s)\n' "$name" "$helper" "$gate"
      done
    done
  done
done < "$GATES" | sort -u > "$SCRATCH/reached"
while IFS= read -r line; do finding "$line"; done < "$SCRATCH/reached"

while IFS= read -r name; do
  grep -q "^$name$(printf '\t')" "$READS" || finding "unread: $name (registered, but no code reads it; delete the row or add the read)"
done < "$NAMES"

[ "$findings" = 0 ] && { echo "check-flags: OK ($(wc -l < "$NAMES" | tr -d ' ') flag(s) registered)"; exit 0; }
echo "check-flags: $findings finding(s)" >&2
exit 1
