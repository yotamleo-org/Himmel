// The last good read of every source, joined into the parts of GET /api/status.
import type { Ask, Closed, Note, StatusModel, TicketMore } from "./status-types";

type Env = Record<string, string | undefined>;
export type StatusReader = {
  read(version?: string): Promise<StatusModel>;
  closed(version?: string): Promise<{ tag: string; tickets: Closed[] }>;
  ticket(key: string): Promise<TicketMore | null>;
  needs(): Promise<{ notes: Note[]; asks: Ask[] }>;
  chainNotes(): unknown;
};

export function createStatusReader(_o: { env: Env; senv: () => Env; repo: string; now: () => number; redact: <T>(v: T) => T }): StatusReader {
  const pending = async (): Promise<never> => { throw new Error("the status reader is not built yet"); };
  return { read: pending, closed: pending, ticket: pending, needs: pending, chainNotes: () => null };
}
