#!/usr/bin/env bash
# selector: tree-scan
# scripts/ci/test-suite-tiers.sh — lint for scripts/ci/suite-tiers.tsv.
#
# suite-tiers.tsv is the one machine-read tier per suite: path<TAB>tier<TAB>reason.
# No runner reads it yet. This file is both the lint and its own test:
#
#   bash scripts/ci/test-suite-tiers.sh   lints the repo's tier file, then runs the
#                                         RED rows (each a fixture the lint must refuse).
#   bash scripts/ci/test-suite-tiers.sh --lint [--tiers F] [--trust F] [--tracked F]
#                                         the lint alone; prints one FAIL line per
#                                         violation, exit 0 clean / 1 violations.
#
# Rules:
#   - a tracked suite (basename test-*.sh, the runner's discovery) with no row is allowed
#     and reads as tier pr; no stale rows, no duplicate rows, no malformed rows;
#   - the tier is one of pr, local, flow, quarantine, daily (a timing suite: the runner
#     skips it in every mode but SUITE_TIER_MODE=daily, which .github/workflows/timing-daily.yml runs);
#   - a pr reason is catch:<n> | trust-path | static-gate | guard | flow-miss;
#   - the trust list holds at least one pattern (an empty one would make every local row pass);
#   - a trust-owned suite is never local and never daily. Trust-owned = its path matches a
#     ci-trust-paths.txt pattern, or it is the sibling of a trust-path file (same
#     directory, the file's stem equals the suite's stem after dropping test- and
#     trailing -words). The rule is computed, not hand-listed.
#
# Exit codes: 0 — all cases passed; 1 — at least one failed; 2 — usage error
# (an unknown --lint option, or one given with no value) or an awk fatal error
# in the lint (for example an invalid regex in the trust list).
set -uo pipefail

SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

lint() {
  awk -F'\t' -v tiers="$1" -v trust="$2" '
    function is_trust(p,   i) {
      for (i = 1; i <= nt; i++) if (p ~ tp[i]) return 1
      return 0
    }
    function trust_owned(s,   d, stem) {
      if (is_trust(s)) return 1
      d = s; sub(/[^\/]*$/, "", d)
      stem = s; sub(/^.*\//, "", stem); sub(/^test-/, "", stem); sub(/\.sh$/, "", stem)
      while (stem != "") {
        if ((d stem) in sib) return 1
        if (stem !~ /-/) break
        sub(/-[^-]*$/, "", stem)
      }
      return 0
    }
    BEGIN {
      while ((getline line < trust) > 0)
        if (line !~ /^[ \t]*(#|$)/) tp[++nt] = line
      close(trust)
    }
    FILENAME == tiers {
      if ($0 ~ /^[ \t]*(#|$)/) next
      if (NF != 3 || $1 == "" || $2 == "" || $3 == "") { printf "FAIL malformed row %d: %s\n", FNR, $0; bad++; next }
      if ($1 in tier) { printf "FAIL duplicate row: %s\n", $1; bad++; next }
      tier[$1] = $2; reason[$1] = $3
      next
    }
    {
      tracked[$0] = 1
      b = $0; sub(/^.*\//, "", b)
      if (b ~ /^test-.*\.sh$/) suites[++ns] = $0
      else if (is_trust($0)) { d = $0; sub(/[^\/]*$/, "", d); st = b; sub(/\.[^.]*$/, "", st); sib[d st] = 1 }
    }
    END {
      if (nt == 0) { printf "FAIL trust list has no usable pattern: %s\n", trust; bad++ }
      for (i = 1; i <= ns; i++) {
        s = suites[i]; seen[s] = 1
        if (!(s in tier)) continue
        t = tier[s]; r = reason[s]
        if (t !~ /^(pr|local|flow|quarantine|daily)$/) { printf "FAIL unknown tier %s: %s\n", t, s; bad++; continue }
        if (t == "pr" && r !~ /^(catch:[0-9]+|trust-path|static-gate|guard|flow-miss)$/) {
          printf "FAIL pr suite with an unjustified reason (%s): %s\n", r, s; bad++
        }
        if (t == "local" && trust_owned(s)) { printf "FAIL trust-path suite is local: %s\n", s; bad++ }
        if (t == "daily" && trust_owned(s)) { printf "FAIL trust-path suite is daily: %s\n", s; bad++ }
      }
      for (s in tier) if (!(s in seen)) { printf "FAIL stale row, no such suite: %s\n", s; bad++ }
      exit (bad > 0)
    }
  ' "$1" "$3"
}

if [ "${1:-}" = "--lint" ]; then
  shift
  tiers="$REPO_ROOT/scripts/ci/suite-tiers.tsv"
  trust="$REPO_ROOT/scripts/ci/ci-trust-paths.txt"
  tracked=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --tiers|--trust|--tracked)
        [ $# -ge 2 ] || { echo "usage: $0 --lint [--tiers F] [--trust F] [--tracked F]" >&2; exit 2; }
        case "$1" in
          --tiers) tiers="$2" ;;
          --trust) trust="$2" ;;
          --tracked) tracked="$2" ;;
        esac ;;
      *) echo "usage: $0 --lint [--tiers F] [--trust F] [--tracked F]" >&2; exit 2 ;;
    esac
    shift 2
  done
  [ -r "$tiers" ] || { echo "FAIL tier file unreadable: $tiers"; exit 1; }
  [ -r "$trust" ] || { echo "FAIL trust list unreadable: $trust"; exit 1; }
  if [ -z "$tracked" ]; then
    tracked=$(mktemp "${TMPDIR:-/tmp}/suite-tiers-tracked.XXXXXX") || exit 1
    trap 'rm -f "$tracked"' EXIT
    git -C "$REPO_ROOT" ls-files > "$tracked" || { echo "FAIL git ls-files failed"; exit 1; }
  fi
  lint "$tiers" "$trust" "$tracked"
  exit $?
fi

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/suite-tiers.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

echo "== repo: scripts/ci/suite-tiers.tsv lints clean"
if bash "$SELF" --lint > "$tmp/repo.out" 2>&1; then
  pass "suite-tiers.tsv lints clean"
else
  fail "suite-tiers.tsv does not lint clean"
  head -20 "$tmp/repo.out"
fi

printf '%s\n' '# fixture trust list' '^scripts/ci/' '^scripts/cr/impacted-' > "$tmp/trust"
printf '%s\n' scripts/ci/test-alpha.sh scripts/cr/impacted-suites.sh scripts/cr/test-impacted-suites-extra.sh \
  scripts/foo/test-plain.sh scripts/foo/lib.sh > "$tmp/tracked"
printf '%s\t%s\t%s\n' \
  scripts/ci/test-alpha.sh pr trust-path \
  scripts/cr/test-impacted-suites-extra.sh pr trust-path \
  scripts/foo/test-plain.sh local 'behaviour suite' > "$tmp/good.tsv"

retier() { awk -F'\t' -v OFS='\t' -v s="$3" -v t="$4" -v r="$5" '$1 == s { $2 = t; $3 = r } { print }' "$1" > "$2"; }

row() {
  bash "$SELF" --lint --tiers "$4" --trust "$tmp/trust" --tracked "${5:-$tmp/tracked}" > "$tmp/out" 2>&1; rc=$?
  if [ "$rc" -ne "$2" ]; then fail "$1 -> expected exit $2 got $rc"; return; fi
  if [ -n "$3" ] && ! grep -qF -- "$3" "$tmp/out"; then fail "$1 -> output lacks '$3'"; return; fi
  pass "$1 -> exit $2"
}

echo "== fixture rows"
row "clean fixture" 0 "" "$tmp/good.tsv"

grep -v 'test-plain' "$tmp/good.tsv" > "$tmp/missing.tsv"
row "a suite with no row is allowed" 0 "" "$tmp/missing.tsv"

grep -v 'scripts/ci/test-alpha.sh' "$tmp/good.tsv" > "$tmp/missing-trust.tsv"
row "a trust-owned suite with no row is allowed" 0 "" "$tmp/missing-trust.tsv"

retier "$tmp/missing.tsv" "$tmp/missing-localtrust.tsv" scripts/ci/test-alpha.sh local 'behaviour suite'
row "RED: a local trust-path suite is refused beside a suite with no row" 1 "trust-path suite is local: scripts/ci/test-alpha.sh" "$tmp/missing-localtrust.tsv"

{ cat "$tmp/good.tsv"; printf 'scripts/gone/test-old.sh\tlocal\tbehaviour suite\n'; } > "$tmp/stale.tsv"
row "RED: a stale row" 1 "stale row, no such suite: scripts/gone/test-old.sh" "$tmp/stale.tsv"

retier "$tmp/good.tsv" "$tmp/badtier.tsv" scripts/foo/test-plain.sh slow 'behaviour suite'
row "RED: an unknown tier" 1 "unknown tier slow" "$tmp/badtier.tsv"

retier "$tmp/good.tsv" "$tmp/unjustified.tsv" scripts/ci/test-alpha.sh pr because
row "RED: a pr suite with an unjustified reason" 1 "unjustified reason (because)" "$tmp/unjustified.tsv"

retier "$tmp/good.tsv" "$tmp/localtrust.tsv" scripts/ci/test-alpha.sh local 'behaviour suite'
row "RED: a local trust-path suite (direct match)" 1 "trust-path suite is local: scripts/ci/test-alpha.sh" "$tmp/localtrust.tsv"

retier "$tmp/good.tsv" "$tmp/localsib.tsv" scripts/cr/test-impacted-suites-extra.sh local 'behaviour suite'
row "RED: a local sibling of a trust-path file" 1 "trust-path suite is local: scripts/cr/test-impacted-suites-extra.sh" "$tmp/localsib.tsv"

retier "$tmp/good.tsv" "$tmp/daily.tsv" scripts/foo/test-plain.sh daily 'timing rows only'
row "a daily suite with a free-text reason is accepted" 0 "" "$tmp/daily.tsv"

retier "$tmp/good.tsv" "$tmp/dailytrust.tsv" scripts/ci/test-alpha.sh daily 'timing rows only'
row "RED: a daily trust-path suite (direct match)" 1 "trust-path suite is daily: scripts/ci/test-alpha.sh" "$tmp/dailytrust.tsv"

retier "$tmp/good.tsv" "$tmp/dailysib.tsv" scripts/cr/test-impacted-suites-extra.sh daily 'timing rows only'
row "RED: a daily sibling of a trust-path file" 1 "trust-path suite is daily: scripts/cr/test-impacted-suites-extra.sh" "$tmp/dailysib.tsv"

{ cat "$tmp/good.tsv"; printf 'scripts/foo/test-plain.sh\tlocal\tbehaviour suite\n'; } > "$tmp/dup.tsv"
row "RED: a duplicate row" 1 "duplicate row: scripts/foo/test-plain.sh" "$tmp/dup.tsv"

printf '%s\t%s\n' scripts/foo/test-plain.sh local > "$tmp/short.tsv"
row "RED: a row with no reason" 1 "malformed row" "$tmp/short.tsv"

printf '%s\n' '# comments and blanks only' '' > "$tmp/empty-trust"
bash "$SELF" --lint --tiers "$tmp/good.tsv" --trust "$tmp/empty-trust" --tracked "$tmp/tracked" > "$tmp/out" 2>&1; rc=$?
if [ "$rc" -eq 1 ] && grep -qF -- "trust list has no usable pattern" "$tmp/out"; then pass "RED: an empty trust list -> exit 1"; else fail "an empty trust list -> rc=$rc, output lacks 'trust list has no usable pattern'"; fi

for reason in catch:3218 static-gate guard flow-miss; do
  retier "$tmp/good.tsv" "$tmp/r.tsv" scripts/ci/test-alpha.sh pr "$reason"
  row "pr reason $reason accepted" 0 "" "$tmp/r.tsv"
done

for opt in --tiers --trust --tracked; do
  bash "$SELF" --lint "$opt" > "$tmp/out" 2>&1; rc=$?
  if [ "$rc" -eq 2 ] && grep -qF -- usage "$tmp/out"; then pass "RED: $opt with no value -> usage, exit 2"; else fail "$opt with no value -> rc=$rc, expected usage and exit 2"; fi
done

echo "== real trust list + real tracked suites, one row of the committed file broken"
REAL="$REPO_ROOT/scripts/ci/suite-tiers.tsv"
REAL_TRUST="$REPO_ROOT/scripts/ci/ci-trust-paths.txt"
git -C "$REPO_ROOT" ls-files > "$tmp/real-tracked"
real_row() {
  bash "$SELF" --lint --tiers "$3" --trust "$REAL_TRUST" --tracked "$tmp/real-tracked" > "$tmp/out" 2>&1; rc=$?
  if [ "$rc" -eq 1 ] && grep -qF -- "$2" "$tmp/out"; then pass "$1 -> exit 1"; else fail "$1 -> rc=$rc, output lacks '$2'"; fi
}
grep -vF 'scripts/hooks/test-block-edit-live-settings.sh' "$REAL" > "$tmp/real-missing.tsv"
if bash "$SELF" --lint --tiers "$tmp/real-missing.tsv" --trust "$REAL_TRUST" --tracked "$tmp/real-tracked" > "$tmp/out" 2>&1; then
  pass "a real suite with its row removed lints clean"
else
  fail "a real suite with its row removed was refused: $(head -3 "$tmp/out")"
fi
retier "$REAL" "$tmp/real-local.tsv" scripts/ci/test-run-shell-tests.sh local behaviour
real_row "RED: real ci/ suite demoted to local" "trust-path suite is local: scripts/ci/test-run-shell-tests.sh" "$tmp/real-local.tsv"
retier "$REAL" "$tmp/real-sib.tsv" scripts/cr/test-failure-classify.sh local behaviour
real_row "RED: real sibling of a trust-path file demoted to local" "trust-path suite is local: scripts/cr/test-failure-classify.sh" "$tmp/real-sib.tsv"

echo "== PR tier on non-selector trust paths: the real runner, selector and a throwaway repo"
fx="$tmp/prtier"
mkdir -p "$fx/scripts/ci" "$fx/scripts/lib" "$fx/scripts/cr" "$fx/scripts/trusted"
git -C "$fx" init -q && git -C "$fx" config user.email t@e && git -C "$fx" config user.name t
cp "$REPO_ROOT/scripts/ci/run-shell-tests.sh" "$REPO_ROOT/scripts/ci/suite-ledger.sh" "$REPO_ROOT/scripts/ci/impacted-selection.sh" "$fx/scripts/ci/"
cp "$REPO_ROOT/scripts/cr/impacted-suites.sh" "$REPO_ROOT/scripts/cr/anchor-handoff.sh" "$fx/scripts/cr/"
for lib in portable-timeout.sh chokepoint-seam-guard.sh proc-tree.sh git-test-env.sh override-env.sh runtime-preflight.sh suite-semaphore.sh himmel-tmp.sh suite-bwrap.sh review-default-base.sh; do
  [ ! -f "$REPO_ROOT/scripts/lib/$lib" ] || cp "$REPO_ROOT/scripts/lib/$lib" "$fx/scripts/lib/$lib"
done
printf '%s\n' '^scripts/trusted/' '^scripts/ci/' > "$fx/scripts/ci/ci-trust-paths.txt"
printf 'scripts/test-loc.sh\tlocal\tbehaviour\nscripts/test-loc-hit.sh\tlocal\tbehaviour\n' > "$fx/scripts/ci/suite-tiers.tsv"
printf '# conf\n' > "$fx/scripts/trusted/conf.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fx/scripts/test-pr.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fx/scripts/test-loc.sh"
printf '#!/usr/bin/env bash\n# drives scripts/trusted/conf.sh\nexit 0\n' > "$fx/scripts/test-loc-hit.sh"
git -C "$fx" config commit.gpgsign false
git -C "$fx" add -A && git -C "$fx" commit -q -m base && git -C "$fx" update-ref refs/remotes/origin/main HEAD
fx_base=$(git -C "$fx" rev-parse HEAD)
git -C "$fx" checkout -q -b trusted && printf '# edit\n' >> "$fx/scripts/trusted/conf.sh" && git -C "$fx" commit -q -am "edit a non-selector trust path"
git -C "$fx" checkout -q -b tierlist "$fx_base" && printf '# edit\n' >> "$fx/scripts/ci/suite-tiers.tsv" && git -C "$fx" commit -q -am "edit the tier list"
git -C "$fx" checkout -q -b runner "$fx_base" && printf '# edit\n' >> "$fx/scripts/ci/run-shell-tests.sh" && git -C "$fx" commit -q -am "edit the runner"
fx_list() {
  fx_out=$(cd "$fx" && git checkout -q "$1" && env SUITE_TIER_MODE="$2" SUITE_IMPACTED_FROM_BASE="${3-$fx_base}" bash scripts/ci/run-shell-tests.sh --list scripts 2>&1); fx_rc=$?
}
fx_has() { printf '%s\n' "$fx_out" | grep -qE "$1"; }

fx_list trusted impacted
if [ "$fx_rc" -eq 0 ] && fx_has '^selection: mode impacted' && fx_has '^selection: tier pr$' \
   && fx_has '\[RUN \] .*test-pr\.sh' && fx_has '\[RUN \] .*test-loc-hit\.sh' && fx_has '\[SKIP\] .*test-loc\.sh.*tier: local'; then
  pass "a non-selector trust-path PR runs the pr floor and the impacted local suite, and skips the unimpacted local suite"
else fail "non-selector trust path under impacted: rc=$fx_rc out: $fx_out"; fi

for b in tierlist runner; do
  fx_list "$b" impacted
  if [ "$fx_rc" -eq 0 ] && fx_has '^selection: mode full' && ! fx_has '^selection: tier pr' \
     && fx_has '\[RUN \] .*test-loc\.sh' && fx_has '\[RUN \] .*test-pr\.sh'; then
    pass "a $b edit keeps the full sweep, local tier included"
  else fail "$b edit under impacted: rc=$fx_rc out: $fx_out"; fi
done

fx_list trusted all ''
if [ "$fx_rc" -eq 0 ] && ! fx_has '^selection: tier pr' && fx_has '\[RUN \] .*test-loc\.sh' && fx_has '\[RUN \] .*test-pr\.sh'; then
  pass "SUITE_TIER_MODE=all (schedule, dispatch, push to main) runs every tier"
else fail "all: rc=$fx_rc out: $fx_out"; fi

echo "== $((failures)) failure(s)"
[ "$failures" -eq 0 ]
