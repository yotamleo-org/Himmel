#!/usr/bin/env bash
# evidence: The status server answers only once its start-up read is complete: until then it says why, and after it, it answers as usual (https://github.com/yotamleo-org/Himmel).
# verify: fix
# tools: bun
# mutate: scripts/lib/resolve-secrets.mjs::  if (status !== 0 && status !== 1) onFail?.(status);
# not-shown: the page itself, and a real system store, which stays switched off here (https://bun.sh)
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f "scripts/config-ui/server.ts" ] || fail "no server at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"

. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/user" "$w/root" || fail "cannot make the scratch folders"

cat > "$w/probe.ts" <<'PROBE' || fail "cannot write the probe"
import { join } from "node:path";
const w = process.argv[2];
const { startServer } = await import(join(process.cwd(), "scripts/config-ui/server.ts"));
const token = "t".repeat(64);
async function ask(limit: string) {
  const env = { ...process.env, HOME: join(w, "user"), HIMMEL_SECRETS_TIMEOUT_MS: limit, CONFIG_UI_IDLE_MS: "60000" };
  const s = startServer({ port: 0, token, env, root: join(w, "root"), onIdle: () => {} });
  const r = await fetch(`http://127.0.0.1:${s.port}/api/projects`, { headers: { "X-Himmel-Token": token } });
  const text = await r.text();
  s.stop();
  return { status: r.status, why: text.includes("read failed") };
}
const early = await ask("1");
console.log(`read not complete: ${early.status}${early.why ? " with the reason" : ""}`);
const late = await ask("10000");
console.log(`read complete: ${late.status}`);
process.exit(0);
PROBE

said="$(timeout 60 bun "$w/probe.ts" "$w" 2>/dev/null)"; rc=$?
echo "$said"
[ "$rc" -eq 0 ] || fail "the probe ended with exit $rc"
case "$said" in *"read not complete: 503 with the reason"*) ;; *) fail "it answers before the read is complete" ;; esac
case "$said" in *"read complete: 200"*) ;; *) fail "it does not answer after the read" ;; esac
echo "EVIDENCE-CLAIM holds"
