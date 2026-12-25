#!/usr/bin/env python3
"""One grammar across routing, owner recording and chief-only refusals."""
from pathlib import Path
import subprocess
import tempfile
import importlib.util
import json
import os
import unittest
from pr_remainder import coverage_done, pr_remainder_units

HERE = Path(__file__).resolve().parent


class Remainders(unittest.TestCase):
    def test_merge_writer_retains_actual_owners_replay_and_failed_partial_write(self):
        root = HERE.parents[1]
        text = (root / 'scripts/handover/merge-on-green.sh').read_text()
        start = text.index('_merge_owe_spool() {')
        function = text[start:text.index('\n}\n', start) + 3]
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory)
            body = '## Ticket coverage\n- run proof: owed -> proof by 2026-11-20\n- rotate token: owed -> operator by 2026-11-21\n'
            command = ('. "$1/scripts/lib/ticket-status.sh"\n' + function
                       + '\nhimmel_repo=$1\npartial_body=$2\n_merge_owe_spool ACME-10220 77 o/r\necho "OWE_RESULT=$OWE_RESULT"\n')
            env = {**os.environ, 'TICKET_STATUS_STATE_DIR': str(state)}
            for _ in range(2):
                result = subprocess.run(['bash', '-c', command, '_', str(root), body], env=env, text=True, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn('OWE_RESULT=spooled:2', result.stdout)
            spool = state / 'owe-spool.jsonl'
            rows = [json.loads(r) for r in spool.read_text().splitlines()]
            self.assertEqual([(r['who'], r['due']) for r in rows], [('proof', '2026-11-20'), ('operator', '2026-11-21')] * 2)
            self.assertEqual({r['metadata']['actor'] for r in rows}, {'proof', 'operator'})
            self.assertEqual(len({r['identity'] for r in rows}), 2)
            spool.unlink()
            spool.mkdir()
            result = subprocess.run(['bash', '-c', command, '_', str(root), body], env=env, text=True, capture_output=True)
            self.assertIn('OWE_RESULT=miss:2:write', result.stdout)
            self.assertIn('the owed lines of ACME-10220 PR #77 were not spooled', result.stderr)

    def test_proof_owner_and_mixed_units(self):
        body = '## Ticket coverage\n- run the live proof: owed -> proof by 2026-11-20\n'
        answer = pr_remainder_units(body)
        self.assertEqual((answer['kind'], answer['handed']), ('owed', ['proof', '2026-11-20']))
        self.assertTrue(answer['nowrite'])
        answer = pr_remainder_units(body + 'Remaining: S1 fix code (scripts/x.py); S2 no code proof\n')
        self.assertEqual(answer['kind'], 'remaining')
        self.assertFalse(answer['nowrite'])

    def test_chief_only_is_closed_vocabulary_not_default_owner(self):
        for ask, invalid in [('sign the spec', False), ('release operator step', False),
                             ('run the live proof on the station', True), ('rerun the suite', True)]:
            with self.subTest(ask=ask):
                answer = pr_remainder_units('## Ticket coverage\n- ' + ask + ': owed -> chief by 2026-11-20\n')
                self.assertEqual(bool(answer.get('chief_invalid')), invalid)
        self.assertEqual(pr_remainder_units('## Ticket coverage\n- x: owed -> nobody by 2026-11-20\n')['kind'], 'remaining')

    MARKS = ['-', '*', '+', '1.', '1)', '12.']

    def test_every_list_marker_is_stripped_once_before_the_closed_chief_vocabulary(self):
        for mark in self.MARKS:
            with self.subTest(mark=mark, kind='valid sign-spec chief act'):
                answer = pr_remainder_units('## Ticket coverage\n' + mark + ' sign the spec: owed -> chief by 2026-11-20\n')
                self.assertEqual(answer['chief_invalid'], [])
                self.assertEqual(answer['chief_owed'], ['sign the spec: owed -> chief by 2026-11-20'])
                self.assertEqual(answer['owed_lines'][0]['ask'], 'sign the spec')
                self.assertEqual(answer['owed_lines'][0]['text'], 'sign the spec: owed -> chief by 2026-11-20')
            with self.subTest(mark=mark, kind='executable proof wrongly owed to chief'):
                answer = pr_remainder_units('## Ticket coverage\n' + mark + ' run the live proof on the station: owed -> chief by 2026-11-20\n')
                self.assertEqual(answer['chief_invalid'], ['run the live proof on the station: owed -> chief by 2026-11-20'])
            with self.subTest(mark=mark, kind='proof owner keeps its row'):
                answer = pr_remainder_units('## Ticket coverage\n' + mark + ' run the live proof: owed -> proof by 2026-11-20\n')
                self.assertEqual((answer['kind'], answer['handed']), ('owed', ['proof', '2026-11-20']))
                self.assertTrue(answer['nowrite'])
        answer = pr_remainder_units('## Ticket coverage\n- 2. sign the spec: owed -> chief by 2026-11-20\n')
        self.assertEqual(answer['chief_invalid'], ['2. sign the spec: owed -> chief by 2026-11-20'])

    def test_shared_status_reader_strips_the_same_markers(self):
        for mark in self.MARKS:
            with self.subTest(mark=mark):
                body = '## Ticket coverage\n' + mark + ' sign the spec: owed -> chief by 2026-11-20\n'
                r = subprocess.run(['bash', '-c', '. "$1/ticket-status.sh"; ts_owed_lines', '_', str(HERE)],
                                   input=body, text=True, capture_output=True, check=True)
                self.assertEqual(r.stdout.splitlines(), ['chief\t2026-11-20\tsign the spec\tsign the spec: owed -> chief by 2026-11-20'])

    def test_shared_status_reader_keeps_owner_date_and_legacy_clauses(self):
        body = '## Ticket coverage\n- run proof: owed -> proof by 2026-11-20\n- rotate token: owed -> operator by 2026-11-21\n'
        r = subprocess.run(['bash', '-c', '. "$1/ticket-status.sh"; ts_owed_lines', '_', str(HERE)],
                           input=body, text=True, capture_output=True, check=True)
        self.assertEqual(r.stdout.splitlines(), ['proof\t2026-11-20\trun proof\trun proof: owed -> proof by 2026-11-20',
                                               'operator\t2026-11-21\trotate token\trotate token: owed -> operator by 2026-11-21'])
        self.assertEqual(pr_remainder_units('## Ticket coverage\n- x: deferred -> ACME-99\n')['kind'], 'handed-off')

    SIGN = 'sign the spec: owed -> chief by 2026-11-20'
    PROOF = 'run proof with a guest credential: owed -> proof by 2026-11-18'
    A = '## Ticket coverage\n- ' + SIGN + '\n- ' + PROOF + '\n'
    A_REV = '## Ticket coverage\n- ' + PROOF + '\n- ' + SIGN + '\n'
    B = '## Ticket coverage\n- run sibling proof: owed -> proof by 2026-11-25\n'
    A_ROWS = [{'who': 'chief', 'due': '2026-11-20', 'text': SIGN, 'ask': 'sign the spec'},
              {'who': 'proof', 'due': '2026-11-18', 'text': PROOF, 'ask': 'run proof with a guest credential'}]
    OPER = 'rotate the token: owed -> operator by 2026-11-20'
    FULL = ('kind', 'handed', 'text', 'nowrite', 'chief_owed', 'chief_invalid', 'owed_lines')

    def cli(self, mode, body, key='ACME-303'):
        args = ['python3', '-I', str(HERE / 'pr_remainder.py')] + ([mode] if mode else []) + [key]
        return subprocess.run(args, input=body.encode('utf-8'), capture_output=True, check=True).stdout.decode('utf-8')

    def staging(self):
        spec = importlib.util.spec_from_file_location('proof_staging', HERE.parent / 'handover/chief-kit/proof_staging.py')
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod

    def test_mixed_chief_proof_both_line_orders(self):
        for body, rows in ((self.A, self.A_ROWS), (self.A_REV, self.A_ROWS[::-1])):
            with self.subTest(first=rows[0]['who']):
                a = pr_remainder_units(body)
                self.assertEqual((a['kind'], a['handed'], a['text']), ('owed', ['chief', '2026-11-20'], self.SIGN))
                self.assertFalse(a['nowrite'])
                self.assertEqual(a['owed_lines'], rows)
                self.assertEqual((a['chief_owed'], a['chief_invalid']), ([self.SIGN], []))

    def test_mixed_operator_proof_both_line_orders(self):
        for body in ('## Ticket coverage\n- ' + self.OPER + '\n- ' + self.PROOF + '\n',
                     '## Ticket coverage\n- ' + self.PROOF + '\n- ' + self.OPER + '\n'):
            with self.subTest(body=body):
                a = pr_remainder_units(body)
                self.assertEqual((a['kind'], a['handed'], a['text']), ('owed', ['operator', '2026-11-20'], self.OPER))
                self.assertFalse(a['nowrite'])
                self.assertEqual(a['chief_owed'], [])

    def test_non_proof_beats_earlier_proof_due(self):
        body = '## Ticket coverage\n- early proof: owed -> proof by 2026-11-01\n- late chief: owed -> chief by 2026-12-30\n'
        self.assertEqual(pr_remainder_units(body)['handed'], ['chief', '2026-12-30'])
        self.assertEqual(self.cli(None, body), 'owed\tchief\t2026-12-30\tlate chief: owed -> chief by 2026-12-30\n')

    def test_earliest_non_proof_wins_and_ties_keep_first(self):
        lines = ['c: owed -> chief by 2026-11-22', 'o: owed -> operator by 2026-11-21', 'p: owed -> proof by 2026-11-19']
        for order in (lines, lines[::-1]):
            self.assertEqual(pr_remainder_units('## Ticket coverage\n' + ''.join('- %s\n' % l for l in order))['handed'], ['operator', '2026-11-21'])
        tie = ['c: owed -> chief by 2026-11-21', 'o: owed -> operator by 2026-11-21', 'p: owed -> proof by 2026-11-19']
        for order, who in ((tie, 'chief'), ([tie[1], tie[0], tie[2]], 'operator')):
            with self.subTest(first=who):
                self.assertEqual(pr_remainder_units('## Ticket coverage\n' + ''.join('- %s\n' % l for l in order))['handed'], [who, '2026-11-21'])

    def test_pure_proof_unchanged(self):
        a = pr_remainder_units(self.B)
        self.assertEqual((a['kind'], a['handed'], a['nowrite']), ('owed', ['proof', '2026-11-25'], True))
        two = self.B + '- earlier proof: owed -> proof by 2026-11-24\n'
        self.assertEqual(pr_remainder_units(two)['handed'], ['proof', '2026-11-24'])
        self.assertTrue(pr_remainder_units(two)['nowrite'])
        self.assertFalse(pr_remainder_units(self.A)['nowrite'])

    def test_code_remaining_and_handoff_precedence(self):
        self.assertEqual(pr_remainder_units(self.A + '\nRemaining: S1 fix scripts/x.py\n')['kind'], 'remaining')
        self.assertEqual(pr_remainder_units(self.A + '- the rest: deferred -> ACME-303\n', ['ACME-303'])['kind'], 'remaining')
        self.assertEqual(pr_remainder_units(self.A + '- broken: owed -> chief by 2026-13-40\n')['kind'], 'remaining')
        a = pr_remainder_units(self.A + '- the rest: deferred -> ACME-9\n')
        self.assertEqual((a['kind'], a['handed']), ('owed', ['chief', '2026-11-20']))
        self.assertEqual(pr_remainder_units('## Ticket coverage\n- the rest: deferred -> ACME-9\n')['kind'], 'handed-off')

    def test_original_text_and_unit_metadata_unchanged(self):
        self.assertEqual(pr_remainder_units(self.A)['owed_lines'], self.A_ROWS)
        bad = pr_remainder_units('## Ticket coverage\n- run the live proof on the station: owed -> chief by 2026-11-20\n- ' + self.PROOF + '\n')
        self.assertEqual(bad['chief_invalid'], ['run the live proof on the station: owed -> chief by 2026-11-20'])
        self.assertEqual(bad['handed'], ['chief', '2026-11-20'])

    def test_full_units_cli_round_trip(self):
        tab_body = '## Ticket coverage\n- a\tb: owed -> chief by 2026-11-20\n'
        for body in (self.A, self.A_REV, self.B, 'nothing\n', 'Remaining: S1 no code\n', '## Ticket coverage\n- x: deferred -> ACME-9\n', tab_body):
            with self.subTest(body=body):
                out = subprocess.run(['python3', '-I', str(HERE / 'pr_remainder.py'), '--full-units', 'ACME-303'],
                                     input=body.encode('utf-8'), capture_output=True).stdout.decode('utf-8')
                self.assertTrue(out.endswith('\n') and out.count('\n') == 1, out)
                got = json.loads(out)
                a = pr_remainder_units(body, ['ACME-303'])
                self.assertEqual(got, {'schema': 1, 'answer': {f: a[f] for f in self.FULL}})
                self.assertEqual(tuple(got['answer']), self.FULL)
        tab = json.loads(self.cli('--full-units', tab_body))['answer']
        self.assertEqual(tab['owed_lines'][0]['text'], 'a b: owed -> chief by 2026-11-20')
        self.assertEqual(tab['text'], 'a b: owed -> chief by 2026-11-20')
        self.assertEqual(self.cli(None, self.A), 'owed\tchief\t2026-11-20\t' + self.SIGN + '\n')
        self.assertEqual(self.cli('--units', self.A), 'owed\tchief\t2026-11-20\t' + self.SIGN + '\tnowrite=0\tchief-owed=' + self.SIGN + '\n')
        self.assertEqual(self.cli('--owed-lines', self.A).splitlines(),
                         ['\t'.join(r[f] for f in ('who', 'due', 'ask', 'text')) for r in self.A_ROWS])
        self.assertEqual(self.cli(None, self.B), 'owed\tproof\t2026-11-25\trun sibling proof: owed -> proof by 2026-11-25\n')

    def test_mixed_cli_merge_fields(self):
        root = HERE.parents[1]
        text = (root / 'scripts/handover/merge-on-green.sh').read_text()
        start = text.index('_pr_remainder_answer() {')
        block = text[start:text.index('\nlocal_commit_guard\n', start)]
        command = ('. "$1/scripts/lib/ticket-status.sh"\naudit() { :; }\n_merge_contract() { MERGE_ROW_CONTRACT=no; }\n' + block +
                   '\nprintf "%s|%s|%s" "$MERGE_ROW_REMAINDER" "$MERGE_ROW_OWED" "$MERGE_ROW_OWED_DUE"\n')
        with tempfile.TemporaryDirectory() as d:
            gh = Path(d) / 'gh'
            gh.write_text('#!/bin/sh\nprintf "%s" "$TEST_BODY"\n')
            gh.chmod(0o700)
            for body, want in ((self.A, 'owed|chief|2026-11-20'), (self.A_REV, 'owed|chief|2026-11-20'),
                               ('## Ticket coverage\n- ' + self.OPER + '\n- ' + self.PROOF + '\n', 'owed|operator|2026-11-20'),
                               ('## Ticket coverage\n- ' + self.PROOF + '\n- ' + self.OPER + '\n', 'owed|operator|2026-11-20')):
                with self.subTest(body=body):
                    env = dict(os.environ, TEST_BODY=body, himmel_repo=str(root), GH_READ_BIN=str(gh),
                               fresh_title='fix: [ACME-10220] fixture', pr_num='77', nwo='fixture/repo')
                    r = subprocess.run(['bash', '-c', command, '_', str(root)], env=env, text=True, capture_output=True)
                    self.assertEqual(r.returncode, 0, r.stderr)
                    self.assertEqual(r.stdout, want)

    def test_live_proof_units_staging_all_answers(self):
        ps = self.staging()

        def names(answers):
            return [n[0] for n in ps.needs('', answers) if n[0] != 'unknown']
        a, a_rev, b = (pr_remainder_units(x) for x in (self.A, self.A_REV, self.B))
        for answers in ([a], [a_rev], [a, b], [b, a], [a_rev, b], [b, a_rev]):
            with self.subTest(owners=[x['handed'][0] for x in answers]):
                self.assertEqual(names(answers), ['guest-credential'])
        self.assertEqual(names([b]), [])
        second = pr_remainder_units(self.A + '- a throwaway repo PR check: owed -> proof by 2026-11-30\n')
        self.assertEqual(names([second, b]), ['guest-credential', 'throwaway-repo'])
        self.assertEqual(names([a, pr_remainder_units('nothing\n')]), ['guest-credential'])
        handed = pr_remainder_units('## Ticket coverage\n- the rest: deferred -> ACME-9\n')
        old_code = pr_remainder_units('Remaining: S1 in a VM guest session, no code\n')
        self.assertEqual(names([old_code, handed]), [])
        self.assertEqual(names([pr_remainder_units('## Ticket coverage\n- sign the GO file: owed -> chief by 2026-11-20\n')]), ['go-file'])

    def test_owed_line_tab_keeps_the_four_field_record(self):
        for who in ('proof', 'chief', 'operator'):
            with self.subTest(who=who):
                body = '## Ticket coverage\n- Run\t\tproof against\tthe station: owed -> ' + who + ' by 2026-11-20\n'
                clean = 'Run proof against the station: owed -> ' + who + ' by 2026-11-20'
                a = pr_remainder_units(body)
                self.assertEqual(a['owed_lines'], [{'who': who, 'due': '2026-11-20', 'text': clean, 'ask': 'Run proof against the station'}])
                self.assertEqual(self.cli('--owed-lines', body), '%s\t2026-11-20\tRun proof against the station\t%s\n' % (who, clean))
                self.assertEqual(self.cli('--owed-lines', body).count('\t'), 3)

    def test_clean_owed_line_is_unchanged_by_the_normaliser(self):
        a = pr_remainder_units(self.A)
        self.assertEqual(a['owed_lines'], self.A_ROWS)
        self.assertEqual(self.cli('--owed-lines', self.A), 'chief\t2026-11-20\tsign the spec\t' + self.SIGN + '\nproof\t2026-11-18\trun proof with a guest credential\t' + self.PROOF + '\n')
        self.assertEqual(pr_remainder_units('## Ticket coverage\n- the rest: deferred -> ACME-9\n')['kind'], 'handed-off')
        self.assertEqual(pr_remainder_units('Remaining: S1 fix code (scripts/x.py)\n')['kind'], 'remaining')

    def test_missing_units_is_unknown(self):
        ps = self.staging()
        a, b = pr_remainder_units(self.A), pr_remainder_units(self.B)
        missing = {k: v for k, v in a.items() if k != 'owed_lines'}
        for bad in (missing, dict(a, owed_lines='x'), dict(a, owed_lines=[{'who': 'proof'}]), dict(a, owed_lines=[7])):
            with self.subTest(bad=bad.get('owed_lines', 'absent')):
                self.assertIn('unknown', [n[0] for n in ps.needs('', [bad, b])])
        thr = pr_remainder_units('## Ticket coverage\n- a throwaway repo PR check: owed -> proof by 2026-11-30\n')
        got = [n[0] for n in ps.needs('', [missing, thr])]
        self.assertIn('throwaway-repo', got)
        self.assertIn('unknown', got)
        self.assertNotIn('unknown', [n[0] for n in ps.needs('', [pr_remainder_units('## Ticket coverage\n- x: deferred -> ACME-9\n')])])

    def test_remaining_heading_is_read_beside_every_other_record(self):
        listed = '## Remaining\n- docs page\n- VM proof\n\n'
        self.assertEqual(self.cli(None, listed), 'remaining\tdocs page; VM proof\n')
        for head in ('## Remaining (not blocking)', '## Remaining, not in this PR', '## Remaining steps', '## remaining:'):
            with self.subTest(head=head):
                self.assertEqual(pr_remainder_units(head + '\n1. docs page\n')['text'], 'docs page')
        self.assertEqual(pr_remainder_units('## Remaining\n- x\n### Later\n- y\n## Test plan\n- z\n')['text'], 'x; y')
        self.assertEqual(pr_remainder_units('## Remaining\n- x: deferred -> ACME-9\n')['kind'], 'remaining')
        for rest in ('## Ticket coverage\n- run it: owed -> proof by 2026-12-05\n', '## Ticket coverage\n- x: deferred -> ACME-9\n',
                     '## Ticket coverage\n- run it: owed -> nobody\n', 'Remaining: S1 code\n'):
            for body in (listed + rest, rest + '\n' + listed):
                with self.subTest(body=body):
                    a = pr_remainder_units(body)
                    self.assertEqual(a['kind'], 'remaining')
                    self.assertIn('docs page; VM proof', a['text'])
        for body in ('## Remaining\n- none\n- N/A.\n', '## Remaining\n\nNothing left.\n', '### Remaining\n- x\n',
                     '## Ticket coverage\n- x: done\n', '## Remaining\n## Notes\n- x\n'):
            with self.subTest(body=body):
                self.assertEqual(pr_remainder_units(body)['kind'], 'none')

    LISTED = '## Remaining\n- docs page\n- VM proof\n\n'

    def test_a_remaining_list_counts_beside_a_deferred_line(self):
        rest = '## Ticket coverage\n- S2 deferred -> ACME-9\n'
        for body in (self.LISTED + rest, rest + '\n' + self.LISTED):
            with self.subTest(body=body):
                a = pr_remainder_units(body)
                self.assertEqual((a['kind'], a['handed']), ('remaining', []))
                self.assertEqual(a['text'], 'docs page; VM proof; S2 deferred -> ACME-9')
                self.assertEqual(self.cli(None, body), 'remaining\tdocs page; VM proof; S2 deferred -> ACME-9\n')

    def test_a_remaining_list_counts_beside_an_owed_line_which_stays_visible(self):
        line = 'run it: owed -> proof by 2026-12-05'
        a = pr_remainder_units(self.LISTED + '## Ticket coverage\n- ' + line + '\n')
        self.assertEqual((a['kind'], a['text']), ('remaining', 'docs page; VM proof; ' + line))
        self.assertEqual([r['text'] for r in a['owed_lines']], [line])
        self.assertFalse(a['nowrite'])

    def test_a_remaining_list_counts_beside_a_remaining_line(self):
        a = pr_remainder_units(self.LISTED + 'Remaining: S1 code\n')
        self.assertEqual((a['kind'], a['text']), ('remaining', 'S1 code; docs page; VM proof'))

    def test_a_list_that_says_none_or_only_repeats_adds_nothing(self):
        cover = '## Ticket coverage\n- the docs page: deferred -> ACME-9\n- S3 deferred -> ACME-8\n'
        for listed in ('- none\n', '- the docs page: deferred -> ACME-9\n', '- the docs  page.\n- S3 deferred -> ACME-8.\n'):
            with self.subTest(listed=listed):
                self.assertEqual(pr_remainder_units('## Remaining\n' + listed + cover), pr_remainder_units(cover))
                self.assertEqual(pr_remainder_units(cover)['kind'], 'handed-off')
        owed = '## Ticket coverage\n- run it: owed -> proof by 2026-12-05\n'
        for listed in ('- run it\n', '- run it: owed -> proof by 2026-12-05\n'):
            with self.subTest(listed=listed):
                self.assertEqual(pr_remainder_units('## Remaining\n' + listed + owed), pr_remainder_units(owed))

    def test_a_repeated_item_is_dropped_and_the_others_stay(self):
        a = pr_remainder_units('## Remaining\n- the docs page\n- the parser\n## Ticket coverage\n- the docs page: deferred -> ACME-9\n')
        self.assertEqual((a['kind'], a['text']), ('remaining', 'the parser; the docs page: deferred -> ACME-9'))

    def test_a_repeated_line_may_write_its_own_arrow_in_the_other_form(self):
        for line, kind in (('S2 deferred -> ACME-9', 'handed-off'), ('S2 owed -> chief by 2026-12-30', 'owed')):
            for arrow in ('\u2192', ' \u2192', '->', ' ->  '):
                with self.subTest(line=line, arrow=arrow):
                    body = '## Remaining\n- ' + line.replace(' -> ', arrow) + '\n## Ticket coverage\n- ' + line + '\n'
                    self.assertEqual(pr_remainder_units(body)['kind'], kind)
        a = pr_remainder_units('## Remaining\n- find "x->y" deferred -> ACME-9\n## Ticket coverage\n- find "x -> y" deferred -> ACME-9\n')
        self.assertEqual(a['kind'], 'remaining')

    def test_an_item_that_differs_from_the_deferred_ask_is_other_work(self):
        for item, ask in (('PATH', 'path'), ('Makefile', 'makefile'), ('.env', 'env'), ('check for "x->y"', 'check for "x -> y"'),
                          ('check for "x\u2192y"', 'check for "x->y"')):
            with self.subTest(item=item):
                a = pr_remainder_units('## Remaining\n- ' + item + '\n## Ticket coverage\n- ' + ask + ': deferred -> ACME-9\n')
                self.assertEqual((a['kind'], a['text']), ('remaining', item + '; ' + ask + ': deferred -> ACME-9'))

    def test_a_remaining_list_is_no_write_only_when_every_item_is(self):
        self.assertFalse(pr_remainder_units('## Remaining\n- the chief-run VM proof\n- fix the parser\n')['nowrite'])
        self.assertTrue(pr_remainder_units('## Remaining\n- the chief-run VM proof\n- no code: run the station check\n')['nowrite'])

    def test_coverage_done_10944(self):
        body = (
            'Remaining: the ACME-8731 seven-key build, the ACME-10220 mixed-owner\n'
            'build and the ACME-10012 refill follow in later pull requests (the\n'
            'second pull request carries ACME-9335 and ACME-10228). This merge\n'
            'completes no ticket; each ticket closes on its own proof.\n'
            '\n## Ticket coverage\n\n'
            'One line per ask.\n\n'
            '- ACME-10215 one readiness check that lists every hold and dependency\n'
            'reason: done\n'
            '- ACME-10012 the chief round-extension, the lagging kind\'s refused\n'
            'review round and the review approval replay guard: done\n'
            '- sign the spec: owed -> chief by 2026-12-03\n')
        self.assertTrue(coverage_done(body, 'ACME-10215'))
        self.assertFalse(coverage_done(body, 'ACME-10012'))
        self.assertFalse(coverage_done(body, 'ACME-10220'))
        head = '## Ticket coverage\n'
        self.assertTrue(coverage_done(head + '- ACME-5 ask\n  more: done\n', 'ACME-5'))
        for second in ('- ACME-5 other ask\n', '- ACME-5 other: deferred -> ACME-9\n',
                       '- ACME-5 other: owed -> proof by 2026-12-01\n', '- the rest: deferred -> ACME-5\n'):
            with self.subTest(second=second):
                self.assertFalse(coverage_done(head + '- ACME-5 ask: done\n' + second, 'ACME-5'))
        self.assertFalse(coverage_done('- ACME-5 ask: done\n\n## Ticket coverage\n- other: done\n', 'ACME-5'))
        self.assertFalse(coverage_done(head + '- x: done\n## Notes\n- ACME-5 ask: done\n', 'ACME-5'))
        self.assertFalse(coverage_done(head + '- ACME-123 ask: done\n', 'ACME-12'))
        for left in ('Remaining: the acme-5 rest\n\n', ''):
            tail = '- ACME-5 ask: done\n' + ('' if left else '- acme-5 rest: deferred -> ACME-9\n')
            with self.subTest(left=left):
                self.assertFalse(coverage_done(left + head + tail, 'ACME-5'))


class ProofBar(unittest.TestCase):
    ROOT = str(HERE.parents[1])
    HEAD = '## Ticket coverage\n- run the live proof: owed -> proof by 2026-12-20\n'
    OK = ('Proof-command: bash scripts/lib/pr_remainder.py --units ACME-1\n'
          'Proof-pass: the first field of the output is owed\n'
          'Proof-fail: the first field of the output is none\n')

    def bar(self, body, tree=None):
        import pr_remainder
        return pr_remainder.pr_proof_bar(body, self.ROOT if tree is None else tree)

    def has(self, result, text):
        self.assertTrue(any(text in p for p in result['problems']), (text, result['problems']))

    def test_body_without_an_owed_proof_unit_is_unaffected(self):
        for body in ('', 'Remaining: S2 more code\n', '## Ticket coverage\n- sign the spec: owed -> chief by 2026-12-20\n',
                     '## Ticket coverage\n- x: owed -> operator by 2026-12-20\n' + self.OK):
            with self.subTest(body=body):
                self.assertEqual(self.bar(body), {'applies': False, 'proofs': [], 'problems': []})

    def test_missing_or_empty_fields_are_problems(self):
        r = self.bar(self.HEAD)
        self.assertTrue(r['applies'])
        for f in ('Proof-command', 'Proof-pass', 'Proof-fail'):
            self.has(r, 'missing ' + f)
        r = self.bar(self.HEAD + 'Proof-command: bash scripts/lib/pr_remainder.py\nProof-pass:\nProof-fail: it is none\n')
        self.has(r, 'missing Proof-pass')
        self.assertFalse(any('Proof-command' in p or 'Proof-fail' in p for p in r['problems']), r['problems'])

    def test_pass_equal_to_fail_is_a_problem(self):
        r = self.bar(self.HEAD + 'Proof-command: bash scripts/lib/pr_remainder.py\nProof-pass: It  Is none\nProof-fail: it is NONE\n')
        self.has(r, 'Proof-pass equals Proof-fail')

    def test_command_path_must_exist_at_the_tree(self):
        body = self.HEAD + 'Proof-command: `bash scripts/lib/no-such-script.sh --x`\nProof-pass: a\nProof-fail: b\n'
        self.has(self.bar(body), 'scripts/lib/no-such-script.sh does not exist')
        self.assertEqual(self.bar(self.HEAD + self.OK)['problems'], [])
        self.assertEqual(self.bar(body, lambda path: True)['problems'], [])

    def test_valid_global_fields(self):
        r = self.bar(self.HEAD + self.OK)
        self.assertEqual(r['problems'], [])
        self.assertEqual(r['proofs'], [{'due': '2026-12-20', 'ask': 'run the live proof',
                                        'command': 'bash scripts/lib/pr_remainder.py --units ACME-1',
                                        'pass': 'the first field of the output is owed',
                                        'fail': 'the first field of the output is none'}])

    def test_valid_per_proof_fields_override_the_global_ones(self):
        body = ('## Ticket coverage\n'
                '- first proof: owed -> proof by 2026-12-20\n'
                '  Proof-command: bash scripts/lib/pr_remainder.py one\n'
                '  Proof-pass: pass one\n'
                '  Proof-fail: fail one\n'
                '- second proof: owed -> proof by 2026-12-21\n'
                '  Proof-pass: pass two\n' + self.OK)
        r = self.bar(body)
        self.assertEqual(r['problems'], [])
        self.assertEqual([(x['ask'], x['command'], x['pass'], x['fail']) for x in r['proofs']],
                         [('first proof', 'bash scripts/lib/pr_remainder.py one', 'pass one', 'fail one'),
                          ('second proof', 'bash scripts/lib/pr_remainder.py --units ACME-1', 'pass two',
                           'the first field of the output is none')])

    def test_a_field_line_with_a_long_space_run_parses_in_bounded_time(self):
        import time
        line = 'Proof-command: bash scripts/lib/pr_remainder.py' + ' ' * 64000 + 'x\n'
        started = time.monotonic()
        r = self.bar(self.HEAD + line + 'Proof-pass: a\nProof-fail: b   \t\n')
        self.assertLess(time.monotonic() - started, 0.5)
        self.assertEqual(r['proofs'][0]['command'], 'bash scripts/lib/pr_remainder.py' + ' ' * 64000 + 'x')
        self.assertEqual((r['proofs'][0]['pass'], r['proofs'][0]['fail']), ('a', 'b'))


if __name__ == '__main__':
    unittest.main()
