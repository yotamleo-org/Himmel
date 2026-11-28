import { BitbucketHttpError } from '../client.js';

export interface ExitResult {
  code: number;
  message: string;
}

export type StatusExitMap = Partial<Record<number, number>>;

export function exitFor(err: unknown, verb: string, special: StatusExitMap = {}): ExitResult {
  const message = err instanceof Error ? err.message : String(err);
  if (err instanceof BitbucketHttpError) {
    const code = special[err.status];
    if (code !== undefined) return { code, message };
  }
  return { code: 1, message: `bitbucket: ${verb} failed: ${message}` };
}
