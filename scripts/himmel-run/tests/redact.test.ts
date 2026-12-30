import { describe, it, expect, vi } from 'vitest';
import { redact, DEFAULT_REDACT_PATTERNS } from '../src/redact.js';

describe('redact', () => {
  it('replaces matches with [REDACTED]', () => {
    const out = redact('token=abc123 user=foo', ['token=\\S+']);
    expect(out).toBe('[REDACTED] user=foo');
  });

  it('default patterns catch Bearer tokens', () => {
    const out = redact('Authorization: Bearer ey.abc.def', DEFAULT_REDACT_PATTERNS);
    expect(out).not.toContain('ey.abc.def');
    expect(out).toContain('[REDACTED]');
  });

  it('returns input unchanged with empty patterns', () => {
    const out = redact('hello', []);
    expect(out).toBe('hello');
  });

  it('invalid pattern does not crash, falls through', () => {
    expect(redact('x', ['('])).toBe('x');
  });

  it('I22: input > 1 MB is cleaned like any other', () => {
    const big = 'a'.repeat(1_048_577) + ' token=madeupvalue123';
    const out = redact(big, DEFAULT_REDACT_PATTERNS);
    expect(out.includes('madeupvalue123')).toBe(false);
    expect(out.length).toBe(1_048_577 + ' token=[REDACTED]'.length);
  });

  it('input just below 1 MiB is cleaned the same way', () => {
    const head = 'a'.repeat(1_048_575 - ' token=madeupvalue123'.length);
    const out = redact(`${head} token=madeupvalue123`, DEFAULT_REDACT_PATTERNS);
    expect(out === `${head} token=[REDACTED]`).toBe(true);
  });

  it('a value lying across the 1 MiB mark is hidden whole', () => {
    const head = 'a'.repeat(1_048_576 - 10);
    const out = redact(`${head} password=madeupvalue123 end`, DEFAULT_REDACT_PATTERNS);
    expect(out === `${head} password=[REDACTED] end`).toBe(true);
  });

  it('a configured pattern may match more than 1 MB', () => {
    const value = 'BEGIN' + 'k'.repeat(2 * 1_048_576) + 'END';
    expect(redact(`a ${value} b`, ['BEGIN[a-z]*END']) === 'a [REDACTED] b').toBe(true);
  });

  it('a failing replacement withholds the whole text', () => {
    const spy = vi.spyOn(String.prototype, 'replace').mockImplementationOnce(() => {
      throw new RangeError('made up');
    });
    try {
      expect(redact('token=madeupvalue123', DEFAULT_REDACT_PATTERNS))
        .toBe('[himmel-run: output withheld, redaction failed]');
    } finally {
      spy.mockRestore();
    }
  });

  it('default patterns hide a signed token glued to a prefix, and one holding a second start', () => {
    const tail = '.bbbbbbbbbbbb.cccccccccccc';
    expect(redact(`xx-eyJaaaaaaaaaaaa${tail} z`, DEFAULT_REDACT_PATTERNS)).toBe('xx-[REDACTED] z');
    expect(redact(`eyJaaaaaaaaaaaaeyJdddddddddddd${tail}`, DEFAULT_REDACT_PATTERNS)).toBe('[REDACTED]');
    expect(redact(`eyJshort.x eyJaaaaaaaaaaaa${tail}`, DEFAULT_REDACT_PATTERNS)).toBe('eyJshort.x [REDACTED]');
  });

  it('default patterns catch password=mysecret123', () => {
    const out = redact('password=mysecret123', DEFAULT_REDACT_PATTERNS);
    expect(out).not.toContain('mysecret123');
    expect(out).toContain('[REDACTED]');
  });

  it('default patterns catch api_key=abc-def-123', () => {
    const out = redact('api_key=abc-def-123', DEFAULT_REDACT_PATTERNS);
    expect(out).not.toContain('abc-def-123');
    expect(out).toContain('[REDACTED]');
  });

  it('default patterns catch api-key=abc-def-123 (hyphen variant)', () => {
    const out = redact('api-key=abc-def-123', DEFAULT_REDACT_PATTERNS);
    expect(out).not.toContain('abc-def-123');
    expect(out).toContain('[REDACTED]');
  });

  it('default patterns catch token=mytoken123', () => {
    const out = redact('token=mytoken123', DEFAULT_REDACT_PATTERNS);
    expect(out).not.toContain('mytoken123');
    expect(out).toContain('[REDACTED]');
  });

  it('ReDoS guard: 2 MB input completes in <2 s', () => {
    const big = 'a'.repeat(2 * 1_048_576);
    const start = Date.now();
    redact(big, DEFAULT_REDACT_PATTERNS);
    expect(Date.now() - start).toBeLessThan(2000);
  });

  it('ReDoS guard: 4 MB in one run full of signed-token starts completes in <4 s', () => {
    const big = 'eyJ0eXAiOiJhIn0'.repeat(280_000);
    const start = Date.now();
    const out = redact(`${big} token=madeupvalue123`, DEFAULT_REDACT_PATTERNS);
    expect(Date.now() - start).toBeLessThan(4000);
    expect(out.endsWith(' token=[REDACTED]')).toBe(true);
  });
});
