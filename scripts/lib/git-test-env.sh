#!/usr/bin/env bash
# scripts/lib/git-test-env.sh -- pin git settings for throwaway test fixtures.
git_test_env_repair() {
  local _count _i _keyname _valname _missing=-1 _bound

  if [ -z "${GIT_CONFIG_COUNT+set}" ]; then
    return 0
  fi

  case "${GIT_CONFIG_COUNT}" in
    ''|*[!0-9]*)
      printf 'WARN: GIT_CONFIG_COUNT is malformed (%s) -- unsetting the GIT_CONFIG block\n' \
        "$GIT_CONFIG_COUNT" >&2
      unset GIT_CONFIG_COUNT
      _i=0
      _bound=1000
      while [ "$_i" -lt "$_bound" ]; do
        _keyname="GIT_CONFIG_KEY_${_i}"
        _valname="GIT_CONFIG_VALUE_${_i}"
        if eval "[ \"\${${_keyname}+set}\" = set ]" || eval "[ \"\${${_valname}+set}\" = set ]"; then
          unset "$_keyname" "$_valname"
        else
          break
        fi
        _i=$(( _i + 1 ))
      done
      unset HIMMEL_GIT_TEST_ENV_PERF
      return 0
      ;;
    *)
      _count=$(( 10#${GIT_CONFIG_COUNT} ))
      ;;
  esac
  _i=0
  while [ "$_i" -lt "$_count" ]; do
    _keyname="GIT_CONFIG_KEY_${_i}"
    _valname="GIT_CONFIG_VALUE_${_i}"
    if ! eval "[ \"\${${_keyname}+set}\" = set ]" || ! eval "[ \"\${${_valname}+set}\" = set ]"; then
      _missing=$_i
      break
    fi
    _i=$(( _i + 1 ))
  done

  if [ "$_missing" -ge 0 ]; then
    printf 'WARN: GIT_CONFIG block corrupt -- GIT_CONFIG_COUNT=%s but index %s is missing its KEY or VALUE; truncating to GIT_CONFIG_COUNT=%s\n' \
      "$GIT_CONFIG_COUNT" "$_missing" "$_missing" >&2
    export GIT_CONFIG_COUNT="$_missing"
    _i=$_missing
    while [ "$_i" -lt "$_count" ]; do
      unset "GIT_CONFIG_KEY_${_i}" "GIT_CONFIG_VALUE_${_i}"
      _i=$(( _i + 1 ))
    done
    unset HIMMEL_GIT_TEST_ENV_PERF
  fi
  return 0
}

git_test_env_append() {
  local key="$1" value="$2" _n
  git_test_env_repair
  case "${GIT_CONFIG_COUNT:-}" in
    ''|*[!0-9]*)
      _n=0
      ;;
    *)
      _n=$(( 10#${GIT_CONFIG_COUNT} ))
      ;;
  esac
  export "GIT_CONFIG_KEY_${_n}=${key}"
  export "GIT_CONFIG_VALUE_${_n}=${value}"
  export GIT_CONFIG_COUNT=$(( _n + 1 ))
}

git_test_env_cleanup() {
  local _pid _dir
  [ -n "${_GIT_TEST_ENV_TEMPLATE_PID:-}" ] || return 0
  _pid=${BASHPID:-}
  [ -n "$_pid" ] || _pid=$(exec sh -c 'printf "%s" "$PPID"')
  [ "$_GIT_TEST_ENV_TEMPLATE_PID" = "$_pid" ] || return 0
  for _dir in "${_GIT_TEST_ENV_TEMPLATE_DIRS[@]}"; do
    if [ -d "$_dir" ] && [ ! -L "$_dir" ]; then
      chmod -R u+rwX "$_dir" || true
    fi
    rm -rf "$_dir" || true
  done
  unset _GIT_TEST_ENV_TEMPLATE_PID _GIT_TEST_ENV_TEMPLATE_DIRS
}

git_test_env_pin_perf() {
  git_test_env_repair
  [ "${HIMMEL_GIT_TEST_ENV_PERF:-0}" = "1" ] && return 0
  git_test_env_append core.fsync none
  git_test_env_append core.fsyncMethod batch
  local _tmpl_dir _pid
  # prim-ok: this sourced lib never installs a trap or sources a lib, and the himmel-git-empty-template. prefix is a scripts/tmp-reap.sh FAMILIES entry that tmpdir's prim. prefix would leave unreaped
  if _tmpl_dir=$(mktemp -d "${TMPDIR:-/tmp}/himmel-git-empty-template.XXXXXX" 2>/dev/null); then
    _pid=${BASHPID:-}
    [ -n "$_pid" ] || _pid=$(exec sh -c 'printf "%s" "$PPID"')
    if [ "${_GIT_TEST_ENV_TEMPLATE_PID:-}" != "$_pid" ]; then
      _GIT_TEST_ENV_TEMPLATE_PID=$_pid
      _GIT_TEST_ENV_TEMPLATE_DIRS=()
    fi
    _GIT_TEST_ENV_TEMPLATE_DIRS+=("$_tmpl_dir")
    git_test_env_append init.templateDir "$_tmpl_dir"
  else
    git_test_env_append init.templateDir ''
  fi
  export HIMMEL_GIT_TEST_ENV_PERF=1
}
