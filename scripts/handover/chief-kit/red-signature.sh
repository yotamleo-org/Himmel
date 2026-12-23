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

python3 -I - "${ids[@]}" <<'PY'
import re
import subprocess
import sys

CUT = 'unknown: case cut off, read the failed-logs artifact'
STAMP = re.compile(r'^\ufeff?(\d{4}-\d\d-\d\dT[\d:.]+Z ?)?')
ANSI = re.compile(r'\x1b\[[0-9;]*[A-Za-z]')
HEADER = re.compile(r'^\[(FAIL|CAP EXCEEDED)\] (\S+) (.*)$')
ROW = re.compile(r'^\s*(?:not ok\b|FAIL\b|\[FAIL\])[\s:]*')
COUNT = re.compile(r'^\s*FAIL\s*[:=]\s*(\d+)(\s+(case|test|check|assertion)\S*(\s+failed)?)?\s*$')
NEXT = re.compile(r'^\s*(PASS|FAIL|SKIP|ok|not ok|\[FAIL\]|==)(\W|$)')
REASON = re.compile(r'(?:home-canary: FAIL|CAP EXCEEDED).*?(?=\s{2,}|\s==>|$)')


def normalize(text):
    text = re.sub(r'(?<![\w$}>.])(?:/[\w.+-]+)+/', '<dir>/', text)
    text = re.sub(r'\b(run|stmp|prim|tmp)([.-])(?=[A-Za-z0-9]*[A-Z0-9])[A-Za-z0-9]{6,}\b', r'\1\2X', text)
    text = re.sub(r'([\w-]+)\.(?=[A-Za-z0-9]*\d)(?=[A-Za-z0-9]*[A-Z])[A-Za-z0-9]{6,12}\b', r'\1.X', text)
    text = re.sub(r'\d{4}-\d\d-\d\d(T[\d:.]+Z?)?', 'T', text)
    text = re.sub(r'\b\d\d:\d\d(:\d\d)?(\.\d+)?\b', 'T', text)
    text = re.sub(r'\b\d+(\.\d+)?\s?(ms|s|secs?|seconds?)\b', 'Ns', text)
    text = re.sub(r'\b\d{9,}(\.\d+)?\b', 'N', text)
    text = re.sub(r'\b(?=[0-9a-f]*\d)(?=[0-9a-f]*[a-f])[0-9a-f]{7,64}\b', 'H', text)
    text = re.sub(r'\b(pid[ =])\d+', r'\1N', text)
    return ' '.join(text.split())


def sign(kind, rest, body):
    """(case, line, reason) of one failed suite's dump, or None when it is not all there."""
    capped = kind == 'CAP EXCEEDED'
    rows = [i for i, l in enumerate(body) if ROW.match(l) and not COUNT.match(l)]
    declared = [int(m.group(1)) for m in map(COUNT.match, body) if m and int(m.group(1))]
    if capped and not rows and 'assertions passing' in rest:
        return ('-', 'CAP EXCEEDED, assertions passing', '-')
    if not rows or (declared and len(rows) < declared[-1]) or (not declared and len(body) >= 100):
        return None
    cases, lines, reasons = [], [], []
    for i in rows:
        text = ROW.sub('', body[i])
        head = normalize(re.split(r' ev: | ==> ', text)[0])
        label = re.match(r'([^:]{1,40}):', head)
        cases.append(label.group(1) if label else head.split(' ')[0] if head else '-')
        lines.append(head or '-')
        dump = [text]
        for more in body[i + 1:]:
            if NEXT.match(more):
                break
            dump.append(more)
        for line in dump:
            for found in REASON.findall(line):
                found = normalize(found)
                if found not in reasons:
                    reasons.append(found)
    if capped:
        reasons.append('CAP EXCEEDED')
    return (' ;; '.join(cases), ' ;; '.join(lines), ' ;; '.join(reasons) or '-')


def fetch(job):
    url = 'repos/{owner}/{repo}/actions/jobs/%s/logs' % job
    try:
        got = subprocess.run(['gh', 'api', '--allow-escape-sequences', url], stdout=subprocess.PIPE)
    except OSError:
        return None
    return got.stdout.decode('utf-8', 'replace') if got.returncode == 0 else None


def read(text):
    log = [ANSI.sub('', STAMP.sub('', l.rstrip('\r'), count=1)) for l in text.split('\n')]
    suites, listed, i = {}, None, 0
    while i < len(log):
        header = HEADER.match(log[i])
        if header:
            kind, suite, rest = header.groups()
            suites[suite] = None
            j = i + 1
            while j < len(log) and not log[j].startswith('----- last 100 lines') and not HEADER.match(log[j]):
                j += 1
            if j < len(log) and log[j].startswith('----- last 100 lines'):
                body = []
                j += 1
                while j < len(log) and log[j] != '-' * 26:
                    # an unindented line here is another stream's, not the suite's output
                    if log[j].startswith('    '):
                        body.append(log[j][4:])
                    j += 1
                if j < len(log):
                    suites[suite] = sign(kind, rest, body)
                i = j
        elif log[i] == 'Failed suites:':
            listed = listed or []
            while i + 1 < len(log):
                entry = re.match(r'^  (\S+) \((?:rc=|CAP EXCEEDED)', log[i + 1])
                if not entry:
                    break
                listed.append(entry.group(1))
                i += 1
        i += 1
    if listed is None:
        return {s: None for s in suites}, False
    for suite in listed:
        suites.setdefault(suite, None)
    return suites, True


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
        suites, whole = read(text)
        if not suites:
            print('unreadable: job %s shows no failed suite of the shell runner' % job, file=sys.stderr)
            return 2
        jobs.append((job, suites, whole))

    if len(jobs) == 1:
        job, suites, whole = jobs[0]
        show(job, suites)
        if not whole:
            print('unknown: job %s has no summary, a failed suite may be missing' % job)
        return 0 if whole and all(suites.values()) else 2

    (a, sa, wa), (b, sb, wb) = jobs
    notes, different, unknown = [], False, False
    for suite in sorted(set(sa) | set(sb)):
        if suite not in sa or suite not in sb:
            have, miss, whole = (a, b, wb) if suite in sa else (b, a, wa)
            if whole:
                different = True
                notes.append('DIFFERENT\t%s\tsuite: failed in job %s, not in job %s' % (suite, have, miss))
            else:
                unknown = True
                notes.append('unknown\t%s\tjob %s has no summary' % (suite, miss))
        elif sa[suite] is None or sb[suite] is None:
            unknown = True
            notes.append('unknown\t%s\tcase cut off' % suite)
        elif sa[suite] == sb[suite]:
            notes.append('SAME\t%s' % suite)
        else:
            different = True
            part, x, y = next(t for t in zip(('case', 'line', 'reason'), sa[suite], sb[suite]) if t[1] != t[2])
            notes.append('DIFFERENT\t%s\t%s: job %s "%s" / job %s "%s"' % (suite, part, a, x, b, y))
    unknown = unknown or not (wa and wb)
    print('DIFFERENT' if different else CUT if unknown else 'SAME')
    show(a, sa)
    show(b, sb)
    print('\n'.join(notes))
    return 1 if different else 2 if unknown else 0


sys.exit(main(sys.argv[1:]))
PY
