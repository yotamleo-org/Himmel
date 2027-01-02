#!/usr/bin/env python3
"""Says for each Code finding of a scan report whether the list of judged findings settles it.

Usage: snyk-triage.py <report.json> <list.tsv>
Prints one line per finding, tab separated: id, rule, file, "settled" or "open", the verdict or why it is open, mark.
The mark stands for the first and the last line of the finding's path; the list can hold it. The scanner gives a
finding a new id when the code around it moves: then the row with the same rule, file and mark counts, if the scan no
longer has that row's own id. One row settles one finding. An id may have several rows, one for each state of its
code: the one with the finding's mark counts. Exit 2: cannot read them.
"""
import functools
import hashlib
import json
from pathlib import Path
import subprocess
import sys


def plain(line):
    return ' '.join(line.split())


def main(report, listed):
    try:
        data = json.loads(Path(report).read_text(encoding='utf-8'))
        rows = [line.split('\t') for line in Path(listed).read_text(encoding='utf-8').splitlines()
                if line.strip() and not line.lstrip().startswith('#')]
    except (OSError, ValueError) as error:
        print(f'snyk-triage: {error}', file=sys.stderr)
        return 2
    judged = {}
    for row in rows:
        if len(row) > 4:
            judged.setdefault(row[0], []).append(row + [''] * (7 - len(row)))

    @functools.lru_cache(maxsize=None)
    def lines(path):
        shown = subprocess.run(['git', '-C', str(data.get('repo')), 'show', f"{data.get('head')}:{path}"],
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        return [plain(line) for line in shown.stdout.decode('utf-8', 'replace').split('\n')] if shown.returncode == 0 else []

    def mark(item):
        path = [item['locations'][0]]
        if item.get('codeFlows'):
            path = [step['location'] for step in item['codeFlows'][0]['threadFlows'][0]['locations']]
        texts = []
        for place in (path[0]['physicalLocation'], path[-1]['physicalLocation']):
            text = lines(place['artifactLocation']['uri'])
            number = place.get('region', {}).get('startLine', 0)
            if not 0 < number <= len(text):
                return ''
            texts.append(text[number - 1])
        return hashlib.sha256('\n'.join(texts).encode()).hexdigest()[:16]

    def state(row, rule, path, now):
        if row is None or row[1] not in ('false-positive', 'hardened'):
            return 'open', ''
        if (row[2], row[3]) != (rule, path):
            return 'open', f'its triage row names {row[2]} in {row[3]}'
        if row[5] and not now:
            return 'open', f"the code its triage row was judged by cannot be read at commit {data.get('head')}"
        if row[5] and row[5] != now:
            return 'open', 'the code its triage row was judged by has changed'
        if row[6]:
            where, _, text = row[6].partition(': ')
            if not lines(where):
                return 'open', f"the check its triage row leans on cannot be read: {where} at commit {data.get('head')}"
            if not plain(text) or plain(text) not in lines(where):
                return 'open', f'the check its triage row leans on is gone from {where}'
        return 'settled', row[1]

    found = []
    for run in (data.get('code') or {}).get('runs') or []:
        for item in run.get('results') or []:
            name = (item.get('fingerprints') or {}).get('identity')
            if name:
                found.append((name, item))
    present = {name for name, _ in found}
    left = {}
    for row in (row for same in judged.values() for row in same):
        if row[0] not in present and row[5]:
            left.setdefault((row[2], row[3], row[5]), []).append(row)

    said = {}
    for name, item in found:
        path = item['locations'][0]['physicalLocation']['artifactLocation']['uri']
        now = mark(item)
        if name not in judged and left.get((item['ruleId'], path, now)):
            judged[name] = [left[item['ruleId'], path, now].pop(0)]
        same = judged.get(name, [None])
        row = next((r for r in same if r and r[5] == now), same[0])
        answer = (*state(row, item['ruleId'], path, now), now)
        key = (name, item['ruleId'], path)
        if key not in said or answer[0] == 'open':
            said[key] = answer
    for key, answer in said.items():
        print(*key, *answer, sep='\t')
    return 0


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    sys.exit(main(*sys.argv[1:]))
