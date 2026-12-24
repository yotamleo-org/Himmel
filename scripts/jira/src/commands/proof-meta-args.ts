import { InvalidArgumentError } from 'commander';
import { parseNeedsModelCall, parseProofTarget, type ProofTarget } from '../proof-meta.js';

/** Commander argument parsers: a refused value stops the command before any Jira call. */
export function needsModelCallArg(v: string): boolean {
  try { return parseNeedsModelCall(v); } catch (e) { throw new InvalidArgumentError((e as Error).message); }
}
export function proofTargetArg(v: string): ProofTarget {
  try { return parseProofTarget(v); } catch (e) { throw new InvalidArgumentError((e as Error).message); }
}
