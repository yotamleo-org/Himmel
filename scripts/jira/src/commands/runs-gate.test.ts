// Promise: an explicit Runs ticket needs both an identified caller and a real run before Done.
import { describe, expect, it } from 'vitest';
import { runsCheck, runsVerdict } from './runs-gate.js';
import { markdownToAdf } from '../adf.js';

const RUNS = 'Runs: the weekly audit';

describe('runsVerdict', () => {
  it.each([
    [RUNS, [], ['Called by', 'Real run']],
    [`- ${RUNS}`, ['Called by: crontab line'], ['Real run']],
    [`${RUNS}\nCalled by:\nReal run: ok`, [], ['Called by']],
    [`${RUNS}\nCalled by:\n- Real run: ok`, [], ['Called by']],
    [`${RUNS}\nReal run:\n1. Called by: crontab`, [], ['Real run']],
  ])('refuses %j and names the missing line', (description, comments, missing) => {
    const { refuse } = runsVerdict('ACME-1', description, comments);
    for (const name of missing) expect(refuse).toContain(`"${name}:"`);
  });

  it.each([
    [`${RUNS}\nCalled by: crontab\nReal run: 3 rows`, []],
    [RUNS, ['Called by: crontab\nReal run:\n$ audit\n3 rows']],
    ['Change a page.', []],
    ['Runs: nothing', []],
  ])('lets %j close without a word', (description, comments) => {
    expect(runsVerdict('ACME-1', description, comments)).toEqual({});
  });

  const p = (text: string) => ({ type: 'paragraph', content: text ? [{ type: 'text', text }] : [] });
  const code = (text: string) => ({ type: 'codeBlock', content: [{ type: 'text', text }] });
  const close = (...content: object[]) =>
    runsCheck('ACME-1', true, false, (async (_m: string, path: string) =>
      path.includes('/comment')
        ? { comments: [], total: 0, startAt: 0, maxResults: 100 }
        : { fields: { description: { type: 'doc', version: 1, content } } }) as never);

  it.each([
    [[p(RUNS), p('Called by:'), p('Acceptance criteria'), p('Real run: ok')]],
    [[p(RUNS), p('Called by:'), p(''), p('Acceptance criteria'), p('Real run: ok')]],
  ])('does not take the block after an empty line as its answer: %j', async (content) => {
    await expect(close(...content)).rejects.toThrow('"Called by:"');
  });

  it('does not take a list after an empty line as its answer, and says where the value goes', async () => {
    const list = { type: 'bulletList', content: [{ type: 'listItem', content: [p('Update the docs')] }] };
    await expect(close(p(RUNS), p('Called by:'), list, p('Real run: ok'))).rejects.toThrow(
      /"Called by:".*on the same line or in a code block right below/,
    );
  });

  it('takes a code block right after the line as its answer', async () => {
    await expect(close(p(RUNS), p('Called by: crontab'), p('Real run:'), code('$ audit\n3 rows'))).resolves.toBeUndefined();
    await expect(close(p(RUNS), p('Called by: crontab'), p('Real run:'), code('Runs: 12, Failures: 0'))).resolves.toBeUndefined();
  });

  it('does not interpret pasted output as declarations or evidence fields', async () => {
    await expect(close(code('Runs: 12'))).resolves.toBeUndefined();
    await expect(close(p(RUNS), code('Called by: cron\nReal run: ok'))).rejects.toThrow('"Called by:"');
  });

  it.each(['pending', 'TODO', 'not yet run', 'N/A', 'none'])('refuses placeholder evidence %s', async (value) => {
    await expect(close(p(RUNS), p('Called by: cron'), p(`Real run: ${value}`))).rejects.toThrow('"Real run:"');
    await expect(close(p(RUNS), p('Called by:'), code(value), p('Real run: ok'))).rejects.toThrow('"Called by:"');
  });

  it.each([
    'not run', 'not run yet', 'Not run yet.', 'NOT RUN: no machine', 'not yet run', 'not-run', 'not ran', 'never run', 'not yet',
    'not been run', 'has not been run', "hasn't been run yet", "haven't run it", "didn't run", 'could not run it',
    'I have not run it', 'yet to be run', 'to be run after the merge', 'will run after the merge', 'not executed',
    '(not run)', 'TBD, not run yet', 'No, not yet run', 'no run yet',
  ])('refuses a real run that says %j', async (value) => {
    await expect(close(p(RUNS), p('Called by: cron'), p(`Real run: ${value}`))).rejects.toThrow('"Real run:"');
    await expect(close(p(RUNS), p('Called by: cron'), p('Real run:'), code(value))).rejects.toThrow('"Real run:"');
  });

  it.each(['3 rows, 2 checks not run', 'Notified 3 users', 'not running: restarted it, 3 rows'])(
    'takes the output %j as a real run', async (value) => {
      await expect(close(p(RUNS), p('Called by: will be run by cron'), p(`Real run: ${value}`))).resolves.toBeUndefined();
    });

  it('requires evidence for "**Runs:**" written right after prose', async () => {
    await expect(written('Some prose.\n**Runs:** the audit', '')).rejects.toThrow('"Called by:"');
  });

  const written = (description: string, comment: string) =>
    runsCheck('ACME-1', true, false, (async (_m: string, path: string) =>
      path.includes('/comment')
        ? { comments: [{ id: '1', body: markdownToAdf(comment) }], total: 1, startAt: 0, maxResults: 100 }
        : { fields: { description: markdownToAdf(description) } }) as never);

  it('sees a "Runs:" line written right after prose', async () => {
    await expect(written('Some prose.\nRuns: the audit', '')).rejects.toThrow('"Called by:"');
  });

  it('requires evidence for a bold Runs label after prose', async () => {
    await expect(written('Some prose.\n**Runs**: the audit', '')).rejects.toThrow('"Called by:"');
  });

  it('takes evidence from bold labels with the colon outside', async () => {
    await expect(written('Runs: the audit', '**Called by**: cron\n**Real run**: 3 rows')).resolves.toBeUndefined();
  });

  it('finds a filled label immediately after an empty one', async () => {
    await expect(written('Runs: the audit', '- Called by:\n- Called by: cron\n- Real run: 3 rows')).resolves.toBeUndefined();
  });

  it('takes the two evidence lines of one written comment', async () => {
    await expect(written('Runs: the audit', 'Called by: cron\nReal run: 3 rows')).resolves.toBeUndefined();
  });

  it('only needs readable comments when the description lacks evidence', async () => {
    const tryClose = (...content: object[]) => runsCheck('ACME-1', true, false, (async (_m: string, path: string) => {
      if (path.includes('/comment')) throw new Error('offline');
      return { fields: { description: { type: 'doc', version: 1, content } } };
    }) as never);
    await expect(tryClose(p(RUNS))).rejects.toThrow('could not read comments');
    await expect(tryClose(p(RUNS), p('Called by: cron'), p('Real run: ok'))).resolves.toBeUndefined();
  });

  it('only notes a script path with no "Runs:" line', () => {
    const got = runsVerdict('ACME-1', 'Edit scripts/lib/thing.sh.', []);
    expect(got.refuse).toBeUndefined();
    expect(got.note).toContain('scripts/lib/thing.sh');
    expect(runsVerdict('ACME-1', 'Edit scripts/hooks/test-thing.sh.', [])).toEqual({});
  });
});
