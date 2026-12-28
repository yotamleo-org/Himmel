import { defineConfig } from 'vitest/config';

export default defineConfig({
  test: {
    environment: 'node',
    setupFiles: ['./vitest.setup.ts'],
    globalSetup: ['./vitest.global-setup.ts'],
    env: process.env.JIRA_LIVE_TEST === '1' ? {} : { JIRA_EMAIL: 'test-user@example.invalid', JIRA_API_TOKEN: 'test-token-not-real' },
  },
});
