#!/usr/bin/env bash
# verify: fix
# tools: bun
# evidence: The web app's server, run by Bun (https://bun.com/docs/runtime) on a loopback port with a made-up password, is asked before and after a new password is set: what it handed out at its start is refused afterwards, by the running server too, and a sign-in with the new password works at once
# mutate: scripts/config-ui/login.ts::if (!o.createOnly) writePrivateFile
# not-shown: the page in a browser (the Playwright suite, https://playwright.dev, drives that), the operating system's own password store, and the installed service
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v bun >/dev/null || { echo "setup: no bun"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT

js="$(cat <<'JS'
import { randomBytes } from "node:crypto";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
const R = process.env.APP, w = process.env.W;
const { startServer } = await import(`${R}/server.ts`);
const { writeLogin } = await import(`${R}/login.ts`);
const { stubKeyring } = await import(`${R}/tests/keyring-stub.ts`);
const home = `${w}/home`, state = `${home}/.himmel/state`;
for (const d of [state, `${w}/root`, `${w}/project`]) mkdirSync(d, { recursive: true });
const env = { ...stubKeyring(w).env, HOME: home };
const first = randomBytes(32).toString("hex"), pw = () => randomBytes(12).toString("hex");
const file = `${state}/ui-token`, login = `${state}/ui-login`;
writeLogin(login, "me", pw(), { env });
writeFileSync(file, `${first}\n`, { mode: 0o600 });
const serve = (service) => startServer({ port: 0, token: first, tokenFromFile: service, noIdle: true, onIdle: () => {}, env: { ...env }, root: `${w}/root`, projectRoot: `${w}/project`, fleetScript: "/bin/true" });
const service = serve(true), hand = serve(false);
const ask = async (s, headers) => ((await fetch(`http://127.0.0.1:${s.port}/api/mode`, { headers })).status === 401 ? "refused" : "accepted");
const value = (v) => ({ "x-himmel-token": v });
console.log(`before a new password, the start value: ${await ask(service, value(first))}, in a window started by hand: ${await ask(hand, value(first))}`);
const next = pw();
writeLogin(login, "me", next, { env });
console.log(`after it, the old start value: ${await ask(service, value(first))}, in the window started by hand: ${await ask(hand, value(first))}`);
console.log(`after it, the value the service holds now: ${await ask(service, value(readFileSync(file, "utf8").trim()))}`);
const origin = `http://127.0.0.1:${service.port}`;
const r = await fetch(`${origin}/api/login`, { method: "POST", headers: { "content-type": "application/json", origin }, body: JSON.stringify({ user: "me", password: next }) });
console.log(`a sign-in with the new password: ${await ask(service, { cookie: (r.headers.get("set-cookie") ?? "").split(";")[0] })}`);
service.stop(); hand.stop();
process.exit(0);
JS
)"
got="$(W="$w" APP="$PWD/scripts/config-ui" bun -e "$js" 2>"$w/err")" || { cat "$w/err"; fail "the server could not be run"; }
echo "$got"
[ "$got" = "before a new password, the start value: accepted, in a window started by hand: accepted
after it, the old start value: refused, in the window started by hand: refused
after it, the value the service holds now: accepted
a sign-in with the new password: accepted" ] || fail "something from before a new password is still accepted, or the new sign-in does not work"
echo "EVIDENCE-CLAIM holds"
