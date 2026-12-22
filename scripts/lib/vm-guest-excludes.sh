#!/usr/bin/env bash
# vm-guest-excludes.sh — the ONE definition of what must not cross the host->guest
# boundary, and the assertion that a guest is clean.
#

VM_GUEST_SECRET_GLOBS='.env .env.* *.local.json'

VM_GUEST_LOOP_NAMES='.env .env.* .envrc .netrc .pypirc *.local.json *.pem *.key'
VM_GUEST_LOOP_PATHS='*/.aws/credentials */.ssh/*'
VM_GUEST_LOOP_NPMRC_ERE='(^|:)[[:space:]]*_(authToken|auth|password)[[:space:]]*=|//[^/[:space:]]*:[^/[:space:]]*@'

vm_guest_loop_refused_name() {
  local base="${1##*/}" g
  [ "$base" = .env.example ] && return 1
  set -f
  for g in $VM_GUEST_LOOP_NAMES; do
    # shellcheck disable=SC2254  # the glob is the pattern on purpose
    case "$base" in $g) set +f; return 0 ;; esac
  done
  for g in $VM_GUEST_LOOP_PATHS; do
    # shellcheck disable=SC2254  # the glob is the pattern on purpose
    case "/$1" in $g) set +f; return 0 ;; esac
  done
  set +f
  return 1
}

vm_guest_loop_npmrc_credential() {
  [ -f "$1" ] && [ ! -L "$1" ] && grep -Eq "$VM_GUEST_LOOP_NPMRC_ERE" "$1"
}

_vm_guest_loop_globs() {
  local g out=""
  set -f
  for g in $VM_GUEST_LOOP_NAMES; do out="$out-name '$g' -o "; done
  for g in $VM_GUEST_LOOP_PATHS; do out="$out-path '$g' -o "; done
  set +f
  printf "%s\\( -name '.npmrc' -exec grep -Eq '%s' {} \\; \\)" "$out" "$VM_GUEST_LOOP_NPMRC_ERE"
}

_vm_guest_inert_lanes_test() {
  local Q='\"' S=' *' id ids entry ere sq="'"
  id='(codex-exec|hermes-oneshot)'
  ids="(${Q}${id}${Q}(${S},${S}${Q}${id}${Q})*)?"
  entry="\\{${S}${Q}id${Q}${S}:${S}${Q}${id}${Q}${S},${S}${Q}probe${Q}${S}:${S}"
  entry="${entry}\\{${S}${Q}kind${Q}${S}:${S}${Q}(always|never)${Q}${S}\\}${S}\\}"
  ere="^${S}\\{${S}${Q}lanes${Q}${S}:${S}\\[${S}(${entry}(${S},${S}${entry})*)?${S}\\]"
  ere="${ere}(${S},${S}${Q}profileAllowlist${Q}${S}:${S}\\[${S}${ids}${S}\\]"
  ere="${ere}(${S},${S}${Q}profileAllowlistScope${Q}${S}:${S}\\[${S}${ids}${S}\\])?)?${S}\\}${S}"'\$'
  printf '%s' "-type f -path ${sq}*/scripts/lanes/lanes.local.json${sq} -size -3 -exec sh -c ${sq}tr \"\\n\\t\\r\" \"   \" <\"\$1\" | grep -Eq \"${ere}\"${sq} _ {} \;"   # pipefail-ok: emitted text for the guest's plain sh -c (no pipefail), stdin capped at 1 KiB by -size -3
}

vm_guest_tar_excludes() {
  (
    set -f
    for g in $VM_GUEST_SECRET_GLOBS; do printf '%s\n' "--exclude=$g"; done
  )
}

vm_guest_rsync_excludes() {
  printf '%s\n' '--include=.env.example'
  vm_guest_tar_excludes
}

vm_guest_quote_root() {
  local root="$1"
  case "$root" in
    ''|[!A-Za-z0-9._/~+]*|*[!A-Za-z0-9._/~+\ -]*)
      echo "vm_guest_scan_cmd: unsafe root '$root' (guest-path characters only; a space is allowed, not first)" >&2
      return 2 ;;
    *' '*)
      # shellcheck disable=SC2088  # the tilde is meant literally: the GUEST shell expands it
      case "$root" in
        '~/'*) printf "~/'%s'" "${root#'~/'}" ;;
        '~'*) echo "vm_guest_scan_cmd: unsafe root '$root' (a ~user root cannot contain a space)" >&2; return 2 ;;
        *) printf "'%s'" "$root" ;;
      esac ;;
    *) printf '%s' "$root" ;;
  esac
}

# shellcheck disable=SC2016  # literal guest-shell text: nothing may expand HERE
VM_GUEST_SCAN_FN_HEAD='_s() ( n=$(printf "\n_"); n=${n%_}; q="$1$n"; v=$n; r=; while [ -n "$q" ]; do x=${q%%"$n"*}; q=${q#*"$n"}; d=$(CDPATH= cd -P -- "$x" && pwd -P) || exit 1; case "$v" in *"$n$d$n"*) continue;; esac; v="$v$d$n"; if [ -n "$r" ]; then case "$d/" in //|/proc/*|/sys/*|/dev/*|/run/*|/usr/*|/bin/*|/sbin/*|/lib/*|/lib32/*|/lib64/*|/libx32/*|/etc/*|/boot/*|/snap/*|/var/*) printf "scan-skipped: %s\n" "$d" >&2; continue;; esac; fi; r=1; find -H "$d" -xdev \( '
# shellcheck disable=SC2016  # literal guest-shell text: nothing may expand HERE
VM_GUEST_SCAN_FN_TAIL=' \) ! -name '\''.env.example'\'' ! -type d -print || exit 1; k=$(find -H "$d" -xdev -type l ! -exec test -d {} \; -print) || exit 1; [ -z "$k" ] || printf '\''%s\n'\'' "$k" | while IFS= read -r y; do t=$(readlink -- "$y" 2>/dev/null; printf _); t=${t%_}; t=${t%"$n"}; if [ -z "$t" ]; then ok=0; else ok=1; cy="$y"; ct="$t"; hop=0; tsl=; while :; do case "$ct" in /*) a="$ct";; *) a="${cy%/*}/$ct";; esac; case "$a" in */) tsl=1;; esac; w=$(printf %s "$a" | LC_ALL=C wc -c); if [ $((w)) -ge 1024 ]; then ok=0; break; fi; b="/"; s=${a#/}; f=""; ch=; while [ -n "$s" ]; do e=${s%%/*}; case "$s" in */*) s=${s#*/};; *) s="";; esac; [ -z "$e" ] && continue; f="$b$e"; if [ ! -e "$f" ] && [ ! -L "$f" ]; then ok=1; f=""; break; fi; if [ ! -e "$f" ]; then hop=$((hop+1)); if [ "$hop" -ge 40 ]; then ok=0; f=""; break; fi; nt=$(readlink -- "$f" 2>/dev/null; printf _); nt=${nt%_}; nt=${nt%"$n"}; if [ -z "$nt" ]; then ok=1; f=""; break; fi; if [ -n "$s" ]; then ct="$nt/$s"; else ct="$nt"; fi; cy="$f"; ch=1; break; fi; if [ -n "$s" ] && { [ ! -d "$f" ] || [ ! -x "$f" ]; }; then ok=0; f=""; break; fi; b="$f/"; done; [ -n "$ch" ] && continue; [ -z "$f" ] && break; if [ -e "$f" ]; then if [ -n "$tsl" ] && [ ! -d "$f" ]; then ok=0; else ok=1; fi; break; fi; done; fi; if [ "$ok" = 1 ]; then printf "scan-skipped: %s\n" "$y" >&2; else printf "scan-unscanned: %s\n" "$y" >&2; exit 1; fi; done || exit 1; l=$(find -H "$d" -xdev -type l -exec test -d {} \; -print) || exit 1; [ -z "$l" ] || q="$q$l$n"; done ); '

vm_guest_scan_cmd() {
  local root="$1" prof="${2:-full}" globs q
  q=$(vm_guest_quote_root "$root") || return 2
  case "$prof" in
    full) globs="-name '.env' -o -name '.env.*' -o \( -name '*.local.json' ! \( $(_vm_guest_inert_lanes_test) \) \)" ;;
    env)  globs="-name '.env' -o -name '.env.*'" ;;
    loop) globs="$(_vm_guest_loop_globs)" ;;
    *) echo "vm_guest_scan_cmd: unknown profile '$prof' (full|env|loop)" >&2; return 2 ;;
  esac
  printf '%s%s%s_s %s' "$VM_GUEST_SCAN_FN_HEAD" "$globs" "$VM_GUEST_SCAN_FN_TAIL" "$q"
}

vm_guest_scan_hits() {
  local root="$1" out="$2" skipped
  skipped=$(printf '%s\n' "$out" | grep -c '^scan-skipped: ') || true
  if [ "${skipped:-0}" -gt 0 ]; then
    echo "vm_guest_scan: $root: secret scan did not follow $skipped nested link(s) (system tree, non-directory or dangling target)" >&2
  fi
  printf '%s\n' "$out" | grep -v -e '^scan-skipped: ' -e '^$' || true
}

vm_guest_scan() {
  local cmd out rc
  cmd=$(vm_guest_scan_cmd "$1" "${2:-full}") || return 2
  out=$(sh -c "$cmd" 2>&1); rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "vm_guest_scan: scan of $1 failed (find rc=$rc): $out" >&2
    return 1
  fi
  out=$(vm_guest_scan_hits "$1" "$out")
  [ -z "$out" ] && return 0
  printf '%s\n' "$out"
  return 1
}

vm_guest_assert_clean() {
  local runner="$1" root="$2" prof="${3:-full}" cmd out rc
  cmd=$(vm_guest_scan_cmd "$root" "$prof") || return 2
  out=$("$runner" "$cmd"); rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "REFUSING: could not scan the guest under $root for secrets (rc=$rc) — an unverified guest is not a clean guest" >&2
    return 1
  fi
  out=$(vm_guest_scan_hits "$root" "$out")
  if [ -n "$out" ]; then
    echo "REFUSING: secret-bearing files present on the guest under $root:" >&2
    printf '%s\n' "$out" | sed 's/^/  /' >&2
    return 1
  fi
  return 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
    excludes)
      case "${2:-}" in
        tar) vm_guest_tar_excludes ;;
        rsync) vm_guest_rsync_excludes ;;
        *) echo "usage: vm-guest-excludes.sh excludes tar|rsync" >&2; exit 2 ;;
      esac ;;
    scan)
      [ -n "${2:-}" ] || { echo "usage: vm-guest-excludes.sh scan <root> [full|env|loop]" >&2; exit 2; }
      vm_guest_scan "$2" "${3:-full}" ;;
    *) echo "usage: vm-guest-excludes.sh excludes tar|rsync | scan <root> [full|env|loop]" >&2; exit 2 ;;
  esac
fi
