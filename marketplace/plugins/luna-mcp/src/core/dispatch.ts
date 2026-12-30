import type { AuditInput } from "../audit.js";
import { canWrite, WRITABLE_COLLECTION, type Principal } from "../auth.js";
import { PURPOSE, WRITE_PURPOSE } from "../egress.js";
import { findOperation, OpError, type Access } from "./operations.js";
import { WRITE_OPERATIONS, type WriteDeps } from "./write-ops.js";

export type DispatchDeps = WriteDeps;

export interface DispatchResult {
  status: number;
  body: { ok: true; result: unknown } | { ok: false; error: { code: string; message: string; issues?: { path: string; message: string }[] } };
}

const SAFE_TOOL = /^[a-z_]{1,32}$/;

export const fail = (status: number, code: string, message: string, issues?: { path: string; message: string }[], extra: Record<string, unknown> = {}): DispatchResult => ({
  status,
  body: { ok: false, error: { code, message, ...(issues ? { issues } : {}), ...extra } },
});

export async function dispatch(
  deps: DispatchDeps,
  principal: Principal,
  opName: string,
  rawArgs: unknown,
  reqId: string,
  signal?: AbortSignal,
): Promise<DispatchResult> {
  const op = findOperation(opName) ?? WRITE_OPERATIONS.find((o) => o.name === opName);
  const entry = (tool: string, access: Partial<Access>, verdict: "allow" | "deny", reason: string | null): AuditInput => ({
    reqId,
    principal: principal.principal,
    keyId: principal.keyId,
    role: principal.roles.join(","),
    collection: access.collection ?? null,
    corpus: access.corpus ?? null,
    provider: principal.provider,
    purpose: op?.grant === "write" ? WRITE_PURPOSE : PURPOSE,
    path: access.path ?? null,
    tool,
    verdict,
    reason,
  });
  const denied = async (tool: string, status: number, code: string, message: string, access: Partial<Access>, reason: string, issues?: { path: string; message: string }[], extra?: Record<string, unknown>): Promise<DispatchResult> => {
    try {
      await deps.audit.write(entry(tool, access, "deny", reason));
    } catch {
      process.stderr.write("luna-mcp: audit write failed for a denied call\n");
    }
    return fail(status, code, message, issues, extra);
  };

  if (!op) return denied(SAFE_TOOL.test(opName) ? opName : "invalid", 404, "unknown_operation", "unknown operation", {}, "unknown-operation");
  if (!principal.roles.includes("reader")) return denied(op.name, 403, "role_required", "the reader role is required", {}, "role-required");
  if (op.grant === "write" && !canWrite(principal, WRITABLE_COLLECTION)) {
    return denied(op.name, 403, "write_forbidden", "this key may not write", {}, "write-not-granted");
  }
  const parsed = op.input.safeParse(rawArgs ?? {});
  if (!parsed.success) {
    const issues = parsed.error.issues.map((i) => ({ path: i.path.join("."), message: i.message }));
    return denied(op.name, 400, "invalid_arguments", "arguments rejected", {}, "invalid-arguments", issues);
  }
  let outcome;
  try {
    outcome = await op.run(deps, principal, parsed.data, signal, reqId);
  } catch (e) {
    if (e instanceof OpError) return denied(op.name, e.status, e.code, e.message, e.access, e.access.reason ?? e.code, undefined, e.extra);
    process.stderr.write(`luna-mcp: ${op.name} failed: ${e instanceof Error ? e.name : "error"}\n`);
    return denied(op.name, 500, "internal_error", "internal error", {}, "internal");
  }
  try {
    for (const access of outcome.accesses) {
      await deps.audit.write(entry(op.name, access, access.verdict, access.reason));
    }
  } catch {
    process.stderr.write("luna-mcp: audit write failed, result withheld\n");
    return fail(503, "audit_unavailable", "the audit log is unavailable");
  }
  return { status: 200, body: { ok: true, result: outcome.data } };
}
