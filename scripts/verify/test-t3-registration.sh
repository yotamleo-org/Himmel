#!/usr/bin/env bash
# Promise: t3-registration.mjs passes only when both Codex profiles register, and every broken or unavailable case fails or is BLOCKED.
set -u
if [ "$(uname -s)" != Linux ]; then
    echo "SKIP test-t3-registration: the verifier is Linux-only (/proc, bwrap)"
    exit 0
fi
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROBE="$HERE/t3-registration.mjs"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || exit 1
ROOT="$(tmpdir)" || exit 1
trap 'rm -rf "$ROOT"' EXIT
export TMPDIR="$ROOT/t"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
mkdir -p "$TMPDIR" "$ROOT/assets" "$ROOT/stub" "$ROOT/repo/scripts/codex" "$ROOT/repo/scripts/t3" "$ROOT/bin"
PASS=0
FAIL=0

cat > "$ROOT/repo/scripts/codex/codex-profiles.sh" <<'EOF'
#!/usr/bin/env bash
root="$HOME/.himmel/codex-profiles"
legacy="${0%/*}/../../fixture-legacy"
case "$1" in
    --apply)
        if [ -f "$legacy" ]; then
            for p in design creative; do [ -d "$root/$p/skills" ] || { mkdir -p "$root/$p/skills"; echo "WROTE $root/$p"; }; done
        else
            for p in design creative; do
                skill="$CODEX_HOME/skills/himmel-roles/$p/SKILL.md"
                if [ ! -f "$skill" ]; then
                    mkdir -p "$(dirname "$skill")"
                    printf '# %s\n' "$p" > "$skill"
                    printf '\n[[skills.config]]\npath = "%s"\nenabled = false\n' "$skill" >> "$CODEX_HOME/config.toml"
                    echo "WROTE $skill"
                fi
            done
        fi ;;
    --check) echo "OK codex_$3" ;;
    --instance)
        if [ -f "$legacy" ]; then
            jq -nc --arg h "$root/$2" --arg s "$T3CODE_HOME/userdata/providers/codex/codex_$2/shadow" '{homePath:$h,shadowHomePath:$s,launchArgs:""}'
        elif [ -f "${legacy%legacy}noargs" ]; then
            echo '{"launchArgs":""}'
        elif [ -f "${legacy%legacy}elsewhere" ]; then
            other="$CODEX_HOME/skills/other/SKILL.md"
            mkdir -p "${other%/*}"
            printf '# other\n' > "$other"
            jq -nc --arg a "-c 'skills.config=[{path=\"$other\",enabled=true}]'" '{launchArgs:$a}'
        else
            jq -nc --arg a "-c 'skills.config=[{path=\"$CODEX_HOME/skills/himmel-roles/$2/SKILL.md\",enabled=true}]'" '{launchArgs:$a}'
        fi ;;
esac
EOF
cat > "$ROOT/repo/scripts/t3/provider-instances.sh" <<'EOF'
#!/usr/bin/env bash
file="${*: -1}"
here="$(dirname "$0")"
out='{"providerInstances":{}}'
for p in design creative; do
    inst="$(bash "$here/../codex/codex-profiles.sh" --instance "$p")"
    out="$(printf '%s' "$out" | jq --arg i "codex_$p" --argjson c "$inst" '.providerInstances[$i]={driver:"codex",enabled:true,config:$c}')"
done
printf '%s\n' "$out" > "$file"
EOF
git -C "$ROOT/repo" init -q
git -C "$ROOT/repo" add -A
git -C "$ROOT/repo" -c user.name=t -c user.email=t@example.invalid commit -qm fixture --no-verify

cat > "$ROOT/stub/t3" <<'EOF'
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const args = process.argv.slice(2);
const mode = fs.readFileSync(path.join(__dirname, 'mode'), 'utf8').trim();
const after = (flag) => args[args.indexOf(flag) + 1];
if (args.includes('--help')) {
  console.log('--base-dir --host --port --no-browser --dry-run --project --json --scope --ttl');
} else if (args[0] === '--version') {
  console.log('t3 stub');
} else if (args[0] === 'project' || args[0] === 'doctor' || (args[0] === 'auth' && args[2] === 'revoke')) {
  process.exit(0);
} else if (args[0] === 'thread') {
  console.log(mode === 'threads' ? '[{"id":"x"}]' : '[]');
} else if (args[0] === 'auth') {
  console.log(JSON.stringify({ token: 'owner', sessionId: 's1' }));
} else if (args[0] === 'acp-mcp-call') {
  if (mode === 'hang') setInterval(() => {}, 1000);
  else fetch(process.env.T3_ACP_MCP_ENDPOINT, { headers: { authorization: process.env.T3_ACP_MCP_AUTHORIZATION } })
    .then(async (r) => { if (!r.ok) process.exit(1); process.stdout.write(await r.text()); });
} else if (args[0] === 'serve') {
  const base = after('--base-dir');
  const port = Number(after('--port'));
  const origin = `http://127.0.0.1:${port}`;
  const settings = JSON.parse(fs.readFileSync(path.join(base, 'userdata/settings.json'), 'utf8'));
  let ids = Object.keys(settings.providerInstances);
  if (mode === 'missing') ids = ids.filter((i) => i !== 'codex_creative');
  if (mode === 'sticky') ids = ['codex_design', 'codex_creative'];
  if (mode === 'fallback' && !ids.includes('codex_creative')) ids.push('codex_creative_relay');
  const late = mode === 'late' && !ids.includes('codex_creative');
  const bornAt = Date.now();
  if (mode === 'duplicate') ids = [...ids, 'codex_design'];
  if (mode === 'relay') ids = [...ids, 'codex_design_relay'];
  const providers = ['codex', ...ids].map((id) => ({
    providerInstanceId: id, driverKind: mode === 'wrongdriver' && id === 'codex_design' ? 'claudeAgent' : 'codex',
    constraints: ['stub'], canRunChildTask: false, models: [],
  }));
  let revoked = false;
  let replies = 0;
  const server = http.createServer((req, res) => {
    const send = (status, body) => { res.writeHead(status, { 'content-type': 'application/json' }); res.end(typeof body === 'string' ? body : JSON.stringify(body)); };
    let body = '';
    req.on('data', (d) => { body += d; });
    req.on('end', () => {
      if (req.url === '/mcp') {
        if (req.method === 'POST' && !(req.headers.accept || '').includes('text/event-stream')) return send(406, {});
        const auth = req.headers.authorization;
        if (!(auth === 'Bearer mcp' && (!revoked || mode === 'norevoke')) && !(mode === 'ownerok' && auth === 'Bearer owner')) return send(401, {});
        if (mode === 'malformed') return send(200, 'not json');
        if (mode === 'toolerror') return send(200, { isError: true, content: [] });
        if (late && Date.now() - bornAt > 1000 && !providers.some((p) => p.providerInstanceId === 'codex_creative')) {
          providers.push({ providerInstanceId: 'codex_creative', driverKind: 'codex', constraints: [], canRunChildTask: false, models: [] });
        }
        replies += 1;
        if (mode === 'early' && !ids.includes('codex_creative')) {
          const at = providers.findIndex((p) => p.providerInstanceId === 'codex_creative');
          if (at >= 0) providers.splice(at, 1);
          if (replies === 1) providers.push({ providerInstanceId: 'codex_creative', driverKind: 'codex', constraints: [], canRunChildTask: false, models: [] });
        }
        const data = { providers, inheritedProviderInstanceId: mode === 'inherited' ? 'codex_design' : null };
        return send(200, { content: [{ type: 'text', text: JSON.stringify(data) }], structuredContent: data });
      }
      if (req.url === '/.well-known/oauth-authorization-server') return send(200, { issuer: origin });
      if (req.url === '/oauth/mcp/register') return send(201, { client_id: 'c' });
      if (req.url === '/oauth/mcp/approval') return mode === 'noauth' ? send(403, {}) : send(200, { csrfToken: 'x' });
      if (req.url === '/oauth/mcp/decision') {
        const { authorization } = JSON.parse(body);
        return send(200, { redirectTo: `${authorization.redirect_uri}?code=k&state=${authorization.state}` });
      }
      if (req.url === '/oauth/mcp/token') { revoked = false; return send(200, { access_token: 'mcp' }); }
      if (req.url === '/oauth/mcp/revoke') { revoked = true; return send(200, {}); }
      return send(404, {});
    });
  });
  server.listen(port, '127.0.0.1', () => {
    if (mode === 'nostart') return;
    fs.writeFileSync(path.join(base, 'userdata/server-runtime.json'),
      JSON.stringify({ pid: mode === 'stalepid' ? process.pid + 1 : process.pid, port, origin: mode === 'wrongorigin' ? 'http://localhost:1' : origin }));
  });
}
EOF

probe() {
    local mode="$1"
    shift
    printf '%s' "$mode" > "$ROOT/stub/mode"
    OUT="$(node "$PROBE" --dist "$ROOT/stub" --repo "$ROOT/repo" --assets-home "$ROOT/assets" "$@" 2>&1)"
    RC=$?
}

check() {
    local name="$1" want_rc="$2" want_text="$3"
    if [ "$RC" = "$want_rc" ] && grep -qF -- "$want_text" <<<"$OUT"; then
        PASS=$((PASS + 1))
        echo "PASS $name"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL $name: rc=$RC want $want_rc with '$want_text'"
        printf '%s\n' "$OUT" | tail -n 40
    fi
}

assert_clean() {
    OUT="$(ls -A "$TMPDIR"; pgrep -af "$TMPDIR")"
    if [ -z "$OUT" ]; then
        PASS=$((PASS + 1))
        echo "PASS $1: no scratch or process left"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL $1 left: $OUT"
    fi
}

probe ok --receipt "$ROOT/receipt.json"
check "positive fixture is FIXTURE_PASS, not PASS" 0 "t3-registration: FIXTURE_PASS"
check "negative restart is retained" 0 '"restart_missing_instance": "MISSING_INSTANCE codex_creative"'
OUT="$(jq -r '[.verdict,.evidence,.cleanup.ports_closed,.cleanup.scratch_removed]|join(" ")' "$ROOT/receipt.json")"
RC=$?
check "receipt records the verdict and cleanup" 0 "FIXTURE_PASS fixture true true"
assert_clean positive
entry_form() {
    : > "$ROOT/repo/fixture-$1"
    git -C "$ROOT/repo" add "fixture-$1"
    git -C "$ROOT/repo" -c user.name=t -c user.email=t@example.invalid commit -qm "$1"
    probe ok; check "$2" "$3" "$4"
    git -C "$ROOT/repo" reset -q --hard HEAD~1
}
entry_form legacy "an old entry with its own home still registers" 0 "t3-registration: FIXTURE_PASS"
entry_form elsewhere "an entry that names a skill outside the shared folder" 1 "FAIL WRONG_HOME"
entry_form noargs "an entry that names no skill" 1 "FAIL WRONG_HOME"

probe missing;     check "missing instance" 1 "FAIL MISSING_INSTANCE"
probe sticky;      check "instance surviving removal on restart" 1 "FAIL CONTROL_PASSED"
probe late;        check "late registration after removal" 1 "FAIL CONTROL_PASSED"
probe early;       check "removed instance gone after the settle" 1 "FAIL CONTROL_PASSED"
probe fallback;    check "fallback after removal" 1 "FAIL SUBSTITUTION"
probe duplicate;   check "duplicate instance" 1 "FAIL DUPLICATE_INSTANCE"
probe relay;       check "relay substitution" 1 "FAIL SUBSTITUTION"
probe inherited;   check "changed default" 1 "FAIL DEFAULT_CHANGED"
probe wrongdriver; check "wrong driver" 1 "FAIL WRONG_DRIVER"
probe stalepid;    check "stale runtime PID" 1 "FAIL STALE_PID"
probe wrongorigin; check "wrong origin" 1 "FAIL WRONG_ORIGIN"
probe malformed;   check "malformed response" 1 "FAIL MALFORMED_RESPONSE"
probe toolerror;   check "MCP tool error" 1 "FAIL MCP_TOOL_ERROR"
probe ownerok;     check "owner token accepted as MCP token" 1 "FAIL OWNER_TOKEN_ACCEPTED"
probe norevoke;    check "token alive after revoke" 1 "FAIL AUTH_REVOKE"
probe threads;     check "non-empty thread list" 1 "FAIL THREADS_PRESENT"
probe noauth;      check "scratch authorization unavailable" 3 "BLOCKED AUTH_UNSUPPORTED"
probe nostart --startup-ms 1500; check "startup timeout" 1 "FAIL STARTUP_TIMEOUT"
probe hang;        check "MCP request over 5 s" 1 "FAIL TIMEOUT"
probe hang --deadline-ms 4000; check "total deadline" 1 "FAIL DEADLINE"
assert_clean failures

probe ok --bwrap "$(command -v false)"; check "failed isolation" 3 "BLOCKED NO_CONTAINMENT"
probe ok --dist-sha256 00;              check "wrong build digest" 1 "FAIL DIGEST_MISMATCH"
probe ok --head 0000000000;             check "unknown head" 1 "FAIL BAD_HEAD"
probe ok --dist-sha256 "";              check "empty build digest" 2 "needs a value"
OUT="$(node "$PROBE" --required --head abcdef0 --inner x 2>&1)"; RC=$?
check "--inner takes no other flag" 2 "takes no other flag"
OUT="$(node "$PROBE" --receipt --required 2>&1)"; RC=$?
check "a flag is never a value" 2 "needs a value"
probe ok --required --head abcdef0;     check "--required refuses fixture flags" 2 "refused with --required"

OUT="$(node "$PROBE" --required 2>&1)"; RC=$?
check "--required needs a head" 2 "needs --head"
OUT="$(node "$PROBE" --required --head abcdef0 --dist "$ROOT/stub" 2>&1)"; RC=$?
check "--required never accepts a stub" 3 "BLOCKED NO_BINARY"

mkdir -p "$ROOT/conf/scripts/inner"
printf '{"scratch":"%s","fixture":false,"startupMs":1000}' "$ROOT/conf" > "$ROOT/conf/config.json"
OUT="$(node "$PROBE" --inner "$ROOT/conf/config.json" </dev/null 2>&1)"; RC=$?
check "unsandboxed non-fixture run is refused" 0 '"category":"ISOLATION"'

NODE="$(command -v node)"
OUT="$(PATH="$ROOT/bin" "$NODE" "$PROBE" 2>&1)"; RC=$?
check "no t3 binary" 3 "BLOCKED NO_BINARY"
printf '#!/bin/sh\nexit 0\n' > "$ROOT/bin/t3"
chmod +x "$ROOT/bin/t3"
OUT="$(PATH="$ROOT/bin" "$NODE" "$PROBE" 2>&1)"; RC=$?
check "unrecognised t3 launcher" 3 "BLOCKED UNSUPPORTED_DIST"

printf '{"profiles":{"design":{"fromProfiles":[],"pinnedSkills":[{"repo":"https://example.invalid/pin.git","commit":"abc"}]}}}' > "$ROOT/repo/scripts/t3/antigravity-profiles.json"
printf '{"profiles":{}}' > "$ROOT/repo/scripts/lanes.json"
mkdir -p "$ROOT/repo/scripts/lanes"
mv "$ROOT/repo/scripts/lanes.json" "$ROOT/repo/scripts/lanes/plugin-profiles.json"
git -C "$ROOT/repo" add -A
git -C "$ROOT/repo" -c user.name=t -c user.email=t@example.invalid commit -qm pin --no-verify
probe ok; check "bad pin commit" 1 "FAIL BAD_PIN"
sed -i.bak 's/"abc"/"0123456789012345678901234567890123456789"/' "$ROOT/repo/scripts/t3/antigravity-profiles.json"
rm -f "$ROOT/repo/scripts/t3/antigravity-profiles.json.bak"
git -C "$ROOT/repo" -c user.name=t -c user.email=t@example.invalid commit -qam fullpin --no-verify
probe ok; check "missing pin" 3 "BLOCKED MISSING_PIN"
rm "$ROOT/repo/scripts/t3/antigravity-profiles.json"
ln -s "$ROOT/receipt.json" "$ROOT/repo/scripts/t3/antigravity-profiles.json"
git -C "$ROOT/repo" add -A
git -C "$ROOT/repo" -c user.name=t -c user.email=t@example.invalid commit -qm link --no-verify
probe ok; check "linked registry" 1 "FAIL BAD_HEAD"
rm "$ROOT/repo/scripts/t3/antigravity-profiles.json"
ln -s "$ROOT/nowhere" "$ROOT/repo/scripts/t3/antigravity-profiles.json"
git -C "$ROOT/repo" add -A
git -C "$ROOT/repo" -c user.name=t -c user.email=t@example.invalid commit -qm dangling --no-verify
probe ok; check "dangling registry link" 1 "FAIL BAD_HEAD"
git -C "$ROOT/repo" reset -q --hard HEAD~4
assert_clean refusals

interrupt() {
    local sig="$1" want="$2" host i
    printf 'hang' > "$ROOT/stub/mode"
    node "$PROBE" --dist "$ROOT/stub" --repo "$ROOT/repo" --assets-home "$ROOT/assets" > "$ROOT/int.log" 2>&1 &
    host=$!
    for i in $(seq 1 200); do
        pgrep -f "$TMPDIR.*acp-mcp-call" >/dev/null && break
        node -e 'setTimeout(()=>{},50)'
    done
    kill -"$sig" "$host"
    wait "$host"
    RC=$?
    OUT="$(cat "$ROOT/int.log")"
    check "SIG$sig during a live server ($i polls)" "$want" "INTERRUPTED"
    assert_clean "SIG$sig"
}
interrupt INT 130
interrupt TERM 143

echo "passed=$PASS failed=$FAIL"
[ "$FAIL" = 0 ]
