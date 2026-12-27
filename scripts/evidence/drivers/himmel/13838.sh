#!/usr/bin/env bash
# evidence: The status server answers only once its start-up read is complete: until then it says why, and after it, it answers as usual (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/lib/resolve-secrets.mjs::  if (status !== 0 && status !== 1) onFail?.(status);
# not-shown: the page itself, and a real system store, which is never used here: a stand-in that hangs takes its place (https://bun.sh)
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f "scripts/config-ui/server.ts" ] || fail "no server at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"

. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/user/Library/Keychains" "$w/root" "$w/bin" || fail "cannot make the scratch folders"
for c in busctl secret-tool security; do
  printf '#!/usr/bin/env bash\nexec sleep 30\n' > "$w/bin/$c" || fail "cannot write the stand-in store"
  chmod +x "$w/bin/$c" || fail "cannot write the stand-in store"
done
: > "$w/user/Library/Keychains/login.keychain-db" || fail "cannot write the stand-in store"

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
async function silent() {
  const env = { ...process.env, HOME: join(w, "user"), PATH: `${join(w, "bin")}:${process.env.PATH}`, NODE_ENV: "", KSTUB_STORE: join(w, "store"),
    DBUS_SESSION_BUS_ADDRESS: `unix:path=${join(w, "no-bus")}`, HIMMEL_SECRETS_KEYRING: "", CONFIG_UI_IDLE_MS: "60000" };
  const s = startServer({ port: 0, token, env, root: join(w, "root"), onIdle: () => {} });
  const end = Date.now() + 15_000;
  let status = 0, why = false;
  do {
    const r = await fetch(`http://127.0.0.1:${s.port}/api/projects`, { headers: { "X-Himmel-Token": token } });
    status = r.status;
    why = (await r.text()).includes("read failed");
    if (status !== 503 || why) break;
    await new Promise((f) => setTimeout(f, 200));
  } while (Date.now() < end);
  s.stop();
  console.log(`store does not answer: ${status}${why ? " with the reason" : ""}`);
}
await silent();
process.exit(0);
PROBE

said="$(timeout 60 bun "$w/probe.ts" "$w" 2>/dev/null)"; rc=$?
echo "$said"
[ "$rc" -eq 0 ] || fail "the probe ended with exit $rc"
case "$said" in *"read not complete: 503 with the reason"*) ;; *) fail "it answers before the read is complete" ;; esac
case "$said" in *"read complete: 200"*) ;; *) fail "it does not answer after the read" ;; esac
case "$said" in *"store does not answer: 503 with the reason"*) ;; *) fail "a key store that does not answer in time does not count as unread" ;; esac
echo "EVIDENCE-CLAIM holds"
