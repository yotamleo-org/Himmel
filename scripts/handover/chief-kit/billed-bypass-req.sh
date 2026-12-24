#!/usr/bin/env bash
# scripts/handover/chief-kit/billed-bypass-req.sh — turn a worker's refused billed line plus its resume
# brief into a go-code request in the bypass queue (docs/internals/bypass-launch-route.md).
#
# A billed command (HIMMEL_BILLED_OK) the auto-mode classifier refuses can never be approved from the
# phone (the never-remote guards-off floor). The route is a go code: the worker wraps with a resume
# brief, the chief runs this helper, and the operator answers one code. An API-lane call without that
# flag is refused here: it may have a phone card pending. The refused line is read only for its marker
# words; it is never run, never parsed for a value and never copied. A billed run on the API lane names
# its account with --api-account, which the chief reads off the line.
#
# Usage: billed-bypass-req.sh [--bucket <absolute dir>] --brief <absolute brief, directly in the bucket>
#            --chief <name> --model <a current Claude opus, sonnet or haiku id> --decision <operator decision number>
#            --line "<the refused line>" [--api-account <account>] [--effort low|medium|high|xhigh]
#            [--blocks "#<n> #<n>"] [--recommend go|no|no:<reason>]
#
# --bucket defaults to handover_root. Prints the .req path. Exit 0 filed; 2 usage, an unreadable registry,
# a model that is not current or a field the daemon would refuse; 3 the brief fails brief-lint; 4 the worker or ticket is still owned (a live worker or the
# family manifest); 5 a request of that name already exists.
#
# Test seams: BILLED_BYPASS_BRIEF_LINT (command run on the brief) and BILLED_BYPASS_ADMIT (command run
# as `<cmd> admit --manifest M --doc D --name N`, as fleet_runtime.py is).
#
# bash 3.2-compatible.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)" || exit 2
LIB="$HERE/../../lib"
LINT="${BILLED_BYPASS_BRIEF_LINT:-$HERE/brief-lint.sh}"

bucket='' brief='' chief='' model='' decision='' line='' effort='' blocks='' recommend=go api_account=''
while [ "$#" -gt 0 ]; do
    case "$1" in
        --bucket | --brief | --chief | --model | --decision | --line | --effort | --blocks | --recommend | --api-account)
            [ "$#" -ge 2 ] || { echo "billed-bypass-req: $1 needs a value" >&2; exit 2; }
            case "$1" in
                --bucket) bucket=$2 ;; --brief) brief=$2 ;; --chief) chief=$2 ;; --model) model=$2 ;;
                --decision) decision=$2 ;; --line) line=$2 ;; --effort) effort=$2 ;; --blocks) blocks=$2 ;;
                --recommend) recommend=$2 ;;
                --api-account) [ -z "$api_account" ] || { echo "billed-bypass-req: --api-account given twice" >&2; exit 2; }; api_account=$2 ;;
            esac
            shift 2 ;;
        *) echo "billed-bypass-req: unknown argument $1" >&2; exit 2 ;;
    esac
done
die() { echo "billed-bypass-req: $2" >&2; exit "$1"; }
if [ -z "$bucket" ]; then
    # shellcheck source=scripts/lib/handover-path.sh
    { [ -r "$LIB/handover-path.sh" ] && . "$LIB/handover-path.sh"; } 2>/dev/null || die 2 "cannot read handover-path.sh"
    bucket=$(handover_root) || die 2 "no handover root; pass --bucket"
fi
[ -d "$bucket" ] || die 2 "bucket $bucket is not a directory"
[ -n "$brief" ] && [ -n "$chief" ] && [ -n "$model" ] && [ -n "$line" ] || die 2 "--brief, --chief, --model and --line are required"

base=$(basename "$brief" .md)
[ "${bucket#/}" != "$bucket" ] && [ "${brief#/}" != "$brief" ] || die 2 "--bucket and --brief must be absolute paths"
[ "$brief" = "$bucket/$base.md" ] && [ -f "$brief" ] && [ ! -L "$brief" ] || die 2 "the brief must be a regular file directly in the bucket: $bucket/<name>.md"
[[ "$base" =~ ^[A-Z][A-Z0-9]+-[0-9]+-[A-Z]{1,2}[0-9]+[a-z]?-[A-Za-z0-9.-]+$ ]] || die 2 "brief name $base is not <TICKET>-<n>-N<n>-<slug>"
ids=$(for f in opus sonnet haiku; do bash "$LIB/supported-models.sh" list --current --lane none --family "$f" 2>&1 || exit 2; done) || die 2 "cannot read the model registry ${SUPPORTED_MODELS_FILE:-$LIB/../models/supported-models.json}, so no request was filed: ${ids%%. Fix the list*}"
[ -n "$ids" ] || die 2 "the model registry ${SUPPORTED_MODELS_FILE:-$LIB/../models/supported-models.json} lists no current Claude opus, sonnet or haiku, so no request was filed"
{ [[ "$model" =~ ^claude-(haiku|sonnet|opus)-[0-9][a-z0-9.-]*$ ]] && grep -qxF -- "$model" <<<"$ids"; } || die 2 "model $model is not a current Claude opus, sonnet or haiku of the model registry"
[[ "$chief" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{2,119}$ ]] || die 2 "chief name $chief is not a session name"
[[ -z "$effort" || "$effort" =~ ^(low|medium|high|xhigh)$ ]] || die 2 "effort $effort is not low, medium, high or xhigh"
[[ -z "$blocks" || "$blocks" =~ ^#[0-9]+([ ]#[0-9]+)*$ ]] || die 2 "blocks must be #<n> tokens separated by single spaces"
[[ "$recommend" =~ ^(go|no)$ || "$recommend" =~ ^no:[[:print:]]{1,60}$ ]] || die 2 "recommend must be go, no or no:<reason of at most 60 characters>"

case "$line" in
    *HIMMEL_BILLED_OK*) ;;
    *) die 2 "the refused line carries no HIMMEL_BILLED_OK, so it is not a billed call: an API-lane call alone may have a phone card pending, so file no second ask" ;;
esac
[[ "$decision" =~ ^[0-9]+$ ]] || die 2 "a billed run needs --decision <operator decision number>"
[[ -z "$api_account" || "$api_account" =~ ^([ABCD]|auto)$ ]] || die 2 "api account $api_account is not A, B, C, D or auto"
case "$line" in
    *HIMMEL_API_ACCOUNT* | *HIMMEL_API_LANE* | *WORKER_SESSION_API_LANE*) [ -n "$api_account" ] || die 2 "the refused line names the API lane: read its account off the worker's line and pass --api-account A, B, C, D or auto" ;;
esac

req="$bucket/bypass-queue/$base.req"
[ ! -e "$req" ] && [ ! -e "$req.pending" ] || die 5 "a request $req already exists"

out=$(bash "$LINT" "$brief" 2>&1) || die 3 "the brief fails brief-lint, so no request was filed: $(printf '%s' "$out" | tail -n 1 | cut -c1-300)"

fleet="$bucket/$chief.fleet.json"
if [ -f "$fleet" ]; then
    if [ -n "${BILLED_BYPASS_ADMIT:-}" ]; then admit=("$BILLED_BYPASS_ADMIT"); else admit=(python3 "$LIB/fleet_runtime.py"); fi
    out=$("${admit[@]}" admit --manifest "$fleet" --doc "$brief" --name "$base" 2>&1) \
        || die 4 "the worker or ticket is still owned, so no request was filed: $(printf '%s' "$out" | tail -n 1 | cut -c1-300)"
fi

mkdir -p "$bucket/bypass-queue" || die 2 "cannot create $bucket/bypass-queue"
# shellcheck source=scripts/lib/prim.sh
{ [ -r "$LIB/prim.sh" ] && . "$LIB/prim.sh"; } 2>/dev/null || die 2 "cannot read prim.sh"
{
    printf 'brief=%s\n' "$brief"
    printf 'model=%s\n' "$model"
    printf 'chief=%s\n' "$chief"
    printf 'flags=HIMMEL_BILLED_OK\n'
    [ -z "$effort" ] || printf 'effort=%s\n' "$effort"
    printf 'decision=%s\n' "$decision"
    [ -z "$api_account" ] || printf 'api_account=%s\n' "$api_account"
    [ -z "$blocks" ] || printf 'blocks=%s\n' "$blocks"
    printf 'recommend=%s\n' "$recommend"
} | atomic_write "$req" || die 2 "cannot write $req"
printf '%s\n' "$req"
