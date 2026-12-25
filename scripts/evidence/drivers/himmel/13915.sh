#!/usr/bin/env bash
# evidence: the real station pulse names the review ledger for the usage build, tells the sync to build no usage records, and after two tries that left the same behind reason starts no third.
# verify: fix
# mutate: scripts/observability/station-state-pulse.sh::ledger=(--ledger
set -u
# not-shown: a run started by the systemd timer (https://www.freedesktop.org/software/systemd/man/latest/systemd.timer.html); the sync, usage, board and focus steps are stand-ins that record their arguments; macOS is not run

repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-pulse.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/state/cp" "$w/bucket" "$w/h" "$w/repo" || { echo "EVIDENCE-CLAIM fails: no scratch home"; exit 1; }
if ! ln -s "$repo/scripts" "$w/repo/scripts" || ! git init -q "$w/repo"; then echo "EVIDENCE-CLAIM fails: no scratch checkout"; exit 1; fi
: >"$w/repo/.git/cr-critic-scores.jsonl"
: >"$w/bucket/chief-a.md"
printf '{"chiefs":{"chief-a":{"state":"active","doc":"%s"}},"epochs":{},"v":1}\n' "$w/bucket/chief-a.md" >"$w/state/cp/chief-target.json"
cat >"$w/stub" <<'EOF'
#!/usr/bin/env bash
echo "${0##*/} $* usage=${SS_USAGE:-}" >>"$CALLS"
EOF
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\ncase "$3" in rev-parse) echo aaa ;; esac\n' >"$w/git-stub"
chmod +x "$w/stub" "$w/git-stub"
for n in sync owed sweep usage load focus board alert; do cp "$w/stub" "$w/$n"; done
export HOME="$w/home" HANDOVER_DIR="$w/h" HIMMEL_STATE_HEALTH_ALLOW_DIR="$w" HIMMEL_TEST_FIXTURE=1
export PULSE_STATE_DIR="$w/state" PULSE_REPO="$w/repo" PULSE_GIT="$w/git-stub" PULSE_SYNC="$w/sync" PULSE_OWED="$w/owed" PULSE_SWEEP="$w/sweep" PULSE_USAGE="$w/usage"
export PULSE_CHIEF_LOAD="$w/load" PULSE_FOCUS="$w/focus" PULSE_BOARD="$w/board" PULSE_ALERT="$w/alert" CALLS="$w/calls"
echo aaa >"$w/state/state-pulse-head"
echo "BEHIND:plugins" >"$w/state/station-sync.state"
bad=""
for run in 1 2 3; do
    : >"$CALLS"
    bash "$repo/scripts/observability/station-state-pulse.sh" run >"$w/out" 2>&1
    rc=$?
    echo "run $run exit code: $rc"
    [ "$rc" -eq 0 ] || bad="$bad failed-run-$run"
    sed -n "s|$w|<scratch>|g; /^sync \\|^usage /p" "$CALLS" | cut -c1-160 | sed 's/^/   | /'
    n="$(grep -c '^sync ' "$CALLS")"
    if [ "$run" -eq 3 ]; then
        [ "$n" -eq 0 ] || bad="$bad third-run-synced"
    else
        [ "$n" -gt 0 ] || bad="$bad no-sync-run-$run"
        grep -q '^sync .*usage=skip$' "$CALLS" || bad="$bad sync-builds-usage"
    fi
    grep -q '^usage .*--ledger .*/cr-critic-scores.jsonl' "$CALLS" || bad="$bad no-ledger-run-$run"
done

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
