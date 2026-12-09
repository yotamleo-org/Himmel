// scripts/ci-orchestrator/src/quota.ts
// Private-minute headroom predicate (B1): a PURE test over GitHub billing-API usage fetched by an INJECTED fetchUsage().
// It does NOT read quota-gauge.jsonl (LLM-provider quota only, no GHA-minutes signal); do NOT shim CI spend into it via lane:"claude".
export type MinutesUsage = { includedMinutesUsed: number; includedMinutes: number };

export const HEADROOM_TARGET = 0.7;

export function hasPrivateHeadroom(usage: MinutesUsage): boolean {
  if (!(usage.includedMinutes > 0)) return false;
  return usage.includedMinutesUsed / usage.includedMinutes < HEADROOM_TARGET;
}

export type BillingActionsResponse = { total_minutes_used: number; included_minutes: number };

export async function getUsage(fetchRaw: () => Promise<BillingActionsResponse>): Promise<MinutesUsage> {
  const r = await fetchRaw();
  return { includedMinutesUsed: r.total_minutes_used, includedMinutes: r.included_minutes };
}
