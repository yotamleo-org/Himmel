#!/usr/bin/env bash
# version-status-audit.sh — fails loudly when a ticket's status and fixVersion disagree.
# PLATFORM GUARD: the chief kit is Linux-only.
# Exit: 0 no RESET row, 1 a RESET row, 2 usage, 3 not fully audited, 4 the versions file is unreadable.
set -u

case "${1:-}" in
    -h|--help)
        cat <<'HELP'
version-status-audit.sh - tickets whose status and fixVersion disagree. It writes nothing.

usage: version-status-audit.sh [--mirror DIR] [--workers-from MANIFEST] [--owners "KEY ..."]

One row for each ticket: class, key, status, fixVersion, owner, then RESET, OWNED or UNKNOWN
(tab-separated); last vmismatch=<rows>. The active version is the earliest unreleased one. The classes:
  LATER-VERSION       started, but its version comes after the active one
  RELEASED-NOT-DONE   its version is released, the ticket is not Done; always RESET
  NO-VERSION          a started Task, Story or Bug without a version
  BLOCKER-NO-VERSION  without a version, and it blocks a ticket of the active version: give it that
                      version, it is not started; the status Backlog opts out
A live worker or an open pull request makes a row OWNED: move it into the active version.
UNKNOWN: no owner was found, but the workers or the pull requests could not be read, or there
is no worker manifest (--workers-from, WORKERS_FROM) and no --owners; the exit is then 3.

env:  WORKERS_FROM  the default of --workers-from
      VSA_REPO      owner/name whose pull requests are read (default: this checkout's origin)
exit: 0 no RESET row; 1 a RESET row; 2 usage (this help too, so it never reads as clean);
      3 not fully audited; 4 the versions file is unreadable
HELP
        exit 2 ;;
esac
# shellcheck source=../../lib/jira-project.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../lib/jira-project.sh"
mirror="$(jira_mirror_dir)"; workers_from="${WORKERS_FROM:-}"; owners=""
while [ $# -gt 0 ]; do
    case "$1" in
        --mirror) mirror="${2:-}"; shift 2 || exit 2 ;;
        --workers-from) workers_from="${2:-}"; shift 2 || exit 2 ;;
        --owners) owners="${2:-}"; shift 2 || exit 2 ;;
        *) echo 'usage: version-status-audit.sh [--mirror DIR] [--workers-from MANIFEST] [--owners "KEY ..."]' >&2; exit 2 ;;
    esac
done
VSA_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../../lib"
export VSA_MIRROR="$mirror" VSA_WORKERS_FROM="$workers_from" VSA_OWNERS="$owners" VSA_LIB

exec python3 -I - <<'PY'
import json, os, re, subprocess, sys


def manifest_workers(m):
    """The manifest's worker array: `workers`, else the pre-rename `legs` while legacy names are on.
    A legs-only manifest with legacy names off is unreadable (ValueError), never an empty fleet."""
    w = m.get('workers')
    if w is None and 'legs' in m:
        raise ValueError('fleet manifest carries the pre-rename legs array')
    return w or []


mirror = os.environ['VSA_MIRROR']
STARTED = {'in progress', 'in review', 'in ci'}

def fm_val(fm, name):
    m = re.search(r'^%s: (.*)$' % re.escape(name), fm, re.M)
    return m.group(1).strip().strip('"') if m else ''

def link_keys(fm, side):  # the keys under `links.<side>` of a mirror file
    m = re.search(r'^  %s: (.*)$' % side, fm, re.M)
    return re.findall(r'"([A-Z]+-\d+)"', m.group(1)) if m else []

try:
    names = sorted(n for n in os.listdir(mirror) if re.match(r'^[A-Z]+-\d+\.md$', n))
except OSError as e:
    print('version-status-audit: mirror unreadable (%s)' % e, file=sys.stderr); sys.exit(3)
if not names:
    print('version-status-audit: no tickets in %s' % mirror, file=sys.stderr); sys.exit(3)

def nat(v): return [int(x) if x.isdigit() else x for x in re.split(r'(\d+)', v)]
def vkey(v):  # a pre-release (v1.2.0-pre.1) orders before its release (v1.2.0)
    core, _, pre = v.partition('-')
    return (nat(core), 0 if pre else 1, nat(pre))
unreleased, released, known, archived_open = [], set(), set(), set()
vf = mirror.rstrip('/') + '.versions.tsv'
if not os.path.exists(vf):
    print('version-status-audit: versions file missing (%s)' % vf, file=sys.stderr); sys.exit(3)
try:
    vf_lines = open(vf, encoding='utf-8', errors='replace').read().splitlines()
except OSError as e:
    print('version-status-audit: versions file unreadable (%s)' % e, file=sys.stderr); sys.exit(4)
for line in vf_lines:
    p = line.split('\t')
    if len(p) < 2 or p[1].strip() not in ('true', 'false'):
        continue
    known.add(p[0])
    if p[0].startswith('zz-'):
        continue
    if p[1].strip() == 'true':
        released.add(p[0])
    elif len(p) > 3 and p[3].strip() == 'true':
        archived_open.add(p[0])
    else:
        unreleased.append(p[0])
if not known:
    print('version-status-audit: versions file empty or unparseable (%s)' % vf, file=sys.stderr); sys.exit(3)
unreleased.sort(key=vkey)
active = unreleased[0] if unreleased else None  # None: no LATER-VERSION row can exist

# owners: live workers and open PRs
owner = {}
for k in os.environ.get('VSA_OWNERS', '').split():
    owner.setdefault(k, 'worker:' + k)
workers_from = os.environ.get('VSA_WORKERS_FROM', '')
MARKER_RE = re.compile(r'^- \d{1,2}:\d{2} (LIVE|FINDING|RESOLVED|READY|BLOCKED|HALTED|WRAPPED|PARKED-BANK|PARKED-USAGE|RESUMED)\b')
workers_unknown = (bool(workers_from) and not os.path.isfile(workers_from)) or (not workers_from and not os.environ.get('VSA_OWNERS', '').split())  # manifest named but missing, or neither manifest nor owners: ownership coverage unknown
if workers_from and os.path.isfile(workers_from):
    try:
        for worker in manifest_workers(json.load(open(workers_from))):
            doc = worker.get('doc', '')
            try:
                lines = open(doc, encoding='utf-8', errors='replace').read().splitlines()
                unverified = ''
            except OSError:
                lines, unverified = [], '?'  # doc unreadable: still OWNED, never reset, but the owner is marked unverified
            marks = [m.group(1) for m in (MARKER_RE.match(l) for l in lines) if m]
            if marks and marks[-1] == 'WRAPPED':
                continue
            for k in re.findall(r'[A-Z]+-\d+', os.path.basename(doc)):
                owner.setdefault(k, 'worker:%s%s' % (worker.get('label', '?'), unverified))
    except (OSError, ValueError, AttributeError):
        workers_unknown = True
gh = os.environ.get('VSA_GH_CMD', 'gh')
gh_unknown = False


def repo_args():
    repo = os.environ.get('VSA_REPO', '')
    if not repo:
        try:
            url = subprocess.run(['git', '-C', os.path.join(os.environ['VSA_LIB'], '..', '..'), 'remote', 'get-url', 'origin'],
                                 capture_output=True, text=True, timeout=10).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            url = ''
        hit = re.search(r'github\.com[:/]([\w.-]+/[\w.-]+?)(?:\.git)?/?$', url)
        repo = hit.group(1) if hit else ''
    return ['--repo', repo] if repo else []


try:
    out = subprocess.run([gh, 'pr', 'list'] + repo_args() + ['--state', 'open', '--limit', '200', '--json', 'number,title,headRefName',
                          '--jq', '.[] | [.number, .title, .headRefName] | @tsv'],
                         capture_output=True, text=True, timeout=60, check=True).stdout
    if len(out.splitlines()) >= 200:
        print('version-status-audit: open PRs unknown (200-PR cap reached); OWNED rows may be missing')
        gh_unknown = True
    for line in out.splitlines():
        num = line.split('\t', 1)[0]
        for k in re.findall(r'[A-Za-z]+-\d+', line.split('\t', 1)[-1]):
            owner.setdefault(k.upper(), 'PR:' + num)
except (OSError, subprocess.SubprocessError):
    print('version-status-audit: open PRs unknown (gh read failed); OWNED rows may be missing')
    gh_unknown = True
if workers_unknown or gh_unknown:
    print('version-status-audit: ownership unknown; unowned started rows print UNKNOWN, not RESET')

rows, audited, skipped, badver = [], 0, 0, []
info = {}  # key -> (type, status, done, fixVersions, labels, blocks, blocked_by)
for n in names:
    try:
        m = re.match(r'^---\n(.*?)\n---\n', open(os.path.join(mirror, n), encoding='utf-8', errors='replace').read(), re.S)
    except OSError:
        m = None
    fm = m.group(1) if m else ''
    key, typ, status = fm_val(fm, 'key'), fm_val(fm, 'type'), fm_val(fm, 'status')
    if not (key and status):
        skipped += 1
        continue
    audited += 1
    done = fm_val(fm, 'statusCategory').lower() == 'done'
    vers = re.findall(r'"([^"]+)"', fm_val(fm, 'fixVersions'))
    started = status.lower() in STARTED
    for v in vers:
        if v not in known:
            badver.append('%s %s is not in the versions file' % (key, v))
        elif v in archived_open:
            badver.append('%s %s is an archived unreleased version' % (key, v))
    open_vers = [v for v in vers if v in unreleased]
    cls = None
    if open_vers:
        if started and active and all(vkey(v) > vkey(active) for v in open_vers):
            cls = 'LATER-VERSION'
    elif vers and all(v in released for v in vers):
        if not done:
            cls = 'RELEASED-NOT-DONE'
    elif not vers and started and typ in ('Task', 'Story', 'Bug'):
        cls = 'NO-VERSION'
    info[key] = (typ, status, done, vers, fm_val(fm, 'labels'), link_keys(fm, 'blocks'), link_keys(fm, 'blocked_by'))
    if cls:
        own = owner.get(key) if cls != 'RELEASED-NOT-DONE' else None
        rows.append((cls, key, status, ','.join(vers) or '-', own or 'none', 'OWNED' if own else ('UNKNOWN' if (workers_unknown or gh_unknown) and cls != 'RELEASED-NOT-DONE' else 'RESET')))

if not audited:
    print('version-status-audit: no ticket in %s has front matter' % mirror, file=sys.stderr); sys.exit(3)

# BLOCKER-NO-VERSION: an open versionless Task, Story or Bug that blocks an open ticket in the active
# version (either side of the link names it); the status Backlog opts out
if active:
    current_open = {k for k, v in info.items() if active in v[3] and not v[2]}
    blockers = {b for k in current_open for b in info[k][6]} | {k for k, v in info.items() if current_open.intersection(v[5])}
    have_row = {r[1] for r in rows}
    for key in blockers - have_row:
        typ, status, done, vers, labels, _, _ = info.get(key, ('', '', True, [], '', [], []))
        backlog = status.lower() == 'backlog' or (status.lower() == 'to do' and 'backlog' in re.findall(r'"([^"]+)"', labels))
        if done or vers or typ not in ('Task', 'Story', 'Bug') or backlog:
            continue
        own = owner.get(key)
        rows.append(('BLOCKER-NO-VERSION', key, status, '-', own or 'none', 'OWNED' if own else ('UNKNOWN' if workers_unknown or gh_unknown else 'RESET')))
rows.sort(key=lambda r: (r[0], int(r[1].split('-')[1])))
for r in rows:
    print('\t'.join(r))
print('vmismatch=%d' % len(rows))
if skipped:
    print('version-status-audit: %d mirror file(s) lack front matter and were not audited' % skipped, file=sys.stderr)
for b in badver:
    print('version-status-audit: %s' % b, file=sys.stderr)
if skipped or badver or workers_unknown or gh_unknown:
    sys.exit(3)
sys.exit(1 if any(r[5] == 'RESET' for r in rows) else 0)
PY
