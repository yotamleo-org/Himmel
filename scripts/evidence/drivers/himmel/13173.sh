#!/usr/bin/env bash
# evidence: a Grokbot key searches and reads salus through its own named index with an audit line per call, the shared index gets no request, a mixed or default search leaves salus out, dot-folders stay closed, a repo: salus note stays refused in luna, and every other assistant purpose on salus is still a hard deny (https://github.com/yotamleo-org/Himmel)
# verify: feature
# mutate: marketplace/plugins/luna-mcp/src/core/operations.ts::salusIndex: isolated && decision.corpora.every((c) => c === SALUS),
# tools: bun
# not-shown: the real salus vault, the qmd daemons, the HTTP and MCP layer and key minting, which the luna-mcp suite covers; zod, yaml and the MCP SDK are stand-ins because the sandbox has no node_modules, and every note is a synthetic fixture (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}" || fail "no checkout"
src="marketplace/plugins/luna-mcp/src"
[ -f "$src/core/dispatch.ts" ] || fail "$src is absent at this commit"

w="$(mktemp -d "${TMPDIR:?}/ev-13173.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

mkdir -p "$w/p/node_modules/zod" "$w/p/node_modules/yaml" "$w/p/node_modules/@modelcontextprotocol/server"
cp -R "$src" "$w/p/src" || fail "the service source could not be copied"
printf '{"type":"module"}\n' > "$w/p/package.json"
for m in zod yaml @modelcontextprotocol/server; do
    printf '{"name":"%s","version":"0.0.0","type":"module","main":"index.js"}\n' "$m" > "$w/p/node_modules/$m/package.json"
done
cat > "$w/p/node_modules/zod/index.js" <<'JS'
const chain = () => new Proxy({}, { get: (_t, k) => (k === "safeParse" ? (v) => ({ success: true, data: v }) : () => chain()) });
export const object = chain, string = chain, array = chain, number = chain, boolean = chain, literal = chain, unknown = chain;
export const record = chain, strictObject = chain, uuid = chain;
const oneOf = chain;
export { oneOf as enum };
JS
cat > "$w/p/node_modules/yaml/index.js" <<'JS'
export const parseDocument = (src) => ({
  errors: [], warnings: [],
  toJS: () => Object.fromEntries(src.split("\n").filter((l) => l.includes(":")).map((l) => [l.slice(0, l.indexOf(":")), l.slice(l.indexOf(":") + 1).trim()])),
});
export const stringify = (o) => Object.entries(o).map(([k, v]) => `${k}: ${v}\n`).join("");
JS
cat > "$w/p/node_modules/@modelcontextprotocol/server/index.js" <<'JS'
export class OAuthError extends Error {}
export const OAuthErrorCode = {};
export const requireBearerAuth = () => {}, validateHostHeader = () => {}, validateOriginHeader = () => {};
JS

mkdir -p "$w/luna/notes" "$w/salus/notes"
printf '# Fixture plain\n\nneedle\n' | tee "$w/luna/notes/plain.md" > "$w/salus/notes/plain.md"
printf -- '---\nrepo: salus\n---\n# Fixture tagged\n\nneedle\n' | tee "$w/luna/notes/tagged.md" > "$w/salus/notes/tagged.md"
for d in .git .claude .obsidian; do
    mkdir -p "$w/salus/$d"
    printf '# Fixture hidden\n' > "$w/salus/$d/x.md"
done

cat > "$w/p/check.ts" <<'TS'
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { dispatch } from "./src/core/dispatch.ts";
import { createEgress } from "./src/egress.ts";

const [base, repo] = process.argv.slice(2) as [string, string];
const guard = join(repo, "scripts", "guardrails");
const matrix = await import(pathToFileURL(join(guard, "egress-matrix-eval.mjs")).href);
const rules = matrix.loadMatrix(join(guard, "egress-matrix.json"));

const bad: string[] = [];
const check = (name: string, ok: boolean, got: unknown): void => {
  console.log(`   ${ok ? "ok  " : "FAIL"} ${name}: ${JSON.stringify(got)}`);
  if (!ok) bad.push(name);
};

const stubIndex = (hits: string[]) => {
  const requests: string[][] = [];
  return { requests, health: async () => true, search: async (q: { collections: string[] }) => { requests.push(q.collections); return hits.map((file) => ({ file })); } };
};
const TAGGED = "notes/tagged.md";
const pathsOf = (r: { body: any }): string[] => (r.body.result?.hits ?? []).map((h: { path: string }) => h.path);

function world(named: boolean) {
  const shared = stubIndex(["qmd://luna/notes/plain.md", "qmd://salus/notes/plain.md"]);
  const own = stubIndex(["qmd://salus/notes/plain.md", "qmd://salus/notes/tagged.md", "qmd://salus/.claude/x.md"]);
  const rows: { tool: string; collection: string; verdict: string; reason: string | null }[] = [];
  const deps = {
    roots: new Map([["luna", join(base, "luna")], ["salus", join(base, "salus")]]),
    egress: createEgress(repo), qmd: shared, isolated: new Map(named ? [["salus", own]] : []),
    limiter: { take: () => true }, audit: { write: async (r: (typeof rows)[number]) => void rows.push(r) },
  };
  const ask = async (allowed: string[], op: string, args: object, provider = "xai-grokbot") => {
    const principal = { principal: "fixture", keyId: "lk_fixture", provider, roles: ["reader"], allowedCollections: allowed, allowHandoversRead: false };
    const r = await dispatch(deps as never, principal as never, op, args, "req");
    return { status: r.status, body: r.body as any };
  };
  const find = (allowed: string[], collections?: string[], provider?: string) =>
    ask(allowed, "qmd_search", { searches: [{ type: "lex", query: "needle" }], limit: 10, ...(collections ? { collections } : {}) }, provider);
  return { shared, own, rows, ask, find };
}

console.log("1. the egress matrix");
const cell = (provider: string, purpose: string) => matrix.evaluate(rules, "salus", provider, purpose);
const read = cell("xai-grokbot", "luna-mcp-read");
check("salus x xai-grokbot x luna-mcp-read", read.verdict === "allow+log", read.verdict);
const open = ["xai-grokbot", "openai-chatgpt"]
  .flatMap((p) => rules.purposes.map((u: string) => `${p} x ${u}`))
  .filter((c) => c !== "xai-grokbot x luna-mcp-read" && cell(...(c.split(" x ") as [string, string])).verdict !== "deny");
check("other open xai-grokbot or openai-chatgpt cells on salus", open.length === 0, open);
const wall = rules.rules.find((r: any) => r.corpus === "salus" && r.provider === "*" && r.purpose === "*");
check("the salus wildcard is a hard deny", wall?.verdict === "deny" && wall.hard === true, [wall?.verdict, wall?.hard]);

console.log("2. salus from its own named index");
const w = world(true);
const s = await w.find(["salus"], ["salus"]);
check("a salus search returns the plain and the tagged note, no dot-folder", s.status === 200 && pathsOf(s).join() === `notes/plain.md,${TAGGED}`, [s.status, ...pathsOf(s)]);
check("requests to [the shared index, the salus index]", w.shared.requests.length === 0 && w.own.requests.length === 1, [w.shared.requests.length, w.own.requests.length]);
const doc = await w.ask(["salus"], "read_doc", { collection: "salus", path: TAGGED });
check("a repo: salus note read in salus", doc.status === 200, doc.status);
const last = w.rows.at(-1);
check("audit lines so far, and the last one", w.rows.length === 2 && last?.tool === "read_doc" && last.verdict === "allow", [w.rows.length, last?.tool, last?.verdict]);
const dots: number[] = [];
for (const d of [".git", ".claude", ".obsidian"]) dots.push((await w.ask(["salus"], "read_doc", { collection: "salus", path: `${d}/x.md` })).status);
check("dot-folders in salus", dots.join() === "403,403,403" && w.rows.at(-1)?.reason === "dot-segment", [...dots, w.rows.at(-1)?.reason]);

console.log("3. what stays closed");
const mixed = await w.find(["luna", "salus"], ["salus", "luna"]);
check("salus mixed with luna", mixed.status === 400 && w.shared.requests.length === 0 && w.own.requests.length === 1, [mixed.status, mixed.body.error?.code]);
await w.find(["luna", "salus"]);
check("what a default search asks the shared index for", JSON.stringify(w.shared.requests) === '[["luna"]]' && w.own.requests.length === 1, w.shared.requests);
const tagged = await w.ask(["luna", "salus"], "read_doc", { collection: "luna", path: TAGGED });
check("a repo: salus note read in luna", tagged.status === 404 && w.rows.at(-1)?.reason === "salus", [tagged.status, w.rows.at(-1)?.reason]);
const listed = await w.ask(["luna"], "list_collections", {});
const blind = await w.ask(["luna"], "read_doc", { collection: "salus", path: TAGGED });
const ghost = await w.ask(["luna"], "read_doc", { collection: "nonesuch", path: TAGGED });
check("a Luna key lists luna only, and salus answers like a missing collection", listed.body.result.collections.join() === "luna" && JSON.stringify(blind) === JSON.stringify(ghost), [listed.body.result.collections, blind.status, ghost.status]);
const other = await w.find(["salus"], ["salus"], "openai-chatgpt");
check("openai-chatgpt on salus", other.body.error?.code === "egress_denied" && w.own.requests.length === 1, [other.status, other.body.error?.code]);
const unnamed = world(false);
const inShared = [(await unnamed.find(["salus"], ["salus"])).status, (await unnamed.ask(["salus"], "read_doc", { collection: "salus", path: "notes/plain.md" })).status];
check("salus in the shared index only", inShared.join() === "403,403" && unnamed.shared.requests.length === 0, inShared);

console.log(`${bad.length} check(s) failed`);
process.exit(bad.length === 0 ? 0 : 1);
TS

bun "$w/p/check.ts" "$w" "$PWD" || fail "Grokbot does not get read-only salus from its own index with every other path closed"
echo "EVIDENCE-CLAIM holds"
exit 0
