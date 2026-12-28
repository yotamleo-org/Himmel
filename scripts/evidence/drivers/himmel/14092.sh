#!/usr/bin/env bash
# evidence: Arming scratch cleanup leaves one scheduled row, and a question that becomes a task stays quiet about cleanup it already handled.
# verify: fix
# not-shown: the real crontab (https://man7.org/linux/man-pages/man5/crontab.5.html), a live chief, and the other repairs of this change, which their own suites cover
# mutate: scripts/handover/chief-kit/pending-events.py::handled.add(item)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() {
    local log="${2:-${w:-}/err}"
    echo "setup: $1"
    if [ -n "${w:-}" ] && [ -s "$log" ]; then
        case "$log" in "$w"/*) ;; *) exit 2 ;; esac
        tail -n 5 "$log" | awk -v root="$w" '
            tolower($0) ~ /authorization|bearer|password|secret|token|api[-_]?key/ { print "<redacted>"; next }
            {
                while ((p = index($0, root))) $0 = substr($0, 1, p-1) "<scratch>" substr($0, p+length(root))
                for (i = 1; i <= NF; i++) {
                    if (index($i, "<scratch>")) $i = "<scratch>"
                    else if (length($i) > 22 || ($i !~ /^[a-zA-Z.,:()_-]+$/ && $i !~ /^[0-9][0-9]?[0-9]?$/)) $i = "<redacted>"
                }
                print
            }'
    fi
    exit 2
}

[ -n "${TMPDIR:-}" ] || setup 'missing scratch root'
w="$(mktemp -d "${TMPDIR:?}/ev-14092.XXXXXX" 2>/dev/null)" || setup 'cannot make scratch folder' # prim-ok: the recorder supplies a private scratch root
trap 'rm -rf "$w"' EXIT
exec 2>"$w/err" || setup 'cannot capture diagnostics'
cd "${EVIDENCE_REPO:-.}" || setup 'no checkout'
export HOME="$w/user" HIMMEL_TMP_ROOT="$w" HIMMEL_PROVENANCE_DIR="$w/prov" CADENCE_ALERT_SEND_CMD=true
mkdir -p "$HOME" || setup 'cannot make fixture directory'

cat > "$w/crontab" <<'EOS' || setup 'cannot write fixture crontab'
#!/bin/sh
case "$1" in
    -l) [ -f "$0.tab" ] || { echo "no crontab for fixture" >&2; exit 1; }; cat "$0.tab" ;;
    -) cat > "$0.tab" ;;
    *) exit 64 ;;
esac
EOS
chmod +x "$w/crontab" || setup 'cannot enable fixture crontab'
arm() {
    TMP_REAP_CADENCE_CRONTAB="$w/crontab" TMP_REAP_CADENCE_LOG="$w/reap.log" TMP_REAP_CADENCE_LOCK="$w/reap.lock" \
        bash scripts/luna/tmp-reap-cadence.sh arm > "$w/arm.out" 2>&1 || setup 'cannot arm cleanup' "$w/arm.out"
    awk '!/^[[:space:]]*#/ && /# HIMMEL-TmpReap$/' "$w/crontab.tab" > "$w/active" || setup 'cannot read crontab'
    count="$(awk 'END { print NR }' "$w/active")" || setup 'cannot count active rows'
}

arm
[ "$count" = 1 ] || fail "expected one active cleanup row after arming"
IFS= read -r row < "$w/active" || setup 'cannot read active row'
printf '%s\n%s\n' "$row" "$row" > "$w/crontab.tab" || setup 'cannot duplicate row'
arm
echo "scratch cleanup rows after arming over a doubled row: $count"
[ "$count" = 1 ] || fail "expected one active cleanup row after rearming"

events() {
    printf '{"workers":[{"label":"N1","doc":"%s","t3_kind":"%s"}]}\n' "$w/doc.md" "$1" > "$w/fleet.json" || setup 'cannot write fleet'
    python3 -I scripts/handover/chief-kit/pending-events.py "$w/fleet.json" "$w/inbox" '' > "$w/events" 2>"$w/err" || setup 'cannot read events'
    [ ! -s "$w/err" ] || setup 'event reader reported an error'
}
printf '%s\n' '- READY #1 h1' '- MERGED #1' > "$w/doc.md" || setup 'cannot write worker record'
events ask
[ ! -s "$w/events" ] || setup 'unexpected question event'
events task
if [ -s "$w/events" ]; then
    grep -q '^N1 MERGED 2 ' "$w/events" || setup 'unexpected task event'
    fail "the old cleanup line woke the chief"
fi
echo "question to task: no repeated cleanup"
echo "EVIDENCE-CLAIM holds"
