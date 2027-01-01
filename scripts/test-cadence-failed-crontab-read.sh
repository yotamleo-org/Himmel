#!/usr/bin/env bash
# test-cadence-failed-crontab-read.sh — arming a timed job after a failed crontab read leaves the schedule as it was.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
# shellcheck source=lib/crontab-locked-rmw.sh
. scripts/lib/crontab-locked-rmw.sh || exit 1
# shellcheck source=lib/himmel-tmp.sh
. scripts/lib/himmel-tmp.sh || exit 1
W="$(himmel_tmp_mkdir failed-crontab-read)" || exit 1
trap 'rm -rf "$W"' EXIT
FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

says() {
    local want="$1" got=no
    crontab_is_empty "$2" "$3" && got=yes
    if [ "$got" = "$want" ]; then pass "rule: exit $2, '$3' -> $want"; else fail "rule: exit $2, '$3' -> $got, want $want"; fi
}
says yes 1 'no crontab for tester'
says yes 1 'crontab: no crontab for tester'
says yes 1 '/usr/bin/crontab: no crontab for first.last'
says no 1 ''
says no 139 ''
says no 139 'no crontab for tester'
says no 1 'no crontab'
says no 1 'crontab: cannot read /srv/no crontab/spool: Permission denied'
says no 1 'crontab: cannot read /srv/no crontab for tester/spool: Permission denied'
says no 1 $'0 3 * * * keepme\nno crontab for tester'

mkdir -p "$W/bin" "$W/vault/.obsidian" "$W/vault/Clippings" "$W/verdicts"
git -C "$W/vault" init -q
: > "$W/golden.jsonl"
: > "$W/index.sqlite"
cat > "$W/crontab" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = -l ]; then
    case "$READ" in
        path) echo "crontab: cannot read /srv/no crontab/spool: Permission denied" >&2 ;;
        rows) cat "$TAB"; echo "crontab: no crontab for tester" >&2 ;;
        linux) echo "no crontab for tester" >&2 ;;
        macos) echo "crontab: no crontab for tester" >&2 ;;
    esac
    exit 1
fi
cat > "$TAB"
SH
for tool in claude qmd bun gh; do printf '#!/bin/sh\nexit 0\n' > "$W/bin/$tool"; done
chmod +x "$W/crontab" "$W/bin/"*
export TAB="$W/tab"

arm() {
    local read="$1" seam="$2" script="$3" home
    shift 3
    printf '0 3 * * * keepme\n' > "$TAB"
    cp "$TAB" "$W/before"
    home="$(mktemp -d "$W/home.XXXXXX")" || exit 1
    mkdir -p "$home/.claude" "$home/ho"
    env HOME="$home" PATH="$W/bin:$PATH" READ="$read" "$seam=$W/crontab" HIMMEL_CRONTAB_LOCK="$W/lock" \
        JIRA_PROJECT_KEY=TEST HANDOVER_DIR="$home/ho" USER_SLUG=tester OBSIDIAN_VAULT_PATH="$W/vault" AUTOUPD_PLATFORM=cron \
        "$BASH" "scripts/$script" arm "$@" > "$W/out" 2>&1 < /dev/null
}
while read -r seam script args; do
    args="${args//@W/$W}"
    for read in path silent rows; do
        # shellcheck disable=SC2086  # the arguments of the table are single words
        arm "$read" "$seam" "$script" $args; rc=$?
        if [ "$rc" -ne 0 ] && cmp -s "$TAB" "$W/before" && grep -qE 'read (the )?crontab|crontab -l failed' "$W/out"; then
            pass "$script, $read: refused, schedule unchanged"
        else
            fail "$script, $read: exit $rc, $(grep -c keepme "$TAB") of 1 other job left: $(tail -n 3 "$W/out")"
        fi
    done
    for read in linux macos; do
        # shellcheck disable=SC2086
        arm "$read" "$seam" "$script" $args; rc=$?
        if [ "$rc" -eq 0 ] && grep -qE '^[^#]+ # HIMMEL-' "$TAB"; then
            pass "$script, no schedule yet, $read wording: armed"
        else
            fail "$script, no schedule yet, $read wording: exit $rc: $(tail -n 3 "$W/out")"
        fi
    done
done <<'JOBS'
STEERING_CULL_CRONTAB cleanup/steering-cull-cadence.sh --chief test-chief --proposal-dir @W/verdicts
CACHE_HEALTH_CRONTAB eval/cache-health-cadence.sh
GUARDREF_CRONTAB eval/guard-refusals-cadence.sh
JUDGEACC_CRONTAB eval/judge-accuracy/judge-accuracy-cadence.sh --verdicts @W/verdicts
QMDQUAL_CRONTAB eval/qmd-quality/qmd-quality-cadence.sh --golden @W/golden.jsonl --index @W/index.sqlite
FAILREV_CRONTAB eval/worker-digest/failure-review-cadence.sh --vault @W/vault
LIBRARIAN_CRONTAB handover/librarian-cadence.sh
RECONCILE_CADENCE_CRONTAB handover/reconcile-cadence.sh
AUTOUPD_CRONTAB himmel-update-cadence.sh
PULLCADENCE_CRONTAB luna-vitals/connectors/pull-cadence.sh
CLIP_RELEVANCE_CRONTAB luna/clip-relevance-cadence.sh --note-dir @W/verdicts
PIPELINE_CRONTAB luna/pipeline-cadence.sh --vault @W/vault
QMD_CADENCE_CRONTAB luna/qmd-cadence.sh
TMP_REAP_CADENCE_CRONTAB luna/tmp-reap-cadence.sh
VAULT_STALL_CRONTAB luna/vault-stall-cadence.sh --vault @W/vault
VAULT_SWEEP_CRONTAB luna/vault-sweep-cadence.sh --vault @W/vault
DRIFTFIX_CRONTAB upstreams/drift-fix-cadence.sh
UPSTREAMWATCH_CRONTAB upstreams/upstream-watch-cadence.sh
JOBS

echo
if [ "$FAILED" -eq 0 ]; then echo "all passed"; else echo "$FAILED failed"; exit 1; fi
