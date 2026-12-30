#!/usr/bin/env bash
# judge-request-prep.sh — the chief prepares a worker's judge request in one call.
#
#   judge-request-prep.sh <pr> [<head>] [--chief <session>] [--bucket <dir>] [--out-dir <dir>]
#                         [--letter <A-Z, 1-3>] [--supersedes <qid>]... [--ruling <id>]
#                         [--delta-class <trust|finding|none>] [--rejudge-reason <text>]
#
# <head> is a full 40-hex sha or a short one (7..39 hex): a short head must be a prefix of the PR's live
# head and resolves to it; with no <head> the live head is judged. Reads the worker's
# `JUDGE-REQUEST <pr> <head>` bullet (a Results bullet, the pair judge-request.md asks the worker for)
# from the worker documents the chief's fleet manifests (<bucket>/*.fleet.json) name, read-only; with
# no such bullet (a T3 worker, a PR outside the manifests) the live head is judged all the same and the
# brief names the PR in place of a worker document. Checks <head> is the PR's head (gh pr view) or its unpushed local tip on top;
# --letter prefixes the qid (<LETTER>j<pr><a-z>) and is passed to the generator as its --letter; the
# re-judge flags (--supersedes, --ruling, --delta-class, --rejudge-reason) become the spec keys of the
# same name and the generator judges them. Writes a judge spec under
# <out-dir>/<qid>-<head7>.<random>/ (default ~/.cache/himmel/judge-prep) and runs gen-judge-brief.py
# --dispatch-json on it, which classifies the delta through delta-class.sh itself. Prints ONE block:
#
#   JUDGE-PREP <qid>
#   class: <first|trust|finding>
#   pr: <pr> head: <head>
#   brief: <path of the judge's prompt, brief.md beside spec.json and dispatch.json>
#   agent-input: <the Agent input object, one line: pass it unchanged as the Agent call>
#
# It never calls the judge desk (judge-desk.sh, judge-queue.sh) and writes only under --out-dir (keep
# that outside the bucket); the generator it runs writes the judge's pending marker into the GO scope
# dir (judge-pending/<pr>.<head>.<qid>).
# The desk's desk-runs.jsonl and judge-requests.jsonl are read by nothing here. A moved head, a PR with
# no request, no ticket key in the PR title, a clean merge of main (the generator names the
# --delta-noop write to run) or a spec the generator refuses exits non-zero with ONE reason line on
# stderr and nothing on stdout. --chief defaults to HIMMEL_BUS_NAME. The bucket defaults to the one
# go-gate.sh resolves for this checkout.
# Exit: 0 ok; 1 refused; 2 usage.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ANCHOR="$(cd "$HERE/../../.." && pwd)"

die() { printf 'judge-request-prep: %s\n' "$1" >&2; exit "${2:-1}"; }

USAGE="usage: judge-request-prep.sh <pr> [<head>] [--chief <session>] [--bucket <dir>] [--out-dir <dir>] [--letter <L>] [--supersedes <qid>]... [--ruling <id>] [--delta-class <trust|finding|none>] [--rejudge-reason <text>]"
PR="" HEAD_SHA="" CHIEF="${HIMMEL_BUS_NAME:-}" BUCKET="" OUT="${HOME:-}/.cache/himmel/judge-prep"
NPOS=0 LETTER="" RULING="" DELTA_CLASS="" REJUDGE="" SUPERSEDES=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        --chief) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--chief needs a value" 2; CHIEF=$2; shift 2 ;;
        --bucket) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--bucket needs a value" 2; BUCKET=$2; shift 2 ;;
        --out-dir) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--out-dir needs a value" 2; OUT=$2; shift 2 ;;
        --letter) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--letter needs a value" 2; LETTER=$2; shift 2 ;;
        --supersedes) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--supersedes needs a qid" 2; SUPERSEDES+=("$2"); shift 2 ;;
        --ruling) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--ruling needs a decision id" 2; RULING=$2; shift 2 ;;
        --delta-class) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--delta-class needs a value" 2; DELTA_CLASS=$2; shift 2 ;;
        --rejudge-reason) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--rejudge-reason needs text" 2; REJUDGE=$2; shift 2 ;;
        --*) die "unknown option $1" 2 ;;
        *) NPOS=$((NPOS + 1))
           case "$NPOS" in 1) PR=$1 ;; 2) HEAD_SHA=$1; [ -n "$HEAD_SHA" ] || die "head is empty: name a sha or leave <head> out ($USAGE)" 2 ;; *) die "$USAGE" 2 ;; esac
           shift ;;
    esac
done
case "$PR" in ''|*[!0-9]*) die "pr '$PR' is not a PR number ($USAGE)" 2 ;; esac
if [ -n "$HEAD_SHA" ]; then
    case "$HEAD_SHA" in *[!0-9a-f]*) die "head '$HEAD_SHA' is not a hex sha (7 to 40 lower-case hex characters)" 2 ;; esac
    [ "${#HEAD_SHA}" -ge 7 ] && [ "${#HEAD_SHA}" -le 40 ] || die "head '$HEAD_SHA' is not 7 to 40 hex characters" 2
fi
case "$LETTER" in ''|[A-Z]|[A-Z][A-Z]|[A-Z][A-Z][A-Z]) ;; *) die "--letter '$LETTER' must be 1-3 upper-case letters" 2 ;; esac
case "$RULING" in *[!0-9]*|0) die "--ruling '$RULING' is not a decision id (a positive whole number)" 2 ;; esac
case "$DELTA_CLASS" in ''|trust|finding|none) ;; *) die "--delta-class '$DELTA_CLASS' must be trust, finding or none" 2 ;; esac
[ -n "$CHIEF" ] || die "no chief session: pass --chief <your session> (HIMMEL_BUS_NAME is unset)" 2
command -v jq >/dev/null 2>&1 || die "jq is not on PATH" 2

. "$ANCHOR/scripts/lib/git-clean.sh" || die "cannot load git environment helper"
git_env_scrub
unset GH_REPO
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
case "$BUCKET" in ''|/*) ;; *) BUCKET="$PWD/$BUCKET" ;; esac
cd "$ANCHOR" || die "cannot enter the judge checkout"

if [ -z "$BUCKET" ]; then
    BUCKET="$(bash -c '. "$1/scripts/lib/go-gate.sh" && . "$1/scripts/lib/handover-path.sh" && r=$(go_resolve_root "$1") && s=$(go_verdict_scope "$1" "") && printf "%s/%s" "$r" "$s"' _ "$ANCHOR")"
    case "$BUCKET" in /*) ;; *) die "cannot resolve the handover bucket; pass --bucket <dir>" 2 ;; esac
fi
[ -d "$BUCKET" ] || die "bucket $BUCKET is not a directory" 2

GH_READ_BIN="$ANCHOR/scripts/lib/gh-read.sh"
PRJSON="$("$GH_READ_BIN" pr view "$PR" --json headRefOid,headRefName,isCrossRepository,title)" || die "gh pr view $PR failed: cannot read the PR's current head"
CUR="$(printf '%s' "$PRJSON" | jq -r '.headRefOid // empty')"
PR_BRANCH="$(printf '%s' "$PRJSON" | jq -r 'if .isCrossRepository == false then .headRefName // empty else empty end')"
TITLE="$(printf '%s' "$PRJSON" | jq -r '.title // empty')"
if [ -z "$HEAD_SHA" ]; then
    [ -n "$CUR" ] || die "PR $PR has no readable live head to judge"
    HEAD_SHA=$CUR
fi
LOCAL_TIP=""
[ -z "$PR_BRANCH" ] || LOCAL_TIP="$(git rev-parse --verify -q "refs/heads/$PR_BRANCH^{commit}")"
if [ "${#HEAD_SHA}" -lt 40 ]; then
    case "$CUR" in
        "$HEAD_SHA"*) HEAD_SHA=$CUR ;;
        *) case "$LOCAL_TIP" in "$HEAD_SHA"*) HEAD_SHA=$LOCAL_TIP ;; *) die "PR $PR head moved: the short head $HEAD_SHA is not a prefix of the PR's current head ${CUR:-an unreadable head} or its local tip" ;; esac ;;
    esac
fi
if [ "$CUR" != "$HEAD_SHA" ]; then
    { [ -n "$CUR" ] && [ "$LOCAL_TIP" = "$HEAD_SHA" ] && git merge-base --is-ancestor "$CUR" "$HEAD_SHA" 2>/dev/null; } \
        || die "PR $PR head moved: the request names $HEAD_SHA but the PR is at ${CUR:-an unreadable head}, and $HEAD_SHA is not the local tip of ${PR_BRANCH:-its branch} on top of it"
fi

if [ "$CUR" = "$HEAD_SHA" ]; then
    READY="$(bash "$HERE/ready-check.sh" --observe "$PR" "$HEAD_SHA" 2>&1 < /dev/null)"
    READY_RC=$?
    [ "$READY_RC" -le 1 ] || die "ready-check could not read PR $PR, so no judge is asked: $(printf '%s\n' "$READY" | tail -n 1)"
    grep -qE '^READY-CHECK (PASS|FAIL)' <<<"$READY" || die "ready-check ended without a result for PR $PR, so no judge is asked: $(printf '%s\n' "$READY" | tail -n 1)"
    JUDGED_RE='^\[FAIL\] ((4|16|18|22)[a-z]?\.|1\. head='"$HEAD_SHA"' \(want '"$HEAD_SHA"'\), mergeStateStatus=BLOCKED )'
    CI_STATE=""
    if grep -qE '^\[FAIL\] (2|19)\. ' <<<"$READY"; then
        ROLL="$("$GH_READ_BIN" pr view "$PR" --json headRefOid,statusCheckRollup)" || die "cannot read the checks of PR $PR, so no judge is asked"
        CI_STATE="$(jq -r --arg head "$HEAD_SHA" '
            if .headRefOid != $head then "moved"
            elif (.statusCheckRollup | type) != "array" then "unread"
            elif any(.statusCheckRollup[] | select(.name != "knockout");
                    ((.conclusion // "") | IN("FAILURE", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE", "STALE"))
                    or ((.state // "") | IN("FAILURE", "ERROR"))) then "failed"
            else "running" end' <<<"$ROLL")"
        [ "$CI_STATE" != moved ] || die "PR $PR head moved while it was checked, so no judge is asked for $HEAD_SHA"
    fi
    ci_only_pending() {
        [ "$CI_STATE" = running ] || return 1
        case "$1" in
            '[FAIL] 2. statusCheckRollup: no checks reported yet'* | '[FAIL] 2. statusCheckRollup: not-green — '*) return 0 ;;
            '[FAIL] 19. suite evidence: '*'(no settled CI run (latest '*) [[ $1 != *': unreadable'* ]] ;;
            *) return 1 ;;
        esac
    }
    CI_PENDING=0
    while IFS= read -r line; do
        [[ $line != '[FAIL] 2. '* ]] || ! ci_only_pending "$line" || CI_PENDING=1
    done <<<"$READY"
    GAPS=""
    keep=0
    while IFS= read -r line; do
        case "$line" in
            '[FAIL] '*)
                keep=0
                if [[ $line =~ $JUDGED_RE ]]; then
                    printf 'judge-request-prep: open for the judgment, not blocking: %s\n' "${line#'[FAIL] '}" >&2
                elif ci_only_pending "$line" ||
                    { [ "$CI_PENDING" = 1 ] && [[ $line == "[FAIL] 1. head=$HEAD_SHA (want $HEAD_SHA), mergeStateStatus=UNSTABLE "* ]]; }; then
                    printf 'judge-request-prep: open while CI runs, not blocking: %s\n' "${line#'[FAIL] '}" >&2
                else
                    keep=1
                    GAPS="$GAPS$line"$'\n'
                fi ;;
            ' '*) [ "$keep" = 0 ] || GAPS="$GAPS$line"$'\n' ;;
            *) keep=0 ;;
        esac
    done <<<"$READY"
    [ -z "$GAPS" ] || die "PR $PR at $HEAD_SHA is not ready for a judge; close each of these first:
$GAPS"
else
    printf 'judge-request-prep: %s is not pushed, so ready-check did not run\n' "$HEAD_SHA" >&2
fi

DOC="$(python3 -I - "$BUCKET" "$PR" "$HEAD_SHA" <<'PY'
import glob, json, os, re, sys
bucket, pr, head = sys.argv[1:4]
pat = re.compile(r'^- \d\d?:\d\d\b.*\bJUDGE-REQUEST %s %s(?![0-9A-Za-z])' % (re.escape(pr), re.escape(head)))
seen = set()
for man in sorted(glob.glob(os.path.join(bucket, '*.fleet.json'))):
    try:
        with open(man, encoding='utf-8') as f:
            workers = json.load(f).get('workers') or []
    except (OSError, ValueError, AttributeError):
        continue
    for w in (workers if isinstance(workers, list) else []):
        doc = w.get('doc') if isinstance(w, dict) else None
        if not isinstance(doc, str) or not doc or doc in seen:
            continue
        seen.add(doc)
        try:
            with open(doc, encoding='utf-8') as f:
                lines = f.read().splitlines()
        except (OSError, UnicodeError):
            continue
        in_results = False
        for line in lines:
            if line.startswith('## '):
                in_results = bool(re.match(r'^## Results(\s|$)', line))
            elif in_results and pat.match(line):
                print(doc)
                sys.exit(0)
PY
)"
KEY_RE='[A-Z][A-Z0-9]*-[0-9]+'
KEY=""
[[ $TITLE =~ $KEY_RE ]] && KEY="${BASH_REMATCH[0]}"
[ -n "$KEY" ] || die "PR $PR title carries no ticket key, so the judge brief has no ticket to name"

QID=""
for c in a b c d e f g h i j k l m n o p q r s t u v w x y z; do
    [ ! -e "$BUCKET/verdicts/${LETTER}j$PR$c" ] || continue
    QID="${LETTER}j$PR$c"; break
done
[ -n "$QID" ] || die "PR $PR already has verdicts for ${LETTER}j${PR}a through ${LETTER}j${PR}z"
[ -n "$DOC" ] || printf 'judge-request-prep: no JUDGE-REQUEST %s %s in a worker document of the fleet manifests under %s; judging the live head\n' "$PR" "$HEAD_SHA" "$BUCKET" >&2

mkdir -p "$OUT" || die "cannot create $OUT"
RUN="$(mktemp -d "$OUT/$QID-${HEAD_SHA:0:7}.XXXXXX")" || die "cannot create a run directory under $OUT"  # prim-ok: the template is under --out-dir, not the system temp dir
SUP_JSON="$(printf '%s\n' "${SUPERSEDES[@]+"${SUPERSEDES[@]}"}" | jq -R . | jq -s 'map(select(length>0))')"
jq -n --arg q "$QID" --arg t "$KEY" --argjson pr "$PR" --arg h "$HEAD_SHA" --arg ad "$DOC" \
    --argjson sup "$SUP_JSON" --arg ruling "$RULING" --arg dc "$DELTA_CLASS" --arg rj "$REJUDGE" \
    '{qid:$q, ticket:$t, pr:$pr, head:$h,
      question:("Is PR " + ($pr|tostring) + " at head " + $h[0:7] + " ready to merge: does it do what " + $t + " asks, with no defect a reviewer would block on?"),
      reason:(if $ad == "" then "the chief asked for an independent read of the live head before GO" else "the worker sent JUDGE-REQUEST " + ($pr|tostring) + " " + $h[0:7] + " for an independent read before GO" end),
      prior:(if $ad == "" then "ticket " + $t + " and PR " + ($pr|tostring) + " at its live head" else "ticket " + $t + " and the worker document " + ($ad|split("/")|last) end),
      tier:{category:"operator-ruling", reason:"docs/handover/chief-sections/judge.md: an ordinary first or trust judge starts at Opus"}}
     + (if $ad == "" then {} else {author_doc:$ad} end)
     + (if ($sup|length) > 0 then {supersedes:$sup} else {} end)
     + (if $ruling == "" then {} else {ruling:($ruling|tonumber)} end)
     + (if $dc == "" then {} else {delta_class:$dc} end)
     + (if $rj == "" then {} else {rejudge_reason:$rj} end)' \
    > "$RUN/spec.json" || die "cannot write $RUN/spec.json"

python3 "$HERE/gen-judge-brief.py" "$RUN/spec.json" --chief "$CHIEF" --dispatch-json ${LETTER:+--letter "$LETTER"} \
    > "$RUN/dispatch.json" 2> "$RUN/gen.err" < /dev/null \
    || die "gen-judge-brief.py refused PR $PR at $HEAD_SHA: $(grep -v '^[[:space:]]*$' "$RUN/gen.err" | tail -n 1 | tr -d '\r')"
jq -e '.prompt and .model and .subagent_type' "$RUN/dispatch.json" >/dev/null 2>&1 \
    || die "gen-judge-brief.py printed no Agent input for PR $PR"
jq -r '.prompt' "$RUN/dispatch.json" > "$RUN/brief.md" || die "cannot write $RUN/brief.md"

CLASS=first
if head -n 1 "$RUN/brief.md" | grep -q '^ROUTE: judge re-judge finding '; then CLASS=finding
elif grep -q 'gen-judge-brief: delta: trust against' "$RUN/gen.err"; then CLASS=trust; fi

printf 'JUDGE-PREP %s\nclass: %s\npr: %s head: %s\nbrief: %s\nagent-input: %s\n' \
    "$QID" "$CLASS" "$PR" "$HEAD_SHA" "$RUN/brief.md" "$(jq -c . "$RUN/dispatch.json")"
