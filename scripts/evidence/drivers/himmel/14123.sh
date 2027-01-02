#!/usr/bin/env bash
# evidence: The status page waits and says why when a stored reference cannot be read, and answers as usual when it can (https://github.com/yotamleo-org/Himmel).
# verify: fix
# tools: bun
# mutate: scripts/lib/resolve-secrets.mjs::  if (status !== 0 && status !== 1) onFail?.(status);
# not-shown: the page itself, a real system store and the other ways a value cannot be read; the outside reader is a stand-in (https://bun.sh)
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

cat > "$w/reader" <<'READER' || fail "cannot write the stand-in"
#!/usr/bin/env bash
[ -e "$READER_BROKEN" ] && exit 1
printf stand-in-value
READER
chmod +x "$w/reader" || fail "cannot mark the stand-in"
export OP_BIN="$w/reader"
export READER_BROKEN="$w/broken"
export HIMMEL_SECRETS_OP="on"
export CONFLUENCE_EMAIL="op://made/up/item"

cat > "$w/probe.ts" <<'PROBE' || fail "cannot write the probe"
import { writeFileSync } from "node:fs";
import { join } from "node:path";
const w = process.argv[2];
const { startServer } = await import(join(process.cwd(), "scripts/config-ui/server.ts"));
const token = "t".repeat(64);
async function ask() {
  const env = { ...process.env, HOME: join(w, "user"), CONFIG_UI_IDLE_MS: "60000" };
  const s = startServer({ port: 0, token, env, root: join(w, "root"), onIdle: () => {} });
  const r = await fetch(`http://127.0.0.1:${s.port}/api/projects`, { headers: { "X-Himmel-Token": token } });
  const text = await r.text();
  s.stop();
  return { status: r.status, why: text.includes("read failed") };
}
const whole = await ask();
console.log(`value read: ${whole.status}`);
writeFileSync(join(w, "broken"), "");
const broken = await ask();
console.log(`value not read: ${broken.status}${broken.why ? " with the reason" : ""}`);
process.exit(0);
PROBE

. scripts/lib/timeout-bin.sh || fail "no scripts/lib/timeout-bin.sh"
said="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 60} bun "$w/probe.ts" "$w" 2>/dev/null)"; rc=$?
echo "$said"
[ "$rc" -eq 0 ] || fail "the probe ended with exit $rc"
case "$said" in *"value read: 200"*) ;; *) fail "it does not answer when the value can be read" ;; esac
case "$said" in *"value not read: 503 with the reason"*) ;; *) fail "it answers with an incomplete key list" ;; esac
echo "EVIDENCE-CLAIM holds"
