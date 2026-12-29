#!/usr/bin/env bash
# evidence: A dedicated graph-cadence worktree with a dangling .git gitfile is recreated with its graphify-out/ kept, and himmelctl ensure converges a failing cadence-runs-graphmap row by re-running the armed free runners.
# not-shown: a real crontab, a real publish to origin, and the operator's own station
# mutate: scripts/himmelctl/lib/install-engine.js::const RUNNABLE_INSTALL_TYPES = ['adopt', 'setup', 'wire', 'plugins', 'qmd', 'dep', 'build', 'observability', 'cadence'];
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
[ -f "$root/scripts/himmelctl/bin.js" ] || fail "no repo root"
w="$(mktemp -d "${TMPDIR:?}/ev-12819.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/h" "$w/bat" "$w/cache" "$w/target"

echo "== heal: the worktree suite's dangling-gitfile cases"
out="$(bash "$root/scripts/graphify/test-graph-cadence.sh" 2>&1)"
grep -E '\[(dangling|reused|nogit)\]' <<< "$out" | sed 's/^/  /'
grep -qE 'PASS.*\[dangling\] untracked graphify-out file survives' <<< "$out" || fail "graphify-out/ did not survive the heal"
grep -qE 'PASS.*\[dangling\] the worktree is healthy again' <<< "$out" || fail "the dangling worktree was not healed"
! grep -qE 'FAIL.*\[(dangling|reused|nogit)\]' <<< "$out" || fail "a heal case failed"

echo "== converge: an armed publish row whose last run failed"
# shellcheck disable=SC2016  # literal stub body
printf '#!/bin/sh\n[ "$1" = -l ] && exec cat "%s/crontab"\nexit 64\n' "$w" > "$w/crontab-fake"
printf '35 */6 * * * x # HIMMEL-GraphPublish-Himmel\n' > "$w/crontab"
log="$w/bat/graphmap-publish-himmel.log"
printf '[fired]\n[exit rc=3]\n' > "$log"
printf '#!/bin/sh\nprintf "[fired]\\n[exit rc=0]\\n" > "%s"\n' "$log" > "$w/bat/graphmap-publish-himmel.sh"
chmod +x "$w/crontab-fake" "$w/bat/graphmap-publish-himmel.sh"
printf '{"role":"adopter","tier":"standard","scope":"user","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false}\n' > "$w/cache/install-profile.json"
export HOME="$w/h" HIMMELCTL_CACHE_DIR="$w/cache"
mkdir -p "$w/bin"
cp "$w/crontab-fake" "$w/bin/crontab"
export PATH="$w/bin:$PATH"
export GRAPHMAP_CRONTAB="$w/crontab-fake" GRAPHMAP_BAT_DIR="$w/bat"
out="$(cd "$w/target" && node "$root/scripts/himmelctl/bin.js" ensure --profile luna --items cadence-runs-graphmap --yes 2>&1)"
rc=$?
printf '%s\n' "${out//$w/W}" | tail -15 | sed 's/^/  /'
[ "$rc" -eq 0 ] || fail "ensure exited $rc"
! grep -q 'no automated install path' <<< "$out" || fail "ensure still asks for manual convergence"
grep -qx '\[exit rc=0\]' "$log" || fail "the publish runner was not re-run"
echo "EVIDENCE-CLAIM holds"
