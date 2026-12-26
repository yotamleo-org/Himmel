#!/usr/bin/env bash
# evidence: arm replaces a scratch-cleanup crontab row that stands twice instead of reporting it armed, and a row that was an ask does not wake for its old cleanup line after it became a task.
# verify: fix
# not-shown: the real crontab (https://man7.org/linux/man-pages/man5/crontab.5.html), a live chief, and the other repairs of this change, which their own suites cover
# mutate: scripts/luna/tmp-reap-cadence.sh::if [ "$(row_count)" -eq 1 ] && [ "$(row_now)" = "$entry" ]; then
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-14092.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" HIMMEL_PROVENANCE_DIR="$w/home/.himmel" CADENCE_ALERT_SEND_CMD=true
mkdir -p "$HOME"

cat > "$w/crontab" <<'EOS'
#!/bin/sh
case "$1" in
    -l) [ -f "$0.tab" ] || { echo "no crontab for fixture" >&2; exit 1; }; cat "$0.tab" ;;
    -) cat > "$0.tab" ;;
    *) exit 64 ;;
esac
EOS
chmod +x "$w/crontab"
arm() {
    TMP_REAP_CADENCE_CRONTAB="$w/crontab" TMP_REAP_CADENCE_LOG="$w/reap.log" TMP_REAP_CADENCE_LOCK="$w/reap.lock" \
        bash scripts/luna/tmp-reap-cadence.sh arm > "$w/arm.out" 2>&1 || { cat "$w/arm.out"; fail "arm ended with an error"; }
}
rows() { grep -c '# HIMMEL-TmpReap$' "$w/crontab.tab"; }

arm
[ "$(rows)" = 1 ] || fail "the first arm did not install one row"
row="$(grep '# HIMMEL-TmpReap$' "$w/crontab.tab")"
printf '%s\n%s\n' "$row" "$row" > "$w/crontab.tab"
arm
echo "scratch cleanup rows after arming over a doubled row: $(rows)"
[ "$(rows)" = 1 ] || fail "the doubled row was left in place"

events() {
    printf '{"workers":[{"label":"N1","doc":"%s","t3_kind":"%s"}]}\n' "$w/doc.md" "$1" > "$w/fleet.json"
    python3 -I scripts/handover/chief-kit/pending-events.py "$w/fleet.json" "$w/inbox" '' > "$w/events" || fail "pending-events.py ended with an error"
    cut -d ' ' -f1-3 "$w/events"
}
printf '%s\n' '- READY #1 h1' '- MERGED #1' > "$w/doc.md"
asked="$(events ask)" || fail "the ask reading failed"
after="$(events task)" || fail "the task reading failed"
echo "events while an ask: [$asked], after it became a task: [$after]"
[ -z "$asked$after" ] || fail "the old cleanup line woke the chief"
echo "EVIDENCE-CLAIM holds"
