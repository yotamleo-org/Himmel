#!/usr/bin/env bash
# vault-status.sh — One-token health of the luna vault's commit
# path, for tick.sh's vault= field and chief-wait.sh's wake.
set -u

case "${1:-}" in
    -h|--help)
        cat <<'HELP'
vault-status.sh - is the notes vault being committed and pushed?

usage: vault-status.sh [--path]        --path prints the vault directory instead, empty for skip

Prints one of:
  ok
  STALL:<age>,<files>[,<reason>]  changed files wait too long: the automatic commit is stuck. To see
                                  why, run the vault's pre-commit hook by hand
  PUSH-LAG:<age>                  commits wait too long for their push
  skip                            no vault is set, or it is no repository
  unknown                         its state could not be read

env:  TICK_VAULT_DIR          the vault, or `none` for skip; without it the parent of HANDOVER_DIR
      TICK_VAULT_STALL_MIN    minutes before changed files are a stall (default 20)
      TICK_VAULT_PUSHLAG_MIN  minutes before unpushed commits are a lag (default 60)
exit: 0 for every answer
HELP
        exit 0 ;;
esac
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/timeout-bin.sh
. "$HERE/../../lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
# shellcheck source=../../lib/git-clean.sh
. "$HERE/../../lib/git-clean.sh"
git_env_scrub

want_path=0
[ "${1:-}" = "--path" ] && want_path=1

vault="${TICK_VAULT_DIR:-}"
if [ -z "$vault" ] && [ -z "${HANDOVER_DIR:-}" ] && . "$HERE/../../lib/load-dotenv.sh" 2>/dev/null; then
    load_dotenv --no-env HANDOVER_DIR || true
fi
if [ -z "$vault" ] && [ -n "${HANDOVER_DIR:-}" ]; then
    vault="$(cd "$HANDOVER_DIR/.." 2>/dev/null && pwd)" || vault=""
fi
case "$vault" in ''|none) vault="" ;; esac
if [ -n "$vault" ] && [ ! -e "$vault/.git" ]; then vault=""; fi

if [ "$want_path" -eq 1 ]; then printf '%s\n' "$vault"; exit 0; fi
if [ -z "$vault" ]; then printf 'skip\n'; exit 0; fi

g() { ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 10} git --no-optional-locks -C "$vault" "$@"; }
fmt_age() {
    local s="$1"
    [ "$s" -ge 0 ] 2>/dev/null || s=0
    if [ "$s" -ge 172800 ]; then printf '%sd' $((s / 86400))
    elif [ "$s" -ge 3600 ]; then printf '%sh' $((s / 3600))
    else printf '%sm' $((s / 60)); fi
}

now="$(date +%s)"
stall_min="${TICK_VAULT_STALL_MIN:-20}"; lag_min="${TICK_VAULT_PUSHLAG_MIN:-60}"
case "$stall_min" in ''|*[!0-9]*) stall_min=20 ;; esac
case "$lag_min" in ''|*[!0-9]*) lag_min=60 ;; esac
stall_min=$((10#$stall_min)); lag_min=$((10#$lag_min))

g rev-parse --git-dir >/dev/null 2>&1 || { printf 'unknown\n'; exit 0; }
staged="$(g diff --cached --name-only -z 2>/dev/null | tr '\0' '\n'; exit "${PIPESTATUS[0]}")" || { printf 'unknown\n'; exit 0; }
dirty="$(g diff --name-only -z 2>/dev/null | tr '\0' '\n'; exit "${PIPESTATUS[0]}")" || { printf 'unknown\n'; exit 0; }
idx="$(g rev-parse --path-format=absolute --git-path index 2>/dev/null)" || idx=""

files="$(printf '%s\n%s\n' "$staged" "$dirty" | sed '/^$/d' | sort -u)"
n=0; oldest=""
if [ -n "$files" ]; then
    while IFS= read -r f; do
        n=$((n + 1))
        m="$(stat -c %Y "$vault/$f" 2>/dev/null)" || m="$(stat -c %Y "$idx" 2>/dev/null)" || continue  # gnu-ok: chief kit is Linux-only
        if [ -z "$oldest" ] || [ "$m" -lt "$oldest" ]; then oldest="$m"; fi
    done <<EOF
$files
EOF
fi
if [ "$n" -gt 0 ] && [ -n "$oldest" ]; then
    age=$((now - oldest))
    if [ "$age" -ge $((stall_min * 60)) ]; then
        reason=""
        rf="$(g rev-parse --path-format=absolute --git-path vault-autosync-reason 2>/dev/null)" || rf=""  # swallow-ok: the reason is optional, STALL stays two-field without it
        if [ -n "$rf" ] && [ -f "$rf" ]; then
            reason="$(head -n 1 "$rf" 2>/dev/null | tr -d '\n' | tr -c 'A-Za-z0-9._/:+-' '_' | cut -c 1-120)"  # swallow-ok: the reason is optional, STALL stays two-field without it
        fi
        printf 'STALL:%s,%s%s\n' "$(fmt_age "$age")" "$n" "${reason:+,$reason}"
        exit 0
    fi
fi

g rev-parse --verify -q '@{u}' >/dev/null 2>&1; up_rc=$?
case "$up_rc" in 0|1) : ;; *) printf 'unknown\n'; exit 0 ;; esac
if [ "$up_rc" -eq 0 ]; then
    ahead="$(g log '@{u}..HEAD' --format=%ct 2>/dev/null)" || { printf 'unknown\n'; exit 0; }
    first="$(printf '%s\n' "$ahead" | tail -n 1)"
    if [ -n "$first" ]; then
        age=$((now - first))
        if [ "$age" -ge $((lag_min * 60)) ]; then printf 'PUSH-LAG:%s\n' "$(fmt_age "$age")"; exit 0; fi
    fi
fi
printf 'ok\n'
