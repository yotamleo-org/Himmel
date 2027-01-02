#!/usr/bin/env bash
# Promise: an answer of a Telegram bot by Codex starts only inside the limits its file names, with the user's own approved checks, or not at all.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCH="$SCRIPT_DIR/dispatch-codex-exec.sh"
unset CODEX_CRITICS_FILE CODEX_HOOK_TRUST_CHECK CLAUDECODE CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID HIMMEL_CONSOLE_LEG

fails=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1" >&2; fails=$((fails + 1)); }
has() { if grep -qxF -- "$2" "$3" 2>/dev/null; then pass "$1"; else fail "$1: no line [$2]"; fi; }
hasnt() { if [ -s "$3" ] && ! grep -qF -- "$2" "$3"; then pass "$1"; else fail "$1: found [$2], or nothing was written"; fi; }

# shellcheck source=../lib/himmel-tmp.sh
. "$SCRIPT_DIR/../lib/himmel-tmp.sh" || exit 1
T="$(himmel_tmp_mkdir bot-limits)" || exit 1
trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"
WORK="$T/work"; CLOSED="$T/bridge/bots"; OUTBOX="$T/bridge/outbox.jsonl"; USER_HOME="$T/user-codex"; SEEN="$T/seen"
mkdir -p "$WORK" "$CLOSED" "$USER_HOME" "$SEEN" "$T/jobs"
: > "$OUTBOX"
printf '{"token":"made up"}\n' > "$USER_HOME/auth.json"
HASH="sha256:$(node -e 'console.log(require("crypto").createHash("sha256").update(process.argv[1]).digest("hex"))' \
  '{"event_name":"pre_tool_use","hooks":[{"async":false,"command":"true","timeout":600,"type":"command"}],"matcher":"*"}')"
HOOKS='{"hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"true"}]}]}}'

cat > "$T/codex" <<EOF
#!/usr/bin/env bash
case "\$1" in
  --version) echo "codex-cli 9.9.9"; exit 0 ;;
  sandbox)
    case "\$3" in
      true) exit 0 ;;
      cat) exit 1 ;;
      test) [ "\$5" = "$WORK" ] && exit 0; printf '%s\n' "\$5" >> "$SEEN/probed"; [ "\$5" = "\${LEAK:-}" ] && exit 0; exit 1 ;;
    esac ;;
  exec)
    printf '%s\n' "\$@" > "$SEEN/args"; pwd -P > "$SEEN/cwd"; (cd "\$CODEX_HOME" && pwd -P) > "$SEEN/home"; printf '%s\n' "\${CODEX_SQLITE_HOME:-none}" > "$SEEN/sqlite"
    cp "\$CODEX_HOME/config.toml" "$SEEN/config"; cp "\$CODEX_HOME/hooks.json" "$SEEN/hooks" 2>/dev/null
    cat > "$SEEN/brief" ;;
esac
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/reap"
chmod +x "$T/codex" "$T/reap"
mkdir -p "$USER_HOME/packages/bin"; cp "$T/codex" "$USER_HOME/packages/bin/codex"

limits() { printf '{"cwd":"%s","closed":[%s],"write":[%s],"hosts":[%s]}\n' "$1" "$2" "$3" "$4" > "$T/limits.json"; }
good() { limits "$WORK" "\"$CLOSED\"" "\"$OUTBOX\"" '"github.com","api.github.com"'; }
run() {
  rm -f "${SEEN:?}"/*
  OUT="$(printf 'the question\n' | HIMMEL_BRIDGE_SESSION="${BRIDGE-1}" CODEX_SQLITE_HOME="$USER_HOME" CODEX_HOME="$USER_HOME" CODEX_BIN="${PROGRAM:-$T/codex}" CODEX_JOBS_DIR="$T/jobs" CODEX_REAP_HELPER="$T/reap" \
    HIMMEL_FLOW_RUNS_LEDGER="$T/ledger.jsonl" LEAK="${LEAK:-}" "${STARTED_BY[@]}" bash "$DISPATCH" --bot-limits "$T/limits.json" "$@" 2>&1)"
  RC=$?
}
STARTED_BY=(env)
refused() {
  if [ "$RC" -eq 2 ] && [ ! -e "$SEEN/args" ] && grep -qF -- "$2" <<< "$OUT"; then pass "$1"; else fail "$1: rc=$RC, $OUT"; fi
}
approve() { printf '[mcp_servers.notes]\ncommand = "x"\n\n[hooks.state."%s/hooks.json:pre_tool_use:0:0"]\ntrusted_hash = "%s"\n' "$USER_HOME" "$HASH" > "$USER_HOME/config.toml"; }

echo "--- a good file"
printf '%s\n' "$HOOKS" > "$USER_HOME/hooks.json"; approve; cp "$USER_HOME/config.toml" "$T/config.before"
good; run --stdin-brief --json
if [ "$RC" -eq 0 ]; then pass "the answer starts"; else fail "the answer starts: rc=$RC $OUT"; fi
has "it runs in the folder of the file" "$WORK" "$SEEN/cwd"
has "the question arrives" "the question" "$SEEN/brief"
has "an unknown setting stops Codex" "--strict-config" "$SEEN/args"
hasnt "no flag replaces the limits" "--sandbox" "$SEEN/args"
has "reading is open" '":root" = "read"' "$SEEN/config"
has "the closed folder is closed" "\"$CLOSED\" = \"deny\"" "$SEEN/config"
has "the user's own Codex folder is closed" "\"$USER_HOME\" = \"deny\"" "$SEEN/config"
has "the named file is writable" "\"$OUTBOX\" = \"write\"" "$SEEN/config"
if [ "$(grep -c '= "write"$' "$SEEN/config")" = 1 ]; then pass "nothing else is writable"; else fail "nothing else is writable"; fi
has "a named host is open" '"github.com" = "allow"' "$SEEN/config"
if [ "$(grep -c '= "allow"$' "$SEEN/config")" = 2 ]; then pass "no other host is open"; else fail "no other host is open"; fi
has "the hosts are kept by Codex's own gate" 'network_proxy = true' "$SEEN/config"
has "the project's own settings are not trusted" 'trust_level = "untrusted"' "$SEEN/config"
hasnt "the user's tool servers stay out" "mcp_servers" "$SEEN/config"
has "the user's checks run" 'hooks = true' "$SEEN/config"
has "the user's checks come along" "$HOOKS" "$SEEN/hooks"
has "with the approval the user gave" "trusted_hash = \"$HASH\"" "$SEEN/config"
H="$(cat "$SEEN/home" 2>/dev/null)"
has "for the place they stand at now" "[hooks.state.\"$H/hooks.json:pre_tool_use:0:0\"]" "$SEEN/config"
has "the closed folder is tried before the start" "$CLOSED" "$SEEN/probed"
if [ -n "$H" ] && [ "$H" != "$USER_HOME" ] && [ ! -e "$H" ]; then pass "the folder made for the run is gone"; else fail "the folder made for the run is gone: $H"; fi
if cmp -s "$USER_HOME/config.toml" "$T/config.before"; then pass "the user's own settings are untouched"; else fail "the user's own settings are untouched"; fi

has "Codex keeps its records in that folder too" "none" "$SEEN/sqlite"

good; PROGRAM="$USER_HOME/packages/bin/codex" run --stdin-brief
has "a Codex that lives in the user's Codex folder can still start" "\"$USER_HOME/packages/bin\" = \"read\"" "$SEEN/config"
has "and the folder around it stays closed" "\"$USER_HOME\" = \"deny\"" "$SEEN/config"

cp "$T/codex" "$USER_HOME/codex"; PROGRAM="$USER_HOME/codex" run --stdin-brief
refused "a Codex directly in the user's Codex folder would open that folder" "lies in a closed folder"
mkdir -p "$CLOSED/bin"; cp "$T/codex" "$CLOSED/bin/codex"; PROGRAM="$CLOSED/bin/codex" run --stdin-brief
refused "a Codex inside a closed folder would open a part of it" "lies in a closed folder"
limits "$WORK" '' "\"$OUTBOX\",\"$OUTBOX\"" ''; run --stdin-brief
if [ "$(grep -c '= "write"$' "$SEEN/config")" = 1 ]; then pass "a path named twice stands there once"; else fail "a path named twice stands there once"; fi

echo "--- who may start it"
good; BRIDGE='' run --stdin-brief
refused "a start that is not the bridge's" "only for the Telegram bridge"
CODEX_THREAD_ID=1 run --stdin-brief
refused "a start with the mark of an agent" "not for a session of an agent"
# shellcheck disable=SC2016 # the inner shell expands it
STARTED_BY=(bash -c 'exec -a claude bash -c "\"\$@\"; exit \$?" claude "$@"' _); run --stdin-brief
refused "a start below an agent that took its mark away" "comes from an agent"
STARTED_BY=(env)

echo "--- no hosts"
limits "$WORK" "\"$CLOSED\"" "\"$OUTBOX\"" ''; run --stdin-brief
has "without hosts the network is off" 'enabled = false' "$SEEN/config"
hasnt "and no host is open" '"allow"' "$SEEN/config"

echo "--- limits that do not hold"
good; LEAK="$CLOSED" run --stdin-brief
refused "a closed folder that can be read stops the start" "probe failed (deny)"

echo "--- the user's checks"
: > "$USER_HOME/config.toml"; run --stdin-brief
refused "a check without an approval stops the start" "is not approved"
approve; printf '%s\n' "${HOOKS/true/false}" > "$USER_HOME/hooks.json"; run --stdin-brief
refused "a check that changed after the approval stops the start" "changed since"
printf '%s\n' "${HOOKS%\}},\"more\":1}" > "$USER_HOME/hooks.json"; run --stdin-brief
refused "a file of checks Codex would not load stops the start" "would load no hooks"
printf '%s\n' "$HOOKS" > "$USER_HOME/hooks.json"
approve; printf 'hooks.PreToolUse = []\n%s\n' "$(cat "$USER_HOME/config.toml")" > "$USER_HOME/config.toml"; run --stdin-brief
refused "checks in a short form stop the start" "checks in config.toml"
approve; printf '\n[features]\nhooks = true\n' >> "$USER_HOME/config.toml"; run --stdin-brief
has "the switch for checks is no check" "the question" "$SEEN/brief"
approve; printf '\n[[hooks.PreToolUse]]\nmatcher = "*"\n' >> "$USER_HOME/config.toml"; run --stdin-brief
refused "checks that cannot be taken over stop the start" "checks in config.toml"
approve

echo "--- files that are refused"
limits "$WORK" "\"$T/bridge\"" "\"$OUTBOX\"" ''; run --stdin-brief
refused "a path closed and writable at once" "closed and writable at once"
mkdir -p "$T/above/work"; limits "$T/above/work" '' "\"$T/above\"" ''; run --stdin-brief
refused "a writable folder above the bot's" "would be writable"
limits "$WORK" "\"$T/missing\"" '' ''; run --stdin-brief
refused "a closed path that is not there" "does not exist"
for whole in /. //; do
  limits "$WORK" '' "\"$whole\"" ''; run --stdin-brief
  refused "the whole disk, written as $whole" "the whole disk"
done
mkdir -p "$T/all*"; ln -s "$T/all*" "$T/link"; limits "$WORK" "\"$T/link\"" '' ''; run --stdin-brief
refused "a link to a path that is no plain one" "not a plain full path"
limits "$WORK" '"bridge/bots"' '' ''; run --stdin-brief
refused "a path that is not a full one" "not a plain full path"
for host in '*' '*.github.com' 'github.com:443' 'https://github.com' ''; do
  limits "$WORK" '' '' "\"$host\""; run --stdin-brief
  refused "the host [$host]" "a host is not a plain name"
done
printf '{"cwd":"%s","closed":[],"write":[],"hosts":[],"sandbox":"off"}\n' "$WORK" > "$T/limits.json"; run --stdin-brief
refused "a file with one more word" "need exactly"

echo "--- flags that would widen the limits"
good; run --stdin-brief -s workspace-write
refused "a sandbox of the caller" "a caller-named sandbox is refused"
run --shared-branch some-branch --stdin-brief
refused "a shared branch" "are exclusive"
run --stdin-brief -c 'default_permissions="x"'
refused "a setting of the caller" "config-override flag"

if [ "$fails" -eq 0 ]; then echo "PASS"; else echo "$fails failed" >&2; exit 1; fi
