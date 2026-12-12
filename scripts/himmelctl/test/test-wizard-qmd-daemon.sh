#!/usr/bin/env bash
# test-wizard-qmd-daemon.sh: hermetic tests for the himmelctl `qmd-daemon` status item (initialize round-trip).

set -euo pipefail

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
probes_lib="$repo_root/scripts/himmelctl/lib/probes.js"
manifest_path="$repo_root/scripts/install/manifest.json"
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FAIL: jq required" >&2; exit 1; }
node_bin=$(command -v node)
fail() { echo "FAIL: $*" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/qmd-daemon-test.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT

cat > "$work/curl" <<'STUB'
#!/usr/bin/env bash
w=""; cfg=""
[ -z "${QD_ARGLOG:-}" ] || printf '%s\n' "$*" > "$QD_ARGLOG"
while [ $# -gt 0 ]; do case "$1" in -w) w="$2"; shift ;; -K) cfg=$(cat) ;; esac; shift; done
finish() { [ -n "$w" ] && printf '%s' "$1"; exit "${2:-0}"; }
case "${QD_MODE:-ok}" in
  down) finish 000 7 ;;
  hang) finish 000 28 ;;
  foreign) printf 'event: message\ndata: %s' '{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"other-server"}}}'; finish 200 ;;
  slow) sleep 4 ;;
  # the real daemon (reply copied from the live:8181
  # listener, 2026-10-11): 401 + {"error":"Unauthorized"} without the bearer
  # token, which arrives as a curl config on stdin (-K -), never argv.
  auth) case "$cfg" in *"Authorization: Bearer "*) ;; *) printf '{"error":"Unauthorized"}'; finish 401 ;; esac ;;
esac
printf 'event: message\ndata: %s' '{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"qmd","version":"2.8.3"},"instructions":"QMD"}}'
finish 200
STUB
chmod +x "$work/curl"

probe() {
  QD_MODE="$1" "$node_bin" -e "
const { runProbe } = require('$(winpath "$probes_lib")');
const manifest = JSON.parse(require('fs').readFileSync('$(winpath "$manifest_path")', 'utf8'));
const item = manifest.items.find((i) => i.id === 'qmd-daemon');
if (!item) { console.log(JSON.stringify({ actual: 'NO-ITEM' })); process.exit(0); }
const env = { ...process.env, QD_MODE: '$1', HIMMEL_DOCTOR_QMD_CURL: '$(winpath "$work/curl")', HIMMEL_DOCTOR_QMD_URL: process.env.QD_URL || 'http://localhost:1/mcp' };
console.log(JSON.stringify(runProbe(item, { repoRoot: '$(winpath "$repo_root")', targetPath: '$(winpath "$repo_root")', scope: 'user', env })));
"
}

out=$(probe ok);      echo "$out" | jq -e '.actual == "present"' >/dev/null || fail "ok -> present (got: $out)"
out=$(probe slow);    echo "$out" | jq -e '.actual == "present" and (.detail | test("slow"))' >/dev/null || fail "slow-but-alive -> present, detail says slow (got: $out)"
out=$(probe hang);    echo "$out" | jq -e '.actual == "degraded" and (.detail | test("did not answer"))' >/dev/null || fail "wedged (rc 28) -> degraded (got: $out)"
out=$(probe foreign); echo "$out" | jq -e '.actual == "degraded" and (.detail | test("NOT qmd"))' >/dev/null || fail "foreign listener -> degraded (got: $out)"
mkdir -p "$work/qmdbin"; printf '#!/usr/bin/env bash\nexit 0\n' > "$work/qmdbin/qmd"; chmod +x "$work/qmdbin/qmd"
nq_path=""
IFS=: read -ra path_dirs <<< "$PATH"
for d in "${path_dirs[@]}"; do [ -x "$d/qmd" ] || nq_path="${nq_path:+$nq_path:}$d"; done
out=$(BUN_INSTALL="$work/nobun" PATH="$work/qmdbin:$nq_path" probe down)
echo "$out" | jq -e '.actual == "degraded" and (.detail | test("not answering")) and (.detail | test("optional") | not)' >/dev/null || fail "refused (rc 7), qmd set up -> degraded, never optional (got: $out)"
out=$(BUN_INSTALL="$work/nobun" PATH="$nq_path" probe down)
echo "$out" | jq -e '.actual == "absent" and (.detail | test("qmd is optional"))' >/dev/null || fail "refused (rc 7), no qmd setup -> absent, optional (got: $out)"
echo "ok: qmd probe present / slow / wedged / foreign / refused (set up vs not)"

printf 'tok-for-the-test-only\n' > "$work/http-token"; chmod 600 "$work/http-token"
probe_auth() {
  QMD_HTTP_AUTH_FILE="$2" HIMMEL_DOCTOR_QMD_SS="${3:-ss-absent}" probe "$1"
}
out=$(probe_auth auth "$work/http-token")
echo "$out" | jq -e '.actual == "present"' >/dev/null || fail "token file + daemon that 401s without it -> present (got: $out)"
out=$(probe_auth auth "$work/no-such-token")
echo "$out" | jq -e '.actual == "degraded" and (.detail | test("401")) and (.detail | test("token")) and (.detail | test("NOT qmd") | not)' >/dev/null || fail "401 with no token -> degraded, names the token, not NOT-qmd (got: $out)"
echo "ok: qmd-daemon authenticates with the bearer token; a 401 names the token"

rm -f "$work/argv.log"
brace_url='http://{a@localhost:8181/,evil.example/}/mcp'
out=$(QD_ARGLOG="$work/argv.log" QD_URL="$brace_url" probe_auth auth "$work/http-token")
echo "$out" | jq -e '.actual == "present"' >/dev/null || fail "brace URL with a token still probes (got: $out)"
grep -q -e '^-q ' "$work/argv.log" || fail "token-bearing probe lacks -q as its first argument (argv: $(cat "$work/argv.log"))"
grep -q -e ' -g ' "$work/argv.log" || fail "token-bearing probe lacks -g, so a brace in the URL would be expanded (argv: $(cat "$work/argv.log"))"
grep -q -F "$brace_url" "$work/argv.log" || fail "the brace URL was not passed whole"
rm -f "$work/argv.log"
QD_ARGLOG="$work/argv.log" probe_auth auth "$work/http-token" >/dev/null
grep -q -F 'http://localhost:1/mcp' "$work/argv.log" || fail "control: an ordinary URL was changed (argv: $(cat "$work/argv.log"))"
echo "ok: the token-bearing qmd-daemon probe turns off curl URL globbing"

rm -f "$work/argv.log"
out=$(QD_ARGLOG="$work/argv.log" QD_URL='http://qmd.example.invalid:8181/mcp' probe_auth auth "$work/http-token")
echo "$out" | jq -e '.actual == "degraded" and (.detail | test("401"))' >/dev/null || fail "non-loopback URL must get no bearer token, so the stub answers 401 (got: $out)"
if grep -q -e ' -K ' "$work/argv.log"; then fail "non-loopback URL: curl was handed a -K config with the token (argv: $(cat "$work/argv.log"))"; fi
rm -f "$work/argv.log"
out=$(QD_ARGLOG="$work/argv.log" probe_auth auth "$work/http-token")
echo "$out" | jq -e '.actual == "present"' >/dev/null || fail "control: loopback URL with a plain token -> present (got: $out)"
grep -q -F -e '-q --noproxy * -s ' "$work/argv.log" || fail "token-bearing probe lacks --noproxy '*' right after -q (argv: $(cat "$work/argv.log"))"
grep -q -F -e ' -g -K - ' "$work/argv.log" || fail "control: loopback plain token no longer sent as -g -K - (argv: $(cat "$work/argv.log"))"
for bad in 'tok"quote' 'tok\back' $'tok\001ctl'; do
  printf '%s\n' "$bad" > "$work/bad-token"; chmod 600 "$work/bad-token"
  rm -f "$work/argv.log"
  out=$(QD_ARGLOG="$work/argv.log" probe_auth auth "$work/bad-token")
  echo "$out" | jq -e --arg f "$work/bad-token" --arg t "$bad" '.actual == "degraded" and (.detail | contains($f)) and (.detail | contains($t) | not)' >/dev/null || fail "unsafe token must be refused naming its file, never echoed (got: $out)"
  [ ! -e "$work/argv.log" ] || fail "unsafe token reached curl (argv: $(cat "$work/argv.log"))"
done
echo "ok: the qmd status probe sends the token only to loopback, without a proxy, and refuses an unsafe token"

cat > "$work/ss" <<'SSSTUB'
#!/usr/bin/env bash
printf 'LISTEN 0 512 [::1]:1 [::]:* users:(("fake-listener",pid=%s,fd=3))\n' "$FAKE_LISTENER_PID"
SSSTUB
chmod +x "$work/ss"
sleep 31 & fake_pid=$!
out=$(FAKE_LISTENER_PID="$fake_pid" probe_auth foreign "$work/http-token" "$(winpath "$work/ss")")
kill "$fake_pid" 2>/dev/null || true
echo "$out" | jq -e --arg p "pid $fake_pid" '.actual == "degraded" and (.detail | test("NOT qmd")) and (.detail | contains($p)) and (.detail | test("sleep|fake-listener")) and (.detail | contains("sleep 31") | not)' >/dev/null || fail "foreign listener is named by pid and executable only, no arguments (got: $out)"
echo "ok: a non-qmd listener is named by pid and executable only, never its arguments"

marker_probe() {
  local m="$work/starting"
  rm -f "$m"
  [ "$1" = none ] || printf '%s\n' "$1" > "$m"
  BUN_INSTALL="$work/nobun" PATH="$work/qmdbin:$nq_path" HIMMEL_DOCTOR_QMD_START_MARKER="$m" probe down
}
out=$(marker_probe "$(date +%s)")
echo "$out" | jq -e '.actual == "starting" and (.detail | test("starting"))' >/dev/null || fail "refused inside the grace after a start marker -> starting (got: $out)"
out=$(marker_probe "$(( $(date +%s) - 3600 ))")
echo "$out" | jq -e '.actual == "degraded" and (.detail | test("not answering"))' >/dev/null || fail "refused past the grace -> still degraded not answering (got: $out)"
out=$(marker_probe none)
echo "$out" | jq -e '.actual == "degraded" and (.detail | test("not answering"))' >/dev/null || fail "refused with no marker -> still degraded not answering (got: $out)"
out=$(marker_probe "$(( $(date +%s) + 3600 ))")
echo "$out" | jq -e '.actual == "degraded"' >/dev/null || fail "a marker dated in the future is not a start signal (got: $out)"
echo "ok: refused inside the start grace reads starting; past the grace, no marker, or a future marker reads degraded"

want=$("$node_bin" -e "
const m = JSON.parse(require('fs').readFileSync('$(winpath "$manifest_path")', 'utf8'));
for (const id of ['qmd-binary', 'qmd-index', 'qmd-daemon']) {
  const it = m.items.find((i) => i.id === id);
  console.log(id, it ? JSON.stringify(it.profiles) : 'MISSING');
}")
grep -q '^qmd-daemon \["core","luna","all"\]$' <<< "$want" || fail "qmd-daemon profiles must be [core,luna,all]: a starter install runs adopt.sh's qmd wiring (got: $want)" # t13b-ok: asserts a manifest row's profiles, starts nothing
grep -q '^qmd-index \["luna","all"\]$' <<< "$want" || fail "qmd-index profiles must stay [luna,all]: it probes collections a core install never registers (got: $want)"
echo "ok: qmd-daemon is wanted by a starter install, qmd-index only by luna/all" # t13b-ok: prints a manifest row's profiles, starts nothing

node "$repo_root/scripts/install/manifest-lint.mjs" "$manifest_path" >/dev/null || fail "manifest-lint rejects the manifest"
echo "ok: manifest-lint passes"
echo "PASS test-wizard-qmd-daemon.sh"
