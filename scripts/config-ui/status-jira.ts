// The local Jira copy and the promise files, read for the Status page.
import type { Issue } from "./status-model";
import type { StatusModel } from "./status-types";

export function createMirror(_dir: string, _project: string): { read(): Promise<{ issues: Map<string, Issue>; lastSync: string | null; bad: number }> } {
  return { read: async () => ({ issues: new Map(), lastSync: null, bad: 0 }) };
}

export function readPromises(_bucket: string, _version: string): { list: StatusModel["promises"]; of: Map<string, number> } | null {
  return null;
}
