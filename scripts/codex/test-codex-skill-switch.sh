#!/usr/bin/env bash
# Promise: a role skill that plain Codex shows, a role that misses its own, or an installer that breaks what Codex wrote into config.toml fails here, with the real Codex.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=../lib/timeout-bin.sh
. "$HERE/../lib/timeout-bin.sh"
VER="${CODEX_TRIAL_VERSION:-0.180.0}"
. "$HERE/../lib/prim.sh" || exit 1
T="$(tmpdir)" || exit 1
trap 'rm -rf "$T"' EXIT
passes=0 fails=0
row() { if [ "$1" = 0 ]; then echo "ok   $2"; passes=$((passes + 1)); else echo "FAIL $2"; fails=$((fails + 1)); fi; }

T="$(cd "$T" && pwd -P)" || exit 1
export CODEX_HOME="$T/home" HOME="$T/user" T3CODE_HOME="$T/t3"
mkdir -p "$HOME"
if [ -n "${CODEX_BIN:-}" ]; then
    CX="$(command -v "$CODEX_BIN")" || exit 1
    CX="$(cd "$(dirname "$CX")" && pwd -P)/$(basename "$CX")" || exit 1
else
    if ! (cd "$T" && npm init -y >/dev/null 2>&1 && npm install --no-audit --no-fund --fetch-retries=1 "@openai/codex@$VER" >npm.log 2>&1); then
        if grep -qE 'EAI_AGAIN|ENOTFOUND|ENETUNREACH' "$T/npm.log"; then
            echo "SKIP test-codex-skill-switch: no network to fetch Codex $VER; set CODEX_BIN to use an installed one"
            exit 0
        fi
        tail -20 "$T/npm.log"; echo "FAIL npm install"; exit 1
    fi
    CX="$T/node_modules/.bin/codex"
fi
"$CX" --version
export T3_CP_REGISTRY="$T/registry.json" T3_CP_AGY_PROFILES="$T/resolve.sh"
mkdir -p "$CODEX_HOME/skills" "$T/work"
for s in role-alpha role-beta; do
    mkdir -p "$T/role-skills/$s"
    printf -- '---\nname: %s\ndescription: Trial skill %s for the switch test.\n---\n\nBody of %s.\n' "$s" "$s" "$s" >"$T/role-skills/$s/SKILL.md"
done
mkdir -p "$CODEX_HOME/skills/plain-gamma"
printf -- '---\nname: plain-gamma\ndescription: The plain skill.\n---\n' > "$CODEX_HOME/skills/plain-gamma/SKILL.md"
git init -q "$T/work" || exit 1
user_skill="$CODEX_HOME/skills/user-alpha/SKILL.md"
project_skill="$T/work/.agents/skills/project-alpha/SKILL.md"
role_alpha="$CODEX_HOME/skills/himmel-roles/role-alpha/SKILL.md"
role_beta="$CODEX_HOME/skills/himmel-roles/role-beta/SKILL.md"
mkdir -p "$(dirname "$user_skill")" "$(dirname "$project_skill")"
printf -- '---\nname: role-alpha\ndescription: The user copy.\n---\n' > "$user_skill"
printf -- '---\nname: role-alpha\ndescription: The project copy.\n---\n' > "$project_skill"
printf '%s\n' '{"profiles":{"alpha":{"fromAgy":"alpha"},"beta":{"fromAgy":"beta"}}}' > "$T3_CP_REGISTRY"
cat > "$T3_CP_AGY_PROFILES" <<'EOF'
printf '%s\trole-%s\n' "${0%/*}/role-skills" "$3"
EOF
printf '# keep the comment\nmodel = "test"\n[features]\n' > "$CODEX_HOME/config.toml"
installer() { bash "$HERE/codex-profiles.sh" "$@"; }
installer --apply; row $? "the real installer applies"
"$CX" mcp add fixture -- /bin/echo keep-me; row $? "Codex writes an MCP server"
"$CX" features enable shell_snapshot; row $? "Codex writes a feature setting"
cp "$CODEX_HOME/config.toml" "$T/config.codex"
installer --apply; row $? "the installer accepts both Codex writes"
cmp -s "$CODEX_HOME/config.toml" "$T/config.codex"; row $? "the installer preserves the file Codex wrote"
grep -qF 'keep-me' "$CODEX_HOME/config.toml" && grep -q '^shell_snapshot = true$' "$CODEX_HOME/config.toml"
row $? "both Codex changes survive"
A="$(installer --instance alpha | jq -er '.launchArgs | ltrimstr("-c '\''") | rtrimstr("'\''")')"
B="$(installer --instance beta | jq -er '.launchArgs | ltrimstr("-c '\''") | rtrimstr("'\''")')"

prompt() { (cd "$T/work" && ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 60} "$CX" debug prompt-input "$@" hello 2>"$T/err"); }
listed() { jq -r '.. | strings' <<<"$1" | python3 -I "$HERE/profile-config.py" prompt-paths; }
has() { grep -qxF -- "$2" <<<"$1"; }
capture_trial() {
    local label="$1" result
    shift
    if ! result="$("$@")" || [ -z "$result" ]; then
        printf 'FAIL 16 %s\n' "$label" >&2
        head -c 800 "$T/err" >&2
        return 1
    fi
    printf '%s\n' "$result"
}
p0="$(capture_trial "plain prompt failed" prompt)" || exit 1
pa="$(capture_trial "entry A prompt failed" prompt -c "$A")" || exit 1
pb="$(capture_trial "entry B prompt failed" prompt -c "$B")" || exit 1
p0="$(listed "$p0")"; pa="$(listed "$pa")"; pb="$(listed "$pb")"
has "$p0" "$CODEX_HOME/skills/plain-gamma/SKILL.md"; row $? "plain Codex lists the plain skill"
has "$p0" "$user_skill" && has "$p0" "$project_skill" && ! has "$p0" "$role_alpha" && ! has "$p0" "$role_beta"
row $? "plain Codex lists both same-name skills and hides the role copies"
has "$pa" "$role_alpha" && ! has "$pa" "$role_beta" && has "$pa" "$user_skill" && has "$pa" "$project_skill"
row $? "entry A adds its role copy beside the same-name skills"
has "$pb" "$role_beta" && ! has "$pb" "$role_alpha" && has "$pb" "$user_skill" && has "$pb" "$project_skill"
row $? "entry B adds its role copy beside the same-name skills"

cat >"$T/ask.mjs" <<'EOF'
import { spawn } from "node:child_process";
const [bin, cwd, ...args] = process.argv.slice(2);
const p = spawn(bin, ["app-server", "-c", "thread_unload_delay_secs=0", ...args], { cwd, stdio: ["pipe", "pipe", "inherit"] });
const send = (o) => p.stdin.write(JSON.stringify(o) + "\n");
let received = false;
const timer = setTimeout(() => {
  console.error("app-server trial did not complete in 45 s");
  p.kill("SIGKILL");
  process.exit(1);
}, 45000);
p.on("close", (code) => {
  clearTimeout(timer);
  process.exitCode = received && code === 0 ? 0 : 1;
});
let buf = "";
p.stdout.on("data", (d) => {
  buf += d;
  for (let at; (at = buf.indexOf("\n")) >= 0; buf = buf.slice(at + 1)) {
    let m; try { m = JSON.parse(buf.slice(0, at)); } catch { continue; }
    if (m.id === 1) { send({ method: "initialized" }); send({ id: 2, method: "skills/list", params: { cwds: [cwd], forceReload: true } }); }
    if (m.id === 2) {
      if (m.error) {
        console.error(JSON.stringify(m.error));
      } else {
        for (const s of m.result.data.flatMap((e) => e.skills)) console.log(s.path + "=" + s.enabled);
        received = true;
      }
      p.stdin.end();
    }
  }
});
send({ id: 1, method: "initialize", params: { clientInfo: { name: "trial", title: "trial", version: "1.0.0" } } });
EOF
ask() { node "$T/ask.mjs" "$CX" "$T/work" "$@" 2>"$T/err"; }
s0="$(capture_trial "plain app-server call failed" ask)" || exit 1
sa="$(capture_trial "entry A app-server call failed" ask -c "$A")" || exit 1
sb="$(capture_trial "entry B app-server call failed" ask -c "$B")" || exit 1
states() {
    grep -qxF "$role_alpha=$2" <<<"$1" && grep -qxF "$role_beta=$3" <<<"$1" &&
        grep -qxF "$user_skill=true" <<<"$1" && grep -qxF "$project_skill=true" <<<"$1"
}
states "$s0" false false; row $? "app server, no argument: only the role copies are disabled"
states "$sa" true false; row $? "app server, entry A: its role copy is enabled"
states "$sb" false true; row $? "app server, entry B: its role copy is enabled"
cmp -s "$CODEX_HOME/config.toml" "$T/config.codex"; row $? "prompt and app server left the settings file as it was"
installer --remove; row $? "installer removes the generated block"
grep -qF 'keep-me' "$CODEX_HOME/config.toml" && grep -q '^shell_snapshot = true$' "$CODEX_HOME/config.toml"
row $? "remove preserves both Codex changes"

export CODEX_HOME="$T/empty-home"
installer --apply; row $? "installer creates a config that only has its block"
"$CX" mcp add appended -- /bin/echo keep-empty; row $? "Codex appends a table after that block"
installer --apply; row $? "installer accepts the added table in an initially absent config"
installer --remove; row $? "installer removes its block and preserves the new config"
grep -qF 'keep-empty' "$CODEX_HOME/config.toml"; row $? "Codex's appended table survives on its own"
echo "pass=$passes fail=$fails"
[ "$fails" = 0 ]
