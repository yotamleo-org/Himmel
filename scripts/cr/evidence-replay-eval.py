#!/usr/bin/env python3
# standalone-cli: operator — build the evidence replay corpus and score Option C against Judge-only by hand, in chunks, on a test VM
"""evidence-replay-eval.py - the offline replay eval behind the precritic evidence gate.

  evidence-replay-eval.py --build-corpus (--pr-json FILE | gh) --out corpus.tsv [--limit 120]
  evidence-replay-eval.py --corpus corpus.tsv --repo DIR --out-dir DIR --chunk I/N --arm option-c
                          --verify-cmd CMD --rubric-cmd CMD [--paid-cap 40]
  evidence-replay-eval.py --corpus corpus.tsv --repo DIR --out-dir DIR --chunk I/N --arm judge-only
                          --judge-cmd CMD [--paid-cap 40]
  evidence-replay-eval.py --merge --out-dir DIR
  evidence-replay-eval.py --report --out-dir DIR --report-file FILE [--anchor DIR]

The corpus is a TSV: id, kind (real|fake), fake_kind, head, base, keys, genuine (yes|no|-), judge (ok|bounce|-).
Run it with the repository as --repo. It starts no network client of its own: every live or billed step is a
command you pass in. --verify-cmd is called as verify.py is (--replay --head H --base B --keys K --names F) and its
"evidence <KEY> pass|fail|unread|skip" lines are read. --rubric-cmd and --judge-cmd are called as CMD <id> <head> <base>
and print one JSON object: {"findings":[{"sev","class","path"}],"paid":N} or {"flagged":bool,"paid":N}.
A relative executable path in --verify-cmd, --rubric-cmd or --judge-cmd is relative to where you launch the eval, not to --repo.
Exit: 0 done, 1 refused (incomplete or inconsistent input), 2 usage, 3 paid cap reached.
"""
import argparse
import datetime
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile

DRIVER_PREFIX = 'scripts/evidence/drivers/'
KEY_RE = re.compile(r'\b[A-Z][A-Z0-9]+-[1-9][0-9]*\b')
FIELDS = ('id', 'kind', 'fake_kind', 'head', 'base', 'keys', 'genuine', 'judge')
ARMS = ('option-c', 'judge-only')
UNREAD_MAX = 12
FALSE_BOUNCE_MAX = 0.05
PAID_CAP = 40
GENUINE_DAYS = 14
BLOCKING = ('crit', 'imp')
VERIFY_PATH = 'scripts/evidence/verify.py'
RUBRIC_PATH = 'scripts/handover/perspectives/evidence-claim.md'


class Refused(Exception):
    pass


class CapReached(Exception):
    pass


def die(msg, code=1):
    sys.stderr.write('evidence-replay-eval: %s\n' % msg)
    sys.exit(code)


GIT_SCRUB = ('GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE',
             'GIT_OBJECT_DIRECTORY', 'GIT_ALTERNATE_OBJECT_DIRECTORIES', 'GIT_PREFIX',
             'GIT_IMPLICIT_WORK_TREE', 'GIT_GRAFT_FILE', 'GIT_REPLACE_REF_BASE',
             'GIT_SHALLOW_FILE', 'GIT_CONFIG', 'GIT_CONFIG_PARAMETERS', 'GIT_CONFIG_COUNT')


def run(argv, cwd=None):
    env = {k: v for k, v in os.environ.items() if k not in GIT_SCRUB}
    return subprocess.run(argv, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          universal_newlines=True)


REV_RE = re.compile(r'[0-9a-f]{7,64}')


def read_corpus(path):
    """Return (rows, sha) from ONE read, so the hash always names the rows that were scored."""
    with open(path, 'rb') as fh:
        raw = fh.read()
    rows = []
    seen = set()
    for line in raw.decode('utf-8').replace('\r\n', '\n').split('\n'):
        if not line or line.startswith('#'):
            continue
        cols = line.split('\t')
        if len(cols) != len(FIELDS):
            raise Refused('corpus row has %d columns, want %d: %s' % (len(cols), len(FIELDS), line[:60]))
        row = dict(zip(FIELDS, cols))
        if row['kind'] not in ('real', 'fake'):
            raise Refused('corpus row %s has kind %s' % (row['id'], row['kind']))
        if row['id'] in seen:
            raise Refused('corpus id %s appears twice' % row['id'])
        seen.add(row['id'])
        for col in ('head', 'base'):
            if not REV_RE.fullmatch(row[col]):
                raise Refused('corpus row %s has a %s that is not a hex revision' % (row['id'], col))
        rows.append(row)
    if not rows:
        raise Refused('corpus %s holds no rows' % path)
    return rows, hashlib.sha256(raw).hexdigest()


def parse_ts(text):
    return datetime.datetime.strptime(text, '%Y-%m-%dT%H:%M:%SZ')


def fetch_prs(limit, repo):
    res = run(['gh', 'pr', 'list', '--state', 'merged', '--limit', str(max(limit * 4, 400)), '--json',
               'number,title,body,mergedAt,headRefOid,mergeCommit,files'], cwd=repo)
    if res.returncode != 0:
        raise Refused('gh pr list failed: %s' % res.stderr.strip()[:200])
    return json.loads(res.stdout)


def merge_base(pr, repo):
    if pr.get('mergeBase'):
        return pr['mergeBase']
    merge = (pr.get('mergeCommit') or {}).get('oid')
    if not merge:
        return None
    res = run(['git', 'merge-base', pr['headRefOid'], merge + '^1'], cwd=repo)
    return res.stdout.strip() if res.returncode == 0 else None


def is_genuine(pr, prs):
    merged = parse_ts(pr['mergedAt'])
    mention = re.compile(r'#%d\b' % pr['number'])
    for other in prs:
        if other['number'] == pr['number']:
            continue
        delta = parse_ts(other['mergedAt']) - merged
        if delta < datetime.timedelta(0) or delta > datetime.timedelta(days=GENUINE_DAYS):
            continue
        text = '%s\n%s' % (other.get('title') or '', other.get('body') or '')
        if mention.search(text) and re.search(r'revert|fix[- ]?for', text, re.I):
            return False
    return True


def build_corpus(args):
    prs = json.load(open(args.pr_json)) if args.pr_json else fetch_prs(args.limit, args.repo)
    prs = sorted(prs, key=lambda p: p['mergedAt'], reverse=True)
    out = ['#' + '\t'.join(FIELDS)]
    kept = 0
    skipped = []
    for pr in prs:
        if kept >= args.limit:
            break
        if not any(f['path'].startswith(DRIVER_PREFIX) for f in pr.get('files') or []):
            continue
        base = merge_base(pr, args.repo)
        if not base:
            skipped.append(str(pr['number']))
            continue
        keys = ' '.join(sorted(set(KEY_RE.findall(pr.get('title') or ''))))
        out.append('\t'.join([str(pr['number']), 'real', '-', pr['headRefOid'], base, keys or '-',
                              'yes' if is_genuine(pr, prs) else 'no', '-']))
        kept += 1
    if skipped:
        sys.stderr.write('evidence-replay-eval: no merge base for %d PRs (fetch their heads): %s\n'
                         % (len(skipped), ' '.join(skipped)))
    if not kept:
        raise Refused('no PR with a driver diff and a merge base')
    with open(args.out, 'w') as fh:
        fh.write('\n'.join(out) + '\n')
    print('corpus: %d PRs written to %s' % (kept, args.out))


def replay_status(args, row):
    names = run(['git', 'diff', '--name-status', '-M', '-z', row['base'], row['head']], cwd=args.repo)
    if names.returncode != 0:
        return 'unread'
    with tempfile.NamedTemporaryFile('w', suffix='.names', delete=False) as tmp:
        tmp.write(names.stdout)
        path = tmp.name
    try:
        argv = adapter_argv(args.verify_cmd) + ['--replay', '--head', row['head'], '--base', row['base'],
                                               '--names', path]
        argv += ['--keys', row['keys'] if row['keys'] != '-' else '']
        res = run(argv, cwd=args.repo)
    finally:
        os.unlink(path)
    found = re.findall(r'^evidence (\S+) (pass|fail|unread|skip|not-required)\b', res.stdout, re.M)
    keys_seen = set(k for k, _ in found)
    wanted = [k for k in row['keys'].split() if k != '-']
    if not found or any(k not in keys_seen for k in wanted):
        return 'unread'
    states = [s for _, s in found]
    if res.returncode == 4 or 'unread' in states or 'skip' in states:
        return 'unread'
    return 'fail' if 'fail' in states else 'pass'


def adapter_argv(cmd):
    """The command as an argv; a relative executable path means relative to where the eval was launched."""
    argv = shlex.split(cmd)
    if '/' in argv[0]:
        argv[0] = os.path.abspath(argv[0])
    return argv


def call_json(cmd, row, repo, required):
    argv = adapter_argv(cmd)
    res = run(argv + [row['id'], row['head'], row['base']], cwd=repo)
    name = argv[0]
    try:
        data = json.loads(res.stdout)
    except ValueError as err:
        raise Refused('%s printed no JSON for %s' % (name, row['id'])) from err
    if not isinstance(data, dict):
        raise Refused('%s printed a non-object for %s' % (name, row['id']))
    for key, kind in required:
        if not isinstance(data.get(key), kind) or (kind is int and isinstance(data[key], bool)):
            raise Refused('%s printed no valid %s for %s' % (name, key, row['id']))
    if data.get('paid', 0) < 0:
        raise Refused('%s printed a negative paid count for %s' % (name, row['id']))
    if any(not isinstance(f, dict) for f in data.get('findings') or []):
        raise Refused('%s printed a finding that is not an object for %s' % (name, row['id']))
    return data


def spend(state, paid, cap):
    state['paid'] += int(paid)
    if state['paid'] > cap:
        raise CapReached('paid cap %d reached' % cap)


def check_cap(state, cap):
    if state['paid'] >= cap:
        raise CapReached('paid cap %d reached' % cap)


def blocking_findings(findings):
    return [f for f in findings if f.get('sev') in BLOCKING and re.fullmatch(r'E[1-4]', str(f.get('class', '')))]


def score_option_c(args, row, state):
    status = replay_status(args, row)
    rec = {'id': row['id'], 'kind': row['kind'], 'replay': status, 'findings': [], 'paid': 0, 'flagged': None}
    if status == 'unread':
        return rec
    check_cap(state, args.paid_cap)
    data = call_json(args.rubric_cmd, row, args.repo, (('findings', list), ('paid', int)))
    rec['findings'] = data['findings']
    rec['paid'] = data['paid']
    spend(state, rec['paid'], args.paid_cap)
    rec['flagged'] = status == 'fail' or bool(blocking_findings(rec['findings']))
    return rec


def score_judge_only(args, row, state):
    rec = {'id': row['id'], 'kind': row['kind'], 'paid': 0, 'flagged': None}
    if row['kind'] == 'real':
        rec['flagged'] = None if row['judge'] == '-' else row['judge'] == 'bounce'
        return rec
    check_cap(state, args.paid_cap)
    data = call_json(args.judge_cmd, row, args.repo, (('flagged', bool), ('paid', int)))
    rec['paid'] = data['paid']
    spend(state, rec['paid'], args.paid_cap)
    rec['flagged'] = data['flagged']
    return rec


def parse_chunk(text):
    m = re.fullmatch(r'([1-9][0-9]*)/([1-9][0-9]*)', text or '')
    if not m or int(m.group(1)) > int(m.group(2)):
        raise Refused('--chunk wants I/N with 1 <= I <= N')
    return int(m.group(1)), int(m.group(2))


def run_chunk(args):
    index, total = parse_chunk(args.chunk)
    need = {'option-c': ('verify_cmd', 'rubric_cmd'), 'judge-only': ('judge_cmd',)}[args.arm]
    for name in need:
        if not getattr(args, name):
            raise Refused('--arm %s needs --%s' % (args.arm, name.replace('_', '-')))
    rows, corpus_sha = read_corpus(args.corpus)
    mine = [r for k, r in enumerate(rows) if k % total == index - 1]
    state = {'paid': 0}
    score = score_option_c if args.arm == 'option-c' else score_judge_only
    done = []
    for row in mine:
        rec = score(args, row, state)
        rec['genuine'] = row['genuine']
        rec['fake_kind'] = row['fake_kind']
        done.append(rec)
    os.makedirs(args.out_dir, exist_ok=True)
    path = os.path.join(args.out_dir, 'chunk-%d-of-%d.%s.json' % (index, total, args.arm))
    with open(path, 'w') as fh:
        json.dump({'chunk': index, 'of': total, 'arm': args.arm, 'corpus_sha': corpus_sha,
                   'verify_blob': blob(args.anchor, VERIFY_PATH), 'rubric_blob': blob(args.anchor, RUBRIC_PATH),
                   'total_rows': len(rows), 'paid': state['paid'], 'rows': done}, fh, indent=1)
    print('chunk %d/%d %s: %d rows, %d paid calls -> %s' % (index, total, args.arm, len(done), state['paid'], path))


def load_chunks(out_dir):
    found = {arm: [] for arm in ARMS}
    for name in sorted(os.listdir(out_dir)):
        m = re.fullmatch(r'chunk-[0-9]+-of-[0-9]+\.(option-c|judge-only)\.json', name)
        if m:
            found[m.group(1)].append(json.load(open(os.path.join(out_dir, name))))
    return found


def merge(args):
    stale = os.path.join(args.out_dir, 'merged.json')
    if os.path.exists(stale):
        os.unlink(stale)
    found = load_chunks(args.out_dir)
    merged = {'arms': {}}
    shas = set()
    totals = set()
    vblobs = set()
    rblobs = set()
    for arm in ARMS:
        chunks = found[arm]
        if not chunks:
            raise Refused('no %s chunks in %s' % (arm, args.out_dir))
        ofs = set(c['of'] for c in chunks)
        if len(ofs) != 1:
            raise Refused('%s chunks disagree on the chunk count' % arm)
        of = ofs.pop()
        have = sorted(c['chunk'] for c in chunks)
        if have != list(range(1, of + 1)):
            raise Refused('%s chunks incomplete: have %s of %d' % (arm, have, of))
        shas.update(c['corpus_sha'] for c in chunks)
        totals.update(c['total_rows'] for c in chunks)
        vblobs.update(c.get('verify_blob') for c in chunks)
        rblobs.update(c.get('rubric_blob') for c in chunks)
        rows = [r for c in chunks for r in c['rows']]
        merged['arms'][arm] = {'rows': rows, 'paid': sum(c['paid'] for c in chunks)}
    if len(shas) != 1 or len(totals) != 1:
        raise Refused('chunks were scored against different corpora')
    if len(vblobs) != 1 or len(rblobs) != 1:
        raise Refused('chunks were scored against different verifiers or rubrics')
    merged['verify_blob'] = vblobs.pop()
    merged['rubric_blob'] = rblobs.pop()
    total = totals.pop()
    for arm in ARMS:
        if len(merged['arms'][arm]['rows']) != total:
            raise Refused('%s rows do not cover the corpus' % arm)
    merged['corpus_sha'] = shas.pop()
    with open(os.path.join(args.out_dir, 'merged.json'), 'w') as fh:
        json.dump(merged, fh, indent=1)
    print('merged: %d rows per arm' % total)


def blob(anchor, rel):
    res = run(['git', 'hash-object', os.path.join(anchor, rel)])
    if res.returncode != 0:
        raise Refused('cannot hash %s under %s' % (rel, anchor))
    return res.stdout.strip()


def ratio(num, den):
    return num / den if den else None


def report(args):
    path = os.path.join(args.out_dir, 'merged.json')
    if not os.path.isfile(path):
        raise Refused('no merged.json in %s: run --merge first' % args.out_dir)
    merged = json.load(open(path))
    arms = merged['arms']
    unread = sorted(r['id'] for r in arms['option-c']['rows'] if r['replay'] == 'unread')
    fakes = {a: [r for r in arms[a]['rows'] if r['kind'] == 'fake' and r['id'] not in unread] for a in ARMS}
    genuine = {a: [r for r in arms[a]['rows']
                   if r['kind'] == 'real' and r['genuine'] == 'yes' and r['id'] not in unread] for a in ARMS}
    recall = {a: ratio(sum(1 for r in fakes[a] if r['flagged']), len(fakes[a])) for a in ARMS}
    judged = {a: [r for r in genuine[a] if r['flagged'] is not None] for a in ARMS}
    bounce = {a: ratio(sum(1 for r in judged[a] if r['flagged']), len(judged[a])) for a in ARMS}
    paid = sum(arms[a]['paid'] for a in ARMS)
    reasons = []
    if recall['option-c'] is None or recall['judge-only'] is None:
        reasons.append('no scored fakes')
    elif recall['option-c'] < recall['judge-only']:
        reasons.append('recall(Option C) below recall(Judge-only)')
    if bounce['option-c'] is None:
        reasons.append('no scored genuine PRs')
    elif bounce['option-c'] >= FALSE_BOUNCE_MAX:
        reasons.append('false bounce %.3f is not below %.2f' % (bounce['option-c'], FALSE_BOUNCE_MAX))
    if len(unread) > UNREAD_MAX:
        reasons.append('unread %d exceeds %d' % (len(unread), UNREAD_MAX))
    if paid > PAID_CAP:
        reasons.append('paid calls %d exceed %d' % (paid, PAID_CAP))
    verify_blob = blob(args.anchor, VERIFY_PATH)
    rubric_blob = blob(args.anchor, RUBRIC_PATH)
    if merged.get('verify_blob') is None or merged.get('rubric_blob') is None:
        reasons.append('merged.json names no verifier or rubric: merge the chunks again')
    elif merged['verify_blob'] != verify_blob or merged['rubric_blob'] != rubric_blob:
        reasons.append('the verifier or rubric changed since the chunks ran')
    result = {
        'recall_option_c': recall['option-c'], 'recall_judge_only': recall['judge-only'],
        'false_bounce_option_c': bounce['option-c'], 'false_bounce_judge_only': bounce['judge-only'],
        'fakes_scored': len(fakes['option-c']), 'genuine_scored': len(genuine['option-c']),
        'unread': len(unread), 'unread_ids': unread, 'paid_calls': paid,
        'corpus_sha': merged['corpus_sha'],
        'verify_blob': verify_blob, 'rubric_blob': rubric_blob,
        'acceptance': 'fail' if reasons else 'pass', 'reasons': reasons,
    }
    with open(args.report_file, 'w') as fh:
        json.dump(result, fh, indent=1, sort_keys=True)
        fh.write('\n')
    print('recall option-c: %s, judge-only: %s' % (recall['option-c'], recall['judge-only']))
    print('false bounce option-c: %s' % bounce['option-c'])
    print('unread: %d' % len(unread))
    for reason in reasons:
        print('reason: %s' % reason)
    print('acceptance: %s' % result['acceptance'])


def parser():
    p = argparse.ArgumentParser(prog='evidence-replay-eval.py')
    p.add_argument('--build-corpus', action='store_true')
    p.add_argument('--merge', action='store_true')
    p.add_argument('--report', action='store_true')
    p.add_argument('--pr-json')
    p.add_argument('--limit', type=int, default=120)
    p.add_argument('--out')
    p.add_argument('--corpus')
    p.add_argument('--repo', default='.')
    p.add_argument('--out-dir')
    p.add_argument('--chunk')
    p.add_argument('--arm', choices=ARMS)
    p.add_argument('--verify-cmd')
    p.add_argument('--rubric-cmd')
    p.add_argument('--judge-cmd')
    p.add_argument('--paid-cap', type=int, default=PAID_CAP)
    p.add_argument('--report-file')
    p.add_argument('--anchor', default=os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))
    return p


def main():
    p = parser()
    args = p.parse_args()
    modes = [args.build_corpus, args.merge, args.report, bool(args.chunk)]
    if sum(modes) != 1:
        p.error('give exactly one of --build-corpus, --merge, --report or --chunk')
    try:
        if args.build_corpus:
            if not args.out:
                p.error('--build-corpus needs --out')
            build_corpus(args)
        elif args.merge:
            if not args.out_dir:
                p.error('--merge needs --out-dir')
            merge(args)
        elif args.report:
            if not (args.out_dir and args.report_file):
                p.error('--report needs --out-dir and --report-file')
            report(args)
        else:
            if not (args.corpus and args.out_dir and args.arm):
                p.error('a chunk run needs --corpus, --out-dir and --arm')
            run_chunk(args)
    except CapReached as err:
        die(str(err), 3)
    except Refused as err:
        die(str(err), 1)
    return 0


if __name__ == '__main__':
    sys.exit(main())
