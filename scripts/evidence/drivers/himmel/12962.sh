#!/usr/bin/env bash
# evidence: A pull request that edits a trust path which is not a selector path now gets the impacted selection plus the pr-tier line instead of the full sweep, while a selector path edit and a run outside impacted mode stay full.
# not-shown: the real CI runner, the shard planner and a live pull request; the driver replays the selector on a throwaway fixture repo. See https://github.com/yotamleo-org/Himmel
# verify: feature
# mutate: scripts/ci/impacted-selection.sh::impacted) trust_hit=
set -u

ROOT="${EVIDENCE_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "EVIDENCE-SETUP $1"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev12962.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf -- "$w"' EXIT

fx="$w/repo"
mkdir -p "$fx/scripts/ci" "$fx/scripts/cr" "$fx/scripts/lib" "$fx/scripts/trusted" || setup "fixture directories"
for f in ci/impacted-selection.sh cr/impacted-suites.sh cr/anchor-handoff.sh; do
  cp "$ROOT/scripts/$f" "$fx/scripts/$f" || setup "copy $f"
done
for f in "$ROOT"/scripts/lib/review-default-*.sh; do
  [ ! -f "$f" ] || cp "$f" "$fx/scripts/lib/" || setup "copy lib"
done
printf '%s\n' '^scripts/trusted/' '^scripts/ci/' > "$fx/scripts/ci/ci-trust-paths.txt"
printf '# conf\n' > "$fx/scripts/trusted/conf.sh"
printf '#!/usr/bin/env bash\n# drives scripts/trusted/conf.sh\nexit 0\n' > "$fx/scripts/test-conf.sh"

gx() { git -C "$fx" -c user.name=ev -c user.email= -c commit.gpgsign=false "$@"; }
gx init -q || setup "git init"
gx add -A || setup "git add"
gx commit -q -m base || setup "base commit"
gx update-ref refs/remotes/origin/main HEAD
base="$(gx rev-parse HEAD)"
gx checkout -q -b conf || setup "conf branch"
printf '# edit\n' >> "$fx/scripts/trusted/conf.sh"
gx commit -q -am conf || setup "conf commit"
gx checkout -q -b tiers "$base" || setup "tiers branch"
printf '# edit\n' >> "$fx/scripts/ci/suite-tiers.tsv"
gx add -A || setup "git add"
gx commit -q -m tiers || setup "tiers commit"

sel() { (cd "$fx" && env SUITE_TIER_MODE="$1" bash scripts/ci/impacted-selection.sh "$base" "$2" 2>&1); }

out="$(sel impacted conf)"
echo "non-selector trust path under impacted:"
printf '%s\n' "$out" | sed -n '1p;/^tier /p;/^suite /p'
printf '%s\n' "$out" | grep -qx 'mode impacted' || fail "a non-selector trust-path edit did not stay impacted"
printf '%s\n' "$out" | grep -qx 'tier pr' || fail "a non-selector trust-path edit carries no pr tier line"
printf '%s\n' "$out" | grep -qx 'suite scripts/test-conf.sh' || fail "the impacted suite was not selected"

out="$(sel impacted tiers)"
echo "selector path (the tier list) under impacted:"
printf '%s\n' "$out" | sed -n '1p'
printf '%s\n' "$out" | grep -qx 'mode full' || fail "a tier list edit no longer forces the full sweep"
if printf '%s\n' "$out" | grep -qx 'tier pr'; then fail "a full verdict carries a pr tier line"; fi

out="$(sel all conf)"
echo "a non-selector trust path under SUITE_TIER_MODE=all:"
printf '%s\n' "$out" | sed -n '1p'
printf '%s\n' "$out" | grep -qx 'mode full' || fail "the all mode no longer sweeps in full on a trust path"

cp "$ROOT/scripts/ci/nightly-catch.sh" "$w/nc.sh" || setup "copy nightly-catch"
printf 'scripts/a/test-loc.sh\tlocal\tx\nscripts/a/test-pr.sh\tpr\tx\n' > "$w/tiers.tsv"
printf 'scripts/a/test-loc.sh\nscripts/a/test-pr.sh\n' > "$w/red.txt"
out="$(bash "$w/nc.sh" --red-file "$w/red.txt" --tiers "$w/tiers.tsv" 2>&1)"
echo "a failing local-tier suite on the nightly sweep:"
printf '%s\n' "$out" | grep '^nightly_catch_count'
printf '%s\n' "$out" | grep -qx 'nightly_catch_count 1' || fail "a red local-tier suite is not counted as a nightly catch"
printf '%s\n' "$out" | grep -qx 'catch scripts/a/test-loc.sh' || fail "the skipped local-tier suite is not named"
if printf '%s\n' "$out" | grep -qx 'catch scripts/a/test-pr.sh'; then fail "a pr-tier red was counted as a catch"; fi

echo "EVIDENCE-CLAIM holds"
