# shellcheck shell=bash
# scripts/lib/qmd-bin.sh
#
# Resolver for the qmd CLI. qmd ships as a Claude plugin (path stub at
# ~/.claude/plugins/cache/qmd/qmd/<v>/bin/qmd) AND as a bun-installed
# binary (~/.bun/install/global/...). The plugin stub can reference a missing
# dist/cli/qmd.js and shadow the bun shim on $PATH, so plain `qmd` fails with:
#   error: Module not found "...claude/plugins/cache/qmd/.../dist/cli/qmd.js"
# Real terminals resolve qmd correctly; only Claude Code's Bash tool sees the
# broken plugin-cache PATH prepend. This helper picks the working invoker by
# preferring the canonical bun install when present, honoring BUN_INSTALL for
# relocated bun roots.
#
# scripts/lib/fix-qmd-stub.sh patches the broken plugin-cache stub at
# source, which fixes plain `qmd` for call sites that don't
# source this lib; this resolver stays as the consumer-side path until
# the upstream plugin fix is pulled.
#
# qmd installs from a local clone, never upstream
# `bun add -g @tobilu/qmd` -- that command EPERM-wedges on this project's
# machines (zombie `qmd mcp` stdio node processes hold locks) and bun blocks
# the postinstall script. The proven recipe (done by hand on the primary
# machine, now automated here): clone the repo to a stable dir, `bun install
# && bun run build` in the clone, then a symlink at ~/.bun/install/global/node_modules/@tobilu/qmd pointing
# at the clone -- bun's stock global shims then transparently serve the
# clone from the same path every other consumer (qmd_cmd, has_qmd, the
# fix-qmd-stub patched stub) already resolves. qmd_install() is idempotent:
# it detects an already-served install (global path already links to the
# clone AND the clone's HEAD is the pinned commit AND `qmd --version`
# reports >= QMD_FORK_MIN_VERSION) and skips.
#
# carries the `yotamleo-org/qmd` fork (formerly `yotamleo/qmd`) again -- two commits on top of
# tobi/qmd main 04e4dbd8 that make the bin/qmd launcher forward signals to
# its bun child (tobi/qmd#1030, fixing #1029). An existing clone whose origin
# is either known qmd remote (tobi/qmd, yotamleo-org/qmd or yotamleo/qmd, https) is re-pointed
# with `git remote set-url` -- no re-clone -- the next time qmd_install()
# runs, in either direction, so moving back to upstream is a pin change only.
# QMD_FORK_REPO/_REF/_DIR and the on-disk `qmd-fork` dir name are unchanged.
#
# PIN: the install ref is a FULL COMMIT SHA -- not a branch.
# A branch is a MUTABLE tracking ref; a force-push there would silently
# change what every future `qmd-bin.sh install` runs, with no reviewed repo
# change -- a supply-chain trust boundary on new-machine bootstrap (mirrors
# the graphify precedent, scripts/lib/graphify-bin.sh). The commit
# SHA is the only content-addressed, unmovable ref; a pin bump is a reviewed
# change to this file (moving it past tobi/qmd's current
# main). Repo/ref/clone-dir are overridable via QMD_FORK_REPO / QMD_FORK_REF
# / QMD_FORK_DIR for testing or a private mirror.
# qmd_register_collection() is the shared idempotent collection-
# registration helper used by setup.sh + adopt.sh. Executed directly
# (not sourced), this file also answers `install` on argv (see the CLI
# entry at the bottom) so a caller can run this ONE implementation as a
# subprocess instead of duplicating the clone/build/link recipe.

# qmd_cmd runs qmd under qmd_bounded (deadline kills the entire process tree).
# Resolver refusal: 2 invalid binary mapping, 10 egress or maintenance refusal, 127 no qmd.
# Named lib-dir var so the standalone-bundle closure walk follows this source.
# Pure parameter expansion: a hermetic probe PATH may carry no dirname.
_QMDBIN_LIB_DIR="${BASH_SOURCE[0]%/*}"
if ! command -v bun >/dev/null 2>&1 && [ -x "${BUN_INSTALL:-$HOME/.bun}/bin/bun" ]; then
  export PATH="${PATH:+$PATH:}${BUN_INSTALL:-$HOME/.bun}/bin"
fi
[ "$_QMDBIN_LIB_DIR" = "${BASH_SOURCE[0]}" ] && _QMDBIN_LIB_DIR=.
# shellcheck source=scripts/lib/qmd-bounded.sh
. "$_QMDBIN_LIB_DIR/qmd-bounded.sh"
# shellcheck source=scripts/lib/qmd-daemon-env.sh
. "$_QMDBIN_LIB_DIR/qmd-daemon-env.sh"  # t13b-ok: sources the key loader, starts nothing

_qmd_fork_repo() { printf '%s\n' "${QMD_FORK_REPO:-https://github.com/yotamleo-org/qmd.git}"; } # env-literal-ok: the carried qmd fork identity
_qmd_fork_ref() { printf '%s\n' "${QMD_FORK_REF:-f305d3f725e2610f28de6f98c1f47b2a7a4bd6b1}"; }
_qmd_fork_dir() { printf '%s\n' "${QMD_FORK_DIR:-$HOME/.himmel/qmd-fork}"; }
_qmd_is_known_origin() {
  case "${1%/}" in
    https://github.com/yotamleo-org/qmd.git | https://github.com/yotamleo-org/qmd) return 0 ;; # env-literal-ok: the carried qmd fork identity
    https://github.com/yotamleo/qmd.git | https://github.com/yotamleo/qmd) return 0 ;;
    https://github.com/tobi/qmd.git | https://github.com/tobi/qmd) return 0 ;;
    *) return 1 ;;
  esac
}
_qmd_fork_min_version() { printf '%s\n' "${QMD_FORK_MIN_VERSION:-2.6.3}"; }
_qmd_build_stamp() { printf '%s\n' "$(_qmd_fork_dir)/.himmel-build-ok"; }
_qmd_sqlite_binding() {
  local sqlite_dir platform_arch binding
  sqlite_dir="$(_qmd_fork_dir)/node_modules/better-sqlite3"
  binding="$sqlite_dir/build/Release/better_sqlite3.node"
  if [ -f "$binding" ]; then
    printf '%s\n' "$binding"
    return 0
  fi
  platform_arch="$(node -p "process.platform + '-' + process.arch" 2>/dev/null)" || return 1
  for binding in "$sqlite_dir/prebuilds/$platform_arch"*.node; do
    [ -f "$binding" ] || continue
    printf '%s\n' "$binding"
    return 0
  done
  return 1
}

_qmd_sqlite_binding_ok() {
  local probe probe_out old_node
  _QMD_BINDING_PROBE_ERR=""
  command -v node >/dev/null 2>&1 || return 0
  probe="$(_qmd_fork_dir)"
  if [ -f "$probe/bun.lock" ] && [ ! -f "$probe/package-lock.json" ] && command -v bun >/dev/null 2>&1 \
     && old_node="$(node -p 'Number(process.versions.node.split(".")[0]) < 22' 2>/dev/null)" && [ "$old_node" = true ]; then
    return 0
  fi
  probe="$probe/.himmel-binding-probe.cjs"
  printf "new (require('better-sqlite3'))(':memory:');\nconsole.log('qmd-binding-ok');\n" > "$probe" 2>/dev/null || return 1
  probe_out="$(node "$probe" 2>&1)"
  rm -f -- "$probe"
  if printf '%s\n' "$probe_out" | grep -q '^qmd-binding-ok$'; then
    return 0
  fi
  _QMD_BINDING_PROBE_ERR="$probe_out"
  if [ ! -f "$(_qmd_sqlite_binding)" ]; then
    _QMD_BINDING_PROBE_ERR="no binding found under build/Release or prebuilds/: $probe_out"
  fi
  return 1
}

qmd_install_hint() {
  local fork_dir ref global_dir
  fork_dir="$(_qmd_fork_dir)"
  ref="$(_qmd_fork_ref)"
  global_dir="$(_qmd_global_dir)"
  printf '%s\n' \
    "git clone $(_qmd_fork_repo) $fork_dir" \
    "(cd $fork_dir && git fetch origin $ref && git checkout $ref && bun install && bun run build)" \
    "link $fork_dir over $global_dir (ln -s) -- or re-run qmd_install"
}

_qmd_canonical_dir() {
  local real
  real="$(CDPATH='' cd -- "$1" 2>/dev/null && pwd -P)" || return 1
  [ -n "$real" ] || return 1
  printf '%s\n' "$real"
}

_qmd_global_points_to_fork() {
  local global_dir fork_dir g f
  global_dir="$(_qmd_global_dir)"
  fork_dir="$(_qmd_fork_dir)"
  [ -d "$global_dir" ] || return 1
  [ -d "$fork_dir" ] || return 1
  g="$(_qmd_canonical_dir "$global_dir")" || return 1
  f="$(_qmd_canonical_dir "$fork_dir")" || return 1
  [ -n "$g" ] && [ "$g" = "$f" ]
}

_qmd_version_ge() {
  local actual min a1 a2 a3 m1 m2 m3 _save_ifs
  actual="$(printf '%s' "$1" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1)"
  [ -n "$actual" ] || return 1
  min="$2"
  _save_ifs="$IFS"
  IFS=.
  # shellcheck disable=SC2086
  set -- $actual
  a1="$1"; a2="$2"; a3="$3"
  # shellcheck disable=SC2086
  set -- $min
  m1="$1"; m2="$2"; m3="$3"
  IFS="$_save_ifs"
  [ "$a1" -gt "$m1" ] 2>/dev/null && return 0
  [ "$a1" -lt "$m1" ] 2>/dev/null && return 1
  [ "$a2" -gt "$m2" ] 2>/dev/null && return 0
  [ "$a2" -lt "$m2" ] 2>/dev/null && return 1
  [ "$a3" -ge "$m3" ] 2>/dev/null
}

_qmd_is_link() {
  [ -L "$1" ]
}

_qmd_remove_link() {
  _QMD_LINK_ERR=$(rm -f -- "$1" 2>&1)
}

_qmd_link() {
  _QMD_LINK_ERR=$(ln -s -- "$1" "$2" 2>&1)
}

_qmd_backup_name() {
  local base="$1.pre-fork-backup" n
  if [ ! -e "$base" ]; then
    printf '%s\n' "$base"
    return 0
  fi
  n=1
  while [ -e "$base.$n" ]; do
    n=$((n + 1))
  done
  printf '%s\n' "$base.$n"
}

_qmd_prov_record() {
  local what="$1" prov_lib
  shift
  prov_lib="$(dirname "${BASH_SOURCE[0]}")/provenance.sh"
  [ -r "$prov_lib" ] || return 0
  # shellcheck source=scripts/lib/provenance.sh
  if ! ( . "$prov_lib" && prov_record "$@" ) >/dev/null 2>&1; then
    echo "  WARNING: could not record the $what in the provenance ledger (uninstall will keep it)." >&2
  fi
  return 0
}

_qmd_ensure_global_link() {
  local fork_dir global_dir global_parent backup=""
  fork_dir="$(_qmd_fork_dir)"
  global_dir="$(_qmd_global_dir)"
  global_parent="$(dirname -- "$global_dir")"

  if _qmd_global_points_to_fork; then
    return 0
  fi

  if ! mkdir -p -- "$global_parent" 2>/dev/null; then
    echo "  ERROR: could not create $global_parent (permissions?) - cannot link the fork." >&2
    return 1
  fi

  if [ -e "$global_dir" ] || [ -L "$global_dir" ]; then
    if _qmd_is_link "$global_dir"; then
      echo "  Removing stale link at $global_dir..."
      if ! _qmd_remove_link "$global_dir"; then
        echo "  ERROR: could not remove stale link at $global_dir${_QMD_LINK_ERR:+: $_QMD_LINK_ERR}" >&2
        return 1
      fi
    else
      backup="$(_qmd_backup_name "$global_dir")"
      echo "  Existing real directory at $global_dir - moving aside to $backup" >&2
      if ! mv -- "$global_dir" "$backup"; then
        echo "  ERROR: could not move aside existing $global_dir" >&2
        return 1
      fi
    fi
  fi

  if ! _qmd_link "$fork_dir" "$global_dir"; then
    echo "  ERROR: failed to link $global_dir -> $fork_dir${_QMD_LINK_ERR:+: $_QMD_LINK_ERR}" >&2
    if [ -n "$backup" ]; then
      if mv -- "$backup" "$global_dir"; then
        echo "  Restored the previous directory at $global_dir (no change applied)." >&2
      else
        echo "  ERROR: restore ALSO failed - your previous install is stranded at:" >&2
        echo "         $backup" >&2
        echo "         move it back by hand to: $global_dir" >&2
      fi
    fi
    return 1
  fi
  if [ -n "$backup" ]; then
    echo "  Note: previous @tobilu/qmd install preserved at $backup - uninstall.sh --purge-state puts it back when it removes the search tool."
  fi
  if [ -n "$backup" ] && ! { [ ! -e "$backup/.himmel-moved-aside" ] && [ ! -L "$backup/.himmel-moved-aside" ] && echo 'moved aside by himmel install' > "$backup/.himmel-moved-aside"; }; then
    echo "  WARNING: could not mark $backup - if uninstall leaves it there, move it back by hand." >&2
  fi
  return 0
}

_qmd_wrapper_path() {
  printf '%s\n' "$HOME/.local/bin/qmd"
}

_qmd_wrapper_text() {
  local lib="$1" fork_bin="$2"
  printf '#!/usr/bin/env bash\n'
  printf '# himmel-qmd-wrapper: v1 -- written by himmel scripts/lib/qmd-bin.sh qmd_install\n'
  printf 'LIB=%q\n' "$lib"
  printf 'FORK_BIN=%q\n' "$fork_bin"
  cat <<'WRAPPER'
if [ -r "$LIB" ]; then
WRAPPER
  # shellcheck disable=SC2016 # the wrapper's own $LIB is written literally
  printf '  . "$LIB"  # read-sink-ok: LIB is the install-time absolute path baked above, never argv or env\n'
  cat <<'WRAPPER'
  routed="$(_qmd_routed_binary "$@")" || exit $?
  _qmd_egress_ok "$@" || exit $?
  if [ -n "$routed" ]; then
    _qmd_parse_index "$@" || exit $?
    case "$index_arg" in */*.sqlite) export INDEX_PATH="$index_arg" ;; esac
    exec "$routed" "${qmd_args[@]}"
  fi
  _qmd_parse_index "$@" || exit $?
  case "$index_arg" in
    */*.sqlite) echo "qmd-bin: path-form --index requires an explicit binary mapping" >&2; exit 2 ;;
  esac
else
  echo "qmd: $LIB is missing - running without the egress gate and the provider key (re-run scripts/lib/qmd-bin.sh install)." >&2
fi
exec "$FORK_BIN" "$@"
WRAPPER
}

_qmd_ensure_wrapper() {
  local wrapper fork_bin lib tmp line2
  wrapper="$(_qmd_wrapper_path)"
  fork_bin="$(_qmd_fork_dir)/bin/qmd"
  lib="$(cd -P -- "$_QMDBIN_LIB_DIR" 2>/dev/null && pwd -P)/qmd-bin.sh" || return 1

  if [ -L "$wrapper" ]; then
    if ! [ "$wrapper" -ef "$fork_bin" ]; then
      echo "  WARNING: $wrapper is a symlink to something other than the qmd fork launcher - leaving it; bare qmd keeps sending no provider key." >&2
      return 1
    fi
  elif [ -e "$wrapper" ]; then
    { IFS= read -r _ && IFS= read -r line2; } <"$wrapper" 2>/dev/null || line2=""
    case "$line2" in
      '# himmel-qmd-wrapper: '*) ;;
      *)
        echo "  WARNING: $wrapper exists and is not himmel's - leaving it; bare qmd keeps sending no provider key." >&2
        return 1 ;;
    esac
  fi
  if ! mkdir -p -- "$(dirname -- "$wrapper")" 2>/dev/null; then
    echo "  WARNING: could not create $(dirname -- "$wrapper") - no qmd wrapper written." >&2
    return 1
  fi
  tmp="$wrapper.tmp.$$"
  if ! _qmd_wrapper_text "$lib" "$fork_bin" >"$tmp" 2>/dev/null \
     || ! chmod -- +x "$tmp" \
     || ! mv -f -- "$tmp" "$wrapper"; then
    rm -f -- "$tmp"
    echo "  WARNING: could not write the qmd wrapper at $wrapper." >&2
    return 1
  fi
  return 0
}

qmd_fork_served() {
  local ver head stamp
  _qmd_global_points_to_fork || return 1
  head="$(git -C "$(_qmd_fork_dir)" rev-parse HEAD 2>/dev/null)" || return 1
  [ "$head" = "$(_qmd_fork_ref)" ] || return 1
  stamp="$(cat "$(_qmd_build_stamp)" 2>/dev/null)" || return 1
  [ "$stamp" = "$(_qmd_fork_ref)" ] || return 1
  _qmd_sqlite_binding_ok || return 1
  ver="$(qmd_cmd --version 2>/dev/null)" || return 1
  _qmd_version_ge "$ver" "$(_qmd_fork_min_version)"
}

_qmd_record_pin_ref() {
  git -C "$(_qmd_fork_dir)" update-ref refs/remotes/origin/himmel-pin "$(_qmd_fork_ref)" 2>/dev/null \
    || echo "  WARNING: could not record the qmd pin ref in $(_qmd_fork_dir)." >&2
  return 0
}

qmd_install() {
  local fork_dir ref repo global_dir origin_url prebuild platform_arch
  local _qmd_fork_created=0

  fork_dir="$(_qmd_fork_dir)"
  ref="$(_qmd_fork_ref)"
  repo="$(_qmd_fork_repo)"
  global_dir="$(_qmd_global_dir)"

  if qmd_fork_served; then
    echo "  qmd fork already installed and served ($(qmd_cmd --version 2>/dev/null)) - skipping."
    _qmd_record_pin_ref
    _qmd_ensure_wrapper || true
    return 0
  fi

  [ -d "$fork_dir/.git" ] || _qmd_fork_created=1

  echo "Installing qmd fork ($repo@$ref)..."

  if ! command -v git >/dev/null 2>&1; then
    echo "  git not found - cannot clone the qmd fork." >&2
    return 1
  fi
  if ! command -v bun >/dev/null 2>&1; then
    echo "  bun not found - cannot build the qmd fork." >&2
    return 1
  fi

  if [ -d "$fork_dir/.git" ]; then
    origin_url="$(git -C "$fork_dir" remote get-url origin 2>/dev/null)"
    if [ "$origin_url" != "$repo" ]; then
      if _qmd_is_known_origin "$origin_url"; then
        echo "  $fork_dir origin is a known qmd remote ('$origin_url') - re-pointing to $repo."
        if ! git -C "$fork_dir" remote set-url origin "$repo"; then
          echo "  ERROR: could not update $fork_dir's origin to $repo." >&2
          return 1
        fi
      else
        echo "  WARNING: $fork_dir exists but its origin ('$origin_url') is not $repo - refusing to touch it." >&2
        echo "  Point QMD_FORK_DIR at a dedicated location, or fix the clone's origin remote." >&2
        return 1
      fi
    fi
    rm -f -- "$(_qmd_build_stamp)"
    if [ -n "$(git -C "$fork_dir" status --porcelain 2>/dev/null)" ] && [ "${QMD_FORK_FORCE:-0}" != "1" ]; then
      echo "  WARNING: $fork_dir has uncommitted changes - refusing to hard-reset it." >&2
      echo "  Commit/stash them, or re-run with QMD_FORK_FORCE=1 to discard them." >&2
      return 1
    fi
    echo "  qmd fork clone exists at $fork_dir - updating to $ref..."
    if ! ( cd "$fork_dir" \
           && git fetch origin "$ref" \
           && git checkout "$ref" \
           && git reset --hard "$ref" ); then
      echo "  ERROR: could not update the qmd fork clone to pinned commit $ref - refusing to build/serve unpinned contents." >&2
      return 1
    fi
  else
    if [ -e "$fork_dir" ]; then
      echo "  WARNING: $fork_dir exists but is not a git clone - refusing to touch it." >&2
      echo "  Point QMD_FORK_DIR at a dedicated location, or remove the directory yourself." >&2
      return 1
    fi
    if ! mkdir -p -- "$(dirname -- "$fork_dir")"; then
      echo "  ERROR: could not create $(dirname -- "$fork_dir")" >&2
      return 1
    fi
    if ! git init "$fork_dir" >/dev/null \
         || ! git -C "$fork_dir" remote add origin "$repo" \
         || ! git -C "$fork_dir" fetch --depth 1 origin "$ref" \
         || ! git -C "$fork_dir" checkout "$ref"; then
      echo "  qmd fork clone failed." >&2
      rm -rf -- "$fork_dir"
      return 1
    fi
  fi

  if [ "$(git -C "$fork_dir" rev-parse HEAD 2>/dev/null)" != "$ref" ]; then
    echo "  ERROR: $fork_dir HEAD is not the pinned commit $ref - refusing to build/serve it." >&2
    return 1
  fi
  _qmd_record_pin_ref

  echo "  Building qmd fork (bun install && bun run build)..."
  if ! ( cd "$fork_dir" && bun install && bun run build ); then
    echo "  WARNING: qmd fork build failed - continuing without qmd." >&2
    echo "  Manual: (cd $fork_dir && bun install && bun run build)" >&2
    return 1
  fi

  if command -v node >/dev/null 2>&1 && ! _qmd_sqlite_binding_ok; then
    platform_arch="$(node -p "process.platform + '-' + process.arch" 2>/dev/null)" || true
    if [ -n "$platform_arch" ]; then
      for prebuild in "$fork_dir/node_modules/better-sqlite3/prebuilds/$platform_arch"*.node; do
        [ -f "$prebuild" ] || continue
        echo "  WARNING: better-sqlite3 packaged binding not loadable under node ($platform_arch): $prebuild" >&2
        printf '    %s\n' "$_QMD_BINDING_PROBE_ERR" >&2
        return 1
      done
    fi
    echo "  Fetching better-sqlite3 native binding for node (bun blocks its postinstall)..."
    rm -f -- "$fork_dir/node_modules/better-sqlite3/build/Release/better_sqlite3.node"
    ( cd "$fork_dir/node_modules/better-sqlite3" && node ../prebuild-install/bin.js ) || true
    if ! _qmd_sqlite_binding_ok; then
      echo "  WARNING: better-sqlite3 native binding still not loadable under node - node-run qmd cannot open its index." >&2
      if [ -n "${_QMD_BINDING_PROBE_ERR:-}" ]; then
        # shellcheck disable=SC2001
        printf '%s\n' "$_QMD_BINDING_PROBE_ERR" | sed 's/^/    /' >&2
      fi
      echo "  Manual: (cd $fork_dir/node_modules/better-sqlite3 && node ../prebuild-install/bin.js)" >&2
      return 1
    fi
  fi

  local _qmd_link_created=1
  _qmd_global_points_to_fork && _qmd_link_created=0
  if ! _qmd_ensure_global_link; then
    echo "  WARNING: qmd fork built but could not be linked at $global_dir." >&2
    return 1
  fi
  if [ "$_qmd_link_created" = 1 ]; then
    _qmd_prov_record "qmd global symlink" create symlink "$global_dir" \
      --post-text "$fork_dir" --scope machine --class code \
      --row qmd-fork --writer qmd-bin.sh --field preexisted=false
  fi

  if qmd_cmd --version >/dev/null 2>&1; then
    if ! printf '%s\n' "$ref" > "$(_qmd_build_stamp)" 2>/dev/null; then
      echo "  WARNING: qmd fork verified but the build stamp could not be written." >&2
      return 1
    fi
    if [ "$_qmd_fork_created" = 1 ]; then
      _qmd_prov_record "qmd fork checkout" create file "$(_qmd_build_stamp)" \
        --pre-absent --post-file "$(_qmd_build_stamp)" --scope machine --class code \
        --row qmd-fork --writer qmd-bin.sh --field preexisted=false
    fi
    echo "  qmd fork installed and verified ($(qmd_cmd --version 2>/dev/null))."
    _qmd_ensure_wrapper || true
    return 0
  fi
  echo "  WARNING: qmd fork installed but --version still fails." >&2
  return 1
}

qmd_register_collection() {
  local path="$1" name="$2" list_out list_rc add_rc
  list_out=$(qmd_cmd collection list 2>&1)
  list_rc=$?
  if [ "$list_rc" -ne 0 ]; then
    echo "  WARNING: qmd collection list failed (rc=$list_rc) - skipping '$name' registration." >&2
    # shellcheck disable=SC2001
    echo "$list_out" | sed 's/^/    /' >&2
    return "$list_rc"
  fi
  if echo "$list_out" | awk -v name="$name" '($1 "") == (name "") { found = 1 } END { exit !found }'; then
    echo "  Collection '$name' already registered - skipping."
    return 0
  fi
  qmd_cmd collection add "$path" --name "$name"
  add_rc=$?
  if [ "$add_rc" -ne 0 ]; then
    echo "  WARNING: qmd collection add '$name' failed (rc=$add_rc) - continuing." >&2
    if [ "$add_rc" -eq 127 ]; then
      echo "  (rc=127 means scripts/lib/qmd-bin.sh resolver could not find qmd - install: $(qmd_install_hint))" >&2
    fi
    return "$add_rc"
  fi
  local token
  token=$( ( . "$(dirname "${BASH_SOURCE[0]}")/provenance-identity.sh" \
    && prov_identity_live collection "$(jq -nc --arg n "$name" '{kind:"collection",unit:$n}')" ) 2>/dev/null )
  case "$token" in
    *[!0-9a-f]*) token="" ;;
    *) [ "${#token}" -eq 64 ] || token="" ;;
  esac
  if [ -n "$token" ]; then
    _qmd_prov_record "qmd collection '$name'" register collection - \
      --unit "$name" --post-text "$token" --scope machine --class code \
      --row qmd-fork --writer qmd-bin.sh --field preexisted=false --field identity_v=1
  else
    echo "  WARNING: could not read back qmd collection '$name' - recording its path only." >&2
    _qmd_prov_record "qmd collection '$name'" register collection - \
      --unit "$name" --post-text "$path" --scope machine --class code \
      --row qmd-fork --writer qmd-bin.sh --field preexisted=false
  fi
  return 0
}

_qmd_bun_js() {
  local bun_root="${BUN_INSTALL:-$HOME/.bun}"
  echo "$bun_root/install/global/node_modules/@tobilu/qmd/dist/cli/qmd.js"
}

_qmd_global_dir() {
  local bun_root="${BUN_INSTALL:-$HOME/.bun}"
  echo "$bun_root/install/global/node_modules/@tobilu/qmd"
}

_qmd_local_cfg() {
  local d n
  d="$(pwd -P)" || return 1
  while :; do
    for n in index.yaml index.yml; do
      [ -e "$d/.qmd/$n" ] && { printf '%s\n' "$d/.qmd/$n"; return 0; }
    done
    [ "$d" = / ] && return 1
    d="${d%/*}"
    [ -n "$d" ] || d=/
  done
}

_qmd_parse_index() {
  local a take=0 take_index=0 i position index_position=-1 equals=0 canonical
  name=index; explicit=0; index_arg=""
  qmd_args=("$@")
  for ((position=0; position<$#; position++)); do
    a="${qmd_args[$position]}"
    if [ "$take" -eq 1 ]; then
      take=0
      [ "$take_index" -eq 1 ] && { name="$a"; explicit=1; index_position="$position"; equals=0; }
      continue
    fi
    take_index=0
    case "$a" in
      --) break ;;
      --index=*) name="${a#--index=}"; explicit=1; index_position="$position"; equals=1 ;;
      --index) take=1; take_index=1 ;;
      --context | --n | --min-score | --format | --collection | --filter | --name | --mask | --glob | --max-docs-per-batch | --max-batch-mb | --timeout | --l | --from | --max-bytes | --candidate-limit | --intent | --chunk-strategy | --port | --host) take=1 ;;
      --*) ;;
      -?*)
        i=1
        while [ "$i" -lt "${#a}" ]; do
          case "${a:$i:1}" in
            c | C | n | l) [ $((i + 1)) -eq "${#a}" ] && take=1; break ;;
          esac
          i=$((i + 1))
        done ;;
    esac
  done
  if [ "$take" -eq 1 ] && [ "$take_index" -eq 1 ]; then
    echo "qmd-bin: --index needs a name - qmd not started." >&2
    return 10
  fi
  index_arg="$name"
  case "$name" in
    */*.sqlite)
      canonical="$(python3 -I -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$name")" || return 10
      name="${canonical##*/}"; name="${name%.sqlite}"
      if [ "$equals" -eq 1 ]; then qmd_args[index_position]="--index=$name"
      else qmd_args[index_position]="$name"; fi ;;
  esac
  case "$name" in
    *[!A-Za-z0-9._-]* | '')
      echo "qmd-bin: --index name must match [A-Za-z0-9._-]+ - qmd not started." >&2
      return 10 ;;
  esac
}

_qmd_binary_map() {
  printf '%s\n' "${QMD_INDEX_BINARIES_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd/index-binaries.json}"
}

_qmd_routed_binary() {
  local map
  map="$(_qmd_binary_map)"
  [ -e "$map" ] || [ -L "$map" ] || return 0
  local name explicit index_arg idx local_cfg
  local -a qmd_args=()
  _qmd_parse_index "$@" || return $?
  idx="${INDEX_PATH:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/$name.sqlite}"
  case "$index_arg" in */*.sqlite) idx="$index_arg" ;; esac
  if [ "$explicit" -eq 0 ] && [ -n "${INDEX_PATH:-}" ]; then
    case "$INDEX_PATH" in
      "${XDG_CACHE_HOME:-$HOME/.cache}/qmd/"*.sqlite) name="${INDEX_PATH##*/}"; name="${name%.sqlite}" ;;
    esac
  fi
  if [ "$explicit" -eq 0 ] && local_cfg="$(_qmd_local_cfg)"; then
    idx="${local_cfg%/*}/index.sqlite"
    name=""
  fi
  python3 -I - "$map" "$name" "$idx" <<'PYMAP'
import json, os, sys
file, name, db = sys.argv[1:]
try:
    with open(file, encoding="utf-8") as fh:
        mapping = json.load(fh)
    if not isinstance(mapping, dict):
        raise ValueError("expected an object mapping index names or DB paths to binaries")
    key = next((key for key in (os.path.realpath(db), "default" if name == "index" else name, name)
                if key and key in mapping), None)
    if key is not None:
        target = mapping[key]
        if not isinstance(target, str) or not os.path.isabs(target) or not os.path.isfile(target) or not os.access(target, os.X_OK):
            raise ValueError(f"entry {key!r} must name an existing executable absolute path")
        print(target)
except (OSError, ValueError) as err:
    print(f"qmd-bin: fix {file}: {err}; qmd not started", file=sys.stderr)
    sys.exit(2)
PYMAP
}

_qmd_egress_ok() {
  local cfg idx gate name explicit index_arg local_cfg gcfg gidx rc=0 key to cont="" sd sf
  local -a qmd_args=()
  _qmd_parse_index "$@" || return $?
  gcfg="${QMD_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd}/$name.yml"
  gidx="${INDEX_PATH:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/$name.sqlite}"
  case "$index_arg" in */*.sqlite) gidx="$index_arg" ;; esac
  cfg="$gcfg"
  idx="$gidx"
  case "$index_arg" in
    */*.sqlite)
      if [ ! -f "$gcfg" ] || [ ! -r "$gcfg" ]; then
        echo "qmd-bin: path-form --index requires its readable named config $gcfg - qmd not started." >&2
        return 10
      fi ;;
    *) if [ "$explicit" -eq 1 ] && [ ! -f "$gcfg" ] && _qmd_local_cfg >/dev/null; then explicit=0; fi ;;
  esac
  if [ "$explicit" -eq 0 ] && local_cfg="$(_qmd_local_cfg)"; then
    cfg="$local_cfg"
    idx="${local_cfg%/*}/index.sqlite"
  fi
  local marker db canonical dir
  local -a markers=("${QMD_MAINTENANCE_MARKER:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/.maintenance.lock.marker}")
  for db in "$gidx" "$idx"; do
    case "$db" in */*) dir="${db%/*}" ;; *) dir=. ;; esac
    markers+=("$dir/.maintenance.marker")
    if [ -L "$db" ]; then
      canonical="$(python3 -I -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$db")" || return 10
      markers+=("${canonical%/*}/.maintenance.marker")
    fi
  done
  for marker in "${markers[@]}"; do
    if [ -e "$marker" ] || [ -L "$marker" ]; then
      echo "qmd-bin: maintenance active ($marker); qmd not started" >&2
      return 10
    fi
  done
  case "${QMD_EMBED_MODEL:-}${QMD_RERANK_MODEL:-}${QMD_GENERATE_MODEL:-}" in
    *[Oo][Pp][Ee][Nn][Aa][Ii]:*) : ;;
    *)
      [ -f "$cfg" ] || return 0
      local line found=1
      while IFS= read -r line || [ -n "$line" ]; do
        line="${line%%#*}"
        case "$line" in *[Oo][Pp][Ee][Nn][Aa][Ii]:* | *\\*) found=0; break ;; esac
      done <"$cfg"
      [ "$found" -eq 0 ] || return 0 ;;
  esac
  local sess_key="" have_sess=0 key_rc=0 key_trace=0
  case "$-" in *x*) key_trace=1 ;; esac
  set +x
  sess_key="${QMD_OPENAI_API_KEY:-}"
  if [ -n "$sess_key" ]; then have_sess=1; fi
  qmd_daemon_key_load "$cfg" || key_rc=$?  # t13b-ok: calls the key loader, starts nothing
  set +x
  if [ "$key_rc" -eq 11 ] && [ "$have_sess" -eq 1 ]; then
    QMD_OPENAI_API_KEY="$sess_key"
    export QMD_OPENAI_API_KEY
  fi
  sess_key=""
  if [ "$key_trace" -eq 1 ]; then set -x; fi
  if [ "$key_rc" -eq 10 ]; then
    echo "qmd-bin: $QMD_KEY_FILE_PATH holds the provider key but is readable by others - qmd not started (chmod 600 it)." >&2
    return 10
  elif [ "$key_rc" -eq 11 ] && [ "$have_sess" -eq 0 ]; then
    echo "qmd-bin: an OpenRouter config but no provider key - qmd not started. Put a QMD_OPENAI_API_KEY=... line (mode 0600) in $QMD_KEY_FILE_PATH." >&2
    return 10
  fi
  gate="$_QMDBIN_LIB_DIR/../qmd/qmd-jina-gate.mjs"
  if [ ! -f "$gate" ] || ! command -v node >/dev/null 2>&1; then
    echo "qmd-bin: a remote model is configured but the egress gate or node is missing - qmd not started." >&2
    return 10
  fi
  { cont="$(<"$cfg")"; } 2>/dev/null
  for sd in "${QMD_CONFIG_DIR:-$HOME/.config/qmd}" "${gcfg%/*}" "${cfg%/*}"; do
    for sf in "$sd"/*.yml; do
      [ -f "$sf" ] && { cont="$cont|$sf"; { cont="$cont$(<"$sf")"; } 2>/dev/null; }
    done
  done
  local dbsig
  dbsig="$(stat -c '%.9Y.%s' "$idx" "$idx-wal" 2>/dev/null)" || true
  [ -n "$dbsig" ] || dbsig="$(stat -f '%m.%z' "$idx" "$idx-wal" 2>/dev/null)" || true
  local glm="${CLAUDE_GLM_CONFIG_DIR:-$HOME/.config/claude-glm}" lists="" lf
  for lf in phi-roots egress-denylist; do
    [ -f "$glm/$lf" ] && { lists="$lists|$lf"; { lists="$lists$(<"$glm/$lf")"; } 2>/dev/null; }
  done
  case "$-" in *x*) key_trace=1 ;; *) key_trace=0 ;; esac
  set +x
  key="$cfg|$idx|$dbsig|$explicit|$(pwd -P)|${QMD_EMBED_MODEL:-}|${QMD_RERANK_MODEL:-}|${QMD_GENERATE_MODEL:-}|${QMD_OPENAI_BASE_URL:-}|${QMD_GATE_REQUIRE_KEY:-}|${QMD_OPENAI_API_KEY:-}|${JINA_API_KEY:-}|${JINA_API:-}|$glm|$lists|$cont"
  if command -v sha256sum >/dev/null 2>&1; then key="$(printf '%s' "$key" | sha256sum)"
  elif command -v shasum >/dev/null 2>&1; then key="$(printf '%s' "$key" | shasum -a 256)"
  else key=""; fi
  if [ "$key_trace" -eq 1 ]; then set -x; fi
  if [ -n "$key" ] && [ -n "${_QMDBIN_GATE_KEY:-}" ] && [ "$key" = "$_QMDBIN_GATE_KEY" ] && [ $((SECONDS - ${_QMDBIN_GATE_AT:-0})) -lt 30 ]; then
    return 0
  fi
  to="${QMD_GATE_TIMEOUT_SECS:-30}"
  case "$to" in '' | *[!0-9]* | 0* ) to=30 ;; esac
  if [ "$explicit" -eq 1 ]; then set -- "$gcfg" "$gidx"; else set -- --resolve "$gcfg" "$gidx"; fi
  if command -v timeout >/dev/null 2>&1; then
    timeout -k 5 "$to" node "$gate" "$@" >&2 || rc=$?
  else
    node "$gate" "$@" >&2 || rc=$?
  fi
  if [ "$rc" -eq 124 ]; then
    echo "qmd-bin: the egress gate timed out after ${to}s - qmd not started." >&2
    return 10
  elif [ "$rc" -ne 0 ]; then
    echo "qmd-bin: EGRESS REFUSED - qmd not started; see docs/internals/egress-matrix.md." >&2
    return 10
  fi
  _QMDBIN_GATE_KEY="$key"
  _QMDBIN_GATE_AT=$SECONDS
}

qmd_cmd() {
  local bun_qmd routed name explicit index_arg
  local -a qmd_args=()
  routed="$(_qmd_routed_binary "$@")" || return $?
  _qmd_egress_ok "$@" || return $?
  _qmd_parse_index "$@" || return $?
  if [ -n "$routed" ]; then
    case "$index_arg" in
      */*.sqlite) INDEX_PATH="$index_arg" qmd_bounded "$(qmd_timeout_secs)" "$routed" "${qmd_args[@]}" ;;
      *) qmd_bounded "$(qmd_timeout_secs)" "$routed" "$@" ;;
    esac
    return $?
  fi
  case "$index_arg" in
    */*.sqlite) echo "qmd-bin: path-form --index requires an explicit binary mapping" >&2; return 2 ;;
  esac
  bun_qmd="$(_qmd_bun_js)"
  if [ -f "$bun_qmd" ] && command -v bun >/dev/null 2>&1; then
    qmd_bounded "$(qmd_timeout_secs)" bun "$bun_qmd" "$@"
  elif command -v qmd >/dev/null 2>&1; then
    qmd_bounded "$(qmd_timeout_secs)" qmd "$@"
  else
    echo "qmd-bounded: qmd not found on PATH" >&2
    return 127
  fi
}

_qmd_abs_path() {
  local p="$1" d b
  case "$p" in
    /) printf '/\n'; return 0 ;;
  esac
  d="$(dirname -- "$p")"
  b="$(basename -- "$p")"
  d="$(CDPATH='' cd -- "$d" 2>/dev/null && pwd -P)"
  if [ -z "$d" ]; then
    case "$1" in
      /*) printf '%s\n' "$1"; return 0 ;;
      *)  return 1 ;;
    esac
  fi
  printf '%s/%s\n' "${d%/}" "$b"
}

qmd_pinned_invocation() {
  local bun_qmd bun_abs qmd_abs js_abs routed map name explicit index_arg
  local -a qmd_args=()
  map="$(_qmd_binary_map)"
  if [ -e "$map" ] || [ -L "$map" ]; then
    _qmd_parse_index "$@" || return $?
  fi
  if { [ "$#" -eq 0 ] || [[ "${index_arg:-}" == */*.sqlite ]]; } && { [ -e "$map" ] || [ -L "$map" ]; }; then
    bun_abs="$(_qmd_abs_path "$(command -v bash)")" || return 127
    js_abs="$(_qmd_abs_path "$_QMDBIN_LIB_DIR/qmd-bin.sh")" || return 127
    printf '%s\n%s\n' "$bun_abs" "$js_abs"
    return 0
  fi
  routed="$(_qmd_routed_binary "$@")" || return $?
  if [ -n "$routed" ]; then printf '%s\n' "$routed"; return 0; fi
  bun_qmd="$(_qmd_bun_js)"
  if [ -f "$bun_qmd" ] && bun_abs="$(command -v bun 2>/dev/null)"; then
    bun_abs="$(_qmd_abs_path "$bun_abs")" || return 127
    js_abs="$(_qmd_abs_path "$bun_qmd")" || return 127
    printf '%s\n%s\n' "$bun_abs" "$js_abs"
    return 0
  fi
  if qmd_abs="$(command -v qmd 2>/dev/null)"; then
    qmd_abs="$(_qmd_abs_path "$qmd_abs")" || return 127
    printf '%s\n' "$qmd_abs"
    return 0
  fi
  return 127
}

qmd_bin_desc() {
    if [ -n "${QMD_JS:-}" ]; then
        printf '%s %s' "${QMD_BIN:-}" "${QMD_JS:-}"
    else
        printf '%s' "${QMD_BIN:-}"
    fi
}

has_qmd() {
  local bun_qmd
  bun_qmd="$(_qmd_bun_js)"
  if [ -f "$bun_qmd" ] && command -v bun >/dev/null 2>&1; then
    return 0
  fi
  command -v qmd >/dev/null 2>&1
}

has_index() {
  local out
  out=$(qmd_cmd collection list 2>/dev/null) || return 1
  [ -n "$(printf '%s' "$out" | tr -d '[:space:]')" ]
}

qmd_output_is_busy() {
  case "$1" in
    *SQLITE_BUSY* | *"database is locked"*) return 0 ;;
  esac
  return 1
}

qmd_collection_indexes() {
  python3 -I "$_QMDBIN_LIB_DIR/qmd-collection-files.py" \
    --config "${QMD_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd}/index.yml" "$@"
}

if [ "${BASH_SOURCE[0]:-}" = "${0:-}" ]; then
  case "${1:-}" in
    install) qmd_install ;;
    fork-served) qmd_fork_served ;;
    has-index) has_index ;;
    *)
      map="$(_qmd_binary_map)"
      if [ -e "$map" ] || [ -L "$map" ]; then
        qmd_cmd "$@"
      else
        echo "Usage: bash scripts/lib/qmd-bin.sh install|fork-served|has-index" >&2
        exit 2
      fi ;;
  esac
fi
