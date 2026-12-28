#!/usr/bin/env python3
"""The status-events log with every unproven pre-merge row left out.

merge-on-green.sh writes a merge row (event=merge, result=pending, stage=pre-merge) BEFORE it calls the
merge, so a run killed right after GitHub merges still leaves the record. The same row also stays behind
when the PR never merged. A reader of the merge rows therefore reads this filter's output, not the raw log:

  - a pre-merge row followed by a result=not-merged row of the same key, pr and head is dropped (the run said so);
  - a pre-merge row followed by any other merge row that carries a contract, of the same key, pr and head, is kept
    (that row is written only once GitHub reported the PR MERGED; a stage=pre-merge row of a retry does not count,
    nor does a contract-less row, which an older funnel wrote as a derive row);
  - a pre-merge row with nothing after it is kept only when GitHub says the PR is MERGED at that head. A PR
    that is open, closed, or unreadable is not a merge: the row is dropped.

Every other line, parseable or not, passes through unchanged and in order. The GitHub read names the row's repo
(--repo) when the row carries one, else resolves the PR in the current directory's repository; all reads of one
run share a 45 s budget and ride the read token through gh-read.sh. MERGE_ROWS_GH replaces that reader (the test seam).

A row is dropped in silence only on a run's own `not-merged` row, or on GitHub's own answer: a well-formed `OPEN` or `CLOSED`
state at any head, or `MERGED` at another head. Every other drop prints a `warn:` line on stderr whose last token is ` key=<KEY>`, once per key and PR: an rc-0 answer that is
not a known state and a head of 40 lowercase hexadecimal characters (`MERGED null` is not one), an unreadable PR, a spent read budget, and a row whose PR is not a number. The exit code
and stdout do not change; a reader that cannot tolerate a dropped row (proof-validate.py) reads the warning and its key.
Usage: merge-rows-effective.py [<status-events.jsonl>]   (stdin when no file)
"""
import json
import os
import shlex
import re
import subprocess
import sys
import time


def is_merge(r):
    return isinstance(r, dict) and r.get('event') == 'merge'


def is_pre_merge(r):
    return is_merge(r) and r.get('stage') == 'pre-merge' and r.get('result') == 'pending'


REPO_RE = re.compile(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')
BUDGET_SECS = float(os.environ.get('MERGE_ROWS_BUDGET_SECS') or 45)
DEADLINE = time.monotonic() + BUDGET_SECS
GH_READ = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'gh-read.sh')


STATES = ('OPEN', 'CLOSED', 'MERGED')
HEAD_RE = re.compile(r'[0-9a-f]{40}')


def merged_on_github(pr, head, repo, cache):
    if (pr, head, repo) in cache:
        return cache[(pr, head, repo)]
    ok, why = False, None
    left = DEADLINE - time.monotonic()
    if left < 2:
        why = 'GitHub read budget spent; PR %s is not counted' % pr
        cache[(pr, head, repo)] = (ok, why)
        return ok, why
    try:
        cmd = shlex.split(os.environ.get('MERGE_ROWS_GH') or '') or [GH_READ if os.path.isfile(GH_READ) else 'gh']
        cmd += [
            'pr', 'view', pr, '--json', 'state,headRefOid', '--jq', '"\\(.state) \\(.headRefOid)"']
        if REPO_RE.match(repo):
            cmd += ['--repo', repo]
        bound = min(20, left)
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=bound,
                             env=dict(os.environ, GH_READ_TIMEOUT=str(max(1, int(bound) - 1))))
        if out.returncode == 0:
            parts = out.stdout.split()
            if len(parts) == 2 and parts[0] in STATES and HEAD_RE.fullmatch(parts[1]):
                ok = parts[0] == 'MERGED' and (not head or parts[1] == head)
            else:
                said = ' '.join(parts)[:80]
                why = "PR %s answered '%s' on GitHub, not a state and a head; its pre-merge row is not counted" % (pr, said)
        else:
            why = 'PR %s unreadable on GitHub; its pre-merge row is not counted' % pr
    except (OSError, subprocess.SubprocessError):
        why = 'PR %s unreadable on GitHub; its pre-merge row is not counted' % pr
    cache[(pr, head, repo)] = (ok, why)
    return ok, why


def main(argv):
    if len(argv) > 2:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        text = open(argv[1]).read() if len(argv) == 2 else sys.stdin.read()
    except OSError as e:
        print('merge-rows-effective: %s' % (e.strerror or e), file=sys.stderr)
        return 1
    lines = text.splitlines()
    rows = []
    for ln in lines:
        try:
            rows.append(json.loads(ln))
        except ValueError:
            rows.append(None)
    settles, settled = {}, {}
    for i in range(len(rows) - 1, -1, -1):
        r = rows[i]
        if not is_merge(r):
            continue
        row_id = tuple(str(r.get(f, '')) for f in ('key', 'pr', 'head'))
        if is_pre_merge(r):
            settles[i] = settled.get(row_id)
        elif 'contract' in r or r.get('result') == 'not-merged':
            settled[row_id] = r
    cache = {}
    warned = set()
    out = []
    for i, r in enumerate(rows):
        if is_pre_merge(r):
            key, pr, head, repo = (str(r.get(f, '')) for f in ('key', 'pr', 'head', 'repo'))
            later = settles[i]
            if later is not None:
                keep = later.get('result') != 'not-merged'
            elif pr.isdigit():
                keep, why = merged_on_github(pr, head, repo, cache)
                if why and (key, pr) not in warned:
                    warned.add((key, pr))
                    print('merge-rows-effective: warn: %s key=%s' % (why, key), file=sys.stderr)
            else:
                keep = False
                if (key, pr) not in warned:
                    warned.add((key, pr))
                    print("merge-rows-effective: warn: a pre-merge row has PR '%s', not a number; it is not counted key=%s"
                          % (pr, key), file=sys.stderr)
            if not keep:
                continue
        out.append(lines[i])
    sys.stdout.write(''.join(ln + '\n' for ln in out))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
