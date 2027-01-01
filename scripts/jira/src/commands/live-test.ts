import type { Command } from 'commander';
import { stationJiraBaseUrl } from '../env-file.js';
import { liveTestContext, markSession, resolveTestProject, testProjectConfigDir } from '../live-test-guard.js';

export function registerLiveTest(program: Command): void {
  program
    .command('live-test')
    .description('Print the live-test context and the configured Jira test project; --mark records this session first')
    .option('--json', 'Print JSON (the only output form)')
    .option('--mark <own>', 'Mark this session as a live test, own=<KEY>[,<KEY>] or own=none; it cannot be taken back')
    .option('--require', 'Exit 1 unless this session carries the live-test mark; a live test runs it before writing')
    .option('--candidate <key>', 'Validate this key as the test project instead of JIRA_TEST_PROJECT')
    .action((options: { json?: boolean; candidate?: string; require?: boolean; mark?: string }) => {
      if (options.mark !== undefined) markSession(options.mark);
      const ctx = liveTestContext();
      if (options.require && (!ctx.set || !ctx.configDir)) {
        throw new Error('jira: live test refused: this session does not carry the live-test mark, so nothing may be written. Report it and stop.');
      }
      const dir = testProjectConfigDir();
      const resolved = dir
        ? resolveTestProject(dir, options.candidate)
        : { testProject: null, problem: 'the live-test config dir could not be read from the marked claude ancestor' };
      const out = {
        context: ctx.set,
        own_keys: ctx.ownKeys,
        test_project: resolved.testProject,
        problem: resolved.problem,
        jira_configured: dir !== null && stationJiraBaseUrl(dir, { profileFromEnv: false }) !== null,
      };
      process.stdout.write(`${JSON.stringify(out, null, 2)}\n`);
    });
}
