#!/usr/bin/env python3
"""Rejects a proof bar whose metric cannot tell the thing the ask names from its neighbour.

Reads {"proofs": [{"ask", "command", "pass", "fail"}]} (the proofs of pr_remainder.pr_proof_bar) on stdin, prints one
problem per line and exits 1 when there is one, 0 when there is none, 2 on unreadable input. Run it as
`python3 -I proof-bar-lint.py`; gen-judge-brief.py calls it for every owed -> proof PR it briefs.

Each TABLE row is (topic, cited, required, message): a proof whose text matches topic and cites a field matching cited
without one matching required is tautological, because that field is true whether or not the thing asked about holds.
topic is searched in the ask and the metric text; cited and required only in the command, pass and fail, so naming the
right field in the ask alone never excuses a predicate on the wrong one.
"""
import json
import re
import sys

TABLE = (
    (re.compile(r'pin[-_ ]*drift|subagent[-_ ]*pin|pin[^.\n]{0,40}drift', re.I),
     re.compile(r'\.drift\b'), re.compile(r'\.pin_drift\b'),
     'cites .drift for subagent-pin drift: it reads none whether or not a pin drifted; cite .pin_drift'),
    (re.compile(r'refused[-_ ]*(?:only[^.\n]{0,40})?milestone|milestone[^.\n]{0,40}refused', re.I),
     re.compile(r'\.milestone_msgs\b'), re.compile(r'\.refused_milestone_msgs\b'),
     'cites .milestone_msgs for a refused-only milestone check: it counts every milestone message; cite '
     '.refused_milestone_msgs'),
)


def lint(proofs):
    problems = []
    for proof in proofs:
        text = ' '.join(str(proof.get(k) or '') for k in ('ask', 'command', 'pass', 'fail'))
        metric = ' '.join(str(proof.get(k) or '') for k in ('command', 'pass', 'fail'))
        for topic, cited, required, message in TABLE:
            if topic.search(text) and cited.search(metric) and not required.search(metric):
                problems.append('%s: %s' % (proof.get('ask') or '(no ask)', message))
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
