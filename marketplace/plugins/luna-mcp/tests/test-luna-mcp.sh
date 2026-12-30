#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/luna-mcp-lint.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

HOME_RE='/(home|Users)/[A-Za-z0-9_.-]+'
TAILNET_RE='[A-Za-z0-9_-]+\.ts\.net'
CGNAT_RE='(^|[^0-9.])100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]+\.[0-9]+'
NET_IMPORT_RE='(from|require\()[[:space:]]*.(express|hono|fastify|koa|@modelcontextprotocol/(sdk|node))'
RANGE_RE=':[[:space:]]*"[\^~]'

scan() { grep -rnE --exclude=test-luna-mcp.sh --exclude-dir=node_modules --exclude-dir=dist "$@"; }

expect_hit() {
  if grep -qE "$3" "$2"; then pass "control: $1 is detected"; else fail "control: $1 was not detected"; fi
}

planted="$tmp/planted"
mkdir -p "$planted"
printf 'const root = "%s/someone/vault";\n' "/ho""me" > "$planted/home.ts"
printf 'const url = "https://real-node.real-tail.ts%s/luna/mcp";\n' ".net" > "$planted/tailnet.ts"
printf 'const ip = "100.100.1.2";\n' > "$planted/cgnat.ts"
printf 'import express from "express";\n' > "$planted/net.ts"
printf '{ "dependencies": { "zod": "^4.6.7" } }\n' > "$planted/range.json"
expect_hit "an absolute home path" "$planted/home.ts" "$HOME_RE"
expect_hit "a real tailnet host" "$planted/tailnet.ts" "$TAILNET_RE"
expect_hit "a tailnet address" "$planted/cgnat.ts" "$CGNAT_RE"
expect_hit "a web framework import" "$planted/net.ts" "$NET_IMPORT_RE"
expect_hit "a caret range" "$planted/range.json" "$RANGE_RE"

check_none() {
  local label="$1" re="$2"; shift 2
  local out rc
  out=$(scan "$re" "$@" 2>/dev/null); rc=$?
  case "$rc" in
    0) fail "$label:"; printf '%s\n' "$out" | head -5 ;;
    1) pass "$label" ;;
    *) fail "$label (scan failed rc=$rc)" ;;
  esac
}

RECLAIM_RE='reclaim|staleMs|rename\(lock'
printf 'async function reclaimStaleLock() {}\n' > "$planted/reclaim.ts"
printf 'const lock = 1;\n' > "$planted/lock-clean.ts"
expect_hit "a lock reclaim" "$planted/reclaim.ts" "$RECLAIM_RE"
verdict_of() { ( check_none "x" "$@" ) 2>&1; }
found=$(verdict_of "$RECLAIM_RE" "$planted/reclaim.ts")
clean=$(verdict_of "$RECLAIM_RE" "$planted/lock-clean.ts")
broken=$(verdict_of "$RECLAIM_RE" "$tmp/does-not-exist")
case "$found" in *FAIL*) pass "control: a scan that finds the pattern fails" ;; *) fail "control: a scan that finds the pattern did not fail" ;; esac
case "$clean" in *PASS*) pass "control: a scan that finds nothing passes" ;; *) fail "control: a clean scan did not pass" ;; esac
case "$broken" in *"scan failed"*) pass "control: a scan error is a failure, not a pass" ;; *) fail "control: a scan error was not reported as a failure" ;; esac

for f in .claude-plugin/plugin.json package.json package-lock.json .npmrc README.md tsconfig.json systemd/luna-mcp.service; do
  if [ -f "$HERE/$f" ]; then pass "$f exists"; else fail "$f is missing"; fi
done
for d in src tests systemd; do
  if [ -n "$(find "$HERE/$d" -type f -print -quit 2>/dev/null)" ]; then pass "$d/ has files to scan"; else fail "$d/ is empty"; fi
done

SUITES="audit.test.ts auth.test.ts cli.test.ts egress.test.ts indexes.test.ts land-build.test.ts land-hold.test.ts land-record.test.ts land-run.test.ts land-scripts.test.ts note-edit.test.ts outbox.test.ts overlay.test.ts paths.test.ts qmd-proxy.test.ts server.test.ts vault-fs.test.ts write-policy.test.ts"

if [ "$(uname -s)" = Linux ]; then
  if command -v gitleaks >/dev/null 2>&1; then pass "gitleaks is available for the secret scan"; else fail "gitleaks is not on PATH"; fi
fi

ts_files() { (cd "$1" && for f in *.ts; do [ -e "$f" ] && [ "$f" != helpers.ts ] && [ "$f" != land-helpers.ts ] && printf '%s\n' "$f"; done | sort); }
suites_match() { [ "$(ts_files "$1")" = "$(printf '%s\n' "$SUITES" | tr ' ' '\n' | sort)" ]; }

mkdir -p "$tmp/stray"
for f in $SUITES; do : > "$tmp/stray/$f"; done
: > "$tmp/stray/helpers.ts"
if suites_match "$tmp/stray"; then pass "control: a complete suite directory matches the list"; else fail "control: a complete suite directory did not match"; fi
: > "$tmp/stray/stray.spec.ts"
if suites_match "$tmp/stray"; then fail "control: a stray test file outside the glob was not detected"; else pass "control: a stray test file outside the glob is detected"; fi
if suites_match "$HERE/tests"; then pass "tests/ holds exactly the listed suites, so dist/tests/*.test.js runs all of them"; else fail "tests/ and the suite list differ"; fi

plugin_version=$(grep -oE '"version"[[:space:]]*:[[:space:]]*"[^"]+"' "$HERE/.claude-plugin/plugin.json" | head -1 | cut -d'"' -f4)
package_version=$(grep -oE '"version"[[:space:]]*:[[:space:]]*"[^"]+"' "$HERE/package.json" | head -1 | cut -d'"' -f4)
if [ -n "$plugin_version" ] && [ "$plugin_version" = "$package_version" ]; then pass "plugin.json and package.json share version $plugin_version"; else fail "versions differ: plugin '$plugin_version' package '$package_version'"; fi
if grep -qE '"name"[[:space:]]*:[[:space:]]*"luna-mcp"' "$HERE/.claude-plugin/plugin.json"; then pass "plugin.json names luna-mcp"; else fail "plugin.json does not name luna-mcp"; fi

pin() { grep -qE "\"$1\"[[:space:]]*:[[:space:]]*\"$2\"" "$HERE/package.json"; }
if pin '@modelcontextprotocol/server' '2\.6\.0'; then pass "the v2 server SDK is pinned exactly"; else fail "@modelcontextprotocol/server is not pinned to 2.6.0"; fi
if pin zod '4\.6\.7'; then pass "zod is pinned exactly"; else fail "zod is not pinned to 4.6.7"; fi
if pin typescript '7\.1\.2'; then pass "typescript is pinned exactly"; else fail "typescript is not pinned to 7.1.2"; fi
if pin yaml '2\.9\.1'; then pass "yaml is pinned exactly"; else fail "yaml is not pinned to 2.9.1"; fi
if grep -q '"node_modules/yaml"' "$HERE/package-lock.json"; then pass "the lockfile resolves yaml"; else fail "the lockfile lacks yaml"; fi
if grep -q 'parseDocument' "$HERE/src/paths.ts"; then pass "frontmatter is read with the yaml parser"; else fail "paths.ts does not use the yaml parser"; fi
if grep -q '/proc/self/fd' "$HERE/src/paths.ts"; then pass "paths.ts verifies through the opened handle"; else fail "paths.ts does not use /proc/self/fd"; fi
if grep -qi 'linux only' "$HERE/README.md"; then pass "README says the service is Linux only"; else fail "README does not say the service is Linux only"; fi
check_none "keys.ts never reclaims a lock" "$RECLAIM_RE" "$HERE/src/cli/keys.ts"
check_none "package.json has no caret or tilde range" "$RANGE_RE" "$HERE/package.json"
check_none "package.json names no v1 SDK, node adapter or web framework" '"(@modelcontextprotocol/(sdk|node)|hono|express|fastify|koa)"' "$HERE/package.json"
check_none "the lockfile carries no v1 SDK, node adapter or hono" '"node_modules/(@modelcontextprotocol/(sdk|node)|hono)"' "$HERE/package-lock.json"
if grep -q '"node_modules/@modelcontextprotocol/server"' "$HERE/package-lock.json"; then pass "the lockfile resolves the v2 server SDK"; else fail "the lockfile lacks the v2 server SDK"; fi
if grep -qE '"node"[[:space:]]*:[[:space:]]*">=24"' "$HERE/package.json"; then pass "engines.node is >=24"; else fail "engines.node is not >=24"; fi
if grep -qF '"pretest": "npm run build"' "$HERE/package.json" && grep -qF '"test": "node --test dist/tests/*.test.js && bash tests/test-luna-mcp.sh"' "$HERE/package.json"; then pass "package.json builds before it tests and runs both suites"; else fail "package.json scripts drifted"; fi
if grep -q '^min-release-age=3$' "$HERE/.npmrc"; then pass ".npmrc sets min-release-age=3"; else fail ".npmrc does not set min-release-age=3"; fi

check_none "src imports no web framework, v1 SDK or node adapter" "$NET_IMPORT_RE" "$HERE/src" "$HERE/tests"
if grep -rqE "from \"@modelcontextprotocol/server\"" "$HERE/src/server.ts" && grep -q 'createMcpHandler' "$HERE/src/server.ts" && grep -q 'requireBearerAuth' "$HERE/src/auth.ts"; then pass "src uses createMcpHandler and requireBearerAuth from the v2 server package"; else fail "src does not use the v2 createMcpHandler and requireBearerAuth"; fi

check_none "no absolute home path in src, tests, README, systemd or package.json" "$HOME_RE" "$HERE/src" "$HERE/tests" "$HERE/README.md" "$HERE/systemd" "$HERE/package.json"
tailnet_out=$(scan "$TAILNET_RE" "$HERE/src" "$HERE/tests" "$HERE/README.md" "$HERE/systemd" 2>/dev/null); tailnet_rc=$?
tailnet_hits=$(printf '%s\n' "$tailnet_out" | { grep -vE 'example-tailnet\.ts\.net' || true; })
if [ "$tailnet_rc" -gt 1 ]; then fail "the tailnet scan failed (grep rc=$tailnet_rc)"
elif [ -z "$tailnet_hits" ]; then pass "every tailnet host is the example placeholder"
else fail "a tailnet host is not a placeholder:"; printf '%s\n' "$tailnet_hits" | head -5; fi
check_none "no tailnet address in src, tests, README or systemd" "$CGNAT_RE" "$HERE/src" "$HERE/tests" "$HERE/README.md" "$HERE/systemd"

unit="$HERE/systemd/luna-mcp.service"
for line in 'ProtectHome=read-only' 'ReadWritePaths=%h/.local/state/himmel' 'NoNewPrivileges=yes' 'WantedBy=default.target'; do
  if grep -qxF "$line" "$unit"; then pass "unit sets $line"; else fail "unit lacks $line"; fi
done
if grep -qE '^ExecStart=.*%h/' "$unit"; then pass "unit starts the service from a %h path"; else fail "unit ExecStart does not use %h"; fi
if grep -qE '^EnvironmentFile=-?%h/' "$unit"; then pass "unit reads its settings from a %h environment file"; else fail "unit has no %h EnvironmentFile"; fi
check_none "unit binds no wildcard address" '0\.0\.0\.0|\[::\]' "$unit"
printf '[Service]\nExecStart=/usr/bin/env node server.js\n' > "$planted/bad.service"
if grep -qxF 'ProtectHome=read-only' "$planted/bad.service"; then fail "control: a unit without ProtectHome passed"; else pass "control: a unit without ProtectHome is detected"; fi

for needle in 'timingSafeEqual:src/auth.ts' 'expectedResource:src/auth.ts' 'O_NOFOLLOW:src/paths.ts' 'realpath:src/paths.ts' 'createHash("sha256"):src/auth.ts' '127.0.0.1:src/server.ts' 'toWebRequest:src/server.ts'; do
  word=${needle%%:*}; file=${needle#*:}
  if grep -qF "$word" "$HERE/$file"; then pass "$file uses $word"; else fail "$file does not use $word"; fi
done
grep -qiE 'headers?\.(set|append)\([^)]*origin|"origin"[[:space:]]*:' "$HERE/src/qmd-proxy.ts"; origin_rc=$?
case "$origin_rc" in
  0) fail "qmd-proxy sets an Origin header" ;;
  1) pass "qmd-proxy sets no Origin header" ;;
  *) fail "qmd-proxy.ts could not be scanned (grep rc=$origin_rc)" ;;
esac

for doc in 'luna-mcp-keys' 'luna-mcp-audit' 'systemctl --user' '/luna/health' 'LUNA_MCP_PUBLIC_URL' 'HIMMEL_REPO' 'QMD_HTTP_TOKEN_FILE' 'LUNA_MCP_KEYS_FILE' 'LUNA_MCP_AUDIT_FILE' 'QMD_CONFIG_FILE'; do
  if grep -qF -- "$doc" "$HERE/README.md"; then pass "README documents $doc"; else fail "README does not document $doc"; fi
done

line='InaccessiblePaths=-%t/bus -%t/systemd -%h/.ssh'
if grep -qxF -- "$line" "$unit"; then pass "unit sets $line"; else fail "unit lacks $line"; fi
if [ "$(grep '^ReadWritePaths=' "$unit")" = 'ReadWritePaths=%h/.local/state/himmel' ]; then pass "unit leaves only the himmel state folder writable"; else fail "unit opens another writable path"; fi

GIT_RE="[\"'\`]git([\"'\` ]|\$)"
printf 'execFile("git", ["status"]);\n' > "$planted/git.ts"
expect_hit "a git command" "$planted/git.ts" "$GIT_RE"
check_none "the service runs no git" "$GIT_RE" "$HERE/src/server.ts" "$HERE/src/core" "$HERE/src/outbox.ts" "$HERE/src/write-policy.ts" "$HERE/src/note-edit.ts" "$HERE/src/egress.ts"

for doc in 'LUNA_MCP_OUTBOX_DIR' 'LUNA_LAND_DIR' 'create_note' 'replace_note' 'edit_note' 'replace_section' 'append_note' 'set_frontmatter' 'move_note' 'list_writes' 'keys -- grant' 'keys -- ungrant' '--write luna' 'luna-mcp-write' 'landing job' 'gitleaks'; do
  if grep -qF -- "$doc" "$HERE/README.md"; then pass "README documents $doc"; else fail "README does not document $doc"; fi
done
timer="$HERE/systemd/luna-land.timer"
for line in 'OnActiveSec=1min' 'OnUnitInactiveSec=2min' 'AccuracySec=5s'; do
  if grep -qxF "$line" "$timer"; then pass "timer sets $line"; else fail "timer lacks $line"; fi
done
job="$HERE/systemd/luna-land.service"
for line in 'OnFailure=luna-land-failed.service' 'Type=oneshot' 'EnvironmentFile=%h/.config/himmel/luna-mcp.env' 'ExecStart=/usr/bin/node %h/.local/share/himmel/luna-mcp/dist/src/cli/land.js run' 'NoNewPrivileges=yes' 'TimeoutStartSec=5min'; do
  if grep -qxF -- "$line" "$job"; then pass "job unit sets $line"; else fail "job unit lacks $line"; fi
done
for line in 'EnvironmentFile=%h/.config/himmel/luna-mcp.env' 'ExecStart=/usr/bin/bash %h/.local/share/himmel/luna-mcp/scripts/land-failed.sh'; do
  if grep -qxF -- "$line" "$HERE/systemd/luna-land-failed.service"; then pass "failure unit sets $line"; else fail "failure unit lacks $line"; fi
done

sink="$tmp/sink.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >>"%s"\nexit "${SINK_RC:-0}"\n' "$tmp/sent" >"$sink"
chmod +x "$sink"
failed_job() { LUNA_LAND_DIR="$tmp/land" LUNA_LAND_ALERT_CMD="$sink" bash "$HERE/scripts/land-failed.sh"; }
sent() { if [ -f "$tmp/sent" ]; then wc -l <"$tmp/sent" | tr -d ' '; else echo 0; fi; }
SINK_RC=1 failed_job
first_rc=$?
SINK_RC=0 failed_job
failed_job
if [ "$first_rc" -ne 0 ] && [ "$(sent)" = 2 ]; then pass "a failed alert is tried again, a sent one is not repeated"; else fail "land-failed.sh sent $(sent) alerts, first rc $first_rc"; fi
rm -f "$tmp/land/failed"
failed_job
if [ "$(sent)" = 3 ]; then pass "after a good run the next failure alerts again"; else fail "land-failed.sh did not alert after the marker was removed"; fi
if grep -qE '^luna-land [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z: ' "$tmp/sent"; then pass "the failure alert carries its time"; else fail "the failure alert lacks a time"; fi

for doc in 'LUNA_LAND_ALERT_CMD' 'LUNA_LAND_CLIPPINGS_OPEN' 'luna-land run' 'luna-land list' 'luna-land show' 'luna-land approve' 'luna-land reject' 'luna-land.timer' 'git revert' '50 MiB'; do
  if grep -qF -- "$doc" "$HERE/README.md"; then pass "README documents $doc"; else fail "README does not document $doc"; fi
done

check_none "nothing still calls the service read-only" 'A read-only MCP|read-only QMD|Read-only HTTPS' "$HERE/README.md" "$HERE/systemd" "$HERE/.claude-plugin/plugin.json"

[ "$failures" -eq 0 ] || { echo "FAILED: $failures"; exit 1; }
echo "all passed"
