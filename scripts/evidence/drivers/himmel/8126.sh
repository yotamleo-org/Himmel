#!/usr/bin/env bash
# feature: install
# verify: fix
# evidence: the installer gives Codex's search-server entry a helper program that hands Codex the sign-in from the token file when it connects, with no variable set; with no token file the installer and the doctor say Codex cannot sign in
# mutate: scripts/codex/install-himmel-codex.sh::set_qmd_helper "$command"
# not-shown: a real Codex and a real search server: Codex is a stand-in, the helper is run the way the entry names it, and the token is made up by this script
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v python3 >/dev/null 2>&1 || { echo "setup: no python3"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: no jq"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || { echo "setup: no scratch directory"; exit 2; }
co="$PWD"

unset QMD_HTTP_TOKEN QMD_HTTP_AUTH_FILE QMD_HTTP_TOKEN_FILE QMD_MCP_URL XDG_CONFIG_HOME
export HOME="$w/home" CODEX_HOME="$w/codex" CLAUDE_DIR="$w/claude" CODEX_BIN="$w/codex-cli" HIMMEL_CODEX_FLOOR_DIR="$w/nofloor"
conf="$HOME/.config/qmd"
mkdir -p "$conf" "$CODEX_HOME" "$CLAUDE_DIR" || { echo "setup: no scratch directories"; exit 2; }
(cd "$CODEX_HOME" && mkdir -p "plugins/cache/himmel/himmel-ops/local")
cat >"$CODEX_BIN" <<'STUB'
#!/usr/bin/env bash
set -u
case "$*" in
  --version) echo 'codex-cli 0.173.0' ;;
  'plugin marketplace list') echo himmel ;;
  'plugin list') echo 'himmel-ops@himmel installed, enabled' ;;
  'mcp get qmd') exit 1 ;;
  'mcp add qmd --url '*)
      printf '[mcp_servers.qmd]\nurl = "%s"\n' "$5" >>"$CODEX_HOME/config.toml"
      [ "${6:-}" != --bearer-token-env-var ] || printf 'bearer_token_env_var = "%s"\n' "$7" >>"$CODEX_HOME/config.toml" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$CODEX_BIN" || { echo "setup: no stand-in Codex"; exit 2; }

file="$conf/http-token"
tok="made-up-$((8126 * 7919))"
{ printf '%s\n' "$tok" >"$file" && chmod 600 "$file"; } || { echo "setup: no token file"; exit 2; }
cfg="$CODEX_HOME/config.toml"
plain() { sed -e "s|$w|<scratch>|g" -e "s|$co|<checkout>|g"; }
install() { bash scripts/codex/install-himmel-codex.sh --plugins=himmel-ops >"$w/said" 2>&1 || { plain <"$w/said" | tail -n 3; fail "the installer ended in an error"; }; }

echo "Fixture: a stand-in Codex, a made-up token in the token file, no token variable set."
install
[ -f "$cfg" ] || fail "the installer wrote no entry for the search server"
echo "keys in Codex's entry: $(sed -n '/^\[mcp_servers\.qmd\]/,$s/^\([a-z_]*\) = .*/\1/p' "$cfg" | LC_ALL=C sort | tr '\n' ' ')"
! grep -qF "$tok" "$cfg" || fail "the token is written into Codex's config"
helper="$(sed -n "s/^http_headers_helper = '\(.*\)'\$/\1/p" "$cfg")"
[ -n "$helper" ] || fail "Codex's entry names no helper program, so its sign-in depends on a variable a Codex may be started without"
header="$(sh -c "$helper" 2>/dev/null)"
[ "$header" = "{\"Authorization\":\"Bearer $tok\"}" ] || fail "the helper does not hand Codex the sign-in from the token file"
echo "with the token file: the helper hands Codex the sign-in built from it; the config holds no token"

rm -f "$file"
header="$(sh -c "$helper" 2>/dev/null)"
echo "with no token file the helper answers: $header"
[ "$header" = '{}' ] || fail "with no token file the helper still sends a sign-in"
install
said="$(grep -m 1 '^WARN .*Codex cannot sign in' "$w/said")"
[ -n "$said" ] || fail "with no token file the installer says nothing about the sign-in"
echo "installer: ${said%% in /*}"
said="$(bash scripts/himmel-doctor.sh --root "$co" --only C151 --no-color 2>/dev/null | grep -m 1 -E '^WARN +C151')"
[ -n "$said" ] || fail "with no token file the doctor does not warn"
echo "doctor: ${said%% from /*}"
echo "EVIDENCE-CLAIM holds"
