#!/usr/bin/env bash
# evidence: The live view stops sending and says so when the key list cannot be read again, while the other pages keep answering (https://github.com/yotamleo-org/Himmel).
# verify: fix
# tools: bun
# mutate: scripts/config-ui/server.ts::      if (path.startsWith("/api/agui/") && !(await awaitList())) return json({ error: NOT_CURRENT }, 503);
# not-shown: an already open stream and a slow read, which the tests cover; a real system store; the outside reader is a stand-in (https://bun.sh)
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f "scripts/config-ui/server.ts" ] || fail "no server at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"

. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/user/.claude/projects/demo" "$w/root" || fail "cannot make the scratch folders"
cp scripts/config-ui/tests/fixtures/agui/happy-path.jsonl "$w/user/.claude/projects/demo/00000000-0000-4000-8000-000000000001.jsonl" || fail "cannot copy the run"

cat > "$w/reader" <<'READER' || fail "cannot write the stand-in"
#!/usr/bin/env bash
[ -e "$READER_BROKEN" ] && exit 1
printf stand-in-value
READER
chmod +x "$w/reader" || fail "cannot mark the stand-in"
export OP_BIN="$w/reader"
export READER_BROKEN="$w/broken"
export HIMMEL_SECRETS_OP="on"
export BITBUCKET_EMAIL="op://made/up/item"

cat > "$w/probe.ts" <<'PROBE' || fail "cannot write the probe"
import { writeFileSync } from "node:fs";
import { join } from "node:path";
const w = process.argv[2];
const { startServer } = await import(join(process.cwd(), "scripts/config-ui/server.ts"));
const token = "t".repeat(64);
let later = 0;
const env = { ...process.env, HOME: join(w, "user"), CONFIG_UI_IDLE_MS: "60000" };
const s = startServer({ port: 0, token, env, root: join(w, "root"), onIdle: () => {}, now: () => Date.now() + later, aguiIdleMs: 100 });
async function ask(path: string) {
  const r = await fetch(`http://127.0.0.1:${s.port}${path}`, { headers: { "X-Himmel-Token": token } });
  await r.text();
  return r.status;
}
const view = "/api/agui/00000000-0000-4000-8000-000000000001";
console.log(`live view, list read: ${await ask(view)}`);
writeFileSync(join(w, "broken"), "");
later = 10_000;
console.log(`live view, later read failed: ${await ask(view)}`);
console.log(`other page, later read failed: ${await ask("/api/projects")}`);
s.stop();
process.exit(0);
PROBE

. scripts/lib/timeout-bin.sh || fail "no scripts/lib/timeout-bin.sh"
said="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 60} bun "$w/probe.ts" "$w" 2>/dev/null)"; rc=$?
echo "$said"
[ "$rc" -eq 0 ] || fail "the probe ended with exit $rc"
case "$said" in *"live view, list read: 200"*) ;; *) fail "the live view does not answer when the list is read" ;; esac
case "$said" in *"live view, later read failed: 503"*) ;; *) fail "the live view sends with a list it could not read again" ;; esac
case "$said" in *"other page, later read failed: 200"*) ;; *) fail "the other pages stopped answering" ;; esac
echo "EVIDENCE-CLAIM holds"
