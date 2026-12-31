#!/usr/bin/env bash
# usage: version-approval-alert.sh <key> <version> <decision> <open> <words-file>
# Exit: 0 queued, 1 no chat id, unreadable words or failing sender, 2 bad arguments, 77 the sender refused.
set -u
case "${1:-}" in
-h|--help)
  cat <<'EOF'
version-approval-alert.sh: tell the operator about a version approval, leading with their words.
Usage: version-approval-alert.sh <key> <version> <decision> <open> <words-file>
<words-file> holds only the operator's words; past 500 characters they are cut and the line says so.
Exit: 0 queued in the bridge outbox (not proof the phone got it); 1 no operator chat id,
unreadable file or failing sender; 2 bad arguments; 77 the sender refused (test guard).
EOF
  exit 2 ;;
esac
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
export LC_ALL=C.UTF-8

[ "$#" -eq 5 ] || { echo "usage: version-approval-alert.sh <key> <version> <decision> <open> <words-file>" >&2; exit 2; }
key="$1" version="$2" decision="$3" open="$4" words_file="$5"

words="$(cat -- "$words_file" 2>/dev/null)" || { echo "version-approval-alert: cannot read the words file $words_file; nothing sent" >&2; exit 1; }  # swallow-ok: a failed read exits 1 here and sends nothing
max=500
if [ "${#words}" -gt "$max" ]; then
    words="${words:0:$max} [${#words} characters, $(( ${#words} - max )) left out]"
fi

# shellcheck source=scripts/lib/merge-block-alert.sh
. "$REPO/scripts/lib/merge-block-alert.sh" || { echo "version-approval-alert: cannot load the sender library; nothing sent" >&2; exit 1; }

chat="$(_mba_operator_chat)" || chat=""
[ -n "$chat" ] || { echo "version-approval-alert: no operator chat id in ${TELEGRAM_ACCESS_PATH:-$HOME/.claude/channels/telegram/access.json}; nothing sent" >&2; exit 1; }

text="\"$words\" — out-of-version approval for $key (in $version), decision $decision, for 14 days; $open approvals open."
_mba_send "$chat" "$text" version-approval </dev/null || { echo "version-approval-alert: the sender failed; nothing sent" >&2; exit 1; }
[ "${_MBA_REFUSED:-0}" != 1 ] || { echo "version-approval-alert: the send was refused; nothing sent" >&2; exit 77; }
exit 0
