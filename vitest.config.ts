// A vitest run from the repo root must never reach the operator's real HOME.
export default {
  test: {
    environment: 'node',
    setupFiles: ['./scripts/jira/vitest.setup.ts'],
  },
};
