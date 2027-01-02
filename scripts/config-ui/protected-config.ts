// POST /api/config/protected: one protected setting of ~/.himmel/config.json, after the page's password.
import { isDeepStrictEqual } from "node:util";
import { check as operatorCheck } from "../himmelctl/lib/operator-gate.js";
import { dig, dropLeaf, inspectFull, isProtectedPath, preview, sections, setLeaf, update } from "../himmelctl/lib/luna-config.js";

type Row = { path: string; value: unknown; protected?: boolean };
type Section = { path: string; explanation: string; confirm?: boolean };
type Result = { status: number; body: Record<string, unknown> };
const refused = (status: number, error: string, more: Record<string, unknown> = {}): Result => ({ status, body: { error, ...more } });

export async function writeProtected(b: Record<string, unknown>, list: () => Promise<Row[]>): Promise<Result> {
  const path = b.path;
  if (typeof path !== "string" || b.value === undefined || b.seen === undefined) return refused(400, "path, value and seen are needed");
  const gate = operatorCheck({ requireTty: false });
  if (!gate.ok) return refused(403, `a protected setting is operator-only: ${gate.reasons.join("; ")}`);
  const keys = path.split(".");
  const shown = async () => (await list()).find((r) => r.path === path && r.protected && isProtectedPath(path));
  try {
    const before = dig(inspectFull().raw, keys);
    const row = await shown();
    if (!row) return refused(422, `${path} is not a protected setting`);
    const changed = () => refused(409, `${path} was changed since this page showed it`, { old: row.value });
    if (!isDeepStrictEqual(row.value, b.seen)) return changed();
    let moved = false;
    const change = (doc: Record<string, unknown>) => {
      if (!isDeepStrictEqual(dig(doc, keys), before)) { moved = true; return; }
      if (b.value === null) dropLeaf(doc, keys); else setLeaf(doc, keys, b.value);
    };
    if (b.value !== null && b.confirmed !== true) {
      const touched: string[] = preview(change).changed;
      const confirm = (sections() as Section[]).filter((s) => s.confirm && touched.some((t) => t === s.path || t.startsWith(`${s.path}.`))).map(({ path: p, explanation }) => ({ path: p, explanation }));
      if (confirm.length > 0) return refused(428, `${path} is saved only after your yes`, { confirm });
    }
    const result = update(change, { reason: "config-ui protected setting" });
    if (moved) return refused(409, `${path} was changed since this page showed it`, { old: (await shown())?.value ?? null });
    const warning = result.audited ? {} : { warning: "saved, but the change could not be written to the change log" };
    return { status: 200, body: { path, old: row.value, new: b.value ?? (await shown())?.value ?? null, ...warning } };
  } catch (e) {
    const { code, message } = e as Error & { code?: string };
    return refused(code === "EINVALID_CONFIG" ? 422 : code === "EOPERATOR" ? 403 : 500, message);
  }
}
