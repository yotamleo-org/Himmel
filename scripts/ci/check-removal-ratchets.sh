#!/usr/bin/env bash
# scripts/ci/check-removal-ratchets.sh — a removal ratchet is a one-shot helper,
# never a suite and never wired into pre-commit or CI.
#
# A removal ratchet checks that a removed thing (a term, a file, a platform)
# stays removed. Run once by hand, it proves the removal; run forever, it only
# fails on unrelated work. Its one home is scripts/one-shot/: nothing there is a
# suite, so run-shell-tests.sh, impacted-suites and the `all` mode never run it.
#
# The key is a directory and a filename, never the script's shell text:
#   - a tracked test-no-*.sh anywhere is a removal ratchet named as a suite;
#   - a tracked test-*.sh under scripts/one-shot/ is a suite the runner discovers;
#   - a scripts/one-shot/ path with a suite-tiers.tsv row is a registered suite;
#   - a scripts/one-shot/ helper named (by basename) in .pre-commit-config.yaml
#     or a .github/workflows/ file is wired into a hook or a CI step;
#   - a scripts/one-shot/ helper with a `# selector: tree-scan` line is picked
#     by impacted-suites.
#
# Usage: check-removal-ratchets.sh [--root DIR]   (default: this repo)
# Exit codes: 0 clean; 1 one FAIL line per violation; 2 usage or git error.
set -uo pipefail
if [ "${1:-}" = "--staged" ]; then
    shift
    if _staged_names=$(git -c core.quotePath=false diff --cached --name-only --no-renames) \
        && [ -n "$_staged_names" ] && ! grep -Eq '^"|^(scripts/one-shot/|scripts/hooks/|scripts/ci/(suite-tiers\.tsv|check-removal-ratchets\.sh)$|\.pre-commit-config\.yaml$|\.github/workflows/)|(^|/)test-[^/]*\.sh$' <<< "$_staged_names"; then
        exit 0
    fi
fi

HELPERS=scripts/one-shot/
root="$(cd "$(dirname "$0")/../.." && pwd)"
if [ $# -gt 0 ]; then
  if [ "$1" != "--root" ] || [ $# -ne 2 ]; then
    echo "usage: $0 [--staged] [--root DIR]" >&2; exit 2
  fi
  root="$2"
fi

if ! tracked="$(git -C "$root" -c core.quotePath=false ls-files)"; then
  echo "check-removal-ratchets: git ls-files failed in $root" >&2; exit 2
fi

bad=0
flag() { printf 'FAIL %s\n' "$1"; bad=$((bad + 1)); }

names="$(printf '%s\n' "$tracked" | LC_ALL=C grep -E "^$HELPERS|(^|/)test-no-[^/]*\.sh\$")" || [ $? -eq 1 ] || {
  echo "check-removal-ratchets: cannot filter the file list in $root" >&2; exit 2
}

helpers=""
while IFS= read -r p; do
  [ -n "$p" ] || continue
  b="${p##*/}"
  case "$p" in
    "$HELPERS"*)
      case "$b" in
        test-*.sh) flag "test-*.sh under $HELPERS is a suite the runner discovers: $p" ;;
        *) helpers="$helpers$p
" ;;
      esac ;;
  esac
  case "$b" in
    test-no-*.sh) flag "removal ratchet named as a suite (test-no-*.sh): $p; move it to $HELPERS under another name, or delete it" ;;
  esac
done <<EOF
$names
EOF

tiers="$root/scripts/ci/suite-tiers.tsv"
if [ -r "$tiers" ]; then
  while IFS=$'\t' read -r p t _; do
    case "$p" in
      "$HELPERS"*) flag "one-shot helper has a suite-tiers row (tier $t): $p" ;;
    esac
  done < "$tiers"
else
  flag "cannot read $tiers"
fi

has() {
  grep -q"$1" -- "$2" "$3"; local rc=$?
  [ "$rc" -le 1 ] || flag "cannot read $3 (grep rc=$rc)"
  return "$rc"
}

wired="$(printf '%s\n' "$tracked" | grep -E '^(\.pre-commit-config\.yaml|\.github/workflows/[^/]+\.ya?ml)$')"
wired_paths=()
while IFS= read -r w; do
  [ -z "$w" ] || wired_paths+=("$root/$w")
done <<EOF
$wired
EOF
helper_paths=()
while IFS= read -r p; do
  [ -z "$p" ] || helper_paths+=("$root/$p")
done <<EOF
$helpers
EOF

nl='
'
listed() { case "$nl$1$nl" in *"$nl$2$nl"*) return 0 ;; esac; return 1; }
scanned="" scan_rc=0
if [ "${#helper_paths[@]}" -gt 0 ]; then
  scanned="$(grep -lx -- '# selector: tree-scan' "${helper_paths[@]}" 2>/dev/null)"; scan_rc=$? # swallow-ok: rc above 1 asks has() per file, which reports
fi

while IFS= read -r p; do
  [ -n "$p" ] || continue
  b="${p##*/}"
  if { [ "$scan_rc" -le 1 ] && listed "$scanned" "$root/$p"; } ||
     { [ "$scan_rc" -gt 1 ] && has x '# selector: tree-scan' "$root/$p"; }; then
    flag "one-shot helper carries '# selector: tree-scan': $p"
  fi
  [ "${#wired_paths[@]}" -gt 0 ] || continue
  hits="$(grep -lF -- "$b" "${wired_paths[@]}" 2>/dev/null)"; hit_rc=$? # swallow-ok: rc above 1 asks has() per file, which reports
  while IFS= read -r w; do
    [ -n "$w" ] || continue
    if { [ "$hit_rc" -le 1 ] && listed "$hits" "$root/$w"; } ||
       { [ "$hit_rc" -gt 1 ] && has F "$b" "$root/$w"; }; then
      flag "one-shot helper wired in $w: $p"
    fi
  done <<EOF
$wired
EOF
done <<EOF
$helpers
EOF

[ "$bad" -eq 0 ]
