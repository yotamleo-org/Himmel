// Promise: a live run keeps the Jira credentials it was given; every other run gets fake ones.
import { afterEach, describe, expect, it, vi } from 'vitest';

const configEnv = async (): Promise<unknown> => {
  vi.resetModules();
  return (await import('../vitest.config.js')).default.test?.env;
};

afterEach(() => {
  vi.unstubAllEnvs();
});

describe('vitest config credentials', () => {
  it('an ordinary run carries fake credentials', async () => {
    vi.stubEnv('JIRA_LIVE_TEST', '');
    expect(await configEnv()).toEqual({ JIRA_EMAIL: 'test-user@example.invalid', JIRA_API_TOKEN: 'test-token-not-real' });
  });

  it('a live run keeps the credentials it was given', async () => {
    vi.stubEnv('JIRA_LIVE_TEST', '1');
    expect(await configEnv()).toEqual({});
  });

  it('a live run collects only the live suite, so no other test sees the credentials', async () => {
    vi.stubEnv('JIRA_LIVE_TEST', '1');
    vi.resetModules();
    expect((await import('../vitest.config.js')).default.test?.include).toEqual(['live/jira-live.test.ts']);
  });
});
