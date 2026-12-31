#!/usr/bin/env bash
# ack-denial.sh — Acknowledge a paged classifier denial so
# the worker it parked can be re-dispatched.
# Exit: 0  acked, already acked, or nothing to ack 1  the record dir or file could not be written 2  usage error, unusable label, or a doc that names no resume_cwd
set -u
case "${1:-}" in
-h|--help)
  cat <<'EOF'
ack-denial.sh: acknowledge a paged classifier denial so the parked worker can be re-dispatched.
Usage: ack-denial.sh <worker-label-or-handover-doc>
The record is written in HIMMEL_DENIAL_ACK_DIR (default ~/.himmel/state/denial-acks).
A newer page needs a fresh ack; acking a worker that was never paged does nothing.
Exit: 0 acked, already acked or nothing to ack; 1 record not writable; 2 usage or unusable label.
EOF
  exit 0 ;;
esac

HERE="$(cd "$(dirname "$0")" && pwd)"
LIB="$HERE/denial-ack-lib.sh"
# shellcheck source=scripts/handover/chief-kit/denial-ack-lib.sh
if ! { [ -r "$LIB" ] && . "$LIB"; } 2>/dev/null; then
    echo "ack-denial: cannot read $LIB" >&2
    exit 1
fi

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
    echo "usage: ack-denial.sh <worker-label-or-handover-doc>" >&2
    exit 2
fi

arg="$1"
if [ -f "$arg" ]; then
    label="$(denial_doc_label "$arg")" || {
        echo "ack-denial: $arg has no resume_cwd in its frontmatter; pass the worker label instead" >&2
        exit 2
    }
else
    label="$arg"
fi
key="$(denial_key "$label")" || { echo "ack-denial: unusable worker label: $label" >&2; exit 2; }

dir="$(denial_ack_dir)"
page="$dir/$key.page"
if [ ! -r "$page" ]; then
    echo "ack-denial: nothing to ack for $key (no page on record)"
    exit 0
fi
class="$(denial_field "$page" class)"
count="$(denial_field "$page" count)"
pts="$(denial_field "$page" ts)"
case "$pts" in ''|*[!0-9]*) echo "ack-denial: nothing to ack for $key (unreadable page record)"; exit 0 ;; esac

ack="$dir/$key.ack"
if [ -r "$ack" ]; then
    ats="$(denial_field "$ack" ts)"
    case "$ats" in ''|*[!0-9]*) ats=0 ;; esac
    if [ "$ats" -ge "$pts" ]; then
        echo "ack-denial: $key already acked ($class x$count paged at $pts, acked at $ats)"
        exit 0
    fi
fi

denial_record_write "$ack" "$key" "${count:-0}" "${class:-unknown}" "$(date +%s)" || {
    echo "ack-denial: cannot write $ack" >&2
    exit 1
}
echo "ack-denial: acked $key ($class x$count)"
