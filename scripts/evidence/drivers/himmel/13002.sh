#!/usr/bin/env bash
# evidence: the five chief-kit gate scripts each refuse, with exit 96, a seam override carried by a session that has no claude ancestor
# not-shown: the other trust-path closures (relay-write, chief-kill, pr-check-literal, ci-trust-paths), and a seam mismatch against a live claude ancestor
# mutate: scripts/handover/chief-kit/go-batch.sh::chokepoint_seam_guard scripts/handover/chief-kit/go-batch.sh || exit 96
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

fx="$(mktemp -d "${TMPDIR:?}/ev-13002.XXXXXX")" || fail "no fixture dir" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf -- "$fx"' EXIT
mkdir -p "$fx/repo/scripts/handover" "$fx/home" || fail "no fixture tree"
cp -R scripts/lib "$fx/repo/scripts/lib" || fail "cannot copy scripts/lib"
cp -R scripts/cr "$fx/repo/scripts/cr" || fail "cannot copy scripts/cr"
cp -R scripts/handover/chief-kit "$fx/repo/scripts/handover/chief-kit" || fail "cannot copy chief-kit"
cp scripts/chokepoints.json "$fx/repo/scripts/chokepoints.json" || fail "cannot copy the seam registry"
git -c init.defaultBranch=main init -q "$fx/repo" || fail "cannot init the fixture repo"

for row in go-batch:GO_BATCH_GH grant-delta:GRANT_DELTA_GH grant-round:GRANT_ROUND_GH \
    wrap-merged:WM_GH write-verdict:WV_JIRA_CMD; do
    name="${row%%:*}"
    seam="${row#*:}"
    out="$(cd "$fx/repo" && env -i PATH=/usr/bin:/bin HOME="$fx/home" CLAUDECODE=1 "$seam=/bin/false" \
        bash "$fx/repo/scripts/handover/chief-kit/$name.sh" </dev/null 2>&1)"
    rc=$?
    [ "$rc" -eq 96 ] || fail "$name.sh accepted $seam (exit $rc)"
    case "$out" in
        *"$seam are set"*) echo "($name.sh refused $seam)" ;;
        *) fail "$name.sh exited 96 without naming $seam" ;;
    esac
done
echo "EVIDENCE-CLAIM holds"
