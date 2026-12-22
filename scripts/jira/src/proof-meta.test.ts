// Promise: a bad needs_model_call or proof_target value is accepted, a ticket with no proof_target line stops reading as sandbox, or an edit rewrites or duplicates the wrong description line.
import { describe, it, expect } from 'vitest';
import {
  applyCreateProofMeta, namesProofTarget, parseNeedsModelCall, parseProofTarget, readProofMeta, upsertProofMeta,
} from './proof-meta.js';
import { markdownToAdf } from './adf.js';

describe('parseNeedsModelCall', () => {
  it('reads yes and no', () => {
    expect(parseNeedsModelCall('yes')).toBe(true);
    expect(parseNeedsModelCall('no')).toBe(false);
  });
  it.each(['', 'true', 'false', 'YES', 'Yes', '1', 'maybe', ' yes'])('refuses %j', (v) => {
    expect(() => parseNeedsModelCall(v)).toThrow(/--needs-model-call must be yes or no/);
  });
});

describe('parseProofTarget', () => {
  it.each(['sandbox', 'container', 'microvm', 'full_vm'])('accepts %s', (v) => {
    expect(parseProofTarget(v)).toBe(v);
  });
  it.each(['', 'vm', 'full-vm', 'SANDBOX', 'host', 'sandbox '])('refuses %j', (v) => {
    expect(() => parseProofTarget(v)).toThrow(/--proof-target must be one of sandbox, container, microvm, full_vm/);
  });
});

describe('readProofMeta', () => {
  it('defaults to sandbox and an unset model call when the body has neither line', () => {
    expect(readProofMeta(markdownToAdf('## What\n\nSomething'))).toEqual({ needs_model_call: null, proof_target: 'sandbox', invalid: [] });
    expect(readProofMeta(null)).toEqual({ needs_model_call: null, proof_target: 'sandbox', invalid: [] });
  });
  it('round-trips create output through ADF', () => {
    const doc = applyCreateProofMeta(markdownToAdf('## What\n\nText'), { needsModelCall: true, proofTarget: 'full_vm' });
    expect(readProofMeta(doc)).toEqual({ needs_model_call: true, proof_target: 'full_vm', invalid: [] });
  });
  it('reads markdown lines but not those inside a code fence', () => {
    expect(readProofMeta('a\nneeds_model_call: no\nproof_target: container\n')).toMatchObject({ needs_model_call: false, proof_target: 'container' });
    expect(readProofMeta('```\nneeds_model_call: yes\n```\n')).toMatchObject({ needs_model_call: null });
  });
  it('refuses lines markdown folded into one paragraph (a line needs its own paragraph)', () => {
    const doc = markdownToAdf('needs_model_call: yes\nproof_target: microvm');
    expect(readProofMeta(doc)).toEqual({
      needs_model_call: null, proof_target: 'sandbox', invalid: ['needs_model_call: yes proof_target: microvm'],
    });
  });
  it('flags a bad value and falls back to the default instead of passing it through', () => {
    const m = readProofMeta('needs_model_call: maybe\nproof_target: moon\n');
    expect(m.needs_model_call).toBeNull();
    expect(m.proof_target).toBe('sandbox');
    expect(m.invalid).toEqual(['needs_model_call: maybe', 'proof_target: moon']);
  });
  it('flags a repeated line', () => {
    expect(readProofMeta('proof_target: container\nproof_target: microvm\n').invalid).toEqual(['proof_target repeated']);
  });
});

describe('namesProofTarget', () => {
  it('tells an explicit sandbox line from the sandbox default', () => {
    expect(namesProofTarget(markdownToAdf('Body\n\nproof_target: sandbox'))).toBe(true);
    expect(namesProofTarget(markdownToAdf('Body\n\nneeds_model_call: no'))).toBe(false);
    expect(namesProofTarget(null)).toBe(false);
  });
});

describe('applyCreateProofMeta', () => {
  it('writes no needs_model_call line when only --proof-target is given', () => {
    expect(readProofMeta(applyCreateProofMeta(markdownToAdf('Body'), { proofTarget: 'container' })))
      .toEqual({ needs_model_call: null, proof_target: 'container', invalid: [] });
  });
  it('writes an explicit sandbox line when only --needs-model-call is given', () => {
    expect(namesProofTarget(applyCreateProofMeta(markdownToAdf('Body'), { needsModelCall: false }))).toBe(true);
  });
});

describe('upsertProofMeta', () => {
  const texts = (doc: unknown) => ((doc as { content: Array<{ content?: Array<{ text?: string }> }> }).content)
    .map((n) => n.content?.map((c) => c.text).join('') ?? '');

  it('appends both lines to a body that has none', () => {
    const out = applyCreateProofMeta(markdownToAdf('Body'), { needsModelCall: false });
    expect(texts(out)).toEqual(['Body', 'needs_model_call: no', 'proof_target: sandbox']);
  });
  it('builds a body from nothing', () => {
    const out = applyCreateProofMeta(undefined, { proofTarget: 'container' });
    expect(out).toMatchObject({ type: 'doc', version: 1 });
    expect(texts(out)).toEqual(['proof_target: container']);
  });
  it('replaces an existing line in place and keeps the other one', () => {
    const base = applyCreateProofMeta(markdownToAdf('Body'), { needsModelCall: true, proofTarget: 'container' });
    const out = upsertProofMeta(base, { proofTarget: 'microvm' });
    expect(texts(out)).toEqual(['Body', 'needs_model_call: yes', 'proof_target: microvm']);
  });
  it('does not mutate its input', () => {
    const base = markdownToAdf('Body');
    const before = JSON.stringify(base);
    upsertProofMeta(base, { needsModelCall: true });
    expect(JSON.stringify(base)).toBe(before);
  });
  it('refuses a proof line that shares a paragraph with other text', () => {
    const doc = { type: 'doc', version: 1, content: [{ type: 'paragraph', content: [
      { type: 'text', text: 'intro' }, { type: 'hardBreak' }, { type: 'text', text: 'proof_target: container' }] }] };
    expect(() => upsertProofMeta(doc, { proofTarget: 'microvm' })).toThrow(/own paragraph/);
  });
  it('refuses a repeated line', () => {
    const doc = markdownToAdf('proof_target: container\n\nproof_target: microvm');
    expect(() => upsertProofMeta(doc, { proofTarget: 'full_vm' })).toThrow(/repeats proof_target/);
  });
});
