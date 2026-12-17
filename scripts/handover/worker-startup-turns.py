#!/usr/bin/env python3
"""API turns a worker session takes up to its LIVE bullet (read-only).

worker-startup-turns.py <since YYYY-MM-DD> [--until YYYY-MM-DD]
    [--brief-names-helper] [--projects <dir>]
"""
import argparse
import glob
import json
import os
import re
import statistics

DOC_RE = re.compile(r'[^\s"\']*-N[0-9]+[^\s"\'/]*\.md')


def rows(path):
    with open(path, encoding='utf-8', errors='replace') as f:
        for line in f:
            try:
                row = json.loads(line)
            except ValueError:
                continue
            if isinstance(row, dict) and not row.get('isSidechain'):
                yield row


def blocks(row):
    content = (row.get('message') or {}).get('content')
    return [b for b in content if isinstance(b, dict)] if isinstance(content, list) else []


def brief_names_helper(doc):
    try:
        with open(doc, encoding='utf-8', errors='replace') as f:
            text = f.read()
    except OSError:
        return False
    return 'worker-start.sh' in re.split(r'(?m)^## Results', text)[0]


def session(path):
    started, turns, failed_first = None, [], None
    pending, legacy, fallback = {}, {}, None
    for row in rows(path):
        started = started or str(row.get('timestamp') or '')[:10]
        if row.get('type') == 'assistant':
            mid = (row.get('message') or {}).get('id')
            if mid and mid not in turns:
                turns.append(mid)
            for b in blocks(row):
                if b.get('type') != 'tool_use' or b.get('name') != 'Bash':
                    continue
                cmd = str((b.get('input') or {}).get('command') or '')
                doc = DOC_RE.search(cmd)
                if not doc:
                    continue
                if 'worker-start.sh' in cmd:
                    pending[b.get('id')] = (len(turns), doc.group(0))
                elif fallback is None and 'append-results.sh' in cmd and 'LIVE' in cmd:
                    legacy[b.get('id')] = (len(turns), doc.group(0))
        elif row.get('type') == 'user':
            for b in blocks(row):
                if b.get('type') == 'tool_result' and b.get('tool_use_id') in legacy:
                    call = legacy.pop(b['tool_use_id'])
                    if not b.get('is_error') and fallback is None:
                        fallback = call
                    continue
                if b.get('type') != 'tool_result' or b.get('tool_use_id') not in pending:
                    continue
                call = pending.pop(b['tool_use_id'])
                ok = not b.get('is_error') and 'release-token' in json.dumps(b.get('content'))
                if failed_first is None:
                    failed_first = not ok
                if ok:
                    return started, call, failed_first
    return started, fallback, bool(failed_first)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('since')
    ap.add_argument('--until', default='9999-99-99')
    ap.add_argument('--brief-names-helper', action='store_true')
    ap.add_argument('--projects', default=os.path.expanduser('~/.claude/projects'))
    a = ap.parse_args()
    counts, failed = [], 0
    for path in sorted(glob.glob(os.path.join(glob.escape(a.projects), '*worktrees*', '*.jsonl'))):
        started, call, failed_first = session(path)
        if not call or not a.since <= started <= a.until:
            continue
        if a.brief_names_helper and not brief_names_helper(call[1]):
            continue
        counts.append(call[0])
        failed += failed_first
    out = 'sessions=%d' % len(counts)
    if counts:
        q = statistics.quantiles(counts, n=4, method='inclusive') if len(counts) > 1 else counts * 3
        out += ' median=%g p25=%g p75=%g' % (q[1], q[0], q[2])
    print('%s failed-first-call=%d' % (out, failed))


if __name__ == '__main__':
    main()
