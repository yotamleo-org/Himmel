// scripts/telegram/quota-gauge-alibaba.ts
// Alibaba Model Studio lane probe for the quota-gauge.
// Alibaba (qwen models, free per-model quotas) exposes per-model CONSUMED
// tokens (NOT free-remaining) via a private Prometheus HTTP API: metric
// `model_usage`, labels workspace_id/model/user_id/apikey_id/usage_type
// (usage_type ∈ total_tokens/input_tokens/output_tokens/cache_tokens), auth
// HTTP Basic base64(AccessKey:AccessKeySecret). Free-remaining is exposed
// NOWHERE, so it is DERIVED: used_pct = round(100 * consumed / grant), where
// the per-model grant is operator-configured. Never fabricated: a missing
// env/grant/response collapses to explicit invisible/null semantics
// matching the codex probe's style (quota-gauge-codex.ts).
//
// Mirrors quota-gauge-codex.ts: a best-effort PIGGYBACK probe, a rare
// piggyback on an Alibaba dispatch, 1h freshness like codex. Pure parse +
// row-build are fixture-tested here; the thin append is wired at a consumer
// touchpoint later (same deferred pattern the codex probe header documents,
// no such touchpoint on main yet). This module ships PURE: NO live HTTP in
// tests, NO new poll, NO always-on anything.
import type { QuotaGaugeRecord } from "./quota-gauge";

export type AlibabaEnv = { promUrl?: string; accessKey?: string; accessSecret?: string };

export type AlibabaGrants = Record<string, number>;

export type ModelUsage = { model: string; totalTokens: number };

export function alibabaEnv(env: Record<string, string | undefined> = process.env): AlibabaEnv {
  return {
    promUrl: env.ALIBABA_QUOTA_PROM_URL,
    accessKey: env.ALIBABA_QUOTA_AK,
    accessSecret: env.ALIBABA_QUOTA_SK,
  };
}

// cross-checked with https://www.alibabacloud.com/help/en/model-studio/new-free-quota,
export const DEFAULT_FREE_TIER_GRANT_TOKENS = 1_000_000;

export function isUnitQuotaModel(model: string): boolean {
  return /^wan/i.test(model);
}

export function parseGrantsOverride(env: Record<string, string | undefined> = process.env): AlibabaGrants {
  const raw = env.ALIBABA_QUOTA_GRANTS;
  if (!raw || !raw.trim()) return {};
  let obj: unknown;
  try { obj = JSON.parse(raw); } catch {
    console.error("quota-gauge-alibaba: ALIBABA_QUOTA_GRANTS is not valid JSON — ignoring override, using defaults");
    return {};
  }
  if (typeof obj !== "object" || obj === null || Array.isArray(obj)) {
    console.error("quota-gauge-alibaba: ALIBABA_QUOTA_GRANTS is not a JSON object — ignoring override, using defaults");
    return {};
  }
  const out: AlibabaGrants = {};
  for (const [k, v] of Object.entries(obj as Record<string, unknown>)) {
    const n = Number(v);
    if (Number.isFinite(n) && n > 0) out[k] = n;
  }
  return out;
}

export function resolveGrants(usage: ModelUsage[] | null, env: Record<string, string | undefined> = process.env): AlibabaGrants {
  const grants: AlibabaGrants = { ...parseGrantsOverride(env) };
  if (usage === null) return grants;
  for (const { model } of usage) {
    if (model in grants) continue;
    if (isUnitQuotaModel(model)) continue;
    grants[model] = DEFAULT_FREE_TIER_GRANT_TOKENS;
  }
  return grants;
}

export function parseModelUsage(json: unknown): ModelUsage[] | null {
  let obj: unknown = json;
  if (typeof obj === "string") {
    if (obj.trim() === "") return null;
    try { obj = JSON.parse(obj); } catch { return null; }
  }
  if (typeof obj !== "object" || obj === null) return null;
  const o = obj as { status?: unknown; data?: unknown };
  if (o.status !== "success") return null;
  if (typeof o.data !== "object" || o.data === null) return null;
  const result = (o.data as { result?: unknown }).result;
  if (!Array.isArray(result)) return null;

  const byModel = new Map<string, number>();
  let anyUsable = false;
  for (const item of result) {
    if (typeof item !== "object" || item === null) continue;
    const entry = item as { metric?: unknown; value?: unknown };
    if (typeof entry.metric !== "object" || entry.metric === null) continue;
    const metric = entry.metric as { model?: unknown; usage_type?: unknown };
    if (metric.usage_type !== "total_tokens") continue;
    if (typeof metric.model !== "string" || metric.model === "") continue;
    if (!Array.isArray(entry.value) || entry.value.length < 2) continue;
    const raw = entry.value[1];
    if (typeof raw !== "string" && typeof raw !== "number") continue;
    const n = Number(raw);
    if (!Number.isFinite(n)) continue;
    anyUsable = true;
    byModel.set(metric.model, (byModel.get(metric.model) ?? 0) + n);
  }
  if (!anyUsable) return null;
  const out: ModelUsage[] = [];
  for (const [model, totalTokens] of byModel) out.push({ model, totalTokens });
  return out;
}

export function buildAlibabaRows(usage: ModelUsage[] | null, grants: AlibabaGrants, nowMs: number): QuotaGaugeRecord[] {
  const ts = new Date(nowMs).toISOString();
  if (usage === null) {
    return [{ v: 1, ts, lane: "alibaba", source: "invisible", used_pct: null, window: null, reset_at: null, tier: null, glm_peak: null, note: "alibaba prometheus unreadable" }];
  }
  const rows: QuotaGaugeRecord[] = [];
  for (const { model, totalTokens } of usage) {
    const grant = grants[model];
    const grantKnown = typeof grant === "number" && Number.isFinite(grant) && grant > 0;
    const usedPct = grantKnown ? Math.round((100 * totalTokens) / grant) : null;
    const note = grantKnown
      ? `consumed=${totalTokens}/${grant}`
      : `consumed=${totalTokens} (no grant configured - used_pct unknowable)`;
    rows.push({
      v: 1, ts, lane: "alibaba", source: "alibaba-prometheus",
      used_pct: usedPct, window: null, reset_at: null,
      tier: model, glm_peak: null, note,
    });
  }
  if (rows.length === 0) {
    return [{ v: 1, ts, lane: "alibaba", source: "invisible", used_pct: null, window: null, reset_at: null, tier: null, glm_peak: null, note: "alibaba prometheus unreadable" }];
  }
  return rows;
}

export function alibabaEnvReady(env: AlibabaEnv): boolean {
  return Boolean(env.promUrl && env.promUrl.trim() && env.accessKey && env.accessSecret);
}

export async function alibabaProbeAppend(
  fetchBlob: () => Promise<unknown>,
  grants: AlibabaGrants,
  nowMs: number,
  append: (row: QuotaGaugeRecord) => void,
): Promise<void> {
  let json: unknown = null;
  try { json = await fetchBlob(); } catch { json = null; }
  const usage = json === null || json === undefined ? null : parseModelUsage(json);
  if (usage === null) console.error("quota-gauge-alibaba: prometheus response unreadable or no total_tokens series — recording an invisible alibaba row");
  for (const row of buildAlibabaRows(usage, grants, nowMs)) append(row);
}
