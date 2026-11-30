#!/usr/bin/env python3
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

for name in [n for n in os.environ if n.startswith('GIT_')]:
    del os.environ[name]

from delivered import FOLD_RE, NEG_RE, changed_elsewhere, cited_commit, comment_delivery, done_line, squash_commit

GIT_ENV = {**os.environ, 'GIT_AUTHOR_NAME': 't', 'GIT_AUTHOR_EMAIL': 't@example.invalid',
           'GIT_COMMITTER_NAME': 't', 'GIT_COMMITTER_EMAIL': 't@example.invalid',
           'GIT_CONFIG_GLOBAL': os.devnull, 'GIT_CONFIG_NOSYSTEM': '1'}

DL1 = '## Ticket coverage\n\n- HIMMEL-5 paragraph fixed: done\n'
CB926 = ('## Ticket coverage\n\n'
         '- impacted-suites.sh lists only suites that read a changed file (a path\n'
         'named only in a whole-line comment does not count): done\n'
         '- HIMMEL-11055 stage-1 paragraph of validation-gates.md matches the\n'
         'code: done\n')


class Repo:
    def __init__(self, root):
        self.root = root
        self.git('init', '-q', '-b', 'main')

    def git(self, *args, stdin=None):
        r = subprocess.run(['git', '-C', self.root, '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=' + os.devnull, *args],
                           input=stdin, capture_output=True, text=True, env=GIT_ENV, check=True)
        return r.stdout.strip()

    def commit(self, message, paths=()):
        for path in paths:
            target = Path(self.root, path)
            target.parent.mkdir(parents=True, exist_ok=True)
            with open(target, 'a') as f:
                f.write(message.splitlines()[0] + '\n')
            self.git('add', path)
        self.git('commit', '-q', '--allow-empty', '-F', '-', stdin=message)
        return self.git('rev-parse', 'HEAD')


def comments(*blocks):
    return '# HIMMEL-900\n\n## Description\n\nx\n\n## Comments\n\n' + ''.join(
        '### someone — %s\n\n%s\n\n' % (stamp, text) for stamp, text in blocks)


DONE = {'HIMMEL-901', 'HIMMEL-902'}.__contains__


class Folds(unittest.TestCase):
    def test_fr1_to_fr4_fold_phrases(self):
        for phrase in ('folds into', 'folded into', 'delivered by', 'superseded by'):
            with self.subTest(phrase=phrase):
                m = FOLD_RE.search('This ticket %s HIMMEL-901 now.' % phrase)
                self.assertIsNotNone(m)
                self.assertEqual(m.group(1).upper(), 'HIMMEL-901')

    def test_fr10_fold_into_bracketed_key(self):
        m = FOLD_RE.search('We fold into [HIMMEL-901] instead.')
        self.assertIsNotNone(m)
        self.assertEqual(m.group(1).upper(), 'HIMMEL-901')

    def test_fr5_negation_in_same_sentence_skips(self):
        body = comments(('2026-11-20', 'This was not delivered by HIMMEL-901.'))
        self.assertIsNone(comment_delivery(body, ['HIMMEL-900'], DONE))

    def test_fr6_negation_in_previous_sentence_does_not_skip(self):
        body = comments(('2026-11-20', 'This is not done yet. Folded into HIMMEL-901.'))
        self.assertEqual(comment_delivery(body, ['HIMMEL-900'], DONE)[0], 'HIMMEL-901')

    def test_neg_re_reads_the_tail_only(self):
        self.assertIsNotNone(NEG_RE.search('It is no longer '))
        self.assertIsNone(NEG_RE.search('Nothing to see '))

    def test_fr7_own_key_skips(self):
        body = comments(('2026-11-20', 'Superseded by HIMMEL-900.'))
        self.assertIsNone(comment_delivery(body, ['HIMMEL-900'], lambda k: True))

    def test_fr8_open_target_skips(self):
        body = comments(('2026-11-20', 'Folded into HIMMEL-777.'))
        self.assertIsNone(comment_delivery(body, ['HIMMEL-900'], DONE))

    def test_fr9_newest_counting_match_wins(self):
        body = comments(('2026-11-20', 'Folded into HIMMEL-901.'),
                        ('2026-11-21', 'Delivered by HIMMEL-777. Then superseded by HIMMEL-902.'))
        self.assertEqual(comment_delivery(body, ['HIMMEL-900'], DONE)[:2], ('HIMMEL-902', '2026-11-21'))

    def test_fr11_stamp_is_text_after_first_separator(self):
        body = comments(('2026-11-22T10:00 — edited', 'delivered by himmel-901'))
        self.assertEqual(comment_delivery(body, ['HIMMEL-900'], DONE),
                         ('HIMMEL-901', '2026-11-22T10:00 — edited', 'delivered by himmel-901'))

    def test_fr13_conditional_in_same_sentence_skips(self):
        for text in ('If this is folded into HIMMEL-901, close it.', 'Close it unless it was superseded by HIMMEL-901.',
                     'Check whether it was delivered by HIMMEL-901.'):
            with self.subTest(text=text):
                self.assertIsNone(comment_delivery(comments(('2026-11-20', text)), ['HIMMEL-900'], DONE))

    def test_fr14_trailing_conditional_skips(self):
        for text in ('This will be folded into HIMMEL-901 if CI passes.', 'Folded into HIMMEL-901 once its PR lands.'):
            with self.subTest(text=text):
                self.assertIsNone(comment_delivery(comments(('2026-11-20', text)), ['HIMMEL-900'], DONE))

    def test_fr14b_conditional_in_the_next_sentence_does_not_skip(self):
        body = comments(('2026-11-20', 'Folded into HIMMEL-901. Reopen it if anything is missing.'))
        self.assertEqual(comment_delivery(body, ['HIMMEL-900'], DONE)[0], 'HIMMEL-901')

    def test_fr15_a_soft_wrap_does_not_end_the_sentence(self):
        for text in ('Folded into HIMMEL-901\nif CI passes.', 'This was not\nfolded into HIMMEL-901.',
                     'This is no\nlonger folded into HIMMEL-901.'):
            with self.subTest(text=text):
                self.assertIsNone(comment_delivery(comments(('2026-11-20', text)), ['HIMMEL-900'], DONE))

    def test_fr15b_bang_question_and_blank_line_end_the_sentence(self):
        for text in ('Folded into HIMMEL-901! Reopen it if needed.', 'Is it open? Folded into HIMMEL-901.',
                     'Folded into HIMMEL-901\n\nif anything is missing, reopen it'):
            with self.subTest(text=text):
                self.assertEqual(comment_delivery(comments(('2026-11-20', text)), ['HIMMEL-900'], DONE)[0], 'HIMMEL-901')

    def test_fr16_a_newer_retraction_of_the_same_key_clears_the_fold(self):
        body = comments(('2026-11-20', 'Folded into HIMMEL-901.'), ('2026-11-21', 'This was not folded into HIMMEL-901 after all.'))
        self.assertIsNone(comment_delivery(body, ['HIMMEL-900'], DONE))

    def test_fr16b_a_retraction_of_another_key_or_an_older_one_clears_nothing(self):
        other = comments(('2026-11-20', 'Folded into HIMMEL-901.'), ('2026-11-21', 'Not delivered by HIMMEL-902.'))
        self.assertEqual(comment_delivery(other, ['HIMMEL-900'], DONE)[0], 'HIMMEL-901')
        older = comments(('2026-11-20', 'Not folded into HIMMEL-901.'), ('2026-11-21', 'Folded into HIMMEL-901.'))
        self.assertEqual(comment_delivery(older, ['HIMMEL-900'], DONE)[0], 'HIMMEL-901')

    def test_fr16c_a_newer_conditional_is_not_a_retraction(self):
        body = comments(('2026-11-20', 'Folded into HIMMEL-901.'), ('2026-11-21', 'Check whether it was delivered by HIMMEL-901.'))
        self.assertEqual(comment_delivery(body, ['HIMMEL-900'], DONE)[0], 'HIMMEL-901')

    def test_fr16d_a_conditional_retraction_clears_nothing(self):
        for text in ('If it was not folded into HIMMEL-901, investigate.', 'Not folded into HIMMEL-901 if CI fails.'):
            with self.subTest(text=text):
                body = comments(('2026-11-20', 'Folded into HIMMEL-901.'), ('2026-11-21', text))
                self.assertEqual(comment_delivery(body, ['HIMMEL-900'], DONE)[0], 'HIMMEL-901')

    def test_fr17_a_question_is_not_a_fold(self):
        for text in ('Was it folded into HIMMEL-901? Not really.', 'Is this delivered by HIMMEL-901?'):
            with self.subTest(text=text):
                self.assertIsNone(comment_delivery(comments(('2026-11-20', text)), ['HIMMEL-900'], DONE))

    def test_fr18_the_comments_heading_is_exact_and_ends_at_the_next_peer_heading(self):
        prefix = '# HIMMEL-900\n\n## Comments policy\n\n### someone — 2026-11-20\n\nFolded into HIMMEL-901.\n'
        self.assertIsNone(comment_delivery(prefix, ['HIMMEL-900'], DONE))
        peer = '# HIMMEL-900\n\n## Comments\n\n## Appendix\n\n### someone — 2026-11-21\n\nFolded into HIMMEL-901.\n'
        self.assertIsNone(comment_delivery(peer, ['HIMMEL-900'], DONE))
        inside = comments(('2026-11-20', 'Notes.\n\n## Failure review\n\nStill open.'), ('2026-11-21', 'Folded into HIMMEL-901.'))
        self.assertEqual(comment_delivery(inside, ['HIMMEL-900'], DONE)[0], 'HIMMEL-901')
        self.assertEqual(comment_delivery(comments(('2026-11-20', 'Folded into HIMMEL-901.')), ['HIMMEL-900'], DONE)[0], 'HIMMEL-901')

    def test_fr12_no_comments_section(self):
        self.assertIsNone(comment_delivery('# HIMMEL-900\n\n## Description\n\nFolded into HIMMEL-901.\n', ['HIMMEL-900'], DONE))


class GitReaders(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = Repo(self.tmp.name)
        self.base = self.repo.commit('chore: base', ['README.md'])

    def tearDown(self):
        self.tmp.cleanup()

    def test_cc1_older_subject_citation_beats_newer_body_mention(self):
        cited = self.repo.commit('fix: [HIMMEL-901] the fix (#3)', ['a.md'])
        self.repo.commit('chore: later\n\nSee [HIMMEL-901] for context.', ['b.md'])
        self.assertEqual(cited_commit(self.tmp.name, 'main', 'HIMMEL-901'), cited)

    def test_cc3_fifty_newer_body_mentions_do_not_hide_the_citation(self):
        cited = self.repo.commit('fix: [HIMMEL-901] the fix (#3)', ['a.md'])
        for n in range(51):
            self.repo.commit('chore: later %d\n\nSee [HIMMEL-901].' % n)
        self.assertEqual(cited_commit(self.tmp.name, 'main', 'HIMMEL-901'), cited)

    def test_cc2_no_subject_citation(self):
        self.repo.commit('chore: later\n\nSee [HIMMEL-901] for context.', ['b.md'])
        self.assertIsNone(cited_commit(self.tmp.name, 'main', 'HIMMEL-901'))

    def test_sq1_no_squash(self):
        self.assertIsNone(squash_commit(self.tmp.name, 'main', '7'))

    def test_sq2_one_squash(self):
        sha = self.repo.commit('fix: [HIMMEL-900] slice (#7)', ['a.md'])
        self.repo.commit('fix: other (#77)', ['b.md'])
        self.assertEqual(squash_commit(self.tmp.name, 'main', '7'), sha)

    def test_sq3_two_squashes(self):
        self.repo.commit('fix: one (#7)', ['a.md'])
        self.repo.commit('fix: two (#7)', ['b.md'])
        self.assertIsNone(squash_commit(self.tmp.name, 'main', '7'))

    def test_sq4_body_mention_is_filtered(self):
        sha = self.repo.commit('fix: [HIMMEL-900] slice (#7)', ['a.md'])
        self.repo.commit('chore: follow-up\n\nAfter (#7) landed.', ['b.md'])
        self.assertEqual(squash_commit(self.tmp.name, 'main', '7'), sha)

    def test_sq7_a_commit_on_a_merged_side_branch_is_no_squash(self):
        self.repo.git('checkout', '-q', '-b', 'side')
        self.repo.commit('fix: side slice (#7)', ['a.md'])
        self.repo.git('checkout', '-q', 'main')
        self.repo.git('merge', '--no-ff', '-q', '-m', 'Merge side', 'side')
        self.assertIsNone(squash_commit(self.tmp.name, 'main', '7'))

    def test_sq5_bad_git_dir_raises(self):
        with tempfile.TemporaryDirectory() as plain:
            with self.assertRaises(OSError):
                squash_commit(plain, 'main', '7')

    def test_sq6_git_dir_in_the_environment_does_not_move_the_read(self):
        sha = self.repo.commit('fix: [HIMMEL-900] slice (#7)', ['a.md'])
        os.environ['GIT_DIR'] = os.path.join(self.tmp.name, 'nowhere')
        try:
            self.assertEqual(squash_commit(self.tmp.name, 'main', '7'), sha)
        finally:
            del os.environ['GIT_DIR']


class DoneLine(unittest.TestCase):
    def test_dl1_done_item(self):
        self.assertTrue(done_line(DL1, 'HIMMEL-5'))

    def test_dl2_deferred_item(self):
        self.assertFalse(done_line('## Ticket coverage\n\n- HIMMEL-5 paragraph: deferred -> HIMMEL-5: done\n', 'HIMMEL-5'))

    def test_dl3_owed_item(self):
        self.assertFalse(done_line('## Ticket coverage\n\n- HIMMEL-5 run: owed -> proof by 2026-12-01: done\n', 'HIMMEL-5'))

    def test_dl4_other_section(self):
        self.assertFalse(done_line('## Not in scope\n\n- HIMMEL-5 paragraph fixed: done\n', 'HIMMEL-5'))

    def test_dl5_longer_key(self):
        self.assertFalse(done_line('## Ticket coverage\n\n- HIMMEL-55 paragraph fixed: done\n', 'HIMMEL-5'))

    def test_dl6_wrapped_item(self):
        self.assertTrue(done_line(CB926, 'HIMMEL-11055'))

    def test_dl7_blank_line_splits_item(self):
        self.assertFalse(done_line(CB926.replace('matches the\ncode: done', 'matches the\n\ncode: done'), 'HIMMEL-11055'))

    def test_dl8_plus_and_numbered_items_are_items(self):
        for marker in ('+', '1.', '2)'):
            with self.subTest(marker=marker):
                self.assertTrue(done_line('## Ticket coverage\n\n%s HIMMEL-5 paragraph fixed: done\n' % marker, 'HIMMEL-5'))

    def test_dl8b_numbered_line_is_not_a_continuation(self):
        self.assertFalse(done_line('## Ticket coverage\n\n- HIMMEL-5 paragraph fixed\n1. other: done\n', 'HIMMEL-5'))

    def test_dl9_level_three_heading_stays_in_the_section(self):
        self.assertTrue(done_line('## Ticket coverage\n\n### Slice S1\n\n- HIMMEL-5 paragraph fixed: done\n', 'HIMMEL-5'))


    def test_dl10_the_done_status_belongs_to_the_last_clause(self):
        mixed = '## Ticket coverage\n\n- HIMMEL-5 still open; HIMMEL-6 paragraph: done\n'
        self.assertFalse(done_line(mixed, 'HIMMEL-5'))
        self.assertTrue(done_line(mixed, 'HIMMEL-6'))
        self.assertTrue(done_line('## Ticket coverage\n\n- HIMMEL-6 done; HIMMEL-5 paragraph: done\n', 'HIMMEL-5'))
        self.assertTrue(done_line('## Ticket coverage\n\n- HIMMEL-5 and HIMMEL-6 paragraphs: done\n', 'HIMMEL-5'))


class ChangedElsewhere(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = Repo(self.tmp.name)
        self.repo.commit('chore: base', ['docs/a.md', 'docs/b.md'])
        self.squash = self.repo.commit('fix: [HIMMEL-5] first half (#7)', ['docs/a.md', 'docs/b.md'])

    def tearDown(self):
        self.tmp.cleanup()

    def later(self, subject, path):
        return self.repo.commit(subject + '\n\n' + DL1, [path])

    def test_ce1_every_path_changed(self):
        a = self.later('fix: [OTHER-1] a (#8)', 'docs/a.md')
        b = self.later('fix: [OTHER-1] b (#9)', 'docs/b.md')
        self.assertEqual(changed_elsewhere(self.tmp.name, 'main', '7', ['docs/a.md', 'docs/b.md'], 'HIMMEL-5'),
                         [('docs/a.md', a, 'fix: [OTHER-1] a (#8)', '8'), ('docs/b.md', b, 'fix: [OTHER-1] b (#9)', '9')])

    def test_ce2_one_path_unchanged(self):
        self.later('fix: [OTHER-1] a (#8)', 'docs/a.md')
        self.assertEqual(changed_elsewhere(self.tmp.name, 'main', '7', ['docs/a.md', 'docs/b.md'], 'HIMMEL-5'), [])

    def test_ce3_own_key_subject_does_not_count(self):
        self.later('fix: [HIMMEL-5] a (#8)', 'docs/a.md')
        self.assertEqual(changed_elsewhere(self.tmp.name, 'main', '7', ['docs/a.md'], 'HIMMEL-5'), [])

    def test_ce4_keyless_subject_counts(self):
        a = self.later('chore: bump x (#8)', 'docs/a.md')
        self.assertEqual(changed_elsewhere(self.tmp.name, 'main', '7', ['docs/a.md'], 'HIMMEL-5'),
                         [('docs/a.md', a, 'chore: bump x (#8)', '8')])

    def test_ce8_a_reverted_commit_does_not_count(self):
        a = self.later('fix: [OTHER-1] a (#8)', 'docs/a.md')
        self.repo.git('revert', '--no-edit', a)
        self.assertEqual(changed_elsewhere(self.tmp.name, 'main', '7', ['docs/a.md'], 'HIMMEL-5'), [])

    def test_ce8b_an_older_counting_commit_still_counts_after_a_newer_one_is_reverted(self):
        older = self.later('fix: [OTHER-1] a (#8)', 'docs/a.md')
        newer = self.later('fix: [OTHER-2] a again (#9)', 'docs/a.md')
        self.repo.git('revert', '--no-edit', newer)
        self.assertEqual(changed_elsewhere(self.tmp.name, 'main', '7', ['docs/a.md'], 'HIMMEL-5'),
                         [('docs/a.md', older, 'fix: [OTHER-1] a (#8)', '8')])

    def test_ce8c_a_revert_chain_resolves_to_its_newest_link(self):
        a = self.later('fix: [OTHER-1] a (#8)', 'docs/a.md')
        self.repo.git('revert', '--no-edit', a)
        first = self.repo.git('rev-parse', 'HEAD')
        self.repo.git('revert', '--no-edit', first)
        self.assertEqual(changed_elsewhere(self.tmp.name, 'main', '7', ['docs/a.md'], 'HIMMEL-5'),
                         [('docs/a.md', a, 'fix: [OTHER-1] a (#8)', '8')])
        second = self.repo.git('rev-parse', 'HEAD')
        self.repo.git('revert', '--no-edit', second)
        self.assertEqual(changed_elsewhere(self.tmp.name, 'main', '7', ['docs/a.md'], 'HIMMEL-5'), [])

    def test_ce8f_the_revert_of_a_merge_commit_reverts_its_target(self):
        a = self.later('fix: [OTHER-1] a (#8)', 'docs/a.md')
        self.repo.commit('Revert "fix: [OTHER-1] a (#8)" (#9)\n\nThis reverts commit %s, reversing\nchanges made to %s.' % (a, self.squash), ['docs/a.md'])
        self.assertEqual(changed_elsewhere(self.tmp.name, 'main', '7', ['docs/a.md'], 'HIMMEL-5'), [])

    def test_ce8d_a_quoted_revert_line_reverts_nothing(self):
        a = self.later('fix: [OTHER-1] a (#8)', 'docs/a.md')
        self.repo.commit('chore: note (#9)\n\nSee the line "This reverts commit %s." in the log.' % a, ['docs/b.md'])
        self.assertEqual(changed_elsewhere(self.tmp.name, 'main', '7', ['docs/a.md'], 'HIMMEL-5'),
                         [('docs/a.md', a, 'fix: [OTHER-1] a (#8)', '8')])

    def test_ce8e_a_revert_on_a_side_branch_an_ours_merge_dropped_reverts_nothing(self):
        a = self.later('fix: [OTHER-1] a (#8)', 'docs/a.md')
        self.repo.git('checkout', '-q', '-b', 'side')
        self.repo.git('revert', '--no-edit', a)
        self.repo.git('checkout', '-q', 'main')
        self.repo.git('merge', '-s', 'ours', '-q', '-m', 'Merge side', 'side')
        self.assertEqual(changed_elsewhere(self.tmp.name, 'main', '7', ['docs/a.md'], 'HIMMEL-5'),
                         [('docs/a.md', a, 'fix: [OTHER-1] a (#8)', '8')])

    def test_ce5_nine_paths_unknown(self):
        self.assertIsNone(changed_elsewhere(self.tmp.name, 'main', '7', ['p%d' % n for n in range(9)], 'HIMMEL-5'))

    def test_ce6_no_squash_unknown(self):
        self.assertIsNone(changed_elsewhere(self.tmp.name, 'main', '99', ['docs/a.md'], 'HIMMEL-5'))

    def test_ce7_bad_git_dir_unknown(self):
        with tempfile.TemporaryDirectory() as plain:
            self.assertIsNone(changed_elsewhere(plain, 'main', '7', ['docs/a.md'], 'HIMMEL-5'))


if __name__ == '__main__':
    unittest.main()
