#!/usr/bin/env bash
# trust-refusal-sample.sh - the refusal sampler of the 24-hour trust run (plan section 7 of the 24-hour trust run plan, sampler 3).
# PLATFORM GUARD: the chief kit is Linux-only. Needs python3.
set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'HELP'
trust-refusal-sample.sh - the refusals in a time window. It writes nothing.

usage: trust-refusal-sample.sh [--projects DIR]... [--denials FILE] [--launch-refusals FILE]
                               [--bucket DIR] [--friction PATH] [--since ISO] [--now ISO]

One JSON row for each refusal: ts, kind (launch, merge, command), source, reason, verdict (real,
false, or unsorted: sort it by hand). No command text is read out. A refusal that two sources report
within 120 seconds is one row when both name the same session and class, or the same brief.
A missing denial log or launch record is UNKNOWN, not zero.
--since defaults to one hour before --now.
  --projects         the transcripts (default ~/.claude/projects)
  --denials          default ~/.himmel/state/classifier-denials.jsonl
  --launch-refusals  default ~/.himmel/launch-refusals.jsonl
  --friction         the scan to use (default: scripts/eval/friction/friction.py of this checkout)

env:  HIMMEL_CLASSIFIER_DENIALS_LOG  the default of --denials
exit: 0; 2 usage; 3 UNKNOWN <what>, a source could not be read and no row is printed
HELP
        exit 0 ;;
esac

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    printf 'usage: trust-refusal-sample.sh [--projects DIR]... [--denials FILE] [--launch-refusals FILE] [--bucket DIR] [--friction PATH] [--since ISO] [--now ISO]\n' >&2
    exit 2
}

default_bucket() {
    # shellcheck source=../../lib/load-dotenv.sh
    . "$HERE/../../lib/load-dotenv.sh" || return 1
    # shellcheck source=../../lib/user-slug.sh
    . "$HERE/../../lib/user-slug.sh" || return 1
    # shellcheck source=../../lib/git-clean.sh
    . "$HERE/../../lib/git-clean.sh" || return 1
    # shellcheck source=../../lib/handover-path.sh
    . "$HERE/../../lib/handover-path.sh" || return 1
    local top primary common root slug
    top="$(cd "$HERE/../../.." && pwd)" || return 1
    primary="$(_load_dotenv_primary_for "$top")" || return 1
    load_dotenv --root "$primary" HANDOVER_DIR USER_SLUG || return 1
    root="$(handover_root)" || return 1
    slug="$(cd "$top" && user_slug)" || return 1
    common="$(cd "$top" && git_env_scrub && git rev-parse --path-format=absolute --git-common-dir)" || return 1
    printf '%s/%s/%s\n' "$root" "$slug" "$(basename "$(dirname "$common")")"
}

projects=()
denials="${HIMMEL_CLASSIFIER_DENIALS_LOG:-$HOME/.himmel/state/classifier-denials.jsonl}"
launch="$HOME/.himmel/launch-refusals.jsonl"
bucket=""
friction="$HERE/../../eval/friction/friction.py"
since=""
now=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --projects) [ "$#" -ge 2 ] || usage; projects+=("$2"); shift 2 ;;
        --denials) [ "$#" -ge 2 ] || usage; denials="$2"; shift 2 ;;
        --launch-refusals) [ "$#" -ge 2 ] || usage; launch="$2"; shift 2 ;;
        --bucket) [ "$#" -ge 2 ] || usage; bucket="$2"; shift 2 ;;
        --friction) [ "$#" -ge 2 ] || usage; friction="$2"; shift 2 ;;
        --since) [ "$#" -ge 2 ] || usage; since="$2"; shift 2 ;;
        --now) [ "$#" -ge 2 ] || usage; now="$2"; shift 2 ;;
        *) usage ;;
    esac
done
[ "${#projects[@]}" -gt 0 ] || projects=("$HOME/.claude/projects")
[ -n "$bucket" ] || bucket="$(default_bucket)" || bucket=""
[ -n "$now" ] || now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"  # gnu-ok: chief kit is Linux-only

unknown=()
existing=""
for p in "${projects[@]}"; do
    if [ -d "$p" ] && [ -r "$p" ]; then existing="$existing$p
"; fi
done
[ -n "$existing" ] && [ -r "$friction" ] || unknown+=("transcripts")
{ [ -f "$denials" ] && [ -r "$denials" ]; } || unknown+=("classifier-denials")
{ [ -f "$launch" ] && [ -r "$launch" ]; } || unknown+=("launch-refusals")
{ [ -d "$bucket" ] && [ -r "$bucket" ]; } || unknown+=("bucket")
fm="$bucket/front-matter-refusals.jsonl"
if [ -e "$fm" ] && ! { [ -f "$fm" ] && [ -r "$fm" ]; }; then unknown+=("front-matter-refusals"); fi
if [ "${#unknown[@]}" -gt 0 ]; then
    for u in "${unknown[@]}"; do printf 'UNKNOWN %s\n' "$u"; done
    exit 3
fi

read -r -d '' PY <<'PYEOF' || true  # swallow-ok: read -d '' exits 1 at the end of the heredoc
import datetime, importlib.util, json, os, re, sys

DEDUP_S = 120
VERDICT = {'true-positive': 'real', 'over-deny': 'false'}


def utc(s):
    return datetime.datetime.fromisoformat(str(s).replace('Z', '+00:00')).astimezone(datetime.timezone.utc)


def slug(s):
    return re.sub(r'[^a-z0-9]+', '-', s.lower()).strip('-')


def stem(path):
    b = os.path.basename(str(path or ''))
    return b[:-3] if b.endswith('.md') else b


now = utc(os.environ['TR_NOW'])
since = utc(os.environ['TR_SINCE']) if os.environ['TR_SINCE'] else now - datetime.timedelta(hours=1)


def jsonl(path):
    with open(path, encoding='utf-8') as fh:
        for ln in fh:
            try:
                r = json.loads(ln)
                ts = utc(r['ts'])
            except (ValueError, KeyError, TypeError, AttributeError):
                continue
            if isinstance(r, dict) and since <= ts < now:
                yield r, ts


spec = importlib.util.spec_from_file_location('friction', os.environ['TR_FRICTION'])
fr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fr)
unread = []
try:
    tx = fr.scan_all([p for p in os.environ['TR_PROJECTS'].split('\n') if p], since, now, unread)
except fr.session_pick.Stop:
    unread.append('no session may be read')
if unread:
    print('UNKNOWN transcripts')
    sys.exit(3)

rows = []
transcript_classifier = []
for r in tx:
    if r['source'] == 'ci-wait':
        continue
    ts = utc(r['ts'])
    kind = 'merge' if 'merge' in (r['source'] + r['class']).lower() else 'command'
    verdict = 'unsorted' if kind == 'merge' else VERDICT.get(r['verdict'], 'unsorted')
    row = dict(ts=ts, kind=kind, source=r['source'], reason=r['class'], verdict=verdict)
    rows.append(row)
    if r['source'] == 'classifier':
        transcript_classifier.append((r['session'], r['class'], ts, row))

used = set()
for r, ts in jsonl(os.environ['TR_DENIALS']):
    tag = re.sub(r'^\[|\]$', '', str(r.get('reason_tag') or 'unknown'))
    cls = 'classifier-' + slug(tag)
    twin = [t for t in transcript_classifier if id(t[3]) not in used and t[0] == r.get('session_id') and t[1] == cls
            and abs((t[2] - ts).total_seconds()) <= DEDUP_S]
    if twin:
        used.add(id(twin[0][3]))
        continue
    rows.append(dict(ts=ts, kind='command', source='classifier', reason=cls, verdict='unsorted'))

brief_lint = []
for r, ts in jsonl(os.environ['TR_LAUNCH']):
    if r.get('outcome') != 'refused':
        continue
    cause = str(r.get('cause') or 'unknown')
    row = dict(ts=ts, kind='launch', source='launch:' + cause, reason=str(r.get('reason') or cause), verdict='unsorted')
    rows.append(row)
    if cause == 'brief-lint':
        brief_lint.append([stem(r.get('name') or r.get('doc')), ts, False])

fm = os.environ['TR_FRONT_MATTER']
if os.path.isfile(fm):
    for r, ts in jsonl(fm):
        twin = [x for x in brief_lint if not x[2] and x[0] == stem(r.get('brief')) and abs((x[1] - ts).total_seconds()) <= DEDUP_S]
        if twin:
            twin[0][2] = True
            continue
        rows.append(dict(ts=ts, kind='launch', source='front-matter', verdict='unsorted',
                         reason='brief front matter did not parse (line %s)' % r.get('line', '?')))

for row in sorted(rows, key=lambda x: x['ts']):
    row['ts'] = row['ts'].strftime('%Y-%m-%dT%H:%M:%SZ')
    print(json.dumps(dict(ts=row['ts'], kind=row['kind'], source=row['source'], reason=row['reason'], verdict=row['verdict'])))
PYEOF

TR_NOW="$now" TR_SINCE="$since" TR_FRICTION="$friction" TR_PROJECTS="$existing" TR_DENIALS="$denials" TR_LAUNCH="$launch" \
    TR_FRONT_MATTER="$fm" python3 -I -c "$PY" || {
    rc=$?
    [ "$rc" -eq 3 ] || printf 'UNKNOWN sampler-error\n'
    exit 3
}
