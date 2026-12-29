#!/usr/bin/env bash
# evidence: ship-loop-measure.py splits NO-GOs into pushed and unpushed heads and reports the per-rung waste figures M43, M44 and M47
# verify: feature
# mutate: scripts/ci/ship-loop-measure.py::unpushed_n += b
# not-shown: the live GitHub read, stubbed by fixtures (https://cli.github.com/manual/gh_api)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tool=scripts/ci/ship-loop-measure.py
[ -f "$tool" ] || fail "no ship-loop metric at this ref"

echo "1. the metric names the unpushed split and the M43, M44 and M47 keys"
for key in nogo_unpushed nogo_head_ci_runs critic_rounds_on_red fix_head_judge; do
    grep -qF "$key" "$tool" || fail "the metric has no $key"
done
fixtures=scripts/ci/fixtures
bundle="$fixtures/ship-loop-measure/bundle-v0"
[ -d "$bundle" ] || fail "no v0 fixture bundle at this ref"

win="2026-12-10T00:00Z..2026-12-11T00:00Z"
echo "2. python3 -I ship-loop-measure.py over the v0 bundle, window $win"
one="$(python3 -I "$tool" --window "$win" --bundle "$bundle" --prs 9101 2>/dev/null)"
all="$(python3 -I "$tool" --window "$win" --bundle "$bundle" 2>/dev/null)"
has() { grep -Eq -- "$2" <<< "$1" || fail "$3"; echo "   ok: $3"; }
has "$one" '^V0 nogo nogo_pushed=1 nogo_unpushed=1( |$)' "M40 one PR splits a pushed and a never-pushed NO-GO head"
has "$all" '^V0 nogo nogo_pushed=3 nogo_unpushed=4 unpushed_pct=57\.1$' "M40 three PRs: 3 pushed and 4 never-pushed NO-GO heads"
has "$all" '^V0 nogo_head_ci_runs prs=3 first_heads=2 later_heads=1 first_per_pr=0\.67 later_per_pr=0\.33$' "M43 CI runs on a later-NO-GO'd head"
has "$all" '^V0 critic_rounds_on_red rounds=4 red=2 share_pct=50\.0$' "M44 critic rounds on a red suites rung"
has "$all" '^V0 fix_head_judge fix_heads=8 before_green=2 after_green=1 no_green=4 no_dispatch=1 share_after_pct=33\.3$' "M47 fix-head judge dispatch against the head's green"
echo "EVIDENCE-CLAIM holds"
