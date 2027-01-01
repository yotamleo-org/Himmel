#!/usr/bin/env bash
# intake-backfill.sh: the one-time backfill of open tickets that carry no fixVersion.
# git-env-ok: the one git call is a read-only log of the door's adding commit
set -u

case "${1:-}" in
    -h|--help)
        cat <<'HELP'
intake-backfill.sh - propose a version for each open ticket that has none. It writes nothing.

usage: intake-backfill.sh [--mirror DIR]
           key, proposed version (or backlog) and basis, tab-separated, then the counts
       intake-backfill.sh --commands --release R [--batch N] [--mirror DIR]
           label and INTAKE commands for 20 tickets at most, to run by hand; batch 1 is the default
       intake-backfill.sh --unplaced [--list] [--state STATE.json]
                          [--since YYYY-MM-DD | --since-door] [--mirror DIR]
           how many open tickets are new, pending, legacy, stale-label and serious-later

The first basis that fits wins: proposed-label, scope-label, operator-directed, high-bug, in-progress,
low-label, sector-active, no-signal. The versions stand in DIR.versions.tsv beside the mirror.
Read all batches from one unchanged mirror: a ticket that got its version leaves the list, and
the batches after it shift.
  --state       the release state; without it nothing is pending or serious-later
  --since-door  the date on which the version check for new tickets came into the repository

env:  NEXT_DISPATCH_MIRROR  the default mirror (else the project's)
      HIMMEL_DOOR_REPO      the repository that --since-door reads (default: this one)
exit: 0 ok; 1 unreadable input, or a bad release or batch; 2 usage
HELP
        exit 0 ;;
esac

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/jira-project.sh
. "$HERE/../../lib/jira-project.sh"

mirror="${NEXT_DISPATCH_MIRROR:-$(jira_mirror_dir)}"
commands=0
release=""
batch=1
unplaced=0 list=0 state="" since="" since_door=0
UNPLACED_USAGE="usage: intake-backfill.sh --unplaced [--list] [--state STATE.json] [--since YYYY-MM-DD | --since-door]"
while [ $# -gt 0 ]; do
    case "$1" in
        --mirror) [ $# -ge 2 ] || { echo "usage: intake-backfill.sh [--mirror DIR] [--commands --release R] [--batch N]" >&2; exit 2; }; mirror="$2"; shift 2 ;;
        --commands) commands=1; shift ;;
        --release) [ $# -ge 2 ] || exit 2; release="$2"; shift 2 ;;
        --batch) [ $# -ge 2 ] || exit 2; batch="$2"; shift 2 ;;
        --unplaced) unplaced=1; shift ;;
        --list) list=1; shift ;;
        --state) [ $# -ge 2 ] || { echo "$UNPLACED_USAGE" >&2; exit 2; }; state="$2"; shift 2 ;;
        --since) [ $# -ge 2 ] || { echo "$UNPLACED_USAGE" >&2; exit 2; }; since="$2"; shift 2 ;;
        --since-door) since_door=1; shift ;;
        *) echo "usage: intake-backfill.sh [--mirror DIR] [--commands --release R] [--batch N]" >&2; exit 2 ;;
    esac
done
if [ "$unplaced" = 0 ] && { [ "$list" = 1 ] || [ -n "$state" ] || [ -n "$since" ] || [ "$since_door" = 1 ]; }; then echo "$UNPLACED_USAGE" >&2; exit 2; fi
if [ -n "$since" ] && { [ "$since_door" = 1 ] || ! [[ "$since" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; }; then echo "$UNPLACED_USAGE" >&2; exit 2; fi
if [ "$since_door" = 1 ]; then
    door_repo="${HIMMEL_DOOR_REPO:-$HERE/../../..}"
    since="$(git -C "$door_repo" log --diff-filter=A --format=%cs -- scripts/jira/src/release/door.ts 2>/dev/null | tail -1)"  # swallow-ok: no adding commit or a failed read leaves the date empty, and nothing is new
fi
[ -d "$mirror" ] || { echo "intake-backfill: no mirror directory at $mirror" >&2; exit 1; }

IB_MIRROR="$mirror" IB_COMMANDS="$commands" IB_RELEASE="$release" IB_BATCH="$batch" IB_UNPLACED="$unplaced" IB_LIST="$list" IB_STATE="$state" IB_SINCE="$since" python3 -I - <<'PY'
import glob, json, os, re, shlex, sys

mirror = os.environ['IB_MIRROR'].rstrip('/')
release = os.environ['IB_RELEASE']
if os.environ['IB_COMMANDS'] == '1' and not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]*', release):
    sys.exit('intake-backfill: --commands requires --release <declared release>, not a guessed version')
if not re.fullmatch(r'[1-9][0-9]*', os.environ['IB_BATCH']):
    sys.exit('intake-backfill: --batch must be a positive integer')
batch = int(os.environ['IB_BATCH'])
open_versions = []
try:
    for line in open(mirror + '.versions.tsv'):
        if not line.strip():
            continue
        f = line.rstrip('\n').split('\t')
        # a row that is not name, released, date, archived with true/false flags must not read as an open version
        if len(f) < 2 or not f[0] or f[1] not in ('true', 'false') or (len(f) >= 4 and f[3] not in ('true', 'false')):
            sys.exit('intake-backfill: malformed row in %s.versions.tsv: %r' % (mirror, line.rstrip('\n')))
        if not f[0].startswith('zz-') and f[1] != 'true' and (len(f) < 4 or f[3] != 'true'):
            open_versions.append(f[0])
except OSError as e:
    # without the versions there is no current version, and every ticket would be proposed to the backlog
    sys.exit('intake-backfill: cannot read %s.versions.tsv: %s' % (mirror, e.strerror))
current = open_versions[0] if open_versions else None
if os.environ['IB_COMMANDS'] == '1' and current is None:
    sys.exit('intake-backfill: no open version, so there is no release to file the INTAKE requests into; --commands needs one')

def field(text, name):
    m = re.search(r'^%s: (.*)$' % name, text, re.M)
    return m.group(1).strip() if m else ''

def unq(v):
    v = v.strip()
    return v[1:-1] if len(v) >= 2 and v[0] == '"' and v[-1] == '"' else v

tickets = []
for path in glob.glob(mirror + '/*.md'):
    try:
        head = open(path).read(6000).split('\n---', 2)[0]
    except OSError as e:
        sys.exit('intake-backfill: cannot read %s: %s' % (path, e.strerror))
    key = unq(field(head, 'key'))
    if not re.fullmatch(r'[A-Z]+-\d+', key):
        continue
    try:
        labels = json.loads(field(head, 'labels') or '[]')
        fixv = json.loads(field(head, 'fixVersions') or '[]')
    except ValueError:
        sys.exit('intake-backfill: cannot parse the labels or fixVersions of %s' % path)
    tickets.append({'key': key, 'type': unq(field(head, 'type')), 'cat': unq(field(head, 'statusCategory')),
                    'status': unq(field(head, 'status')).lower(),
                    'prio': unq(field(head, 'priority')), 'labels': labels, 'ver': fixv, 'sector': unq(field(head, 'sector')),
                    'created': unq(field(head, 'created'))[:10]})

is_open = lambda t: t['cat'] in ('To Do', 'In Progress')
if os.environ['IB_UNPLACED'] == '1':
    pending, declared, cur = set(), [], None
    if os.environ['IB_STATE']:
        try:
            st = json.load(open(os.environ['IB_STATE']))
            pending = set(st['requests']['pending_keys'])
            declared, cur = list(st['versions']), st['current']
        except (OSError, ValueError, KeyError, TypeError) as e:
            sys.exit('intake-backfill: cannot read the state %s: %s' % (os.environ['IB_STATE'], e))
    since = os.environ['IB_SINCE']
    order = {v: i for i, v in enumerate(declared)}
    found = []
    for t in sorted((t for t in tickets if is_open(t) and t['type'] != 'Sub-task'), key=lambda t: int(t['key'].split('-')[1])):
        ls = t['labels']
        if t['ver']:
            if t['status'] == 'backlog' or 'backlog' in ls:
                found.append((t['key'], 'stale-label'))
            held = [order[v] for v in t['ver'] if v in order]
            if t['prio'] in ('High', 'Highest') and held and cur in order and min(held) > order[cur]:
                found.append((t['key'], 'serious-later'))
        elif not (t['status'] == 'backlog' or (t['status'] == 'to do' and 'backlog' in ls)):
            found.append((t['key'], 'pending' if t['key'] in pending else ('new' if since and t['created'] >= since else 'legacy')))
    n = lambda b: sum(1 for _, x in found if x == b)
    if os.environ['IB_LIST'] == '1':
        for k, b in found:
            print('%s\t%s' % (k, b))
    print(n('new'))
    print('pending=%d legacy=%d stale-label=%d serious-later=%d' % (n('pending'), n('legacy'), n('stale-label'), n('serious-later')))
    sys.exit(0)
active = {t['sector'] for t in tickets if current and current in t['ver'] and is_open(t) and t['sector'] and t['sector'] != 'null'}
LOW = re.compile(r'^(backlog|unscheduled|residual.*|stale|needs-standard|fu-.*|cr-deferred)$')

rows, skipped = [], 0
for t in sorted((t for t in tickets if is_open(t) and not t['ver'] and t['type'] != 'Sub-task'), key=lambda t: int(t['key'].split('-')[1])):
    ls = t['labels']
    # A label is not queue provenance. Reprint its reasoned request; the CLI deduplicates
    # a matching pending key/verb/destination, including one already claimed by the RM.
    proposed = [l[9:] for l in ls if l.startswith('proposed-') and l[9:] in [*open_versions, 'backlog']]
    scoped = [l[6:] for l in ls if l.startswith('scope-') and l[6:] in open_versions]
    low = t['status'] == 'backlog' or any(LOW.match(l) for l in ls)
    if proposed:
        r = (proposed[0], 'proposed-label')
    elif scoped:
        r = (scoped[0], 'scope-label')
    elif 'operator-directed' in ls:
        r = (current or 'backlog', 'operator-directed')
    elif t['type'] == 'Bug' and t['prio'] in ('High', 'Highest'):
        r = (current or 'backlog', 'high-bug')
    elif t['cat'] == 'In Progress':
        r = (current or 'backlog', 'in-progress')
    elif low:
        r = ('backlog', 'low-label')
    elif t['sector'] in active and t['prio'] in ('High', 'Highest'):
        r = (current or 'backlog', 'sector-active')
    else:
        r = ('backlog', 'no-signal')
    rows.append((t['key'], r[0], r[1]))

for k, v, b in rows:
    print('%s\t%s\t%s' % (k, v, b))
by_ver, by_basis = {}, {}
for _, v, b in rows:
    by_ver[v] = by_ver.get(v, 0) + 1
    by_basis[b] = by_basis.get(b, 0) + 1
fmt = lambda d: ' '.join('%s=%d' % kv for kv in sorted(d.items()))
print('# counts total=%d already-proposed-skipped=%d current=%s' % (len(rows), skipped, current or 'none'))
print('# counts by proposed: %s' % (fmt(by_ver) or 'none'))
print('# counts by basis: %s' % (fmt(by_basis) or 'none'))
if os.environ['IB_COMMANDS'] == '1':
    # The RM admits at most 20 current-version moves per run. Print one bounded batch,
    # not an executable loop or an override; the chief waits for it to drain before the next.
    print('# review release request/ruling history before running: an already-ruled BACKLOG key can reappear; mirror-only planning does not check signed history')
    print('# commands batch=%d/%d max-keys=20; drain this batch before filing the next; keep this mirror snapshot for stable offsets' % (batch, max(1, (len(rows) + 19) // 20)))
    for k, v, b in rows[(batch - 1) * 20:batch * 20]:
        print('jira edit %s --add-labels %s' % (k, shlex.quote('proposed-' + v)))
        print('jira release request %s --verb INTAKE --key %s --to %s --why "backfill: %s"' % (shlex.quote(release), k, shlex.quote(v), b))
PY
