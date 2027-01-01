#!/usr/bin/env bash
# inbox-audit.sh — audit a chief inbox file against inbox-send.sh's sent-record ledger.
# PLATFORM GUARD: Linux-only (audits inbox-send.sh's sent-record ledger).
# Exit: 0 all lines matched, 1 unmatched lines, 2 usage or audit failure.
set -u

usage() {
    printf 'usage: inbox-audit.sh <inbox-file> <sent-log-dir>\n' >&2
    exit 2
}

if [ "$#" -eq 1 ]; then
    case "$1" in
        -h|--help)
            cat <<'EOF'
inbox-audit.sh — audit an inbox file against inbox-send.sh's sent-record ledger.

Usage:
  inbox-audit.sh <inbox-file> <sent-log-dir>
  inbox-audit.sh -h | --help

Reads <inbox-file> and ledger files at <sent-log-dir>/inbox-sent.log and
<sent-log-dir>/<sender>/inbox-sent.log without writing to disk. Every
non-blank line (including a final line without a trailing newline) must match
the sha256 in field 4 of a ledger row whose field 5 equals the inbox basename
without .md. Lines older than the ledger (for example after a reboot clears
the runtime directory) report as unmatched.

Output:
  AUDIT ok                   every non-blank line matched
  AUDIT UNMATCHED <line>     one line per unmatched inbox line

Exit codes:
  0  every non-blank line matched
  1  one or more lines unmatched
  2  usage, help, missing or unreadable inbox, missing folder, or
     sha256sum/grep failure
An unreadable ledger file is skipped without a word; inbox lines recorded only
there count as unmatched.
EOF
            exit 2 ;;
    esac
fi

[ "$#" -eq 2 ] || usage
inbox="$1"
sent_dir="$2"

[ -f "$inbox" ] || { printf 'inbox-audit: no such inbox file: %s\n' "$inbox" >&2; exit 2; }
[ -d "$sent_dir" ] || { printf 'inbox-audit: no such sent-log dir: %s\n' "$sent_dir" >&2; exit 2; }

to="${inbox##*/}"
to="${to%.md}"
ledger_shas="$(cat "$sent_dir"/inbox-sent.log "$sent_dir"/*/inbox-sent.log 2>/dev/null \
    | INBOX_LEDGER_TO="$to" awk '$5 == ENVIRON["INBOX_LEDGER_TO"] { print $4 }')"

unmatched=0
read_failed=0
while IFS= read -r line || [ -n "$line" ]; do
    [ -n "${line//[[:space:]]/}" ] || continue
    if ! sha="$(printf '%s' "$line" | sha256sum)"; then
        printf 'inbox-audit: cannot hash line, aborting: %s\n' "$line" >&2
        exit 2
    fi
    sha="${sha%% *}"
    printf '%s\n' "$ledger_shas" | grep -qxF "$sha"
    match_rc=$?
    if [ "$match_rc" -gt 1 ]; then
        printf 'inbox-audit: cannot match line, aborting: %s\n' "$line" >&2
        exit 2
    fi
    if [ "$match_rc" -eq 1 ]; then
        printf 'AUDIT UNMATCHED %s\n' "$line"
        unmatched=1
    fi
done < "$inbox" || read_failed=1

if [ "$read_failed" -eq 1 ]; then
    printf 'inbox-audit: cannot read %s\n' "$inbox" >&2
    exit 2
fi

if [ "$unmatched" -eq 0 ]; then
    printf 'AUDIT ok\n'
    exit 0
fi
exit 1
