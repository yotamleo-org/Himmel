import { test as nodeTest } from 'node:test';

const [PART, PARTS] = /^([1-9]\d*)\/([1-9]\d*)$/.test(process.env.CLAUDE_API_TEST_PART ?? '')
  ? process.env.CLAUDE_API_TEST_PART.split('/').map(Number) : [1, 1];
let registered = 0;
export const test = (...args) => { if (registered++ % PARTS === PART - 1) nodeTest(...args); };
