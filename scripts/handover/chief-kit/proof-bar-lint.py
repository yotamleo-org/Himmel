#!/usr/bin/env python3
"""Rejects a proof bar whose metric cannot tell the thing the ask names from its neighbour.

Reads {"proofs": [{"ask", "command", "pass", "fail"}]} (the proofs of pr_remainder.pr_proof_bar) on stdin, prints one
problem per line and exits 1 when there is one, 0 when there is none, 2 on unreadable input. Run it as
`python3 -I proof-bar-lint.py`; gen-judge-brief.py calls it for every owed -> proof PR it briefs.
"""
import json
import re
import sys
from typing import NamedTuple


class Tautology(NamedTuple):
    topic: re.Pattern
    cited_field: re.Pattern
    required_field: re.Pattern
    message: str


TABLE = (
    Tautology(
        topic=re.compile(r'pin[-_ ]*drift|subagent[-_ ]*pin|pin[^.\n]{0,40}drift', re.I),
        cited_field=re.compile(r'\.drift\b'),
        required_field=re.compile(r'\.pin_drift\b'),
        message='cites .drift for subagent-pin drift: it reads none whether or not a pin drifted; cite .pin_drift'),
    Tautology(
        topic=re.compile(r'refused[-_ ]*(?:only[^.\n]{0,40})?milestone|milestone[^.\n]{0,40}refused', re.I),
        cited_field=re.compile(r'\.milestone_msgs\b'),
        required_field=re.compile(r'\.refused_milestone_msgs\b'),
        message='cites .milestone_msgs for a refused-only milestone check: it counts every milestone message; cite '
                '.refused_milestone_msgs'),
)


def joined(proof, keys):
    return ' '.join(str(proof.get(k) or '') for k in keys)


def lint(proofs):
    problems = []
    for proof in proofs:
        ask_and_metric = joined(proof, ('ask', 'command', 'pass', 'fail'))
        metric = joined(proof, ('command', 'pass', 'fail'))
        for row in TABLE:
            if row.topic.search(ask_and_metric) and row.cited_field.search(metric) \
                    and not row.required_field.search(metric):
                problems.append('%s: %s' % (proof.get('ask') or '(no ask)', row.message))
    return problems


def main():
    try:
        proofs = json.load(sys.stdin)['proofs']
        if not isinstance(proofs, list) or not all(isinstance(p, dict) for p in proofs):
            raise ValueError('proofs must be a list of objects')
    except (ValueError, KeyError, TypeError) as e:
        print('proof-bar-lint: unreadable input: %s' % e, file=sys.stderr)
        return 2
    problems = lint(proofs)
    for p in problems:
        print(p)
    return 1 if problems else 0


if __name__ == '__main__':
    sys.exit(main())
