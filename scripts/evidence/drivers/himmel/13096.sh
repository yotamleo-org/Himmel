#!/usr/bin/env bash
# evidence: sourcing scripts/lib/go-step-record.sh and calling go_step_record writes the go-signed then merged GO pipeline steps for a PR head into the state db, a repeat of a step collapses, and a missing ticket or an unknown step records nothing and still exits 0; its HIMMEL_GO_STEP_OFF off-switch has a tier row, so the bypass tier check does not report it.
# verify: fix
# mutate: scripts/station-ops/bypass-flag-tiers.tsv::HIMMEL_GO_STEP_OFF
# not-shown: the owed-proof reconciliation backfill, the auto-go and owe callers and the Jira close guard, which land in a later slice (https://nodejs.org/api/sqlite.html)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
ROOT=$(mktemp -d "${TMPDIR:?}/gostep2.XXXXXX") || exit 2 # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/home"; chmod 700 "$ROOT/home"
export HOME="$ROOT/home" HIMMEL_TMP_ROOT="$ROOT" HIMMEL_STATE_DB_DIR="$ROOT/state" HIMMEL_STATE_NOW=2026-12-01T10:00:00.000Z
unset HIMMEL_GO_STEP_OFF
HEAD40=$(printf 'b%.0s' $(seq 40))
cli() { node scripts/state/himmel-state.mjs "$@"; }
fail() { echo "$1"; echo "EVIDENCE-CLAIM fails: go_step_record did not record the GO steps as claimed"; exit 1; }

eval "$(sed -n '/^TIER_SWITCH_RE=/p;/^tier_unrowed() {/,/^}/p' scripts/station-ops/test-bypass-launchd.sh)"
unrowed=$(tier_unrowed "$PWD" "$PWD/scripts/station-ops/bypass-flag-tiers.tsv") || fail "the tier scan did not run"
case "$unrowed" in *find-failed*|*HIMMEL_GO_STEP_OFF*) fail "tier scan: $unrowed" ;; esac

[ -r scripts/lib/go-step-record.sh ] || fail "scripts/lib/go-step-record.sh is missing"
# shellcheck source=scripts/lib/go-step-record.sh
. scripts/lib/go-step-record.sh
cli enable >/dev/null || fail "enable failed"

go_step_record T-9 12 "$HEAD40" go-signed
go_step_record T-9 12 "$HEAD40" go-signed
go_step_record T-9 12 "$HEAD40" merged
rc=0; go_step_record "" 13 "$HEAD40" ready || rc=$?
rc2=0; go_step_record T-8 13 "$HEAD40" approved || rc2=$?
list=$(cli go-step list)
echo "$list"
[ "$rc" -eq 0 ] || fail "an empty ticket did not exit 0"
[ "$rc2" -eq 0 ] || fail "an unknown step did not exit 0"
[ "$(printf '%s' "$list" | jq -c '[.[] | [.ticket, .pr, .step, .steps]]')" = '[["T-9",12,"merged",["go-signed","merged"]]]' ] || fail "the state db does not hold exactly the go-signed and merged steps for T-9 PR 12"
echo "EVIDENCE-CLAIM holds"
