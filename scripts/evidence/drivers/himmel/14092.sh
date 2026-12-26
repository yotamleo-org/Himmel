#!/usr/bin/env bash
# evidence: Arming scratch cleanup leaves one scheduled row, and a question that becomes a task stays quiet about cleanup it already handled.
# verify: fix
# not-shown: the real crontab (https://man7.org/linux/man-pages/man5/crontab.5.html), a live chief, and the other repairs of this change, which their own suites cover
# mutate: scripts/handover/chief-kit/pending-events.py::handled.add(item)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || exit 2
w="$(mktemp -d "${TMPDIR:?}/ev-14092.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/user" HIMMEL_TMP_ROOT="$w" HIMMEL_PROVENANCE_DIR="$w/prov" CADENCE_ALERT_SEND_CMD=true
mkdir -p "$HOME" || exit 2

cat > "$w/crontab" <<'EOS' || exit 2
#!/bin/sh
case "$1" in
    -l) [ -f "$0.tab" ] || { echo "no crontab for fixture" >&2; exit 1; }; cat "$0.tab" ;;
    -) cat > "$0.tab" ;;
    *) exit 64 ;;
esac
EOS
chmod +x "$w/crontab" || exit 2
arm() {
    TMP_REAP_CADENCE_CRONTAB="$w/crontab" TMP_REAP_CADENCE_LOG="$w/reap.log" TMP_REAP_CADENCE_LOCK="$w/reap.lock" \
        bash scripts/luna/tmp-reap-cadence.sh arm > "$w/arm.out" 2>&1 || { echo "arm ended with an error" >&2; exit 2; }
}
rows() { grep -c '# HIMMEL-TmpReap$' "$w/crontab.tab"; }

arm
[ "$(rows)" = 1 ] || exit 2
row="$(grep '# HIMMEL-TmpReap$' "$w/crontab.tab")" || exit 2
printf '%s\n%s\n' "$row" "$row" > "$w/crontab.tab" || exit 2
arm
count="$(rows)" || exit 2
echo "scratch cleanup rows after arming over a doubled row: $count"
[ "$count" = 1 ] || fail "the doubled row was left in place"

events() {
    printf '{"workers":[{"label":"N1","doc":"%s","t3_kind":"%s"}]}\n' "$w/doc.md" "$1" > "$w/fleet.json" || exit 2
    python3 -I scripts/handover/chief-kit/pending-events.py "$w/fleet.json" "$w/inbox" '' > "$w/events" 2>"$w/err" || exit 2
    [ ! -s "$w/err" ] || exit 2
}
printf '%s\n' '- READY #1 h1' '- MERGED #1' > "$w/doc.md" || exit 2
events ask
[ ! -s "$w/events" ] || exit 2
events task
if [ -s "$w/events" ]; then
    grep -q '^N1 MERGED 2 ' "$w/events" || exit 2
    fail "the old cleanup line woke the chief"
fi
echo "question to task: no repeated cleanup"
echo "EVIDENCE-CLAIM holds"
