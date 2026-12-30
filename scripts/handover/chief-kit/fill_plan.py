#!/usr/bin/env python3
# standalone-cli: chief — plan a fleet fill by hand, read-only; fleet-fill.sh calls it and appends the ledger rows itself
"""The fleet fill's planner: reads the usage line, the slot census, the pool and the chief doc, and prints the plan.

fill_plan.py run   --doc D --manifest M --bucket B --ledger L --chains F --mirror-dir DIR --primary P --kit K --run-id R --start TS
                   [--parent PD] [--manifests F...]    prints the header, STOP, SKIP, PICK and summary lines, then `RESULT <json>`
fill_plan.py slots --doc D --manifest M --bucket B --primary P --kit K
fill_plan.py ranks --record PATH                       prints the record's tracks and ranks as JSON
It writes nothing: the ledger rows are the shell's. Exit: 0 a plan, `full` or `supply-short`; 3 a STOP; 4 slots none; 2 usage.
Seams (a command line each): FLEET_FILL_PREFLIGHT_CMD, FLEET_FILL_SLOTS_CMD, FLEET_FILL_ROUTE_CMD, FLEET_FILL_WORKTREE_CMD,
FLEET_FILL_HOLDS_CMD, FLEET_FILL_CHECKNAME_CMD, FLEET_FILL_THREADS_CMD, FLEET_FILL_BUDGET_CMD; FLEET_FILL_POOL_DEADLINE; FLEET_FILL_ATTACH_TTL.
"""
import argparse
import importlib.util
import json
import os
import re
import shlex
import subprocess
import sys

KEY_RE = re.compile(r'[A-Z][A-Z0-9]*-[0-9]+')
EFFORTS = ['low', 'medium', 'high', 'xhigh', 'max']
CLAUDE_FAMILY = ('', 'anthropic', 'claude', 'native')
SLOT_CLASSES = ('occupied', 'unbound')
FREED_CLASSES = ('ci-wait', 'held', 'idle', 'free')
SUBCHIEF_RE = re.compile(r'^subchief:\s+(\S.*?)\s+slots=(\d+)\s+doc=(\S+)(?:\s+tracks=(\S+))?(?:\s+provider=(\S+))?\s*$')
CHAIN_RE = re.compile(r'^complete-chain:\s+(\S+)(?:\s+share=(\d+))?\s*$')
TIER_RE = re.compile(r'^fill-tier:\s+(' + KEY_RE.pattern + r')\s+opus\s+([A-Za-z0-9_.-]+):\s+\S')
DISPO_RE = re.compile(r'^pool-disposition:\s+(' + KEY_RE.pattern + r')\s+(\S+)')
CAND_RE = re.compile(r'^CAND (\S+) (\S+) (\S+) row=(\S+) track=(\S+) wave=(\S+) pos=(\S+) files=(\S+) tier=(\d+)(?: partial=(.*))?$')
OVERLAP_RE = re.compile(r'^OVERLAP (\S+) (\S+) with (.+)$')
HERE = os.path.dirname(os.path.abspath(__file__))


class Stop(Exception):
    def __init__(self, code, detail='', exit_code=3):
        Exception.__init__(self, code)
        self.code, self.detail, self.exit_code = code, detail, exit_code


def seam(name, default):
    raw = os.environ.get(name)
    return shlex.split(raw) if raw else list(default)


def run_cmd(argv, timeout=30, env=None, stdin=None):
    try:
        p = subprocess.run(argv, input=stdin, capture_output=True, text=True, timeout=timeout, env=env)
    except (OSError, subprocess.TimeoutExpired) as e:
        return 127, '', str(e)
    return p.returncode, p.stdout, p.stderr


def clean_env(**add):
    env = dict(os.environ)
    env.pop('CADENCE_USAGE_LAUNCH', None)
    env.update(add)
    return env


def words(text):
    return dict(re.findall(r'(\w+)=(\S+)', text))


def read_text(path):
    with open(path, encoding='utf-8', errors='replace') as f:
        return f.read()


def live_state_lines(doc_text):
    lines = doc_text.split('\n')
    start = next((i + 1 for i, ln in enumerate(lines) if re.match(r'^##\s+Live state\s*$', ln)), 0)
    out = []
    for ln in lines[start:]:
        if start and re.match(r'^##\s', ln):
            break
        out.append(ln.rstrip())
    return out


def read_fleet(args):
    argv = seam('FLEET_FILL_PREFLIGHT_CMD', ['bash', os.path.join(args.kit, '..', '..', 'lib', 'usage-preflight.sh')])
    env = clean_env(FLEET_LAUNCH_DOC=args.doc, FLEET_LAUNCH_MANIFEST=args.manifest, CADENCE_USAGE_LEDGER='/dev/null')
    rc, out, err = run_cmd(argv, 30, env)
    verdicts = [ln.strip() for ln in (out + '\n' + err).split('\n') if ln.strip() in ('PROCEED', 'SKIPPED-BANK', 'BANK-UNKNOWN', 'BANK-STALE', 'SKIPPED-FLEET')]
    fleet = [ln for ln in (out + '\n' + err).split('\n') if re.search(r'\bFLEET\b', ln)]
    info = {'verdict': verdicts[-1] if verdicts else 'PROCEED', 'line': fleet[-1] if fleet else ''}
    w = words(info['line'])
    info['words'] = w
    return info


def fleet_numbers(info, managed_required=True):
    w, line = info['words'], info['line']
    if not line or re.search(r'FLEET\s+\?', line):
        raise Stop('census-unknown', 'no FLEET line')
    if w.get('t3', '?') == '?' or w.get('mode', '?') == '?':
        raise Stop('census-unknown', 'unreadable T3 or mode')
    mode = w['mode']
    cap_m = re.search(r'total=(\d+)/(\d+)', line)
    if not cap_m or 'slack' not in w:
        raise Stop('census-unknown', 'no slack word')
    occ_m = re.search(r'occupied=(\d+)/(\d+)', line)
    target = int(occ_m.group(2)) if occ_m else int(cap_m.group(2))
    return {'mode': mode, 'slack': int(w['slack']), 'target': target, 'cap': int(cap_m.group(2)),
            'occupied': int(occ_m.group(1)) if occ_m else int(cap_m.group(1)), 't3': w.get('t3', '0'), 'pending': w.get('pending', '0'),
            'ciwait': w.get('ciwait', '0'), 'held': w.get('held', '0')}


def read_slots(args):
    argv = seam('FLEET_FILL_SLOTS_CMD', ['bash', os.path.join(args.kit, '..', '..', 't3', 'thread-slots.sh')]) + ['--bucket', args.bucket]
    rc, out, err = run_cmd(argv, 30)
    lines = [ln for ln in out.split('\n') if ln.strip()]
    if lines and lines[0].startswith('none '):
        return {'none': lines[0].split()[1], 'rows': []}
    if rc != 0 or not lines or lines[0].startswith('unreadable'):
        raise Stop('census-unknown', 'slot census unreadable')
    rows = []
    for ln in lines:
        f = ln.split('\t')
        if len(f) >= 5:
            rows.append({'class': f[0], 'manifest': f[1], 'doc': f[2], 'thread': f[3], 'key': f[4]})
    return {'none': None, 'rows': rows}


def read_subchiefs(doc_text, args, target):
    chiefs = []
    for ln in live_state_lines(doc_text):
        if not ln.startswith('subchief:'):
            continue
        m = SUBCHIEF_RE.match(ln)
        if not m:
            raise Stop('subchief-unread', 'malformed line')
        title, k, doc, tracks, provider = m.groups()
        chiefs.append({'title': title, 'k': int(k), 'doc': os.path.realpath(doc), 'tracks': tracks.split(',') if tracks else None, 'provider': provider})
    if sum(c['k'] for c in chiefs) > target:
        raise Stop('subchief-unread', 'slots above the target')
    check_shards(chiefs)
    return chiefs


def shard_state():
    spec = importlib.util.spec_from_file_location('shard_state', os.path.join(HERE, 'shard_state.py'))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def manifest_shard(path):
    try:
        data = json.loads(read_text(path))
    except (OSError, ValueError):
        return None
    return data.get('shard') if isinstance(data, dict) else None


def check_shards(chiefs):
    seen_title, seen_doc = set(), set()
    for c in chiefs:
        if c['title'] in seen_title or c['doc'] in seen_doc:
            raise Stop('shard-duplicate', c['title'])
        seen_title.add(c['title'])
        seen_doc.add(c['doc'])
        label = manifest_shard(manifest_of(c['doc']))
        if label is not None and label != c['title']:
            raise Stop('shard-manifest-mismatch', '%s manifest names %s' % (c['title'], label))


def manifest_of(doc):
    return doc[:-3] + '.fleet.json' if doc.endswith('.md') else doc + '.fleet.json'


def occupants(rows, manifest):
    real = os.path.realpath(manifest)
    return sum(1 for r in rows if r['class'] in SLOT_CLASSES and r['manifest'] != '-' and os.path.realpath(r['manifest']) == real)


def slot_math(args, doc_text, info, census):
    num = fleet_numbers(info)
    own_doc = os.path.realpath(args.doc)
    if args.parent:
        pdoc = read_text(args.parent)
        chiefs = read_subchiefs(pdoc, args, num['target'])
        me = [c for c in chiefs if c['doc'] == own_doc]
        if not me:
            raise Stop('subchief-unread', 'no subchief line for this doc')
        mine = me[0]
        if os.path.realpath(args.manifest) != os.path.realpath(manifest_of(mine['doc'])):
            raise Stop('shard-manifest-mismatch', '%s was handed another manifest' % mine['title'])
        ss = shard_state()
        held = ss.untransferred(ss.parse(pdoc), mine['title'])
        if held >= ss.PAUSE_AT:
            raise Stop('shard-paused', '%s has %d untransferred approvals' % (mine['title'], held))
        free = max(0, mine['k'] - occupants(census['rows'], args.manifest))
        return dict(num, chiefs=[], mine=mine, share=mine['k'], own=occupants(census['rows'], args.manifest), own_free=min(free, num['slack']), cap_k=mine['k'])
    chiefs = read_subchiefs(doc_text, args, num['target'])
    for c in chiefs:
        c['occupied'] = occupants(census['rows'], manifest_of(c['doc']))
        c['free'] = max(0, c['k'] - c['occupied'])
    share = num['target'] - sum(c['k'] for c in chiefs)
    own = sum(1 for r in census['rows'] if r['class'] == 'unbound' or (r['class'] in SLOT_CLASSES and r['manifest'] != '-' and
              os.path.realpath(r['manifest']) == os.path.realpath(args.manifest)))
    own_free = max(0, min(share - own, num['slack'] - sum(c['free'] for c in chiefs)))
    return dict(num, chiefs=chiefs, mine=None, share=share, own=own, own_free=own_free, cap_k=num['target'])


def read_budget(args, build, parked):
    argv = seam('FLEET_FILL_BUDGET_CMD', ['node', os.path.join(args.kit, '..', '..', 'lanes', 'pool-budget.mjs')])
    rc, out, err = run_cmd(argv + ['room', '--build', str(build), '--parked', str(parked)], 30)
    try:
        if rc != 0:
            raise ValueError(rc)
        data = json.loads(out)
        return {side: {k: data[side][k] for k in ('used', 'cap', 'room', 'source')} for side in ('build', 'parked')}
    except (ValueError, KeyError, TypeError):
        raise Stop('pool-budget-unread', 'the build and parked caps are unreadable')


def do_slots(args):
    doc_text = read_text(args.doc)
    try:
        info = read_fleet(args)
        census = read_slots(args)
        if census['none']:
            print('slots none %s' % census['none'])
            return 4
        m = slot_math(args, doc_text, info, census)
    except Stop as s:
        print('slots unread %s' % s.code)
        return 3
    print('station free=%d target=%d share=%d own=%d own-free=%d ciwait=%s held=%s' % (m['slack'], m['target'], m['share'], m['own'], m['own_free'], m['ciwait'], m['held']))
    for c in m['chiefs']:
        print('subchief %s k=%d occupied=%d free=%d' % (c['title'], c['k'], c['occupied'], c['free']))
    return 0


def do_ranks(args):
    spec = importlib.util.spec_from_file_location('fill_order', os.path.join(HERE, 'fill_order.py'))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    order = mod.load(args.record)
    rank = {}
    for key, (level, bi, wi, pi) in order.rank.items():
        buckets = order.overlay['buckets'] if level == 0 else order.plan['buckets']
        rank[key] = [level, buckets[bi]['id'], wi, pi]
    print(json.dumps({'plan_ids': [b['id'] for b in (order.plan or {}).get('buckets', [])], 'rank': rank}))
    return 0


def read_ranks(record):
    if not record:
        return {'plan_ids': [], 'rank': {}}
    rc, out, err = run_cmd([sys.executable, '-I', os.path.abspath(__file__), 'ranks', '--record', record], 30)
    if rc != 0:
        raise Stop('fill-order-unread', 'cannot load the record')
    return json.loads(out)


def read_ledger(path):
    rows = []
    if not os.path.exists(path):
        return rows
    for ln in read_text(path).split('\n'):
        if not ln.strip():
            continue
        try:
            row = json.loads(ln)
        except ValueError:
            raise Stop('ledger-unread', 'unparsable row')
        if not isinstance(row, dict):
            raise Stop('ledger-unread', 'not an object')
        rows.append(row)
    return rows


def ledger_state(rows, run_id):
    runs, done = {}, set()
    for r in rows:
        rid = r.get('run_id')
        if not isinstance(rid, str) or rid == run_id:
            continue
        runs.setdefault(rid, []).append(r)
        if r.get('row') == 'done' or ('row' not in r and 'state' in r):
            done.add(rid)
    reserved, refilled, bound = {}, set(), []
    for rid, rs in runs.items():
        for r in rs:
            if rid not in done:
                if r.get('row') == 'prepared' and isinstance(r.get('key'), str):
                    reserved.setdefault(r['key'], rid)
                if r.get('row') == 'handed-off':
                    for p in r.get('picks') or []:
                        if isinstance(p, dict) and p.get('state') == 'reserved':
                            reserved.setdefault(p.get('key'), rid)
            if r.get('row') == 'done' and r.get('run') != 'plan':
                for x in r.get('refilled') or []:
                    if isinstance(x, dict):
                        refilled.add(x.get('key'))
                for p in r.get('picks') or []:
                    st = p.get('state', '') if isinstance(p, dict) else ''
                    if st.startswith(('bound', 'adopted')):
                        bound.append(p)
    return runs, done, reserved, refilled, bound


def reap_list(runs, done, now, ttl):
    out = []
    for rid, rs in sorted(runs.items()):
        if rid in done:
            continue
        run_row = next((r for r in rs if r.get('row') == 'running'), None)
        if run_row is None:
            continue
        hand = next((r for r in rs if r.get('row') == 'handed-off'), None)
        if hand is not None:
            sealed = hand.get('sealed_at')
            if isinstance(sealed, int) and now - sealed > ttl:
                out.append('REAP run=%s handed-off age=%dm reserved=%d' % (rid, (now - sealed) // 60, len(hand.get('picks') or [])))
        else:
            n = sum(1 for r in rs if r.get('row') == 'prepared')
            out.append('REAP run=%s dead age=%dm reserved=%d' % (rid, (now - int(run_row.get('ts') or now)) // 60, n))
    return out


def late_list(args, runs, done, reaped, manifests):
    argv = seam('FLEET_FILL_THREADS_CMD', ['bash', os.path.join(args.kit, '..', '..', 't3', 'thread-list.sh'), '--no-procs'])
    rc, out, err = run_cmd(argv, 5)
    try:
        threads = json.loads(out).get('threads') or []
    except ValueError:
        return []
    bound = {w.get('t3_thread') for m in manifests for w in m['workers']}
    ended = {rid[:8]: rid for rid in runs if rid in done or rid in reaped}
    lines = []
    for t in threads:
        title = t.get('title') or ''
        m = re.search(r'\[fill:([A-Za-z0-9]+):([A-Za-z0-9_.-]+)\]', title)
        if m and m.group(1) in ended and t.get('threadId') not in bound:
            lines.append('LATE %s token=%s:%s would-name' % (t.get('threadId'), m.group(1), m.group(2)))
    return lines


def load_manifests(paths):
    out = []
    for p in paths:
        try:
            data = json.loads(read_text(p))
        except (OSError, ValueError):
            continue
        rows = [w for w in (data.get('workers') or data.get('legs') or []) if isinstance(w, dict)]
        tombs = {t.get('thread') for t in data.get('t3_tombstones') or [] if isinstance(t, dict)}
        out.append({'path': p, 'workers': rows, 'tombs': tombs})
    return out


def read_chains(args, doc_lines, registry_path):
    asked = []
    for ln in doc_lines:
        if ln.startswith('complete-chain:'):
            m = CHAIN_RE.match(ln)
            if not m:
                raise Stop('chains-unread', ln.split(':', 1)[1].strip() or '?')
            asked.append((m.group(1), int(m.group(2)) if m.group(2) else 2))
    registry = {}
    try:
        data = json.loads(read_text(registry_path))
        for row in data:
            if isinstance(row, dict) and 'steps' in row:
                registry[str(row.get('name') or row.get('id'))] = [(s['key'], int(s.get('wave', 0))) for s in row['steps'] if isinstance(s, dict) and 'key' in s]
    except (OSError, ValueError, TypeError, KeyError):
        if asked:
            raise Stop('chains-unread', asked[0][0])
    for cid, _ in asked:
        if cid not in registry:
            raise Stop('chains-unread', cid)
    return asked, registry


def key_num(key):
    return int(key.rsplit('-', 1)[1])


def chain_weight(registry):
    weight = {}
    for steps in registry.values():
        for key, wave in steps:
            weight[key] = max(weight.get(key, 0), 1 + sum(1 for _, w in steps if w > wave))
    return weight


def mirror_info(mirror_dir, key):
    try:
        text = read_text(os.path.join(mirror_dir, key + '.md'))
    except OSError:
        return None
    m = re.search(r'^type:\s*"?([^"\n]*)"?', text, re.M)
    t = re.search(r'^# %s: (.*)$' % re.escape(key), text, re.M)
    return {'type': m.group(1).strip() if m else '', 'title': t.group(1).strip() if t else key}


def branch_name(info, key, route):
    prefix = 'fix' if info['type'].lower() == 'bug' else 'docs' if route == 'design' else 'feat'
    slug = re.sub(r'[^a-z0-9]+', '-', ('%s %s' % (key, info['title'])).lower()).strip('-')[:48].strip('-')
    return '%s/%s' % (prefix, slug)


class Planner:
    def __init__(self, args, st):
        self.args, self.st = args, st
        self.picks, self.skipped, self.order = [], {}, []
        self.pick_files, self.pick_keys = {}, set()
        self.route_cache = {}

    def skip(self, key, reason):
        self.skipped[key] = reason
        return reason

    def route(self, c):
        key = c['key']
        if key in self.route_cache:
            return self.route_cache[key]
        st = self.st
        base = seam('FLEET_FILL_ROUTE_CMD', ['node', os.path.join(self.args.kit, '..', '..', 'lanes', 'route.mjs')])
        ask = base + ['ask', '--kind', c['route'], '--ticket', key]
        if c['files']:
            ask += ['--files', ','.join(c['files'])]
        if key in st['tier_cat']:
            ask += ['--authority', 'tier-line:' + st['tier_cat'][key]]
        if st['provider']:
            ask += ['--provider', st['provider']]
        res = self.answer(ask)
        if isinstance(res, str):
            self.route_cache[key] = res
            return res
        model, effort, provider = res.get('model'), res.get('effort'), res.get('provider', 'anthropic')
        instance = [] if provider in CLAUDE_FAMILY else ['--instance', provider]
        verify = base + ['verify', '--helper', '--route-line', 'ROUTE: ' + c['route'], '--model', str(model), '--effort', str(effort), '--cwd', self.args.primary] + instance
        raised = ''
        if run_cmd(verify, 30)[0] != 0:
            again = self.answer(base + ['ask', '--kind', c['route']] + (['--provider', st['provider']] if st['provider'] else []))
            if isinstance(again, str) or again.get('model') != model or again.get('effort') not in EFFORTS or effort not in EFFORTS:
                self.route_cache[key] = 'route-refused guard-verify'
                return self.route_cache[key]
            to = max(effort, again['effort'], key=EFFORTS.index)
            verify[verify.index('--effort') + 1] = to
            if run_cmd(verify, 30)[0] != 0:
                self.route_cache[key] = 'route-refused guard-verify'
                return self.route_cache[key]
            if to != effort:
                raised = '%s->%s guard-verify' % (effort, to)
            effort = to
        self.route_cache[key] = {'model': model, 'effort': effort, 'raised': raised}
        return self.route_cache[key]

    def answer(self, argv):
        rc, out, err = run_cmd(argv, 30)
        try:
            data = json.loads(out)
        except ValueError:
            return 'route-refused unreadable'
        if rc != 0 or data.get('refusal'):
            return 'route-refused %s' % (data.get('next') or data.get('refusal') or 'refused')
        return data

    def blocked(self, c):
        key, st = c['key'], self.st
        if key in self.skipped:
            return self.skipped[key]
        if st['dispo'].get(key) == 'park':
            return self.skip(key, 'parked')
        if key in st['held_queue']:
            return self.skip(key, 'held-queue %s' % st['held_queue'][key])
        if key in st['inwork']:
            return self.skip(key, 'in-work %s' % st['inwork'][key])
        info = mirror_info(self.args.mirror_dir, key)
        if info is None:
            return self.skip(key, 'mirror-unread')
        if key in st['tier_bad']:
            return self.skip(key, 'tier-ruling-unreadable')
        for holder in st['overlaps'].get(key, []):
            m = re.match(r'listed (\S+)', holder)
            if m is None:
                return self.skip(key, 'collides %s' % holder)
            if m.group(1) in self.pick_keys:
                return self.skip(key, 'collides %s' % m.group(1))
        for f in c['files']:
            if f in st['holders'] and st['holders'][f] != key:
                return self.skip(key, 'collides %s' % st['holders'][f])
            if f in self.pick_files:
                return self.skip(key, 'collides %s' % self.pick_files[f])
        branch = branch_name(info, key, c['route'])
        rc, out, err = run_cmd(seam('FLEET_FILL_CHECKNAME_CMD', ['bash', os.path.join(self.args.kit, '..', '..', '_new-worktree.sh')]) + ['--check-name', branch], 15)
        if rc != 0:
            reason = re.sub(r'^ERR [\w-]+: ', '', ((err or out).strip().split('\n') or [''])[0])
            return self.skip(key, 'bad-branch-name %s' % reason)
        r = self.route(c)
        if isinstance(r, str):
            return self.skip(key, r)
        return None

    def take(self, c, reserve=''):
        if len(self.picks) >= self.st['batch'] or c['key'] in self.pick_keys:
            return False
        if self.blocked(c):
            return False
        r = self.route_cache[c['key']]
        self.picks.append(dict(c, reserve=reserve, model=r['model'], effort=r['effort'], raised=r['raised']))
        self.pick_keys.add(c['key'])
        for f in c['files']:
            self.pick_files[f] = c['key']
        return True


def parse_pool(text):
    pool = {'stops': [], 'warns': [], 'cands': [], 'skips': [], 'lines': [], 'overlaps': {}, 'fill_order': ''}
    for ln in text.split('\n'):
        if ln.startswith('STOP '):
            pool['stops'].append(ln[5:])
        elif ln.startswith('WARN '):
            pool['warns'].append(ln)
        elif ln.startswith('CAND '):
            m = CAND_RE.match(ln)
            if m:
                key, route, shape, row, track, wave, pos, files, tier, partial = m.groups()
                pool['cands'].append({'key': key, 'route': route, 'shape': shape, 'row': row, 'track': None if track == '-' else track,
                                      'wave': None if wave == '-' else int(wave), 'pos': None if pos == '-' else int(pos),
                                      'files': [] if files == '-' else files.split(','), 'tier': int(tier), 'partial': partial})
        elif ln.startswith('SKIP '):
            f = ln[5:].split(' ', 1)
            pool['skips'].append((f[0], f[1] if len(f) > 1 else ''))
        elif ln.startswith('OVERLAP '):
            m = OVERLAP_RE.match(ln)
            if m:
                pool['overlaps'].setdefault(m.group(1), []).append(m.group(3))
        elif ln.startswith('FILL-ORDER '):
            pool['fill_order'] = ln[len('FILL-ORDER '):]
        elif ln.startswith(('PROOF ', 'CLOSE ', 'RESUME-DOC ', 'TRACK ')):
            pool['lines'].append(ln)
    return pool


def read_pool(args, slack, managed):
    argv = [sys.executable, '-I', os.path.join(HERE, 'fill_pool.py'), '--doc', args.doc, '--workers-from', args.manifest, '--slack', str(slack)]
    if not managed:
        argv.append('--unmanaged')
    rc, out, err = run_cmd(argv, pool_seconds() + 30)
    pool = parse_pool(out)
    if not pool['stops'] and rc != 0:
        pool['stops'].append('pool-unread the pool reader exited %d' % rc)
    return pool


def pool_seconds():
    try:
        v = int(os.environ.get('FLEET_FILL_POOL_DEADLINE') or 120)
    except ValueError:
        return 120
    return v if v >= 1 else 120


def do_run(args):
    out, res = [], {'state': '', 'picks': [], 'skips': [], 'closes': [], 'proofs': [], 'resume_docs': [], 'chains': [], 'tracks': [], 'refilled': []}
    hdr = {}
    managed_warn = []

    def finish(state, code, tail=()):
        res['state'] = state
        res['exit'] = code
        head = '# fill run=plan doc=%s' % args.doc
        if 'occupied' in hdr:
            head += ' slots=occupied:%s/%s t3=%s pending=%s ciwait=%s held=%s slack=%s own=%s budget=%s' % tuple(hdr[k] for k in ('occupied', 'target', 't3', 'pending', 'ciwait', 'held', 'slack', 'own', 'budget'))
        for k in ('pool', 'record', 'overlay', 'headroom', 'deadline', 'deadline_picks'):
            if k in hdr:
                head += ' %s=%s' % (k, hdr[k])
        print(head)
        for ln in out + list(tail):
            print(ln)
        print('RESULT ' + json.dumps(res))
        return code

    try:
        doc_text = read_text(args.doc)
        info = read_fleet(args)
        if info['verdict'] == 'SKIPPED-BANK':
            raise Stop('budget', 'SKIPPED-BANK')
        census_early = fleet_numbers(info)
        if census_early['mode'] not in ('active', 'unmanaged'):
            raise Stop('paused', census_early['mode'])
        census = read_slots(args)
        if census['none']:
            raise Stop('no-t3', census['none'])
        m = slot_math(args, doc_text, info, census)
        hdr.update(occupied=m['occupied'], target=m['target'], t3=m['t3'], pending=m['pending'], ciwait=m['ciwait'], held=m['held'], slack=m['slack'],
                   own=m['own_free'], budget=info['verdict'])
        unmanaged = m['mode'] == 'unmanaged'
        if unmanaged:
            print('WARN unmanaged: the fill runs against slack=%d with no family target' % m['slack'], file=sys.stderr)
        if m['slack'] <= 0 or m['own_free'] <= 0:
            out.append('STOP full')
            return finish('full', 0)
        lines = live_state_lines(doc_text)
        asked, registry = read_chains(args, lines, args.chains)
        rows = read_ledger(args.ledger)
        runs, done, reserved, refilled_before, bound = ledger_state(rows, args.run_id)
        wt = seam('FLEET_FILL_WORKTREE_CMD', ['bash', os.path.join(args.kit, '..', '..', 'lib', 'worktree-ceiling.sh')])
        rc_en, o_en, _ = run_cmd(wt + ['enabled'], 15)
        if rc_en == 0 and o_en.strip() == 'disabled':
            headroom = m['own_free']
        else:
            rc1, o1, e1 = run_cmd(wt + ['ceiling'], 15)
            rc2, o2, e2 = run_cmd(wt + ['count', '--primary', args.primary], 15)
            if rc1 != 0 or rc2 != 0 or not o1.strip().isdigit() or not o2.strip().isdigit():
                raise Stop('worktree-unread', 'ceiling or count unreadable')
            headroom = max(0, int(o1) - int(o2))
        hdr['headroom'] = headroom
        budget = read_budget(args, m['occupied'], m['ciwait'])
        build, parked = budget['build'], budget['parked']
        build_room = m['own_free'] if build['source'] == 'default' else build['room']
        m['build_full'] = build_room == 0
        pool = read_pool(args, m['own_free'], not unmanaged)
        if pool['stops']:
            for s in pool['stops']:
                out.append('STOP ' + s)
            res['state'] = 'stopped:' + pool['stops'][0].split()[0]
            return finish(res['state'], 3)
        out.extend(pool['warns'])
        hdr['pool'] = len(pool['cands'])
        fo = re.match(r'^(?:stale )?r(\d+) (.+?) overlay=(\S+)', pool['fill_order'] or '')
        if fo:
            hdr['record'] = 'r' + fo.group(1)
            hdr['overlay'] = fo.group(3)
        ranks = read_ranks(fo.group(2) if fo else '')
        slack = m['own_free']
        batch = min(slack, headroom, build_room)
        dpicks = min(batch, len(pool['cands']))
        hdr['deadline_picks'] = dpicks
        hdr['deadline'] = args.start + pool_seconds() + 30 + 30 * dpicks
        if m['target'] > m['cap']:
            out.append('WARN cap-below-target target=%d cap=%d' % (m['target'], m['cap']))
        if headroom < slack:
            out.append('WARN worktree-ceiling headroom=%d' % headroom)
        if build['room'] < slack:
            out.append('WARN build-wip-cap build=%d/%d source=%s %s' % (
                build['used'], build['cap'], build['source'], 'not-enforced' if build['source'] == 'default' else 'room=%d' % build['room']))
        if parked['room'] == 0:
            out.append('WARN parked-pr-cap parked=%d/%d source=%s' % (parked['used'], parked['cap'], parked['source']))
        plan(args, m, info, doc_text, lines, asked, registry, runs, done, reserved, refilled_before, bound, census, pool, ranks, batch, out, res, headroom, rows)
        return finish(res['state'], res['exit'])
    except Stop as s:
        out.append('STOP %s%s' % (s.code, (' ' + s.detail) if s.detail else ''))
        res['state'] = 'stopped:' + s.code
        return finish(res['state'], s.exit_code)


def plan(args, m, info, doc_text, lines, asked, registry, runs, done, reserved, refilled_before, bound, census, pool, ranks, batch, out, res, headroom, rows):
    manifests = load_manifests(args.manifests)
    free_keys = {r['key'] for r in census['rows'] if r['class'] == 'free'}
    inwork = dict(reserved)
    for mf in manifests:
        for w in mf['workers']:
            key = (KEY_RE.search(os.path.basename(w.get('doc') or '')) or [w.get('key')])[0] if (w.get('doc') or w.get('key')) else None
            if not key or key in free_keys or w.get('t3_thread') in mf['tombs'] or key in inwork:
                continue
            inwork[key] = mf['path']
    dispo, held_queue, tier_cat, tier_bad = {}, {}, {}, set()
    for ln in lines:
        d = DISPO_RE.match(ln)
        if d:
            dispo[d.group(1)] = d.group(2)
        if ln.startswith('fill-tier:'):
            t = TIER_RE.match(ln)
            k = KEY_RE.search(ln.split(':', 1)[1])
            if t:
                tier_cat[t.group(1)] = t.group(2)
            elif k:
                tier_bad.add(k.group(0))
        if ln.startswith('queue:'):
            for seg in ln.split('||')[0].split(':', 1)[1].split('|'):
                if re.search(r'\b(HELD|HOLD)\b', seg):
                    k = KEY_RE.search(seg)
                    w = re.search(r'wake=(\S+)', seg)
                    if k:
                        held_queue[k.group(0)] = w.group(1) if w else '-'
    held_tracks = {}
    for key, reason in pool['skips']:
        t = re.match(r'track-held (\S+) (.*)$', reason)
        if t:
            held_tracks[t.group(1)] = t.group(2)
    paths = sorted({f for c in pool['cands'] for f in c['files']})
    holders = {}
    if paths:
        rc, o, e = run_cmd(seam('FLEET_FILL_HOLDS_CMD', ['python3', '-I', os.path.join(args.kit, 'holds.py')]) + ['read', '--repo', args.primary, '--paths-from', '/dev/stdin'], 30, stdin='\n'.join(paths) + '\n')
        if rc != 0:
            raise Stop('holds-unread', 'the holds reader exited %d' % rc)
        for ln in o.split('\n'):
            f = ln.split('\t')
            if len(f) >= 6 and f[5] != 'dead':
                holders.setdefault(f[0], f[1])
    st = {'dispo': dispo, 'held_queue': held_queue, 'inwork': inwork, 'tier_cat': tier_cat, 'tier_bad': tier_bad, 'overlaps': pool['overlaps'],
          'holders': holders, 'batch': batch, 'provider': (m['mine'] or {}).get('provider') if m['mine'] else None}
    tracks_only = m['mine']['tracks'] if m['mine'] else None
    rank = ranks['rank']
    cands = []
    for c in pool['cands']:
        r = rank.get(c['key'])
        c = dict(c, track=c['track'] or (r[1] if r else None))
        if tracks_only is not None and c['track'] not in tracks_only:
            continue
        cands.append(c)
    weight = chain_weight(registry)
    i, ordered = 0, []
    while i < len(cands):
        j = i
        while j < len(cands) and cands[j]['track'] is None and cands[i]['track'] is None and cands[j]['tier'] == cands[i]['tier']:
            j += 1
        if j == i:
            ordered.append(cands[i])
            i += 1
        else:
            run = cands[i:j]
            members = iter(sorted([c for c in run if c['key'] in weight], key=lambda c: -weight[c['key']]))
            ordered.extend(next(members) if c['key'] in weight else c for c in run)
            i = j
    cands = ordered
    pl = Planner(args, st)
    cap = m['cap_k'] // 2
    reserved_n, share_left = 0, cap
    for cid, share in asked:
        steps = sorted(registry[cid], key=lambda s: (s[1], key_num(s[0])))
        allowed = min(share, share_left)
        share_left -= allowed
        if allowed < share:
            out.append('WARN chain-share-clamped %s share=%d/%d' % (cid, allowed, share))
        if not steps:
            out.append('WARN chain-complete %s' % cid)
        live = sum(1 for r in census['rows'] if r['class'] in SLOT_CLASSES and r['key'] in {k for k, _ in steps})
        want = max(0, allowed - live)
        listed = {c['key']: c for c in cands}
        ready = [k for k, _ in steps if k in listed]
        took = 0
        for k in ready:
            if took >= want or reserved_n >= cap:
                break
            if pl.take(listed[k], 'chain:' + cid):
                took += 1
                reserved_n += 1
        out.append('# chain %s share=%d live=%d reserve=%d ready=%d' % (cid, allowed, live, want, len(ready)))
        res['chains'].append({'id': cid, 'share': allowed, 'live': live, 'reserve': want, 'ready': len(ready)})
    occupied_tracks = {rank[r['key']][1] for r in census['rows'] if r['class'] in SLOT_CLASSES and r['key'] in rank}
    floor_taken = {}
    for tid in ranks['plan_ids']:
        if reserved_n >= cap or len(pl.picks) >= batch:
            break
        if tid in held_tracks or tid in occupied_tracks or (tracks_only is not None and tid not in tracks_only):
            continue
        for c in cands:
            if c['track'] == tid and pl.take(c, 'floor'):
                floor_taken[tid] = c['key']
                reserved_n += 1
                break
    free_by_key = {r['key']: r['class'] for r in census['rows']}
    for p in bound:
        key, tid = p.get('key'), p.get('track')
        if key in refilled_before or free_by_key.get(key) not in FREED_CLASSES or tid in held_tracks:
            continue
        if tid in floor_taken:
            res['refilled'].append({'key': key, 'by': floor_taken[tid]})
            continue
        if reserved_n >= cap or len(pl.picks) >= batch:
            continue
        for c in cands:
            if c['track'] == tid and pl.take(c, 'refill'):
                reserved_n += 1
                res['refilled'].append({'key': key, 'by': c['key']})
                break
    for c in cands:
        if len(pl.picks) >= batch:
            break
        pl.take(c)
    for tid in sorted(held_tracks):
        res['tracks'].append({'id': tid, 'held': True})
    seen_skip = set()
    for key, reason in pool['skips']:
        out.append('SKIP %s %s' % (key, reason))
        res['skips'].append([key, reason])
        seen_skip.add(key)
    for c in cands:
        if c['key'] in pl.skipped and c['key'] not in seen_skip:
            out.append('SKIP %s %s' % (c['key'], pl.skipped[c['key']]))
            res['skips'].append([c['key'], pl.skipped[c['key']]])
    for n, p in enumerate(pl.picks, 1):
        wave = 'w%d' % (p['wave'] + 1) if p['wave'] is not None else 'w-'
        out.append('PICK %d%s track=%s %s %s %s model=%s effort=%s files=%s%s' % (
            n, (' reserve=' + p['reserve']) if p['reserve'] else '', p['track'] or '-', wave, p['key'], p['route'], p['model'], p['effort'],
            ','.join(p['files']) or '-', (' effort_raised=' + p['raised']) if p['raised'] else ''))
        res['picks'].append({'key': p['key'], 'label': 'N%d' % key_num(p['key']), 'track': p['track'], 'wave': p['wave'], 'reserve': p['reserve'], 'route': p['route'],
                             'model': p['model'], 'effort': p['effort'], 'effort_raised': p['raised'], 'files': p['files'], 'state': 'planned'})
    for ln in pool['lines']:
        out.append(ln)
        kind = ln.split(' ', 1)[0]
        res[{'PROOF': 'proofs', 'CLOSE': 'closes', 'RESUME-DOC': 'resume_docs', 'TRACK': 'tracks'}[kind]].append(ln)
    now = args.start
    ttl = int(os.environ.get('FLEET_FILL_ATTACH_TTL') or 720)
    reaps = reap_list(runs, done, now, ttl)
    out.extend(reaps)
    if runs:
        reaped = {re.match(r'REAP run=(\S+)', r).group(1) for r in reaps}
        out.extend(late_list(args, runs, done, reaped, manifests))
    if pl.picks:
        res['state'], res['exit'] = 'plan', 0
        return
    held_ids = sorted(held_tracks)
    tail = 'STOP supply-short picks=0 slack=%d' % m['own_free']
    if held_ids:
        tail += ' held-tracks=%s' % ','.join(held_ids)
    if headroom == 0:
        tail += ' worktree-ceiling'
    if m['build_full']:
        tail += ' build-wip-cap'
    out.append(tail)
    for tid in held_ids:
        out.append('OPERATOR-ASK fill-order %s %s release-to-fill' % (tid, held_tracks[tid]))
    res['state'], res['exit'] = 'supply-short', 0


def main(argv):
    ap = argparse.ArgumentParser(description='Plan one fleet fill.')
    ap.add_argument('verb', choices=['run', 'slots', 'ranks'])
    ap.add_argument('--doc')
    ap.add_argument('--manifest')
    ap.add_argument('--parent')
    ap.add_argument('--bucket')
    ap.add_argument('--ledger')
    ap.add_argument('--chains')
    ap.add_argument('--mirror-dir')
    ap.add_argument('--primary')
    ap.add_argument('--kit', default=HERE)
    ap.add_argument('--run-id', default='')
    ap.add_argument('--start', type=int, default=0)
    ap.add_argument('--record')
    ap.add_argument('--manifests', nargs='*', default=[])
    args = ap.parse_args(argv)
    if args.verb == 'ranks':
        return do_ranks(args)
    if not (args.doc and args.manifest and args.bucket and args.primary):
        ap.error('--doc, --manifest, --bucket and --primary are required')
    if args.verb == 'slots':
        return do_slots(args)
    return do_run(args)


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
