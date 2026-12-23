#!/usr/bin/env bash
# trust-owner-sample.sh - the owner sampler of the 24-hour trust run (plan section 7 of the 24-hour trust run plan, sampler 1).
# READ-ONLY: it prints one JSON row per started ticket and writes nothing (no Jira, status, version,
# launch, ledger or doc).
#
#   trust-owner-sample.sh [--mirror DIR] [--bucket DIR] [--config-dir DIR]... [--now ISO]
#
# A started ticket is one the Jira mirror lists In Progress, In Review or IN CI. Row:
#   {ts, key, status, owner_kind, owner, proof, mirror_age_s, stale}
# owner_kind, the first that holds (a ticket's owner is only what is live, an open PR alone is not one):
#   worker    a fleet-manifest row whose doc names the ticket (attempt keys or the doc's own HIMMEL-<n> prefix) and
#             whose session id is proven by a live pid (session-pid.sh pid_proven_by_id: a recycled pid fails)
#   t3        that fleet row is bound to a T3 thread (`fleet-manifest.sh t3 set`; a `pending` thread binds nothing)
#   cloud     a cloud-sessions.tsv session of any age: no cloud-takeover done row, PR neither merged nor closed
#   peer      that fleet row is of lane `peer` (the peer session's own row)
#   chief-go  a chief doc (*chief*.md in the bucket) carries a READY bullet naming the ticket: the PR waits for that
#             chief's go
#   UNOWNED   none of the above
# mirror_age_s is the age of the mirror's last sync (.cursor.json lastSync beside or above the mirror dir, else the
# newest ticket file); stale is true past 15 minutes: a stale sample counts neither for nor against a sentence.
#
# An unreadable source (cloud PRs and status-events too) prints `UNKNOWN <what>` and exits 3 with no row at all,
# never a partial list that would call a held ticket UNOWNED, nor a dispatcher-style hold counted as an owner. Exit 2 usage.
#
# Defaults: --mirror the jira mirror dir; --bucket the handover bucket (handover_root, user_slug and the primary checkout name) (the fleet manifests,
# chief docs and cloud-sessions.tsv live there); --config-dir ~/.claude and ~/.claude-codex (the sessions/<pid>.json
# registries; at least one must be readable). Test seams: CLAUDE_SESSIONS_PROC (the pid proof's /proc), TRUST_OWNER_GH_CMD (gh).
#
# PLATFORM GUARD: the chief kit is Linux-only (the pid proof reads /proc). Needs jq, python3, node and gh.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=session-pid.sh
. "$HERE/session-pid.sh"

usage() {
    printf 'usage: trust-owner-sample.sh [--mirror DIR] [--bucket DIR] [--config-dir DIR]... [--now ISO]\n' >&2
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

mirror=""
bucket=""
now=""
cfgs=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        --mirror) [ "$#" -ge 2 ] || usage; mirror="$2"; shift 2 ;;
        --bucket) [ "$#" -ge 2 ] || usage; bucket="$2"; shift 2 ;;
        --config-dir) [ "$#" -ge 2 ] || usage; cfgs+=("$2"); shift 2 ;;
        --now) [ "$#" -ge 2 ] || usage; now="$2"; shift 2 ;;
        *) usage ;;
    esac
done
if [ -z "$mirror" ]; then
    # shellcheck source=../../lib/jira-project.sh
    . "$HERE/../../lib/jira-project.sh"
    mirror="$(jira_mirror_dir)"
fi
[ -n "$bucket" ] || bucket="$(default_bucket)" || bucket=""
[ "${#cfgs[@]}" -gt 0 ] || cfgs=("$HOME/.claude" "$HOME/.claude-codex")
[ -n "$now" ] || now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"  # gnu-ok: chief kit is Linux-only

unknown=()
ls "$mirror"/*.md >/dev/null 2>&1 || unknown+=("mirror")
manifests=()
for m in "$bucket"/*.fleet.json; do
    [ -f "$m" ] && manifests+=("$m")
done
docs=""
if [ "${#manifests[@]}" -eq 0 ]; then
    unknown+=("manifests")
else
    docs="$(jq -r 'if (.workers | type) == "array" then .workers[] | .doc? // empty else error("rows") end' "${manifests[@]}" 2>/dev/null | sort -u)" || unknown+=("manifests")  # swallow-ok: a jq failure is the UNKNOWN manifests answer
fi
[ -r "$bucket/cloud-sessions.tsv" ] || unknown+=("cloud-sessions")
sess_ok=0
for c in "${cfgs[@]}"; do
    [ -d "$c/sessions" ] && [ -r "$c/sessions" ] && sess_ok=1
done
[ "$sess_ok" -eq 1 ] || unknown+=("sessions")
if [ "${#unknown[@]}" -gt 0 ]; then
    for u in "${unknown[@]}"; do printf 'UNKNOWN %s\n' "$u"; done
    exit 3
fi

proven=""
for c in "${cfgs[@]}"; do
    [ -d "$c/sessions" ] || continue
    for sf in "$c/sessions"/*.json; do
        [ -f "$sf" ] || continue
        pid="$(basename "$sf" .json)"
        case "$pid" in '' | *[!0-9]*) continue ;; esac
        sid="$(jq -r '.sessionId // empty' "$sf" 2>/dev/null)" || continue  # swallow-ok: a session file that is not JSON proves nothing
        [ -n "$sid" ] || continue
        if pid_proven_by_id "$pid" "$sid" "$c" 2>/dev/null; then
            proven="$proven$sid $pid
"
        fi
    done
done
proofs=""
if [ -n "$proven" ] && [ -n "$docs" ]; then
    pargs=()
    while IFS= read -r sid; do
        [ -n "$sid" ] && pargs+=(-e "$sid")
    done <<EOF
$(printf '%s' "$proven" | cut -d' ' -f1)
EOF
    hits="$(printf '%s\n' "$docs" | tr '\n' '\0' | xargs -0 grep -l -F "${pargs[@]}" -- 2>/dev/null)" || :  # swallow-ok: xargs exits 123 when a grep batch found no match or met a gone doc; the matches are on stdout
    while IFS= read -r doc; do
        [ -n "$doc" ] || continue
        ids="$(doc_session_ids "$doc" 2>/dev/null)" || continue  # swallow-ok: a doc with no readable session ids owns nothing
        while IFS= read -r sid; do
            [ -n "$sid" ] || continue
            pid="$(printf '%s' "$proven" | awk -v s="$sid" '$1 == s { print $2; exit }')"
            if [ -n "$pid" ]; then
                proofs="$proofs$doc	$pid
"
                break
            fi
        done <<EOF
$ids
EOF
    done <<EOF
$hits
EOF
fi

gh_cmd="${TRUST_OWNER_GH_CMD:-}"
if [ -z "$gh_cmd" ]; then
    gh_cmd="$HERE/../../lib/gh-read.sh"
    [ -f "$gh_cmd" ] || gh_cmd=gh
fi

read -r -d '' PY <<'PYEOF' || true  # swallow-ok: read -d '' exits 1 at the end of the heredoc
import datetime, glob, json, os, re, subprocess, sys

IN_WORK = ('In Progress', 'In Review', 'IN CI')
STALE_AFTER = 15 * 60
KEY = re.compile(r'[A-Z][A-Z0-9_]*-\d+')
DOC_KEY = re.compile(r'^[A-Z][A-Z0-9_]*-\d+(?![\w])')
CLOUD_NODE = """import fs from 'node:fs';
import { pathToFileURL } from 'node:url';
const { evaluate, defaults } = await import(pathToFileURL(process.env.CL_MJS).href);
const input = JSON.parse(fs.readFileSync(0, 'utf8'));
const cfg = { ...defaults(), windowH: Infinity };
console.log(JSON.stringify(input.keys.map((e) => evaluate({ sessions: e.sessions, prs: e.prs, heads: null, legDocs: [], now: input.now, cfg }))));
"""


def unread(what):
    print('UNKNOWN %s' % what)
    sys.exit(3)


def utc(s):
    return datetime.datetime.fromisoformat(s.replace('Z', '+00:00')).astimezone(datetime.timezone.utc)


now = utc(os.environ['SO_NOW'])
mirror, bucket = os.environ['SO_MIRROR'], os.environ['SO_BUCKET']

started = {}
newest = 0.0
for f in glob.glob(os.path.join(mirror, '*.md')):
    newest = max(newest, os.path.getmtime(f))
    status = None
    with open(f, encoding='utf-8') as fh:
        lines = fh.read().split('\n')
    if lines and lines[0] == '---':
        for ln in lines[1:]:
            if ln == '---':
                break
            m = re.match(r'status:\s*"?([^"]*?)"?\s*$', ln)
            if m:
                status = m.group(1)
    key = os.path.basename(f)[:-3]
    if status in IN_WORK and KEY.fullmatch(key):
        started[key] = status
synced = None
for c in (os.path.join(mirror, '.cursor.json'), os.path.join(mirror, '..', '.cursor.json')):
    try:
        with open(c, encoding='utf-8') as fh:
            synced = utc(json.load(fh)['lastSync'])
        break
    except (OSError, ValueError, KeyError):
        continue
if synced is None:
    synced = datetime.datetime.fromtimestamp(newest, datetime.timezone.utc)
age = max(0, int((now - synced).total_seconds()))

RANK = {'worker': 0, 't3': 1, 'cloud': 2, 'peer': 3, 'chief-go': 4}
owners = {}


def own(key, kind, owner, proof):
    owners.setdefault(key, []).append((RANK[kind], kind, owner, proof))


proven = {}
for ln in os.environ['SO_PROOFS'].split('\n'):
    if '\t' in ln:
        d, pid = ln.split('\t', 1)
        proven[d] = pid
for mf in sorted(glob.glob(os.path.join(bucket, '*.fleet.json'))):
    with open(mf, encoding='utf-8') as fh:
        mdoc = json.load(fh)
    rows = mdoc.get('workers') or []
    for w in rows:
        doc = w.get('doc') or ''
        keys = set((w.get('attempt') or {}).get('keys') or [])
        m = DOC_KEY.match(os.path.basename(doc))
        if m:
            keys.add(m.group(0))
        label = w.get('label') or os.path.basename(doc)
        thread = w.get('t3_thread')
        for k in keys:
            if doc in proven:
                own(k, 'worker', label, 'pid %s proven by the doc session id' % proven[doc])
            if thread and thread != 'pending':
                own(k, 't3', thread, 'fleet row %s t3_kind=%s' % (os.path.basename(mf), w.get('t3_kind') or '-'))
            if w.get('lane') == 'peer':
                own(k, 'peer', label, 'fleet row %s lane=peer' % os.path.basename(mf))

def cloud_prs(key):
    try:
        out = subprocess.run([os.environ['SO_GH'], 'pr', 'list', '--repo', 'yotamleo-org/Himmel',  # env-literal-ok: the dispatcher's canonical slug
                              '--state', 'all', '--search', key, '--limit', '100', '--json',
                              'number,title,body,state,headRefName,createdAt,mergedAt,closedAt,comments'],
                             capture_output=True, text=True, timeout=20, check=True, env=dict(os.environ, GH_READ_TIMEOUT='19')).stdout
        prs = json.loads(out)
        if not isinstance(prs, list) or len(prs) >= 100:
            unread('cloud-prs')
        for p in prs:
            utc(p['createdAt'])
        return prs
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError, AttributeError):
        unread('cloud-prs')


def cloud_own():
    rows = {}
    with open(os.path.join(bucket, 'cloud-sessions.tsv'), encoding='utf-8', errors='replace') as fh:
        for ln in fh.read().split('\n'):
            cols = ln.split('\t')
            key = cols[1].strip().upper() if len(cols) >= 2 else ''
            if key in started:
                rows.setdefault(key, []).append((cols[2].strip() if len(cols) > 2 else '', cols[0].strip()))
    if not rows:
        return
    taken = set()
    try:
        with open(os.environ['SO_EVENTS'], encoding='utf-8', errors='replace') as fh:
            for ln in fh:
                try:
                    r = json.loads(ln)
                except ValueError:
                    continue
                if isinstance(r, dict) and r.get('event') == 'cloud-takeover' and r.get('result') == 'done':
                    taken.add((str(r.get('key', '')).upper(), str(r.get('session', ''))))
    except FileNotFoundError:
        pass
    except OSError:
        unread('status-events')
    keys, stamps = [], {}
    for key, sessions in sorted(rows.items()):
        live = []
        for sn, stamp in sessions:
            if (key, sn) in taken:
                continue
            try:
                at = datetime.datetime.fromisoformat(stamp.replace('Z', '+00:00')).timestamp() * 1000
            except (ValueError, OverflowError):
                unread('cloud-launch-time')
            stamps[(key, sn, at)] = stamp
            live.append(dict(ticket=key, session=sn, launched=at))
        if live:
            keys.append(dict(sessions=live, prs=cloud_prs(key)))
    if not keys:
        return
    try:
        got = subprocess.run(['node', '--input-type=module', '-e', CLOUD_NODE], input=json.dumps(dict(now=now.timestamp() * 1000, keys=keys)),
                             capture_output=True, text=True, timeout=30, check=True, env=dict(os.environ, CL_MJS=os.environ['SO_CL_MJS'])).stdout
        open_rows = [r for states in json.loads(got) for r in states]
        if len(open_rows) != sum(len(k['sessions']) for k in keys):
            unread('cloud-liveness')
        open_rows = [r for r in open_rows if r['state'] not in ('merged', 'closed')]
        for r in open_rows:
            own(r['ticket'], 'cloud', r['session'],
                'cloud-sessions.tsv row of %s, state %s' % (stamps[(r['ticket'], r['session'], r['launched'])], r['state']))
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
        unread('cloud-liveness')


cloud_own()

READY = re.compile(r'^\s*-\s+(?:\d{1,2}:\d{2}Z?\s+)?READY\b')
for cd in sorted(glob.glob(os.path.join(bucket, '*chief*.md'))):
    with open(cd, encoding='utf-8') as fh:
        for n, ln in enumerate(fh.read().split('\n'), 1):
            if READY.match(ln):
                for k in set(KEY.findall(ln)):
                    own(k, 'chief-go', os.path.basename(cd), 'READY bullet at line %d' % n)


def order(k):
    p, _, n = k.rpartition('-')
    return (p, int(n))


ts = now.strftime('%Y-%m-%dT%H:%M:%SZ')
for key in sorted(started, key=order):
    hit = sorted(owners.get(key, []))
    if hit:
        _, kind, owner, proof = hit[0]
    else:
        kind, owner, proof = 'UNOWNED', None, 'no live worker, t3 thread, cloud session, peer or READY bullet'
    print(json.dumps(dict(ts=ts, key=key, status=started[key], owner_kind=kind, owner=owner, proof=proof,
                          mirror_age_s=age, stale=age > STALE_AFTER)))
PYEOF

SO_NOW="$now" SO_MIRROR="$mirror" SO_BUCKET="$bucket" SO_PROOFS="$proofs" SO_GH="$gh_cmd" \
    SO_EVENTS="${TICKET_STATUS_STATE_DIR:-${HOME:-/tmp}/.himmel/state}/status-events.jsonl" \
    SO_CL_MJS="$HERE/cloud-liveness.mjs" python3 -I -c "$PY"
rc=$?
[ "$rc" -eq 0 ] || [ "$rc" -eq 3 ] || printf 'UNKNOWN sampler-error\n'
[ "$rc" -eq 0 ] || exit 3
