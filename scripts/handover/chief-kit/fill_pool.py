#!/usr/bin/env python3
# standalone-cli: chief — read the fill's pool by hand, read-only, before the fill command that imports it exists
"""The fleet fill's pool reader: runs the dispatcher once, reads its listing and returns typed candidates and summary lines.

fill_pool.py --doc DOC --workers-from MANIFEST --slack N [--unmanaged]
Exit: 0 the pool was read, 3 a STOP line was printed, 2 a usage error.
It reads no owed ledger and writes nothing. FILL_POOL_CMD names a script run in place of next-dispatchable.sh;
FLEET_FILL_POOL_DEADLINE is the read's bound in seconds (default 120).
"""
import argparse
import importlib.util
import os
import re
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
POOL_S_DEFAULT = 120
KEY_RE = re.compile(r'^[A-Z][A-Z0-9]*-[0-9]+$')
WHY_RE = re.compile(r'^# why (\S+) listed (.+) tier (\d+)$')
HELD_RE = re.compile(r'held by (?:fill-order r\d+: bucket|line) (\S+) \((.*)\)$')
FILL_ORDER_RE = re.compile(r'^(stale )?r(\d+) (.+?) overlay=(\S+)(?: (.*))?$')
CLOSE_TRACK_SUBS = ('LOST-DEFERRAL', 'PROOF-FAILED-ON-DONE', 'MERGED-PROOF-OWED', 'MERGED-NOT-CLOSED', 'CITED-DONE', 'IN-PROGRESS', 'PARTIAL-TODO')
FRESH_ROWS = ('LOCAL', 'LOCAL?', 'CLOUD')


class Pool:
    def __init__(self):
        self.stops = []
        self.warns = []
        self.candidates = []
        self.skips = []
        self.lines = []
        self.overlaps = []
        self.dispositions = {}
        self.fill_order = ''
        self.elapsed = 0.0

    def stop(self, code, detail=''):
        self.stops.append((code, detail))
        self.candidates, self.skips, self.lines, self.overlaps = [], [], [], []

    def render(self):
        out = []
        for tag, rows in (('STOP', self.stops), ('WARN', self.warns)):
            out += ['%s %s%s' % (tag, code, (' ' + detail) if detail else '') for code, detail in rows]
        for c in self.candidates:
            line = 'CAND %s %s %s row=%s track=%s wave=%s pos=%s files=%s tier=%s' % (
                c['key'], c['route'], c['shape'], c['row'], dash(c['track']), dash(c['wave']), dash(c['pos']), ','.join(c['files']) or '-', c['tier'])
            out.append(line + (' partial=' + ' | '.join(c['partial']) if c['partial'] else ''))
        out += ['SKIP %s %s' % skip for skip in self.skips]
        out += self.lines
        out += ['OVERLAP %s %s with %s' % o for o in self.overlaps]
        if self.fill_order:
            out.append('FILL-ORDER ' + self.fill_order)
        return out


def dash(value):
    return '-' if value is None else value


def pool_seconds():
    try:
        value = int(os.environ.get('FLEET_FILL_POOL_DEADLINE') or POOL_S_DEFAULT)
    except ValueError:
        return POOL_S_DEFAULT
    return value if value >= 1 else POOL_S_DEFAULT


def fill_order_module():
    spec = importlib.util.spec_from_file_location('fill_order', os.path.join(HERE, 'fill_order.py'))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def run_dispatcher(doc, manifest, slack):
    pool_s = pool_seconds()
    cmd = os.environ.get('FILL_POOL_CMD') or os.path.join(HERE, 'next-dispatchable.sh')
    argv = ['timeout', '-k', '2', str(pool_s + 5), 'bash', cmd, '--no-classify', '--priority-pool-only', '--dispositions', '--why',
            '--top', str(max(50, 2 * slack)), '--doc', doc, '--workers-from', manifest]
    env = dict(os.environ)
    env.update(NEXT_DISPATCH_GH_TIMEOUT='10', NEXT_DISPATCH_DEADLINE=str(pool_s), NEXT_DISPATCH_STALE_BUDGET='0')
    try:
        proc = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env, start_new_session=True)
    except OSError as e:
        return None, 'cannot run the pool command: %s' % e
    try:
        stdout, _ = proc.communicate(timeout=pool_s + 10)
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid, signal.SIGKILL)
        try:
            proc.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            pass
        return None, 'the pool command outlived its bound'
    if proc.returncode != 0:
        return None, 'the pool command exited %d' % proc.returncode
    return stdout.decode('utf-8', 'replace'), ''


def read_pool(doc, manifest, slack, managed=True):
    started = time.time()
    pool = Pool()
    text, why = run_dispatcher(doc, manifest, slack)
    if text is None:
        pool.stop('pool-unread', why)
    else:
        parse_listing(text, pool, managed)
    pool.elapsed = time.time() - started
    return pool


def proof_tail(fields, start):
    return len(fields) > start and (fields[-1] == 'proof' or fields[-1].startswith('proof-staging='))


def field_value(fields, name, start):
    for f in fields[start:]:
        if f.startswith(name + '='):
            return f[len(name) + 1:]
    return None


def parse_listing(text, pool, managed=True):
    lines = [ln for ln in text.split('\n') if ln]
    if not lines or lines[0].startswith(('# quota-pause', '# gh-stall')):
        return pool.stop('pool-unread', lines[0].split(' ', 2)[1] if lines else 'empty listing')
    if not lines[0].startswith('# source mirror_age_min='):
        return pool.stop('pool-unread', 'no source line')
    if any(ln.startswith('# stale-gh rows=') for ln in lines):
        return pool.stop('pool-unread', 'stale-gh line')

    fill_order_line, whys, held, held_unread, rows, proofs, tracks = None, {}, {}, set(), [], [], []
    for ln in lines:
        fields = ln.split('\t')
        word = fields[0]
        if not ln.startswith('# '):
            rows.append(fields)
        elif ln.startswith('# fill-order '):
            fill_order_line = ln[len('# fill-order '):]
        elif ln.startswith('# lines n='):
            fill_order_line = ln[len('# '):]
        elif ln.startswith('# lines unreadable'):
            return pool.stop('fill-order-unread', ln[len('# '):])
        elif ln.startswith('# why '):
            m = WHY_RE.match(ln)
            if m:
                whys[m.group(1)] = int(m.group(3))
        elif ln.startswith('# overlap unknown'):
            return pool.stop('overlap-unknown', ln[len('# overlap unknown'):].strip())
        elif ln.startswith('# overlap '):
            m = re.match(r'^# overlap (\S+) (\S+) with (.+?)(?: \(from .*\))?$', ln)
            if not m:
                return pool.stop('overlap-unknown', 'unparsed overlap line')
            pool.overlaps.append(m.groups())
        elif re.match(r'^# (drop|pool-gated|disposition) [A-Z][A-Z0-9]*-[0-9]+ ', ln):
            kind, key, rest = ln[2:].split(' ', 2)
            if kind == 'disposition':
                pool.dispositions[key] = rest
            if 'held by fill-order' in rest or 'held by line ' in rest:
                m = HELD_RE.search(rest)
                if m:
                    held[key] = (m.group(1), m.group(2))
                else:
                    held_unread.add(key)
        elif word == '# close-track' and len(fields) >= 3 and fields[1] in CLOSE_TRACK_SUBS:
            if fields[1] == 'MERGED-PROOF-OWED':
                proofs.append(fields[2])
            else:
                tracks.append((fields[1], fields[2]))
        elif word == '# overdue-proof' and len(fields) >= 2:
            proofs.append(fields[1])

    ranks = resolve_fill_order(pool, fill_order_line, managed)
    if pool.stops:
        return None

    seen = set()
    for key in proofs:
        if key not in seen:
            seen.add(key)
            pool.lines.append('PROOF %s start a proof worker in T3' % key)
    for sub, key in tracks:
        pool.lines.append('TRACK %s %s' % (sub, key))
    for fields in rows:
        classify_row(pool, fields, whys, held, held_unread, ranks, seen)
    for key in sorted(held):
        pool.skips.append((key, 'track-held %s %s' % held[key]))
    for key in sorted(held_unread - set(held)):
        pool.skips.append((key, 'track-held-unread'))
    return None


def resolve_fill_order(pool, line, managed):
    if line is None or line.startswith('absent '):
        pool.fill_order = line or ''
        if managed:
            pool.stop('fill-order-absent', line or 'no fill-order line')
        else:
            pool.warns.append(('fill-order-absent', line or 'no fill-order line'))
        return None
    if line.startswith('lines n='):
        pool.fill_order = line
        return {}
    if line.startswith('unreadable '):
        return pool.stop('fill-order-unread', line)
    m = FILL_ORDER_RE.match(line)
    if not m:
        return pool.stop('fill-order-unread', line)
    stale, rev, path = bool(m.group(1)), int(m.group(2)), m.group(3)
    pool.fill_order = line
    try:
        order = fill_order_module().load(path)
    except (OSError, ImportError, SyntaxError) as e:
        return pool.stop('fill-order-unread', 'cannot load: %s' % e)
    if order.state not in ('ok', 'stale') or order.rev != rev or (order.state == 'stale') != stale:
        return pool.stop('fill-order-unread', '%s r%d does not match the listing' % (path, rev))
    if stale:
        pool.warns.append(('fill-order-stale', 'r%d %s' % (rev, path)))
    ranks = {}
    for key, (level, bi, wi, pi) in order.rank.items():
        buckets = order.overlay['buckets'] if level == 0 else order.plan['buckets']
        ranks[key] = (buckets[bi]['id'], wi, pi)
    return ranks


def classify_row(pool, f, whys, held, held_unread, ranks, seen):
    kind = f[0]
    key = f[1] if len(f) > 1 else ''
    if kind == 'SERIES':
        for k in (f[2].split(',') if len(f) > 2 else []):
            pool.skips.append((k, 'series'))
        return
    if kind not in FRESH_ROWS + ('RESUME', 'MERGED-NOT-CLOSED', 'DESIGN') or not KEY_RE.match(key):
        return
    if key in seen:
        return
    seen.add(key)
    meta = 6 if kind == 'DESIGN' else 5
    status = field_value(f, 'status', meta) or '-'
    if kind == 'MERGED-NOT-CLOSED':
        pool.lines.append('CLOSE %s status=%s' % (key, status))
        return
    if kind in FRESH_ROWS and proof_tail(f, 6) or kind == 'RESUME' and proof_tail(f, 8):
        pool.lines.append('PROOF %s start a proof worker in T3' % key)
        return
    partial = [x[len('partial='):] for x in f[meta:] if x.startswith('partial=')]
    if kind == 'RESUME':
        brief = field_value(f, 'brief', meta)
        if brief is not None:
            pool.lines.append('RESUME-DOC %s %s status=%s' % (key, brief, status))
            return
        if status != 'To Do' or not partial:
            pool.lines.append('RESUME-DOC %s - status=%s' % (key, status))
            return
    if key in held or key in held_unread:
        return
    if key not in whys:
        pool.skips.append((key, 'tier-unread'))
        return
    files = [x for x in (field_value(f, 'files', meta) or '').split(',') if x and x not in ('-', '?')]
    track, wave, pos = ranks.get(key, (None, None, None)) if ranks else (None, None, None)
    pool.candidates.append({
        'key': key, 'row': kind, 'route': 'design' if kind == 'DESIGN' else 'build',
        'shape': 'design' if kind == 'DESIGN' else 'new-branch' if kind == 'RESUME' else 'fresh',
        'track': track, 'wave': wave, 'pos': pos, 'files': files, 'tier': whys[key], 'partial': partial if kind == 'RESUME' else [],
        'design': f[2] if kind == 'DESIGN' and len(f) > 2 else None})


def main(argv):
    ap = argparse.ArgumentParser(description='Read the dispatcher pool for the fleet fill.')
    ap.add_argument('--doc', required=True)
    ap.add_argument('--workers-from', required=True)
    ap.add_argument('--slack', type=int, default=0)
    ap.add_argument('--unmanaged', action='store_true')
    args = ap.parse_args(argv)
    pool = read_pool(args.doc, args.workers_from, args.slack, not args.unmanaged)
    for line in pool.render():
        print(line)
    return 3 if pool.stops else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
