#!/usr/bin/env bash
# evidence: a project registered under a 40-character name is listed whole by GET /api/projects and its feed link answers with its feed, while a secret in that project's broken detail is masked, and a secret echoed into the Setup page's forge error is masked too
# not-shown: the picker in a browser, a value held outside the environment (the one here is an environment value), and Linux
# tools: bun
set -u
umask 077
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-8922.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

cat > "$w/check.ts" <<'TS'
import { mkdirSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const root = process.argv[2];
const home = join(root, "home"), handovers = join(root, "handovers"), project = join(root, "project");
for (const d of [home, handovers, project]) mkdirSync(d, { recursive: true });

const load = (p: string) => import(pathToFileURL(resolve(p)).href);
const { startServer } = await load("scripts/config-ui/server.ts");
const { saveFeed } = await load("scripts/config-ui/projects.ts");

const long = "qrstuv7x".repeat(5);
const secret = "kr-only-" + "q7x2".repeat(2);
const checkout = join(root, long);
mkdirSync(checkout, { recursive: true });
mkdirSync(join(home, ".claude", "himmel"), { recursive: true });
writeFileSync(join(home, ".claude", "himmel", "state.json"), JSON.stringify({ targets: {}, given: { [checkout]: {}, [project]: {} } }));
const env = { PATH: process.env.PATH, HOME: home, HANDOVER_DIR: handovers, FIRECRAWL_API_KEY: secret, FORGE: secret,
  ...Object.fromEntries(Object.entries(process.env).filter(([k]) => k.startsWith("HIMMEL_SECRETS_"))), CONFIG_UI_IDLE_MS: "60000", CONFIG_UI_HIMMELCTL: resolve("scripts/config-ui/tests/stub-himmelctl.js") };
const feed = { rows: [{ id: "longbad", source: "doctor", health: "fail", scope: "project", installed: { detail: `token ${secret}` }, fix: { by: "operator", remedy: `run ${secret}` } }] };
saveFeed(env, long, JSON.stringify(feed), checkout);

const token = "e".repeat(64);
const s = startServer({ onIdle: () => {}, port: 0, token, root, projectRoot: project, env });
const get = (path: string) => fetch(`http://127.0.0.1:${s.port}${path}`, { headers: { "X-Himmel-Token": token } });

const problems: string[] = [];
console.log(`registered project name: ${long.length} characters`);
const listText = await (await get("/api/projects")).text();
const entry = (JSON.parse(listText).projects as { name: string; checkedAt: string | null; broken: { id: string }[] }[]).find((p) => p.name === long);
console.log(`picker lists the name whole: ${entry !== undefined}`);
if (!entry) problems.push("the 40-character name is not listed whole");
else {
  console.log(`its health link is checked: ${entry.checkedAt !== null}, broken rows: ${entry.broken.map((r) => r.id).join(",")}`);
  if (entry.checkedAt === null || entry.broken.length !== 1) problems.push("the project reads as not checked");
}
console.log(`the picker body holds the secret: ${listText.includes(secret)}`);
if (listText.includes(secret)) problems.push("the secret reaches /api/projects");

const feedRes = await get("/api/feed?project=" + encodeURIComponent(long));
const feedText = await feedRes.text();
console.log(`feed link: ${feedRes.status}, holds the secret: ${feedText.includes(secret)}`);
if (feedRes.status !== 200 || !feedText.includes("longbad")) problems.push(`the feed link answered ${feedRes.status}`);

const setupText = await (await get("/api/setup")).text();
const forge = JSON.parse(setupText).choices.forge.error as string | null;
console.log(`setup forge error present: ${forge !== null}, holds the secret: ${setupText.includes(secret)}`);
if (!forge || !forge.includes("invalid FORGE=")) problems.push("the forge error did not carry the invalid value text");
if (setupText.includes(secret)) problems.push("the secret reaches /api/setup");

s.stop();
if (problems.length) { console.log(`PROBLEMS: ${problems.join("; ")}`); process.exit(1); }
process.exit(0);
TS

out="$(bun "$w/check.ts" "$w" 2>&1)"
rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || fail "$(printf '%s\n' "$out" | grep '^PROBLEMS:' | head -1 | cut -c1-300 || true)${out:+ (exit $rc)}"
echo "EVIDENCE-CLAIM holds"
exit 0
