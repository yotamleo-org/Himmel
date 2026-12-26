#!/usr/bin/env bash
# evidence: shell-lint ignores escaped quotes, unquoted words, case/if/while/until/cmdsub messages and real chained or closing-quote # prim-ok exemptions while still flagging raw flock after quoted # prim-ok strings.
# verify: fix
# mutate: scripts/lint/shell-lint.sh::export PRIM_LOCK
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
    printf '%s\n' 'flock -x 9 # swallow-ok: advisory # prim-ok: descriptor owned here'
    printf '%s\n' 'python3 -c '\'''
    printf '%s\n' 'x = 1'
    printf '%s\n' ''\'' "$1" && mv -f "$tmpfile" "$dest" # prim-ok: atomic rename after block'
    printf '%s\n' 'case "$x" in a) echo "flock unavailable" ;; esac'
    printf '%s\n' 'if echo "flock unavailable"; then :; fi'
    printf '%s\n' 'while printf '\''%s\n'\'' "flock unavailable"; do break; done'
    printf '%s\n' 'until echo "flock unavailable"; do break; done'
    printf '%s\n' 'msg="$(echo "flock unavailable")"'
    printf 'echo $\047couldn\\\047t open lock\047; flock -x 9\n'
    printf 'echo "\044(case "\044mode" in shared) flock -s 9 ;; esac)"\n'
    printf '%s\n' 'echo "$(printf '\''%s'\'' "text # prim-ok: example")"; flock -x 9'
    printf '%s\n' 'echo ${prefix} '\''realpath unavailable'\'''
    printf '%s\n' 'echo ${x:-$(realpath "$1")}'
} > "$fix"

out="$(SHELL_LINT_SKIP_SHELLCHECK=1 bash scripts/lint/shell-lint.sh "$fix" 2>&1)"
rc=$?
clean_out="${out//"$work/"/}"
clean_out="${clean_out//"$work"/<work>}"
clean_out="${clean_out//"${TMPDIR%/}/"/}"
printf '%s\n' "${clean_out:-(no output)}" | sed 's/^/  /'

not_found() { local rc=0; grep -qF "$1" <<< "$2" || rc=$?; [ "$rc" -eq 1 ]; }

bad=""
[ "$rc" -eq 1 ] || bad="$bad exit-$rc"
for ln in 5 8 10 21 22 23; do
    grep -qF "[prim-lock] line $ln:" <<< "$out" || bad="$bad missed-lock-$ln"
done
for ln in 11 25; do
    grep -qF "[prim-canon] line $ln:" <<< "$out" || bad="$bad missed-canon-$ln"
done
for ln in 3 4 6 7 11 12 16 17 18 19 20; do
    not_found "[prim-lock] line $ln:" "$out" || bad="$bad false-lock-$ln"
done
not_found "[prim-atomic] line 15:" "$out" || bad="$bad false-atomic-15"
not_found "[prim-canon] line 24:" "$out" || bad="$bad false-canon-24"

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
