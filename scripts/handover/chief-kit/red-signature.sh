#!/usr/bin/env bash
# red-signature.sh <job-id> [--against <job-id>] | --tell [--end] <part> <link> ...
set -u

usage() {
  echo "usage: red-signature.sh <job-id> [--against <job-id>]  (exit 0 read or same, 1 different, 2 unknown)" >&2
  echo "       red-signature.sh --tell [--end] <part> <link> [<part> <link> ...]  (exit 0 message, 2 unreadable, 3 nothing to send)" >&2
  exit 2
}

if [ "${1:-}" = --tell ]; then
  ids=("$@")
else
  case $# in
    1) ids=("$1") ;;
    3) [ "$2" = --against ] || usage
       ids=("$1" "$3") ;;
    *) usage ;;
  esac
  for id in "${ids[@]}"; do
    case "$id" in ''|*[!0-9]*) usage ;; esac
  done
fi

command -v python3 >/dev/null 2>&1 || { echo "unreadable: python3 is not installed" >&2; exit 2; }

python3 -I - "${ids[@]}" <<'PY'
import hashlib
import itertools
import json
import os
import re
import subprocess
import sys
import unicodedata

CUT = 'unknown: case cut off, read the failed-logs artifact'
STAMP = re.compile(r'^\ufeff?(\d{4}-\d\d-\d\dT[\d:.]+Z ?)?')
ESCAPE = re.compile(
    '(?:\x1b\\]|\x9d).*?(?:\x07|\x1b\\\\|\x9c)'
    '|(?:\x1b[PX^_]|[\x90\x98\x9e\x9f]).*?(?:\x1b\\\\|\x9c)'
    '|(?:\x1b\\[|\x9b)[0-?]*[ -/]*[@-~]?'
    '|\x1b[ -/]*[0-~]?')
HEADER = re.compile(r'^\[(FAIL|CAP EXCEEDED)\] (\S+) (.*)$')
ROW = re.compile(r'^\s*(?:not ok\b|FAIL\b|\[FAIL\])[\s:]*')
COUNT = re.compile(r'^\s*FAIL\s*[:=]\s*(\d+)(\s+(case|test|check|assertion)\S*(\s+failed)?)?\s*$')
PASSING = re.compile(r'\s*(?:\[(?:PASS|SKIP)\]|(?:PASS|SKIP|ok)(?=[\s:]|$))')
SECTION = re.compile(r'\s*(?:==|TEST\b|Case\b)')
RETRY = re.compile(r'^\[RETRY\] (\S+) (?:failed \(rc=(\d+)\)|exceeded its \d+s cap)')
OUTSIDE = re.compile(r'\[LIVE-STATE\] (?!WARN )|home-canary: FAIL (?!runner exited)')
NAMED = re.compile(r'home-canary: FAIL (?!runner exited).*?(?=\s+==>\s|$)')
RANDOM = r'(?=[A-Za-z0-9]*\d[0-9]*[A-Za-z]|(?=[A-Za-z0-9]*[a-z])[A-Za-z0-9][A-Za-z0-9]*[A-Z])'
LINK = re.compile(r'https://github\.com/[\w.-]+/[\w.-]+/actions/runs/(\d+)/job/(\d+)(?:[?#]\S*)?')
OVER = r'(?:exceeded the maximum execution time|has timed out after \d+ minutes)'
LIMIT = re.compile(r'^##\[error\].*' + OVER)


def clean(line):
    line = ESCAPE.sub('', line).replace('\t', ' ')
    return ''.join(c for c in line if unicodedata.category(c) not in ('Cc', 'Cf', 'Zl', 'Zp'))


def normalize(text):
    text = re.sub(r'(?<=/)(run|stmp|prim)\.[A-Za-z0-9]{6}(?=/)', r'\1.X', text)
    text = re.sub(r'(?<=/)(run|stmp|prim)\.(?:' + RANDOM + r'[A-Za-z0-9]{6}|[A-Z][a-z]{5})' + r"""(?=[:'"\s]|$)""", r'\1.X', text)
    text = re.sub(r'(?<=/)tmp\.[A-Z][a-z]{5}(?![\w.])', 'tmp.X', text)
    text = re.sub(r'(?<=/)tmp\.' + RANDOM + r'(?:[A-Za-z0-9]{10}|[A-Za-z0-9]{6})(?![\w.])', 'tmp.X', text)
    text = re.sub(r'\b1[6-9]\d{8}\.\d+ ?', '', text)
    text = re.sub(r'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d+(Z|[+-]\d\d:?\d\d)?', 'T', text)
    text = re.sub(r'\b(pid[ =])\d{3,}', r'\1N', text)
    hashes = {}
    text = re.sub(r'\b(?=[0-9a-f]*\d)(?=[0-9a-f]*[a-f])[0-9a-f]{7,64}\b',
                  lambda m: hashes.setdefault(m.group(0), 'H%d' % (len(hashes) + 1)), text)
    return text.strip()


def compared(body, retry=False):
    return [normalize(l) for l in body if l.strip() and not (retry and PASSING.match(l))]


def sign(kind, rest, body, full):
    rows = [i for i, l in enumerate(body) if ROW.match(l) and not COUNT.match(l)]
    declared = max([int(m.group(1)) for m in map(COUNT.match, body) if m], default=0)
    cases, heads = [], []
    for i in rows:
        head = normalize(ROW.sub('', body[i])) or '-'
        label = re.match(r'([^:]{1,40}):', head)
        cases.append(label.group(1) if label else head.split(' ')[0])
        heads.append(head)
    capped = kind == 'CAP EXCEEDED'
    if capped:
        limit = re.search(r'\bcap (\d+s)\b', rest)
        hung = [l for l in body if PASSING.match(l) or SECTION.match(l) or ROW.match(l)]
        if not limit or not hung:
            return None
        heads.append('CAP EXCEEDED, cap %s, last: %s' % (limit.group(1), normalize(hung[-1])))
    if not (capped and not rows and 'assertions passing' in rest):
        if not rows or len(rows) < declared or (full and len(rows) != declared):
            return None
        if full and not any(PASSING.match(l) or SECTION.match(l) for l in body[:rows[0]]):
            return None
    rc = re.search(r'\brc=(\d+)', rest)
    lines = compared(body) + (['rc=' + rc.group(1)] if rc and rc.group(1) != '1' else [])
    return (' ;; '.join(cases) or '-', ' ;; '.join(heads), tuple(lines))


def block(log, i):
    end = i
    while end < len(log) and log[end] != '-' * 26:
        end += 1
    body = [l[4:] if l.startswith('    ') else '| ' + l for l in log[i:end]]
    return (body if end < len(log) else None), end


def fetch(job, what='actions/jobs/%s/logs'):
    url = 'repos/{owner}/{repo}/' + what % job
    try:
        got = subprocess.run(['gh', 'api', '--allow-escape-sequences', url],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError:
        return None
    for line in got.stderr.decode('utf-8', 'replace').split('\n'):
        if line:
            print('gh: ' + clean(line), file=sys.stderr)
    return got.stdout.decode('utf-8', 'replace') if got.returncode == 0 else None


def read(text):
    log = [clean(STAMP.sub('', l, count=1)) for l in text.split('\n')]
    found, firsts, finals = {}, {}, {}
    shard = [normalize(l) for l in log if OUTSIDE.match(l)]
    listed, odd, failed_steps, i = None, [], 0, 0
    step_failed = False
    while i < len(log):
        line = log[i]
        header, retry = HEADER.match(line), RETRY.match(line)
        if header:
            kind, suite, rest = header.groups()
            j = i + 1
            while j < len(log) and not log[j].startswith('----- last 100 lines') and not HEADER.match(log[j]):
                j += 1
            signature = None
            if j < len(log) and log[j].startswith('----- last 100 lines'):
                body, end = block(log, j + 1)
                if body is not None:
                    full = sum(l.startswith(('    ', '##[')) for l in log[j + 1:end]) >= 100
                    signature = sign(kind, rest, body, full)
                    rc = re.search(r'\brc=(\d+)', rest)
                    finals[suite] = (rc and rc.group(1), set(compared(body, retry=True)))
                i = end
            found.setdefault(suite, []).append(signature)
        elif retry:
            suite, rc = retry.groups()
            body = []
            if i + 1 < len(log) and log[i + 1].startswith('----- first attempt'):
                body, i = block(log, i + 2)
            firsts.setdefault(suite, []).append((rc, set(compared(body or [], retry=True))))
        elif line.startswith('##[group]Run ') or line == 'Post job cleanup.':
            step_failed = False
        elif line.startswith('##[error]'):
            if not step_failed:
                failed_steps += 1
            step_failed = not line.startswith('##[error]Process completed with exit code ')
        elif line == 'Failed suites:':
            listed = listed or []
            while i + 1 < len(log) and log[i + 1].startswith('  '):
                entry = re.match(r'^  (\S+) \((?:rc=|CAP EXCEEDED)', log[i + 1])
                if entry:
                    listed.append(entry.group(1))
                else:
                    odd.append('a summary line was not understood')
                i += 1
        i += 1
    suites = {}
    for suite in set(found) | set(listed or []):
        signatures = found.get(suite, [None])
        signature = signatures[0] if all(s == signatures[0] for s in signatures) else None
        if signature and not all(rc == finals[suite][0] and seen <= finals[suite][1]
                                 for rc, seen in firsts.get(suite, [])):
            signature = None
        suites[suite] = signature
    if listed is None:
        odd.append('no summary, a failed suite may be missing')
    if failed_steps > 1:
        odd.append('another step of the job failed too')
    return suites, odd, sorted(set(shard))


def clip(text, start=0):
    start = max(0, start - 80)
    return ('...' if start else '') + text[start:start + 300] + ('...' if len(text) > start + 300 else '')


def show(job, suites):
    for suite in sorted(suites):
        sig = suites[suite]
        if not sig:
            print('\t'.join((job, suite, CUT)))
            continue
        digest = hashlib.sha256('\n'.join(sig[:2] + sig[2]).encode('utf-8', 'replace')).hexdigest()
        fields = [job, suite, clip(sig[0]), clip(sig[1]), '#' + digest[:12]]
        named = dict.fromkeys(found for line in sig[2] for found in NAMED.findall(line))
        print('\t'.join(fields + ([clip(' + '.join(named))] if named else [])))


def first_difference(x, y):
    pairs = itertools.zip_longest(x[:2] + x[2], y[:2] + y[2], fillvalue='(no line)')
    n, p, q = next((n, p, q) for n, (p, q) in enumerate(pairs) if p != q)
    at = next((i for i, (c, d) in enumerate(zip(p, q)) if c != d), min(len(p), len(q)))
    return ('case', 'line', 'detail')[min(n, 2)], clip(p, at), clip(q, at)


def stopped_at_limit(job):
    notes = fetch(job, 'check-runs/%s/annotations')
    return notes is not None and any(re.search(OVER, note.get('message') or '') for note in json.loads(notes))


def told_of(job, part):
    cancelled = part.endswith('(cancelled)')
    limit = cancelled and stopped_at_limit(job)
    if cancelled and not limit:
        return None
    text = fetch(job)
    over = ['  out of time: the part reached its own limit']
    if text is None:
        return (over if limit else []) + ['  test and line not read: the log could not be fetched'], False
    log = [clean(STAMP.sub('', l, count=1)) for l in text.split('\n')]
    limit = limit or any(LIMIT.match(l) for l in log)
    late = {m.group(2) for m in map(HEADER.match, log)
            if m and (m.group(1) == 'CAP EXCEEDED' or re.search(r'\brc=124\b', m.group(3)))}
    lines = ['  %s: %s%s' % (suite, 'out of time, ' if suite in late else '',
                             clip(sig[1]) if sig else 'line not read')
             for suite, sig in sorted(read(text)[0].items())]
    if not lines:
        rows = [l for l in log if ROW.match(l) and not COUNT.match(l)]
        errors = [l for l in log if l.startswith('##[error]') and 'Process completed with exit code' not in l]
        lines = ['  ' + clip(l.strip()) for l in rows[:3] or errors[:1]] or ['  test and line not read']
    return (over if limit else []) + lines, True


def tell(argv):
    end = argv[:1] == ['--end']
    argv = argv[1:] if end else argv
    if not argv or len(argv) % 2:
        print('unreadable: --tell takes pairs of part and link', file=sys.stderr)
        return 2
    runs, code = {}, 3
    for part, link in zip(argv[::2], argv[1::2]):
        found = LINK.fullmatch(link)
        if found:
            runs.setdefault(found.group(1), {})[found.group(2)] = (clean(part), clean(link))
        else:
            print('not read, not a part of a run: %s' % clean(link))
            code = 0
    state = os.environ.get('RED_PART_STATE') or os.path.join(os.path.expanduser('~'), '.himmel', 'state', 'red-part')
    os.makedirs(state, exist_ok=True)
    for run, parts in runs.items():
        mark = os.path.join(state, run)
        before, known = os.path.exists(mark), set()
        if before:
            if not end:
                continue
            with open(mark) as f:
                known = set(f.read().split())
        out, done = [], []
        for job, (part, link) in parts.items():
            told = None if job in known else told_of(job, part)
            if told is not None:
                out += ['%s  %s' % (part, link)] + told[0]
                done += [job] if told[1] or end else []
        if out:
            print('RED on GitHub, run %s%s:' % (run, ', further parts' if before else ''))
            print('\n'.join(out))
            sys.stdout.flush()
            with open(mark, 'a') as f:
                f.write(''.join(job + '\n' for job in done))
            code = 0
    return code


def main(argv):
    if argv[:1] == ['--tell']:
        return tell(argv[1:])
    jobs = []
    for job in argv:
        text = fetch(job)
        if text is None:
            print('unreadable: the log of job %s could not be fetched' % job, file=sys.stderr)
            return 2
        suites, odd, shard = read(text)
        if not suites:
            print('unreadable: job %s shows no failed suite of the shell runner' % job, file=sys.stderr)
            return 2
        jobs.append((job, suites, odd, shard))

    if len(jobs) == 1:
        job, suites, odd, shard = jobs[0]
        show(job, suites)
        for line in shard:
            print('%s\tshard\t%s' % (job, line))
        for why in odd:
            print('unknown: job %s: %s' % (job, why))
        return 0 if not odd and all(suites.values()) else 2

    (a, sa, oa, ha), (b, sb, ob, hb) = jobs
    notes, different, unknown = [], False, bool(oa or ob)
    for suite in sorted(set(sa) | set(sb)):
        if suite not in sa or suite not in sb:
            have, miss, odd = (a, b, ob) if suite in sa else (b, a, oa)
            if odd:
                unknown = True
                notes.append('unknown\t%s\tnot found in job %s, which was not read whole' % (suite, miss))
            else:
                different = True
                notes.append('DIFFERENT\t%s\tsuite: failed in job %s, not in job %s' % (suite, have, miss))
        elif sa[suite] is None or sb[suite] is None:
            unknown = True
            notes.append('unknown\t%s\tcase cut off' % suite)
        elif sa[suite] == sb[suite]:
            notes.append('SAME\t%s' % suite)
        else:
            different = True
            part, x, y = first_difference(sa[suite], sb[suite])
            notes.append('DIFFERENT\t%s\t%s: job %s "%s" / job %s "%s"' % (suite, part, a, x, b, y))
    if ha != hb and not (oa or ob):
        different = True
        notes.append('DIFFERENT\tshard\tjob %s "%s" / job %s "%s"' % (a, ' + '.join(ha), b, ' + '.join(hb)))
    for job, odd in ((a, oa), (b, ob)):
        notes.extend('unknown\tjob %s\t%s' % (job, why) for why in odd)
    print('DIFFERENT' if different else CUT if unknown else 'SAME')
    show(a, sa)
    show(b, sb)
    print('\n'.join(notes))
    return 1 if different else 2 if unknown else 0


sys.stdout.reconfigure(errors='replace')
try:
    code = main(sys.argv[1:])
except Exception as error:
    print('unreadable: %s' % type(error).__name__, file=sys.stderr)
    code = 2
sys.exit(code)
PY
