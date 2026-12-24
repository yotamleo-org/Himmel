#!/usr/bin/env python3
"""fill_order.py: the one parser and the one writer of the fill-order record.

The record is one append-only JSONL file, one full revision per line:

    {"rev": 2, "prev": "<sha256 of line 1's bytes, '' on line 1>", "confirm": "<12 hex>", "at": ..., "by": ...,
     "decision": 1833, "words": "<operator words>", "yes": "<operator yes>",
     "plan": {"buckets": [...]}, "overlay": null | {"kind": ..., "title": ..., "opened": ..., "buckets": [...]}}

A bucket is {"id", "title", "waves": [[KEY, ...], ...], "hold": wake | [wake, ...]}; a wake is `operator` (lifted only by
a new revision) or `bucket:<id>` (fires when every key of that bucket is done by the caller's done rule).

Library: load(path, done) returns an Order (rev, rank, parked, overlay, plan, warn, state). It is the only reader.
Optional tracks are a nonempty ordered array of {id, title, kind: ordered|parallel,
rank?: nonnegative integer, keys?: [...], epics?: [...], sectors?: [...],
labels?: [...], default?: true}. Rank is for display, independent of bucket rank.
CLI: show, propose, apply, check-tracks --version V, export-json [--tickets-json FILE]. Supply an array
of {key, epic?, sector?, labels?: [...]} for the desired open-ticket snapshot.
Placements map keys to track IDs or null for uncovered tickets.

Exit: 0 ok; 1 invalid candidate or ticket snapshot, or an open ticket with no track; 2 usage; 3 confirm code does not match; 4 the line landed but a later step failed
(commit, doc); 5 the record is stale or unreadable,
or the mirror cannot be read or has no ticket of the version.
"""
import argparse
import datetime
import fcntl
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

KEY_RE = re.compile(r'[A-Z][A-Z0-9]*-[0-9]+')
ID_RE = re.compile(r'[a-z0-9][a-z0-9_-]*')
DATE_RE = re.compile(r'[0-9]{4}-[0-9]{2}-[0-9]{2}')
KINDS = ('emergency', 'hotfix', 'pivot')
GIT_SCRUB = ('GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE', 'GIT_OBJECT_DIRECTORY', 'GIT_ALTERNATE_OBJECT_DIRECTORIES', 'GIT_PREFIX',
             'GIT_IMPLICIT_WORK_TREE', 'GIT_GRAFT_FILE', 'GIT_REPLACE_REF_BASE', 'GIT_SHALLOW_FILE', 'GIT_CONFIG', 'GIT_CONFIG_PARAMETERS', 'GIT_CONFIG_COUNT')
LINE_FIELDS = {'rev', 'prev', 'confirm', 'at', 'by', 'decision', 'words', 'yes', 'plan', 'overlay'}


def candidate_fields(rec):
    return {k: rec[k] for k in ('plan', 'overlay', 'tracks') if k in rec}


class Order:
    """What a record says: state is absent, ok, stale (the newest line before the first bad line is in force) or unreadable."""

    def __init__(self, path):
        self.path = path
        self.state = 'absent'
        self.rev = 0
        self.tip = ''
        self.plan = {'buckets': []}
        self.overlay = None
        self.tracks = []
        self.rank = {}
        self.parked = {}
        self.held = {}
        self.warn = ''

    def place_ticket(self, ticket):
        """First track in record order wins within each specificity level."""
        for field, value in (('keys', ticket['key']), ('epics', ticket.get('epic')),
                             ('sectors', ticket.get('sector'))):
            for track in self.tracks:
                if value in track.get(field, ()):
                    return track['id']
        for track in self.tracks:
            if any(label in track.get('labels', ()) for label in ticket.get('labels', [])):
                return track['id']
        return next((t['id'] for t in self.tracks if t.get('default')), None)


def resolve_tracks(order, tickets):
    if not isinstance(tickets, list):
        raise ValueError('tickets must be an array')
    placements = {}
    for ticket in tickets:
        if not isinstance(ticket, dict) or not isinstance(ticket.get('key'), str) or not KEY_RE.fullmatch(ticket['key']):
            raise ValueError('each ticket needs a valid key')
        key = ticket['key']
        if key in placements:
            raise ValueError('duplicate ticket ' + key)
        if any(ticket.get(f) is not None and not isinstance(ticket[f], str) for f in ('epic', 'sector')):
            raise ValueError('expected epic and sector strings for ' + key)
        labels = ticket.get('labels', [])
        if not isinstance(labels, list) or not all(isinstance(v, str) for v in labels):
            raise ValueError('expected a labels array of strings for ' + key)
        placements[key] = order.place_ticket(ticket)
    return placements


def real_date(text):
    try:
        datetime.date.fromisoformat(text)
    except ValueError:
        return False
    return True


def canonical(cand):
    return json.dumps(candidate_fields(cand), sort_keys=True, separators=(',', ':'), ensure_ascii=False)


def confirm_code(rev_in_force, cand):
    return hashlib.sha256(('%d\n%s' % (rev_in_force, canonical(cand))).encode('utf-8')).hexdigest()[:12]


def all_buckets(cand):
    ov = cand['overlay']
    return (ov['buckets'] if ov else []) + cand['plan']['buckets']


def bucket_keys(bucket):
    return [k for wave in bucket['waves'] for k in wave]


def wakes_of(bucket):
    hold = bucket.get('hold')
    if hold is None:
        return []
    return [hold] if isinstance(hold, str) else list(hold)


def check_tracks(tracks):
    if not isinstance(tracks, list) or not tracks:
        return ['tracks must be a non-empty array']
    rules = ('keys', 'epics', 'sectors', 'labels')
    fields = {'id', 'title', 'kind', 'rank', 'default', *rules}
    ids = set()
    default = None
    for t in tracks:
        if not isinstance(t, dict) or set(t) - fields:
            return ['invalid track object or unknown field']
        tid = t.get('id')
        if not isinstance(tid, str) or not ID_RE.fullmatch(tid):
            return ['invalid track id']
        if tid in ids:
            return ['duplicate track id ' + tid]
        ids.add(tid)
        if not isinstance(t.get('title'), str) or not t['title'].strip():
            return ['missing title for track ' + tid]
        if t.get('kind') not in ('ordered', 'parallel'):
            return ['invalid track kind for ' + tid]
        if 'rank' in t and (type(t['rank']) is not int or t['rank'] < 0):
            return ['invalid rank for track ' + tid]
        if 'default' in t:
            if t['default'] is not True or default:
                return ['only one track may specify default: true']
            default = tid
        for rule in rules:
            if rule not in t:
                continue
            values = t[rule]
            if not isinstance(values, list) or not values or not all(
                    isinstance(v, str) and v.strip() == v and v and
                    (rule not in ('keys', 'epics') or KEY_RE.fullmatch(v)) for v in values):
                return ['invalid %s for track %s' % (rule, tid)]
    return []


def check_candidate(cand):
    if not isinstance(cand, dict) or set(cand) - {'tracks'} != {'plan', 'overlay'}:
        return ['a candidate has plan, overlay and optional tracks']
    errs = check_tracks(cand['tracks']) if 'tracks' in cand else []
    plan, ov = cand['plan'], cand['overlay']
    if not isinstance(plan, dict) or set(plan) != {'buckets'} or not isinstance(plan['buckets'], list):
        return ['plan is an object with exactly a buckets list']
    if ov is not None:
        if not isinstance(ov, dict):
            return ['overlay is null or one object: a revision holds at most one overlay']
        if set(ov) != {'kind', 'title', 'opened', 'buckets'} or not isinstance(ov['buckets'], list):
            return ['overlay has exactly kind, title, opened and buckets']
        if ov['kind'] not in KINDS:
            errs.append('overlay kind %r is none of %s' % (ov['kind'], ', '.join(KINDS)))
        if not isinstance(ov['title'], str) or not ov['title'].strip():
            errs.append('overlay title is empty')
        if not isinstance(ov['opened'], str) or not DATE_RE.fullmatch(ov['opened']) or not real_date(ov['opened']):
            errs.append('overlay opened is not a YYYY-MM-DD date')
    ids, keys, by_id = set(), set(), {}
    buckets = all_buckets(cand)
    for b in buckets:
        if not isinstance(b, dict) or not {'id', 'title', 'waves'} <= set(b) or not set(b) <= {'id', 'title', 'waves', 'hold'}:
            errs.append('a bucket has id, title, waves and an optional hold')
            continue
        bid = b['id']
        if not isinstance(bid, str) or not ID_RE.fullmatch(bid):
            errs.append('bucket id %r is not a lower-case id' % (bid,))
            continue
        if bid in ids:
            errs.append('duplicate bucket id %s' % bid)
        ids.add(bid)
        by_id[bid] = b
        if not isinstance(b['title'], str) or not b['title'].strip():
            errs.append('bucket %s has no title' % bid)
        waves = b['waves']
        if not isinstance(waves, list) or not all(isinstance(w, list) for w in waves):
            errs.append('bucket %s waves is not a list of lists' % bid)
            b = dict(b, waves=[])
            by_id[bid] = b
            continue
        for k in bucket_keys(b):
            if not isinstance(k, str) or not KEY_RE.fullmatch(k):
                errs.append('%r in bucket %s is no ticket key' % (k, bid))
            elif k in keys:
                errs.append('duplicate key %s (bucket %s)' % (k, bid))
            else:
                keys.add(k)
    edges = {}
    for b in buckets:
        if not isinstance(b, dict) or not isinstance(b.get('id'), str) or b['id'] not in by_id:
            continue
        bid = b['id']
        hold = b.get('hold')
        if hold is not None and not (isinstance(hold, str) or (isinstance(hold, list) and hold and all(isinstance(w, str) for w in hold))):
            errs.append('bucket %s hold is a wake or a non-empty list of wakes' % bid)
            continue
        for w in wakes_of(b):
            if w == 'operator':
                continue
            m = re.fullmatch(r'bucket:([a-z0-9][a-z0-9_-]*)', w)
            if not m:
                errs.append('bad wake %r in bucket %s: a wake is operator or bucket:<id>' % (w, bid))
            elif m[1] not in by_id:
                errs.append('bad wake %s in bucket %s: no such bucket' % (w, bid))
            else:
                edges.setdefault(bid, []).append(m[1])
                if not bucket_keys(by_id[m[1]]):
                    errs.append('bucket %s is named by a wake and has no key' % m[1])
    state = {}

    def walk(node, path):
        state[node] = 1
        for nxt in edges.get(node, []):
            if state.get(nxt) == 1:
                errs.append('wake cycle through %s' % ', '.join(path[path.index(nxt):] + [nxt] if nxt in path else [node, nxt]))
            elif nxt not in state:
                walk(nxt, path + [nxt])
        state[node] = 2

    for start in sorted(edges):
        if start not in state:
            walk(start, [start])
    try:
        canonical(cand).encode('utf-8')
    except (TypeError, ValueError):
        errs.append('the candidate holds text that cannot be encoded')
    return list(dict.fromkeys(errs))


def compute(cand, done):
    """(rank, parked, held) for a valid candidate under the caller's done rule."""
    by_id = {b['id']: b for b in all_buckets(cand)}
    rank, parked, held = {}, {}, {}
    ov = cand['overlay']
    for level, buckets in ((0, ov['buckets'] if ov else []), (1, cand['plan']['buckets'])):
        for bi, b in enumerate(buckets):
            for wi, wave in enumerate(b['waves']):
                for pi, key in enumerate(wave):
                    rank[key] = (level, bi, wi, pi)
            open_wakes = []
            for w in wakes_of(b):
                if w == 'operator':
                    open_wakes.append(w)
                else:
                    target = by_id[w[len('bucket:'):]]
                    if not all(done(k) for k in bucket_keys(target)):
                        open_wakes.append(w)
            if open_wakes:
                held[b['id']] = open_wakes
                for key in bucket_keys(b):
                    parked[key] = (b['id'], 'waits on ' + ' and '.join(open_wakes))
    return rank, parked, held


def check_line(text, n, prev_hash):
    """(error, record): the first reason this line is no valid revision n after prev_hash, or the parsed record."""
    try:
        return parse_line(text, n, prev_hash)
    except (TypeError, ValueError, KeyError, AttributeError, RecursionError):
        return 'malformed line', None


def parse_line(text, n, prev_hash):
    try:
        rec = json.loads(text)
    except ValueError:
        return 'not JSON', None
    if not isinstance(rec, dict) or set(rec) - {'tracks'} != LINE_FIELDS:
        return 'not a revision line (fields: %s)' % ', '.join(sorted(LINE_FIELDS)), None
    if type(rec['rev']) is not int or rec['rev'] != n:
        return 'rev is %r, want %d' % (rec['rev'], n), None
    if rec['prev'] != prev_hash:
        return 'prev does not match the line before', None
    if not isinstance(rec['decision'], int) or isinstance(rec['decision'], bool) or rec['decision'] < 1:
        return 'decision is no positive number', None
    for f in ('at', 'by', 'words', 'yes'):
        if not isinstance(rec[f], str) or not rec[f].strip():
            return '%s is empty' % f, None
    errs = check_candidate(candidate_fields(rec))
    if errs:
        return errs[0], None
    if rec['confirm'] != confirm_code(n - 1, rec):
        return 'confirm does not recompute from its candidate', None
    return None, rec


def load(path, done=None):
    done = done or (lambda key: False)
    o = Order(path)
    try:
        with open(path, 'rb') as fh:
            raw = fh.read()
    except FileNotFoundError:
        return o
    except OSError as e:
        o.state, o.warn = 'unreadable', 'cannot read the record: %s' % e
        return o
    rows = raw.split(b'\n')
    if rows and rows[-1] == b'':
        rows.pop()
    prev, good, bad = '', None, False
    for n, row in enumerate(rows, 1):
        try:
            err, rec = check_line(row.decode('utf-8'), n, prev)
        except UnicodeDecodeError:
            err, rec = 'not UTF-8', None
        if err:
            o.warn = 'line %d: %s' % (n, err)
            bad = True
            break
        good, prev = rec, hashlib.sha256(row).hexdigest()
    if good is None:
        o.state = 'unreadable'
        o.warn = o.warn or 'the file holds no line'
        return o
    o.state = 'stale' if bad else 'ok'
    o.rev, o.tip, o.plan, o.overlay = good['rev'], prev, good['plan'], good['overlay']
    o.tracks = good.get('tracks', [])
    o.rank, o.parked, o.held = compute(good, done)
    return o


def mirror_dir(key):
    return os.environ.get('HOLDS_MIRROR') or os.path.join(os.path.expanduser('~'), '.himmel', 'state', 'jira-mirror', key.split('-')[0])


def mirror_title(key):
    try:
        with open(os.path.join(mirror_dir(key), key + '.md'), encoding='utf-8', errors='replace') as fh:
            for i, line in enumerate(fh):
                if line.startswith('# %s: ' % key):
                    return line.rstrip('\n')[len('# %s: ' % key):]
                if i > 60:
                    break
    except OSError:
        pass  # swallow-ok: no mirror file names no title; the key still prints
    return ''


def mirror_has(key):
    return os.path.exists(os.path.join(mirror_dir(key), key + '.md'))


def mirror_errors(cand):
    by_id = {b['id']: b for b in all_buckets(cand)}
    errs = []
    for b in all_buckets(cand):
        for w in wakes_of(b):
            if w.startswith('bucket:') and w[len('bucket:'):] in by_id:
                for k in bucket_keys(by_id[w[len('bucket:'):]]):
                    if not mirror_has(k):
                        errs.append('%s is not in the mirror (bucket %s is named by a wake, so it could never fire)' % (k, w[len('bucket:'):]))
    return list(dict.fromkeys(errs))


def render(head, cand, held, show_keys, done):
    lines = [head]
    ov = cand['overlay']

    def bucket_lines(buckets):
        for b in buckets:
            n_keys = len(bucket_keys(b))
            text = '  bucket %s "%s": %d wave%s, %d key%s' % (b['id'], b['title'], len(b['waves']), '' if len(b['waves']) == 1 else 's', n_keys, '' if n_keys == 1 else 's')
            if b['id'] in held:
                text += ', held (waits on %s)' % ' and '.join(held[b['id']])
            lines.append(text)
            if show_keys:
                for wi, wave in enumerate(b['waves'], 1):
                    for key in wave:
                        title = mirror_title(key)
                        lines.append('    w%d %s%s%s' % (wi, key, ' ' + title if title else '', ' (done)' if done(key) else ''))

    if ov:
        lines.append('overlay: %s "%s" (opened %s)' % (ov['kind'], ov['title'], ov['opened']))
        bucket_lines(ov['buckets'])
    else:
        lines.append('overlay: none')
    lines.append('plan:' if cand['plan']['buckets'] else 'plan: no buckets')
    bucket_lines(cand['plan']['buckets'])
    for track in cand.get('tracks', []):
        lines.append('track: ' + json.dumps(track, sort_keys=True, ensure_ascii=False))
    return '\n'.join(lines)


def change_list(cur, cand, done):
    out = []
    if cur.tracks != cand.get('tracks', []):
        out.append('tracks replaced' if 'tracks' in cand else 'all tracks removed')
    old_ov, new_ov = cur.overlay, cand['overlay']
    if old_ov is None and new_ov is not None:
        out.append('overlay opens: %s "%s"' % (new_ov['kind'], new_ov['title']))
    elif old_ov is not None and new_ov is None:
        out.append('overlay ends (was %s "%s"): its unfinished keys converge back to the plan' % (old_ov['kind'], old_ov['title']))
    elif old_ov is not None and (old_ov['kind'], old_ov['title'], old_ov['opened']) != (new_ov['kind'], new_ov['title'], new_ov['opened']):
        out.append('overlay replaced: %s "%s" converges back, %s "%s" opens' % (old_ov['kind'], old_ov['title'], new_ov['kind'], new_ov['title']))
    if old_ov is not None and (new_ov is None or (old_ov['kind'], old_ov['title'], old_ov['opened']) != (new_ov['kind'], new_ov['title'], new_ov['opened'])):
        plan_of = {k: b['id'] for b in cand['plan']['buckets'] for k in bucket_keys(b)}
        ov_of = {k: b['id'] for b in (new_ov['buckets'] if new_ov else []) for k in bucket_keys(b)}
        for key in sorted((k for b in old_ov['buckets'] for k in bucket_keys(b)), key=lambda k: cur.rank.get(k, (9,))):
            if done(key):
                continue
            if key in plan_of:
                out.append('%s lands in plan bucket %s' % (key, plan_of[key]))
            elif key in ov_of:
                out.append('%s lands in overlay bucket %s' % (key, ov_of[key]))
            else:
                out.append("%s lands at today's version rank" % key)
    new_rank = compute(cand, done)[0]
    old_keys, new_keys = set(cur.rank), set(new_rank)
    moved = sorted((k for k in old_keys & new_keys if cur.rank[k] != new_rank[k]), key=lambda k: new_rank[k])
    if moved:
        out.append('%d key%s change place in the order: %s' % (len(moved), '' if len(moved) == 1 else 's', ', '.join(moved[:12]) + (' and more' if len(moved) > 12 else '')))
    if old_keys - new_keys:
        out.append('leave the record: %s' % ', '.join(sorted(old_keys - new_keys)))
    if new_keys - old_keys:
        out.append('join the record: %s' % ', '.join(sorted(new_keys - old_keys)))
    new_parked = compute(cand, done)[1]
    for key in sorted(k for k in cur.parked if k not in new_parked and not done(k)):
        out.append('%s held, now released' % key)
    for key in sorted(k for k in new_parked if k not in cur.parked and not done(k)):
        out.append('%s newly held: bucket %s (%s)' % (key, new_parked[key][0], new_parked[key][1]))
    for level, label in ((0, 'overlay'), (1, 'plan')):
        old_ids = [b['id'] for b in ((cur.overlay['buckets'] if cur.overlay else []) if level == 0 else cur.plan['buckets'])]
        new_ids = [b['id'] for b in ((new_ov['buckets'] if new_ov else []) if level == 0 else cand['plan']['buckets'])]
        if old_ids != new_ids and (old_ids or new_ids):
            out.append('%s bucket order: %s to %s' % (label, ', '.join(old_ids) or 'none', ', '.join(new_ids) or 'none'))
    return out or ['no change in order or holds']


def repair_hint(o):
    repo = os.path.dirname(o.path) or '.'
    return 'repair: git -C %s log -p -- %s, then restore the file from the last good commit' % (repo, o.path)


def die(code, msg):
    sys.stderr.write('fill_order: %s\n' % msg)
    sys.exit(code)


def read_candidate(path):
    try:
        with open(path, encoding='utf-8') as fh:
            return json.load(fh)
    except (OSError, ValueError) as e:
        die(1, 'the candidate %s is no JSON: %s' % (path, e))


def refuse_unless_ok(o):
    if o.state in ('stale', 'unreadable'):
        die(5, 'the record %s is %s (%s); %s' % (o.path, o.state, o.warn, repair_hint(o)))


def cmd_export(args, done):
    order = load(args.path, done)
    refuse_unless_ok(order)
    tickets = read_candidate(args.tickets_json) if args.tickets_json is not None else []
    try:
        placements = resolve_tracks(order, tickets)
    except ValueError as e:
        die(1, str(e))
    print(json.dumps(dict(state=order.state, rev=order.rev, plan=order.plan, overlay=order.overlay,
                          tracks=order.tracks, placements=placements), sort_keys=True))
    return 0


def mirror_tickets(directory, version):
    """(tagged, tickets): how many mirrored tickets carry the version, and the open ones in export-json's ticket shape."""
    tagged, tickets = 0, []
    for name in sorted(os.listdir(directory)):
        if not (name.endswith('.md') and KEY_RE.fullmatch(name[:-len('.md')])):
            continue
        with open(os.path.join(directory, name), encoding='utf-8') as fh:
            head, end, _ = fh.read().partition('\n---\n')
        rows = dict(row.split(': ', 1) for row in head.split('\n') if ': ' in row and not row.startswith(' '))
        missing = [k for k in ('statusCategory', 'fixVersions') if k not in rows]
        if missing or not end:
            raise ValueError('%s has no %s line' % (name, missing[0] if missing else 'closing ---'))
        front = {k: json.loads(rows.get(k, 'null')) for k in ('statusCategory', 'fixVersions', 'parent', 'sector', 'labels')}
        if not isinstance(front['fixVersions'], list):
            raise ValueError('%s: fixVersions is not a list' % name)
        if version in front['fixVersions']:
            tagged += 1
            if front['statusCategory'] != 'Done':
                tickets.append({'key': name[:-len('.md')], 'epic': front['parent'], 'sector': front['sector'],
                                'labels': front['labels'] or []})
    return tagged, tickets


def cmd_check_tracks(args, done):
    order = load(args.path, done)
    if order.state != 'ok':
        die(5, 'the record %s is %s (%s), so no ticket was checked' % (args.path, order.state, order.warn or 'no record'))
    project = os.environ.get('JIRA_PROJECT_KEY', '')
    if not project and not os.environ.get('HOLDS_MIRROR'):
        die(2, 'set JIRA_PROJECT_KEY to name the mirror to check')
    directory = mirror_dir(project)
    try:
        tagged, tickets = mirror_tickets(directory, args.version)
        placements = resolve_tracks(order, tickets)
    except (OSError, ValueError, TypeError) as e:
        die(5, 'the mirror %s cannot be read: %s' % (directory, e))
    if not tagged:
        die(5, 'no ticket in %s carries %s, so nothing was checked' % (directory, args.version))
    missing = sorted((k for k, track in placements.items() if track is None), key=lambda k: int(k.rsplit('-', 1)[1]))
    if missing:
        print('no track: %s' % ' '.join(missing))
        print('%d of %d open %s tickets have no track in r%d' % (len(missing), len(tickets), args.version, order.rev))
        return 1
    print('%d open %s tickets, all on a track (r%d)' % (len(tickets), args.version, order.rev))
    return 0


def cmd_show(args, done):
    o = load(args.path, done)
    if args.line:
        if o.state == 'ok':
            print('fill-order: %s r%d' % (o.path, o.rev))
        elif o.state == 'stale':
            print('fill-order: %s r%d stale' % (o.path, o.rev))
        elif o.state == 'unreadable':
            print('fill-order: %s r? unreadable' % o.path)
        return 0
    if o.state == 'absent':
        print('no fill-order record at %s' % o.path)
        return 0
    if o.state in ('stale', 'unreadable'):
        sys.stderr.write('fill_order: the record is %s (%s); %s\n' % (o.state, o.warn, repair_hint(o)))
    if o.state == 'unreadable':
        print('fill-order unreadable: %s' % o.path)
        return 0
    print(render('fill-order r%d %s%s' % (o.rev, o.path, ' (stale)' if o.state == 'stale' else ''), {'plan': o.plan, 'overlay': o.overlay, 'tracks': o.tracks}, o.held, args.keys, done))
    return 0


def checked_candidate(path):
    cand = read_candidate(path)
    errs = check_candidate(cand)
    if not errs:
        errs = mirror_errors(cand)
    if errs:
        for e in errs:
            sys.stderr.write('fill_order: invalid candidate: %s\n' % e)
        sys.exit(1)
    return cand


def cmd_propose(args, done):
    cur = load(args.path, done)
    refuse_unless_ok(cur)
    cand = checked_candidate(args.from_file)
    _, _, held = compute(cand, done)
    print(render('read-back: r%d proposed over %s (%s)' % (cur.rev + 1, 'r%d' % cur.rev if cur.rev else 'no record yet', args.path), cand, held, True, done))
    print('changes:')
    for line in change_list(cur, cand, done):
        print('  ' + line)
    print('confirm=%s' % confirm_code(cur.rev, cand))
    return 0


def read_nonempty(path, what):
    try:
        with open(path, encoding='utf-8') as fh:
            text = fh.read().rstrip('\n')
    except OSError as e:
        die(2, 'cannot read the %s file %s: %s' % (what, path, e))
    if not text.strip():
        die(2, 'the %s file %s is empty' % (what, path))
    return text


def set_doc_line(doc, line):
    try:
        with open(doc, encoding='utf-8') as fh:
            rows = fh.read().split('\n')
    except OSError as e:
        return 'cannot read %s: %s' % (doc, e)
    start = next((i for i, r in enumerate(rows) if r.strip() == '## Live state'), None)
    if start is None:
        rows = rows[:-1] if rows and rows[-1] == '' else rows
        rows += ['', '## Live state', '', line, '']
    else:
        end = next((i for i in range(start + 1, len(rows)) if rows[i].startswith('## ')), len(rows))
        hit = next((i for i in range(start + 1, end) if re.match(r'^\s*(?:[-*]\s+)?(?:\*\*)?fill-order:', rows[i])), None)
        if hit is not None:
            rows[hit] = line
        else:
            last = max((i for i in range(start + 1, end) if rows[i].strip()), default=start)
            rows.insert(last + 1, line)
    tmp = '%s.fill-order.%d.tmp' % (doc, os.getpid())
    try:
        with open(tmp, 'w', encoding='utf-8') as fh:
            fh.write('\n'.join(rows))
        os.replace(tmp, doc)
    except OSError as e:
        return 'cannot write %s: %s' % (doc, e)
    return ''


def cmd_apply(args, done):
    words = read_nonempty(args.words_file, 'words')
    yes = read_nonempty(args.yes_file, 'yes')
    if args.decision < 1:
        die(2, '--decision is a decision number, 1 or more')
    if not args.by.strip():
        die(2, '--by is empty: name the chief session that applies this')
    if args.doc and re.search(r'\s', args.path):
        die(2, 'the record path %s holds whitespace, which the doc line cannot carry: set HIMMEL_FILL_ORDER to a path without it' % args.path)
    pre = load(args.path, done)
    refuse_unless_ok(pre)
    cand = checked_candidate(args.from_file)
    if args.confirm != confirm_code(pre.rev, cand):
        die(3, 'the confirm code does not match this candidate against r%d: the candidate or the record changed since the read-back; run propose again' % pre.rev)
    os.makedirs(os.path.dirname(args.path) or '.', exist_ok=True)
    with open(args.path, 'a+b') as fh:
        fcntl.flock(fh, fcntl.LOCK_EX)
        cur = load(args.path, done)
        if cur.state == 'unreadable' and os.path.getsize(args.path) == 0 and pre.state == 'absent':
            cur = Order(args.path)
        refuse_unless_ok(cur)
        if (cur.rev, cur.tip) != (pre.rev, pre.tip):
            die(3, 'the record moved to r%d while this apply ran; run propose again' % cur.rev)
        rec = {'rev': cur.rev + 1, 'prev': cur.tip, 'confirm': args.confirm,
               'at': datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'), 'by': args.by,
               'decision': args.decision, 'words': words, 'yes': yes, **cand}
        text = json.dumps(rec, separators=(',', ':'), ensure_ascii=False)
        size = os.path.getsize(args.path)
        if size:
            with open(args.path, 'rb') as rd:
                rd.seek(size - 1)
                if rd.read(1) != b'\n':
                    fh.write(b'\n')
        fh.write((text + '\n').encode('utf-8'))
        fh.flush()
        os.fsync(fh.fileno())
        problems = []
        if args.doc:
            err = set_doc_line(args.doc, 'fill-order: %s r%d' % (args.path, rec['rev']))
            if err:
                problems.append('the doc line was not written (%s)' % err)
        repo = os.path.dirname(args.path) or '.'
        msg = 'fill-order r%d (decision %d)' % (rec['rev'], rec['decision'])
        env = {k: v for k, v in os.environ.items() if k not in GIT_SCRUB}
        env['GIT_TERMINAL_PROMPT'] = '0'
        try:
            top = subprocess.run(['git', '-C', repo, 'rev-parse', '--show-toplevel'], capture_output=True, text=True, env=env)
            if top.returncode != 0:
                problems.append('%s is in no git repo, so nothing was committed' % repo)
            else:
                root = top.stdout.strip()
                rel = os.path.relpath(os.path.realpath(args.path), os.path.realpath(root))
                rerun = 'git -C %s add -- %s && git -C %s commit -m %s -- %s' % (shlex.quote(root), shlex.quote(rel), shlex.quote(root), shlex.quote(msg), shlex.quote(rel))
                added = subprocess.run(['git', '-C', root, 'add', '--', rel], capture_output=True, text=True, env=env)
                committed = added if added.returncode != 0 else subprocess.run(['git', '-C', root, 'commit', '-m', msg, '--', rel], capture_output=True, text=True, env=env)
                if committed.returncode != 0:
                    said = ((committed.stderr or committed.stdout).strip().splitlines() or ['no message'])[-1]
                    problems.append('the commit failed (%s); re-run: %s' % (said, rerun))
        except OSError as e:
            problems.append('git could not run (%s), so nothing was committed' % e)
    print('fill-order: r%d applied (decision %d) %s' % (rec['rev'], rec['decision'], args.path))
    if problems:
        die(4, 'r%d is in force, but %s' % (rec['rev'], '; '.join(problems)))
    return 0


def main(argv):
    ap = argparse.ArgumentParser(prog='fill_order.py')
    sub = ap.add_subparsers(dest='verb', required=True)
    e = sub.add_parser('export-json')
    e.add_argument('--path', required=True)
    e.add_argument('--tickets-json')
    c = sub.add_parser('check-tracks')
    c.add_argument('--path', required=True)
    c.add_argument('--version', required=True)
    s = sub.add_parser('show')
    s.add_argument('--path', required=True)
    s.add_argument('--line', action='store_true')
    s.add_argument('--keys', action='store_true')
    p = sub.add_parser('propose')
    p.add_argument('--path', required=True)
    p.add_argument('--from', dest='from_file', required=True)
    a = sub.add_parser('apply')
    a.add_argument('--path', required=True)
    a.add_argument('--from', dest='from_file', required=True)
    a.add_argument('--confirm', required=True)
    a.add_argument('--words-file', required=True)
    a.add_argument('--yes-file', required=True)
    a.add_argument('--decision', required=True, type=int)
    a.add_argument('--doc')
    a.add_argument('--by', default=os.environ.get('USER', 'unknown'))
    args = ap.parse_args(argv)
    import holds  # noqa: E402  the caller's done rule for the CLI is the mirror's
    done = holds.mirror_done
    return {'export-json': cmd_export, 'check-tracks': cmd_check_tracks, 'show': cmd_show, 'propose': cmd_propose, 'apply': cmd_apply}[args.verb](args, done)


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
