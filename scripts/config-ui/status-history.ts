// The merged pull requests of each ticket, read from the local origin/main.
import type { MergedPr } from "./status-types";

export function createHistory(_repo: string, _project: string): { read(): Promise<{ of: Map<string, MergedPr[]>; fetchedAt: string | null } | null> } {
  return { read: async () => null };
}
