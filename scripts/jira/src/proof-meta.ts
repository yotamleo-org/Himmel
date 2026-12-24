/**
 * Proof metadata a ticket body carries: whether proving the
 * ticket needs a model call, and where the proof runs. Both live as two
 * canonical one-line paragraphs in the description:
 *
 *   needs_model_call: yes|no
 *   proof_target: sandbox|container|microvm|full_vm
 *
 * The value sets match scripts/state (needs_model_call boolean, proof_target
 * enum defaulting to sandbox). Everything here is pure: no network, no files,
 * no runtime import, so a Check 25 driver can load it under type stripping.
 */
export const PROOF_TARGETS = ['sandbox', 'container', 'microvm', 'full_vm'] as const;
export type ProofTarget = (typeof PROOF_TARGETS)[number];
export const DEFAULT_PROOF_TARGET: ProofTarget = 'sandbox';

export interface ProofMetaInput {
  needsModelCall?: boolean;
  proofTarget?: ProofTarget;
}

export interface ProofMeta {
  /** null when the body carries no needs_model_call line. */
  needs_model_call: boolean | null;
  proof_target: ProofTarget;
  /** Lines present but unusable (bad value or repeated); empty when the body is clean. */
  invalid: string[];
}

/** Parse --needs-model-call: only yes or no; anything else is refused. */
export function parseNeedsModelCall(v: string): boolean {
  if (v === 'yes') return true;
  if (v === 'no') return false;
  throw new Error(`--needs-model-call must be yes or no (got "${v}")`);
}

/** Parse --proof-target: one of the four targets; anything else is refused. */
export function parseProofTarget(v: string): ProofTarget {
  if ((PROOF_TARGETS as readonly string[]).includes(v)) return v as ProofTarget;
  throw new Error(`--proof-target must be one of ${PROOF_TARGETS.join(', ')} (got "${v}")`);
}

const LINE = /^(needs_model_call|proof_target):[ \t]*(.*?)[ \t]*$/;

interface Node { type?: string; text?: string; content?: Node[] }

function paragraphText(n: Node): string {
  return (n.content ?? []).map((c) => (c.type === 'hardBreak' ? '\n' : c.text ?? paragraphText(c))).join('');
}

/** Every line of every top-level paragraph; code blocks and lists are not read. */
function adfLines(doc: unknown): string[] {
  const nodes = (doc as Node | null | undefined)?.content ?? [];
  return nodes.filter((n) => n.type === 'paragraph').flatMap((n) => paragraphText(n).split('\n').map((l) => l.trim()));
}

function mdLines(md: string): string[] {
  let fenced = false;
  const out: string[] = [];
  for (const raw of md.split('\n')) {
    if (/^\s{0,3}(```|~~~)/.test(raw)) { fenced = !fenced; continue; }
    if (!fenced) out.push(raw.trim());
  }
  return out;
}

const bodyLines = (body: unknown): string[] => (typeof body === 'string' ? mdLines(body) : adfLines(body));

/** Whether the body has a proof_target line of its own, as opposed to reading as the sandbox default. */
export function namesProofTarget(body: unknown): boolean {
  return bodyLines(body).some((l) => LINE.exec(l)?.[1] === 'proof_target');
}

/** Read the two lines from ADF or markdown text. A missing proof_target reads as sandbox. */
export function readProofMeta(body: unknown): ProofMeta {
  const lines = bodyLines(body);
  const meta: ProofMeta = { needs_model_call: null, proof_target: DEFAULT_PROOF_TARGET, invalid: [] };
  let seenNeeds = false;
  let seenTarget = false;
  for (const l of lines) {
    const m = LINE.exec(l);
    if (!m) continue;
    const [, name, value] = m;
    if (name === 'needs_model_call') {
      if (seenNeeds) meta.invalid.push('needs_model_call repeated');
      else if (value === 'yes' || value === 'no') meta.needs_model_call = value === 'yes';
      else meta.invalid.push(`needs_model_call: ${value}`);
      seenNeeds = true;
    } else {
      if (seenTarget) meta.invalid.push('proof_target repeated');
      else if ((PROOF_TARGETS as readonly string[]).includes(value!)) meta.proof_target = value as ProofTarget;
      else meta.invalid.push(`proof_target: ${value}`);
      seenTarget = true;
    }
  }
  return meta;
}

const paragraph = (text: string): Node => ({ type: 'paragraph', content: [{ type: 'text', text }] });

/**
 * The ADF with the given lines set: an existing one-line paragraph is replaced
 * in place, a missing one is appended. A proof line sharing a paragraph with
 * other text, or repeated, is refused rather than guessed at. A value not
 * given keeps the line the body already has.
 */
export function upsertProofMeta(doc: unknown, m: ProofMetaInput): unknown {
  const src = (doc as (Node & { version?: number }) | null | undefined) ?? { type: 'doc', version: 1, content: [] };
  const content = [...(src.content ?? [])];
  const want: Record<string, string> = {};
  if (m.needsModelCall !== undefined) want['needs_model_call'] = `needs_model_call: ${m.needsModelCall ? 'yes' : 'no'}`;
  if (m.proofTarget !== undefined) want['proof_target'] = `proof_target: ${m.proofTarget}`;
  const done = new Set<string>();
  for (const [i, n] of content.entries()) {
    if (n.type !== 'paragraph') continue;
    const lines = paragraphText(n).split('\n').map((l) => l.trim());
    const hit = lines.map((l) => LINE.exec(l)).find((x) => x !== null);
    if (!hit) continue;
    if (lines.length !== 1) {
      throw new Error('jira: a needs_model_call or proof_target line shares a paragraph with other text; give each its own paragraph and retry');
    }
    const name = hit[1]!;
    if (done.has(name)) throw new Error(`jira: the description repeats ${name}; keep one line and retry`);
    done.add(name);
    if (want[name] !== undefined) content[i] = paragraph(want[name]!);
  }
  for (const name of ['needs_model_call', 'proof_target']) {
    if (want[name] !== undefined && !done.has(name)) content.push(paragraph(want[name]!));
  }
  return { ...src, type: src.type ?? 'doc', content };
}

/**
 * For create: proof_target is written whenever either flag is given, defaulting
 * to sandbox; needs_model_call only when --needs-model-call names it, since it
 * has no default.
 */
export function applyCreateProofMeta(doc: unknown, m: ProofMetaInput): unknown {
  return upsertProofMeta(doc, { needsModelCall: m.needsModelCall, proofTarget: m.proofTarget ?? DEFAULT_PROOF_TARGET });
}
