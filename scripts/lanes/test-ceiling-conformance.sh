#!/usr/bin/env bash
# scripts/lanes/test-ceiling-conformance.sh - Hermetic tests for
# the live --autocompact-ceiling scan: PATH-stubbed pgrep, no real process
# table read.
#
# The primary-path scenarios below drive claude_sessions() via a
# fake /proc root (CLAUDE_SESSIONS_PROC) with real NUL-separated
# <pid>/cmdline files, not a flattened `pgrep -af` line -- this is what makes
# scenario (h) below a real regression test for the argv-boundary spoof
# (a pgrep -af-only stub cannot tell "free-text -p value" from "a real -n/
# --autocompact flag" in the first place). Scenario (i) is the no-/proc
# fallback regression test; #1335 reshaped its stubs to the real BSD
# binaries (`pgrep -x` bare pids + `ps -o pid=,args=`), since the old
# GNU-only `pgrep -af` stub masked the macOS bug it was supposed to catch.
#
# PLATFORM GUARD: the SUT is Linux-only (pgrep).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/ceiling-conformance.sh"
W="$(mktemp -d "${TMPDIR:-/tmp}/ceiling-test.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
contains() {
    case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in '$2')" ;; esac
}

mkdir -p "$W/bin" "$W/proc"

mkcmdline() {
    local pid="$1"; shift
    mkdir -p "$W/proc/$pid"
    printf '%s\0' "$@" > "$W/proc/$pid/cmdline"
}

pgrep_x_stub() {
    {
        printf '#!/usr/bin/env bash\n'
        # shellcheck disable=SC2016  # single quotes are deliberate: $1 must
        printf 'if [ "$1" = "-x" ]; then printf "%%s\\n" %s; exit 0; fi\n' "$*"
        printf 'exit 1\n'
    } > "$W/bin/pgrep"
    chmod +x "$W/bin/pgrep"
}

mkdir -p "$W/hroot"
run_primary() { HANDOVER_DIR="$W/hroot" CLAUDE_SESSIONS_PROC="$W/proc" PATH="$W/bin:$PATH" bash "$SUT"; }

mkcmdline 101 claude --model claude-sonnet-5 --autocompact 200000 -n ACME-111-legN61-2026-09-13 work
mkcmdline 102 claude --model claude-sonnet-5 --autocompact 200000 -n ACME-222-legN62-2026-09-13 work
mkcmdline 103 claude --model claude-fable-5-1 --autocompact auto -n HIMMEL-nextleg-2026-09-13A-chief work
pgrep_x_stub 101 102 103
out_a="$(run_primary)"; rc_a=$?
if [ "$rc_a" -eq 0 ]; then pass 'two pinned workers + one chief exits 0'; else fail "exits 0 (rc=$rc_a)"; fi
contains 'two pinned workers + one chief -> ceiling=ok' "$out_a" 'ceiling=ok'
contains 'per-session line for a pinned worker' "$out_a" 'ACME-111-legN61-2026-09-13 200000'
contains 'per-session line for the chief' "$out_a" 'HIMMEL-nextleg-2026-09-13A-chief auto'

mkcmdline 140 claude --model claude-sonnet-5 --autocompact 200000 -n ACME-334-legN64-2026-09-13-worker work
pgrep_x_stub 140
contains 'an A/B control arm worker at 200000 is ok' "$(run_primary)" 'ceiling=ok'

mkcmdline 104 claude --model claude-sonnet-5 --autocompact 850000 -n ACME-333-legN63-2026-09-13-worker work
pgrep_x_stub 104
out_b="$(run_primary)"
contains 'a worker with a size above the ceiling is DRIFT' "$out_b" 'ceiling=DRIFT:ACME-333-legN63-2026-09-13-worker'

mkcmdline 105 claude --model claude-sonnet-5 -n ACME-444-legN64-2026-09-13 work
pgrep_x_stub 105
out_c="$(run_primary)"
contains 'a worker with no --autocompact at all is DRIFT' "$out_c" 'ceiling=DRIFT:ACME-444-legN64-2026-09-13'
contains 'a worker with no --autocompact prints unset' "$out_c" 'ACME-444-legN64-2026-09-13 unset'

mkcmdline 106 claude --autocompact auto -n foo work
pgrep_x_stub 106
out_d="$(run_primary)"
contains 'a non-worker non-chief name with auto is ok' "$out_d" 'ceiling=ok'

mkcmdline 107 claude --model claude-fable-5-1 --autocompact auto -n HIMMEL-nextleg-2026-09-13B-chief work
pgrep_x_stub 107
out_e="$(run_primary)"
contains 'the chief row alone is ok' "$out_e" 'ceiling=ok'

mkcmdline 107 claude --model claude-fable-5-1 --autocompact auto -n HIMMEL-nextleg-2026-10-25A-roadmap-chief work
pgrep_x_stub 107
out_e2="$(run_primary)"
contains 'the chief row alone is ok' "$out_e2" 'ceiling=ok'
mkcmdline 107 claude --model claude-fable-5-1 --autocompact auto -n HIMMEL-nextleg-2026-09-13B-chief work

cat > "$W/bin/pgrep" <<'STUB'
#!/usr/bin/env bash
exit 3
STUB
chmod +x "$W/bin/pgrep"
out_f="$(run_primary)"; rc_f=$?
if [ "$rc_f" -eq 0 ]; then pass 'a pgrep scan failure still exits 0'; else fail "exits 0 (rc=$rc_f)"; fi
contains 'a pgrep scan failure (not "no processes") reports ceiling=?' "$out_f" 'ceiling=?'

cat > "$W/bin/pgrep" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
chmod +x "$W/bin/pgrep"
out_g="$(run_primary)"
contains 'pgrep rc=1 (no processes matched) still reports ceiling=ok' "$out_g" 'ceiling=ok'

mkcmdline 108 claude --model claude-sonnet-5 --autocompact 850000 -n ACME-555-legN70-2026-09-13-worker \
    -p 'notes: use --autocompact 200000 here' work
pgrep_x_stub 108
out_h="$(run_primary)"
contains 'a spoofed --autocompact in free-text argv does not override the real value' "$out_h" 'ACME-555-legN70-2026-09-13-worker 850000'
contains 'the spoofed worker still reports its real DRIFT' "$out_h" 'ceiling=DRIFT:ACME-555-legN70-2026-09-13-worker'

pgrep_x_stub 101 102 103
cat > "$W/bin/ps" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "-ww -o pid=,args= -p "*)
    printf '%s\n' \
      '101 claude --model claude-sonnet-5 --autocompact 200000 -n ACME-111-legN61-2026-09-13 work' \
      '102 claude --model claude-sonnet-5 --autocompact 200000 -n ACME-222-legN62-2026-09-13 work' \
      '103 claude --model claude-fable-5-1 --autocompact auto -n HIMMEL-nextleg-2026-09-13A-chief work'
    ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$W/bin/ps"
out_i="$(CLAUDE_SESSIONS_PROC="$W/no-such-proc" PATH="$W/bin:$PATH" bash "$SUT")"
contains 'the /proc-absent fallback still reports ceiling=ok' "$out_i" 'ceiling=ok'
contains 'the /proc-absent fallback still prints a pinned worker line' "$out_i" 'ACME-111-legN61-2026-09-13 200000'

pgrep_x_stub 107 108
sess_out="$(CLAUDE_SESSIONS_PROC="$W/proc" PATH="$W/bin:$PATH" bash -c '
    . "'"$HERE"'/lib/claude-sessions.sh"
    claude_sessions
')"
sess_lines="$(printf '%s\n' "$sess_out" | grep -c .)"
if [ "$sess_lines" -eq 2 ]; then pass 'claude_sessions prints exactly two rows'; else fail "claude_sessions prints exactly two rows (got $sess_lines)"; fi
contains 'claude_sessions row for the pinned worker' "$sess_out" $'108\tACME-555-legN70-2026-09-13-worker\tclaude-sonnet-5\t850000'
contains 'claude_sessions row for the chief' "$sess_out" $'HIMMEL-nextleg-2026-09-13B-chief\tclaude-fable-5-1\tauto'

mkcmdline 109 claude --model claude-sonnet-5 --autocompact 850000 -n ACME-666-legN80-2026-09-13-worker \
    -p $'notes\n--autocompact\n200000' work
pgrep_x_stub 109
out_k="$(run_primary)"
contains 'an embedded newline in a -p value does not overwrite the real autocompact value' "$out_k" 'ACME-666-legN80-2026-09-13-worker 850000'
contains 'the embedded-newline worker still reports its real DRIFT' "$out_k" 'ceiling=DRIFT:ACME-666-legN80-2026-09-13-worker'

mkcmdline 110 claude --model claude-sonnet-5 --autocompact 850000 -n ACME-999-legN90-2026-09-13-worker \
    --append-system-prompt -n work
pgrep_x_stub 110
out_l="$(run_primary)"
contains 'a flag value that looks like -n does not hijack the following token as the real name' "$out_l" 'ACME-999-legN90-2026-09-13-worker 850000'
contains 'the hijack-attempt worker still reports its real DRIFT' "$out_l" 'ceiling=DRIFT:ACME-999-legN90-2026-09-13-worker'

mkcmdline 111 claude --model claude-sonnet-5 -p -n ACME-100-legN95-2026-09-13 --autocompact 200000
pgrep_x_stub 111
sess_out_m="$(CLAUDE_SESSIONS_PROC="$W/proc" PATH="$W/bin:$PATH" bash -c '
    . "'"$HERE"'/lib/claude-sessions.sh"
    claude_sessions
')"
contains 'a bare -p boolean flag does not swallow the following --model value' "$sess_out_m" $'111\tACME-100-legN95-2026-09-13\tclaude-sonnet-5\t200000'

mkcmdline 112 claude --model claude-sonnet-5 --autocompact 200000 -n $'ACME-300-legN97\t2026-09-13'
pgrep_x_stub 112
sess_out_n="$(CLAUDE_SESSIONS_PROC="$W/proc" PATH="$W/bin:$PATH" bash -c '
    . "'"$HERE"'/lib/claude-sessions.sh"
    claude_sessions
')"
nf_n="$(printf '%s' "$sess_out_n" | awk -F'\t' '{print NF; exit}')"
if [ "$nf_n" -eq 4 ]; then pass 'an embedded TAB in a name value does not widen the TSV row'; else fail "an embedded TAB in a name value does not widen the TSV row (NF=$nf_n)"; fi

mkcmdline 113 claude --model claude-sonnet-5 --autocompact 850000 -n ACME-200-legN99-2026-09-13-worker \
    --system-prompt -n work
pgrep_x_stub 113
out_o="$(run_primary)"
contains 'a --system-prompt value that looks like -n does not hijack the following token as the real name' "$out_o" 'ACME-200-legN99-2026-09-13-worker 850000'
contains 'the --system-prompt hijack-attempt worker still reports its real DRIFT' "$out_o" 'ceiling=DRIFT:ACME-200-legN99-2026-09-13-worker'

mkcmdline 120 claude --model claude-sonnet-5-5 --autocompact 850000 -n ACME-301-N1-2026-10-30-worker work
mkcmdline 121 claude --model claude-opus-5-5 --autocompact 450000 -n ACME-302-N2-2026-10-30-worker work
mkcmdline 122 claude --model claude-sonnet-4-6 --autocompact 450000 -n ACME-303-N3-2026-10-30-worker work
mkcmdline 123 claude --model claude-sonnet-5-5 --autocompact 300000 -n ACME-304-N4-2026-10-30-worker work
mkcmdline 130 claude --model claude-sonnet-5-5 --autocompact 400000 -n ACME-311-N11-2026-12-06-worker work
mkcmdline 131 claude --model claude-opus-5-5 --autocompact 400000 -n ACME-312-N12-2026-12-06-worker work
pgrep_x_stub 130 131
out_o1="$(run_primary)"
contains 'Sonnet 5 and Opus 5 workers at 400000 are ok' "$out_o1" 'ceiling=ok'
pgrep_x_stub 120
out_o2="$(run_primary)"
contains 'a claude-sonnet-5 worker at 850000 is DRIFT while the defaults are on' "$out_o2" 'ceiling=DRIFT:ACME-301-N1-2026-10-30-worker'
touch "$W/hroot/.context-defaults-off"
out_o2off="$(run_primary)"
contains 'a claude-sonnet-5 worker at 850000 stays DRIFT with the old off switch set' "$out_o2off" 'ceiling=DRIFT:ACME-301-N1-2026-10-30-worker'
pgrep_x_stub 130
out_o2off4="$(run_primary)"
contains 'a worker at 400000 stays ok with the off switch set' "$out_o2off4" 'ceiling=ok'
rm -f "$W/hroot/.context-defaults-off"
pgrep_x_stub 121 122 123
out_o3="$(run_primary)"
contains 'an Opus worker at 450000 is DRIFT' "$out_o3" 'ACME-302-N2-2026-10-30-worker'
contains 'a claude-sonnet-4 worker at 450000 is DRIFT' "$out_o3" 'ACME-303-N3-2026-10-30-worker'
contains 'a Sonnet 5 worker at 300000 is DRIFT' "$out_o3" 'ceiling=DRIFT:ACME-302-N2-2026-10-30-worker,ACME-303-N3-2026-10-30-worker,ACME-304-N4-2026-10-30-worker'

mkcmdline 124 claude --model claude-opus-5-5 --autocompact 850000 -n ACME-305-N5-2026-11-07-worker work
mkcmdline 125 claude --model claude-sonnet-5-5 --autocompact 800000 -n ACME-306-N6-2026-11-07-worker work
mkcmdline 126 claude --model claude-fable-5-1 --autocompact 850000 -n ACME-307-N7-2026-11-07-worker work
mkcmdline 127 claude --model claude-opus-4-8 --autocompact 850000 -n ACME-308-N8-2026-11-07-worker work
mkcmdline 128 claude --model claude-opus-5-5 --autocompact 700000 -n ACME-309-N9-2026-11-07-worker work
mkcmdline 129 claude --model claude-opus-5-5 --autocompact 800000 -n ACME-310-N10-2026-11-08-worker work
pgrep_x_stub 124
out_o4="$(run_primary)"
contains 'a claude-opus-5 worker at 850000 is DRIFT while the defaults are on' "$out_o4" 'ceiling=DRIFT:ACME-305-N5-2026-11-07-worker'
touch "$W/hroot/.context-defaults-off"
out_o4off="$(run_primary)"
contains 'a claude-opus-5 worker at 850000 stays DRIFT with the old off switch set' "$out_o4off" 'ceiling=DRIFT:ACME-305-N5-2026-11-07-worker'
pgrep_x_stub 125 126 127 128 129
out_o5="$(run_primary)"
contains 'Sonnet at 800000, Fable and an older Opus at 850000, and Opus at 700000 or the old 800000, are DRIFT even with the off switch set' "$out_o5" 'ceiling=DRIFT:ACME-306-N6-2026-11-07-worker,ACME-307-N7-2026-11-07-worker,ACME-308-N8-2026-11-07-worker,ACME-309-N9-2026-11-07-worker,ACME-310-N10-2026-11-08-worker'
rm -f "$W/hroot/.context-defaults-off"

pgrep_x_stub 108 999
out_p="$(run_primary)"; rc_p=$?
if [ "$rc_p" -eq 0 ]; then pass 'a vanished pid (no /proc dir) still exits 0'; else fail "exits 0 (rc=$rc_p)"; fi
case "$out_p" in
    *'999'*) fail 'a vanished pid prints no row for it' ;;
    *) pass 'a vanished pid prints no row for it' ;;
esac
case "$out_p" in
    *'scan-degraded'*) fail 'a vanished pid is not reported as scan-degraded' ;;
    *) pass 'a vanished pid is not reported as scan-degraded' ;;
esac

if [ "$(id -u)" = "0" ]; then
    printf 'SKIP - unreadable-cmdline case cannot be simulated as root (chmod 000 is still readable to root)\n'
else
    mkcmdline 114 claude --model claude-sonnet-5 --autocompact 200000 -n ACME-777-legN101-2026-09-13 work
    chmod 000 "$W/proc/114/cmdline"
    if [ -r "$W/proc/114/cmdline" ]; then
        printf 'SKIP - unreadable-cmdline case: chmod 000 did not remove read access here\n'
        chmod 700 "$W/proc/114/cmdline"
    else
        pgrep_x_stub 108 114
        out_q="$(run_primary)"; rc_q=$?
        if [ "$rc_q" -eq 0 ]; then pass 'a degraded scan still exits 0 (report, not a gate)'; else fail "exits 0 (rc=$rc_q)"; fi
        contains 'a scan-degraded pid is named' "$out_q" 'scan-degraded:114'
        contains 'a degraded scan reports ceiling=? not ok/DRIFT' "$out_q" 'ceiling=?'
        contains 'a degraded scan still prints the readable row' "$out_q" 'ACME-555-legN70-2026-09-13-worker 850000'
        chmod 700 "$W/proc/114/cmdline"
    fi
fi

mkdir -p "$W/proc/115/cmdline"
pgrep_x_stub 108 115
sess_out_r="$(CLAUDE_SESSIONS_PROC="$W/proc" PATH="$W/bin:$PATH" bash -c '
    . "'"$HERE"'/lib/claude-sessions.sh"
    claude_sessions
')"
sess_rc_r=$?
if [ "$sess_rc_r" -eq 3 ]; then pass 'a read-fails-after-precheck cmdline returns rc 3'; else fail "returns rc 3 (got $sess_rc_r)"; fi
contains 'a read-fails-after-precheck pid is reported unreadable, not a phantom row' "$sess_out_r" '# unreadable 115'
case "$sess_out_r" in
    *$'115\t'*) fail 'a read-fails-after-precheck pid does not print a data row' ;;
    *) pass 'a read-fails-after-precheck pid does not print a data row' ;;
esac
contains 'a read-fails-after-precheck scan still prints the other readable row' "$sess_out_r" $'108\tACME-555-legN70-2026-09-13-worker\tclaude-sonnet-5\t850000'
out_r="$(run_primary)"
contains 'ceiling-conformance.sh surfaces the read-fails pid as scan-degraded' "$out_r" 'scan-degraded:115'
contains 'ceiling-conformance.sh reports ceiling=? over a read-fails pid' "$out_r" 'ceiling=?'

mkdir -p "$W/proc/116"
: > "$W/proc/116/cmdline"
pgrep_x_stub 116
sess_out_s="$(CLAUDE_SESSIONS_PROC="$W/proc" PATH="$W/bin:$PATH" bash -c '
    . "'"$HERE"'/lib/claude-sessions.sh"
    claude_sessions
')"
sess_rc_s=$?
if [ "$sess_rc_s" -eq 0 ]; then pass 'a zero-token empty cmdline on a live pid returns rc 0'; else fail "returns rc 0 (got $sess_rc_s)"; fi
if [ -z "$sess_out_s" ]; then pass 'a zero-token empty cmdline on a live pid prints nothing'; else fail "prints nothing (got '$sess_out_s')"; fi
out_s="$(run_primary)"
contains 'ceiling-conformance.sh still reports ceiling=ok over a zero-token empty cmdline' "$out_s" 'ceiling=ok'
case "$out_s" in
    *'scan-degraded'*) fail 'a zero-token empty cmdline on a live pid is not reported as scan-degraded' ;;
    *) pass 'a zero-token empty cmdline on a live pid is not reported as scan-degraded' ;;
esac

mkcmdline 117 claude --model claude-sonnet-5 -n ACME-3009-legN251-2026-09-13 work
pgrep_x_stub 108 117
sess_out_t="$(CLAUDE_SESSIONS_PROC="$W/proc" CLAUDE_SESSIONS_READ_FAULT_AFTER=1 CLAUDE_SESSIONS_READ_FAULT_PID=117 PATH="$W/bin:$PATH" bash -c '
    . "'"$HERE"'/lib/claude-sessions.sh"
    claude_sessions
')"
sess_rc_t=$?
if [ "$sess_rc_t" -eq 3 ]; then pass 'a read that errors after consuming a token returns rc 3'; else fail "returns rc 3 (got $sess_rc_t)"; fi
contains 'a partial-read pid is reported unreadable, not a phantom/partial row' "$sess_out_t" '# unreadable 117'
case "$sess_out_t" in
    *$'117\t'*) fail 'a partial-read pid does not print a truncated data row' ;;
    *) pass 'a partial-read pid does not print a truncated data row' ;;
esac
contains 'a partial-read scan still prints the other readable row' "$sess_out_t" $'108\tACME-555-legN70-2026-09-13-worker\tclaude-sonnet-5\t850000'

pgrep_x_stub 108
sess_out_u="$(CLAUDE_SESSIONS_PROC="$W/proc" PATH="$W/bin:$PATH" bash -c '
    . "'"$HERE"'/lib/claude-sessions.sh"
    claude_sessions
')"
if [ "$sess_out_u" = $'108\tACME-555-legN70-2026-09-13-worker\tclaude-sonnet-5\t850000' ]; then
    pass 'the readable case row is byte-identical to the pre-fix format'
else
    fail "the readable case row is byte-identical to the pre-fix format (got '$sess_out_u')"
fi

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-ceiling-conformance.sh'
    exit 0
fi
printf 'FAIL - test-ceiling-conformance.sh (%s failure(s))\n' "$fails"
exit 1
