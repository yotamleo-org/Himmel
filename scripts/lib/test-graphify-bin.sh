#!/usr/bin/env bash
# scripts/lib/test-graphify-bin.sh — smoke test for graphify-bin.sh resolver
# (installs from upstream PyPI).
#
# Hermetic: the operator machine already carries a REAL `uv tool install
# graphifyy` — every scenario below scrubs any PATH dir carrying a real `uv` or
# `graphify` (scripts/lib/hermetic-path.sh scrub_path) before layering in a stub
# `uv` (argv-logging to a file, behavior controlled by env vars) ahead of it.
# No network, no real installs.
#
# The stub dir also carries a pre-linked floor of bash + the utilities the target
# reaches for. That is not optional decoration: scrub_path drops a
# PATH dir wholesale, so on any distro that packages a scrubbed tool into
# /usr/bin the scrub takes the interpreter with it. See the tool-floor block
# below for the contract and for how the floor was measured.
#
# Validates:
#   1. graphify_install_hint emits the uv-tool-install recipe pinned to a
#      specific PyPI VERSION of graphifyy (not `latest`, not a git ref), with a
#      GRAPHIFY_VERSION override; the version-pin policy has its own assertion.
#   2. has_graphify is presence-only.
#   3. missing -> exactly one `uv tool install` call; graphify then resolvable.
#   4. idempotent re-run -> still exactly one call total (skip, adopt as
#      himmel-pin — the uv-resolved version equals the pinned version).
#   5. foreign install (uv tool list shows graphifyy at a DIFFERENT version, OR a
#      uv package whose version can't be read, OR a bare PATH-resolved graphify
#      with no uv package at all) -> adopted, ZERO install calls, every way.
#   6. no uv on PATH / install failure / installed-but-unresolvable -> WARN +
#      honest nonzero rc, never crashes.
#   7. consumer wiring — setup.sh/adopt.sh source graphify-bin.sh and call
#      graphify_install (regression guard for the opt-in wiring itself).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib/graphify-bin.sh
# shellcheck disable=SC1091  # sourced file not in input on test-only commits
. "$SCRIPT_DIR/graphify-bin.sh"
# shellcheck source=scripts/lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/hermetic-path.sh"
unset UV_TOOL_BIN_DIR GRAPHIFY_PLATFORM_OVERRIDE GRAPHIFY_MCP_HOLDER_DETAILS

pass=0
fail=0
assert() {
  local desc="$1"; shift
  if "$@"; then
    pass=$((pass+1))
    echo "  ok: $desc"
  else
    fail=$((fail+1))
    echo "  FAIL: $desc"
  fi
}

fail() { echo "  FATAL: $*" >&2; exit 1; }

tmpdir="$(mktemp -d -t graphify-bin.XXXXXX)"
unset CLAUDE_CONFIG_DIR
export GRAPHIFY_PLUGIN_DIR="$tmpdir/default-gplug"
holder_pid=""
trap '[ -n "$holder_pid" ] && kill "$holder_pid" 2>/dev/null; rm -rf "$tmpdir"' EXIT

HERMETIC_UTILS="bash env cat chmod cp dirname grep head mkdir mktemp mv rm sed uname"

link_engine_if_present() {
  command -v "$1" >/dev/null 2>&1 && link_hermetic_tool "$1" "$2"
  return 0
}

build_hermetic_bin() {
  local _dir="$1"; shift
  local _t
  mkdir -p "$_dir"
  for _t in $HERMETIC_UTILS; do link_hermetic_tool "$_t" "$_dir"; done
  for _t in "$@"; do link_engine_if_present "$_t" "$_dir"; done
}

base_path="$(scrub_path "$PATH" uv graphify)"

stub_dir="$tmpdir/stub"
build_hermetic_bin "$stub_dir/bin" node python3 python
utils_bin="$tmpdir/utils-bin"
build_hermetic_bin "$utils_bin" node python3 python

pinned_ver="$(env -u GRAPHIFY_VERSION bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_version')"
export STUB_UV_GIT_VERSION="$pinned_ver"

echo "[test-graphify-bin] graphify_install_hint (yotamleo-org/graphify fork pinned by commit sha)"
hint="$(env -u GRAPHIFY_VERSION bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_install_hint')"
assert "hint uses uv tool install" grep -q '^uv tool install ' <<<"$hint"
assert "hint installs graphifyy[ollama] from the fork at a 40-hex commit sha, single-quoted (no [kimi] extra)" \
  grep -qE "'graphifyy\[ollama\] @ git\+https://github\.com/yotamleo-org/graphify@[0-9a-f]{40}'" <<<"$hint"
fork_ref="$(env -u GRAPHIFY_FORK_REF bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_fork_ref')"
assert "hint installs the resolver's own fork commit" grep -qF "yotamleo-org/graphify@$fork_ref'" <<<"$hint"
assert "default fork ref is the fork build hand-rebased on upstream 0.9.131 with the mcp below-3 bound" \
  test "$fork_ref" = "194e1d01b70c783df2197461aa1a8d3ac0106148"
assert "default version is the fork stamp 0.9.131+himmel.2" \
  test "$(env -u GRAPHIFY_VERSION bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_version')" = "0.9.131+himmel.2"
assert "upstreams.json graphify synced_base is 0.9.131" \
  test "$(node -e 'const r=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const l=Array.isArray(r)?r:(r.upstreams||r.entries||[]);console.log(l.find(e=>e.name==="graphify").synced_base)' "$SCRIPT_DIR/../upstreams.json")" = "0.9.131"
assert "hint carries --with mcp (upstream keeps the mcp dep optional)" \
  grep -q -- '--with ' <<<"$hint"
assert "hint binds the patched mcp floor, single-quoted (the extras do not pull mcp in)" \
  grep -qF -- "--with 'mcp>=1.30.0,<3' '" <<<"$hint"

echo "[test-graphify-bin] pin policy: the configured version IS a semver, not a movable ref"
# shellcheck disable=SC2016
assert "default GRAPHIFY_VERSION is a semver (X.Y.Z...)" \
  bash -c 'printf "%s" "$1" | grep -qE "^[0-9]+\.[0-9]+\.[0-9]+"' _ "$pinned_ver"
# shellcheck disable=SC2016
assert "default pin is a fork build stamp (X.Y.Z+himmel.N)" \
  bash -c 'printf "%s" "$1" | grep -qE "^[0-9]+\.[0-9]+\.[0-9]+\+himmel\.[0-9]+$"' _ "$pinned_ver"

# shellcheck disable=SC2016
assert "default pin is at or past the advisory-free lock fork build 0.9.94+himmel.4" \
  bash -c '. "$1/graphify-bin.sh"; ! _graphify_version_lt "$2" "0.9.94+himmel.4"' _ "$SCRIPT_DIR" "$pinned_ver"

echo "[test-graphify-bin] GRAPHIFY_VERSION override"
override_hint="$(GRAPHIFY_VERSION=9.9.9 graphify_install_hint)"
assert "hint honors GRAPHIFY_VERSION override (PyPI == spec, no git source)" grep -q 'graphifyy\[ollama\]==9.9.9' <<<"$override_hint"
# shellcheck disable=SC2016
assert "GRAPHIFY_VERSION override carries no git source" bash -c '! grep -q "git+" <<<"$1"' _ "$override_hint"
ref_hint="$(env -u GRAPHIFY_VERSION GRAPHIFY_FORK_REF=abc123 bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_install_hint')"
assert "hint honors GRAPHIFY_FORK_REF override" grep -q 'yotamleo-org/graphify@abc123' <<<"$ref_hint"

echo "[test-graphify-bin] has_graphify is presence-only"
noreal_home="$tmpdir/noreal"; mkdir -p "$noreal_home"
noreal_out=$(PATH="$utils_bin:$base_path" HOME="$noreal_home" GRAPHIFY_PLUGIN_DIR="$noreal_home/gplug" \
  bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; if has_graphify; then echo "HG=yes"; else echo "HG=no"; fi' 2>&1)
assert "has_graphify=false with no graphify on PATH" grep -q '^HG=no$' <<<"$noreal_out"

cat > "$stub_dir/bin/uv" <<'STUB'
#!/usr/bin/env bash
echo "UV $*" >> "${UV_LOG:?}"
if [ "$1" = "tool" ] && [ "$2" = "list" ]; then
  [ -f "${UV_LIST_FILE:?}" ] && cat "$UV_LIST_FILE"
  exit 0
fi
if [ "$1" = "tool" ] && [ "$2" = "dir" ]; then
  printf '%s\n' "${UV_TOOL_DIR:?}"
  exit 0
fi
if [ "$1" = "tool" ] && [ "$2" = "install" ]; then
  [ "${STUB_UV_INSTALL_RC:-0}" -eq 0 ] || exit "${STUB_UV_INSTALL_RC}"
  scoped=0; [ -n "${UV_TOOL_BIN_DIR:-}" ] && scoped=1
  force=0
  for a in "$@"; do [ "$a" = "--force" ] && force=1; done
  echo "UVDIR ${UV_TOOL_DIR:-unset} scoped=$scoped" >> "$UV_LOG"
  [ "$scoped" -eq 1 ] && [ "${STUB_UV_STAGE_RC:-0}" -ne 0 ] && exit "$STUB_UV_STAGE_RC"
  [ "$force" -eq 1 ] && [ "${STUB_UV_FORCE_RC:-0}" -ne 0 ] && exit "$STUB_UV_FORCE_RC"
  # Scan argv for the graphifyy==<ver> package spec (after the de-fork the
  # install has no --from; the package spec IS the source). Echo the resolved
  # version back into `uv tool list` exactly as a real uv install would, so the
  # resolver's version-based provenance probe is exercised against real output.
  ver="0.0.0"; has_openai=0
  for a in "$@"; do
    case "$a" in
      graphifyy\[*\]\ @\ git+*) ver="${STUB_UV_GIT_VERSION:?}"       # fork git ref: the stamped version
                          case "$a" in *ollama*) has_openai=1 ;; esac ;;
      graphifyy==*)       ver="${a#graphifyy==}" ;;     # bare pin: graphifyy==X
      graphifyy\[*\]==*)  ver="${a##*==}"               # extras pin: graphifyy[all]==X
                          case "$a" in *ollama*) has_openai=1 ;; esac ;;
    esac
  done
  [ -n "${STUB_UV_NO_OPENAI:-}" ] && has_openai=0
  venv="${UV_TOOL_DIR:?}/graphifyy"
  [ "$force" -eq 1 ] && rm -rf "$venv"
  pkg="$venv/lib/site/graphify"
  mkdir -p "$venv/bin" "$pkg/skills/claude/references"
  printf 'requirements = [{ name = "graphifyy" }]\n' > "$venv/uv-receipt.toml"
  printf 'STUB SKILL BODY v%s\n' "$ver" > "$pkg/skill.md"
  printf 'stub ref v%s\n' "$ver" > "$pkg/skills/claude/references/quickstart.md"
  cat > "$venv/bin/python" <<PYEOF
#!/usr/bin/env bash
[ "\$1" = -I ] && shift   # the mcp probe runs isolated
case "\$2" in
  *__file__*)           printf '%s\n' "$pkg" ;;
  *importlib.metadata*) printf '%s\n' "$ver" ;;
  *openai*)             [ "$has_openai" = 1 ] ;;
  *mcp*)                exit 0 ;;
  *)                    exit 1 ;;
esac
PYEOF
  chmod +x "$venv/bin/python"
  if [ "$scoped" -eq 0 ]; then
    { grep -v '^graphifyy ' "${UV_LIST_FILE:?}" 2>/dev/null; printf 'graphifyy v%s\n' "$ver"; } > "$UV_LIST_FILE.new"
    mv "$UV_LIST_FILE.new" "$UV_LIST_FILE"
  fi
  shim_dir="${UV_TOOL_BIN_DIR:-${UV_BIN_DIR:?}}"
  mkdir -p "$shim_dir"
  cat > "$shim_dir/graphify" <<INNER
#!/usr/bin/env bash
[ -n "\${GRAPHIFY_ENV_LOG:-}" ] && echo "graphify \$* NO_AUTO_REFRESH=\${GRAPHIFY_NO_AUTO_REFRESH:-unset}" >> "\$GRAPHIFY_ENV_LOG"
[ "\$1" = "--version" ] && { echo "graphify $ver"; exit 0; }
echo "GRAPHIFY STUB \$*"
INNER
  chmod +x "$shim_dir/graphify"
  exit 0
fi
exit 0
STUB
chmod +x "$stub_dir/bin/uv"

echo "[test-graphify-bin] missing -> exactly one uv install call; then idempotent re-run"
fresh_home="$tmpdir/fresh"; mkdir -p "$fresh_home"
fresh_tools="$tmpdir/fresh-tools"; mkdir -p "$fresh_tools"
fresh_list="$tmpdir/fresh-list"; : > "$fresh_list"
fresh_bin="$tmpdir/fresh-bin"; mkdir -p "$fresh_bin"
fresh_log="$tmpdir/fresh-uvlog"; : > "$fresh_log"
fresh_path="$fresh_bin:$stub_dir/bin:$base_path"

out=$(HOME="$fresh_home" GRAPHIFY_PLUGIN_DIR="$fresh_home/gplug" PATH="$fresh_path" UV_TOOL_DIR="$fresh_tools" UV_LIST_FILE="$fresh_list" \
      UV_BIN_DIR="$fresh_bin" UV_LOG="$fresh_log" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_install; echo "RC=$?"' 2>&1)
assert "missing: rc 0" grep -q '^RC=0$' <<<"$out"
assert "missing: exactly one uv tool install call" test "$(grep -c 'UV tool install' "$fresh_log")" -eq 1
assert "missing: install argv carries --with mcp + graphifyy[ollama] from the fork git ref (no [kimi] extra)" \
  grep -qE 'UV tool install --with mcp>=1\.30\.0,<3 graphifyy\[ollama\] @ git\+https://github\.com/yotamleo-org/graphify@[0-9a-f]{40}$' "$fresh_log"
assert "missing: the installed version reads back as the pin (graphify_source=himmel-pin)" \
  grep -qx "graphifyy v$pinned_ver" "$fresh_list"
assert "missing: graphify shim landed on PATH" test -x "$fresh_bin/graphify"
assert "missing: has_graphify true post-install" \
  env PATH="$fresh_path" HOME="$fresh_home" GRAPHIFY_PLUGIN_DIR="$fresh_home/gplug" bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; has_graphify'

out2=$(HOME="$fresh_home" GRAPHIFY_PLUGIN_DIR="$fresh_home/gplug" PATH="$fresh_path" UV_TOOL_DIR="$fresh_tools" UV_LIST_FILE="$fresh_list" \
       UV_BIN_DIR="$fresh_bin" UV_LOG="$fresh_log" \
       bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_install; echo "RC=$?"' 2>&1)
assert "idempotent re-run: rc 0" grep -q '^RC=0$' <<<"$out2"
assert "idempotent re-run: reports adopted himmel-pin" grep -q 'source=himmel-pin' <<<"$out2"
assert "idempotent re-run: still exactly one install call total" test "$(grep -c 'UV tool install' "$fresh_log")" -eq 1

echo "[test-graphify-bin] foreign uv-list entry (different version), binary NOT resolvable -> WARN + nonzero, no install (CR-r2)"
funiv_home="$tmpdir/foreignuv"; mkdir -p "$funiv_home"
funiv_tools="$tmpdir/foreignuv-tools"; mkdir -p "$funiv_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy" }]\n' > "$funiv_tools/graphifyy/uv-receipt.toml"
funiv_list="$tmpdir/foreignuv-list"; printf 'graphifyy v1.2.3\n' > "$funiv_list"
funiv_log="$tmpdir/foreignuv-uvlog"; : > "$funiv_log"
funiv_path="$stub_dir/bin:$base_path"

out=$(HOME="$funiv_home" GRAPHIFY_PLUGIN_DIR="$funiv_home/gplug" PATH="$funiv_path" UV_TOOL_DIR="$funiv_tools" UV_LIST_FILE="$funiv_list" \
      UV_BIN_DIR="$tmpdir/foreignuv-bin" UV_LOG="$funiv_log" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_install; echo "RC=$?"' 2>&1)
assert "foreign(uv-list, unresolvable): rc nonzero" grep -qE '^RC=[1-9][0-9]*$' <<<"$out"
assert "foreign(uv-list, unresolvable): WARNs 'not resolvable on PATH'" grep -qi 'not resolvable on PATH' <<<"$out"
assert "foreign(uv-list, unresolvable): names source=foreign" grep -q 'source=foreign' <<<"$out"
# shellcheck disable=SC2016
assert "foreign(uv-list, unresolvable): no install call (never reinstall over uv metadata)" \
  bash -c '! grep -q "tool install" "$1"' _ "$funiv_log"

echo "[test-graphify-bin] foreign uv-list entry (different version), binary resolvable -> adopted rc 0, no install"
funivok_bin="$tmpdir/foreignuv-okbin"; mkdir -p "$funivok_bin"
cat > "$funivok_bin/graphify" <<'EOF'
#!/usr/bin/env bash
echo "FOREIGN UV GRAPHIFY $*"
EOF
chmod +x "$funivok_bin/graphify"
: > "$funiv_log"
out=$(HOME="$funiv_home" GRAPHIFY_PLUGIN_DIR="$funiv_home/gplug" PATH="$funivok_bin:$funiv_path" UV_TOOL_DIR="$funiv_tools" UV_LIST_FILE="$funiv_list" \
      UV_BIN_DIR="$tmpdir/foreignuv-bin" UV_LOG="$funiv_log" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_install; echo "RC=$?"' 2>&1)
assert "foreign(uv-list, resolvable): rc 0" grep -q '^RC=0$' <<<"$out"
assert "foreign(uv-list, resolvable): reports source=foreign adopt" grep -q 'source=foreign' <<<"$out"
# shellcheck disable=SC2016
assert "foreign(uv-list, resolvable): no install call" bash -c '! grep -q "tool install" "$1"' _ "$funiv_log"

echo "[test-graphify-bin] foreign install via bare PATH graphify (no uv package) -> adopted, no install"
funpath_home="$tmpdir/foreignpath"; mkdir -p "$funpath_home"
funpath_bin="$tmpdir/foreignpath-bin"; mkdir -p "$funpath_bin"
cat > "$funpath_bin/graphify" <<'EOF'
#!/usr/bin/env bash
echo "FOREIGN GRAPHIFY $*"
EOF
chmod +x "$funpath_bin/graphify"
funpath_list="$tmpdir/foreignpath-list"; : > "$funpath_list"
funpath_log="$tmpdir/foreignpath-uvlog"; : > "$funpath_log"
funpath_path="$funpath_bin:$stub_dir/bin:$base_path"

out=$(HOME="$funpath_home" GRAPHIFY_PLUGIN_DIR="$funpath_home/gplug" PATH="$funpath_path" UV_TOOL_DIR="$tmpdir/foreignpath-tools" UV_LIST_FILE="$funpath_list" \
      UV_BIN_DIR="$tmpdir/foreignpath-bin2" UV_LOG="$funpath_log" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_install; echo "RC=$?"' 2>&1)
assert "foreign(PATH): rc 0" grep -q '^RC=0$' <<<"$out"
assert "foreign(PATH): reports source=foreign" grep -q 'source=foreign' <<<"$out"
# shellcheck disable=SC2016
assert "foreign(PATH): no install call" bash -c '! grep -q "tool install" "$1"' _ "$funpath_log"
assert "foreign(PATH): has_graphify true (adopted binary resolvable)" \
  env PATH="$funpath_path" HOME="$funpath_home" GRAPHIFY_PLUGIN_DIR="$funpath_home/gplug" bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; has_graphify'

echo "[test-graphify-bin] graphify_source: uv graphifyy at the PINNED version -> himmel-pin"
pin_home="$tmpdir/pindirect"; mkdir -p "$pin_home"
pin_tools="$tmpdir/pindirect-tools"; mkdir -p "$pin_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy" }]\n' > "$pin_tools/graphifyy/uv-receipt.toml"
pin_list="$tmpdir/pindirect-list"; printf 'graphifyy v%s\n' "$pinned_ver" > "$pin_list"
src=$(UV_TOOL_DIR="$pin_tools" UV_LIST_FILE="$pin_list" UV_LOG="$tmpdir/pindirect-log" \
      PATH="$stub_dir/bin:$base_path" HOME="$pin_home" GRAPHIFY_PLUGIN_DIR="$pin_home/gplug" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_source')
assert "uv graphifyy at the pinned version -> himmel-pin" test "$src" = "himmel-pin"
pin_log="$tmpdir/pindirect-uvlog"; : > "$pin_log"
out=$(HOME="$pin_home" GRAPHIFY_PLUGIN_DIR="$pin_home/gplug" PATH="$stub_dir/bin:$base_path" UV_TOOL_DIR="$pin_tools" UV_LIST_FILE="$pin_list" \
      UV_BIN_DIR="$tmpdir/pindirect-bin" UV_LOG="$pin_log" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_install; echo "RC=$?"' 2>&1)
assert "himmel-pin metadata, unresolvable: rc nonzero" grep -qE '^RC=[1-9][0-9]*$' <<<"$out"
assert "himmel-pin metadata, unresolvable: WARNs 'not resolvable on PATH'" grep -qi 'not resolvable on PATH' <<<"$out"
# shellcheck disable=SC2016
assert "himmel-pin metadata, unresolvable: no install call" bash -c '! grep -q "tool install" "$1"' _ "$pin_log"

echo "[test-graphify-bin] uv graphifyy whose version can't be read -> foreign (present but unprovable)"
badver_home="$tmpdir/badver"; mkdir -p "$badver_home"
badver_tools="$tmpdir/badver-tools"; mkdir -p "$badver_tools/graphifyy"
badver_list="$tmpdir/badver-list"; printf 'graphifyy vunknown\n' > "$badver_list"
src=$(UV_TOOL_DIR="$badver_tools" UV_LIST_FILE="$badver_list" UV_LOG="$tmpdir/badver-log" \
      PATH="$stub_dir/bin:$base_path" HOME="$badver_home" GRAPHIFY_PLUGIN_DIR="$badver_home/gplug" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_source')
assert "unreadable version -> foreign (present but unprovable, never 'not installed')" test "$src" = "foreign"

echo "[test-graphify-bin] no uv on PATH -> WARN + nonzero rc"
nouv_home="$tmpdir/nouv"; mkdir -p "$nouv_home"
out=$(HOME="$nouv_home" GRAPHIFY_PLUGIN_DIR="$nouv_home/gplug" PATH="$utils_bin:$base_path" bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_install; echo "RC=$?"' 2>&1)
assert "no-uv: rc nonzero" grep -qE '^RC=[1-9][0-9]*$' <<<"$out"
assert "no-uv: WARNs" grep -qi 'uv not found' <<<"$out"

echo "[test-graphify-bin] uv install failure -> WARN + nonzero rc"
ufail_home="$tmpdir/ufail"; mkdir -p "$ufail_home"
ufail_tools="$tmpdir/ufail-tools"; mkdir -p "$ufail_tools"
ufail_list="$tmpdir/ufail-list"; : > "$ufail_list"
ufail_log="$tmpdir/ufail-uvlog"; : > "$ufail_log"
out=$(HOME="$ufail_home" GRAPHIFY_PLUGIN_DIR="$ufail_home/gplug" PATH="$stub_dir/bin:$base_path" UV_TOOL_DIR="$ufail_tools" UV_LIST_FILE="$ufail_list" \
      UV_BIN_DIR="$tmpdir/ufail-bin" UV_LOG="$ufail_log" STUB_UV_INSTALL_RC=1 \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_install; echo "RC=$?"' 2>&1)
assert "install-fail: rc nonzero" grep -qE '^RC=[1-9][0-9]*$' <<<"$out"
assert "install-fail: ERROR reported" grep -qi 'graphify install failed' <<<"$out"

echo "[test-graphify-bin] install succeeds but shim NOT on PATH -> WARN + honest nonzero rc (CR-4)"
nopath_home="$tmpdir/nopath"; mkdir -p "$nopath_home"
nopath_tools="$tmpdir/nopath-tools"; mkdir -p "$nopath_tools"
nopath_list="$tmpdir/nopath-list"; : > "$nopath_list"
nopath_bin="$tmpdir/nopath-bin"; mkdir -p "$nopath_bin"
nopath_log="$tmpdir/nopath-uvlog"; : > "$nopath_log"
out=$(HOME="$nopath_home" GRAPHIFY_PLUGIN_DIR="$nopath_home/gplug" PATH="$stub_dir/bin:$base_path" UV_TOOL_DIR="$nopath_tools" \
      UV_LIST_FILE="$nopath_list" UV_BIN_DIR="$nopath_bin" UV_LOG="$nopath_log" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_install; echo "RC=$?"' 2>&1)
assert "unresolvable: install WAS attempted (one uv call)" test "$(grep -c 'UV tool install' "$nopath_log")" -eq 1
assert "unresolvable: rc nonzero" grep -qE '^RC=[1-9][0-9]*$' <<<"$out"
assert "unresolvable: WARNs 'not resolvable on PATH'" grep -qi 'not resolvable on PATH' <<<"$out"

echo "[test-graphify-bin] graphify_update: uv graphifyy AT the pin -> up to date, no install"
gup_home="$tmpdir/gup-atpin"; mkdir -p "$gup_home"
gup_tools="$tmpdir/gup-atpin-tools"; mkdir -p "$gup_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy" }]\n' > "$gup_tools/graphifyy/uv-receipt.toml"
gup_list="$tmpdir/gup-atpin-list"; printf 'graphifyy v%s\n' "$pinned_ver" > "$gup_list"
gup_bin="$tmpdir/gup-atpin-bin"; mkdir -p "$gup_bin"
cat > "$gup_bin/graphify" <<'EOF'
#!/usr/bin/env bash
echo x
EOF
chmod +x "$gup_bin/graphify"
gup_log="$tmpdir/gup-atpin-log"; : > "$gup_log"
out=$(HOME="$gup_home" GRAPHIFY_PLUGIN_DIR="$gup_home/gplug" PATH="$gup_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$gup_tools" UV_LIST_FILE="$gup_list" \
      UV_BIN_DIR="$gup_bin" UV_LOG="$gup_log" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "update at-pin: rc 0" grep -q '^RC=0$' <<<"$out"
assert "update at-pin: reports up to date" grep -qi 'up to date' <<<"$out"
# shellcheck disable=SC2016
assert "update at-pin: no install call" bash -c '! grep -q "tool install" "$1"' _ "$gup_log"

make_fake_graphify_venv() {
  local tooldir="$1" ver="$2" pkg
  pkg="$tooldir/graphifyy/fake-site/graphify"
  mkdir -p "$tooldir/graphifyy/bin" "$pkg/skills/claude/references" "$pkg/skills/windows/references" \
    "$pkg/skills/codex/references" "$pkg/skills/claw/references"
  printf 'FAKE POSIX SKILL BODY v%s\n' "$ver" > "$pkg/skill.md"
  printf 'FAKE WINDOWS SKILL BODY v%s\n' "$ver" > "$pkg/skill-windows.md"
  printf 'FAKE CODEX SKILL BODY v%s\n' "$ver" > "$pkg/skill-codex.md"
  printf 'FAKE CLAW SKILL BODY v%s\n' "$ver" > "$pkg/skill-claw.md"
  printf 'posix ref content v%s\n' "$ver" > "$pkg/skills/claude/references/quickstart.md"
  printf 'windows ref content v%s\n' "$ver" > "$pkg/skills/windows/references/quickstart.md"
  printf 'codex ref content v%s\n' "$ver" > "$pkg/skills/codex/references/quickstart.md"
  printf 'claw ref content v%s\n' "$ver" > "$pkg/skills/claw/references/quickstart.md"
  cat > "$tooldir/graphifyy/bin/python" <<EOF
#!/usr/bin/env bash
[ "\$1" = -I ] && shift   # the mcp probe runs isolated
case "\$2" in
  *__file__*)              printf '%s\n' "$pkg" ;;
  *importlib.metadata*)    printf '%s\r\n' "$ver" ;;
  import\ *)               exit 0 ;;
  *) exit 1 ;;
esac
EOF
  chmod +x "$tooldir/graphifyy/bin/python"
  printf '%s' "$pkg"
}

echo "[test-graphify-bin] _graphify_uv_tool_dir: prefer uv-reported directory when fallback also exists but has no Python"
srt_home="$tmpdir/sr-two-dirs"; mkdir -p "$srt_home/.local/share/uv/tools/graphifyy"
srt_tools="$tmpdir/sr-two-dirs-roaming"; mkdir -p "$srt_tools"
make_fake_graphify_venv "$srt_tools" "$pinned_ver" > /dev/null
srt_log="$tmpdir/sr-two-dirs-uvlog"; : > "$srt_log"
out=$(HOME="$srt_home" GRAPHIFY_PLUGIN_DIR="$srt_home/gplug" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srt_tools" UV_LIST_FILE="$tmpdir/sr-two-dirs-list" UV_LOG="$srt_log" \
      bash -c 'unset CLAUDE_CONFIG_DIR; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "two tool dirs: rc 0" grep -q '^RC=0$' <<<"$out"
assert "two tool dirs: uv tool dir was queried" grep -q '^UV tool dir$' "$srt_log"
assert "two tool dirs: refresh used the uv-reported venv" grep -qi 'skill refreshed' <<<"$out"
assert "two tool dirs: copied from the uv-reported directory" \
  grep -q "FAKE .* SKILL BODY v$pinned_ver" "$srt_home/gplug/skills/graphify/SKILL.md"
assert "two tool dirs: marker came from uv-reported Python metadata" \
  test "$(cat "$srt_home/gplug/skills/graphify/.graphify_version")" = "$pinned_ver"

echo "[test-graphify-bin] _graphify_skill_refresh: resolved Python with unreadable metadata warns, never silently succeeds"
srb_home="$tmpdir/sr-bad-metadata"; mkdir -p "$srb_home/gplug/skills/graphify"
srb_tools="$tmpdir/sr-bad-metadata-tools"
srb_pkg=$(make_fake_graphify_venv "$srb_tools" "$pinned_ver")
cat > "$srb_tools/graphifyy/bin/python" <<EOF
#!/usr/bin/env bash
case "\$2" in
  *__file__*) printf '%s\n' "$srb_pkg" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$srb_tools/graphifyy/bin/python"
out=$(HOME="$srb_home" GRAPHIFY_PLUGIN_DIR="$srb_home/gplug" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srb_tools" UV_LIST_FILE="$tmpdir/sr-bad-metadata-list" UV_LOG="$tmpdir/sr-bad-metadata-uvlog" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "bad metadata: rc 0 (best-effort contract)" grep -q '^RC=0$' <<<"$out"
assert "bad metadata: warning identifies graphifyy metadata" grep -qi 'cannot resolve graphifyy package metadata' <<<"$out"
assert "bad metadata: no skill copied" test ! -f "$srb_home/gplug/skills/graphify/SKILL.md"

echo "[test-graphify-bin] _graphify_skill_refresh: CURRENT marker in the plugin dir -> no copy (a routed CLAUDE_CONFIG_DIR is irrelevant to it)"
srr_home="$tmpdir/sr-redir"; mkdir -p "$srr_home/gplug/skills/graphify/references"
printf '%s' "$pinned_ver" > "$srr_home/gplug/skills/graphify/.graphify_version"
printf 'existing current skill' > "$srr_home/gplug/skills/graphify/SKILL.md"
printf 'existing current ref' > "$srr_home/gplug/skills/graphify/references/quickstart.md"
srr_cfg="$tmpdir/sr-redir-cfg"; mkdir -p "$srr_cfg/skills/graphify"
printf '0.0.1' > "$srr_cfg/skills/graphify/.graphify_version"
srr_tools="$tmpdir/sr-redir-tools"
srr_pkg=$(make_fake_graphify_venv "$srr_tools" "$pinned_ver")
expected_skill="$srr_pkg/skill.md"
expected_refs="$srr_pkg/skills/claude/references/quickstart.md"
expected_codex_skill="$srr_pkg/skill-codex.md"
expected_codex_refs="$srr_pkg/skills/codex/references/quickstart.md"
out=$(HOME="$srr_home" GRAPHIFY_PLUGIN_DIR="$srr_home/gplug" CLAUDE_CONFIG_DIR="$srr_cfg" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LIST_FILE="$tmpdir/sr-redir-list" UV_LOG="$tmpdir/sr-redir-uvlog" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "skill-refresh redirect current: rc 0" grep -q '^RC=0$' <<<"$out"
# shellcheck disable=SC2016
assert "skill-refresh redirect current: no refresh performed" bash -c '! grep -qi "skill refreshed" <<<"$1"' _ "$out"
assert "skill-refresh redirect current: existing SKILL.md unchanged" test "$(cat "$srr_home/gplug/skills/graphify/SKILL.md")" = "existing current skill"
assert "skill-refresh redirect current: the routed legacy copy is still retired" test ! -e "$srr_cfg/skills/graphify"

echo "[test-graphify-bin] _graphify_skill_refresh: skill lands in the PLUGIN dir; legacy user-scope copy retired"
srp_home="$tmpdir/sr-plugin"; srp_plug="$tmpdir/sr-plugin-dir"
mkdir -p "$srp_home/.claude/skills/graphify/references"
printf '0.0.1' > "$srp_home/.claude/skills/graphify/.graphify_version"
printf 'legacy user-scope skill' > "$srp_home/.claude/skills/graphify/SKILL.md"
out=$(HOME="$srp_home" GRAPHIFY_PLUGIN_DIR="$srp_plug" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LIST_FILE="$tmpdir/sr-plugin-list" UV_LOG="$tmpdir/sr-plugin-uvlog" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "plugin refresh: rc 0" grep -q '^RC=0$' <<<"$out"
assert "plugin refresh: SKILL.md copied into the plugin dir" cmp -s "$srp_plug/skills/graphify/SKILL.md" "$expected_skill"
assert "plugin refresh: references copied into the plugin dir" cmp -s "$srp_plug/skills/graphify/references/quickstart.md" "$expected_refs"
assert "plugin refresh: plugin marker advanced" test "$(cat "$srp_plug/skills/graphify/.graphify_version")" = "$pinned_ver"
assert "plugin refresh: legacy user-scope skill removed" test ! -e "$srp_home/.claude/skills/graphify"
assert "plugin refresh: retirement reported" grep -qi 'user-scope skill retired' <<<"$out"

echo "[test-graphify-bin] _graphify_skill_refresh: legacy retirement removes only graphify's own files; user files survive and keep the dir"
srk_home="$tmpdir/sr-plugin-userfile"; srk_plug="$tmpdir/sr-plugin-userfile-dir"
mkdir -p "$srk_home/.claude/skills/graphify/references/notes"
printf '0.0.1' > "$srk_home/.claude/skills/graphify/.graphify_version"
printf 'legacy user-scope skill' > "$srk_home/.claude/skills/graphify/SKILL.md"
printf 'legacy ref' > "$srk_home/.claude/skills/graphify/references/quickstart.md"
printf 'mine top' > "$srk_home/.claude/skills/graphify/my-notes.md"
printf 'mine nested' > "$srk_home/.claude/skills/graphify/references/notes/mine.md"
out=$(HOME="$srk_home" GRAPHIFY_PLUGIN_DIR="$srk_plug" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LOG="$tmpdir/sr-plugin-k-uvlog" UV_LIST_FILE="$tmpdir/sr-plugin-k-list" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "legacy with user files: plugin copy still lands" cmp -s "$srk_plug/skills/graphify/SKILL.md" "$expected_skill"
assert "legacy with user files: top-level user file survives" test "$(cat "$srk_home/.claude/skills/graphify/my-notes.md")" = "mine top"
assert "legacy with user files: nested user file survives" test "$(cat "$srk_home/.claude/skills/graphify/references/notes/mine.md")" = "mine nested"
assert "legacy with user files: graphify's SKILL.md is gone" test ! -e "$srk_home/.claude/skills/graphify/SKILL.md"
assert "legacy with user files: graphify's marker is gone" test ! -e "$srk_home/.claude/skills/graphify/.graphify_version"
assert "legacy with user files: graphify's reference file is gone" test ! -e "$srk_home/.claude/skills/graphify/references/quickstart.md"
assert "legacy with user files: the dir is kept and the leftovers are warned about" grep -qi 'left in place' <<<"$out"

echo "[test-graphify-bin] _graphify_skill_refresh: a symlinked legacy dir or references/ is unlinked, its target is never touched"
srl_home="$tmpdir/sr-plugin-link"; srl_plug="$tmpdir/sr-plugin-link-dir"; srl_out="$tmpdir/sr-plugin-link-outside"
mkdir -p "$srl_home/.claude/skills" "$srl_out/references"
printf '0.0.1' > "$srl_out/.graphify_version"
printf 'dotfiles skill' > "$srl_out/SKILL.md"
printf 'dotfiles ref' > "$srl_out/references/quickstart.md"
ln -s "$srl_out" "$srl_home/.claude/skills/graphify"
out=$(HOME="$srl_home" GRAPHIFY_PLUGIN_DIR="$srl_plug" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LOG="$tmpdir/sr-plugin-l-uvlog" UV_LIST_FILE="$tmpdir/sr-plugin-l-list" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "symlinked legacy dir: link removed" test ! -L "$srl_home/.claude/skills/graphify"
assert "symlinked legacy dir: target SKILL.md survives" test "$(cat "$srl_out/SKILL.md")" = "dotfiles skill"
assert "symlinked legacy dir: target marker survives" test "$(cat "$srl_out/.graphify_version")" = "0.0.1"
assert "symlinked legacy dir: target reference survives" test "$(cat "$srl_out/references/quickstart.md")" = "dotfiles ref"
srm_home="$tmpdir/sr-plugin-reflink"; srm_plug="$tmpdir/sr-plugin-reflink-dir"; srm_out="$tmpdir/sr-plugin-reflink-outside"
mkdir -p "$srm_home/.claude/skills/graphify" "$srm_out"
printf '0.0.1' > "$srm_home/.claude/skills/graphify/.graphify_version"
printf 'legacy user-scope skill' > "$srm_home/.claude/skills/graphify/SKILL.md"
printf 'dotfiles ref' > "$srm_out/quickstart.md"
ln -s "$srm_out" "$srm_home/.claude/skills/graphify/references"
out=$(HOME="$srm_home" GRAPHIFY_PLUGIN_DIR="$srm_plug" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LOG="$tmpdir/sr-plugin-m-uvlog" UV_LIST_FILE="$tmpdir/sr-plugin-m-list" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "symlinked references/: target file survives" test "$(cat "$srm_out/quickstart.md")" = "dotfiles ref"
assert "symlinked references/: graphify's SKILL.md is gone" test ! -e "$srm_home/.claude/skills/graphify/SKILL.md"

echo "[test-graphify-bin] _graphify_skill_refresh: user-scope dir without graphify's marker is NOT removed"
srq_home="$tmpdir/sr-plugin-foreign"; srq_plug="$tmpdir/sr-plugin-foreign-dir"
mkdir -p "$srq_home/.claude/skills/graphify"
printf 'someone elses skill' > "$srq_home/.claude/skills/graphify/SKILL.md"
out=$(HOME="$srq_home" GRAPHIFY_PLUGIN_DIR="$srq_plug" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LIST_FILE="$tmpdir/sr-plugin-f-list" UV_LOG="$tmpdir/sr-plugin-f-uvlog" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "foreign user-scope: plugin copy still lands" cmp -s "$srq_plug/skills/graphify/SKILL.md" "$expected_skill"
assert "foreign user-scope: unmarked dir left untouched" test "$(cat "$srq_home/.claude/skills/graphify/SKILL.md")" = "someone elses skill"

echo "[test-graphify-bin] _graphify_skill_refresh: legacy copy survives a refresh that could not land the plugin copy"
srf_home="$tmpdir/sr-plugin-fail"; srf_plug="$tmpdir/sr-plugin-fail-dir"
mkdir -p "$srf_home/.claude/skills/graphify" "$srf_plug/skills/graphify/SKILL.md"
printf '0.0.1' > "$srf_home/.claude/skills/graphify/.graphify_version"
out=$(HOME="$srf_home" GRAPHIFY_PLUGIN_DIR="$srf_plug" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LIST_FILE="$tmpdir/sr-plugin-x-list" UV_LOG="$tmpdir/sr-plugin-x-uvlog" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "failed plugin refresh: legacy copy kept" test -f "$srf_home/.claude/skills/graphify/.graphify_version"

echo "[test-graphify-bin] _graphify_skill_refresh: STALE plugin marker with a ROUTED CLAUDE_CONFIG_DIR -> plugin refreshed, only the routed legacy copy retired, default profile untouched"
srs_home="$tmpdir/sr-stale-home"; mkdir -p "$srs_home/.claude/skills/graphify" "$srs_home/gplug/skills/graphify"
printf '0.0.1' > "$srs_home/.claude/skills/graphify/.graphify_version"
printf '0.0.1' > "$srs_home/gplug/skills/graphify/.graphify_version"
srs_cfg="$tmpdir/sr-stale-cfg"; mkdir -p "$srs_cfg/skills/graphify"
printf '0.0.1' > "$srs_cfg/skills/graphify/.graphify_version"
out=$(HOME="$srs_home" GRAPHIFY_PLUGIN_DIR="$srs_home/gplug" CLAUDE_CONFIG_DIR="$srs_cfg" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LIST_FILE="$tmpdir/sr-stale-list" UV_LOG="$tmpdir/sr-stale-uvlog" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "skill-refresh routed stale: rc 0" grep -q '^RC=0$' <<<"$out"
assert "skill-refresh routed stale: refresh performed" grep -qi 'skill refreshed' <<<"$out"
assert "skill-refresh routed stale: SKILL.md copied into the plugin dir" cmp -s "$srs_home/gplug/skills/graphify/SKILL.md" "$expected_skill"
assert "skill-refresh routed stale: references sidecar copied" cmp -s "$srs_home/gplug/skills/graphify/references/quickstart.md" "$expected_refs"
assert "skill-refresh routed stale: plugin marker advanced" test "$(cat "$srs_home/gplug/skills/graphify/.graphify_version")" = "$pinned_ver"
assert "skill-refresh routed stale: routed legacy copy retired" test ! -e "$srs_cfg/skills/graphify"
assert "skill-refresh routed stale: DEFAULT profile legacy copy untouched" test "$(cat "$srs_home/.claude/skills/graphify/.graphify_version")" = "0.0.1"

echo "[test-graphify-bin] _graphify_skill_refresh: STALE marker under the DEFAULT root -> direct copy lands + marker written LAST"
srd_home="$tmpdir/sr-default"; mkdir -p "$srd_home/gplug/skills/graphify"
printf '0.0.1' > "$srd_home/gplug/skills/graphify/.graphify_version"
out=$(HOME="$srd_home" GRAPHIFY_PLUGIN_DIR="$srd_home/gplug" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LIST_FILE="$tmpdir/sr-default-list" UV_LOG="$tmpdir/sr-default-uvlog" \
      bash -c 'unset CLAUDE_CONFIG_DIR; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "skill-refresh default stale: rc 0" grep -q '^RC=0$' <<<"$out"
assert "skill-refresh default stale: refresh performed" grep -qi 'skill refreshed' <<<"$out"
assert "skill-refresh default stale: SKILL.md matches the platform package variant" cmp -s "$srd_home/gplug/skills/graphify/SKILL.md" "$expected_skill"
assert "skill-refresh default stale: references match the platform package variant" cmp -s "$srd_home/gplug/skills/graphify/references/quickstart.md" "$expected_refs"
assert "skill-refresh default stale: marker equals the venv-reported version" test "$(cat "$srd_home/gplug/skills/graphify/.graphify_version")" = "$pinned_ver"

echo "[test-graphify-bin] _graphify_skill_refresh: CURRENT marker with missing content triggers a repair"
src_home="$tmpdir/sr-current-missing"; mkdir -p "$src_home/gplug/skills/graphify"
printf '%s' "$pinned_ver" > "$src_home/gplug/skills/graphify/.graphify_version"
out=$(HOME="$src_home" GRAPHIFY_PLUGIN_DIR="$src_home/gplug" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LIST_FILE="$tmpdir/sr-current-missing-list" UV_LOG="$tmpdir/sr-current-missing-uvlog" \
      bash -c 'unset CLAUDE_CONFIG_DIR; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "current marker missing content: rc 0" grep -q '^RC=0$' <<<"$out"
assert "current marker missing content: refresh performed" grep -qi 'skill refreshed' <<<"$out"
assert "current marker missing content: SKILL.md repaired" cmp -s "$src_home/gplug/skills/graphify/SKILL.md" "$expected_skill"
assert "current marker missing content: references repaired" cmp -s "$src_home/gplug/skills/graphify/references/quickstart.md" "$expected_refs"

echo "[test-graphify-bin] _graphify_skill_refresh: unsafe staging targets fail closed without advancing the marker"
sru_home="$tmpdir/sr-unsafe"; mkdir -p "$sru_home/gplug/skills/graphify/SKILL.md" "$sru_home/gplug/skills/graphify/SKILL.md.tmp"
printf '0.0.1' > "$sru_home/gplug/skills/graphify/.graphify_version"
out=$(HOME="$sru_home" GRAPHIFY_PLUGIN_DIR="$sru_home/gplug" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LIST_FILE="$tmpdir/sr-unsafe-list" UV_LOG="$tmpdir/sr-unsafe-uvlog" \
      bash -c 'unset CLAUDE_CONFIG_DIR; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "unsafe staging targets: rc 0 (best-effort contract)" grep -q '^RC=0$' <<<"$out"
assert "unsafe staging targets: warning emitted" grep -qi 'unsafe staging target' <<<"$out"
assert "unsafe staging targets: marker unchanged" test "$(cat "$sru_home/gplug/skills/graphify/.graphify_version")" = "0.0.1"
assert "unsafe staging targets: SKILL.md remains a directory" test -d "$sru_home/gplug/skills/graphify/SKILL.md"
assert "unsafe staging targets: staged directory cleaned" test ! -e "$sru_home/gplug/skills/graphify/SKILL.md.tmp"

echo "[test-graphify-bin] _graphify_skill_refresh: PRESENT codex skill dir is refreshed; ABSENT hermes dir is left untouched and NOT created"
srm_home="$tmpdir/sr-markers"; mkdir -p "$srm_home/gplug/skills/graphify" "$srm_home/.codex/skills/graphify" "$srm_home/.agents/skills/graphify"
printf '0.0.1' > "$srm_home/gplug/skills/graphify/.graphify_version"
printf '0.0.1' > "$srm_home/.codex/skills/graphify/.graphify_version"
printf 'stale codex skill body' > "$srm_home/.codex/skills/graphify/SKILL.md"
printf '0.0.2' > "$srm_home/.agents/skills/graphify/.graphify_version"
printf 'stale agents skill body' > "$srm_home/.agents/skills/graphify/SKILL.md"
out=$(HOME="$srm_home" GRAPHIFY_PLUGIN_DIR="$srm_home/gplug" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LIST_FILE="$tmpdir/sr-markers-list" UV_LOG="$tmpdir/sr-markers-uvlog" \
      bash -c 'unset CLAUDE_CONFIG_DIR CODEXHOME HERMESHOME; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "other-platforms: rc 0" grep -q '^RC=0$' <<<"$out"
assert "other-platforms: refresh performed" grep -qi 'skill refreshed' <<<"$out"
assert "other-platforms: claude marker advanced" test "$(cat "$srm_home/gplug/skills/graphify/.graphify_version")" = "$pinned_ver"
assert "(a) present codex marker advanced" test "$(cat "$srm_home/.codex/skills/graphify/.graphify_version")" = "$pinned_ver"
assert "(a) present codex SKILL.md refreshed" cmp -s "$srm_home/.codex/skills/graphify/SKILL.md" "$expected_codex_skill"
assert "(a) present codex references refreshed" cmp -s "$srm_home/.codex/skills/graphify/references/quickstart.md" "$expected_codex_refs"
assert "(b) absent hermes dir NOT created" test ! -d "$srm_home/.hermes/skills/graphify"
assert "(b) absent hermes parent NOT created either" test ! -d "$srm_home/.hermes"
assert "still-untouched platform: agents marker untouched" test "$(cat "$srm_home/.agents/skills/graphify/.graphify_version")" = "0.0.2"
assert "still-untouched platform: agents skill content untouched" test "$(cat "$srm_home/.agents/skills/graphify/SKILL.md")" = "stale agents skill body"

echo "[test-graphify-bin] _graphify_skill_refresh: (c) codex CURRENT marker with missing content is repaired"
src2_home="$tmpdir/sr-platform-repair"; mkdir -p "$src2_home/gplug/skills/graphify" "$src2_home/.codex/skills/graphify"
printf '%s' "$pinned_ver" > "$src2_home/.codex/skills/graphify/.graphify_version"
out=$(HOME="$src2_home" GRAPHIFY_PLUGIN_DIR="$src2_home/gplug" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LIST_FILE="$tmpdir/sr-platform-repair-list" UV_LOG="$tmpdir/sr-platform-repair-uvlog" \
      bash -c 'unset CLAUDE_CONFIG_DIR CODEXHOME HERMESHOME; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "(c) platform repair: rc 0" grep -q '^RC=0$' <<<"$out"
assert "(c) platform repair: codex SKILL.md repaired" cmp -s "$src2_home/.codex/skills/graphify/SKILL.md" "$expected_codex_skill"
assert "(c) platform repair: codex references repaired" cmp -s "$src2_home/.codex/skills/graphify/references/quickstart.md" "$expected_codex_refs"
assert "(c) platform repair: codex marker advanced" test "$(cat "$src2_home/.codex/skills/graphify/.graphify_version")" = "$pinned_ver"

echo "[test-graphify-bin] _graphify_skill_refresh: the CODEXHOME override is honoured; a HERMESHOME copy is left alone"
srov_home="$tmpdir/sr-override-home"; mkdir -p "$srov_home/gplug/skills/graphify"
srov_codex="$tmpdir/sr-override-codex"; mkdir -p "$srov_codex/skills/graphify"
printf '0.0.1' > "$srov_codex/skills/graphify/.graphify_version"
out=$(HOME="$srov_home" GRAPHIFY_PLUGIN_DIR="$srov_home/gplug" CODEXHOME="$srov_codex" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LIST_FILE="$tmpdir/sr-override-list" UV_LOG="$tmpdir/sr-override-uvlog" \
      bash -c 'unset CLAUDE_CONFIG_DIR HERMESHOME; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "CODEXHOME override: rc 0" grep -q '^RC=0$' <<<"$out"
assert "CODEXHOME override: the ROUTED codex dir was refreshed" cmp -s "$srov_codex/skills/graphify/SKILL.md" "$expected_codex_skill"
assert "CODEXHOME override: the default ~/.codex was NOT created" test ! -d "$srov_home/.codex"

srov_hermes="$tmpdir/sr-override-hermes"; mkdir -p "$srov_hermes/skills/graphify"
printf '0.0.1' > "$srov_hermes/skills/graphify/.graphify_version"
printf 'stale hermes skill body' > "$srov_hermes/skills/graphify/SKILL.md"
srov_before="$(cd "$srov_hermes" && find . -print -type f -exec cksum {} + | sort)"
out=$(HOME="$srov_home" GRAPHIFY_PLUGIN_DIR="$srov_home/gplug" HERMESHOME="$srov_hermes" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srr_tools" UV_LIST_FILE="$tmpdir/sr-override-hermes-list" UV_LOG="$tmpdir/sr-override-hermes-uvlog" \
      bash -c 'unset CLAUDE_CONFIG_DIR CODEXHOME; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "HERMESHOME override: rc 0" grep -q '^RC=0$' <<<"$out"
assert "HERMESHOME override: a stale hermes copy stays byte-identical" test "$(cd "$srov_hermes" && find . -print -type f -exec cksum {} + | sort)" = "$srov_before"
# shellcheck disable=SC2016
assert "HERMESHOME override: the output never names hermes" bash -c '! grep -qi hermes <<<"$1"' _ "$out"
assert "HERMESHOME override: the default ~/.hermes was NOT created" test ! -d "$srov_home/.hermes"

echo "[test-graphify-bin] _graphify_skill_refresh: no uv venv python -> silent no-op (foreign installs untouched)"
srn_home="$tmpdir/sr-noviv"; mkdir -p "$srn_home/gplug/skills/graphify"
printf '0.0.1' > "$srn_home/gplug/skills/graphify/.graphify_version"
srn_tools="$tmpdir/sr-noviv-tools"; mkdir -p "$srn_tools"
out=$(HOME="$srn_home" GRAPHIFY_PLUGIN_DIR="$srn_home/gplug" PATH="$stub_dir/bin:$base_path" \
      UV_TOOL_DIR="$srn_tools" UV_LIST_FILE="$tmpdir/sr-noviv-list" UV_LOG="$tmpdir/sr-noviv-uvlog" \
      bash -c 'unset CLAUDE_CONFIG_DIR; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_skill_refresh; echo "RC=$?"' 2>&1)
assert "no-venv: rc 0" grep -q '^RC=0$' <<<"$out"
# shellcheck disable=SC2016
assert "no-venv: silent no-op" bash -c '! grep -qiE "skill refreshed|WARNING" <<<"$1"' _ "$out"
assert "no-venv: marker unchanged" test "$(cat "$srn_home/gplug/skills/graphify/.graphify_version")" = "0.0.1"

echo "[test-graphify-bin] graphify_update: FRESH install also refreshes the skill"
gfr_home="$tmpdir/gfr"; mkdir -p "$gfr_home"
gfr_tools="$tmpdir/gfr-tools"; mkdir -p "$gfr_tools"
make_fake_graphify_venv "$gfr_tools" "$pinned_ver" > /dev/null
gfr_list="$tmpdir/gfr-list"; : > "$gfr_list"
gfr_bin="$tmpdir/gfr-bin"; mkdir -p "$gfr_bin"
gfr_log="$tmpdir/gfr-uvlog"; : > "$gfr_log"
out=$(HOME="$gfr_home" GRAPHIFY_PLUGIN_DIR="$gfr_home/gplug" PATH="$gfr_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$gfr_tools" UV_LIST_FILE="$gfr_list" \
      UV_BIN_DIR="$gfr_bin" UV_LOG="$gfr_log" \
      bash -c 'unset CLAUDE_CONFIG_DIR; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "update fresh: rc 0" grep -q '^RC=0$' <<<"$out"
assert "update fresh: install happened" grep -q 'tool install' "$gfr_log"
assert "update fresh: skill refreshed in the same update" grep -qi 'skill refreshed' <<<"$out"

echo "[test-graphify-bin] graphify_update: uv graphifyy at DIFFERENT version + [all] extras -> reinstall at pin, extras preserved"
gud_home="$tmpdir/gup-diff"; mkdir -p "$gud_home"
gud_tools="$tmpdir/gup-diff-tools"; mkdir -p "$gud_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy", extras = ["all"] }]\n' > "$gud_tools/graphifyy/uv-receipt.toml"
gud_list="$tmpdir/gup-diff-list"; printf 'graphifyy v0.0.1\n' > "$gud_list"
gud_bin="$tmpdir/gup-diff-bin"; mkdir -p "$gud_bin"
cat > "$gud_bin/graphify" <<'EOF'
#!/usr/bin/env bash
echo x
EOF
chmod +x "$gud_bin/graphify"
gud_log="$tmpdir/gup-diff-log"; : > "$gud_log"
out=$(HOME="$gud_home" GRAPHIFY_PLUGIN_DIR="$gud_home/gplug" PATH="$gud_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$gud_tools" UV_LIST_FILE="$gud_list" \
      UV_BIN_DIR="$gud_bin" UV_LOG="$gud_log" GRAPHIFY_MCP_HOLDERS=0 \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "update diff-ver: rc 0" grep -q '^RC=0$' <<<"$out"
assert "update diff-ver: force-reinstalls at pin preserving [all] extras plus [ollama]" \
  grep -qE 'tool install --force --with mcp>=1\.30\.0,<3 graphifyy\[all,ollama\] @ git\+' "$gud_log"

echo "[test-graphify-bin] graphify_update: the upstream base 0.9.93 is behind its +himmel.1 fork build -> reinstall from the fork"
gub_home="$tmpdir/gup-upbase"; mkdir -p "$gub_home"
gub_tools="$tmpdir/gup-upbase-tools"; mkdir -p "$gub_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy" }]\n' > "$gub_tools/graphifyy/uv-receipt.toml"
gub_list="$tmpdir/gup-upbase-list"; printf 'graphifyy v0.9.93\n' > "$gub_list"
gub_bin="$tmpdir/gup-upbase-bin"; mkdir -p "$gub_bin"
printf '#!/usr/bin/env bash\necho x\n' > "$gub_bin/graphify"
chmod +x "$gub_bin/graphify"
gub_log="$tmpdir/gup-upbase-log"; : > "$gub_log"
out=$(HOME="$gub_home" GRAPHIFY_PLUGIN_DIR="$gub_home/gplug" PATH="$gub_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$gub_tools" UV_LIST_FILE="$gub_list" \
      UV_BIN_DIR="$gub_bin" UV_LOG="$gub_log" GRAPHIFY_MCP_HOLDERS=0 \
      bash -c 'unset GRAPHIFY_VERSION; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "update upstream-base: rc 0" grep -q '^RC=0$' <<<"$out"
assert "update upstream-base: reinstalls from the fork git ref" \
  grep -qE 'tool install --force --with mcp>=1\.30\.0,<3 graphifyy\[ollama\] @ git\+https://github\.com/yotamleo-org/graphify@[0-9a-f]{40}$' "$gub_log"
assert "update upstream-base: the uv list now shows the fork build" grep -qx "graphifyy v$pinned_ver" "$gub_list"

echo "[test-graphify-bin] _graphify_installed_extras: a recorded [kimi]-only extra is dropped"
kex_home="$tmpdir/kimi-extras-only"; mkdir -p "$kex_home"
kex_tools="$tmpdir/kimi-extras-only-tools"; mkdir -p "$kex_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy", extras = ["kimi"] }]\n' > "$kex_tools/graphifyy/uv-receipt.toml"
kex_log="$tmpdir/kimi-extras-only-uvlog"; : > "$kex_log"
out=$(HOME="$kex_home" GRAPHIFY_PLUGIN_DIR="$kex_home/gplug" PATH="$stub_dir/bin:$base_path" UV_TOOL_DIR="$kex_tools" UV_LOG="$kex_log" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; printf "EXTRAS=[%s]\n" "$(_graphify_installed_extras)"' 2>&1)
assert "recorded [kimi]-only extras read back as no extras" grep -q '^EXTRAS=\[\]$' <<<"$out"

echo "[test-graphify-bin] _graphify_installed_extras: [kimi,pdf] drops only kimi, keeps pdf"
kmix_home="$tmpdir/kimi-extras-mixed"; mkdir -p "$kmix_home"
kmix_tools="$tmpdir/kimi-extras-mixed-tools"; mkdir -p "$kmix_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy", extras = ["kimi", "pdf"] }]\n' > "$kmix_tools/graphifyy/uv-receipt.toml"
kmix_log="$tmpdir/kimi-extras-mixed-uvlog"; : > "$kmix_log"
out=$(HOME="$kmix_home" GRAPHIFY_PLUGIN_DIR="$kmix_home/gplug" PATH="$stub_dir/bin:$base_path" UV_TOOL_DIR="$kmix_tools" UV_LOG="$kmix_log" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; printf "EXTRAS=[%s]\n" "$(_graphify_installed_extras)"' 2>&1)
assert "recorded [kimi,pdf] extras keep pdf, drop kimi" grep -q '^EXTRAS=\[\[pdf\]\]$' <<<"$out"

echo "[test-graphify-bin] _graphify_installed_extras: non-kimi recorded extras are unaffected"
knone_home="$tmpdir/kimi-extras-none"; mkdir -p "$knone_home"
knone_tools="$tmpdir/kimi-extras-none-tools"; mkdir -p "$knone_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy", extras = ["all"] }]\n' > "$knone_tools/graphifyy/uv-receipt.toml"
knone_log="$tmpdir/kimi-extras-none-uvlog"; : > "$knone_log"
out=$(HOME="$knone_home" GRAPHIFY_PLUGIN_DIR="$knone_home/gplug" PATH="$stub_dir/bin:$base_path" UV_TOOL_DIR="$knone_tools" UV_LOG="$knone_log" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; printf "EXTRAS=[%s]\n" "$(_graphify_installed_extras)"' 2>&1)
assert "non-kimi recorded extras pass through unchanged" grep -q '^EXTRAS=\[\[all\]\]$' <<<"$out"

echo "[test-graphify-bin] graphify_update: live graphify-mcp holders -> SKIP the reinstall, leave the install alone"
gh_home="$tmpdir/gup-held"; mkdir -p "$gh_home"
gh_tools="$tmpdir/gup-held-tools"; mkdir -p "$gh_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy", extras = ["all"] }]\n' > "$gh_tools/graphifyy/uv-receipt.toml"
gh_list="$tmpdir/gup-held-list"; printf 'graphifyy v0.0.1\n' > "$gh_list"
gh_bin="$tmpdir/gup-held-bin"; mkdir -p "$gh_bin"
printf '#!/usr/bin/env bash\necho x\n' > "$gh_bin/graphify"; chmod +x "$gh_bin/graphify"
gh_log="$tmpdir/gup-held-log"; : > "$gh_log"
out=$(HOME="$gh_home" GRAPHIFY_PLUGIN_DIR="$gh_home/gplug" PATH="$gh_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$gh_tools" UV_LIST_FILE="$gh_list" \
      UV_BIN_DIR="$gh_bin" UV_LOG="$gh_log" GRAPHIFY_PLATFORM_OVERRIDE=MINGW64_NT-10.0 GRAPHIFY_MCP_HOLDERS=3 \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "held: rc 0 (a skip is not a failure)" grep -q '^RC=0$' <<<"$out"
assert "held: says SKIP with the holder count" grep -q 'SKIP: 3 graphify-mcp process' <<<"$out"
assert "held: states graphify KEEPS WORKING" grep -q 'KEEPS WORKING' <<<"$out"
assert "held: says the pin did NOT advance" grep -q 'has NOT advanced' <<<"$out"
assert "held: gives the manual repair command" grep -q "uv tool install --force --with 'mcp>=1\.30\.0,<3' 'graphifyy" <<<"$out"
assert "held: the repair command single-quotes the [all] spec (zsh globs it otherwise)" \
  grep -qE "uv tool install --force --with 'mcp>=1\.30\.0,<3' 'graphifyy\[all,ollama\] @ git\+[^']*'" <<<"$out"
# shellcheck disable=SC2016
assert "held: NO uv install attempted (this is what keeps graphify working)" \
  bash -c '! grep -q "tool install" "$1"' _ "$gh_log"
# shellcheck disable=SC2016
assert "held: does NOT use the misleading 'non-fatal' wording" \
  bash -c '! grep -q "non-fatal" <<<"$1"' _ "$out"

echo "[test-graphify-bin] graphify_update: holder-SKIP repair recipe names each PRESENT platform, not just the 4 shared hints (CodeRabbit #792 finding)"
ghp_home="$tmpdir/gup-held-platforms"; mkdir -p "$ghp_home/.codex/skills/graphify" "$ghp_home/.hermes/skills/graphify"
printf '0.0.1' > "$ghp_home/.hermes/skills/graphify/.graphify_version"
ghp_before="$(cd "$ghp_home/.hermes" && find . -print -type f -exec cksum {} + | sort)"
ghp_tools="$tmpdir/gup-held-platforms-tools"; mkdir -p "$ghp_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy", extras = [] }]\n' > "$ghp_tools/graphifyy/uv-receipt.toml"
ghp_list="$tmpdir/gup-held-platforms-list"; printf 'graphifyy v0.0.1\n' > "$ghp_list"
ghp_bin="$tmpdir/gup-held-platforms-bin"; mkdir -p "$ghp_bin"
printf '#!/usr/bin/env bash\necho x\n' > "$ghp_bin/graphify"; chmod +x "$ghp_bin/graphify"
ghp_log="$tmpdir/gup-held-platforms-log"; : > "$ghp_log"
out=$(HOME="$ghp_home" GRAPHIFY_PLUGIN_DIR="$ghp_home/gplug" PATH="$ghp_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$ghp_tools" UV_LIST_FILE="$ghp_list" \
      UV_BIN_DIR="$ghp_bin" UV_LOG="$ghp_log" GRAPHIFY_PLATFORM_OVERRIDE=MINGW64_NT-10.0 GRAPHIFY_MCP_HOLDERS=1 \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "held platforms: rc 0" grep -q '^RC=0$' <<<"$out"
assert "held platforms: names codex's own repair command" grep -q 'graphify install --platform codex' <<<"$out"
# shellcheck disable=SC2016
assert "held platforms: the output never names hermes" bash -c '! grep -qi hermes <<<"$1"' _ "$out"
assert "held platforms: a stale hermes copy stays byte-identical" test "$(cd "$ghp_home/.hermes" && find . -print -type f -exec cksum {} + | sort)" = "$ghp_before"
# shellcheck disable=SC2016
assert "held platforms: does NOT name a platform that was never present" \
  bash -c '! grep -q "graphify install --platform agents" <<<"$1"' _ "$out"

echo "[test-graphify-bin] graphify_update: holders>0 SKIP still refreshes the skill + tracks consecutive skips"
psc_home="$tmpdir/gup-skiptrack"; mkdir -p "$psc_home"
psc_tools="$tmpdir/gup-skiptrack-tools"; mkdir -p "$psc_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy", extras = [] }]\n' > "$psc_tools/graphifyy/uv-receipt.toml"
make_fake_graphify_venv "$psc_tools" "$pinned_ver" > /dev/null
psc_list="$tmpdir/gup-skiptrack-list"; printf 'graphifyy v0.0.1\n' > "$psc_list"
psc_bin="$tmpdir/gup-skiptrack-bin"; mkdir -p "$psc_bin"
printf '#!/usr/bin/env bash\necho x\n' > "$psc_bin/graphify"; chmod +x "$psc_bin/graphify"
psc_log="$tmpdir/gup-skiptrack-log"; : > "$psc_log"
psc_marker="$psc_home/gplug/skills/graphify/.graphify_pin_skip_count"

out=$(HOME="$psc_home" GRAPHIFY_PLUGIN_DIR="$psc_home/gplug" PATH="$psc_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$psc_tools" UV_LIST_FILE="$psc_list" \
      UV_BIN_DIR="$psc_bin" UV_LOG="$psc_log" GRAPHIFY_PLATFORM_OVERRIDE=MINGW64_NT-10.0 GRAPHIFY_MCP_HOLDERS=2 \
      bash -c 'unset CLAUDE_CONFIG_DIR; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "skip-track 1st: rc 0" grep -q '^RC=0$' <<<"$out"
assert "skip-track 1st: skill WAS refreshed despite the package skip" \
  grep -q "FAKE .* SKILL BODY v$pinned_ver" "$psc_home/gplug/skills/graphify/SKILL.md"
assert "skip-track 1st: escalated as a STANDING OPERATOR ACTION" grep -q 'STANDING OPERATOR ACTION' <<<"$out"
assert "skip-track 1st: counter reads 1 consecutive" grep -q 'SKIPPED 1 consecutive' <<<"$out"
assert "skip-track 1st: counter file persisted at 1" test "$(cat "$psc_marker" 2>/dev/null)" = "1"

out2=$(HOME="$psc_home" GRAPHIFY_PLUGIN_DIR="$psc_home/gplug" PATH="$psc_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$psc_tools" UV_LIST_FILE="$psc_list" \
      UV_BIN_DIR="$psc_bin" UV_LOG="$psc_log" GRAPHIFY_PLATFORM_OVERRIDE=MINGW64_NT-10.0 GRAPHIFY_MCP_HOLDERS=2 \
      bash -c 'unset CLAUDE_CONFIG_DIR; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "skip-track 2nd: rc 0" grep -q '^RC=0$' <<<"$out2"
assert "skip-track 2nd: counter reads 2 consecutive" grep -q 'SKIPPED 2 consecutive' <<<"$out2"
assert "skip-track 2nd: counter file persisted at 2" test "$(cat "$psc_marker" 2>/dev/null)" = "2"

assert "skip-track 2nd: action names the exact clearing command" grep -q 'bash scripts/himmel-update.sh --graphify-only' <<<"$out2"
assert "skip-track 2nd: action names installed vs pinned version" grep -q "installed v0.0.1, pinned v$pinned_ver" <<<"$out2"
sum=$(HOME="$psc_home" GRAPHIFY_PLUGIN_DIR="$psc_home/gplug" PATH="$psc_bin:$stub_dir/bin:$base_path" UV_LIST_FILE="$psc_list" UV_LOG="$psc_log" \
      bash -c 'unset CLAUDE_CONFIG_DIR; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_pin_skip_summary' 2>&1)
assert "skip-summary: reports the 2 consecutive skips + versions" grep -q "2 consecutive skip.*installed v0.0.1.*pinned v$pinned_ver" <<<"$sum"

psc_list_at_pin="$tmpdir/gup-skiptrack-list-atpin"; printf 'graphifyy v%s\n' "$pinned_ver" > "$psc_list_at_pin"
out3=$(HOME="$psc_home" GRAPHIFY_PLUGIN_DIR="$psc_home/gplug" PATH="$psc_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$psc_tools" UV_LIST_FILE="$psc_list_at_pin" \
      UV_BIN_DIR="$psc_bin" UV_LOG="$psc_log" GRAPHIFY_PLATFORM_OVERRIDE=MINGW64_NT-10.0 GRAPHIFY_MCP_HOLDERS=2 \
      bash -c 'unset CLAUDE_CONFIG_DIR; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "skip-track reset: rc 0" grep -q '^RC=0$' <<<"$out3"
assert "skip-track reset: counter file removed once the pin is no longer being skipped" \
  test ! -e "$psc_marker"
sum=$(HOME="$psc_home" GRAPHIFY_PLUGIN_DIR="$psc_home/gplug" PATH="$psc_bin:$stub_dir/bin:$base_path" \
      bash -c 'unset CLAUDE_CONFIG_DIR; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_pin_skip_summary' 2>&1)
assert "skip-summary after reset: empty" test -z "$sum"

out4=$(HOME="$psc_home" GRAPHIFY_PLUGIN_DIR="$psc_home/gplug" PATH="$psc_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$psc_tools" UV_LIST_FILE="$psc_list" \
      UV_BIN_DIR="$psc_bin" UV_LOG="$psc_log" GRAPHIFY_PLATFORM_OVERRIDE=MINGW64_NT-10.0 GRAPHIFY_MCP_HOLDERS=2 \
      bash -c 'unset CLAUDE_CONFIG_DIR; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "skip-track after reset: counter restarts at 1" grep -q 'SKIPPED 1 consecutive' <<<"$out4"

echo "[test-graphify-bin] _graphify_mcp_holders: a broken probe is UNAVAILABLE, not 0"
probe_dir="$tmpdir/broken-probe"; mkdir -p "$probe_dir"
printf '#!/bin/sh
echo Linux
' > "$probe_dir/uname"; chmod +x "$probe_dir/uname"
printf '#!/bin/sh
exit 2
' > "$probe_dir/pgrep"; chmod +x "$probe_dir/pgrep"
# shellcheck disable=SC2016
assert "broken pgrep (rc 2) -> probe returns nonzero, emits no count"   "$(command -v bash)" -c 'PATH="$1:/usr/bin:/bin"; export PATH; . "$2/graphify-bin.sh"; ! _graphify_mcp_holders >/dev/null 2>&1' _ "$probe_dir" "$SCRIPT_DIR"
printf '#!/bin/sh
exit 1
' > "$probe_dir/pgrep"; chmod +x "$probe_dir/pgrep"
# shellcheck disable=SC2016
assert "pgrep rc 1 (ran, no matches) -> a real 0"   "$(command -v bash)" -c 'PATH="$1:/usr/bin:/bin"; export PATH; . "$2/graphify-bin.sh"; out=$(_graphify_mcp_holders) && [ "$out" = "0" ]' _ "$probe_dir" "$SCRIPT_DIR"
printf '#!/bin/sh
printf "111\n222\n333\n"
exit 0
' > "$probe_dir/pgrep"; chmod +x "$probe_dir/pgrep"
# shellcheck disable=SC2016
assert "pgrep rc 0 with 3 matches -> 3"   "$(command -v bash)" -c 'PATH="$1:/usr/bin:/bin"; export PATH; GRAPHIFY_PROC_ROOT="$3"; export GRAPHIFY_PROC_ROOT; . "$2/graphify-bin.sh"; out=$(_graphify_mcp_holders) && [ "$out" = "3" ]' _ "$probe_dir" "$SCRIPT_DIR" "$tmpdir/no-proc"

echo "[test-graphify-bin] _graphify_mcp_holders: only REAL graphify-mcp processes are holders"
if [ -d /proc/self ]; then
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nfor p in $HOLDER_PIDS; do echo "$p"; done\nexit 0\n' > "$probe_dir/pgrep"; chmod +x "$probe_dir/pgrep"
  h5_pypi="$(bash -c '. "$1/graphify-bin.sh"; _graphify_pypi_name' _ "$SCRIPT_DIR")"
  h5_stub="$tmpdir/h5/bin"; mkdir -p "$h5_stub" "$tmpdir/h5/uv/tools/$h5_pypi/bin"
  printf '#!/bin/sh\nsleep 60\ntrue\n' > "$h5_stub/graphify-mcp"; chmod +x "$h5_stub/graphify-mcp"
  bash -c ': graphify-mcp /x/uv/tools/'"$h5_pypi"'; sleep 60' & h5_mention=$!
  bash "$h5_stub/graphify-mcp" & h5_real=$!
  ( exec -a "/home/u/.local/share/uv/tools/$h5_pypi/bin/python" sleep 60 ) & h5_venv=$!
  bash --rcfile /dev/null "$h5_stub/graphify-mcp" & h5_optval=$!
  true & h5_gone=$!; wait "$h5_gone" 2>/dev/null
  sleep 0.3
  h5_count() {
    # shellcheck disable=SC2016
    HOLDER_PIDS="$1" "$(command -v bash)" -c 'PATH="$1:/usr/bin:/bin"; export PATH; . "$2/graphify-bin.sh"; _graphify_mcp_holders' _ "$probe_dir" "$SCRIPT_DIR" 2>/dev/null
  }
  assert "argv mention only -> NOT a holder (0)"           test "$(h5_count "$h5_mention")" = "0"
  assert "real entry point under an interpreter -> 1"      test "$(h5_count "$h5_real")" = "1"
  assert "argv[0] under the uv tool dir -> 1"              test "$(h5_count "$h5_venv")" = "1"
  assert "mention + real + venv -> 2, mention dropped"     test "$(h5_count "$h5_mention $h5_real $h5_venv")" = "2"
  assert "option value before the script path -> 1"        test "$(h5_count "$h5_optval")" = "1"
  assert "a pid gone since pgrep ran -> not a holder (0)"  test "$(h5_count "$h5_gone")" = "0"
  h5_fp="$tmpdir/h5/fakeproc"; mkdir -p "$h5_fp/self" "$h5_fp/4242"
  # shellcheck disable=SC2016
  assert "present pid dir, unreadable cmdline -> counted (1)" \
    test "$(HOLDER_PIDS=4242 GRAPHIFY_PROC_ROOT="$h5_fp" "$(command -v bash)" -c 'PATH="$1:/usr/bin:/bin"; export PATH; . "$2/graphify-bin.sh"; _graphify_mcp_holders' _ "$probe_dir" "$SCRIPT_DIR" 2>/dev/null)" = "1"
  h5_self="$h5_stub/graphify-mcp-self"
  printf '#!/bin/bash\nHOLDER_PIDS=$$ PATH="%s:/usr/bin:/bin"; export HOLDER_PIDS PATH\n. "%s/graphify-bin.sh"; _graphify_mcp_holders\n' "$probe_dir" "$SCRIPT_DIR" > "$h5_self"
  mkdir -p "$tmpdir/h5/self"; cp "$h5_self" "$tmpdir/h5/self/graphify-mcp"
  assert "own pid, argv is graphify-mcp -> excluded (0)"   test "$(bash "$tmpdir/h5/self/graphify-mcp" 2>/dev/null)" = "0"
  # shellcheck disable=SC2016
  assert "details name the real holder, not the mention" \
    "$(command -v bash)" -c 'PATH="$1:/usr/bin:/bin"; export PATH; HOLDER_PIDS="$3 $4"; export HOLDER_PIDS; . "$2/graphify-bin.sh"; out=$(_graphify_mcp_holder_details) || exit 1; case "$out" in *"pid $4"*) ;; *) exit 1;; esac; case "$out" in *"pid $3"*) exit 1;; esac' _ "$probe_dir" "$SCRIPT_DIR" "$h5_mention" "$h5_real"
  kill "$h5_mention" "$h5_real" "$h5_venv" "$h5_optval" 2>/dev/null
  wait "$h5_mention" "$h5_real" "$h5_venv" "$h5_optval" 2>/dev/null
fi

echo "[test-graphify-bin] _graphify_mcp_holders: Unix branches search BOTH needles"
pat_log="$tmpdir/probe-pattern.txt"
cat > "$probe_dir/pgrep" <<'FAKEPGREP'
#!/bin/sh
printf '%s\n' "$2" > "$PGREP_PAT_LOG"
exit 1
FAKEPGREP
chmod +x "$probe_dir/pgrep"
# shellcheck disable=SC2016
PGREP_PAT_LOG="$pat_log" "$(command -v bash)" -c 'PATH="$1:/usr/bin:/bin"; export PATH; . "$2/graphify-bin.sh"; _graphify_mcp_holders' _ "$probe_dir" "$SCRIPT_DIR" >/dev/null 2>&1 || true
assert "pgrep pattern carries the entrypoint needle" grep -q 'graphify-mcp' "$pat_log"
assert "pgrep pattern carries the uv tool-dir needle too" grep -q 'uv\[' "$pat_log"

iso_dir="$tmpdir/iso-nopgrep"; mkdir -p "$iso_dir"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$(command -v grep)" > "$iso_dir/grep"
printf '#!/bin/sh\necho Linux\n' > "$iso_dir/uname"
chmod +x "$iso_dir/grep" "$iso_dir/uname"
# shellcheck disable=SC2016
gfy_pypi="$(bash -c '. "$1/graphify-bin.sh"; _graphify_pypi_name' _ "$SCRIPT_DIR")"
cat > "$iso_dir/ps" <<FAKEPS
#!/bin/sh
printf '%s\n' "/home/u/.local/share/uv/tools/$gfy_pypi/bin/python -m server"
FAKEPS
chmod +x "$iso_dir/ps"
# shellcheck disable=SC2016
assert "ps fallback counts a tool-dir-only holder (was missed pre-fix)" \
  "$(command -v bash)" -c 'PATH="$1"; export PATH; out=$(. "$2/graphify-bin.sh"; _graphify_mcp_holders) && [ "$out" = "1" ]' _ "$iso_dir" "$SCRIPT_DIR"
# shellcheck disable=SC2016
assert "the isolated fixture really has no pgrep (guards the guard)" \
  bash -c '! PATH="$1" command -v pgrep >/dev/null 2>&1' _ "$iso_dir"

echo "[test-graphify-bin] _graphify_mcp_holders: a CUSTOM uv tool dir is covered"
custom_root="$tmpdir/custom-uv-root"
cat > "$iso_dir/uv" <<UVFAKE
#!/bin/sh
[ "\$1" = "tool" ] && [ "\$2" = "dir" ] && { printf '%s\n' "$custom_root"; exit 0; }
exit 1
UVFAKE
chmod +x "$iso_dir/uv"
cat > "$iso_dir/ps" <<FAKEPS2
#!/bin/sh
printf '%s\n' "$custom_root/$gfy_pypi/bin/python -m server"
FAKEPS2
chmod +x "$iso_dir/ps"
# shellcheck disable=SC2016
assert "ps fallback counts a holder under a CUSTOM uv tool dir" \
  "$(command -v bash)" -c 'PATH="$1"; export PATH; out=$(. "$2/graphify-bin.sh"; _graphify_mcp_holders) && [ "$out" = "1" ]' _ "$iso_dir" "$SCRIPT_DIR"
rm -f "$iso_dir/ps" "$iso_dir/uv"

cat > "$iso_dir/ps" <<FAKEPS3
#!/bin/sh
case "\$1" in -ww) echo "ps: unknown option -- ww" >&2; exit 1 ;; esac
printf '%s\n' "/home/u/.local/share/uv/tools/$gfy_pypi/bin/python -m server"
FAKEPS3
chmod +x "$iso_dir/ps"
# shellcheck disable=SC2016
assert "ps fallback survives a ps that rejects -ww (the Git Bash shape)" \
  "$(command -v bash)" -c 'PATH="$1"; export PATH; out=$(. "$2/graphify-bin.sh"; _graphify_mcp_holders) && [ "$out" = "1" ]' _ "$iso_dir" "$SCRIPT_DIR"
rm -f "$iso_dir/ps"

echo "[test-graphify-bin] _graphify_pat_from_path escapes metacharacters"
# shellcheck disable=SC2016
assert "a path with parens and a dot still matches itself" \
  bash -c 'p="/opt/tools (v2)/.hidden/graphifyy"; pat=$(. "$1/graphify-bin.sh"; _graphify_pat_from_path "$p"); printf "%s\n" "$p/bin/python" | grep -qE -- "$pat"' _ "$SCRIPT_DIR"
# shellcheck disable=SC2016
assert "the dot is escaped, not a wildcard" \
  bash -c 'pat=$(. "$1/graphify-bin.sh"; _graphify_pat_from_path "/a/.local/graphifyy"); ! printf "%s\n" "/a/Xlocal/graphifyy" | grep -qE -- "$pat"' _ "$SCRIPT_DIR"

echo "[test-graphify-bin] graphify_update: install 'succeeds' but the binary does not run -> HARD failure"
gb_home="$tmpdir/gup-broken"; mkdir -p "$gb_home"
gb_tools="$tmpdir/gup-broken-tools"; mkdir -p "$gb_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy" }]\n' > "$gb_tools/graphifyy/uv-receipt.toml"
gb_list="$tmpdir/gup-broken-list"; printf 'graphifyy v0.0.1\n' > "$gb_list"
gb_bin="$tmpdir/gup-broken-bin"; mkdir -p "$gb_bin"
gb_log="$tmpdir/gup-broken-log"; : > "$gb_log"
cat > "$gb_bin/graphify" <<'EOF'
#!/usr/bin/env bash
if grep -q "tool install --force" "${UV_LOG:-/nonexistent}" 2>/dev/null; then
  echo "runpy traceback: No module named graphify.__main__" >&2
  exit 1
fi
echo x
EOF
chmod +x "$gb_bin/graphify"
gb_uvbin="$tmpdir/gup-broken-uvbin"; mkdir -p "$gb_uvbin"
out=$(HOME="$gb_home" GRAPHIFY_PLUGIN_DIR="$gb_home/gplug" PATH="$gb_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$gb_tools" UV_LIST_FILE="$gb_list" \
      UV_BIN_DIR="$gb_uvbin" UV_LOG="$gb_log" GRAPHIFY_MCP_HOLDERS=0 \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "broken-after-install: rc 1 (presence is not proof it runs)" grep -q '^RC=1$' <<<"$out"
assert "empty recorded extras: upgrade spec is just [ollama] (no [kimi] extra)" \
  grep -qE 'tool install --force --with mcp>=1\.30\.0,<3 graphifyy\[ollama\] @ git\+' "$gb_log"
assert "broken-after-install: names it BROKEN" grep -q 'BROKEN' <<<"$out"
assert "broken-after-install: gives the repair command" grep -q "uv tool install --force --with 'mcp>=1\.30\.0,<3' 'graphifyy" <<<"$out"
assert "broken-after-install: the repair command single-quotes the whole spec" \
  grep -qE "uv tool install --force --with 'mcp>=1\.30\.0,<3' 'graphifyy\[ollama\] @ git\+[^']*'" <<<"$out"

echo "[test-graphify-bin] graphify_update: install fails but the binary still RUNS -> WARNING, not BROKEN"
gs_home="$tmpdir/gup-survive"; mkdir -p "$gs_home"
gs_tools="$tmpdir/gup-survive-tools"; mkdir -p "$gs_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy" }]\n' > "$gs_tools/graphifyy/uv-receipt.toml"
gs_list="$tmpdir/gup-survive-list"; printf 'graphifyy v0.0.1\n' > "$gs_list"
gs_bin="$tmpdir/gup-survive-bin"; mkdir -p "$gs_bin"
printf '#!/usr/bin/env bash\necho x\n' > "$gs_bin/graphify"; chmod +x "$gs_bin/graphify"
gs_log="$tmpdir/gup-survive-log"; : > "$gs_log"
gs_uvbin="$tmpdir/gup-survive-uvbin"; mkdir -p "$gs_uvbin"
out=$(HOME="$gs_home" GRAPHIFY_PLUGIN_DIR="$gs_home/gplug" PATH="$gs_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$gs_tools" UV_LIST_FILE="$gs_list" \
      UV_BIN_DIR="$gs_uvbin" UV_LOG="$gs_log" GRAPHIFY_MCP_HOLDERS=0 STUB_UV_FORCE_RC=1 \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "install-failed-binary-survives: rc 1 (the pin did not advance)" grep -q '^RC=1$' <<<"$out"
assert "install-failed-binary-survives: says the install still RUNS" grep -q 'still RUNS' <<<"$out"
assert "install-failed-binary-survives: says the pin was not advanced" grep -q 'pin not advanced' <<<"$out"
gs_broken=$(grep -c 'BROKEN' <<<"$out" || true)
assert "install-failed-binary-survives: does NOT cry BROKEN" [ "$gs_broken" = 0 ]
assert "install-failed-binary-survives: the install was actually attempted" grep -qE 'tool install --force --with mcp>=1\.30\.0,<3 graphifyy' "$gs_log"

echo "[test-graphify-bin] graphify_update: unprobeable platform -> SKIP (fail closed), no install attempted"
gp_home="$tmpdir/gup-probe"; mkdir -p "$gp_home"
gp_tools="$tmpdir/gup-probe-tools"; mkdir -p "$gp_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy" }]\n' > "$gp_tools/graphifyy/uv-receipt.toml"
gp_list="$tmpdir/gup-probe-list"; printf 'graphifyy v0.0.1\n' > "$gp_list"
gp_bin="$tmpdir/gup-probe-bin"; mkdir -p "$gp_bin"
printf '#!/usr/bin/env bash\necho x\n' > "$gp_bin/graphify"; chmod +x "$gp_bin/graphify"
gp_log="$tmpdir/gup-probe-log"; : > "$gp_log"
out=$(HOME="$gp_home" GRAPHIFY_PLUGIN_DIR="$gp_home/gplug" PATH="$gp_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$gp_tools" UV_LIST_FILE="$gp_list" \
      UV_BIN_DIR="$gp_bin" UV_LOG="$gp_log" GRAPHIFY_PLATFORM_OVERRIDE=MINGW64_NT-10.0 GRAPHIFY_MCP_HOLDERS=unavailable \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "unprobeable: rc 0 (a deliberate skip is not a failure)" grep -q '^RC=0$' <<<"$out"
assert "unprobeable: says it cannot probe" grep -q 'cannot probe for graphify-mcp holders' <<<"$out"
assert "unprobeable: announces a SKIP" grep -q 'SKIP: cannot probe' <<<"$out"
assert "unprobeable: states graphify KEEPS WORKING" grep -q 'KEEPS WORKING' <<<"$out"
assert "unprobeable: says the pin did NOT advance" grep -q 'has NOT advanced' <<<"$out"
# shellcheck disable=SC2016
assert "unprobeable: NO uv install attempted (this is the whole fix)" \
  bash -c '! grep -q "tool install" "$1"' _ "$gp_log"
assert "unprobeable: gives the manual install command" \
  grep -qE "uv tool install --force --with 'mcp>=1\.30\.0,<3' 'graphifyy\[ollama\] @ git\+[^']*'" <<<"$out"
assert "unprobeable: names the GRAPHIFY_UNPROBED_OK override" grep -q 'GRAPHIFY_UNPROBED_OK=1' <<<"$out"

echo "[test-graphify-bin] graphify_update: unprobeable-SKIP repair recipe ALSO names each PRESENT platform (separate loop from the holders>0 branch)"
gpp_home="$tmpdir/gup-probe-platforms"; mkdir -p "$gpp_home/.codex/skills/graphify" "$gpp_home/.hermes/skills/graphify"
printf '0.0.1' > "$gpp_home/.hermes/skills/graphify/.graphify_version"
gpp_before="$(cd "$gpp_home/.hermes" && find . -print -type f -exec cksum {} + | sort)"
gpp_tools="$tmpdir/gup-probe-platforms-tools"; mkdir -p "$gpp_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy" }]\n' > "$gpp_tools/graphifyy/uv-receipt.toml"
gpp_list="$tmpdir/gup-probe-platforms-list"; printf 'graphifyy v0.0.1\n' > "$gpp_list"
gpp_bin="$tmpdir/gup-probe-platforms-bin"; mkdir -p "$gpp_bin"
printf '#!/usr/bin/env bash\necho x\n' > "$gpp_bin/graphify"; chmod +x "$gpp_bin/graphify"
gpp_log="$tmpdir/gup-probe-platforms-log"; : > "$gpp_log"
out=$(HOME="$gpp_home" GRAPHIFY_PLUGIN_DIR="$gpp_home/gplug" PATH="$gpp_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$gpp_tools" UV_LIST_FILE="$gpp_list" \
      UV_BIN_DIR="$gpp_bin" UV_LOG="$gpp_log" GRAPHIFY_PLATFORM_OVERRIDE=MINGW64_NT-10.0 GRAPHIFY_MCP_HOLDERS=unavailable \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "unprobeable platforms: rc 0" grep -q '^RC=0$' <<<"$out"
assert "unprobeable platforms: names codex's own repair command" grep -q 'graphify install --platform codex' <<<"$out"
# shellcheck disable=SC2016
assert "unprobeable platforms: the output never names hermes" bash -c '! grep -qi hermes <<<"$1"' _ "$out"
assert "unprobeable platforms: a stale hermes copy stays byte-identical" test "$(cd "$gpp_home/.hermes" && find . -print -type f -exec cksum {} + | sort)" = "$gpp_before"
# shellcheck disable=SC2016
assert "unprobeable platforms: does NOT name a platform that was never present" \
  bash -c '! grep -q "graphify install --platform agents" <<<"$1"' _ "$out"

echo "[test-graphify-bin] graphify_update: unprobeable + GRAPHIFY_UNPROBED_OK=1 -> proceeds anyway"
gpo_home="$tmpdir/gup-probe-ok"; mkdir -p "$gpo_home"
gpo_tools="$tmpdir/gup-probe-ok-tools"; mkdir -p "$gpo_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy" }]\n' > "$gpo_tools/graphifyy/uv-receipt.toml"
gpo_list="$tmpdir/gup-probe-ok-list"; printf 'graphifyy v0.0.1\n' > "$gpo_list"
gpo_bin="$tmpdir/gup-probe-ok-bin"; mkdir -p "$gpo_bin"
printf '#!/usr/bin/env bash\necho x\n' > "$gpo_bin/graphify"; chmod +x "$gpo_bin/graphify"
gpo_log="$tmpdir/gup-probe-ok-log"; : > "$gpo_log"
out=$(HOME="$gpo_home" GRAPHIFY_PLUGIN_DIR="$gpo_home/gplug" PATH="$gpo_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$gpo_tools" UV_LIST_FILE="$gpo_list" \
      UV_BIN_DIR="$gpo_bin" UV_LOG="$gpo_log" GRAPHIFY_PLATFORM_OVERRIDE=MINGW64_NT-10.0 GRAPHIFY_MCP_HOLDERS=unavailable GRAPHIFY_UNPROBED_OK=1 \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "unprobeable+override: rc 0" grep -q '^RC=0$' <<<"$out"
assert "unprobeable+override: performs the install" grep -qE 'tool install --force --with mcp>=1\.30\.0,<3 graphifyy' "$gpo_log"
assert "unprobeable+override: still warns the install can leave graphify BROKEN" \
  grep -q 'can leave graphify BROKEN' <<<"$out"

echo "[test-graphify-bin] graphify_update: holders>0 + GRAPHIFY_UNPROBED_OK=1 -> still SKIPs"
gpv_home="$tmpdir/gup-probe-veto"; mkdir -p "$gpv_home"
gpv_tools="$tmpdir/gup-probe-veto-tools"; mkdir -p "$gpv_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy" }]\n' > "$gpv_tools/graphifyy/uv-receipt.toml"
gpv_list="$tmpdir/gup-probe-veto-list"; printf 'graphifyy v0.0.1\n' > "$gpv_list"
gpv_bin="$tmpdir/gup-probe-veto-bin"; mkdir -p "$gpv_bin"
printf '#!/usr/bin/env bash\necho x\n' > "$gpv_bin/graphify"; chmod +x "$gpv_bin/graphify"
gpv_log="$tmpdir/gup-probe-veto-log"; : > "$gpv_log"
out=$(HOME="$gpv_home" GRAPHIFY_PLUGIN_DIR="$gpv_home/gplug" PATH="$gpv_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$gpv_tools" UV_LIST_FILE="$gpv_list" \
      UV_BIN_DIR="$gpv_bin" UV_LOG="$gpv_log" GRAPHIFY_PLATFORM_OVERRIDE=MINGW64_NT-10.0 GRAPHIFY_MCP_HOLDERS=2 GRAPHIFY_UNPROBED_OK=1 \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "holders+override: still reports the holder SKIP" grep -q 'SKIP: 2 graphify-mcp process' <<<"$out"
# shellcheck disable=SC2016
assert "holders+override: NO uv install attempted" \
  bash -c '! grep -q "tool install" "$1"' _ "$gpv_log"

lf_setup() {
  lf_home="$tmpdir/lf-$1"; mkdir -p "$lf_home"
  lf_tools="$tmpdir/lf-$1-tools"; mkdir -p "$lf_tools/graphifyy/bin"
  printf 'requirements = [{ name = "graphifyy" }]\n' > "$lf_tools/graphifyy/uv-receipt.toml"
  lf_list="$tmpdir/lf-$1-list"; printf 'graphifyy v%s\n' "$2" > "$lf_list"
  lf_bin="$tmpdir/lf-$1-bin"; mkdir -p "$lf_bin"
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\n[ "$1" = "--version" ] && { echo "graphify %s"; exit 0; }\necho x\n' "$2" > "$lf_bin/graphify"
  chmod +x "$lf_bin/graphify"
  lf_log="$tmpdir/lf-$1-log"; : > "$lf_log"
  lf_tmp="$tmpdir/lf-$1-tmp"; mkdir -p "$lf_tmp"
  lf_extra_path=""
}
lf_run() {
  # shellcheck disable=SC2016
  env -u CLAUDE_CONFIG_DIR -u CODEXHOME -u HERMESHOME \
    HOME="$lf_home" GRAPHIFY_PLUGIN_DIR="$lf_home/gplug" PATH="${lf_extra_path:+$lf_extra_path:}$lf_bin:$stub_dir/bin:$base_path" \
    UV_TOOL_DIR="$lf_tools" UV_LIST_FILE="$lf_list" UV_BIN_DIR="$lf_bin" UV_LOG="$lf_log" \
    TMPDIR="$lf_tmp" "$@" \
    bash -c '. "$1/graphify-bin.sh"; graphify_update; echo "RC=$?"' _ "$SCRIPT_DIR" 2>&1
}
lf_live_version() { PATH="$lf_bin:$utils_bin" GRAPHIFY_NO_AUTO_REFRESH=1 graphify --version 2>/dev/null; }
lf_tmp_empty() { local l; [ -d "$lf_tmp" ] || return 1; l="$(ls -A "$lf_tmp" 2>/dev/null)" || return 1; [ -z "$l" ]; }

echo "[test-graphify-bin] lf_tmp_empty: passes only on a listable, empty scratch dir"
lf_tmp_not_empty() { ! lf_tmp_empty; }
_lf_tmp_save="${lf_tmp:-}"
lf_tmp="$tmpdir/lf-probe-missing"
assert "lf_tmp_empty fails on a missing dir" lf_tmp_not_empty
lf_tmp="$tmpdir/lf-probe-full"; mkdir -p "$lf_tmp"; : > "$lf_tmp/leftover"
assert "lf_tmp_empty fails on a non-empty dir" lf_tmp_not_empty
lf_tmp="$tmpdir/lf-probe-empty"; mkdir -p "$lf_tmp"
assert "lf_tmp_empty passes on an empty dir" lf_tmp_empty
lf_tmp="$_lf_tmp_save"

echo "[test-graphify-bin] _graphify_extras_with_ollama: preserved extras UNION ollama, deduplicated"
for _c in "[all]=[all,ollama]" "=[ollama]" "[ollama]=[ollama]" "[pdf,ollama]=[pdf,ollama]" "[ollama,pdf]=[ollama,pdf]"; do
  _in="${_c%%=*}"; _want="${_c#*=}"
  # shellcheck disable=SC2016
  _got="$(bash -c '. "$1/graphify-bin.sh"; _graphify_extras_with_ollama "$2"' _ "$SCRIPT_DIR" "$_in" 2>&1)"
  assert "extras '${_in:-none}' -> $_want" test "$_got" = "$_want"
done

case "$(uname -s 2>/dev/null || echo)" in Linux*|Darwin*) lf_posix=1 ;; *) lf_posix=0 ;; esac
if [ "$lf_posix" -eq 1 ]; then
  echo "[test-graphify-bin] graphify_update (POSIX): a REAL live process holds the venv dir -> SKIP, names it, venv untouched"
  lf_setup held-real 0.0.1
  probe_bin="$tmpdir/probe-bin"; mkdir -p "$probe_bin"
  link_engine_if_present pgrep "$probe_bin"
  link_engine_if_present ps "$probe_bin"
  link_engine_if_present readlink "$probe_bin"
  link_engine_if_present tr "$probe_bin"
  printf '#!/usr/bin/env bash\nwhile :; do sleep 1; done\n' > "$lf_tools/graphifyy/bin/graphify-mcp"
  chmod +x "$lf_tools/graphifyy/bin/graphify-mcp"
  (cd "$lf_tools/graphifyy" && exec bash "$lf_tools/graphifyy/bin/graphify-mcp") &
  holder_pid=$!
  lf_extra_path="$probe_bin"
  out=$(lf_run env -u GRAPHIFY_MCP_HOLDERS -u GRAPHIFY_MCP_HOLDER_DETAILS)
  assert "real holder: rc 0" grep -q '^RC=0$' <<<"$out"
  assert "real holder: SKIPs on POSIX too" grep -qE 'SKIP: [0-9]+ graphify-mcp process' <<<"$out"
  # shellcheck disable=SC2016
  assert "real holder: NO --force swap attempted" bash -c '! grep -q -- "--force" "$1"' _ "$lf_log"
  # shellcheck disable=SC2016
  assert "real holder: NO staging install either" bash -c '! grep -q "scoped=1" "$1"' _ "$lf_log"
  assert "real holder: the venv dir was left alone" test -e "$lf_tools/graphifyy/bin/graphify-mcp"
  if [ -x "$probe_bin/pgrep" ]; then
    assert "real holder: names the holder by its pid" grep -qE "^ +pid $holder_pid( |\$)" <<<"$out"
  fi
  assert "real holder: the holder is STILL ALIVE" kill -0 "$holder_pid"
  kill "$holder_pid" 2>/dev/null
  wait "$holder_pid" 2>/dev/null
  # shellcheck disable=SC2016
  assert "real holder: reaped by its exact pid" bash -c '! kill -0 "$1" 2>/dev/null' _ "$holder_pid"
  holder_pid=""

  echo "[test-graphify-bin] graphify_update (POSIX): holders=3 seam -> SKIP, names the holders + remedy, no staging, no swap"
  lf_setup held-seam 0.0.1
  out=$(lf_run GRAPHIFY_MCP_HOLDERS=3 GRAPHIFY_MCP_HOLDER_DETAILS="pid 4242 (session: ppid 4200 claude, cwd /work/a)")
  assert "posix holders=3: rc 0" grep -q '^RC=0$' <<<"$out"
  assert "posix holders=3: SKIP with the holder count" grep -q 'SKIP: 3 graphify-mcp process' <<<"$out"
  assert "posix holders=3: names the holders (details seam)" grep -q 'pid 4242 (session: ppid 4200 claude, cwd /work/a)' <<<"$out"
  assert "posix holders=3: gives the remedy" grep -q 'reconnect /mcp or quit the holders, then re-run' <<<"$out"
  assert "posix holders=3: explains the mixed-version risk" grep -q 'mix' <<<"$out"
  assert "posix holders=3: keeps the manual repair command" grep -q "uv tool install --force --with 'mcp>=1\.30\.0,<3' 'graphifyy" <<<"$out"
  # shellcheck disable=SC2016
  assert "posix holders=3: NO --force swap attempted" bash -c '! grep -q -- "--force" "$1"' _ "$lf_log"
  # shellcheck disable=SC2016
  assert "posix holders=3: NO staging install" bash -c '! grep -q "scoped=1" "$1"' _ "$lf_log"
  assert "posix holders=3: the skip is tracked" grep -q 'SKIPPED 1 consecutive' <<<"$out"
  assert "posix holders=3: the live install still at the old version" grep -q '^graphifyy v0.0.1$' "$lf_list"

  echo "[test-graphify-bin] graphify_update (POSIX): holder details unavailable -> the count still prints"
  lf_setup held-nodetail 0.0.1
  nd_bin="$tmpdir/lf-held-nodetail-pgrep"; mkdir -p "$nd_bin"
  printf '#!/bin/sh\nexit 2\n' > "$nd_bin/pgrep"; chmod +x "$nd_bin/pgrep"
  lf_extra_path="$nd_bin"
  out=$(lf_run GRAPHIFY_MCP_HOLDERS=2 env -u GRAPHIFY_MCP_HOLDER_DETAILS)
  assert "no details: rc 0" grep -q '^RC=0$' <<<"$out"
  assert "no details: still prints the count" grep -q 'SKIP: 2 graphify-mcp process' <<<"$out"
  assert "no details: says the details are unavailable" grep -q 'holder details unavailable' <<<"$out"
  # shellcheck disable=SC2016
  assert "no details: NO --force swap attempted" bash -c '! grep -q -- "--force" "$1"' _ "$lf_log"

  echo "[test-graphify-bin] graphify_update (POSIX): unprobeable holders -> fail-closed SKIP"
  lf_setup unprobed 0.0.1
  out=$(lf_run GRAPHIFY_MCP_HOLDERS=unavailable)
  assert "posix unprobeable: rc 0" grep -q '^RC=0$' <<<"$out"
  assert "posix unprobeable: SKIP" grep -q 'SKIP: cannot probe for graphify-mcp holders' <<<"$out"
  # shellcheck disable=SC2016
  assert "posix unprobeable: NO --force swap attempted" bash -c '! grep -q -- "--force" "$1"' _ "$lf_log"

  echo "[test-graphify-bin] graphify_update (POSIX): unprobeable + GRAPHIFY_UNPROBED_OK=1 -> stages, then swaps"
  lf_setup unprobed-ok 0.0.1
  out=$(lf_run GRAPHIFY_MCP_HOLDERS=unavailable GRAPHIFY_UNPROBED_OK=1)
  assert "posix unprobed-ok: rc 0" grep -q '^RC=0$' <<<"$out"
  assert "posix unprobed-ok: staged first" grep -q 'scoped=1' "$lf_log"
  assert "posix unprobed-ok: then swapped the live install" grep -q -- '--force' "$lf_log"
  assert "posix unprobed-ok: the stage ran BEFORE the swap" \
    test "$(grep -n 'scoped=1' "$lf_log" | head -1 | cut -d: -f1)" -lt "$(grep -n -- '--force' "$lf_log" | head -1 | cut -d: -f1)"

  echo "[test-graphify-bin] graphify_update (POSIX): holders=0 -> stages, then swaps"
  lf_setup clear 0.0.1
  out=$(lf_run GRAPHIFY_MCP_HOLDERS=0)
  assert "posix holders=0: rc 0" grep -q '^RC=0$' <<<"$out"
  assert "posix holders=0: staged into a scoped scratch tool dir first" grep -q 'scoped=1' "$lf_log"
  assert "posix holders=0: then swapped the live install" grep -qE 'tool install --force --with mcp>=1\.30\.0,<3 graphifyy\[ollama\] @ git\+' "$lf_log"
  assert "posix holders=0: the stage ran BEFORE the swap" \
    test "$(grep -n 'scoped=1' "$lf_log" | head -1 | cut -d: -f1)" -lt "$(grep -n -- '--force' "$lf_log" | head -1 | cut -d: -f1)"
  # shellcheck disable=SC2016
  assert "posix holders=0: no SKIP" bash -c '! grep -q "SKIP" <<<"$1"' _ "$out"
  assert "posix holders=0: the staging scratch dir is cleaned up" lf_tmp_empty

  echo "[test-graphify-bin] graphify_update (POSIX): a holder appears DURING staging -> re-probe SKIPs before the swap"
  lf_setup held-late 0.0.1
  late_bin="$tmpdir/lf-held-late-pgrep"; mkdir -p "$late_bin"
  late_count="$tmpdir/lf-held-late-count"; : > "$late_count"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\necho x >> "%s"\n[ "$(grep -c . "%s")" -le 1 ] && exit 1\nprintf "101\\n102\\n103\\n"\n' \
    "$late_count" "$late_count" > "$late_bin/pgrep"
  chmod +x "$late_bin/pgrep"
  lf_extra_path="$late_bin"
  late_proc="$tmpdir/lf-held-late-proc"; mkdir -p "$late_proc/self"
  for late_pid in 101 102 103; do
    mkdir -p "$late_proc/$late_pid"
    printf 'graphify-mcp\0' > "$late_proc/$late_pid/cmdline"
  done
  out=$(GRAPHIFY_PROC_ROOT="$late_proc" lf_run env -u GRAPHIFY_MCP_HOLDERS -u GRAPHIFY_MCP_HOLDER_DETAILS)
  assert "late holder: rc 0" grep -q '^RC=0$' <<<"$out"
  assert "late holder: the stage DID run (first probe was clear)" grep -q 'scoped=1' "$lf_log"
  # shellcheck disable=SC2016
  assert "late holder: NO --force swap attempted" bash -c '! grep -q -- "--force" "$1"' _ "$lf_log"
  assert "late holder: SKIP with the re-probed count" grep -q 'SKIP: 3 graphify-mcp process' <<<"$out"
  assert "late holder: names the late holders" grep -qE '^ +pid 101' <<<"$out"
  assert "late holder: gives the remedy" grep -q 'reconnect /mcp or quit the holders, then re-run' <<<"$out"
  assert "late holder: the skip is tracked" grep -q 'SKIPPED 1 consecutive' <<<"$out"
  assert "late holder: the live install still at the old version" grep -q '^graphifyy v0.0.1$' "$lf_list"
  assert "late holder: the staging scratch dir is cleaned up" lf_tmp_empty

  echo "[test-graphify-bin] graphify_update (POSIX): every graphify invocation carries GRAPHIFY_NO_AUTO_REFRESH=1; skill marker == pin"
  lf_setup noauto 0.0.1
  gel="$tmpdir/lf-noauto-graphify-env"; : > "$gel"
  out=$(lf_run GRAPHIFY_MCP_HOLDERS=0 GRAPHIFY_ENV_LOG="$gel" env -u GRAPHIFY_NO_AUTO_REFRESH)
  assert "noauto: rc 0" grep -q '^RC=0$' <<<"$out"
  assert "noauto: graphify ran at least twice (staged + live verify)" test "$(grep -c . "$gel")" -ge 2
  # shellcheck disable=SC2016
  assert "noauto: EVERY graphify invocation saw GRAPHIFY_NO_AUTO_REFRESH=1" \
    bash -c '! grep -qv "NO_AUTO_REFRESH=1$" "$1"' _ "$gel"
  assert "noauto: skill marker advanced to the pin" \
    test "$(cat "$lf_home/gplug/skills/graphify/.graphify_version" 2>/dev/null)" = "$pinned_ver"
  assert "noauto: skill body is the new package's" grep -q "STUB SKILL BODY v$pinned_ver" "$lf_home/gplug/skills/graphify/SKILL.md"
  assert "noauto: the staging scratch dir is cleaned up" lf_tmp_empty

  echo "[test-graphify-bin] graphify_update (POSIX): the STAGE fails -> live install untouched"
  for _knob in STUB_UV_STAGE_RC=1 STUB_UV_NO_OPENAI=1; do
    lf_setup "stagefail-${_knob%%=*}" 0.0.1
    out=$(lf_run GRAPHIFY_MCP_HOLDERS=0 "$_knob")
    assert "stage fail ($_knob): rc 1" grep -q '^RC=1$' <<<"$out"
    # shellcheck disable=SC2016
    assert "stage fail ($_knob): the live --force install was NEVER attempted" \
      bash -c '! grep -q -- "--force" "$1"' _ "$lf_log"
    assert "stage fail ($_knob): uv tool list still reports the old version" grep -q '^graphifyy v0.0.1$' "$lf_list"
    assert "stage fail ($_knob): the live binary still runs at the old version" grep -q '^graphify 0.0.1$' <<<"$(lf_live_version)"
    assert "stage fail ($_knob): says the live install is untouched" grep -q 'live install is untouched' <<<"$out"
    assert "stage fail ($_knob): the staging scratch dir is cleaned up" lf_tmp_empty
  done

  echo "[test-graphify-bin] graphify_update (POSIX): recorded [all,ollama] -> no duplicate ollama"
  lf_setup dedup 0.0.1
  printf 'requirements = [{ name = "graphifyy", extras = ["all", "ollama"] }]\n' > "$lf_tools/graphifyy/uv-receipt.toml"
  out=$(lf_run GRAPHIFY_MCP_HOLDERS=0)
  assert "dedup: rc 0" grep -q '^RC=0$' <<<"$out"
  assert "dedup: spec is exactly graphifyy[all,ollama]" grep -qE -- '--force --with mcp>=1\.30\.0,<3 graphifyy\[all,ollama\] @ git\+' "$lf_log"

  echo "[test-graphify-bin] graphify_update (POSIX): AT the pin but the [ollama] extra is missing -> upgraded in place"
  lf_setup atpin-noollama "$pinned_ver"
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\ncase "$2" in *openai*) exit 1 ;; *) exit 0 ;; esac\n' > "$lf_tools/graphifyy/bin/python"
  chmod +x "$lf_tools/graphifyy/bin/python"
  out=$(lf_run GRAPHIFY_MCP_HOLDERS=0)
  assert "at-pin no-ollama: rc 0" grep -q '^RC=0$' <<<"$out"
  assert "at-pin no-ollama: says why" grep -q 'lacks the \[ollama\] extra' <<<"$out"
  assert "at-pin no-ollama: reinstalls graphifyy[ollama] at the SAME pin" \
    grep -qE -- "--force --with mcp>=1\.30\.0,<3 graphifyy\[ollama\] @ git\+https://github\.com/yotamleo-org/graphify@[0-9a-f]{40}\$" "$lf_log"

  echo "[test-graphify-bin] graphify_update (POSIX): AT the pin WITH the [ollama] extra -> up to date, no install"
  lf_setup atpin-ollama "$pinned_ver"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$lf_tools/graphifyy/bin/python"; chmod +x "$lf_tools/graphifyy/bin/python"
  out=$(lf_run GRAPHIFY_MCP_HOLDERS=0)
  assert "at-pin ollama: up to date" grep -q 'up to date' <<<"$out"
  # shellcheck disable=SC2016
  assert "at-pin ollama: no install" bash -c '! grep -q "tool install" "$1"' _ "$lf_log"
else
  echo "[test-graphify-bin] SKIP: POSIX stage+swap cases (uname is neither Linux nor Darwin)"
fi

echo "[test-graphify-bin] graphify_update (Windows seam): AT the pin, [ollama] missing, holders=2 -> SKIP, no install"
lf_setup win-atpin "$pinned_ver"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\ncase "$2" in *openai*) exit 1 ;; *) exit 0 ;; esac\n' > "$lf_tools/graphifyy/bin/python"
chmod +x "$lf_tools/graphifyy/bin/python"
out=$(lf_run GRAPHIFY_PLATFORM_OVERRIDE=MINGW64_NT-10.0 GRAPHIFY_MCP_HOLDERS=2)
assert "win at-pin no-ollama + holders: rc 0" grep -q '^RC=0$' <<<"$out"
assert "win at-pin no-ollama + holders: SKIPs" grep -q 'SKIP: 2 graphify-mcp process' <<<"$out"
# shellcheck disable=SC2016
assert "win at-pin no-ollama + holders: NO install attempted" bash -c '! grep -q "tool install" "$1"' _ "$lf_log"

echo "[test-graphify-bin] graphify_update (Windows seam): holders=0 -> swaps directly, no staging"
lf_setup win-clear 0.0.1
out=$(lf_run GRAPHIFY_PLATFORM_OVERRIDE=MINGW64_NT-10.0 GRAPHIFY_MCP_HOLDERS=0)
assert "win clear: rc 0" grep -q '^RC=0$' <<<"$out"
assert "win clear: swapped" grep -q -- '--force' "$lf_log"
# shellcheck disable=SC2016
assert "win clear: no scoped staging install" bash -c '! grep -q "scoped=1" "$1"' _ "$lf_log"

echo "[test-graphify-bin] graphify_update: uv graphifyy AHEAD of pin -> left as-is, no install (CR codex-1: never downgrade/clobber)"
gua_home="$tmpdir/gup-ahead"; mkdir -p "$gua_home"
gua_tools="$tmpdir/gup-ahead-tools"; mkdir -p "$gua_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy" }]\n' > "$gua_tools/graphifyy/uv-receipt.toml"
make_fake_graphify_venv "$gua_tools" "99.0.0" > /dev/null
gua_list="$tmpdir/gup-ahead-list"; printf 'graphifyy v99.0.0\n' > "$gua_list"
gua_bin="$tmpdir/gup-ahead-bin"; mkdir -p "$gua_bin"
cat > "$gua_bin/graphify" <<'EOF'
#!/usr/bin/env bash
echo x
EOF
chmod +x "$gua_bin/graphify"
gua_log="$tmpdir/gup-ahead-log"; : > "$gua_log"
out=$(HOME="$gua_home" GRAPHIFY_PLUGIN_DIR="$gua_home/gplug" PATH="$gua_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$gua_tools" UV_LIST_FILE="$gua_list" \
      UV_BIN_DIR="$gua_bin" UV_LOG="$gua_log" \
      bash -c 'unset CLAUDE_CONFIG_DIR; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "update ahead-of-pin: rc 0" grep -q '^RC=0$' <<<"$out"
assert "update ahead-of-pin: reports not behind / leaving as-is" grep -qiE 'not behind|leaving as-is' <<<"$out"
# shellcheck disable=SC2016
assert "update ahead-of-pin: no install call (never downgrade)" bash -c '! grep -q "tool install" "$1"' _ "$gua_log"
assert "update ahead-of-pin: stale skill refreshed to installed version" grep -qi 'skill refreshed' <<<"$out"

echo "[test-graphify-bin] _graphify_version_lt fails safe on empty/unparseable input"
# shellcheck disable=SC2016
assert "version_lt: empty installed -> NOT lower (rc 1)" \
  bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; ! _graphify_version_lt "" "0.9.22"'
assert "version_lt: genuine behind -> lower (rc 0)" \
  bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_version_lt "0.9.1" "0.9.22"'

echo "[test-graphify-bin] _graphify_version_lt: +himmel.N is newer than the same base"
# shellcheck disable=SC2016
assert "version_lt: upstream base is behind its own +himmel.1 build" \
  bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_version_lt "0.9.93" "0.9.93+himmel.1"'
# shellcheck disable=SC2016
assert "version_lt: +himmel.1 is behind +himmel.2" \
  bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_version_lt "0.9.93+himmel.1" "0.9.93+himmel.2"'
# shellcheck disable=SC2016
assert "version_lt: equal +himmel.1 -> NOT lower" \
  bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; ! _graphify_version_lt "0.9.93+himmel.1" "0.9.93+himmel.1"'
# shellcheck disable=SC2016
assert "version_lt: +himmel.2 is not behind +himmel.1" \
  bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; ! _graphify_version_lt "0.9.93+himmel.2" "0.9.93+himmel.1"'
# shellcheck disable=SC2016
assert "version_lt: the next upstream patch is ahead of +himmel.1 -> NOT lower" \
  bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; ! _graphify_version_lt "0.9.94" "0.9.93+himmel.1"'
# shellcheck disable=SC2016
assert "version_lt: the previous PyPI pin is behind the fork build" \
  bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_version_lt "0.9.92" "0.9.93+himmel.1"'

echo "[test-graphify-bin] _graphify_installed_version keeps the +himmel.N local part"
ivl_list="$tmpdir/installed-version-list"; printf 'graphifyy v0.9.93+himmel.1\n- graphify\n' > "$ivl_list"
ivl_out="$(PATH="$stub_dir/bin:$base_path" UV_LOG="$tmpdir/ivl-log" UV_LIST_FILE="$ivl_list" UV_TOOL_DIR="$tmpdir/ivl-tools" \
  bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_installed_version')"
assert "installed_version: uv tool list v0.9.93+himmel.1 -> 0.9.93+himmel.1" test "$ivl_out" = "0.9.93+himmel.1"

echo "[test-graphify-bin] graphify_update: uv graphifyy with UNPARSEABLE version -> left as-is, no install"
guu_home="$tmpdir/gup-unparse"; mkdir -p "$guu_home"
guu_tools="$tmpdir/gup-unparse-tools"; mkdir -p "$guu_tools/graphifyy"
printf 'requirements = [{ name = "graphifyy" }]\n' > "$guu_tools/graphifyy/uv-receipt.toml"
guu_list="$tmpdir/gup-unparse-list"; printf 'graphifyy vunknown\n' > "$guu_list"
guu_bin="$tmpdir/gup-unparse-bin"; mkdir -p "$guu_bin"
cat > "$guu_bin/graphify" <<'EOF'
#!/usr/bin/env bash
echo x
EOF
chmod +x "$guu_bin/graphify"
guu_log="$tmpdir/gup-unparse-log"; : > "$guu_log"
out=$(HOME="$guu_home" GRAPHIFY_PLUGIN_DIR="$guu_home/gplug" PATH="$guu_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$guu_tools" UV_LIST_FILE="$guu_list" \
      UV_BIN_DIR="$guu_bin" UV_LOG="$guu_log" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "update unparseable-ver: rc 0" grep -q '^RC=0$' <<<"$out"
# shellcheck disable=SC2016
assert "update unparseable-ver: no install call (never clobber on uncertainty)" \
  bash -c '! grep -q "tool install" "$1"' _ "$guu_log"

echo "[test-graphify-bin] graphify_update: not installed -> fresh install at pin"
gun_home="$tmpdir/gup-none"; mkdir -p "$gun_home"
gun_tools="$tmpdir/gup-none-tools"; mkdir -p "$gun_tools"
gun_list="$tmpdir/gup-none-list"; : > "$gun_list"
gun_bin="$tmpdir/gup-none-bin"; mkdir -p "$gun_bin"
gun_log="$tmpdir/gup-none-log"; : > "$gun_log"
out=$(HOME="$gun_home" GRAPHIFY_PLUGIN_DIR="$gun_home/gplug" PATH="$gun_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$gun_tools" UV_LIST_FILE="$gun_list" \
      UV_BIN_DIR="$gun_bin" UV_LOG="$gun_log" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "update missing: exactly one install call (fresh at pin)" test "$(grep -c 'UV tool install' "$gun_log")" -eq 1

echo "[test-graphify-bin] graphify_update: foreign NON-uv install -> left as-is, no install"
guf_home="$tmpdir/gup-foreign"; mkdir -p "$guf_home"
guf_bin="$tmpdir/gup-foreign-bin"; mkdir -p "$guf_bin"
cat > "$guf_bin/graphify" <<'EOF'
#!/usr/bin/env bash
echo x
EOF
chmod +x "$guf_bin/graphify"
guf_list="$tmpdir/gup-foreign-list"; : > "$guf_list"
guf_log="$tmpdir/gup-foreign-log"; : > "$guf_log"
out=$(HOME="$guf_home" GRAPHIFY_PLUGIN_DIR="$guf_home/gplug" PATH="$guf_bin:$stub_dir/bin:$base_path" UV_TOOL_DIR="$tmpdir/gup-foreign-tools" UV_LIST_FILE="$guf_list" \
      UV_BIN_DIR="$tmpdir/gup-foreign-bin2" UV_LOG="$guf_log" \
      bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_update; echo "RC=$?"' 2>&1)
assert "update foreign non-uv: rc 0" grep -q '^RC=0$' <<<"$out"
assert "update foreign non-uv: left as-is" grep -qi 'leaves it as-is' <<<"$out"
# shellcheck disable=SC2016
assert "update foreign non-uv: no install call" bash -c '! grep -q "tool install" "$1"' _ "$guf_log"

echo "[test-graphify-bin] POSIX MCP entrypoint wins over a stale executable-suffix shim"
posix_mcp="$tmpdir/posix-mcp"; mkdir -p "$posix_mcp"
printf '#!/bin/sh\nexit 0\n' > "$posix_mcp/graphify-mcp"
printf '#!/bin/sh\nexit 1\n' > "$posix_mcp/graphify-mcp.exe"
# shellcheck disable=SC2016
mcp_path=$(PATH="$stub_dir/bin:$base_path" UV_TOOL_DIR="$posix_mcp" UV_LOG="$tmpdir/posix-mcp-log" \
  bash -c '. "$1/graphify-bin.sh"; _graphify_mcp_entrypoint' _ "$SCRIPT_DIR")
assert "entrypoint uses graphify-mcp, not the retired executable-suffix shim" test "$mcp_path" = "$posix_mcp/graphify-mcp"

echo "[test-graphify-bin] _graphify_mcp_import_ok probes the ENTRYPOINT's interpreter"
probe_dir="$tmpdir/mcp-probe"; mkdir -p "$probe_dir"
cat > "$probe_dir/py-ok" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$probe_dir/py-fail" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$probe_dir/py-ok" "$probe_dir/py-fail"
probe_home="$tmpdir/probe-home"; mkdir -p "$probe_home"
printf '#!%s/py-ok python\n' "$probe_dir" > "$probe_dir/graphify-mcp"
chmod +x "$probe_dir/graphify-mcp"
rc=0
HOME="$probe_home" GRAPHIFY_PLUGIN_DIR="$probe_home/gplug" PATH="$probe_dir:$utils_bin:$base_path" \
  bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_mcp_import_ok' || rc=$?
assert "probe rc 0 when the shebang python imports mcp" test "$rc" -eq 0
printf '#!%s/py-fail python\n' "$probe_dir" > "$probe_dir/graphify-mcp"
rc=0
HOME="$probe_home" GRAPHIFY_PLUGIN_DIR="$probe_home/gplug" PATH="$probe_dir:$utils_bin:$base_path" \
  bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_mcp_import_ok' || rc=$?
assert "probe rc 1 when the shebang python cannot import mcp" test "$rc" -eq 1
rm -f "$probe_dir/graphify-mcp"
rc=0
HOME="$probe_home" GRAPHIFY_PLUGIN_DIR="$probe_home/gplug" PATH="$probe_dir:$utils_bin:$base_path" \
  bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; _graphify_mcp_import_ok' || rc=$?
assert "probe rc 2 (unvalidated) when no interpreter is resolvable" test "$rc" -eq 2
probe_py3="$(command -v python3 2>/dev/null || true)"
if [ -n "$probe_py3" ] && "$probe_py3" -m venv --without-pip "$probe_dir/venv" >/dev/null 2>&1; then
  mkdir -p "$probe_dir/planted"
  printf 'raise SystemExit(0)\n' > "$probe_dir/planted/mcp.py"
  printf '#!%s/venv/bin/python\n' "$probe_dir" > "$probe_dir/graphify-mcp"
  chmod +x "$probe_dir/graphify-mcp"
  assert "planted mcp.py fixture exists" test -f "$probe_dir/planted/mcp.py"
  rc=0
  HOME="$probe_home" GRAPHIFY_PLUGIN_DIR="$probe_home/gplug" PATH="$probe_dir:$utils_bin:$base_path" \
    bash -c 'cd "$2" || exit 125; . "$1/graphify-bin.sh" || exit 126; _graphify_mcp_import_ok' _ "$SCRIPT_DIR" "$probe_dir/planted" || rc=$?
  assert "probe rc 1 when only the caller cwd carries an mcp module" test "$rc" -eq 1
  rm -f "$probe_dir/graphify-mcp"
else
  echo "  skip: no python3 with venv for the planted-mcp probe" >&2
fi

echo "[test-graphify-bin] consumer wiring — setup.sh/adopt.sh source graphify-bin.sh"
repo_root="$(cd "$SCRIPT_DIR/../.." && pwd)"
assert "setup.sh sources graphify-bin.sh" grep -q 'lib/graphify-bin.sh' "$repo_root/scripts/setup.sh"
assert "setup.sh calls graphify_install" grep -q 'graphify_install' "$repo_root/scripts/setup.sh"
assert "adopt.sh sources graphify-bin.sh" grep -q 'lib/graphify-bin.sh' "$repo_root/scripts/adopt.sh"
assert "adopt.sh calls graphify_install" grep -q 'graphify_install' "$repo_root/scripts/adopt.sh"

assert "graphify-bin.sh defines graphify_register_mcp" grep -q 'graphify_register_mcp()' "$SCRIPT_DIR/graphify-bin.sh"
assert "graphify-bin.sh CLI exposes register-mcp" grep -q 'register-mcp) graphify_register_mcp' "$SCRIPT_DIR/graphify-bin.sh"
assert "graphify_register_mcp uses bare name for project scope" grep -q 'mcp_arg="graphify-mcp"' "$SCRIPT_DIR/graphify-bin.sh"

se_stub="$(mktemp -d -t graphify-bin-sete.XXXXXX)"
cat > "$se_stub/claude" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *"mcp add"*) echo "MCP server graphify already exists in project config" >&2; exit 1 ;;
esac
exit 0
STUB
chmod +x "$se_stub/claude"
se_out="$(PATH="$se_stub:$PATH" bash -c 'set -euo pipefail; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_register_mcp project; echo SE-REACHED-END' 2>&1 || true)"
# shellcheck disable=SC2016
assert "set -e caller: nonzero mcp add (already-exists) does not abort" \
  bash -c 'printf "%s" "$1" | grep -q SE-REACHED-END' _ "$se_out"
# shellcheck disable=SC2016
assert "already-exists rc!=0 handled as idempotent skip" \
  bash -c 'printf "%s" "$1" | grep -qi "already registered at project scope"' _ "$se_out"
rm -rf "$se_stub"

od_dir="$(mktemp -d -t graphify-bin-od.XXXXXX)" || exit 1
mkdir -p "$od_dir/stub" "$od_dir/uvbin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$od_dir/uvbin/graphify-mcp"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nif [ "$1 $2" = "tool dir" ]; then echo "%s"; fi\n' "$od_dir/uvbin" > "$od_dir/stub/uv"
printf '#!/usr/bin/env bash\necho called >> "%s/claude-called"\nexit 0\n' "$od_dir" > "$od_dir/stub/claude"
chmod +x "$od_dir/uvbin/graphify-mcp" "$od_dir/stub/uv" "$od_dir/stub/claude"
od_file="$od_dir/home/.config/himmel/mcp-on-demand.json"
PATH="$od_dir/stub:$PATH" HIMMEL_MCP_ONDEMAND_FILE="$od_file" bash -c 'set -euo pipefail; . "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_register_mcp_on_demand; graphify_register_mcp_on_demand' >"$od_dir/out" 2>&1 || true
assert "on-demand registration writes the graphify entry with the absolute entrypoint" \
  node -e 'const s=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).mcpServers.graphify; process.exit(s.type==="stdio"&&s.command===process.argv[2]?0:1)' "$od_file" "$od_dir/uvbin/graphify-mcp"
assert "on-demand registration never calls claude mcp add" test ! -e "$od_dir/claude-called"
# shellcheck disable=SC2016
assert "on-demand registration keeps other registry entries" \
  bash -c 'printf "{\"mcpServers\":{\"other\":{\"type\":\"stdio\",\"command\":\"x\"}}}" > "$1"; PATH="$2:$PATH" HIMMEL_MCP_ONDEMAND_FILE="$1" bash -c ". \"$3/graphify-bin.sh\"; graphify_register_mcp_on_demand" >/dev/null 2>&1; node -e "const m=JSON.parse(require(\"fs\").readFileSync(process.argv[1],\"utf8\")).mcpServers; process.exit(m.other&&m.graphify?0:1)" "$1"' _ "$od_file" "$od_dir/stub" "$SCRIPT_DIR"
# shellcheck disable=SC2016
assert "on-demand re-registration keeps operator args and env, refreshes the command" \
  bash -c 'printf "{\"mcpServers\":{\"graphify\":{\"type\":\"stdio\",\"command\":\"old\",\"args\":[\"--x\"],\"env\":{\"K\":\"1\"}}}}" > "$1"; PATH="$2:$PATH" HIMMEL_MCP_ONDEMAND_FILE="$1" bash -c ". \"$3/graphify-bin.sh\"; graphify_register_mcp_on_demand" >/dev/null 2>&1; node -e "const s=JSON.parse(require(\"fs\").readFileSync(process.argv[1],\"utf8\")).mcpServers.graphify; process.exit(s.args[0]===\"--x\"&&s.env.K===\"1\"&&s.command!==\"old\"?0:1)" "$1"' _ "$od_file" "$od_dir/stub" "$SCRIPT_DIR"
od_register() {
  PATH="$od_dir/stub:$PATH" HIMMEL_MCP_ONDEMAND_FILE="$1" bash -c '. "$1/graphify-bin.sh"; graphify_register_mcp_on_demand' _ "$SCRIPT_DIR" >/dev/null 2>&1
}
od_mode_is_600() { [ "$(node -e 'process.stdout.write((require("fs").statSync(process.argv[1]).mode&0o777).toString(8))' "$1")" = "600" ]; }
od_priv="$od_dir/priv/mcp-on-demand.json"
mkdir -p "$od_dir/priv"
(umask 022; od_register "$od_priv")
assert "on-demand registry stays private: a new file is 0600 under umask 022" od_mode_is_600 "$od_priv"
chmod 644 "$od_priv"
assert "on-demand re-registration succeeds over a permissive existing file" od_register "$od_priv"
assert "on-demand re-registration clamps a permissive existing file back to 0600" od_mode_is_600 "$od_priv"
rm -rf "$od_dir"
# shellcheck disable=SC2016
assert "setup.sh registers graphify on demand, not at user scope" \
  bash -c 'grep -q "graphify_register_mcp_on_demand" "$1" && ! grep -q "graphify_register_mcp user" "$1"' _ "$repo_root/scripts/setup.sh"
graphify_registrations() {
  # shellcheck disable=SC2016
  bash -c '
    eval "$(awk "/^wire_graphify_core\\(\\) \\{\$/,/^}\$/" "$1")"
    graphify_install() { :; }
    graphify_price_hooks() { :; }
    graphify_register_mcp() { echo "registered: claude-scope $*"; }
    graphify_register_mcp_on_demand() { echo "registered: on-demand"; }
    SCOPE="$2" DRY_RUN=0 TARGET=/nonexistent
    wire_graphify_core
  ' _ "$repo_root/scripts/adopt.sh" "$1" | grep '^registered:' || true
}
assert "adopt.sh project scope registers graphify on demand, once, with no claude mcp scope" \
  test "$(graphify_registrations project)" = "registered: on-demand"
assert "adopt.sh user scope registers graphify on demand, once, with no claude mcp scope" \
  test "$(graphify_registrations user)" = "registered: on-demand"
assert "adopt.sh local scope registers graphify on demand, once, with no claude mcp scope" \
  test "$(graphify_registrations local)" = "registered: on-demand"

price_checker="$tmpdir/price-check.js"
cat > "$price_checker" <<'PRICECHECK'
const fs = require('fs');
const root = process.argv[2];

function readJSON(p) {
  let raw;
  try { raw = fs.readFileSync(p, 'utf8'); } catch (e) { return { exists: false }; }
  try { return { exists: true, ok: true, data: JSON.parse(raw) }; }
  catch (e) { return { exists: true, ok: false }; }
}

const isGuard = (e) => {
  const s = JSON.stringify(e);
  return /graphify/i.test(s) && /hook-guard|hook-check/.test(s);
};

const c = readJSON(root + '/.claude/settings.json');
console.log('CLAUDE_EXISTS=' + c.exists);
if (c.exists) {
  console.log('CLAUDE_PARSE_OK=' + c.ok);
  if (c.ok) {
    const pre = (c.data.hooks && c.data.hooks.PreToolUse) || [];
    const guards = pre.filter(isGuard);
    console.log('CLAUDE_TOTAL=' + pre.length);
    console.log('CLAUDE_GUARD_COUNT=' + guards.length);
    console.log('CLAUDE_GUARD_INDEX=' + pre.findIndex(isGuard));
    console.log('CLAUDE_HAS_HOOKGUARD_READ=' + JSON.stringify(pre).includes('hook-guard read'));
    console.log('CLAUDE_HAS_FRESHNESS_ADVISORY=' + JSON.stringify(pre).includes('graphify-freshness-advisory.sh'));
    console.log('CLAUDE_FIRST_MATCHER=' + (pre[0] && pre[0].matcher));
    console.log('CLAUDE_LAST_MATCHER=' + (pre[pre.length - 1] && pre[pre.length - 1].matcher));
    console.log('CLAUDE_ALL_MATCHERS=' + JSON.stringify(pre.map((e) => e.matcher)));
    console.log('CLAUDE_ALL_HOOK_COMMANDS=' + JSON.stringify(pre.flatMap((e) => (e.hooks || []).map((h) => h.command))));
    if (guards.length === 1) {
      console.log('CLAUDE_GUARD_MATCHER=' + guards[0].matcher);
      console.log('CLAUDE_GUARD_TIMEOUT=' + guards[0].hooks[0].timeout);
      console.log('CLAUDE_GUARD_COMMAND=' + guards[0].hooks[0].command);
    }
  }
}

const x = readJSON(root + '/.codex/hooks.json');
console.log('CODEX_EXISTS=' + x.exists);
if (x.exists) {
  console.log('CODEX_PARSE_OK=' + x.ok);
  if (x.ok) {
    const pre = (x.data.hooks && x.data.hooks.PreToolUse) || [];
    console.log('CODEX_TOTAL=' + pre.length);
    console.log('CODEX_GRAPHIFY_COUNT=' + pre.filter((e) => /graphify/i.test(JSON.stringify(e))).length);
  }
}
PRICECHECK

price_field() {
  printf '%s\n' "$1" | sed -n "s/^$2=//p" | tail -1
}

price_verdict() {
  local ppat
  ppat="$(printf '%s' "$3" | sed 's/\./\\./g; s#/#[/\\\\]#g')"
  grep -qE "graphify hook pricing -- ${2}: .*${ppat}\$" <<< "$1"
}

expected_priced_command='command -v graphify >/dev/null 2>&1 && exec graphify hook-guard search; exit 0'

echo "[test-graphify-bin] graphify_price_hooks: POSITIVE CONTROL — reprices the stock upstream shape"
pos_fixture="$tmpdir/price-positive"
mkdir -p "$pos_fixture/.claude" "$pos_fixture/.codex"
cat > "$pos_fixture/.claude/settings.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Edit|Write",
        "hooks": [
          { "type": "command", "command": ".claude/hooks/block-edit-on-main.sh" }
        ]
      },
      {
        "matcher": "Bash|Grep",
        "hooks": [
          { "type": "command", "command": "C:/Users/x/.local/bin/graphify.EXE hook-guard search" }
        ]
      },
      {
        "matcher": "Read|Glob",
        "hooks": [
          { "type": "command", "command": "C:/Users/x/.local/bin/graphify.EXE hook-guard read" }
        ]
      },
      {
        "matcher": ".*",
        "hooks": [
          { "type": "command", "command": ".claude/hooks/auto-arm-on-cap.sh" }
        ]
      }
    ]
  }
}
EOF
cat > "$pos_fixture/.codex/hooks.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": ".codex/run-hook.sh --sandbox block-read-secrets.sh" }
        ]
      },
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "graphify.EXE hook-check" }
        ]
      }
    ]
  }
}
EOF

out=$(bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$pos_fixture" 2>&1)
assert "positive control: rc 0" grep -q '^RC=0$' <<<"$out"
assert "positive control: settings reported repriced" price_verdict "$out" "repriced" ".claude/settings.json"
assert "positive control: codex reported repriced" price_verdict "$out" "repriced" ".codex/hooks.json"

check1="$(node "$price_checker" "$pos_fixture")"
assert "positive control: settings still valid JSON" test "$(price_field "$check1" CLAUDE_PARSE_OK)" = "true"
assert "positive control: codex still valid JSON" test "$(price_field "$check1" CODEX_PARSE_OK)" = "true"
assert "positive control: exactly ONE graphify entry in settings" test "$(price_field "$check1" CLAUDE_GUARD_COUNT)" = "1"
assert "positive control: priced matcher is Grep|Glob" test "$(price_field "$check1" CLAUDE_GUARD_MATCHER)" = "Grep|Glob"
assert "positive control: priced timeout is 3" test "$(price_field "$check1" CLAUDE_GUARD_TIMEOUT)" = "3"
assert "positive control: priced command matches exactly" \
  test "$(price_field "$check1" CLAUDE_GUARD_COMMAND)" = "$expected_priced_command"
assert "positive control: no entry mentions hook-guard read" test "$(price_field "$check1" CLAUDE_HAS_HOOKGUARD_READ)" = "false"
assert "positive control: unrelated entries survive in order (first)" test "$(price_field "$check1" CLAUDE_FIRST_MATCHER)" = "Edit|Write"
assert "positive control: unrelated entries survive in order (last)" test "$(price_field "$check1" CLAUDE_LAST_MATCHER)" = ".*"
assert "positive control: priced entry sits at the first graphify entry's index" test "$(price_field "$check1" CLAUDE_GUARD_INDEX)" = "1"
assert "positive control: total PreToolUse entries is unrelated(2) + priced(1)" test "$(price_field "$check1" CLAUDE_TOTAL)" = "3"
assert "positive control: codex has ZERO graphify entries" test "$(price_field "$check1" CODEX_GRAPHIFY_COUNT)" = "0"
assert "positive control: codex's unrelated entry survives" test "$(price_field "$check1" CODEX_TOTAL)" = "1"

# shellcheck disable=SC2016
assert "positive control: no leftover atomic-write temp file in .claude" \
  bash -c 'out=$(ls "$1" 2>/dev/null | grep "\.tmp$"); [ -z "$out" ]' _ "$pos_fixture/.claude"
# shellcheck disable=SC2016
assert "positive control: no leftover atomic-write temp file in .codex" \
  bash -c 'out=$(ls "$1" 2>/dev/null | grep "\.tmp$"); [ -z "$out" ]' _ "$pos_fixture/.codex"

echo "[test-graphify-bin] graphify_price_hooks: idempotence — a second run is a byte-identical no-op"
settings_before="$(cat "$pos_fixture/.claude/settings.json")"
codex_before="$(cat "$pos_fixture/.codex/hooks.json")"
out2=$(bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$pos_fixture" 2>&1)
settings_after="$(cat "$pos_fixture/.claude/settings.json")"
codex_after="$(cat "$pos_fixture/.codex/hooks.json")"
assert "idempotent re-run: rc 0" grep -q '^RC=0$' <<<"$out2"
assert "idempotent re-run: settings reported already priced" price_verdict "$out2" "already priced" ".claude/settings.json"
assert "idempotent re-run: settings byte-identical" test "$settings_before" = "$settings_after"
assert "idempotent re-run: codex byte-identical" test "$codex_before" = "$codex_after"

echo "[test-graphify-bin] graphify_price_hooks: never eats a non-guard graphify hook (himmel's own chain member)"
survive_fixture="$tmpdir/price-survive"
mkdir -p "$survive_fixture/.claude"
cat > "$survive_fixture/.claude/settings.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "SessionStart",
        "hooks": [
          { "type": "command", "command": ".claude/hooks/graphify-freshness-advisory.sh" }
        ]
      },
      {
        "matcher": "Bash|Grep",
        "hooks": [
          { "type": "command", "command": "graphify.EXE hook-guard search" }
        ]
      },
      {
        "matcher": "Read|Glob",
        "hooks": [
          { "type": "command", "command": "graphify.EXE hook-guard read" }
        ]
      }
    ]
  }
}
EOF
out=$(bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$survive_fixture" 2>&1)
assert "survive: rc 0" grep -q '^RC=0$' <<<"$out"
check2="$(node "$price_checker" "$survive_fixture")"
assert "survive: graphify-freshness-advisory.sh entry survives" test "$(price_field "$check2" CLAUDE_HAS_FRESHNESS_ADVISORY)" = "true"
assert "survive: exactly one guard entry left (the priced one)" test "$(price_field "$check2" CLAUDE_GUARD_COUNT)" = "1"
assert "survive: total is advisory(1) + priced(1)" test "$(price_field "$check2" CLAUDE_TOTAL)" = "2"

echo "[test-graphify-bin] graphify_price_hooks: HOOK-level filtering — a mixed entry keeps its unrelated hook, a pure-guard entry is dropped entirely (CR finding 1)"
write_mixed_hook_fixture() {
  local dir="$1"
  mkdir -p "$dir/.claude"
  cat > "$dir/.claude/settings.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Grep",
        "hooks": [
          { "type": "command", "command": "graphify.EXE hook-guard search" },
          { "type": "command", "command": "bash scripts/hooks/my-other-hook.sh" }
        ]
      },
      {
        "matcher": "Read|Glob",
        "hooks": [
          { "type": "command", "command": "graphify.EXE hook-guard read" }
        ]
      },
      {
        "matcher": ".*",
        "hooks": [
          { "type": "command", "command": ".claude/hooks/auto-arm-on-cap.sh" }
        ]
      }
    ]
  }
}
EOF
}

mixed_fixture="$tmpdir/price-mixed-hooks"
write_mixed_hook_fixture "$mixed_fixture"
mixed_out=$(bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$mixed_fixture" 2>&1)
assert "mixed: rc 0" grep -q '^RC=0$' <<<"$mixed_out"
check_mixed="$(node "$price_checker" "$mixed_fixture")"
assert "mixed: settings still valid JSON" test "$(price_field "$check_mixed" CLAUDE_PARSE_OK)" = "true"
assert "mixed: total is priced(1) + surviving-mixed(1) + unrelated(1) = 3" test "$(price_field "$check_mixed" CLAUDE_TOTAL)" = "3"
assert "mixed: exactly one guard entry left (the priced one)" test "$(price_field "$check_mixed" CLAUDE_GUARD_COUNT)" = "1"
# shellcheck disable=SC2016
assert "mixed: the Read|Glob pure-guard entry was removed entirely" \
  bash -c '! grep -q "Read|Glob" <<<"$1"' _ "$(price_field "$check_mixed" CLAUDE_ALL_MATCHERS)"
assert "mixed: the Grep entry (with its surviving unrelated hook) is still present" \
  grep -q '"Grep"' <<<"$(price_field "$check_mixed" CLAUDE_ALL_MATCHERS)"
assert "mixed: the unrelated hook survived" grep -qF "my-other-hook.sh" <<<"$(price_field "$check_mixed" CLAUDE_ALL_HOOK_COMMANDS)"
assert "mixed: 'hook-guard' now appears in exactly ONE surviving hook command (the priced one)" \
  test "$(grep -o 'hook-guard' <<<"$(price_field "$check_mixed" CLAUDE_ALL_HOOK_COMMANDS)" | wc -l)" -eq 1

echo "[test-graphify-bin] graphify_price_hooks: fail-safe — no settings/hooks files at all"
absent_fixture="$tmpdir/price-absent"; mkdir -p "$absent_fixture"
out=$(bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$absent_fixture" 2>&1)
assert "absent: rc 0" grep -q '^RC=0$' <<<"$out"
assert "absent: settings reported absent" price_verdict "$out" 'absent \(nothing to price\)' ".claude/settings.json"
assert "absent: codex reported absent" price_verdict "$out" 'absent \(nothing to price\)' ".codex/hooks.json"

echo "[test-graphify-bin] graphify_price_hooks: fail-safe — unparseable settings.json is left byte-identical"
bad_fixture="$tmpdir/price-badjson"; mkdir -p "$bad_fixture/.claude"
printf '{ this is not json' > "$bad_fixture/.claude/settings.json"
bad_before="$(cat "$bad_fixture/.claude/settings.json")"
out=$(bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$bad_fixture" 2>&1)
bad_after="$(cat "$bad_fixture/.claude/settings.json")"
assert "unparseable: rc 0" grep -q '^RC=0$' <<<"$out"
assert "unparseable: reported UNPARSEABLE" price_verdict "$out" "UNPARSEABLE, left untouched" ".claude/settings.json"
assert "unparseable: file left byte-identical" test "$bad_before" = "$bad_after"

echo "[test-graphify-bin] graphify_price_hooks: dispatcher (executed, not sourced)"
disp_fixture="$tmpdir/price-dispatch"; mkdir -p "$disp_fixture"
disp_out=$(bash "$SCRIPT_DIR/graphify-bin.sh" price-hooks "$disp_fixture" 2>&1); disp_rc=$?
assert "dispatcher: rc 0" test "$disp_rc" -eq 0
assert "dispatcher: reaches graphify_price_hooks (reports absent)" grep -q "absent (nothing to price)" <<<"$disp_out"

bogus_out=$(bash "$SCRIPT_DIR/graphify-bin.sh" bogus-verb 2>&1); bogus_rc=$?
assert "dispatcher: bogus verb exits 2" test "$bogus_rc" -eq 2
assert "dispatcher: bogus verb prints usage" grep -qi '^Usage:' <<<"$bogus_out"
assert "dispatcher: usage mentions price-hooks" grep -q 'price-hooks' <<<"$bogus_out"

echo "[test-graphify-bin] graphify_price_hooks: consumer wiring regression guard"
assert "setup.sh calls graphify_price_hooks" grep -q 'graphify_price_hooks' "$repo_root/scripts/setup.sh"
assert "adopt.sh calls graphify_price_hooks" grep -q 'graphify_price_hooks' "$repo_root/scripts/adopt.sh"
assert "himmel-update.sh calls graphify_price_hooks" grep -q 'graphify_price_hooks' "$repo_root/scripts/himmel-update.sh"

echo "[test-graphify-bin] graphify_price_hooks: operator hints are copy-pasteable (CR finding 3)"
# shellcheck disable=SC2016
assert "graphify-bin.sh: no ' -- then ' copy-paste trap in any hint" \
  bash -c '! grep -q -- " -- then " "$1"' _ "$SCRIPT_DIR/graphify-bin.sh"
# shellcheck disable=SC2016
assert "graphify-bin.sh: still has 4 'Run by hand'/'run by hand' install hints" \
  test "$(grep -ic 'run by hand: \$recipe' "$SCRIPT_DIR/graphify-bin.sh")" = "4"
assert "graphify-bin.sh: each install hint is followed by its own re-price echo" \
  test "$(grep -c 'Then re-price the hooks: bash scripts/lib/graphify-bin.sh price-hooks' "$SCRIPT_DIR/graphify-bin.sh")" = "4"
# shellcheck disable=SC2016
assert "check-claude-md-budget.sh: no ' -- then ' copy-paste trap" \
  bash -c '! grep -q -- " -- then " "$1"' _ "$repo_root/scripts/ci/check-claude-md-budget.sh"

write_price_identity_fixture() {
  local dir="$1"
  mkdir -p "$dir/.claude" "$dir/.codex"
  cat > "$dir/.claude/settings.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Edit|Write",
        "hooks": [
          { "type": "command", "command": "echo — keep me" }
        ]
      },
      {
        "matcher": "Bash|Grep",
        "hooks": [
          { "type": "command", "command": "C:/Users/x/.local/bin/graphify.EXE hook-guard search" }
        ]
      },
      {
        "matcher": "Read|Glob",
        "hooks": [
          { "type": "command", "command": "C:/Users/x/.local/bin/graphify.EXE hook-guard read" }
        ]
      },
      {
        "matcher": ".*",
        "hooks": [
          { "type": "command", "command": ".claude/hooks/auto-arm-on-cap.sh" }
        ]
      }
    ]
  }
}
EOF
  cat > "$dir/.codex/hooks.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": ".codex/run-hook.sh --sandbox block-read-secrets.sh" }
        ]
      },
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "graphify.EXE hook-check" }
        ]
      }
    ]
  }
}
EOF
}

novm="$tmpdir/no-such-nvm-root"
nofnm="$tmpdir/no-such-fnm-root"
nonode_bin="$tmpdir/nonode-bin"
build_hermetic_bin "$nonode_bin" python3 python
node_scrubbed_path="$nonode_bin:$(scrub_path "$PATH" node)"
force_python_env=(PATH="$node_scrubbed_path" NVM_SYMLINK="" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_PROBE_DIRS="" RESOLVE_NODE_NVM_ROOT="$novm" FNM_DIR="$nofnm")

echo "[test-graphify-bin] graphify_price_hooks: POSITIVE CONTROL -- node is genuinely unresolvable under the forced-python env"
# shellcheck disable=SC2016
node_probe_out=$(env "${force_python_env[@]}" bash -c '. "'"$SCRIPT_DIR"'/resolve-node.sh"; if resolve_node >/dev/null 2>&1; then echo "NODE_RESOLVED=yes"; else echo "NODE_RESOLVED=no"; fi; command -v node >/dev/null 2>&1 && echo "NODE_ON_PATH=yes" || echo "NODE_ON_PATH=no"')
assert "positive control: resolve_node fails under the forced-python env" grep -q '^NODE_RESOLVED=no$' <<<"$node_probe_out"
assert "positive control: command -v node finds nothing under the forced-python env" grep -q '^NODE_ON_PATH=no$' <<<"$node_probe_out"

echo "[test-graphify-bin] graphify_price_hooks: node vs python engines are byte-identical, non-ASCII included (follow-up)"
id_node_fixture="$tmpdir/price-identity-node"
id_py_fixture="$tmpdir/price-identity-python"
write_price_identity_fixture "$id_node_fixture"
write_price_identity_fixture "$id_py_fixture"

id_node_out=$(bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$id_node_fixture" 2>&1)
assert "identity: node engine run rc 0" grep -q '^RC=0$' <<<"$id_node_out"
assert "identity: node engine reported repriced (settings)" price_verdict "$id_node_out" "repriced" ".claude/settings.json"
assert "identity: node engine reported repriced (codex)" price_verdict "$id_node_out" "repriced" ".codex/hooks.json"

# shellcheck disable=SC2016
id_py_out=$(env "${force_python_env[@]}" bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$id_py_fixture" 2>&1)
assert "identity: python engine run rc 0" grep -q '^RC=0$' <<<"$id_py_out"
# shellcheck disable=SC2016
assert "identity: python engine run did not fall through to the no-engine WARNING" bash -c '! grep -q "WARNING" <<<"$1"' _ "$id_py_out"
assert "identity: python engine reported repriced (settings)" price_verdict "$id_py_out" "repriced" ".claude/settings.json"
assert "identity: python engine reported repriced (codex)" price_verdict "$id_py_out" "repriced" ".codex/hooks.json"

assert "identity: settings.json byte-identical between node and python engines" cmp -s "$id_node_fixture/.claude/settings.json" "$id_py_fixture/.claude/settings.json"
assert "identity: hooks.json byte-identical between node and python engines" cmp -s "$id_node_fixture/.codex/hooks.json" "$id_py_fixture/.codex/hooks.json"
assert "identity: node engine kept the em-dash raw (unescaped)" grep -qF "—" "$id_node_fixture/.claude/settings.json"
assert "identity: python engine kept the em-dash raw too (TASK 1 regression guard: ensure_ascii=False)" grep -qF "—" "$id_py_fixture/.claude/settings.json"
# shellcheck disable=SC2016
assert "identity: python engine did NOT \\u-escape the em-dash" bash -c '! grep -qF "\u2014" "$1"' _ "$id_py_fixture/.claude/settings.json"

echo "[test-graphify-bin] graphify_price_hooks: forced-python-engine idempotence (follow-up)"
idem_py_fixture="$tmpdir/price-python-idempotence"
write_price_identity_fixture "$idem_py_fixture"

# shellcheck disable=SC2016
idem_first_out=$(env "${force_python_env[@]}" bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$idem_py_fixture" 2>&1)
assert "python idempotence: first run rc 0" grep -q '^RC=0$' <<<"$idem_first_out"
assert "python idempotence: first run reports repriced" price_verdict "$idem_first_out" "repriced" ".claude/settings.json"

cp "$idem_py_fixture/.claude/settings.json" "$tmpdir/idem-py-settings-mid.json"
cp "$idem_py_fixture/.codex/hooks.json" "$tmpdir/idem-py-codex-mid.json"

# shellcheck disable=SC2016
idem_second_out=$(env "${force_python_env[@]}" bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$idem_py_fixture" 2>&1)
assert "python idempotence: second run rc 0" grep -q '^RC=0$' <<<"$idem_second_out"
assert "python idempotence: second run reports already priced" price_verdict "$idem_second_out" "already priced" ".claude/settings.json"
assert "python idempotence: settings.json byte-identical after the second run" cmp -s "$tmpdir/idem-py-settings-mid.json" "$idem_py_fixture/.claude/settings.json"
assert "python idempotence: hooks.json byte-identical after the second run" cmp -s "$tmpdir/idem-py-codex-mid.json" "$idem_py_fixture/.codex/hooks.json"

echo "[test-graphify-bin] graphify_price_hooks: HOOK-level filtering under the forced-python engine (CR finding 1)"
mixed_py_fixture="$tmpdir/price-mixed-hooks-python"
write_mixed_hook_fixture "$mixed_py_fixture"
# shellcheck disable=SC2016
mixed_py_out=$(env "${force_python_env[@]}" bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$mixed_py_fixture" 2>&1)
assert "mixed (python): rc 0" grep -q '^RC=0$' <<<"$mixed_py_out"
check_mixed_py="$(node "$price_checker" "$mixed_py_fixture")"
assert "mixed (python): total is priced(1) + surviving-mixed(1) + unrelated(1) = 3" test "$(price_field "$check_mixed_py" CLAUDE_TOTAL)" = "3"
# shellcheck disable=SC2016
assert "mixed (python): the Read|Glob pure-guard entry was removed entirely" \
  bash -c '! grep -q "Read|Glob" <<<"$1"' _ "$(price_field "$check_mixed_py" CLAUDE_ALL_MATCHERS)"
assert "mixed (python): the unrelated hook survived" grep -qF "my-other-hook.sh" <<<"$(price_field "$check_mixed_py" CLAUDE_ALL_HOOK_COMMANDS)"
assert "mixed (python): output is byte-identical to the node engine's" cmp -s "$mixed_fixture/.claude/settings.json" "$mixed_py_fixture/.claude/settings.json"

echo "[test-graphify-bin] graphify_price_hooks: neither engine resolvable -> loud WARNING, rc 0, files untouched (follow-up)"
no_engine_fixture="$tmpdir/price-no-engine"
write_price_identity_fixture "$no_engine_fixture"
cp "$no_engine_fixture/.claude/settings.json" "$tmpdir/no-engine-settings-before.json"
cp "$no_engine_fixture/.codex/hooks.json" "$tmpdir/no-engine-codex-before.json"

noengine_bin="$tmpdir/noengine-bin"
build_hermetic_bin "$noengine_bin"
no_engine_path="$noengine_bin:$(scrub_path "$PATH" node python3 python)"
no_engine_out=$(PATH="$no_engine_path" NVM_SYMLINK="" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_PROBE_DIRS="" RESOLVE_NODE_NVM_ROOT="$novm" FNM_DIR="$nofnm" bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$no_engine_fixture" 2>&1)
assert "no engine: rc 0" grep -q '^RC=0$' <<<"$no_engine_out"
assert "no engine: emits a loud WARNING" grep -q 'WARNING' <<<"$no_engine_out"
# shellcheck disable=SC2016
assert "no engine: does NOT downgrade to the old soft NOTE" bash -c '! grep -q "NOTE:" <<<"$1"' _ "$no_engine_out"
assert "no engine: message names price-hooks" grep -q 'price-hooks' <<<"$no_engine_out"
assert "no engine: settings.json left byte-identical" cmp -s "$tmpdir/no-engine-settings-before.json" "$no_engine_fixture/.claude/settings.json"
assert "no engine: hooks.json left byte-identical" cmp -s "$tmpdir/no-engine-codex-before.json" "$no_engine_fixture/.codex/hooks.json"

echo "[test-graphify-bin] graphify_price_hooks: Finding B — a hook whose OTHER fields mention graphify/hook-guard, but whose command does not, must SURVIVE (follow-up)"
write_unrelated_fields_fixture() {
  local dir="$1"
  mkdir -p "$dir/.claude"
  cat > "$dir/.claude/settings.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "bash scripts/hooks/unrelated-safety-net.sh",
            "description": "graphify hook-guard style safety net, but NOT graphify itself"
          }
        ]
      }
    ]
  }
}
EOF
}

unrelated_fixture="$tmpdir/price-unrelated-fields"
write_unrelated_fields_fixture "$unrelated_fixture"
out=$(bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$unrelated_fixture" 2>&1)
assert "unrelated fields: rc 0" grep -q '^RC=0$' <<<"$out"
assert "unrelated fields: settings reported repriced (the priced entry gets appended)" price_verdict "$out" "repriced" ".claude/settings.json"
assert "unrelated fields: the unrelated hook's command survives verbatim" grep -qF "unrelated-safety-net.sh" "$unrelated_fixture/.claude/settings.json"
assert "unrelated fields: the unrelated hook's own entry+description survive untouched" grep -qF "graphify hook-guard style safety net" "$unrelated_fixture/.claude/settings.json"
check_unrelated="$(node "$price_checker" "$unrelated_fixture")"
assert "unrelated fields: total is unrelated(1) + priced(1) = 2" test "$(price_field "$check_unrelated" CLAUDE_TOTAL)" = "2"

unrelated_py_fixture="$tmpdir/price-unrelated-fields-python"
write_unrelated_fields_fixture "$unrelated_py_fixture"
# shellcheck disable=SC2016
unrelated_py_out=$(env "${force_python_env[@]}" bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$unrelated_py_fixture" 2>&1)
assert "unrelated fields (python): rc 0" grep -q '^RC=0$' <<<"$unrelated_py_out"
assert "unrelated fields (python): settings reported repriced" price_verdict "$unrelated_py_out" "repriced" ".claude/settings.json"
assert "unrelated fields (python): the unrelated hook's command survives verbatim" grep -qF "unrelated-safety-net.sh" "$unrelated_py_fixture/.claude/settings.json"
assert "unrelated fields (python): output is byte-identical to the node engine's" cmp -s "$unrelated_fixture/.claude/settings.json" "$unrelated_py_fixture/.claude/settings.json"

echo "[test-graphify-bin] graphify_price_hooks: Finding B regression guard — command-field matching still detects all three positive shapes plus survives the freshness advisory (follow-up)"
write_guard_shapes_fixture() {
  local dir="$1"
  mkdir -p "$dir/.claude"
  cat > "$dir/.claude/settings.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "SessionStart",
        "hooks": [
          { "type": "command", "command": ".claude/hooks/graphify-freshness-advisory.sh" }
        ]
      },
      {
        "matcher": "Bash|Grep",
        "hooks": [
          { "type": "command", "command": "C:/Users/x/.local/bin/graphify.EXE hook-guard search" }
        ]
      },
      {
        "matcher": "Read",
        "hooks": [
          { "type": "command", "command": "\"C:/Users/x/.local/bin/graphify.EXE\" hook-guard read" }
        ]
      },
      {
        "matcher": "Glob",
        "hooks": [
          { "type": "command", "command": "graphify hook-guard read" }
        ]
      }
    ]
  }
}
EOF
}

shapes_fixture="$tmpdir/price-guard-shapes"
write_guard_shapes_fixture "$shapes_fixture"
shapes_out=$(bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$shapes_fixture" 2>&1)
assert "shapes: rc 0" grep -q '^RC=0$' <<<"$shapes_out"
assert "shapes: settings reported repriced" price_verdict "$shapes_out" "repriced" ".claude/settings.json"
check_shapes="$(node "$price_checker" "$shapes_fixture")"
assert "shapes: graphify-freshness-advisory.sh survives" test "$(price_field "$check_shapes" CLAUDE_HAS_FRESHNESS_ADVISORY)" = "true"
assert "shapes: absolute-path, quoted and bare exe all detected -> collapsed into ONE priced entry" test "$(price_field "$check_shapes" CLAUDE_GUARD_COUNT)" = "1"
assert "shapes: total is freshness(1) + priced(1) = 2" test "$(price_field "$check_shapes" CLAUDE_TOTAL)" = "2"

shapes_py_fixture="$tmpdir/price-guard-shapes-python"
write_guard_shapes_fixture "$shapes_py_fixture"
# shellcheck disable=SC2016
shapes_py_out=$(env "${force_python_env[@]}" bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$shapes_py_fixture" 2>&1)
assert "shapes (python): rc 0" grep -q '^RC=0$' <<<"$shapes_py_out"
assert "shapes (python): settings reported repriced" price_verdict "$shapes_py_out" "repriced" ".claude/settings.json"
assert "shapes (python): output is byte-identical to the node engine's" cmp -s "$shapes_fixture/.claude/settings.json" "$shapes_py_fixture/.claude/settings.json"

echo "[test-graphify-bin] graphify_price_hooks: Finding 1 -- anchored guard matcher, all 23 shapes, both engines (CR round 3, third and final narrowing)"
run_finding1_case() {
  local slug="$1" hook_json="$2" expect="$3" engine="${4:-}"
  local dir="$tmpdir/f1-$slug"
  mkdir -p "$dir/.claude"
  cat > "$dir/.claude/settings.json" <<EOF
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Finding1Case",
        "hooks": [ $hook_json ]
      }
    ]
  }
}
EOF
  local out
  if [ -n "$engine" ]; then
    # shellcheck disable=SC2016
    out=$(env "${force_python_env[@]}" bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$dir" 2>&1)
  else
    out=$(bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$dir" 2>&1)
  fi
  assert "finding1 $slug: rc 0" grep -q '^RC=0$' <<<"$out"
  local check; check="$(node "$price_checker" "$dir")"
  if [ "$expect" = "guard" ]; then
    assert "finding1 $slug: recognized as a guard -- lone entry collapsed into just the priced one" \
      test "$(price_field "$check" CLAUDE_TOTAL)" = "1"
    assert "finding1 $slug: the survivor is exactly the standard priced entry" \
      test "$(price_field "$check" CLAUDE_GUARD_COMMAND)" = "$expected_priced_command"
  else
    assert "finding1 $slug: NOT recognized as a guard -- original entry survives alongside the appended priced entry" \
      test "$(price_field "$check" CLAUDE_TOTAL)" = "2"
  fi
}

run_finding1_case pos1-bare '{ "type": "command", "command": "graphify hook-guard search" }' guard
run_finding1_case pos2-abspath '{ "type": "command", "command": "C:/Users/x/.local/bin/graphify.EXE hook-guard search" }' guard
run_finding1_case pos3-quoted '{ "type": "command", "command": "\"C:/Program Files/x/graphify.exe\" hook-guard read" }' guard
run_finding1_case pos4-hookcheck '{ "type": "command", "command": "graphify.EXE hook-check" }' guard
run_finding1_case pos5-ourown '{ "type": "command", "command": "command -v graphify >/dev/null 2>&1 && exec graphify hook-guard search; exit 0" }' guard
run_finding1_case neg1-advisory '{ "type": "command", "command": "bash scripts/hooks/graphify-freshness-advisory.sh" }' survive
run_finding1_case neg2-shim '{ "type": "command", "command": "bash scripts/hooks/my-graphify-hook-guard-shim.sh" }' survive
run_finding1_case neg3-nocommand '{ "type": "command" }' survive
run_finding1_case neg4-wrapper '{ "type": "command", "command": "graphify hook-guard-wrapper search" }' survive
run_finding1_case neg5-checkfoo '{ "type": "command", "command": "graphify hook-check-foo" }' survive
run_finding1_case pos6-eos '{ "type": "command", "command": "graphify hook-guard" }' guard
run_finding1_case neg6-nonascii '{ "type": "command", "command": "graphify hook-guard\u00e9" }' survive
run_finding1_case pos8-trailing-nl '{ "type": "command", "command": "graphify hook-guard\n" }' guard
run_finding1_case neg7-bom '{ "type": "command", "command": "graphify hook-guard\ufeff" }' survive
run_finding1_case neg8-lead-bom '{ "type": "command", "command": "\ufeffgraphify hook-guard search" }' survive
run_finding1_case neg9-lead-nel '{ "type": "command", "command": "\u0085graphify hook-guard search" }' survive
run_finding1_case neg10-lead-fs '{ "type": "command", "command": "\u001cgraphify hook-guard search" }' survive
run_finding1_case neg11-mid-bom '{ "type": "command", "command": "graphify\ufeffhook-guard search" }' survive
run_finding1_case neg12-mid-nel '{ "type": "command", "command": "graphify\u0085hook-guard search" }' survive
run_finding1_case neg13-mid-fs '{ "type": "command", "command": "graphify\u001chook-guard search" }' survive
run_finding1_case neg14-lead-cr '{ "type": "command", "command": "\rgraphify hook-guard search" }' survive
run_finding1_case neg15-mid-cr '{ "type": "command", "command": "graphify\rhook-guard search" }' survive
run_finding1_case neg16-trail-cr '{ "type": "command", "command": "graphify hook-guard\r-wrapper" }' survive

echo "[test-graphify-bin] graphify_price_hooks: Finding 1 -- same 23 shapes under the forced-python engine"
run_finding1_case py-pos1-bare '{ "type": "command", "command": "graphify hook-guard search" }' guard python
run_finding1_case py-pos2-abspath '{ "type": "command", "command": "C:/Users/x/.local/bin/graphify.EXE hook-guard search" }' guard python
run_finding1_case py-pos3-quoted '{ "type": "command", "command": "\"C:/Program Files/x/graphify.exe\" hook-guard read" }' guard python
run_finding1_case py-pos4-hookcheck '{ "type": "command", "command": "graphify.EXE hook-check" }' guard python
run_finding1_case py-pos5-ourown '{ "type": "command", "command": "command -v graphify >/dev/null 2>&1 && exec graphify hook-guard search; exit 0" }' guard python
run_finding1_case py-neg1-advisory '{ "type": "command", "command": "bash scripts/hooks/graphify-freshness-advisory.sh" }' survive python
run_finding1_case py-neg2-shim '{ "type": "command", "command": "bash scripts/hooks/my-graphify-hook-guard-shim.sh" }' survive python
run_finding1_case py-neg3-nocommand '{ "type": "command" }' survive python
run_finding1_case py-neg4-wrapper '{ "type": "command", "command": "graphify hook-guard-wrapper search" }' survive python
run_finding1_case py-neg5-checkfoo '{ "type": "command", "command": "graphify hook-check-foo" }' survive python
run_finding1_case py-pos6-eos '{ "type": "command", "command": "graphify hook-guard" }' guard python
run_finding1_case py-neg6-nonascii '{ "type": "command", "command": "graphify hook-guard\u00e9" }' survive python
run_finding1_case py-pos8-trailing-nl '{ "type": "command", "command": "graphify hook-guard\n" }' guard python
run_finding1_case py-neg7-bom '{ "type": "command", "command": "graphify hook-guard\ufeff" }' survive python
run_finding1_case py-neg8-lead-bom '{ "type": "command", "command": "\ufeffgraphify hook-guard search" }' survive python
run_finding1_case py-neg9-lead-nel '{ "type": "command", "command": "\u0085graphify hook-guard search" }' survive python
run_finding1_case py-neg10-lead-fs '{ "type": "command", "command": "\u001cgraphify hook-guard search" }' survive python
run_finding1_case py-neg11-mid-bom '{ "type": "command", "command": "graphify\ufeffhook-guard search" }' survive python
run_finding1_case py-neg12-mid-nel '{ "type": "command", "command": "graphify\u0085hook-guard search" }' survive python
run_finding1_case py-neg13-mid-fs '{ "type": "command", "command": "graphify\u001chook-guard search" }' survive python
run_finding1_case py-neg14-lead-cr '{ "type": "command", "command": "\rgraphify hook-guard search" }' survive python
run_finding1_case py-neg15-mid-cr '{ "type": "command", "command": "graphify\rhook-guard search" }' survive python
run_finding1_case py-neg16-trail-cr '{ "type": "command", "command": "graphify hook-guard\r-wrapper" }' survive python

echo "[test-graphify-bin] graphify_price_hooks: Finding 2 -- atomic write follows a symlinked settings.json (CR round 3)"
f2_probe_dir="$tmpdir/f2-symlink-probe"; mkdir -p "$f2_probe_dir"
if ln -s "$f2_probe_dir" "$f2_probe_dir/probe-link" 2>/dev/null && [ -L "$f2_probe_dir/probe-link" ]; then
  rm -f "$f2_probe_dir/probe-link"

  run_finding2_case() {
    local slug="$1" engine="${2:-}"
    local dir="$tmpdir/f2-$slug"
    mkdir -p "$dir/.claude" "$dir/f2-real-$slug"
    local real="$dir/f2-real-$slug/settings.json"
    cat > "$real" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": ".*",
        "hooks": [
          { "type": "command", "command": ".claude/hooks/auto-arm-on-cap.sh" }
        ]
      }
    ]
  }
}
EOF
    ln -s "$real" "$dir/.claude/settings.json"
    local out
    if [ -n "$engine" ]; then
      # shellcheck disable=SC2016
      out=$(env "${force_python_env[@]}" bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$dir" 2>&1)
    else
      out=$(bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$dir" 2>&1)
    fi
    assert "symlink ($slug): rc 0" grep -q '^RC=0$' <<<"$out"
    assert "symlink ($slug): settings.json is STILL a symlink after repricing" test -L "$dir/.claude/settings.json"
    # shellcheck disable=SC2016
    assert "symlink ($slug): the link target still resolves to the real file" \
      bash -c 'test "$(readlink "$1")" = "$2"' _ "$dir/.claude/settings.json" "$real"
    assert "symlink ($slug): the REAL file (link target) now carries the priced entry" \
      grep -qF "$expected_priced_command" "$real"
  }

  run_finding2_case node
  run_finding2_case python python
else
  echo "[test-graphify-bin] SKIP: Finding 2 symlink test needs real symlink support (\`ln -s\` creating an ACTUAL symlink, verified via [ -L ]) -- not available on this box (Windows without Developer Mode/admin, most likely)."
fi

echo "[test-graphify-bin] graphify_price_hooks: Finding 3 -- repricing preserves an existing 0600 mode (CR round 3)"
case "$(uname -s 2>/dev/null || echo)" in
  Linux*|Darwin*) _mode_platform_ok=1 ;;
  *) _mode_platform_ok=0 ;;
esac

if [ "$_mode_platform_ok" = 1 ]; then
  run_finding3_case() {
    local slug="$1" engine="${2:-}"
    local dir="$tmpdir/f3-$slug"; mkdir -p "$dir/.claude"
    cat > "$dir/.claude/settings.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": ".*",
        "hooks": [
          { "type": "command", "command": ".claude/hooks/auto-arm-on-cap.sh" }
        ]
      }
    ]
  }
}
EOF
    chmod 0600 "$dir/.claude/settings.json"
    local out
    if [ -n "$engine" ]; then
      # shellcheck disable=SC2016
      out=$(env "${force_python_env[@]}" bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$dir" 2>&1)
    else
      out=$(bash -c '. "'"$SCRIPT_DIR"'/graphify-bin.sh"; graphify_price_hooks "$1"; echo "RC=$?"' _ "$dir" 2>&1)
    fi
    assert "mode ($slug): rc 0" grep -q '^RC=0$' <<<"$out"
    assert "mode ($slug): settings reported repriced" price_verdict "$out" "repriced" ".claude/settings.json"
    assert "mode ($slug): mode is still 0600 after repricing" \
      test "$(stat -c '%a' "$dir/.claude/settings.json" 2>/dev/null || stat -f '%Lp' "$dir/.claude/settings.json")" = "600"  # gnu-ok: GNU stat -c is paired with the BSD stat -f fallback on this same line
  }

  run_finding3_case node
  run_finding3_case python python
else
  echo "[test-graphify-bin] SKIP: Finding 3 mode-preservation test is POSIX-only (uname reports neither Linux nor Darwin) -- moot on Windows, which has no POSIX permission bits here."
fi

unreg="$tmpdir/unreg"; mkdir -p "$unreg"
cat > "$unreg/claude" <<'STUB'
#!/usr/bin/env bash
[ "$*" = "mcp remove -s user graphify" ] || { echo "stub: unexpected args: $*" >&2; exit 64; }
echo "$STUB_OUT"
exit "$STUB_RC"
STUB
chmod +x "$unreg/claude"
unregister() {
  STUB_RC="$1" STUB_OUT="$2" PATH="$unreg:$PATH" bash "$SCRIPT_DIR/graphify-bin.sh" graphify_unregister_mcp user >/dev/null 2>&1
}
assert "unregister: a removal succeeds" unregister 0 removed
assert "unregister: an absent server succeeds" unregister 1 "No user-scoped MCP server found with name: graphify"
unregister_fails() { ! unregister 1 "permission denied"; }
assert "unregister: another failure is reported" unregister_fails
unregister_config_fails() { ! unregister 1 "config file not found"; }
assert "unregister: an unrelated not-found is a failure" unregister_config_fails

echo
echo "[test-graphify-bin] pass=$pass fail=$fail"
test "$fail" -eq 0
