#!/usr/bin/env bash
# judge-request-prep.sh — the chief prepares a worker's judge request in one call.
#
#   judge-request-prep.sh <pr> <head> [--chief <session>] [--bucket <dir>] [--out-dir <dir>]
#
# Reads the worker's `JUDGE-REQUEST <pr> <head>` bullet (a Results bullet, the pair judge-request.md
# asks the worker for) from the worker documents the chief's fleet manifests (<bucket>/*.fleet.json)
# name, read-only; checks the PR's head is still <head> (gh pr view); writes a judge spec under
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
# dir (judge-pending/<pr>.<head>.<qid>), which is also the default --bucket, so on the station the
# marker lands beside judge-desk/. The desk's desk-runs.jsonl and judge-requests.jsonl are read by nothing here. A moved head, a PR with
# no request, no ticket key in the PR title, a delta that classifies none (the generator names the
# --delta-noop write to run) or a spec the generator refuses exits non-zero with ONE reason line on
# stderr and nothing on stdout. --chief defaults to HIMMEL_BUS_NAME. The bucket defaults to the one
# go-gate.sh resolves for this checkout.
# Exit: 0 ok; 1 refused; 2 usage.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ANCHOR="$(cd "$HERE/../../.." && pwd)"

die() { printf 'judge-request-prep: %s\n' "$1" >&2; exit "${2:-1}"; }

PR="" HEAD_SHA="" CHIEF="${HIMMEL_BUS_NAME:-}" BUCKET="" OUT="${HOME:-}/.cache/himmel/judge-prep"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --chief) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--chief needs a value" 2; CHIEF=$2; shift 2 ;;
        --bucket) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--bucket needs a value" 2; BUCKET=$2; shift 2 ;;
        --out-dir) [ "$#" -ge 2 ] && [ -n "$2" ] || die "--out-dir needs a value" 2; OUT=$2; shift 2 ;;
        --*) die "unknown option $1" 2 ;;
        *) if [ -z "$PR" ]; then PR=$1; elif [ -z "$HEAD_SHA" ]; then HEAD_SHA=$1; else die "usage: judge-request-prep.sh <pr> <head> [--chief <session>] [--bucket <dir>] [--out-dir <dir>]" 2; fi; shift ;;
    esac
done
case "$PR" in ''|*[!0-9]*) die "usage: judge-request-prep.sh <pr> <full 40-hex head>: pr '$PR' is not a PR number" 2 ;; esac
case "$HEAD_SHA" in *[!0-9a-f]*|'') die "head '$HEAD_SHA' is not a full 40-hex sha" 2 ;; esac
[ "${#HEAD_SHA}" -eq 40 ] || die "head '$HEAD_SHA' is not a full 40-hex sha" 2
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
[ -n "$DOC" ] || die "no JUDGE-REQUEST $PR $HEAD_SHA in a worker document of the fleet manifests under $BUCKET"

GH_READ_BIN="$ANCHOR/scripts/lib/gh-read.sh"
PRJSON="$("$GH_READ_BIN" pr view "$PR" --json headRefOid,title)" || die "gh pr view $PR failed: cannot read the PR's current head"
CUR="$(printf '%s' "$PRJSON" | jq -r '.headRefOid // empty')"
TITLE="$(printf '%s' "$PRJSON" | jq -r '.title // empty')"
[ "$CUR" = "$HEAD_SHA" ] || die "PR $PR head moved: the request names $HEAD_SHA but the PR is at ${CUR:-an unreadable head}"
KEY_RE='[A-Z][A-Z0-9]*-[0-9]+'
KEY=""
[[ $TITLE =~ $KEY_RE ]] && KEY="${BASH_REMATCH[0]}"
[ -n "$KEY" ] || die "PR $PR title carries no ticket key, so the judge brief has no ticket to name"

QID=""
for c in a b c d e f g h i j k l m n o p q r s t u v w x y z; do
    [ ! -e "$BUCKET/verdicts/j$PR$c" ] || continue
    QID="j$PR$c"; break
done
[ -n "$QID" ] || die "PR $PR already has verdicts for j${PR}a through j${PR}z"

mkdir -p "$OUT" || die "cannot create $OUT"
RUN="$(mktemp -d "$OUT/$QID-${HEAD_SHA:0:7}.XXXXXX")" || die "cannot create a run directory under $OUT"  # prim-ok: the template is under --out-dir, not the system temp dir
jq -n --arg q "$QID" --arg t "$KEY" --argjson pr "$PR" --arg h "$HEAD_SHA" --arg ad "$DOC" \
    '{qid:$q, ticket:$t, pr:$pr, head:$h, author_doc:$ad,
      question:("Is PR " + ($pr|tostring) + " at head " + $h[0:7] + " ready to merge: does it do what " + $t + " asks, with no defect a reviewer would block on?"),
      reason:("the worker sent JUDGE-REQUEST " + ($pr|tostring) + " " + $h[0:7] + " for an independent read before GO"),
      prior:("ticket " + $t + " and the worker document " + ($ad|split("/")|last)),
      tier:{category:"operator-ruling", reason:"docs/handover/chief-sections/judge.md: an ordinary first or trust judge starts at Opus"}}' \
    > "$RUN/spec.json" || die "cannot write $RUN/spec.json"

python3 "$HERE/gen-judge-brief.py" "$RUN/spec.json" --chief "$CHIEF" --dispatch-json \
    > "$RUN/dispatch.json" 2> "$RUN/gen.err" < /dev/null \
    || die "gen-judge-brief.py refused PR $PR at $HEAD_SHA: $(grep -v '^[[:space:]]*$' "$RUN/gen.err" | tail -n 1 | tr -d '\r')"
jq -e '.prompt and .model and .subagent_type' "$RUN/dispatch.json" >/dev/null 2>&1 \
    || die "gen-judge-brief.py printed no Agent input for PR $PR"
jq -r '.prompt' "$RUN/dispatch.json" > "$RUN/brief.md" || die "cannot write $RUN/brief.md"

CLASS=first
if grep -q '^DELTA-JUDGE: ' "$RUN/brief.md"; then CLASS=finding
elif grep -q 'gen-judge-brief: delta: trust against' "$RUN/gen.err"; then CLASS=trust; fi

printf 'JUDGE-PREP %s\nclass: %s\npr: %s head: %s\nbrief: %s\nagent-input: %s\n' \
    "$QID" "$CLASS" "$PR" "$HEAD_SHA" "$RUN/brief.md" "$(jq -c . "$RUN/dispatch.json")"
