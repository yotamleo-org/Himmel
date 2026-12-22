// The step of a ticket, the kind of a session, the owed rule and the model of the Status page. Pure: no file, clock or network.
import type { Pr, Session, SrcId, StatusModel, StepId } from "./status-types";

export type Issue = {
  k: number; p: string; sn: string; cat: string; res: string; fv: string[]; labels: string[]; sector: string; upd: string; title: string;
  blockedBy: string[]; type: string; priority: string; parent: string | null; created: string;
};
export type StepFacts = { prs: Pr[]; sessions: Session[]; openBlockers: string[]; held: boolean };
export type OwedRow = { kind: string; actor?: string; action?: string };

export function stepOf(_issue: Issue, _facts: StepFacts): StepId {
  return "todo/ready";
}

export function sessionKind(_node: { title: string; role: string }): Session["kind"] {
  return "other";
}

export function isOwedProof(_row: OwedRow): boolean {
  return false;
}

export function buildStatus(_facts: Record<SrcId, unknown>, _version: string | null, _now: number): StatusModel {
  throw new Error("the status model is not built yet");
}
