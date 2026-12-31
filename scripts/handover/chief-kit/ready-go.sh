#!/usr/bin/env bash
# scripts/handover/chief-kit/ready-go.sh - the chief's whole mechanical READY
# turn in one call.
# Platform guard: POSIX bash 3.2+, no mapfile.
# Exit: 0 printed, 1 ledger bullet failed, 2 usage, 4 ready-check did not pass or evaluate, 5 trust check refused or could not run.
set -u
unset _GHR_LOAD_DOTENV GH_READ_REFUSED_FILE GH_READ_OFF GH_READ_TIMEOUT GH_READ_NO_MAIN_FALLBACK GH_READ_QUIET

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/git-clean.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/git-clean.sh"
git_env_scrub
ANCHOR="${READY_GO_ANCHOR:-$(cd "$HERE/../../.." && pwd)}"
usage() { echo "usage: ready-go.sh [--to <worker session> --token <nonce>] [--ledger <chief doc>] [--contract yes|no] <pr-number> <full-40-hex-head-sha>" >&2; exit 2; }
case "${1:-}" in
-h|--help)
  cat <<'EOF'
ready-go.sh: everything the chief needs to decide on a worker's READY, and the GO line to send.
Usage: ready-go.sh [--to <worker session> --token <nonce>] [--ledger <chief doc>] [--contract yes|no] <pr-number> <full-40-hex-head-sha>
It runs ready-check.sh and sends nothing and writes no GO. --contract is the brief's
"Completes ticket:" answer. --ledger appends one bullet to the chief doc, on a clean result only.
Exit: 0 the NEXT line was printed (the GO line only with --to and --token); 1 the ledger bullet failed; 2 usage;
4 ready-check did not pass or could not evaluate; 5 the trust check refused or could not run,
or a helper library did not load.
EOF
  exit 2 ;;
esac

TO=""; TOKEN=""; LEDGER=""; CONTRACT=""
while :; do
    case "${1:-}" in
        --contract)
            [ "$#" -ge 2 ] || usage
            [ -z "$CONTRACT" ] || { echo "ready-go: --contract given twice" >&2; exit 2; }
            case "$2" in yes|no) CONTRACT="$2" ;; *) echo "ready-go: --contract takes yes or no" >&2; exit 2 ;; esac
            shift 2 ;;
        --to) [ "$#" -ge 2 ] || usage; TO="$2"; shift 2 ;;
        --token) [ "$#" -ge 2 ] || usage; TOKEN="$2"; shift 2 ;;
        --ledger) [ "$#" -ge 2 ] || usage; LEDGER="$2"; shift 2 ;;
        *) break ;;
    esac
done
[ "$#" -eq 2 ] || usage
PR="$1"; SHA="$2"
case "$PR" in ''|0*|*[!0123456789]*) usage ;; esac
case "$SHA" in *[!0123456789abcdef]*) usage ;; esac
[ "${#SHA}" -eq 40 ] || usage
case "$TO$TOKEN" in *[!A-Za-z0-9._:-]*) echo "ready-go: --to and --token must be [A-Za-z0-9._:-]" >&2; exit 2 ;; esac
{ [ -z "$TO" ] && [ -z "$TOKEN" ]; } || { [ -n "$TO" ] && [ -n "$TOKEN" ]; } || usage
[ -z "$LEDGER" ] || [ -f "$LEDGER" ] || { echo "ready-go: --ledger doc not found: $LEDGER" >&2; exit 2; }

GH_READ_BIN="$HERE/../../lib/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
GH_BIN="${GH_CMD:-$GH_READ_BIN}"

rc=0
RC_ARGS="--require-contract"; CONTRACT_ARG=""
[ -z "$CONTRACT" ] || { RC_ARGS="$RC_ARGS --contract $CONTRACT"; CONTRACT_ARG=" --contract $CONTRACT"; }
# shellcheck disable=SC2086  # RC_ARGS is a fixed word list built above
READY_OUT=$(bash "$HERE/ready-check.sh" $RC_ARGS "$PR" "$SHA" 2>&1) || rc=$?
printf '%s\n' "$READY_OUT"
if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 2 ]; then
        echo "READY-GO: not evaluated (ready-check exit 2, the cause is above) - nothing was judged, no GO line; re-run when GitHub answers"
    else
        echo "READY-GO FAIL (ready-check exit $rc) - no GO line; the worker fixes what is named above"
    fi
    exit 4
fi
echo "READY-GO PASS"

TRUST_RC=0
# shellcheck source=scripts/lib/gate-repo-resolver.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/gate-repo-resolver.sh" || { echo "ready-go: cannot load scripts/lib/gate-repo-resolver.sh; nothing was judged" >&2; exit 5; }
GATE_DIR=$(gate_repo_dir ready-go "; nothing was judged" "; nothing was judged") || exit 5
RG_ERR=$(mktemp "${TMPDIR:-/tmp}/ready-go-err.XXXXXX" 2>/dev/null) || RG_ERR=/dev/null  # swallow-ok: no capture only loses the rate-limit wording
NWO=$(cd "$GATE_DIR" && "$GH_BIN" repo view --json nameWithOwner --jq .nameWithOwner 2>"$RG_ERR") || NWO=""
DEFAULT_BRANCH=$(cd "$GATE_DIR" && "$GH_BIN" repo view --json defaultBranchRef --jq '.defaultBranchRef.name // ""' 2>>"$RG_ERR") || DEFAULT_BRANCH=""
RG_ERR_TXT=$(cat "$RG_ERR" 2>/dev/null) || RG_ERR_TXT=""  # read-sink-ok: our own mktemp buffer; swallow-ok: an unreadable buffer only loses the rate-limit wording
[ "$RG_ERR" = /dev/null ] || rm -f "$RG_ERR"
TRUST_OUT=""
if [ -z "$NWO" ] || [ -z "$DEFAULT_BRANCH" ]; then
    if ( . "$HERE/../../lib/gh-quota.sh" 2>/dev/null && ghq_is_rate_limited "$RG_ERR_TXT" ); then  # swallow-ok: an unreadable lib reads as not a rate limit, which keeps the plain TRUST refusal below
        ( . "$HERE/../../lib/gh-quota.sh" 2>/dev/null && ghq_line main graphql ready-go.sh rate-limit ) || true
        echo "READY-GO: not evaluated - the repo read (gh repo view) was refused, so the trust check could not run; nothing was judged, no GO line"
        exit 5
    fi
    TRUST_RC=2; TRUST_OUT="repo cannot resolve the repo name or default branch (gh repo view failed)"
else
    unset -f trust_path_check 2>/dev/null || true
    # shellcheck source=scripts/lib/go-gate.sh
    # shellcheck disable=SC1091
    if . "$ANCHOR/scripts/lib/go-gate.sh" 2>/dev/null && declare -F trust_path_check >/dev/null 2>&1; then
        TRUST_OUT=$(GH_READ_QUIET=1 GH="$GH_BIN" trust_path_check "$NWO" "$PR" "$SHA" "$DEFAULT_BRANCH" "$ANCHOR") || TRUST_RC=$?
    else
        TRUST_RC=2; TRUST_OUT="go-lib cannot load trust_path_check from scripts/lib/go-gate.sh"
    fi
fi
if [ "$TRUST_RC" -ne 0 ]; then
    printf 'TRUST: refused %s\n' "${TRUST_OUT:-check trust_path_check exited $TRUST_RC with no reason}"
    echo "READY-GO: no GO line - the trust check refused (above); same refusal merge-on-green would give"
    exit 5
fi
printf 'TRUST: %s\n' "$TRUST_OUT"

TITLE=$(cd "$GATE_DIR" && "$GH_BIN" pr view "$PR" --json title --jq .title 2>/dev/null) || TITLE=""  # swallow-ok: an unreadable title prints TICKET: none
KEY=$(printf '%s' "$TITLE" | grep -oE '[A-Z][A-Z0-9]*-[0-9]+' | head -n 1)
if [ -z "$KEY" ]; then
    echo "TICKET: none (no key in the PR title)"
else
    if [ -n "${JIRA_CMD:-}" ]; then
        JOUT=$("$JIRA_CMD" get "$KEY" 2>&1) || JOUT=""
    else
        JCOMMON=$(git -C "$ANCHOR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || JCOMMON=""
        JANCHOR="$ANCHOR"; [ -z "$JCOMMON" ] || JANCHOR=$(dirname "$JCOMMON")
        JOUT=$(node "$JANCHOR/scripts/jira/dist/index.js" get "$KEY" 2>&1) || JOUT=""
    fi
    STATUS=$(printf '%s\n' "$JOUT" | head -n 1 | awk -F'\t' -v k="$KEY" '$1 == k { print $3 }')
    printf 'TICKET: %s %s\n' "$KEY" "${STATUS:-UNKNOWN}"
fi

IN_NEXT=$(printf '%s\n' "$READY_OUT" | sed -n 's/^ *INTERACTION-NEXT: //p' | head -n 1)
IN_WHY=$(printf '%s\n' "$READY_OUT" | sed -n 's/^\[[A-Z]*\] 19\. interaction[^:]*: //p' | head -n 1)
[ -z "$IN_NEXT" ] || printf 'ADVICE: interaction with main (%s) - no step before the merge; optional: %s\n' "${IN_WHY:-unknown}" "$IN_NEXT"

RPROOF=$(printf '%s\n' "$READY_OUT" | grep '^REFACTOR-PROOF:') || RPROOF=""
JUDGE_WHY=""
case "$TRUST_OUT" in
    "hit "*) JUDGE_WHY="trust-path hit (${TRUST_OUT#hit })" ;;
    *) [ "$RPROOF" = "REFACTOR-PROOF: no" ] || JUDGE_WHY="refactoring proof, or none could be ruled out" ;;
esac
case "$JUDGE_WHY" in
    ?*)
        printf 'NEXT: %s - no plain GO. Dispatch the opus judge; on its GO verdict for this head run: bash scripts/handover/chief-kit/go.sh --trust-reviewed <judge qid>%s %s %s\n' \
            "$JUDGE_WHY" "$CONTRACT_ARG" "$PR" "$SHA" ;;
    *)
        printf 'NEXT: bash scripts/handover/chief-kit/go.sh%s %s %s\n' "$CONTRACT_ARG" "$PR" "$SHA"
        if [ -n "$TO" ]; then
            printf 'SENDMESSAGE to=%s :: GO %s %s, token %s\n' "$TO" "$PR" "$SHA" "$TOKEN"
        else
            echo "SENDMESSAGE skipped (pass --to <worker session> --token <nonce> for the GO line)"
        fi ;;
esac

if [ -n "$LEDGER" ]; then
    bash "$HERE/append-results.sh" "$LEDGER" "ready-go PR $PR $SHA: ready-check PASS, trust ${TRUST_OUT%% *}, ticket ${KEY:-none}" >/dev/null \
        || { echo "ready-go: could not append the ledger bullet to $LEDGER" >&2; exit 1; }
    echo "LEDGER: appended to $LEDGER"
fi
