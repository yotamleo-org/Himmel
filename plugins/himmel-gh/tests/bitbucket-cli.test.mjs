import { describe, it, expect } from 'vitest';
import { bitbucketCli } from '../lib/forge/bitbucket-cli.mjs';

describe('bitbucketCli override parsing', () => {
  it('parses a JSON-array BITBUCKET_CLI as exact argv (preserves spaced paths)', () => {
    const env = {
      BITBUCKET_CLI: JSON.stringify(['C:\\Program Files\\nodejs\\node.exe', 'C:\\a b\\stub.mjs']),
    };
    expect(bitbucketCli(env)).toEqual([
      'C:\\Program Files\\nodejs\\node.exe',
      'C:\\a b\\stub.mjs',
    ]);
  });

  it('space-splits a plain-string BITBUCKET_CLI (legacy form)', () => {
    expect(bitbucketCli({ BITBUCKET_CLI: 'node /path/index.js' })).toEqual([
      'node',
      '/path/index.js',
    ]);
  });

  it('falls back to space-split when a [-leading value is not valid JSON', () => {
    expect(bitbucketCli({ BITBUCKET_CLI: '[not json' })).toEqual(['[not', 'json']);
  });

  it('ignores a JSON array that is empty or has non-string entries', () => {
    expect(bitbucketCli({ BITBUCKET_CLI: '[]' })).toEqual(['[]']);
    expect(bitbucketCli({ BITBUCKET_CLI: '[1,2]' })).toEqual(['[1,2]']);
  });
});
