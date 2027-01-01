#!/usr/bin/env bash
# stuck-scan.sh — names the tickets in progress that nobody holds, and records a disposition for each one.
# PLATFORM GUARD: the chief kit is Linux-only.
# Exit: 0 ok, also when nothing is stuck, 2 usage, 3 a source could not be read.
set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'HELP'
stuck-scan.sh - tickets in progress that nobody holds, and a disposition for each one.

usage: stuck-scan.sh [--mirror DIR] [--version V] [--min MINUTES] [--repo owner/name]
       stuck-scan.sh dispose <KEY> RESUME <worker> | BLOCKED-BY <ref> | OPERATOR <ask> | PARKED <reason>

The scan prints:
  STUCK <key> <status> <age>   no live worker and no open pull request, unchanged for --min (30)
  BLOCKED-BY <key> <ref>       its latest comment says so, and <ref> is still open; once <ref> is
                               closed or unknown the ticket is STUCK again
dispose writes the disposition as a comment on the ticket; it does not change its status.

env:  STUCK_SCAN_MIRROR    the default mirror (else the project's)
      STUCK_SCAN_PR_LIMIT  open pull requests read (default 1000); as many as that are STUCK-UNKNOWN
exit: 0, also when nothing is stuck; 2 usage; 3 STUCK-UNKNOWN, a source could not be read.
      dispose gives the exit code of the Jira command; 1 or 2 can also come before Jira is called
      (no temporary file, or a wrong call).
HELP
        exit 0 ;;
esac

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH_READ_BIN="$HERE/../../lib/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh

usage() {
    printf 'usage: stuck-scan.sh [--mirror DIR] [--version V] [--min N] [--repo owner/name]\n       stuck-scan.sh dispose <KEY> RESUME <worker> | BLOCKED-BY <ref> | OPERATOR <ask> | PARKED <reason>\n' >&2
    exit 2
}

if [ "${1:-}" = dispose ]; then
    shift
    [ "$#" -ge 3 ] || usage
    key="$1"; verb="$2"; shift 2
    printf '%s\n' "$key" | grep -Eq '^[A-Z]+-[0-9]+$' || usage
    case "$verb" in RESUME | BLOCKED-BY | OPERATOR | PARKED) ;; *) usage ;; esac
    if [ -z "${STUCK_SCAN_JIRA_CMD:-}" ]; then
        primary="$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")"
        STUCK_SCAN_JIRA_CMD="node $primary/scripts/jira/dist/index.js"
    fi
    body="$(mktemp "${TMPDIR:-/tmp}/stuck-scan-dispose.XXXXXX")" || exit 1
    trap 'rm -f "$body"' EXIT
    printf 'DISPOSITION (%s): %s %s\n' "$(date +%Y-%m-%d)" "$verb" "$*" > "$body"  # gnu-ok: chief kit is Linux-only
    # shellcheck disable=SC2086  # the command word-splits on purpose
    JIRA_PROJECT_KEY="${JIRA_PROJECT_KEY:-${key%%-*}}" $STUCK_SCAN_JIRA_CMD comment "$key" --comment-file "$body"
    exit $?
fi

# shellcheck source=../../lib/jira-project.sh
. "$HERE/../../lib/jira-project.sh"
mirror="${STUCK_SCAN_MIRROR:-$(jira_mirror_dir)}"
version=""
min=30
repo=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --mirror) [ "$#" -ge 2 ] || usage; mirror="$2"; shift 2 ;;
        --version) [ "$#" -ge 2 ] || usage; version="$2"; shift 2 ;;
        --min) [ "$#" -ge 2 ] || usage; min="$2"; shift 2 ;;
        --repo) [ "$#" -ge 2 ] || usage; repo="$2"; shift 2 ;;
        *) usage ;;
    esac
done
case "$min" in '' | *[!0-9]*) usage ;; esac
[ -d "$mirror" ] || { printf 'STUCK-UNKNOWN mirror missing\n'; exit 3; }

prs="$("$GH_READ_BIN" pr list ${repo:+--repo "$repo"} --state open --limit "${STUCK_SCAN_PR_LIMIT:-1000}" --json number,title,headRefName 2>/dev/null)" || { printf 'STUCK-UNKNOWN gh failed\n'; exit 3; }  # swallow-ok: a gh failure exits 3 as STUCK-UNKNOWN on this line
alive="$(pgrep -af 'claude .*-n HIMMEL-' 2>/dev/null)"  # swallow-ok: rc is checked on the next line
[ "$?" -le 1 ] || { printf 'STUCK-UNKNOWN pgrep failed\n'; exit 3; }

SS_PR_LIMIT="${STUCK_SCAN_PR_LIMIT:-1000}" SS_MIRROR="$mirror" SS_VERSION="$version" SS_MIN="$min" SS_PRS="$prs" SS_ALIVE="$alive" SS_NOW="${STUCK_SCAN_NOW:-}" python3 -I - <<'PY'
import datetime, glob, json, os, re, sys

IN_WORK = {'In Progress', 'In Review', 'IN CI'}
CLOSED = {'Done', 'Closed', 'wont do', 'wont fix', 'In Public'}


def ts(s):
    s = re.sub(r'([+-]\d\d)(\d\d)$', r'\1:\2', s.strip().replace('Z', '+00:00'))
    return datetime.datetime.fromisoformat(s)


now = ts(os.environ['SS_NOW']) if os.environ['SS_NOW'] else datetime.datetime.now(datetime.timezone.utc)
prs = json.loads(os.environ['SS_PRS'] or '[]')
alive = os.environ['SS_ALIVE']
if len(prs) >= int(os.environ['SS_PR_LIMIT']):
    print('STUCK-UNKNOWN open PRs reach the limit, the list may be truncated')
    sys.exit(3)
open_prs = {str(p['number']) for p in prs}
pr_text = ' '.join(p['title'] + ' ' + p['headRefName'] for p in prs).upper()

issues = {}
for path in glob.glob(os.path.join(os.environ['SS_MIRROR'], '*.md')):
    text = open(path, encoding='utf-8', errors='replace').read()
    head = text.split('\n---', 1)[0]
    field = lambda n: (re.search(r'^%s:\s*(.*)$' % n, head, re.M) or [None, ''])[1].strip().strip('"')
    key = field('key')
    if not key:
        continue
    comments = text.split('\n## Comments', 1)[1] if '\n## Comments' in text else ''
    blocks = re.split(r'^### ', comments, flags=re.M)[1:]
    issues[key] = {'key': key, 'status': field('status'), 'updated': field('updated'),
                   'versions': re.findall(r'"([^"]+)"', field('fixVersions')),
                   'last': blocks[-1] if blocks else ''}


def age(minutes):
    if minutes < 60:
        return '%dm' % minutes
    if minutes < 48 * 60:
        return '%dh' % (minutes // 60)
    return '%dd' % (minutes // (24 * 60))


def ref_open(ref):
    if ref.isdigit():
        return ref in open_prs
    other = issues.get(ref)
    return bool(other) and other['status'] not in CLOSED


for key in sorted(issues, key=lambda k: int(k.rsplit('-', 1)[1])):
    i = issues[key]
    if i['status'] not in IN_WORK or not i['updated']:
        continue
    if os.environ['SS_VERSION'] and os.environ['SS_VERSION'] not in i['versions']:
        continue
    minutes = int((now - ts(i['updated'])).total_seconds() // 60)
    if minutes <= int(os.environ['SS_MIN']):
        continue
    num = key.rsplit('-', 1)[1]
    if re.search(r'\b%s-N\d' % re.escape(key), alive) or re.search(r'\b%s\b' % re.escape(key.upper()), pr_text):
        continue
    m = re.search(r'^\s*DISPOSITION \([^)]*\):\s*BLOCKED-BY\s+(?:PR\s*#?|#)?(HIMMEL-\d+|\d+)\b', i['last'], re.M)
    if m and ref_open(m.group(1)):
        print('BLOCKED-BY %s %s' % (key, m.group(1)))
    else:
        print('STUCK %s %s %s' % (key, i['status'], age(minutes)))
PY
