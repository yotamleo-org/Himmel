#!/usr/bin/env bash
# evidence: shell-lint ignores escaped quotes, unquoted words and post-substitution literals in echo/printf diagnostics while still flagging a real flock call after a quoted # prim-ok string.
# verify: fix
# mutate: scripts/lint/shell-lint.sh::export PRIM_TMPDIR PRIM_LOCK PRIM_ATOMIC PRIM_CANON PRIM_PROBE
# not-shown: external ShellCheck (https://www.shellcheck.net/) diagnostics, skipped here so the driver isolates the quote-aware probe filter
# shellcheck disable=SC2016  # fixture bodies stay literal
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lint/shell-lint.sh ] || fail "no shell-lint.sh at this ref"

work="$(mktemp -d "${TMPDIR:?}/ev-6889.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$work"' EXIT

fix="$work/probe-quoting.sh"
{
    printf '%s\n' '#!/usr/bin/env bash'
    printf '%s\n' 'set -uo pipefail'
    printf '%s\n' 'echo "ERR: \"quoted\" flock not on PATH"'
    printf '%s\n' 'printf '\''%s\n'\'' "ERR: \"quoted\" flock unavailable"'
    printf '%s\n' 'echo "ERR: \\"; flock -x 9'
    printf '%s\n' 'echo flock unavailable'
    printf '%s\n' 'echo "$(date)" "flock unavailable"'
    printf '%s\n' 'printf '\''# prim-ok: example'\''; flock -x 9'
    printf '%s\n' 'printf '\''# prim-ok: example'\'''
    printf '%s\n' 'flock -x 9'
    printf '%s\n' 'echo "$(realpath "$1")" "flock unavailable"'
} > "$fix"

out="$(SHELL_LINT_SKIP_SHELLCHECK=1 bash scripts/lint/shell-lint.sh "$fix" 2>&1)"
rc=$?
printf '%s\n' "${out:-(no output)}" | sed 's/^/  /'

bad=""
[ "$rc" -eq 1 ] || bad="$bad exit-$rc"
for ln in 5 8 10; do
    grep -qF "[prim-lock] line $ln:" <<< "$out" || bad="$bad missed-lock-$ln"
done
grep -qF "[prim-canon] line 11:" <<< "$out" || bad="$bad missed-canon-11"
for ln in 3 4 6 7 11; do
    ! grep -qF "[prim-lock] line $ln:" <<< "$out" || bad="$bad false-lock-$ln"
done

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
