#!/usr/bin/env bash
# scripts/cloud/setup-env.sh — setup script for a claude.ai CLOUD environment
# Paste it into the environment's "Setup script" box as
#
#     #!/bin/bash
#     rm -rf /tmp/himmel-setup \
#       && git clone --depth 1 https://github.com/yotamleo/Himmel /tmp/himmel-setup \
#       && bash /tmp/himmel-setup/scripts/cloud/setup-env.sh || true
#
# (the box runs BEFORE the session's repo clone exists, hence the throwaway
# clone; the trailing `|| true` keeps a failed clone or step from blocking the
# session start, since a non-zero setup script stops the session). The apt/pip
# steps land system-wide; the Jira dist and obsidian deps
# build inside that throwaway clone, so a session that needs them re-runs this
# script from its own clone (idempotent, the system steps skip as present).
# Full paste instructions: docs/handover/cloud-brief-template.md.
#
# Runs as root on Ubuntu 24.04. The platform caches a setup that finishes in
# about 5 minutes. Every step is idempotent (skip when already present) and every
# network call is bounded by `timeout`, but those bounds are per-call ceilings: a
# cold run with failing mirrors can exceed 5 minutes and then simply is not
# cached. A normal cold run is well inside it.
#
# What a himmel cloud session needs that the image lacks: shellcheck (cloud
# briefs tell the session to lint), `at` and pre-commit (suites reach for them),
# the obsidian-triage tool deps (marketplace suites), and the Jira CLI dist
# (built offline; it needs no secret, only JIRA_* at call time, which the cloud
# never has). node, bun, python, git, gh, jq are preinstalled.
#
# Usage:
#   setup-env.sh [--dry-run] [--with-plugins | --plugins <a,b,...>]
#     --dry-run       print one `step=<name> action=<...>` line per step and
#                     change nothing
#     --with-plugins  install the lean cloud profile (himmel-ops,lean-skills)
#                     into the VM's ~/.claude. Off by default.
#     --plugins <a,b,...>  (also --plugins=<list>) install exactly that comma
#                     list (the cloud profile); names must be plugins under
#                     marketplace/plugins, unknown or malformed names are
#                     skipped with a warning.
# The plugin step is NON-fatal: a failure prints a warning and keeps rc 0,
# because a non-zero setup script stops the cloud session from starting. Plugins
# install from the clone the script runs in (/tmp/himmel-setup in the paste),
# which the platform caches with the environment, so they refresh only when the
# setup script changes or the cache expires (~7 days). Probed 2026-10-04
# that skills load and plugin hooks fire in the session.
# Test seam: HIMMEL_CLOUD_ROOT (default: this script's repo) is the tree to act
# on; scripts/cloud/test-setup-env.sh points it at a fixture.
#
# The Bash timeouts are NOT set here: the environment's "Environment variables"
# field sets them. A cloud probe showed an /etc/profile.d write never reaches
# the Bash tool's shell; see docs/setup/cloud-environment.md.
set -uo pipefail

DRY=0
PLUGINS=""
LEAN_PLUGINS="himmel-ops,lean-skills"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --with-plugins) PLUGINS="$LEAN_PLUGINS" ;;
    --plugins) [ "$#" -ge 2 ] || { echo "setup-env: --plugins needs a comma list (try --help)" >&2; exit 2; }; PLUGINS="$2"; shift ;;
    --plugins=*) PLUGINS="${1#--plugins=}" ;;
    -h|--help) sed -n '2,/^set -uo/p' "$0" | sed '$d'; exit 0 ;;
    *) echo "setup-env: unknown argument '$1' (try --help)" >&2; exit 2 ;;
  esac
  shift
done

ROOT="${HIMMEL_CLOUD_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
failed=0
TMO=timeout   # gnu-ok: runs only on the Ubuntu 24.04 cloud VM (GNU coreutils, apt)

if [ "$DRY" -eq 0 ]; then
  door_rc=0
  PATH="$PATH:/usr/local/bin:/usr/bin:/bin" bash "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/test-run-guard" check --tool qmd setup-env "$ROOT/graphify-out" >&2 || door_rc=$?
  if [ "$door_rc" -eq 77 ]; then echo "setup-env: refused, nothing was set up" >&2; exit 77; fi
fi

have() { command -v "$1" >/dev/null 2>&1; }
plan() { echo "step=$1 action=$2${3:+ $3}"; }

run_step() {
  local name="$1" action="$2" detail="$3"; shift 4
  plan "$name" "$action" "$detail"
  [ "$DRY" -eq 1 ] && return 0
  "$@" || { echo "setup-env: step $name FAILED" >&2; failed=$((failed + 1)); }
}

soft_step() {
  local name="$1" action="$2" detail="$3"; shift 4
  plan "$name" "$action" "$detail"
  [ "$DRY" -eq 1 ] && return 0
  "$@" || echo "setup-env: step $name FAILED (non-fatal, session still starts)" >&2
}

LOG_D="${TMPDIR:-/tmp}/himmel-setup-logs"
build_step() {
  local name="$1" action="$2" detail="$3"; shift 4
  plan "$name" "$action" "$detail"
  [ "$DRY" -eq 1 ] && return 0
  mkdir -p "$LOG_D"
  local log="$LOG_D/$name.log" rc=0
  "$@" > "$log" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] && return 0
  local why="rc=$rc"; [ "$rc" -eq 124 ] && why="timed out (rc=124)"
  echo "step=$name FAILED $why (non-fatal, session still starts) log=$log" >&2
  tail -n 20 "$log" >&2
}

apt_install() {
  $TMO 120 apt-get install -y --no-install-recommends -o DPkg::Lock::Timeout=60 "$1" \
    || { $TMO 120 apt-get update -o Acquire::Retries=3 -o DPkg::Lock::Timeout=60 \
         && $TMO 120 apt-get install -y --no-install-recommends -o DPkg::Lock::Timeout=60 "$1"; }
}

for pkg in shellcheck at; do
  if have "$pkg"; then plan "$pkg" skip "present"; else run_step "$pkg" install "apt" -- apt_install "$pkg"; fi
done

if have pre-commit; then
  plan pre-commit skip "present"
else
  run_step pre-commit install "pip" -- $TMO 120 python3 -m pip install --disable-pip-version-check --break-system-packages pre-commit
fi

GL_VER=8.30.1
GL_SHA=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
gitleaks_install() {
  # shellcheck source=../lib/prim.sh
  . "$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/prim.sh" || return 1
  local d; d="$(tmpdir)" || return 1
  $TMO 120 curl -fsSL -o "$d/gl.tgz" "https://github.com/gitleaks/gitleaks/releases/download/v${GL_VER}/gitleaks_${GL_VER}_linux_x64.tar.gz" \
    && echo "$GL_SHA  $d/gl.tgz" | sha256sum -c - \
    && tar -xzf "$d/gl.tgz" -C "$d" gitleaks \
    && install -m 0755 "$d/gitleaks" /usr/local/bin/gitleaks
  local rc=$?; rm -rf "$d"; return "$rc"
}
if have gitleaks; then
  plan gitleaks skip "present"
else
  soft_step gitleaks install "v$GL_VER (release tarball, sha256-pinned)" -- gitleaks_install
fi

hooks_path=""
if have git && [ -e "$ROOT/.git" ]; then hooks_path="$(git -C "$ROOT" config --get core.hooksPath 2>/dev/null || true)"; fi
if [ ! -e "$ROOT/.git" ]; then
  plan git-hooks skip "not a git work tree"
elif [ -n "$hooks_path" ]; then
  plan git-hooks skip "core.hooksPath set ($hooks_path): hooks owned elsewhere, not installing"
elif [ -x "$ROOT/.git/hooks/pre-commit" ] && [ -x "$ROOT/.git/hooks/commit-msg" ] && [ -x "$ROOT/.git/hooks/pre-push" ]; then
  plan git-hooks skip "installed"
elif have pre-commit || [ "$DRY" -eq 1 ]; then
  # shellcheck disable=SC2016  # $1 is the sh -c positional arg
  soft_step git-hooks install "pre-commit install: pre-commit, commit-msg, pre-push" -- sh -c 'cd "$1" && pre-commit install --hook-type pre-commit --hook-type commit-msg --hook-type pre-push' sh "$ROOT"
else
  plan git-hooks skip "pre-commit absent"
fi

if [ -n "$PLUGINS" ]; then
  if have claude || [ "$DRY" -eq 1 ]; then
    soft_step plugins-marketplace add "$ROOT/marketplace" -- $TMO 120 claude plugin marketplace add "$ROOT/marketplace"
    IFS=, read -r -a plugin_list <<< "$PLUGINS"
    chain_floor_rc=0
    # shellcheck source=scripts/lib/claude-version.sh
    # shellcheck disable=SC1091
    . "${BASH_SOURCE[0]%/*}/../lib/claude-version.sh"
    chain_floor_check claude || chain_floor_rc=$?
    for p in "${plugin_list[@]}"; do
      case "$p" in
        ''|*[!a-z0-9-]*) plan "plugin:$p" skip "invalid name"; echo "setup-env: plugin name '$p' is invalid, skipped" >&2 ;;
        *) if [ "$p" = himmel-ops ] && { [ "$chain_floor_rc" -eq 1 ] || [ "$chain_floor_rc" -eq 2 ]; }; then
             plan "plugin:$p" skip "Claude Code is too old or unreadable"; echo "setup-env: plugin '$p' was not installed. $(chain_floor_message claude "run the cloud setup again")" >&2
           elif [ -d "$ROOT/marketplace/plugins/$p" ]; then
             soft_step "plugin:$p" install "$p@himmel" -- $TMO 120 claude plugin install "$p@himmel"
           else
             plan "plugin:$p" skip "not in marketplace/plugins"; echo "setup-env: plugin '$p' not in the marketplace, skipped" >&2
           fi ;;
      esac
    done
  else
    plan plugins skip "claude CLI absent in the setup VM"
  fi
fi

JIRA_DIR="$ROOT/scripts/jira"
if [ -f "$JIRA_DIR/dist/index.js" ]; then
  plan jira-dist skip "built"
else
  # shellcheck disable=SC2016  # $1/$2 are the sh -c positional args
  build_step jira-dist build "npm ci + tsc" -- sh -c 'cd "$1" && "$2" 150 npm ci --no-audit --no-fund && "$2" 60 npm run build' sh "$JIRA_DIR" "$TMO"
fi

OT="$ROOT/marketplace/plugins/obsidian-triage/tools"
if [ -d "$OT/node_modules" ]; then
  plan obsidian-deps skip "present"
elif [ -f "$OT/ensure-deps.sh" ] || [ "$DRY" -eq 1 ]; then
  build_step obsidian-deps install "ensure-deps.sh" -- $TMO 120 bash "$OT/ensure-deps.sh"
else
  plan obsidian-deps skip "no ensure-deps.sh in this tree"
fi

GV=""; GREF=""
while IFS= read -r line; do
  if [ -z "$GV" ] && [[ "$line" =~ GRAPHIFY_VERSION:-([0-9][0-9A-Za-z.+-]*)\} ]]; then GV="${BASH_REMATCH[1]}"; fi
  if [ -z "$GREF" ] && [[ "$line" =~ GRAPHIFY_FORK_REF:-([0-9a-f]{40})\} ]]; then GREF="${BASH_REMATCH[1]}"; fi
done < "$ROOT/scripts/lib/graphify-bin.sh" 2>/dev/null
GCUR=""
if have graphify; then
  GCUR="$("$TMO" 20 graphify --version 2>/dev/null | head -n 1 | grep -oE '[0-9]+(\.[0-9]+)+(\+himmel\.[0-9]+)?' | head -n 1)"
fi
if have graphify && { [ -z "$GV" ] || [ -z "$GCUR" ] || [ "$GCUR" = "$GV" ]; }; then
  plan graphify skip "present"
elif [ -z "$GV" ]; then
  plan graphify skip "no graphify pin in this tree"
elif [ -n "$GREF" ]; then
  GSPEC="graphifyy @ git+https://github.com/yotamleo-org/graphify@$GREF"  # env-literal-ok: the carried graphify fork
  build_step graphify install "$GSPEC (himmel fork, pip, no backend extra)" -- $TMO 180 python3 -m pip install --disable-pip-version-check --break-system-packages "$GSPEC"
else
  build_step graphify install "graphifyy==$GV (pip, no backend extra)" -- $TMO 180 python3 -m pip install --disable-pip-version-check --break-system-packages "graphifyy==$GV"
fi
if have graphify || [ "$DRY" -eq 1 ]; then
  # shellcheck disable=SC2016  # $1/$2 are the sh -c positional args
  build_step graphify-graph build "graphify update . (AST-only, in $ROOT)" -- sh -c 'cd "$1" && "$2" 180 graphify update .' sh "$ROOT" "$TMO"
else
  plan graphify-graph skip "graphify absent"
fi

cloud_qmd() { QMD_TIMEOUT_SECS="${QMD_TIMEOUT_SECS:-180}" "$BASH" "$ROOT/scripts/lib/qmd-bounded.sh" "$@"; }
qmd_index() {
  if [[ $'\n'"$qmd_cols" == *$'\n'"himmel "* ]]; then
    cloud_qmd collection remove himmel || return $?
  fi
  cloud_qmd collection add "$ROOT" --name himmel || return $?
  local cols
  cols="$(cloud_qmd collection list)" || return $?
  if [[ $'\n'"$cols" != *$'\n'"himmel "* ]]; then
    echo "setup-env: himmel collection missing after setup" >&2
    return 1
  fi
}
if have qmd; then
  plan qmd skip "present"
else
  build_step qmd install "qmd-bin.sh install (pinned fork, bun)" -- $TMO 180 bash "$ROOT/scripts/lib/qmd-bin.sh" install
fi
qmd_cols="$(QMD_TIMEOUT_SECS=30 cloud_qmd collection list 2>/dev/null)"
if [[ $'\n'"$qmd_cols" == *$'\n'"himmel "* ]]; then
  build_step qmd-index refresh "$ROOT --name himmel (BM25 only, no embed)" -- qmd_index
else
  build_step qmd-index add "$ROOT --name himmel (BM25 only, no embed)" -- qmd_index
fi

if [ "$failed" -ne 0 ]; then echo "setup-env: $failed step(s) failed" >&2; exit 1; fi

soft_step env-stamp record "scripts/cloud/check-env.sh --stamp" -- bash "$ROOT/scripts/cloud/check-env.sh" --stamp
echo "setup-env: done (dry-run=$DRY)" >&2
