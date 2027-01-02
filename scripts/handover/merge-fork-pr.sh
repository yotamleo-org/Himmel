#!/usr/bin/env bash
# scripts/handover/merge-fork-pr.sh - the chief's one way to merge a PR on a
# himmel adapter (a fork we own, scripts/guardrails/himmel-adapters.json).
# Platform guard: POSIX bash 3.2+, same as go.sh.
# Exit: 0 merged, 1 go-gate, 2 usage, 3 worker or relay, 6 repo not allowed, 7 PR state or merge, 8 no reader and judge lines, or a NO-GO at the head.
set -u
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/../cr/anchor-handoff.sh" || exit 2
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "merge-fork-pr.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/handover/merge-fork-pr.sh || exit 96
unset _GHR_LOAD_DOTENV GH_READ_REFUSED_FILE GH_READ_OFF GH_READ_TIMEOUT GH_READ_NO_MAIN_FALLBACK GH_READ_QUIET

usage() { echo "usage: merge-fork-pr.sh [--jira-transition] --lines <file> <owner/repo> <pr-number> <full-40-hex-head-sha>" >&2; }
case "${1:-}" in
-h|--help)
  cat <<'EOF'
merge-fork-pr.sh: SQUASH-MERGE a PR on a himmel adapter (a fork we own) after its reader and its judge. Chief only.
Usage: merge-fork-pr.sh [--jira-transition] --lines <file> <owner/repo> <pr-number> <full-40-hex-head-sha>
The chief writes <file> after the reader and the judge both answered "none" at that head, three lines:
  <owner/repo> <pr-number> <full-40-hex-head-sha>
  reader <model>: none
  judge <model>: none
--jira-transition tries to move the first [KEY] of the PR title to Done after the merge; the exit
stays 0 when it cannot.
Exit: 0 merged; 1 go-gate.sh unavailable; 2 usage; 3 chief worker or relay;
6 repo not an allowlisted adapter; 7 PR not open, clean and resolved at that head, or the
merge failed; 8 the lines are missing, say something else, or name another head, or a judge's NO-GO stands at it.
EOF
  exit 2 ;;
esac

JIRA_TRANSITION=0
if [ "${1:-}" = "--jira-transition" ]; then JIRA_TRANSITION=1; shift; fi
if [ "$#" -ne 5 ] || [ "$1" != "--lines" ] || [ ! -f "$2" ] || [ ! -r "$2" ]; then usage; exit 2; fi
LINES_FILE="$2"; shift 2
NWO="$1"; PR="$2"; SHA="$3"
case "$NWO" in
    */*/*|/*|*/|*[!A-Za-z0-9._/-]*|'') usage; echo "merge-fork-pr: '$NWO' is not an owner/name" >&2; exit 2 ;;
    */*) ;;
    *) usage; echo "merge-fork-pr: '$NWO' is not an owner/name" >&2; exit 2 ;;
esac
case "$PR" in
    ''|0*|*[!0123456789]*) usage; echo "merge-fork-pr: pr-number must be digits without a leading zero (got '$PR')" >&2; exit 2 ;;
esac
case "$SHA" in
    *[!0123456789abcdef]*) usage; echo "merge-fork-pr: head sha must be the full 40-char lowercase hex sha (got '$SHA')" >&2; exit 2 ;;
esac
[ "${#SHA}" -eq 40 ] || { usage; echo "merge-fork-pr: head sha must be the full 40-char lowercase hex sha (got '$SHA')" >&2; exit 2; }

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib/go-gate.sh
# shellcheck disable=SC1091
if ! . "$HERE/../lib/go-gate.sh" 2>/dev/null || ! declare -F chief_worker >/dev/null 2>&1 \
        || ! declare -F go_adapter_entry >/dev/null 2>&1 || ! declare -F go_fork_ready >/dev/null 2>&1 \
        || ! declare -F go_resolve_root >/dev/null 2>&1 || ! declare -F go_verdict_scope >/dev/null 2>&1 \
        || ! declare -F go_nogo_records >/dev/null 2>&1; then
    echo "merge-fork-pr: cannot load scripts/lib/go-gate.sh - refusing" >&2
    exit 1
fi
if chief_worker; then
    echo "merge-fork-pr: refusing - this is a chief-spawned worker (HIMMEL_CONSOLE_LEG is set); only the chief merges a fork PR. Send READY to your chief." >&2
    exit 3
fi
case "$(printf '%s' "${HIMMEL_CONSOLE_RELAY:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
    ''|0|false|off|no) ;;
    *)
        echo "merge-fork-pr: refusing - this is a chief relay (HIMMEL_CONSOLE_RELAY is set); only the chief merges a fork PR." >&2
        exit 3 ;;
esac

ANCHOR="$(cd "$HERE/../.." && pwd)"

GH_READ_BIN="$HERE/../lib/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
if ! HBRANCH=$(GH="$GH_READ_BIN" go_adapter_entry "$ANCHOR" "$NWO"); then
    echo "merge-fork-pr: refusing $NWO PR #$PR - $HBRANCH" >&2
    exit 6
fi
LC_ALL=C awk -v top="$NWO $PR $SHA" '
    NR == 1 { ok = ($0 == top); next }
    NR == 2 { r = ($0 ~ /^reader [a-z0-9][a-z0-9.-]*: none$/); next }
    NR == 3 { j = ($0 ~ /^judge [a-z0-9][a-z0-9.-]*: none$/); next }
    { ok = 0 }
    END { exit !(ok && r && j) }
' < "$LINES_FILE" || {
    echo "merge-fork-pr: refusing $NWO PR #$PR at $SHA - $LINES_FILE must hold exactly three lines, written by the chief after both answered at this head: '$NWO $PR $SHA', 'reader <model>: none', 'judge <model>: none'. Nothing merged." >&2
    exit 8
}
# shellcheck source=scripts/lib/handover-path.sh
# shellcheck disable=SC1091
if ! . "$HERE/../lib/handover-path.sh" || ! ROOT=$(go_resolve_root "$ANCHOR") || [ -z "$ROOT" ] || ! SCOPE=$(go_verdict_scope "$ANCHOR" "$NWO"); then
    echo "merge-fork-pr: refusing $NWO PR #$PR at $SHA - the folder of the judges' records is not known, so a NO-GO there cannot be ruled out. Nothing merged." >&2
    exit 8
fi
RECORDS="$ROOT/$SCOPE/verdicts"
NEAR="$RECORDS"
until [ -e "$NEAR" ]; do NEAR=$(dirname "$NEAR"); done
if ! ls "$NEAR/." >/dev/null; then
    echo "merge-fork-pr: refusing $NWO PR #$PR at $SHA - $NEAR cannot be listed, so a NO-GO there cannot be ruled out. Nothing merged." >&2
    exit 8
fi
for Q in "$RECORDS"/*/; do
    [ -d "$Q" ] || continue
    if ! NOGO=$(go_nogo_records "${Q%/}" "$PR"); then
        echo "merge-fork-pr: refusing $NWO PR #$PR at $SHA - $NOGO. Nothing merged." >&2
        exit 8
    fi
    case "$NOGO" in *" $SHA"*)
        echo "merge-fork-pr: refusing $NWO PR #$PR at $SHA - a judge's NO-GO stands at this head (${Q%/}). Nothing merged." >&2
        exit 8 ;;
    esac
done

VIEW=$("$GH_READ_BIN" pr view "$PR" --repo "$NWO" --json state,headRefOid,baseRefName 2>/dev/null) || VIEW=""
LIVE=$(printf '%s' "$VIEW" | jq -r '"\(.state)|\(.headRefOid)|\(.baseRefName)"' 2>/dev/null) || LIVE=""
if [ "$LIVE" != "OPEN|$SHA|$HBRANCH" ]; then
    echo "merge-fork-pr: refusing $NWO PR #$PR - it must be OPEN at $SHA on $HBRANCH (state|head|base read: '$LIVE'); a push after the reviews needs new ones. Nothing merged." >&2
    exit 7
fi
if ! REASON=$(go_fork_ready "$NWO" "$PR"); then  # gh-main-ok: permission-dependent answer
    echo "merge-fork-pr: refusing $NWO PR #$PR - $REASON Nothing merged." >&2
    exit 7
fi

echo "merge-fork-pr: evidence checked just now for $NWO PR #$PR:"
echo "merge-fork-pr:   repo: $NWO (allowlisted himmel adapter, base $HBRANCH)"
echo "merge-fork-pr:   head: $SHA (the live PR is OPEN at this head)"
sed -n '2,3s/^/merge-fork-pr:   /p' "$LINES_FILE"
echo "merge-fork-pr:   PR state: OPEN, CLEAN (every check settled), every review thread resolved"
echo "merge-fork-pr: reader and judge answered none for $NWO PR #$PR at $SHA - merging with gh pr merge --squash --match-head-commit"
if ! gh pr merge "$PR" --repo "$NWO" --squash --match-head-commit "$SHA"; then
    echo "merge-fork-pr: gh pr merge failed for $NWO PR #$PR at $SHA" >&2
    exit 7
fi
VIEW=$("$GH_READ_BIN" pr view "$PR" --repo "$NWO" --json state,baseRefName 2>/dev/null) || VIEW=""
DONE=$(printf '%s' "$VIEW" | jq -r '"\(.state)|\(.baseRefName)"' 2>/dev/null) || DONE=""
if [ "$DONE" != "MERGED|$HBRANCH" ]; then
    echo "merge-fork-pr: $NWO PR #$PR is not confirmed MERGED into $HBRANCH after gh pr merge (state|base read: '$DONE') - check the fork now" >&2
    exit 7
fi
echo "merge-fork-pr: merged $NWO PR #$PR at $SHA into $HBRANCH"

[ "$JIRA_TRANSITION" -eq 1 ] || exit 0
jira_result() { echo "merge-fork-pr: jira-transition=$*"; exit 0; }
jira() { ( cd "$ANCHOR" && node scripts/jira/dist/index.js "$@" ); }
# shellcheck source=scripts/lib/ticket-status.sh
# shellcheck disable=SC1091
if ! . "$HERE/../lib/ticket-status.sh" 2>/dev/null || ! declare -F ticket_key_from_title >/dev/null 2>&1; then
    jira_result "skip=no-ticket-lib"
fi
TITLE=$("$GH_READ_BIN" pr view "$PR" --repo "$NWO" --json title 2>/dev/null | jq -r '.title // empty' 2>/dev/null) || TITLE=""  # swallow-ok: an unread title is skip=no-title, after the merge landed
[ -n "$TITLE" ] || jira_result "skip=no-title"
KEY=$(ticket_key_from_title "$TITLE") || KEY=""
[ -n "$KEY" ] || jira_result "skip=no-ticket-tag"
TARGET=$(jq -r --arg p "${KEY%-*}" '.[$p].targetStatus // empty' "$ANCHOR/scripts/jira/reconcile-config.json" 2>/dev/null) || TARGET=""  # swallow-ok: an unread config is skip=no-project-config, after the merge landed
[ -n "$TARGET" ] || jira_result "skip=no-project-config key=$KEY project=${KEY%-*}"
[ -f "$ANCHOR/scripts/jira/dist/index.js" ] || jira_result "skip=no-jira-cli-build key=$KEY"
ITYPE=$(jira get "$KEY" --json 2>/dev/null | jq -r '.fields.issuetype.name // empty' 2>/dev/null) || ITYPE=""  # swallow-ok: an unread type is skip=cannot-verify-type, never a transition
case "$ITYPE" in
    Epic) jira_result "skip=never-touch-type key=$KEY type=$ITYPE" ;;
    "") jira_result "skip=cannot-verify-type key=$KEY" ;;
esac
CFILE=$(mktemp "${TMPDIR:-/tmp}/merge-fork-pr-jira-comment.XXXXXX") || jira_result "skip=no-tmpfile key=$KEY"
printf 'PR #%s (%s) merged @ %s. scripts/handover/merge-fork-pr.sh is attempting to auto-transition this ticket to '"'"'%s'"'"'.\n' \
    "$PR" "$NWO" "$SHA" "$TARGET" > "$CFILE"
CRC=0; jira comment "$KEY" --comment-file "$CFILE" >/dev/null 2>&1 || CRC=$?
rm -f "$CFILE"
[ "$CRC" -eq 0 ] || jira_result "skip=comment-failed key=$KEY rc=$CRC"
TRC=0; TOUT=$(jira transition "$KEY" "$TARGET" 2>&1) || TRC=$?
if [ "$TRC" -eq 0 ] || [ "$TRC" -eq 3 ]; then
    jira_result "ok key=$KEY status=$TARGET"
fi
jira_result "failed key=$KEY status=$TARGET rc=$TRC out=${TOUT//$'\n'/ }"
