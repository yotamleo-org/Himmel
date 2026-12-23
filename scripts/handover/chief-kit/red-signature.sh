#!/usr/bin/env bash
# red-signature.sh <job-id> [--against <job-id>]
set -u

usage() {
  echo "usage: red-signature.sh <job-id> [--against <job-id>]" >&2
  echo "  one job: one line per failed suite, job/suite/case/failing line/reason, tab-separated" >&2
  echo "  exit: 0 read (with --against: same), 1 different, 2 unreadable or unknown" >&2
  exit 2
}

case $# in
  1) ids=("$1") ;;
  3) [ "$2" = --against ] || usage
     ids=("$1" "$3") ;;
  *) usage ;;
esac
for id in "${ids[@]}"; do
  case "$id" in ''|*[!0-9]*) usage ;; esac
done

command -v python3 >/dev/null 2>&1 || { echo "unreadable: python3 is not installed" >&2; exit 2; }

python3 -I - "${ids[@]}" <<'PY'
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
NEXT = re.compile(r'^\s*(PASS|FAIL|SKIP|ok|not ok|\[FAIL\]|==)(\W|$)')
TAIL = re.compile(r'(?:\s\|)?\s==> \S+ <==')
REASON = re.compile(r'(?:home-canary: FAIL|CAP EXCEEDED).*?(?=(?:\s\|)?\s==> \S+ <==|$)')
RETRY = re.compile(r'^\[RETRY\] (\S+) (?:failed \(rc=(\d+)\)|exceeded its \d+s cap)')
RANDOM = r'(?=[A-Za-z0-9]*\d|[A-Za-z0-9][A-Za-z0-9]*[A-Z])'

RANDOM_LONG = r'(?=[A-Za-z0-9]*\d[0-9]*[A-Za-z]|(?=[A-Za-z0-9]*[a-z])[A-Za-z0-9][A-Za-z0-9]*[A-Z])'


def clean(line):
    line = ESCAPE.sub('', line).replace('\t', ' ')
    return ''.join(c for c in line if unicodedata.category(c) not in ('Cc', 'Cf', 'Zl', 'Zp'))


def normalize(text):
    text = re.sub(r'(?<=/)(run|stmp|prim|tmp)([.-])' + RANDOM + r'[A-Za-z0-9]{6}(?![\w.])', r'\1\2X', text)
    text = re.sub(r'(?<=/)tmp\.' + RANDOM_LONG + r'[A-Za-z0-9]{10}(?![\w.])', 'tmp.X', text)
    text = re.sub(r'(?<=/)([\w-]+)\.(?=[A-Za-z0-9]*\d)(?=[A-Za-z0-9]*[A-Z])[A-Za-z0-9]{6}(?=/)', r'\1.X', text)
    text = re.sub(r'\b1[6-9]\d{8}\.\d+ ?', '', text)
    text = re.sub(r'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d+(Z|[+-]\d\d:?\d\d)?', 'T', text)
    text = re.sub(r'\b(pid[ =])\d{3,}', r'\1N', text)
    hashes = {}
    text = re.sub(r'\b(?=[0-9a-f]*\d)(?=[0-9a-f]*[a-f])[0-9a-f]{7,64}\b',
                  lambda m: hashes.setdefault(m.group(0), 'H%d' % (len(hashes) + 1)), text)
    return text.strip()


def case_rows(body):
    return [i for i, l in enumerate(body) if ROW.match(l) and not COUNT.match(l)]


def declared_count(body):
    return max([int(m.group(1)) for m in map(COUNT.match, body) if m], default=0)


def read_case(body, i):
    text = ROW.sub('', body[i])
    used = [i]
    for j in range(i + 1, len(body)):
        if NEXT.match(body[j]):
            break
        used.append(j)
    dump = [text] + [body[j] for j in used[1:]]
    own = [normalize(found) for line in dump for found in REASON.findall(line)]
    return normalize(TAIL.split(text)[0]) or '-', ' + '.join(own) or '-', used


def sign(kind, rest, body, full):
    # None: the dump is not all there
    capped = kind == 'CAP EXCEEDED'
    limit = re.search(r'\bcap (\d+s)\b', rest)
    cap = 'CAP EXCEEDED, cap %s' % (limit.group(1) if limit else 'not shown')
    rows = case_rows(body)
    declared = declared_count(body)
    passing = capped and not rows and 'assertions passing' in rest
    if not passing:
        if not rows or len(rows) < declared or (full and len(rows) != declared):
            return None
    cases, lines, reasons, used = [], [], [], set()
    for i in rows:
        head, reason, own = read_case(body, i)
        label = re.match(r'([^:]{1,40}):', head)
        cases.append(label.group(1) if label else head.split(' ')[0])
        lines.append(head)
        reasons.append(reason)
        used.update(own)
    if capped:
        reasons.append(cap + (', assertions passing' if passing else ''))
    rc = re.search(r'\brc=(\d+)', rest)
    if rc and rc.group(1) != '1':
        reasons.append('rc=' + rc.group(1))
    reasons.extend('other: ' + found for found in stray_reasons(body, used))
    if all(r == '-' for r in reasons):
        reasons = ['-']
    if passing:
        return ('-', reasons[0], ' ;; '.join(reasons[1:]) or '-')
    return (' ;; '.join(cases), ' ;; '.join(lines), ' ;; '.join(reasons))


def stray_reasons(body, used=()):
    return [normalize(found) for j, line in enumerate(body)
            if j not in used and not re.match(r'\s*(PASS|SKIP|ok)\b', line)
            for found in REASON.findall(line)]


def agrees(first, final):
    # what the first attempt's short tail shows must also be in the final dump
    rc, body = first
    final_rc, final_capped, final_body = final
    if (rc is None) != final_capped or (rc is not None and rc != final_rc):
        return False
    count, final_count = declared_count(body), declared_count(final_body)
    if count and final_count and count != final_count:
        return False
    if not set(stray_reasons(body)) <= set(stray_reasons(final_body)):
        return False
    seen = [read_case(final_body, i)[:2] for i in case_rows(final_body)]
    for i in case_rows(body):
        head, reason, _ = read_case(body, i)
        if not any(head == h and reason in ('-', r) for h, r in seen):
            return False
    return True


def block(log, i):
    # the runner indents a dump by four; an unindented line in it is another stream's
    end = i
    while end < len(log) and log[end] != '-' * 26:
        end += 1
    return ([l[4:] for l in log[i:end] if l.startswith('    ')] if end < len(log) else None), end


def fetch(job):
    url = 'repos/{owner}/{repo}/actions/jobs/%s/logs' % job
    try:
        got = subprocess.run(['gh', 'api', '--allow-escape-sequences', url],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError:
        return None
    for line in got.stderr.decode('utf-8', 'replace').split('\n'):
        if line:
            print(clean(line), file=sys.stderr)
    return got.stdout.decode('utf-8', 'replace') if got.returncode == 0 else None


def read(text):
    log = [clean(STAMP.sub('', l, count=1)) for l in text.split('\n')]
    found, firsts, finals, live, shard = {}, {}, {}, {}, []
    for line in log:
        state = re.match(r'^\[LIVE-STATE\] (?!WARN )(\S+) \u2014 (.*)$', line)
        if state:
            live.setdefault(state.group(1), []).append(normalize(state.group(2)))
        elif line.startswith('home-canary: FAIL') and not line.startswith('home-canary: FAIL runner exited'):
            shard.append(normalize(line))
    listed, odd, errors, i = None, [], 0, 0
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
                    signature = sign(kind, rest, body, end - j - 1 >= 100)
                    rc = re.search(r'\brc=(\d+)', rest)
                    finals[suite] = (rc and rc.group(1), kind == 'CAP EXCEEDED', body)
                i = end
            found.setdefault(suite, []).append(signature)
        elif retry:
            suite, rc = retry.groups()
            body = []
            if i + 1 < len(log) and log[i + 1].startswith('----- first attempt'):
                body, i = block(log, i + 2)
            firsts.setdefault(suite, []).append((rc, body or []))
        elif line.startswith('##[error]'):
            errors += 1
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
        if signature and not all(agrees(first, finals[suite]) for first in firsts.get(suite, [])):
            signature = None
        if signature and suite in live:
            signature = signature[:2] + (' ;; '.join([signature[2]] + live[suite]),)
        suites[suite] = signature
    if listed is None:
        odd.append('no summary, a failed suite may be missing')
    if errors > 1:
        odd.append('another step of the job failed too')
    return suites, odd, sorted(set(shard))


def show(job, suites):
    for suite in sorted(suites):
        fields = suites[suite] or (CUT,)
        print('\t'.join((job, suite) + fields))


def main(argv):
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
            part, x, y = next(t for t in zip(('case', 'line', 'reason'), sa[suite], sb[suite]) if t[1] != t[2])
            notes.append('DIFFERENT\t%s\t%s: job %s "%s" / job %s "%s"' % (suite, part, a, x, b, y))
    if ha != hb and not (oa or ob):
        different = True
        notes.append('DIFFERENT\tshard\tcanary: job %s "%s" / job %s "%s"' % (a, ' + '.join(ha), b, ' + '.join(hb)))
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
