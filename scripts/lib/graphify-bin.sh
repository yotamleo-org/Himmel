# shellcheck shell=bash
# scripts/lib/graphify-bin.sh
#
# Resolver for the graphify CLI. graphify is a knowledge-graph tool distributed
# via PyPI as `graphifyy` (binary name `graphify`, upstream Graphify-Labs/graphify,
# Apache-2.0 as of v0.9.25 -- MIT through v0.9.24; upstream keeps the historical MIT
# text in LICENSE-MIT for pre-relicense contributions and references it from NOTICE).
# himmel neither vendors nor redistributes graphify -- `uv tool install` fetches it
# from PyPI onto the operator's own machine -- so the relicense carries no bundled-
# notice obligation here; it is a pin-review fact, not a compliance gate.
# This resolver installs it from the himmel fork (yotamleo-org/graphify) via
# `uv tool install --with 'mcp>=1.30.0,<3' 'graphifyy[ollama] @ git+https://github.com/yotamleo-org/graphify@<sha>'`.
# uv tool installs are already
# self-isolating (their own venv + a shim in uv's tool bin dir), so — unlike
# scripts/lib/qmd-bin.sh's bun-global junction — there is no separate PATH-provider
# step here: the shim lands in uv's tool bin dir, which setup.sh/adopt.sh already
# put on PATH for uv/pre-commit/jira.
#
# Fork: the fork carries one delta over upstream, `graphify query|explain
# --rationale` (upstream PR #4576), which worker-graph.sh passes. Each fork build stamps its
# version `<upstream base>+himmel.N` in pyproject.toml, a PEP 440 local version that sorts
# above the same base, so the installed-vs-pinned compares below see a fork build as newer
# than the upstream release it is cut from. A pin bump is a change to _graphify_fork_ref()
# and _graphify_version() here + the `fork` block in scripts/upstreams.json. Once upstream
# ships --rationale, drop the fork and return to a PyPI `==` pin (the GRAPHIFY_VERSION path).
#
# Foreign-install safety (operator requirement, 2026-07-11): before installing,
# detect whether graphify is ALREADY present — either as a `uv tool list` entry for
# graphifyy, or as any `graphify` resolved on PATH by another means (pip, pipx,
# homebrew, manual build, ...). An existing install is ADOPTED as-is and never
# reinstalled, shadowed, or duplicated. graphify_source() reports which case applies
# (see below) so callers can log provenance. Install-if-missing only.
#
# graphify_install() is idempotent: it re-checks graphify_source() first and skips
# cleanly whenever ANY install is already present (himmel-pin or foreign) — it only
# ever installs into a genuinely empty slot. Adopted installs must also RESOLVE
# (CR-r2): uv metadata with no working binary (stale receipt, missing shim, uv tool
# bin dir off PATH) WARNs with the remediation and returns nonzero — never a silent
# success, and never an auto-reinstall over existing uv metadata (that could clobber
# a foreign install's state).
#
# The pin is overridable for testing / a private index (mirrors the QMD_* overrides):
# GRAPHIFY_FORK_REF swaps the fork commit; GRAPHIFY_VERSION installs that PyPI
# version instead (`graphifyy[ollama]==<version>`, no git source).

# Version config -- overridable per call (env var set before sourcing/calling).
#
# PIN: the install ref is a fork COMMIT SHA, which is immutable, so a new machine
# gets reproducible content. _graphify_version is the version string that build
# reports (`uv tool list`, importlib.metadata); installed-vs-pinned compares use it.
# A pin bump is a reviewed change to the two lines below, paired with the `fork`
# block in scripts/upstreams.json so the nightly fork-drift guard stays truthful.
_graphify_version() { printf '%s\n' "${GRAPHIFY_VERSION:-0.9.127+himmel.1}"; }
_graphify_fork_ref() { printf '%s\n' "${GRAPHIFY_FORK_REF:-cc8c2b66926757fc25997b9a78dcd3cbd9809533}"; }
_graphify_pypi_name() { printf '%s\n' "graphifyy"; }
# `graphifyy[ollama] @ git+https://github.com/yotamleo-org/graphify@<sha>`. With
_graphify_spec() {
  if [ -n "${GRAPHIFY_VERSION:-}" ]; then
    printf '%s%s==%s\n' "$(_graphify_pypi_name)" "$1" "$GRAPHIFY_VERSION"
  else
    printf '%s%s @ git+https://github.com/yotamleo-org/graphify@%s\n' "$(_graphify_pypi_name)" "$1" "$(_graphify_fork_ref)"  # env-literal-ok: the carried graphify fork
  fi
}
_graphify_pinned_source() { _graphify_spec '[ollama]'; }
_graphify_mcp_req() { printf '%s\n' 'mcp>=1.30.0,<3'; }
_graphify_bin_name() { printf '%s\n' "graphify"; }

graphify_install_hint() {
  printf '%s\n' "uv tool install --with '$(_graphify_mcp_req)' '$(_graphify_pinned_source)'"
}

has_graphify() {
  command -v "$(_graphify_bin_name)" >/dev/null 2>&1
}

_graphify_uv_tool_dir() {
  local d
  if command -v uv >/dev/null 2>&1; then
    d="$(uv tool dir 2>/dev/null)" && [ -n "$d" ] && { printf '%s\n' "$d"; return 0; }
  fi
  printf '%s\n' "$HOME/.local/share/uv/tools"
}

_graphify_uv_has_package() {
  command -v uv >/dev/null 2>&1 || return 1
  uv tool list 2>/dev/null | grep -qE "^$(_graphify_pypi_name)([[:space:]]|\$)"
}

_graphify_installed_version() {
  command -v uv >/dev/null 2>&1 || return 0
  uv tool list 2>/dev/null \
    | grep -E "^$(_graphify_pypi_name)[[:space:]]" \
    | head -1 \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+[0-9A-Za-z.+-]*' | head -1
}

graphify_source() {
  local installed
  if _graphify_uv_has_package; then
    installed="$(_graphify_installed_version)"
    if [ -n "$installed" ] && [ "$installed" = "$(_graphify_version)" ]; then
      printf '%s\n' "himmel-pin"
    else
      printf '%s\n' "foreign"
    fi
    return 0
  fi
  if has_graphify; then
    printf '%s\n' "foreign"
    return 0
  fi
  printf '%s\n' ""
  return 1
}

graphify_install() {
  local src

  src="$(graphify_source)" || true
  case "$src" in
    himmel-pin|foreign)
      if has_graphify; then
        if [ "$src" = "himmel-pin" ]; then
          echo "  graphify already installed (source=himmel-pin) -- skipping install."
        else
          echo "  graphify already installed (source=foreign) -- adopting the existing install, not installing over it."
        fi
        case "$(_graphify_mcp_import_ok; echo $?)" in
          1)
            echo "  WARNING: the adopted graphify install cannot import the 'mcp' package -- graphify-mcp will crash at startup." >&2
            echo "  Fix with: $(graphify_install_hint) (add --force to replace the existing install)" >&2
            ;;
          2)
            echo "  NOTE: could not validate the adopted install's mcp import (unrecognized install layout) -- if graphify-mcp crashes at startup, reinstall: $(graphify_install_hint)"
            ;;
        esac
        return 0
      fi
      echo "  WARNING: graphify install metadata found (source=$src) but '$(_graphify_bin_name)' is not resolvable on PATH." >&2
      echo "  uv drops its shims in the uv tool bin dir -- check it is on PATH (uv tool update-shell)." >&2
      echo "  Not reinstalling over the existing uv install -- fix PATH, or reinstall manually: $(graphify_install_hint)" >&2
      return 1
      ;;
  esac

  echo "Installing graphify ($(_graphify_pinned_source))..."
  if ! command -v uv >/dev/null 2>&1; then
    echo "  uv not found -- cannot install graphify." >&2
    return 1
  fi
  if ! uv tool install --with "$(_graphify_mcp_req)" "$(_graphify_pinned_source)"; then
    echo "  ERROR: graphify install failed." >&2
    return 1
  fi

  if has_graphify; then
    case "$(_graphify_mcp_import_ok; echo $?)" in
      1)
        echo "  WARNING: graphify installed but its MCP entrypoint cannot import the 'mcp' package." >&2
        echo "  graphify-mcp will crash at startup -- reinstall manually: $(graphify_install_hint)" >&2
        return 1
        ;;
      2)
        echo "  NOTE: could not validate the mcp import (unrecognized install layout) -- if graphify-mcp crashes at startup, reinstall: $(graphify_install_hint)"
        ;;
    esac
    echo "  graphify installed and verified (source=himmel-pin)."
    return 0
  fi
  echo "  WARNING: graphify installed but '$(_graphify_bin_name)' is still not resolvable on PATH." >&2
  echo "  uv drops its shims in the uv tool bin dir -- check it is on PATH (uv tool update-shell)." >&2
  return 1
}

_graphify_mcp_import_ok() {
  local py="" mcp_bin shebang tool_venv
  mcp_bin="$(command -v graphify-mcp 2>/dev/null)"
  if [ -n "$mcp_bin" ] && [ -f "$mcp_bin" ]; then
    shebang="$(head -1 "$mcp_bin" 2>/dev/null)"
    case "$shebang" in
      '#!'*python*)
        py="${shebang#\#!}"
        case "$py" in
          */env\ *) py="$(command -v "${py##* }" 2>/dev/null)" ;;
          *)        py="${py%% *}" ;;
        esac
        [ -n "$py" ] && [ -f "$py" ] || py=""
        ;;
    esac
  fi
  if [ -z "$py" ]; then
    tool_venv="$(_graphify_uv_tool_dir)/$(_graphify_pypi_name)"
    [ -f "$tool_venv/bin/python" ] && py="$tool_venv/bin/python"
  fi
  [ -n "$py" ] || return 2
  "$py" -I -c 'import mcp' >/dev/null 2>&1 || return 1
  return 0
}

_graphify_mcp_entrypoint() {
  local bin_dir
  bin_dir="$(uv tool dir --bin 2>/dev/null || true)"
  if [ -n "$bin_dir" ] && [ -f "$bin_dir/graphify-mcp" ]; then
    printf '%s\n' "$bin_dir/graphify-mcp"
  else
    command -v graphify-mcp 2>/dev/null || true
  fi
}

graphify_register_mcp_on_demand() {
  local file="${HIMMEL_MCP_ONDEMAND_FILE:-$HOME/.config/himmel/mcp-on-demand.json}" mcp_arg
  mcp_arg="$(_graphify_mcp_entrypoint)"
  if [ -z "$mcp_arg" ]; then
    echo "  graphify MCP: 'graphify-mcp' entrypoint not found -- skipping on-demand registration (check the uv tool bin dir)." >&2
    return 0
  fi
  if ! command -v node >/dev/null 2>&1; then
    echo "  graphify MCP: node not found -- skipping on-demand registration." >&2
    return 0
  fi
  if node -e '
    const fs = require("fs"), path = require("path");
    const [file, cmd] = process.argv.slice(1);
    let doc = { mcpServers: {} };
    if (fs.existsSync(file)) doc = JSON.parse(fs.readFileSync(file, "utf8"));
    const servers = doc.mcpServers || {};
    doc.mcpServers = { ...servers, graphify: { args: [], env: {}, ...servers.graphify, type: "stdio", command: cmd } };
    fs.mkdirSync(path.dirname(file), { recursive: true });
    const tmp = file + "." + process.pid + ".tmp";
    fs.writeFileSync(tmp, JSON.stringify(doc, null, 2) + "\n", { mode: 0o600 });
    fs.chmodSync(tmp, 0o600);
    fs.renameSync(tmp, file);
  ' "$file" "$mcp_arg"; then
    echo "  graphify MCP: registered on demand ($file) -- launch with the graph profile (.claude/mcp-profiles/README.md); the graphify CLI is the default path."
  else
    echo "  WARNING: graphify on-demand registration failed -- CLI works; see $file" >&2
  fi
}

graphify_register_mcp() {
  local scope="${1:-user}" mcp_arg="" hint
  if [ "$scope" = "project" ]; then
    hint="claude mcp add -s $scope graphify -- graphify-mcp"
  else
    hint="claude mcp add -s $scope graphify -- \"\$(uv tool dir --bin)/graphify-mcp\""
  fi
  if ! command -v claude >/dev/null 2>&1; then
    echo "  graphify MCP: 'claude' CLI not found -- skipping registration (CLI still installed)." >&2
    echo "  Register later: $hint" >&2
    return 0
  fi
  if [ "$scope" = "project" ]; then
    mcp_arg="graphify-mcp"
  else
    mcp_arg="$(_graphify_mcp_entrypoint)"
    if [ -z "$mcp_arg" ]; then
      echo "  graphify MCP: 'graphify-mcp' entrypoint not found -- skipping (check the uv tool bin dir)." >&2
      echo "  Register later: $hint" >&2
      return 0
    fi
  fi
  local add_out add_rc
  if add_out="$(claude mcp add -s "$scope" graphify -- "$mcp_arg" 2>&1)"; then
    add_rc=0
  else
    add_rc=$?
  fi
  if [ "$add_rc" -eq 0 ]; then
    echo "  graphify MCP: registered (scope=$scope, $mcp_arg) -- mcp__graphify__* tools available."
  elif printf '%s' "$add_out" | grep -qi "already exists"; then
    echo "  graphify MCP: already registered at $scope scope -- skipping."
  else
    echo "  WARNING: graphify MCP registration failed -- CLI works; register manually:" >&2
    echo "  $hint" >&2
  fi
}

_graphify_installed_extras() {
  local receipt
  receipt="$(_graphify_uv_tool_dir)/$(_graphify_pypi_name)/uv-receipt.toml"
  [ -f "$receipt" ] || { printf ''; return 0; }
  command -v python3 >/dev/null 2>&1 || { printf ''; return 0; }
  python3 - "$receipt" <<'PY' 2>/dev/null || printf ''
import re, sys
try:
    txt = open(sys.argv[1]).read()
except Exception:
    raise SystemExit(0)
# graphifyy's requirement entry, then its extras list (if any).
m = re.search(r'name\s*=\s*"graphifyy"[^}]*?extras\s*=\s*\[([^\]]*)\]', txt, re.S)
if not m:
    raise SystemExit(0)
items = [x for x in re.findall(r'"([^"]+)"', m.group(1)) if x != "kimi"]
if items:
    sys.stdout.write("[" + ",".join(items) + "]")
PY
}

_graphify_version_lt() {
  [ -n "$1" ] && [ -n "$2" ] || return 1
  command -v python3 >/dev/null 2>&1 || return 1
  python3 - "$1" "$2" <<'PY' 2>/dev/null
import re, sys
def key(v):
    v = v.strip().lstrip('vV')
    parts = (re.split(r'[.\-+]', v) + ['0', '0', '0'])[:3]
    out = []
    for p in parts:
        m = re.match(r'\d+', p)
        out.append(int(m.group()) if m else 0)
    # A fork build X.Y.Z+himmel.N sorts above the upstream X.Y.Z it is cut from.
    m = re.search(r'\+himmel\.(\d+)', v)
    out.append(int(m.group(1)) if m else 0)
    return tuple(out)
sys.exit(0 if key(sys.argv[1]) < key(sys.argv[2]) else 1)
PY
}

_graphify_pat_from_path() {
  local s="$1" out="" ch i=0 n=${#1}
  while [ "$i" -lt "$n" ]; do
    ch="${s:$i:1}"
    case "$ch" in
      /|\\)                                            out="${out}[/\\\\]" ;;
      .|"["|"]"|"^"|"$"|"*"|+|"?"|"("|")"|"{"|"}"|"|") out="${out}\\${ch}" ;;
      *)                                               out="${out}${ch}" ;;
    esac
    i=$((i + 1))
  done
  printf '%s\n' "$out"
}

_graphify_mcp_holder_pats() {
  local tool_name pat_root
  tool_name="$(_graphify_pypi_name)"
  pat_root="$(_graphify_pat_from_path "$(_graphify_uv_tool_dir)/${tool_name}")"
  printf 'graphify-mcp\n%s\n' "${pat_root}|uv[/\\\\]tools[/\\\\]${tool_name}"
}

_graphify_mcp_real_holders() {
  local root="${GRAPHIFY_PROC_ROOT:-/proc}" pat_entry pat_dir re_dir
  local anc=" $$ ${PPID:-} " p pp pid exe a0 a1 a n hit
  { read -r pat_entry; read -r pat_dir; } <<EOF
$(_graphify_mcp_holder_pats)
EOF
  re_dir="^(${pat_dir%|*}|[^ ]*${pat_dir##*|})"
  p="${PPID:-}"; n=0
  while [ -n "$p" ] && [ "$p" -gt 1 ] 2>/dev/null && [ "$n" -lt 64 ]; do
    pp="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')"
    [ -n "$pp" ] || break
    anc="$anc$pp "; p="$pp"; n=$((n + 1))
  done
  while read -r pid; do
    [ -n "$pid" ] || continue
    case "$anc" in *" $pid "*) continue ;; esac
    if [ ! -r "$root/$pid/cmdline" ]; then
      if [ -d "$root/$pid" ] || [ ! -d "$root/self" ]; then printf '%s\n' "$pid"; fi
      continue
    fi
    a0=""; a1=""; n=0; hit=0
    while IFS= read -r a || [ -n "$a" ]; do
      if [ "$n" -eq 0 ]; then
        a0="$a"; n=1
      else
        case "$a" in -*) continue ;; esac
        [ -n "$a1" ] || a1="$a"
        case "$a" in
          */*|*\\*) case "${a##*[/\\]}" in graphify-mcp|graphify-mcp.*) hit=1 ;; esac ;;
        esac
      fi
    done <<EOF
$(tr '\0' '\n' < "$root/$pid/cmdline" 2>/dev/null)
EOF
    exe="$(readlink "$root/$pid/exe" 2>/dev/null || true)"
    if [ -z "$a0$a1$exe" ]; then printf '%s\n' "$pid"; continue; fi
    for a in "$exe" "$a0" "$a1"; do
      [ -n "$a" ] || continue
      case "${a##*[/\\]}" in graphify-mcp|graphify-mcp.*) hit=1 ;; esac
      grep -qE -- "$re_dir" <<<"$a" && hit=1
    done
    [ "$hit" -eq 1 ] && printf '%s\n' "$pid"
  done
  return 0
}

_graphify_mcp_holders() {
  local pat_entry pat_dir _out=""
  if [ -n "${GRAPHIFY_MCP_HOLDERS:-}" ]; then
    [ "$GRAPHIFY_MCP_HOLDERS" = "unavailable" ] && return 1
    printf '%s\n' "$GRAPHIFY_MCP_HOLDERS"
    return 0
  fi
  { read -r pat_entry; read -r pat_dir; } <<EOF
$(_graphify_mcp_holder_pats)
EOF
  if command -v pgrep >/dev/null 2>&1; then
    _out="$(pgrep -f "$pat_entry|$pat_dir" 2>/dev/null)"
    case "$?" in
      0) _out="$(printf '%s\n' "$_out" | _graphify_mcp_real_holders | grep -c . || true)" ;;
      1) _out=0 ;;
      *) return 1 ;;
    esac
    case "$_out" in ''|*[!0-9]*) return 1 ;; esac
    printf '%s\n' "$_out"
  elif command -v ps >/dev/null 2>&1; then
    # shellcheck disable=SC2009
    _out="$(ps -ww -eo args 2>/dev/null)" || _out="$(ps -eo args 2>/dev/null)" || return 1
    [ -n "$_out" ] || return 1
    _out="$(printf '%s\n' "$_out" | grep -cE -- "[g]raphify-mcp|$pat_dir" || true)"
    case "$_out" in ''|*[!0-9]*) return 1 ;; esac
    printf '%s\n' "$_out"
  else
    return 1
  fi
}

_graphify_mcp_holder_details() {
  local pat_entry pat_dir pids p pp comm cwd line
  if [ -n "${GRAPHIFY_MCP_HOLDER_DETAILS:-}" ]; then
    printf '%s\n' "$GRAPHIFY_MCP_HOLDER_DETAILS"
    return 0
  fi
  [ "$(_graphify_update_platform)" = "posix" ] || return 1
  command -v pgrep >/dev/null 2>&1 || return 1
  { read -r pat_entry; read -r pat_dir; } <<EOF
$(_graphify_mcp_holder_pats)
EOF
  pids="$(pgrep -f "$pat_entry|$pat_dir" 2>/dev/null)" || return 1
  pids="$(printf '%s\n' "$pids" | _graphify_mcp_real_holders)"
  [ -n "$pids" ] || return 1
  for p in $pids; do
    line="pid $p"
    pp="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')"
    if [ -n "$pp" ]; then
      comm="$(ps -o comm= -p "$pp" 2>/dev/null)"
      cwd="$(readlink "/proc/$pp/cwd" 2>/dev/null || lsof -a -d cwd -p "$pp" -Fn 2>/dev/null | sed -n 's/^n//p')"
      line="$line (session: ppid $pp${comm:+ $comm}${cwd:+, cwd $cwd})"
    fi
    printf '%s\n' "$line"
  done
}

_graphify_binary_ok() {
  command -v graphify >/dev/null 2>&1 || return 1
  GRAPHIFY_NO_AUTO_REFRESH=1 graphify --version >/dev/null 2>&1
}

_graphify_update_platform() {
  case "${GRAPHIFY_PLATFORM_OVERRIDE:-$(uname -s 2>/dev/null || echo)}" in
    Linux*|Darwin*) printf 'posix\n' ;;
    *)              printf 'other\n' ;;
  esac
}

_graphify_extras_with_ollama() {
  local inner="$1"
  inner="${inner#\[}"; inner="${inner%\]}"
  case ",$inner," in
    *,ollama,*) ;;
    *) inner="${inner:+$inner,}ollama" ;;
  esac
  printf '[%s]\n' "$inner"
}

_graphify_ollama_extra_ok() {
  local py
  py="$(_graphify_uv_tool_dir)/$(_graphify_pypi_name)/bin/python"
  [ -x "$py" ] || return 2
  "$py" -c 'import openai' >/dev/null 2>&1 && return 0
  return 1
}

_graphify_stage_install() {
  local spec="$1" pin="$2" s got reason=""
  # prim-ok: this lib is sourced by installers and hooks that may not have prim.sh beside it, and the graphify-stage. prefix names the leak; the dir is removed on every path below
  s="$(mktemp -d "${TMPDIR:-/tmp}/graphify-stage.XXXXXX" 2>/dev/null)" || {
    printf 'cannot create a scratch dir\n'; return 1; }
  if ! UV_TOOL_DIR="$s/tools" UV_TOOL_BIN_DIR="$s/bin" uv tool install --with "$(_graphify_mcp_req)" "$spec" >&2; then
    reason="uv could not install $spec (output above)"
  else
    got="$(GRAPHIFY_NO_AUTO_REFRESH=1 "$s/bin/graphify" --version 2>/dev/null \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+[0-9A-Za-z.+-]*' | head -1)"
    if [ "$got" != "$pin" ]; then
      reason="the staged graphify reports '${got:-nothing}', not $pin"
    elif ! "$s/tools/$(_graphify_pypi_name)/bin/python" -c 'import mcp, openai' >/dev/null 2>&1; then
      reason="the staged venv cannot import mcp + openai"
    fi
  fi
  rm -rf "$s"
  [ -z "$reason" ] && return 0
  printf '%s\n' "$reason"
  return 1
}

_graphify_pin_skip_marker() {
  printf '%s\n' "$(_graphify_claude_skill_dir)/.graphify_pin_skip_count"
}

_graphify_plugin_dir() {
  if [ -n "${GRAPHIFY_PLUGIN_DIR:-}" ]; then
    printf '%s\n' "$GRAPHIFY_PLUGIN_DIR"
    return 0
  fi
  printf '%s/marketplace/plugins/graphify\n' "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)"
}

_graphify_claude_skill_dir() {
  printf '%s/skills/graphify\n' "$(_graphify_plugin_dir)"
}

_graphify_retire_mirror() {
  local e name
  [ -L "$2" ] && return 0
  [ -d "$2" ] || return 0
  for e in "$1"/* "$1"/.[!.]*; do
    { [ -e "$e" ] || [ -L "$e" ]; } || continue
    name="${e##*/}"
    if [ -d "$e" ] && [ ! -L "$e" ]; then
      _graphify_retire_mirror "$e" "$2/$name"
      [ -L "$2/$name" ] || rm -d "$2/$name" 2>/dev/null
    else
      rm -f "$2/$name" 2>/dev/null
    fi
  done
  return 0
}

_graphify_retire_user_scope_skill() {
  local legacy="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/graphify"
  [ -d "$legacy" ] || return 0
  if [ ! -f "$legacy/.graphify_version" ]; then
    echo "  note: $legacy has no .graphify_version marker, so it is not himmel's copy; leaving it (it loads in every session -- remove it by hand if unwanted)." >&2
    return 0
  fi
  if [ -L "$legacy" ]; then
    rm -f "$legacy" 2>/dev/null
    echo "  graphify user-scope skill link removed ($legacy); its target is untouched; the skill now ships as the graphify@himmel plugin."
    return 0
  fi
  rm -f "$legacy/SKILL.md" "$legacy/SKILL.md.bak" "$legacy/.graphify_version" 2>/dev/null
  _graphify_retire_mirror "$(_graphify_claude_skill_dir)/references" "$legacy/references"
  rm -d "$legacy/references" "$legacy" 2>/dev/null
  if [ ! -e "$legacy" ]; then
    echo "  graphify user-scope skill retired ($legacy); the skill now ships as the graphify@himmel plugin."
  else
    echo "  WARNING: retired graphify's own files from the user-scope skill $legacy but other files are left in place (yours?); the directory no longer carries a skill, remove it by hand if unwanted." >&2
  fi
  return 0
}

graphify_pin_skip_summary() {
  local n
  n=$(cat "$(_graphify_pin_skip_marker)" 2>/dev/null)
  case "$n" in ''|*[!0-9]*|0) return 0 ;; esac
  printf '%s consecutive skip(s): installed v%s, pinned v%s\n' "$n" "$(_graphify_installed_version)" "$(_graphify_version)"
}

_graphify_pin_skip_track() {
  local marker n write_rc=0
  marker="$(_graphify_pin_skip_marker)"
  mkdir -p "$(dirname "$marker")" 2>/dev/null || true
  n=$(cat "$marker" 2>/dev/null); case "$n" in ''|*[!0-9]*) n=0 ;; esac
  n=$((10#$n + 1))
  local marker_tmp
  marker_tmp="$(mktemp "$marker.XXXXXX" 2>/dev/null)" || marker_tmp=""
  # prim-ok: already the same-directory mktemp then mv -f that atomic_write does; this sourced lib keeps its write_rc contract and the symlink-safety note above
  if [ -n "$marker_tmp" ] && printf '%s\n' "$n" > "$marker_tmp" 2>/dev/null && mv -f "$marker_tmp" "$marker" 2>/dev/null; then
    :
  else
    write_rc=1
    if [ -n "$marker_tmp" ]; then rm -f "$marker_tmp" 2>/dev/null || true; fi
  fi
  [ "$write_rc" -eq 0 ] || echo "  (note: could not persist the skip counter to $marker -- next run may not know this happened)" >&2
  {
    echo "  STANDING OPERATOR ACTION: graphify pin sync has SKIPPED $n consecutive himmel-update run(s) in a row ($1)."
    echo "        This cannot clear itself while every himmel-update runs from inside a live Claude Code session --"
    echo "        each one spawns a graphify-mcp that holds the guard closed. Close every session and install by"
    echo "        hand (command above), or run himmel-update from a slot with none live (e.g. a scheduled cadence)."
    echo "        Versions: installed v$(_graphify_installed_version), pinned v$(_graphify_version)."
    echo "        Clear it: bash scripts/himmel-update.sh --graphify-only   (from a slot with no live session)"
  } >&2
}

_graphify_pin_skip_reset() {
  rm -f "$(_graphify_pin_skip_marker)" 2>/dev/null || true
}

_graphify_platform_root() {
  case "$1" in
    claude) printf '%s\n' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" ;;
    codex)  printf '%s\n' "${CODEXHOME:-$HOME/.codex}" ;;
    hermes) printf '%s\n' "${HERMESHOME:-$HOME/.hermes}" ;;
  esac
}

_graphify_platform_skill_bundle() {
  case "$1" in
    codex)  printf '%s\n' "skill-codex.md:codex" ;;
    hermes) printf '%s\n' "skill-claw.md:claw" ;;
  esac
}

_graphify_present_platforms() {
  local plat root
  for plat in codex hermes; do
    root="$(_graphify_platform_root "$plat")"
    [ -d "$root/skills/graphify" ] && printf '%s\n' "$plat"
  done
  return 0
}

_graphify_skill_refresh_one() {
  local dst="$1" label="$2" inst="$3" skill_src="$4" refs_src="$5" require_existing="$6"
  local marker skill_ver stage backup had_skill=0 had_refs=0 recipe
  recipe="graphify install --platform $label"
  [ "$label" = "claude" ] && recipe="bash scripts/himmel-update.sh --graphify-only"

  if [ "$require_existing" = "1" ] && [ ! -d "$dst" ]; then
    return 0
  fi

  marker="$dst/.graphify_version"
  skill_ver="$(cat "$marker" 2>/dev/null || true)"
  [ "$skill_ver" = "$inst" ] && [ -f "$dst/SKILL.md" ] && [ -d "$dst/references" ] && return 0
  if [ ! -f "$skill_src" ] || [ ! -d "$refs_src" ]; then
    echo "  WARNING: graphify skill refresh ($label) SKIPPED -- packaged skill layout not found under the installed package (upstream layout change?); skill stays at ${skill_ver:-absent} (package $inst). Run by hand: $recipe" >&2
    echo "  Then re-price the hooks: bash scripts/lib/graphify-bin.sh price-hooks" >&2
    return 0
  fi
  if ! mkdir -p "$dst"; then
    echo "  WARNING: graphify skill refresh ($label) failed (cannot create $dst); skill stays at ${skill_ver:-absent} (package $inst)." >&2
    return 0
  fi
  rm -rf "$dst/references.tmp" "$dst/SKILL.md.tmp" 2>/dev/null
  if [ -e "$dst/references.tmp" ] || [ -L "$dst/references.tmp" ] \
     || [ -e "$dst/SKILL.md.tmp" ] || [ -L "$dst/SKILL.md.tmp" ] \
     || [ -d "$dst/SKILL.md" ]; then
    rm -rf "$dst/references.tmp" "$dst/SKILL.md.tmp" 2>/dev/null
    echo "  WARNING: graphify skill refresh ($label) SKIPPED -- unsafe staging target under $dst could not be cleared; skill stays at ${skill_ver:-absent} (package $inst). Close sessions holding it and re-run." >&2
    return 0
  fi
  # prim-ok: both dirs are siblings of $dst so the rename into place stays on one filesystem; tmpdir would put them under TMPDIR
  stage="$(mktemp -d "$dst.refresh.XXXXXX" 2>/dev/null)" || stage=""
  # prim-ok: a sibling of $dst for the same-filesystem rename, as the stage dir above
  backup="$(mktemp -d "$dst.backup.XXXXXX" 2>/dev/null)" || backup=""
  if [ -z "$stage" ] || [ -z "$backup" ]; then
    [ -n "$stage" ] && rm -rf "$stage" 2>/dev/null
    [ -n "$backup" ] && rm -rf "$backup" 2>/dev/null
    echo "  WARNING: graphify skill refresh ($label) failed (cannot create unique staging paths); skill stays at ${skill_ver:-absent} (package $inst)." >&2
    return 0
  fi
  if ! cp "$skill_src" "$stage/SKILL.md" 2>/dev/null \
     || ! cp -R "$refs_src" "$stage/references" 2>/dev/null; then
    rm -rf "$stage" "$backup" 2>/dev/null
    echo "  WARNING: graphify skill refresh ($label) failed (copy from the installed package); skill stays at ${skill_ver:-absent} (package $inst). Run by hand: $recipe" >&2
    echo "  Then re-price the hooks: bash scripts/lib/graphify-bin.sh price-hooks" >&2
    return 0
  fi
  if [ -e "$dst/SKILL.md" ] || [ -L "$dst/SKILL.md" ]; then
    if ! mv "$dst/SKILL.md" "$backup/SKILL.md"; then
      rm -rf "$stage" "$backup" 2>/dev/null
      echo "  WARNING: graphify skill refresh ($label) partially failed during the swap; marker NOT advanced; run by hand: $recipe" >&2
      echo "  Then re-price the hooks: bash scripts/lib/graphify-bin.sh price-hooks" >&2
      return 0
    fi
    had_skill=1
  fi
  if [ -e "$dst/references" ] || [ -L "$dst/references" ]; then
    if ! mv "$dst/references" "$backup/references"; then
      [ "$had_skill" -eq 1 ] && mv "$backup/SKILL.md" "$dst/SKILL.md" 2>/dev/null
      rm -rf "$stage" "$backup" 2>/dev/null
      echo "  WARNING: graphify skill refresh ($label) SKIPPED -- the existing references/ could not be moved (a file may be locked); skill stays at ${skill_ver:-absent} (package $inst). Close sessions holding it and re-run." >&2
      return 0
    fi
    had_refs=1
  fi
  if mv "$stage/references" "$dst/references" \
     && mv "$stage/SKILL.md" "$dst/SKILL.md" \
     && printf '%s' "$inst" > "$marker"; then
    rm -rf "$stage" "$backup" 2>/dev/null
    echo "  graphify skill refreshed ($label) to $inst (was ${skill_ver:-absent}) by direct copy from the package (no installer side effects)."
  else
    rm -rf "$dst/references" "$dst/SKILL.md" 2>/dev/null
    [ "$had_refs" -eq 1 ] && mv "$backup/references" "$dst/references" 2>/dev/null
    [ "$had_skill" -eq 1 ] && mv "$backup/SKILL.md" "$dst/SKILL.md" 2>/dev/null
    rm -rf "$stage" "$backup" 2>/dev/null
    echo "  WARNING: graphify skill refresh ($label) partially failed during the swap; marker NOT advanced; run by hand: $recipe" >&2
    echo "  Then re-price the hooks: bash scripts/lib/graphify-bin.sh price-hooks" >&2
  fi
  return 0
}

_graphify_skill_refresh() {
  local py pkg inst dst tool_dir skill_src refs_src plat plat_root
  local bundle plat_skill_file plat_refs_bundle
  dst="$(_graphify_claude_skill_dir)"
  tool_dir="$(_graphify_uv_tool_dir)"
  py="$tool_dir/graphifyy/bin/python"
  [ -x "$py" ] || return 0
  pkg="$("$py" -c 'import graphify, os; print(os.path.dirname(os.path.abspath(graphify.__file__)))' 2>/dev/null)" || pkg=""
  if [ -z "$pkg" ]; then
    echo "  WARNING: graphify skill refresh SKIPPED -- the uv-managed Python cannot resolve the installed graphify package path." >&2
    return 0
  fi
  inst="$("$py" -c 'from importlib.metadata import version; print(version("graphifyy"))' 2>/dev/null)" || inst=""
  inst="${inst%$'\r'}"
  if [ -z "$inst" ]; then
    echo "  WARNING: graphify skill refresh SKIPPED -- the uv-managed Python cannot resolve graphifyy package metadata." >&2
    return 0
  fi
  skill_src="$pkg/skill.md"
  refs_src="$pkg/skills/claude/references"

  _graphify_skill_refresh_one "$dst" "claude" "$inst" "$skill_src" "$refs_src" 0
  if [ "$(cat "$dst/.graphify_version" 2>/dev/null)" = "$inst" ] && [ -f "$dst/SKILL.md" ] && [ -d "$dst/references" ]; then
    _graphify_retire_user_scope_skill
  fi

  for plat in codex hermes; do
    plat_root="$(_graphify_platform_root "$plat")"
    bundle="$(_graphify_platform_skill_bundle "$plat")"
    plat_skill_file="${bundle%%:*}"
    plat_refs_bundle="${bundle##*:}"
    _graphify_skill_refresh_one "$plat_root/skills/graphify" "$plat" "$inst" \
      "$pkg/$plat_skill_file" "$pkg/skills/$plat_refs_bundle/references" 1
  done
  return 0
}

_graphify_holder_gate() {
  local installed="$1" pin="$2" spec="$3" platform="$4" holders holder_details
  if holders="$(_graphify_mcp_holders)"; then
    case "$holders" in ''|*[!0-9]*) holders=0 ;; esac
    if [ "$holders" -gt 0 ]; then
      {
        echo "  SKIP: $holders graphify-mcp process(es) hold the uv tool dir — NOT attempting the reinstall."
        echo "        graphify stays at v${installed:-?} and KEEPS WORKING; the pin has NOT advanced to $pin."
        if [ "$platform" = "posix" ]; then
          echo "        A live graphify-mcp lazy-imports modules from disk, so swapping the install"
          echo "        under it would mix versions inside every live session (codex-1). Refusing is"
          echo "        the safe outcome."
        else
          echo "        uv would delete the old entry points and then fail to replace the locked"
          echo "        directory, leaving graphify broken. Refusing is the safe outcome."
        fi
        echo "        Holders:"
        if holder_details="$(_graphify_mcp_holder_details 2>/dev/null)" && [ -n "$holder_details" ]; then
          printf '%s\n' "$holder_details" | sed 's/^/            /'
        else
          echo "            (holder details unavailable on this platform; $holders counted)"
        fi
        echo "        To advance the pin: reconnect /mcp or quit the holders, then re-run"
        echo "        (each live Claude Code session spawns one). Or install by hand once clear:"
        echo "            uv tool install --force --with '$(_graphify_mcp_req)' '$spec'"
        for _plat in $(_graphify_present_platforms); do
          echo "            graphify install --platform $_plat"
        done
      } >&2
      _graphify_skill_refresh
      _graphify_pin_skip_track "$holders holders"
      return 1
    fi
  else
    if [ "${GRAPHIFY_UNPROBED_OK:-}" = "1" ]; then
      echo "  note: cannot probe for graphify-mcp holders on this platform — proceeding anyway (GRAPHIFY_UNPROBED_OK=1). If a graphify-mcp is live this reinstall can leave graphify BROKEN; the post-install verify reports that but cannot repair it." >&2
    else
      {
        echo "  SKIP: cannot probe for graphify-mcp holders on this platform — NOT attempting the reinstall."
        echo "        graphify stays at v${installed:-?} and KEEPS WORKING; the pin has NOT advanced to $pin."
        echo "        A probe that cannot run does not mean the machine is clear. If a graphify-mcp"
        echo "        IS live, uv would delete the old entry points and then fail to replace the"
        echo "        locked directory, leaving graphify broken."
        echo "        To advance the pin, either close the Claude Code sessions holding graphify-mcp"
        echo "        (each live session spawns one) and install by hand:"
        echo "            uv tool install --force --with '$(_graphify_mcp_req)' '$spec'"
        for _plat in $(_graphify_present_platforms); do
          echo "            graphify install --platform $_plat"
        done
        echo "        or, on a host that genuinely cannot probe, re-run with the override:"
        echo "            GRAPHIFY_UNPROBED_OK=1 <this command>"
      } >&2
      _graphify_skill_refresh
      _graphify_pin_skip_track "unprobeable platform"
      return 1
    fi
  fi
  return 0
}

graphify_update() {
  local src installed pin extras spec platform stage_err add_ollama=0
  src="$(graphify_source)" || true
  if [ -z "$src" ]; then
    local install_rc=0
    graphify_install || install_rc=$?
    [ "$install_rc" -eq 0 ] && _graphify_skill_refresh
    return "$install_rc"
  fi
  pin="$(_graphify_version)"
  installed="$(_graphify_installed_version)"
  if [ -n "$installed" ] && [ "$installed" = "$pin" ]; then
    local ollama_rc=0
    _graphify_ollama_extra_ok || ollama_rc=$?
    if [ "$ollama_rc" -ne 1 ]; then
      echo "  graphify already at pinned version $pin -- up to date."
      _graphify_skill_refresh
      _graphify_pin_skip_reset
      return 0
    fi
    echo "  graphify at pinned version $pin lacks the [ollama] extra (its venv cannot import openai) -- reinstalling at the pin with it."
    add_ollama=1
  fi
  if ! _graphify_uv_has_package; then
    echo "  graphify present (foreign non-uv install, v${installed:-?}) -- himmel-update leaves it as-is (never clobber pip/pipx/brew)."
    return 0
  fi
  if ! command -v uv >/dev/null 2>&1; then
    echo "  uv not found -- cannot update graphify." >&2
    return 1
  fi
  if [ "$add_ollama" -eq 0 ] && ! _graphify_version_lt "$installed" "$pin"; then
    echo "  graphify installed v${installed:-?} is not behind the pin $pin (equal / ahead / unparseable) -- leaving as-is (himmel-update never downgrades or clobbers a non-behind install)."
    _graphify_skill_refresh
    _graphify_pin_skip_reset
    return 0
  fi
  extras="$(_graphify_extras_with_ollama "$(_graphify_installed_extras)")"
  spec="$(_graphify_spec "$extras")"

  platform="$(_graphify_update_platform)"
  _graphify_holder_gate "$installed" "$pin" "$spec" "$platform" || return 0
  if [ "$platform" = "posix" ] && ! stage_err="$(_graphify_stage_install "$spec" "$pin")"; then
    _graphify_pin_skip_reset
    {
      echo "  WARNING: graphify update to $pin not attempted -- the staged install failed: $stage_err."
      echo "           The live install is untouched and still at v${installed:-?}. Retry, or by hand:"
      echo "               uv tool install --force --with '$(_graphify_mcp_req)' '$spec'"
    } >&2
    return 1
  fi
  if [ "$platform" = "posix" ]; then
    _graphify_holder_gate "$installed" "$pin" "$spec" "$platform" || return 0
  fi

  echo "  graphify ${installed:-?} -> $pin (uv reinstall at pin, extras='${extras:-none}')..."
  if uv tool install --force --with "$(_graphify_mcp_req)" "$spec"; then
    if ! _graphify_binary_ok; then
      {
        echo "  ERROR: uv reported success but 'graphify --version' does not run — the install is BROKEN."
        echo "         Repair once no graphify-mcp process is live:"
        echo "             uv tool install --force --with '$(_graphify_mcp_req)' '$spec'"
      } >&2
      return 1
    fi
    echo "  graphify updated to $pin (source=himmel-pin)."
    _graphify_skill_refresh
    _graphify_pin_skip_reset
    return 0
  fi

  _graphify_pin_skip_reset
  if _graphify_binary_ok; then
    echo "  WARNING: graphify update to $pin failed; the existing install still RUNS (v${installed:-?}) — pin not advanced." >&2
  else
    {
      echo "  ERROR: graphify update to $pin failed AND the existing install is now BROKEN ('graphify --version' does not run)."
      echo "         uv removes the old entry points before replacing the tool dir, so a mid-way failure"
      echo "         leaves no working graphify."
      echo "         Repair: close every Claude Code session (each holds a graphify-mcp), then:"
      echo "             uv tool install --force --with '$(_graphify_mcp_req)' '$spec'"
    } >&2
  fi
  return 1
}

_graphify_price_hooks_warn_disagreement() {
  local out="$1" settings_seen="$2" hooks_seen="$3" root="$4" native_root="$5"
  local line1 line2
  line1="$(sed -n '1p' <<< "$out")"
  line2="$(sed -n '2p' <<< "$out")"
  if [ "$settings_seen" = 1 ] && grep -qE 'absent \(nothing to price\)' <<< "$line1"; then
    echo "  WARNING: bash can see $root/.claude/settings.json but the pricing engine (given root=$native_root) reported it absent -- this looks like a path-translation failure, not a missing file." >&2
  fi
  if [ "$hooks_seen" = 1 ] && grep -qE 'absent \(nothing to price\)' <<< "$line2"; then
    echo "  WARNING: bash can see $root/.codex/hooks.json but the pricing engine (given root=$native_root) reported it absent -- this looks like a path-translation failure, not a missing file." >&2
  fi
}

graphify_price_hooks() {
  local root="${1:-}"
  if [ -z "$root" ]; then
    root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)" || return 0
  fi

  if ! command -v resolve_node >/dev/null 2>&1; then
    local _pgh_dir=""
    _pgh_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)" || _pgh_dir=""
    if [ -n "$_pgh_dir" ] && [ -f "$_pgh_dir/resolve-node.sh" ]; then
      # shellcheck source=scripts/lib/resolve-node.sh
      # shellcheck disable=SC1091
      . "$_pgh_dir/resolve-node.sh"
    fi
  fi
  local _node=""
  if command -v resolve_node >/dev/null 2>&1; then
    _node="$(resolve_node)" || _node=""
  fi

  local _pgh_settings_seen=0 _pgh_hooks_seen=0
  [ -f "$root/.claude/settings.json" ] && _pgh_settings_seen=1
  [ -f "$root/.codex/hooks.json" ] && _pgh_hooks_seen=1

  if [ -n "$_node" ]; then
    local _pgh_out _pgh_rc=0
    local _pgh_js
    IFS= read -r -d '' _pgh_js <<'PRICE_JS' || true
const fs = require('fs');
const path = require('path');
const root = process.argv[2];

// The ONE priced Claude entry. The PATH-resolved
// command shape is deliberately the same one PR #2120 uses on these lines, so a
// later rebase there resolves by taking main.
const PRICED = {
  matcher: 'Grep|Glob',
  hooks: [
    {
      type: 'command',
      command: 'command -v graphify >/dev/null 2>&1 && exec graphify hook-guard search; exit 0',
      timeout: 3,
    },
  ],
};

// Match ONLY individual guard hooks, not the whole PreToolUse entry. An entry may legitimately bundle several hooks under one
// matcher, so entry-level deletion would silently drop an unrelated hook that
// happens to share an entry with a graphify guard. Upstream's own installer
// filters at entry level -- this is us deliberately being safer than upstream;
// do not "simplify" it back. The subcommand name is the discriminator that
// survives an absolute-path, quoted or bare `graphify`.
//
// Match against hook.command SPECIFICALLY, not the whole serialized hook
// object: an object-wide match lets an
// unrelated hook get deleted just because "graphify" and "hook-guard"/
// "hook-check" each happen to appear somewhere else on the hook (metadata,
// an env var, a path) while the actual command is unrelated.
// Anchored to the EXECUTABLE token, not two free-floating substrings
// (the final narrowing of this
// matcher: whole-entry -> whole-hook-object -> command field -> this). The
// regex requires "graphify" (optionally ".exe"/".EXE", optionally quoted)
// to sit at a genuine argv-token boundary (string start, whitespace, a
// quote, or a path separator right before it) and the subcommand
// (hook-guard/hook-check) to be the VERY NEXT token. That rejects a
// filename that merely CONTAINS both words -- e.g.
// "scripts/hooks/my-graphify-hook-guard-shim.sh": the "-" right after
// "graphify" is not a token boundary, so the pattern never starts a match
// there.
//
// LOAD-BEARING for idempotence -- do not "tidy" this into an anchored
// (^...$) or single-match form: our OWN priced entry is
// `command -v graphify >/dev/null 2>&1 && exec graphify hook-guard search; exit 0`,
// which contains "graphify" TWICE -- once as a `command -v` probe argument
// (not followed by hook-guard) and once after `exec` (immediately followed
// by hook-guard). The regex is deliberately unanchored to the string START
// so `.test()` can find that second occurrence anywhere in the command;
// anchoring it would make this function fail to recognize its own output
// and re-add the priced entry forever.
//
// The subcommand's trailing boundary says the subcommand must END THE
// TOKEN: the next character, if there is one, must be ASCII whitespace.
// It replaced a \b, which was a word boundary -- and "-" is
// a non-word char, so \b read "hook-guard-wrapper" as "hook-guard"
// plus a boundary and an operator hook for a DIFFERENT subcommand was
// silently deleted on reprice. Same for a non-ASCII suffix: the shell
// passes `hook-guard<non-ascii>` as one argument naming a different
// subcommand, so it must SURVIVE too.
//
// Spelled as an explicit negated ASCII class rather than the shorter
// (?!\S) or (?=\s|$). Both of those read \s, and the two engines do
// not agree on what \s IS: measured over the live patterns, each of
// those spellings diverges on exactly three inputs -- U+FEFF (JS \s
// matches, Python's does not) and U+0085 / U+001C (Python matches, JS
// does not). So `graphify hook-guard<U+FEFF>` would be a guard in node
// and not in python: one engine deleting a hook the other keeps, the
// same data-loss class this whole matcher exists to close. The ASCII
// literals agree exactly -- 0 mismatches over the same inputs. The
// neg7-bom row in test-graphify-bin.sh pins this.
//
// The LEADING boundary's character class is spelled the same way, with
// explicit ASCII whitespace (` \t\n`) rather than \s, for the identical
// cross-engine reason: a leading
// \s lets JS treat a stray U+FEFF glued onto the front of an unrelated
// command as a token boundary -- and Python treats U+0085/U+001C the same
// way -- so `<U+FEFF>graphify hook-guard search` would start a match (and
// get wrongly recognized as a guard) in one engine but not the other. BOM/
// NEL/FS are not real shell token separators, so the correct answer is NOT
// a guard in either engine. The neg8-lead-bom, neg9-lead-nel and
// neg10-lead-fs rows in test-graphify-bin.sh pin this. The MIDDLE separator
// (between the executable and the subcommand) carries the same rule for the
// same reason -- `graphify<U+FEFF>hook-guard` is one unrelated argv token,
// not two, so it must survive in both engines too (neg11-mid-bom,
// neg12-mid-nel, neg13-mid-fs).
//
// Deliberately NOT treating `;`/`&`/`|` as boundaries: missing one would
// only leave an operator's guard hook uncollapsed (a stale duplicate),
// whereas a too-wide boundary DELETES a hook. Idempotence is unaffected --
// our own priced entry has a space after the subcommand.
//
// \r is deliberately excluded from all three classes: a raw carriage return is NOT a shell
// token separator. `<CR>graphify hook-guard search`, `graphify<CR>hook-guard`
// and `hook-guard<CR>-wrapper` are each ONE argv token -- the shell never
// splits on a bare CR the way it does on space/tab/newline. Including \r
// in the leading or middle class would start/continue a match across a
// non-boundary and wrongly recognize an unrelated command as a guard; in
// the trailing class it would wrongly REJECT a legitimate longer
// subcommand as ending at the CR. Both are the "too-wide" direction the
// comment above explicitly forbids -- a too-wide boundary DELETES an
// unrelated operator hook on reprice. The neg14-lead-cr, neg15-mid-cr and
// neg16-trail-cr rows in test-graphify-bin.sh pin this.
const GUARD_RE = /(?:^|[ \t\n"'/\\])graphify(?:\.exe)?["']?[ \t\n]+(?:hook-guard|hook-check)(?![^ \t\n])/i;
const isGuard = (hook) => {
  const cmd = hook && typeof hook.command === 'string' ? hook.command : '';
  return GUARD_RE.test(cmd);
};

function atomicWrite(file, content) {
  // Finding 2: resolve THROUGH any symlink before
  // writing. A dotfile manager (stow, chezmoi, a personal dotfiles repo)
  // routinely makes settings.json/hooks.json a symlink; renaming a temp
  // file straight onto that path REPLACES the symlink itself with a
  // regular file -- the link is destroyed and the real target it pointed
  // at is left stale. Resolving first and writing/renaming onto the
  // RESOLVED path keeps the symlink intact and updates what it points at
  // instead. A non-symlink file resolves to itself (no behavior change); a
  // not-yet-existing path throws ENOENT, in which case there is nothing to
  // resolve through and the original path is used, matching prior behavior.
  let target = file;
  try {
    target = fs.realpathSync(file);
  } catch {
    // Doesn't exist yet (or a dangling symlink) -- nothing to resolve.
  }
  const tmp = target + '.' + process.pid + '.tmp';
  // Finding 3 (Suggestion): best-effort mode preservation. The temp file
  // is created with default permissions (0666 & ~umask), so without this a
  // config that was mode 0600 comes back 0644 after every reprice --
  // access silently broadened on a file that can carry environment values.
  // Stat the EXISTING resolved target (before it is replaced) and apply
  // its mode to the temp file; a target that doesn't exist yet keeps
  // current (OS-default) behavior. Best-effort: a chmod failure is noted
  // on stderr but never aborts the reprice (WARN-not-fail, like the rest
  // of this function).
  let mode = null;
  try {
    mode = fs.statSync(target).mode;
  } catch {
    // Target doesn't exist yet -- nothing to preserve.
  }
  try {
    fs.writeFileSync(tmp, content);
    if (mode !== null) {
      try {
        fs.chmodSync(tmp, mode);
      } catch (e) {
        console.error('  NOTE: could not preserve file mode on ' + target + ': ' + e.message);
      }
    }
    fs.renameSync(tmp, target);
  } catch (e) {
    try { fs.unlinkSync(tmp); } catch {}
    throw e;
  }
}

// Replace IN PLACE at the position of the FIRST entry containing a guard hook,
// so an already-priced file is byte-identical on a re-run (appending instead
// would reorder the array every time). Within each entry, drop only the guard
// hooks; keep the entry (with its remaining hooks) if any survive, drop the
// entry entirely only when it becomes empty.
function reprice(file, replacement) {
  let raw;
  try {
    raw = fs.readFileSync(file, 'utf8');
  } catch {
    return 'absent (nothing to price): ' + file;
  }
  let data;
  try {
    data = JSON.parse(raw);
  } catch {
    return 'UNPARSEABLE, left untouched: ' + file;
  }
  const pre = data && data.hooks && data.hooks.PreToolUse;
  if (!Array.isArray(pre)) return 'no hooks.PreToolUse array, left untouched: ' + file;
  const entryHasGuard = (entry) => Array.isArray(entry && entry.hooks) && entry.hooks.some(isGuard);
  const at = pre.findIndex(entryHasGuard);
  const next = [];
  for (const entry of pre) {
    if (!entryHasGuard(entry)) {
      next.push(entry);
      continue;
    }
    const remaining = entry.hooks.filter((h) => !isGuard(h));
    if (remaining.length > 0) next.push({ ...entry, hooks: remaining });
  }
  if (replacement) next.splice(at < 0 ? next.length : at, 0, replacement);
  if (JSON.stringify(next) === JSON.stringify(pre)) return 'already priced: ' + file;
  data.hooks.PreToolUse = next;
  atomicWrite(file, JSON.stringify(data, null, 2) + '\n');
  return 'repriced: ' + file;
}

for (const line of [
  reprice(path.join(root, '.claude', 'settings.json'), PRICED),
  reprice(path.join(root, '.codex', 'hooks.json'), null),
]) {
  console.log('  graphify hook pricing -- ' + line);
}
PRICE_JS
    _pgh_out="$(printf '%s\n' "$_pgh_js" | "$_node" - "$root")" || _pgh_rc=$?
    printf '%s\n' "$_pgh_out"
    if [ "$_pgh_rc" -ne 0 ]; then
      echo "  WARNING: graphify hook pricing (node engine) exited $_pgh_rc for root '$root' -- pricing may be incomplete or unapplied; see output above for detail." >&2
    fi
    _graphify_price_hooks_warn_disagreement "$_pgh_out" "$_pgh_settings_seen" "$_pgh_hooks_seen" "$root" "$root"
    return 0
  fi

  if command -v python3 >/dev/null 2>&1; then
    local _pgh_out _pgh_rc=0
    local _pgh_py
    IFS= read -r -d '' _pgh_py <<'PRICE_PY' || true
import json
import os
import re
import sys

root = sys.argv[1]

# The ONE priced Claude entry -- same shape,
# same key order, as the node engine's PRICED object.
PRICED = {
    'matcher': 'Grep|Glob',
    'hooks': [
        {
            'type': 'command',
            'command': 'command -v graphify >/dev/null 2>&1 && exec graphify hook-guard search; exit 0',
            'timeout': 3,
        }
    ],
}

# Anchored to the EXECUTABLE token, not two free-floating substrings
# (the final narrowing of this
# matcher: whole-entry -> whole-hook-object -> command field -> this).
# Mirrors the node engine's GUARD_RE exactly (see its comment for the full
# rationale): "graphify" (optionally ".exe"/".EXE", optionally quoted) must
# sit at a genuine argv-token boundary (string start, whitespace, a quote,
# or a path separator right before it), with the subcommand
# (hook-guard/hook-check) as the VERY NEXT token. \x22/\x27 spell " and '
# so the character class needs no string-quoting gymnastics inside this
# raw string.
#
# LOAD-BEARING for idempotence -- our OWN priced entry is
# `command -v graphify >/dev/null 2>&1 && exec graphify hook-guard search; exit 0`,
# which contains "graphify" TWICE (a `command -v` probe argument, not
# followed by hook-guard; and the one after `exec`, which is). re.search
# (not re.match/fullmatch) finds that second occurrence anywhere in the
# string -- do not anchor this to the string start.
#
# The subcommand's trailing boundary says the subcommand must END THE
# TOKEN: the next character, if there is one, must be ASCII whitespace.
# It replaced a \b, which was a word boundary -- and "-" is
# a non-word char, so \b read "hook-guard-wrapper" as "hook-guard"
# plus a boundary and an operator hook for a DIFFERENT subcommand was
# silently deleted on reprice. Same for a non-ASCII suffix: the shell
# passes `hook-guard<non-ascii>` as one argument naming a different
# subcommand, so it must SURVIVE too.
#
# Spelled as an explicit negated ASCII class rather than the shorter
# (?!\S) or (?=\s|$). Both of those read \s, and the two engines do
# not agree on what \s IS: measured over the live patterns, each of
# those spellings diverges on exactly three inputs -- U+FEFF (JS \s
# matches, Python's does not) and U+0085 / U+001C (Python matches, JS
# does not). So `graphify hook-guard<U+FEFF>` would be a guard in node
# and not in python: one engine deleting a hook the other keeps, the
# same data-loss class this whole matcher exists to close. The ASCII
# literals agree exactly -- 0 mismatches over the same inputs. The
# neg7-bom row in test-graphify-bin.sh pins this.
#
# The LEADING boundary's character class is spelled the same way, with
# explicit ASCII whitespace (` \t\n`) rather than \s, for the identical
# cross-engine reason (see the node engine's GUARD_RE comment for the full
# rationale): a leading \s would let one engine treat a stray BOM/NEL/FS
# character glued onto the front of an unrelated command as a token
# boundary, wrongly recognizing it as a guard in one engine and not the
# other. The neg8-lead-bom, neg9-lead-nel and neg10-lead-fs rows in
# test-graphify-bin.sh pin this. The MIDDLE separator (between the
# executable and the subcommand) carries the same rule for the same reason
# -- `graphify<U+FEFF>hook-guard` is one unrelated argv token, not two, so
# it must survive in both engines too (neg11-mid-bom, neg12-mid-nel,
# neg13-mid-fs).
#
# Deliberately NOT treating `;`/`&`/`|` as boundaries: missing one would
# only leave an operator's guard hook uncollapsed (a stale duplicate),
# whereas a too-wide boundary DELETES a hook. Idempotence is unaffected --
# our own priced entry has a space after the subcommand.
#
# \r is deliberately excluded from all three classes: a raw carriage return is NOT a shell
# token separator. `<CR>graphify hook-guard search`, `graphify<CR>hook-guard`
# and `hook-guard<CR>-wrapper` are each ONE argv token -- the shell never
# splits on a bare CR the way it does on space/tab/newline. Including \r
# in the leading or middle class would start/continue a match across a
# non-boundary and wrongly recognize an unrelated command as a guard; in
# the trailing class it would wrongly REJECT a legitimate longer
# subcommand as ending at the CR. Both are the "too-wide" direction the
# comment above explicitly forbids -- a too-wide boundary DELETES an
# unrelated operator hook on reprice. The neg14-lead-cr, neg15-mid-cr and
# neg16-trail-cr rows in test-graphify-bin.sh pin this (py-neg14/15/16
# under the forced-python engine).
_GUARD_RE = re.compile(
    r'(?:^|[ \t\n\x22\x27/\\])graphify(?:\.exe)?[\x22\x27]?[ \t\n]+(?:hook-guard|hook-check)(?![^ \t\n])',
    re.IGNORECASE,
)


# Match against the hook's `command` field SPECIFICALLY, not the whole
# serialized hook object: an object-wide
# match lets an unrelated hook get deleted just because "graphify" and
# "hook-guard"/"hook-check" each happen to appear somewhere else on the hook
# (metadata, an env var, a path) while the actual command is unrelated.
def is_guard(hook):
    cmd = hook.get('command') if isinstance(hook, dict) else None
    if not isinstance(cmd, str):
        return False
    return bool(_GUARD_RE.search(cmd))


def entry_has_guard(entry):
    hooks = entry.get('hooks') if isinstance(entry, dict) else None
    return isinstance(hooks, list) and any(is_guard(h) for h in hooks)


def atomic_write(file_path, content):
    # Finding 2: resolve THROUGH any symlink before
    # writing -- see the node engine's atomicWrite for the full rationale
    # (dotfile managers routinely make settings.json/hooks.json a symlink;
    # replacing it via rename destroys the link and leaves its real target
    # stale). os.path.realpath resolves a symlink to its real target and,
    # unlike Node's realpathSync, does not raise on a not-yet-existing
    # path -- it simply returns the path unchanged, which already matches
    # prior behavior (write beside the given path) for that case.
    target = os.path.realpath(file_path)
    tmp = target + '.' + str(os.getpid()) + '.tmp'
    # Finding 3 (Suggestion): best-effort mode preservation -- see the node
    # engine's atomicWrite for the full rationale. Stat the EXISTING
    # resolved target before it's replaced; a target that doesn't exist yet
    # keeps current (OS-default) behavior.
    mode = None
    try:
        mode = os.stat(target).st_mode
    except OSError:
        pass
    try:
        with open(tmp, 'w', encoding='utf-8', newline='\n') as f:
            f.write(content)
        if mode is not None:
            try:
                os.chmod(tmp, mode)
            except OSError as e:
                print('  NOTE: could not preserve file mode on ' + target + ': ' + str(e), file=sys.stderr)
        os.replace(tmp, target)  # os.replace, not os.rename: rename fails on Windows when the destination exists.
    except Exception:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise


# Replace IN PLACE at the position of the FIRST entry containing a guard hook,
# so an already-priced file is byte-identical on a re-run (appending instead
# would reorder the array every time) -- mirrors the node engine's reprice()
# exactly, including hook-level (not entry-level) filtering: an entry may
# bundle several hooks under one matcher, so entry-level deletion would
# silently drop an unrelated hook sharing an entry with a graphify guard.
# Upstream's own installer filters at entry level -- this is us deliberately
# being safer than upstream; do not "simplify" it back.
def reprice(file_path, replacement):
    try:
        with open(file_path, 'r', encoding='utf-8') as f:
            raw = f.read()
    except OSError:
        return 'absent (nothing to price): ' + file_path
    try:
        data = json.loads(raw)
    except ValueError:
        return 'UNPARSEABLE, left untouched: ' + file_path
    hooks = data.get('hooks') if isinstance(data, dict) else None
    pre = hooks.get('PreToolUse') if isinstance(hooks, dict) else None
    if not isinstance(pre, list):
        return 'no hooks.PreToolUse array, left untouched: ' + file_path
    at = -1
    for i, e in enumerate(pre):
        if entry_has_guard(e):
            at = i
            break
    next_list = []
    for entry in pre:
        if not entry_has_guard(entry):
            next_list.append(entry)
            continue
        remaining = [h for h in entry['hooks'] if not is_guard(h)]
        if remaining:
            new_entry = dict(entry)
            new_entry['hooks'] = remaining
            next_list.append(new_entry)
        # else: entry becomes empty -> drop entirely
    if replacement is not None:
        next_list.insert(len(next_list) if at < 0 else at, replacement)
    if next_list == pre:
        return 'already priced: ' + file_path
    data['hooks']['PreToolUse'] = next_list
    # ensure_ascii=False: json.dumps defaults to
    # ensure_ascii=True and \uXXXX-escapes non-ASCII, while the node
    # engine's JSON.stringify writes it raw -- on an adopter's settings.json
    # containing non-ASCII (an operator's $TARGET, not a file himmel
    # controls), that divergence made "did the content change" flip on
    # every run that alternated engines: node writes it raw, a later
    # python-engine run re-escapes it -> reports repriced even though
    # nothing meaningful changed, then flips back under node.
    atomic_write(file_path, json.dumps(data, ensure_ascii=False, indent=2, separators=(',', ': ')) + '\n')
    return 'repriced: ' + file_path


for line in (
    reprice(os.path.join(root, '.claude', 'settings.json'), PRICED),
    reprice(os.path.join(root, '.codex', 'hooks.json'), None),
):
    print('  graphify hook pricing -- ' + line)
PRICE_PY
    _pgh_out="$(printf '%s\n' "$_pgh_py" | python3 - "$root")" || _pgh_rc=$?
    printf '%s\n' "$_pgh_out"
    if [ "$_pgh_rc" -ne 0 ]; then
      echo "  WARNING: graphify hook pricing (python3 engine) exited $_pgh_rc for root '$root' -- pricing may be incomplete or unapplied; see output above for detail." >&2
    fi
    _graphify_price_hooks_warn_disagreement "$_pgh_out" "$_pgh_settings_seen" "$_pgh_hooks_seen" "$root" "$root"
    return 0
  fi

  echo "  WARNING: graphify hook pricing SKIPPED -- neither node nor python3 could be found (checked resolve-node.sh's nvm-windows/PATH/well-known-location probes, plus PATH for python3)." >&2
  echo "  Install one, then re-apply: bash scripts/lib/graphify-bin.sh price-hooks" >&2
  return 0
}

if [ "${BASH_SOURCE[0]:-}" = "${0:-}" ]; then
  case "${1:-}" in
    install) graphify_install ;;
    update)  graphify_update ;;
    source)  graphify_source ;;
    register-mcp) graphify_register_mcp "${2:-user}" ;;
    register-mcp-on-demand) graphify_register_mcp_on_demand ;;
    price-hooks) graphify_price_hooks "${2:-}" ;;
    *) echo "Usage: bash scripts/lib/graphify-bin.sh install|update|source|register-mcp [scope]|register-mcp-on-demand|price-hooks [project-dir]" >&2; exit 2 ;;
  esac
fi
