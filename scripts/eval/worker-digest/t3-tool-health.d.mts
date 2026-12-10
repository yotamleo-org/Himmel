export function toolName(type: string, name: string | null, hookTool?: string | null): string | null;
export function guardOf(head: unknown): string;
export function profileOf(instance: unknown): string;
export function t3Evals(rows: unknown, skip?: Set<string>): { evals: unknown[]; threads: number; calls: number; deduped: number };
