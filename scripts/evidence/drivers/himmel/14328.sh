#!/usr/bin/env bash
# evidence: a weekly roll-up switched off in the crontab reads as not armed, and a live one still reads as armed.
# verify: fix
# mutate: scripts/cadence-cron.sh::awk -v marker="$1" '!/^[[:space:]]*#/ && index($0, marker)'
# not-shown: a real crontab, arm and disarm, a failed filter, and macOS (https://man.openbsd.org/crontab.5)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-14328.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
cat > "$w/crontab" <<'EOF'
#!/usr/bin/env bash
[ "$1" = -l ] || exit 1
cat "$EV_TAB"
EOF
chmod +x "$w/crontab"
export EV_TAB="$w/tab" ROLLUP_CRONTAB="$w/crontab" ROLLUP_RUNNER_DIR="$w/runner"
state() { bash scripts/eval/rollup-cadence.sh status; }

echo "1. the only roll-up row is switched off"
printf '0 1 * * * /other/job\n# 30 04 * * 2 old # HIMMEL-WeeklyRollup\n' > "$w/tab"
out="$(state)" || fail "status failed"
echo "$out"
[ "$out" = "not armed  HIMMEL-WeeklyRollup" ] || fail "a switched-off row does not read as not armed"

echo "2. the same row switched on"
printf '0 1 * * * /other/job\n30 04 * * 2 new # HIMMEL-WeeklyRollup\n' > "$w/tab"
out="$(state)" || fail "status failed"
echo "$out"
[ "$out" = "ARMED      HIMMEL-WeeklyRollup (30 04 * * 2)" ] || fail "a live row does not read as armed"
echo "EVIDENCE-CLAIM holds"
