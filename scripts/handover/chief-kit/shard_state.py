#!/usr/bin/env python3
# standalone-cli: chief — read a chief doc's per-shard succession and approval bullets; the duty sweep and the fleet fill both call it
"""The one parser of the T3 sub-chief shard bullets (docs/internals/retask-channel.md section 3c).

shard_state.py rows --doc D     one TSV row per shard: shard, retiring (0|1), attempts, handoff, untransferred
Bullets read (a `- ` bullet, an optional `HH:MM` stamp, then the verb), in file order:
  SUBCHIEF-RETIRING shard=<id> handoff=<path>   opens the shard's succession duty; each further one before a STARTED is another attempt
  SUBCHIEF-STARTED <thread> shard=<id>          closes it and resets the attempts; the shard's approvals are kept
  SHARD-APPROVAL shard=<id> pr=<n>              an approval the sub-chief recorded and the main chief has not seen
  SHARD-APPROVAL-TAKEN shard=<id> pr=<n>        the main chief took that approval: it no longer counts
A bullet with no `shard=` is not a shard bullet. PAUSE_AT approvals untransferred pause a shard's new approvals and its fill.
"""
import argparse
import re
import sys

PAUSE_AT = 3
BULLET = re.compile(r'^- (?:[0-9]{1,2}:[0-9]{2}\s+)?(.*)$')
ID = r'([\w.-]+)'
RETIRING = re.compile(r'^SUBCHIEF-RETIRING\s+shard=' + ID + r'\s+handoff=([\w./@+-]+)(?:\s|$)')
STARTED = re.compile(r'^SUBCHIEF-STARTED(?:\s+\S+)*?\s+shard=' + ID + r'(?:\s|$)')
APPROVAL = re.compile(r'^SHARD-APPROVAL\s+shard=' + ID + r'\s+pr=([0-9]+)(?:\s|$)')
TAKEN = re.compile(r'^SHARD-APPROVAL-TAKEN\s+shard=' + ID + r'\s+pr=([0-9]+)(?:\s|$)')


def parse(text):
    """shard -> {retiring, attempts, handoff, pending (set of pr)}, in first-seen order."""
    shards = {}

    def of(name):
        return shards.setdefault(name, {'retiring': False, 'attempts': 0, 'handoff': '', 'pending': set()})

    results = re.search(r'^## Results\b.*?(?=^## (?!Results\b)|\Z)', text, re.M | re.S)
    for raw in (results.group(0) if results else '').splitlines():
        b = BULLET.match(raw)
        if not b:
            continue
        line = b.group(1)
        m = RETIRING.match(line)
        if m:
            s = of(m.group(1))
            s['retiring'] = True
            s['attempts'] += 1
            s['handoff'] = m.group(2)
            continue
        m = STARTED.match(line)
        if m:
            s = of(m.group(1))
            s['retiring'] = False
            s['attempts'] = 0
            s['handoff'] = ''
            continue
        m = TAKEN.match(line)
        if m:
            of(m.group(1))['pending'].discard(m.group(2))
            continue
        m = APPROVAL.match(line)
        if m:
            of(m.group(1))['pending'].add(m.group(2))
    return shards


def untransferred(shards, name):
    return len(shards.get(name, {}).get('pending', ()))


def main(argv):
    ap = argparse.ArgumentParser(prog='shard_state.py')
    ap.add_argument('verb', choices=['rows'])
    ap.add_argument('--doc', required=True)
    args = ap.parse_args(argv)
    try:
        with open(args.doc, encoding='utf-8', errors='replace') as fh:
            text = fh.read()
    except OSError as e:
        print('shard_state: cannot read %s: %s' % (args.doc, e), file=sys.stderr)
        return 3
    for name, s in sorted(parse(text).items()):
        print('\t'.join([name, '1' if s['retiring'] else '0', str(s['attempts']), s['handoff'] or '-', str(len(s['pending']))]))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
