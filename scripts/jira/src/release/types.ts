// Record shapes of the release engine (design §3, §5). Every row on disk is
// signed (mac) and every *.jsonl row also carries prev, the sha256 of the
// previous raw line.

export type OpKind = 'add' | 'remove' | 'move' | 'keep' | 'discharge' | 'none';
export type Phase = 'intent' | 'applied' | 'receipted' | 'void';
export type Verb = 'INTAKE' | 'REVERSION' | 'DISCHARGE';
export type PlacementClass = 'current' | 'next' | 'backlog';

export interface Op {
  kind: OpKind;
  from_v: string | null;
  to_v: string | null;
}

export interface Declaration {
  project: string;
  release: string;
  versions: string[];
  current: string;
  mode: 'observe' | 'live';
  decision: string;
  ts: string;
}

export interface Baseline {
  release: string;
  version: string;
  gen: number;
  keys: string[];
  decision: string;
  ts: string;
}

export interface Authority {
  kind: 'rm' | 'operator' | 'import';
  ref: string | null;
  blocks?: string[];
  delivered?: string;
}

export interface RulingRow {
  id: string;
  epoch: number;
  req: string;
  ts: string;
  verb: Verb;
  key: string;
  op: Op;
  outcome: string;
  class: PlacementClass;
  sector: string;
  ground: string;
  reason: string;
  supersedes: string[];
  authority: Authority;
  phase: Phase;
  readback?: string;
  comment_id?: string;
  prev?: string;
  mac?: string;
}

export type OperatorKind = 'declare' | 'freeze' | 'decision' | 'words' | 'takeover' | 'emergency' | 'blocker-pull' | 'delivered-follows-merge' | 'spec' | 'spec-review' | 'core-bypass' | 'core-snapshot' | 'out-of-version' | 'spec-signer' | 'repin' | 'repin-review' | 'allowance' | 'allowance-top-up';

export type { CappedFoldProof, CappedLedgerProof } from './pinned.js';
import type { CappedFoldProof, CappedLedgerProof } from './pinned.js';

export interface GoProof {
  answer: 'move-out';
  update: number;
  message_id: number;
  ts: string;
  asked: string;
  code: string;
  request_sha256: string;
}

export interface OperatorRow {
  go?: GoProof;
  line?: { update: number; message_id: number; ts: string; reply_to?: string };
  id: string;
  kind: OperatorKind;
  ts: string;
  decision: string | null;
  keys?: string[];
  op?: string;
  from_v?: string | null;
  to_v?: string | null;
  verbatim?: string;
  decision_file?: string;
  decision_sha256?: string;
  words?: 1;
  repins?: string;
  old_sha256?: string;
  live_sha256?: string;
  repin_class?: string;
  reason?: string;
  review?: 'chief';
  reviews?: string;
  reviewed_by?: 'chief';
  note?: string;
  file?: string;
  sha?: string;
  epoch?: number;
  doc?: string;
  spec_path?: string;
  spec_sha256?: string;
  plan_path?: string | null;
  plan_sha256?: string | null;
  source_root?: string;
  source_head?: string;
  reviewed_sha256?: string;
  verdicts?: Array<{ path: string; sha256: string }>;
  supersedes?: string | null;
  residuals?: number;
  version?: string;
  usd?: string;
  proofs?: string[];
  proof?: string;
  capped_carry?: CappedFoldProof | CappedLedgerProof;
  /**
   * kind 'spec-signer': who signs (a record with keys marks or lifts them, one without sets the station default);
   * kind 'spec': the operator signed this row for operator_keys.
   */
  signer?: 'chief' | 'operator';
  signer_policy?: 'chief-default' | 'explicit-only' | 'always-operator' | 'invalid';
  operator_keys?: string[];
  waiveSpec?: true;
  prev?: string;
  mac?: string;
}

export interface OutOfVersionRow extends OperatorRow {
  kind: 'out-of-version';
  keys: string[];
  version: string;
  reason: string;
}

export interface RequestRow {
  req: string;
  ts: string;
  from: string;
  verb: Verb;
  key: string;
  from_v: string | null;
  to_v: string | null;
  why: string;
  evidence: unknown;
  state: string;
  reason?: string;
  prev?: string;
  mac?: string;
}

export type EventKind = 'ruled' | 'fold' | 'reopen' | 'out-of-band' | 'emergency' | 'ack' | 'reviewed';

export interface EventRow {
  ts: string;
  kind: EventKind;
  key: string;
  from: string | null;
  to: string | null;
  ruling?: string;
  through?: string;
  reason?: string;
  pr?: number;
  sha?: string;
  readback?: 'ok' | 'mismatch';
  prev?: string;
  mac?: string;
}

export interface Lease {
  release: string;
  epoch: number;
  owner_session: string | null;
  owner_doc: string | null;
  acquired: string | null;
  released: boolean;
  prev_epoch: number | null;
  mac?: string;
}

export interface IssueSnap {
  key: string;
  status: string;
  statusCategory?: string | null;
  type: string;
  priority: string;
  fixVersions: string[];
  resolution: string | null;
  sector?: string | null;
  blockedBy?: string[];
  parent?: string | null;
  labels?: string[];
  resolved?: string | null;
}

/** Order of two record times as times: below 0 when a is earlier. A time without milliseconds is the start of its second. */
export const byTime = (a: string, b: string): number => Date.parse(a) - Date.parse(b);
