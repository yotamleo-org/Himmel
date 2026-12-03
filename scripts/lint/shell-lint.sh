#!/usr/bin/env bash
# shellcheck disable=SC2089,SC2090
# shell-lint.sh — Pre-emptive advisory shell lint.
#
# Runs shellcheck plus advisory byte/regex portability checks (errexit leak, POSIX-ERE classes, mktemp template, bash-3.2 constructs, GNU-only
# flags, echo -e/-n) BEFORE the commit attempt, so the autonomous loop fixes
# issues instead of bouncing off the real pre-commit gate mid-run. The
# authoritative gate (.pre-commit-config.yaml) stays the source of truth and is
# UNCHANGED — this is additive and runs earlier. Advisory: it reports findings
# and exits non-zero if any are found; it never modifies files.
#
# Usage:
#   bash scripts/lint/shell-lint.sh [FILE...]   # lint the named shell files
#   bash scripts/lint/shell-lint.sh --staged    # lint staged shell files (git)
#   bash scripts/lint/shell-lint.sh --changed BASE..HEAD   # lint shell files changed in a git range
#   bash scripts/lint/shell-lint.sh --baseline FILE [...]  # accept findings up to FILE's per-file counts
#   bash scripts/lint/shell-lint.sh --baseline FILE --write-baseline [...]  # (re)write FILE from the findings
#   bash scripts/lint/shell-lint.sh --help
#
# Checks:
#   [parse]       the file does not parse (`bash -n`). A hook file is LIVE the
#                 instant it is written, so a parse error denies EVERY command
#                 fleet-wide before any commit gate can run. The commonest cause
#                 is an apostrophe in prose inside a single-quoted awk/sed/perl
#                 program (`# it's the entry point`) — it ends the shell string
#                 early.
#   [quote-break] an apostrophe that TERMINATED a single-quoted awk/sed/perl
#                 program body: the closing quote is immediately followed by a
#                 word character, the signature of prose (`it's`, `don't`)
#                 rather than an intended end-of-program. Catches the same class
#                 as [parse] in the case where the file still happens to parse
#                 (the stray quote re-balanced) but awk receives a TRUNCATED
#                 program.
#   [errexit]     `set -e` / `-eu` / `-euo` / `-o errexit` — errexit leaks into a
#                 sourcing shell; himmel convention is `set -uo pipefail`.
#   [shellcheck]  batched locally, or run by the dedicated ShellCheck hook when SHELL_LINT_SKIP_SHELLCHECK=1.
#   [regex-class] \s / \d / \w in a grep -E / egrep / sed -E / sed -e pattern —
#                 POSIX ERE has no such classes (they match a literal letter).
#   [mktemp]      `mktemp` / `mktemp -d` with no template arg (BSD/macOS needs one).
#   [bash32]      bash 4+ constructs (declare -A, mapfile/readarray, ${var,,}/
#                 ${var^^}, |&, &>>; a $(case ... in arm) without its leading
#                 paren) — not 3.2-safe, the macOS default.
#   [gnu-flag]    GNU-only flags (sed -i no-suffix, date -d, readlink -f, grep -P,
#                 stat -c) without a same-line BSD fallback; exempt via
#                 `# gnu-ok: <reason>`.
#   [echo-e]      `echo -e` / `echo -n` — non-portable; use printf.
#   [prim-tmpdir] `mktemp -d` in a non-test script: use `tmpdir` from scripts/lib/prim.sh.
#   [prim-lock]   a `mkdir` lock directory or a raw `flock`: use `with_lock`.
#   [prim-atomic] `mv` of a tmp variable into place or `sed -i`: use `atomic_write`.
#   [prim-canon]  `readlink -f` / `realpath`: use `canon_path`.
#                 The four [prim-*] tags skip test-* files, tests/ and fixtures/ paths and
#                 prim.sh / canon-path.sh themselves; exempt a line (or the one above) with
#                 `# prim-ok: <reason>`.
#   [octal-arith] a variable assigned from `date +%m|%d|%H|%M|%S|%j|%U|%V|%W`
#                 (or a `cut` of such a value) that later appears inside
#                 $(( )), (( )) or `let` without 10# normalization — a leading
#                 zero (08, 09) is octal there and errors. Normalize with
#                 $((10#$var)). A single-bracket [ "$m" -gt 5 ] is decimal and
#                 never flagged. Exempt via a same-line `# octal-ok: <reason>`.
#   [kill-after]  a soft kill, then a bare fixed `sleep <n>`, then `kill -9`/`-KILL`
#                 (on consecutive code lines, or all on one line). The grace is
#                 wall-clock: on a loaded runner the process has not settled when
#                 the KILL lands, so the cleanup it was trapping never runs. Poll
#                 `kill -0` against a bounded deadline instead. Exempt via
#                 `# kill-after-ok: <reason>` on the sleep or the KILL line.
#
# Baseline: rows of `path<TAB>tag<TAB>count`. A (file, tag) with at most `count`
# findings is accepted; one above it reports every finding of that tag in the
# file, so the gate lands green and refuses only NEW findings. [parse]
# is never baselined.
# Growth: under --staged / --changed the baseline may not grow silently. A row above
# its count at the base ref (HEAD, or the left side of the range), or a new row,
# fails unless the row carries a 4th column holding a reason. A row that follows a
# renamed file inherits the old row's count. [prim-*] growth only warns.
#
# Exit: 0 = clean, 1 = findings, 2 = usage error.
# bash 3.2-safe; shellcheck-clean; cross-platform (macOS / Linux).

set -uo pipefail

# Resolve sibling helpers (hook-parse-check.sh) relative to this script, not cwd.
LINT_DIR="$(cd "$(dirname "$0")" && pwd)"

usage() {
    # Print only the contiguous header doc block (stop at the first non-# line),
    # so inline implementation comments never leak into --help.
    awk 'NR==1{next} /^#/{sub(/^# ?/,""); print; next} {exit}' "$0"
}

# ── Advisory portability patterns (CR-learnings tuning)
# POSIX ERE throughout (no \s/\d/\w, no PCRE); bash 3.2-safe. Lines are scanned
# as-is (full-line comments excluded by _grep_hits); a construct inside a heredoc
# body or quoted string may still match — these checks are advisory, never a gate.

# grep -E / egrep / sed -E / sed -e invocation; check 1 then looks for a PCRE
# class escape (\s \d \w) on the same line.
REGEX_CLASS_CMD='(^|[^[:alnum:]_-])(grep[[:space:]]+-[A-Za-z]*E|egrep|sed[[:space:]]+(-[A-Za-z]*E|-[A-Za-z]*e))'
PCRE_CLASS='\\[sdw]'

# mktemp / mktemp -d with NO template arg (next token is a shell terminator or
# end-of-line, not a path). Templated forms (mktemp x.XXXX, mktemp "$x",
# mktemp -d -t p) skip — a following quote opens a template argument, so '"' is
# intentionally NOT a terminator; the close-paren ')' still covers "$(mktemp)".
MKTEMP_NOARG='(^|[^[:alnum:]_-])mktemp([[:space:]]+-[A-Za-z]+)*[[:space:]]*($|\)|\||&|;)'

# bash 4+ constructs. |& and &>> are matched only in operator position
# (whitespace-bounded) so the same tokens inside a regex char-class or quoted
# string ([;|&()], "&>>") are not false positives.
BASH32='(^|[^[:alnum:]_])(declare[[:space:]]+-[A-Za-z]*A[A-Za-z]*|mapfile|readarray)([^[:alnum:]_]|$)|\$\{[A-Za-z_][A-Za-z0-9_]*,,|\$\{[A-Za-z_][A-Za-z0-9_]*\^\^|[[:space:]]\|&[[:space:]]|[[:space:]]&>>|\$\(case[[:space:]].*[[:space:]]in[[:space:]]+[^[:space:](]'

# GNU-only flags. Portable code pairs them with a BSD alt on the same line
# (stat -f for stat -c, date -[vrj] for date -d); check 5 excludes those, then
# honors '# gnu-ok:'.
GNU_FLAG_PAT='(^|[^[:alnum:]_-])(sed[[:space:]]+-i([[:space:]]|$)|date[[:space:]]+(-d|--date)|readlink[[:space:]]+-f|grep[[:space:]]+-[A-Za-z]*P|stat[[:space:]]+(-c|--format))'

# echo -e / echo -n (and combined short flags such as -ne / -en).
ECHO_FLAG='(^|[^[:alnum:]_-])echo[[:space:]]+-[A-Za-z]*[en][A-Za-z]*'

# Ad-hoc forms of the scripts/lib/prim.sh primitives. A lock word must sit in the
# FIRST mkdir operand, so `mkdir -p "$d/locks"` is not a lock.
PRIM_TMPDIR='(^|[^[:alnum:]_-])mktemp[[:space:]]+(-[A-Za-z]*d|-[A-Za-z]+[[:space:]]+-d)'
PRIM_LOCK='(^|[^[:alnum:]_-])mkdir[[:space:]]+["'"'"']?[^-"'"'"'|;&[:space:]][^|;&[:space:]]*[Ll][Oo][Cc][Kk]|(^|[^[:alnum:]_./-])flock[[:space:]]'
PRIM_ATOMIC='(^|[^[:alnum:]_-])(mv[[:space:]]+(-[A-Za-z]+[[:space:]]+)*["'"'"']?\$[{]?[A-Za-z_]*([Tt][Mm][Pp]|[Tt][Ee][Mm][Pp])|sed[[:space:]]+-i)'
PRIM_CANON='(^|[^[:alnum:]_-])(readlink[[:space:]]+-f|realpath)([[:space:]]|$)'
# A probe for the tool (`command -v flock`) is not a use of it.
PRIM_PROBE='(^|[^[:alnum:]_./-])(command[[:space:]]+-v|type|which)[[:space:]]+(flock|realpath|mktemp)($|[[:space:];&|()<>])'
# Literal echo/printf arguments are messages, not calls; keep expansions visible.
PRIM_MESSAGE="(^|[;&|({[:space:]])(echo|printf)([[:space:]]+(-v[[:space:]]+[[:alpha:]_][[:alnum:]_]*|--|-[[:alpha:]]+))*([[:space:]]+(\"[^\"\$\`]*\"|'[^']*'))+"

STAGED=0
CHANGED=""
BASELINE=""
WRITE_BASELINE=0
BASE_TEXT=""
BASE_REL=""
STAGED_FILES=""
EXPLICIT=0         # 1 once any explicit file path is given
FILES=""           # newline-separated (bash 3.2-safe; avoids array edge cases)
while [ $# -gt 0 ]; do
    case "$1" in
        --staged) STAGED=1; shift ;;
        --changed) [ $# -ge 2 ] || { printf 'shell-lint: --changed needs a git range\n' >&2; exit 2; }
                   CHANGED="$2"; shift 2 ;;
        --baseline) [ $# -ge 2 ] || { printf 'shell-lint: --baseline needs a file\n' >&2; exit 2; }
                    BASELINE="$2"; shift 2 ;;
        --write-baseline) WRITE_BASELINE=1; shift ;;
        --help|-h) usage; exit 0 ;;
        --) shift; while [ $# -gt 0 ]; do FILES="$FILES$1"$'\n'; EXPLICIT=1; shift; done ;;
        -*) printf 'shell-lint: unknown option: %s\n' "$1" >&2; exit 2 ;;
        *) FILES="$FILES$1"$'\n'; EXPLICIT=1; shift ;;
    esac
done

if [ "$WRITE_BASELINE" -eq 1 ] && [ -z "$BASELINE" ]; then
    printf 'shell-lint: --write-baseline needs --baseline FILE\n' >&2; exit 2
fi
if [ -n "$BASELINE" ] || [ "$STAGED" -eq 1 ] || [ -n "$CHANGED" ]; then
    command -v git >/dev/null 2>&1 || { printf 'shell-lint: --staged/--changed/--baseline need git on PATH\n' >&2; exit 2; }
    # git diff yields REPO-ROOT-relative paths; resolve them against the
    # toplevel so --staged works from any subdirectory (a worktree-relative cwd
    # would otherwise silently drop every path → a false "clean" before a commit).
    _root="$(git rev-parse --show-toplevel 2>/dev/null)"
    [ -n "$_root" ] || { printf 'shell-lint: not inside a git work tree\n' >&2; exit 2; }
fi
if [ -n "$BASELINE" ] && [ "$WRITE_BASELINE" -eq 0 ]; then
    [ -f "$BASELINE" ] || { printf 'shell-lint: baseline file not found: %s\n' "$BASELINE" >&2; exit 2; }
    BASE_TEXT="$(cat "$BASELINE")" || { printf 'shell-lint: cannot read baseline: %s\n' "$BASELINE" >&2; exit 2; } # read-sink-ok: baseline path is operator/CI-supplied via the hook or workflow command line, never agent input; only counted, never executed
    case "$BASELINE" in
        /*) BASE_REL="${BASELINE#"$_root"/}"; [ "$BASE_REL" != "$BASELINE" ] || BASE_REL="" ;;
        *) BASE_REL="$(git rev-parse --show-prefix)${BASELINE#./}" ;;
    esac
    # --staged judges the commit, so the baseline it reads is the indexed one, not an unstaged edit
    if [ "$STAGED" -eq 1 ] && [ -n "$BASE_REL" ]; then
        BASE_TEXT="$(git show ":$BASE_REL" 2>/dev/null)" || BASE_TEXT=""
    fi
fi

if [ "$STAGED" -eq 1 ] || [ -n "$CHANGED" ]; then
    merge_file=$(git -C "$_root" rev-parse --absolute-git-dir) || exit 2
    if [ "$STAGED" -eq 1 ] && [ -f "$merge_file/MERGE_HEAD" ]; then
        . "$LINT_DIR/../lib/staged-net-diff.sh" || exit 2
        _merge_paths() (
            cd "$_root" || exit 2
            staged_merge_paths "$merge_file/MERGE_HEAD" || exit 2
            for path in ${STAGED_NET_PATHS[@]+"${STAGED_NET_PATHS[@]}"}; do printf '%s\0' "$path"; done
        )
    fi
    _git_changed() {
        cd "$_root" || return 2
        if [ "$STAGED" -eq 0 ]; then
            git diff -z --name-only --diff-filter=ACMR "$CHANGED" --
        elif [ -f "$merge_file/MERGE_HEAD" ]; then
            _merge_paths
        else
            git diff --cached -z --name-only --diff-filter=ACMR
        fi
        printf 'rc=%s' "$?"
    }
    _rc=""
    while IFS= read -r -d '' _f || { _rc="$_f"; false; }; do
        case "$_f" in *$'\n'*) printf 'shell-lint: newline in changed path\n' >&2; exit 2 ;; esac
        if [ "$STAGED" -eq 1 ]; then
            STAGED_FILES="$STAGED_FILES$_f"$'\n'
        else
            FILES="$FILES$_root/$_f"$'\n'
        fi
    done < <(_git_changed)
    [ "$_rc" = "rc=0" ] || { printf 'shell-lint: git diff failed\n' >&2; exit 2; }
fi

# _baseline_growth — print each baseline row that grew past the base ref's version
# without a reason (stdout); returns 1 if any did. [prim-*] growth prints a warning only.
_baseline_growth() {
    local ref old renames lhs rhs parent parent_rows
    if [ "$STAGED" -eq 1 ]; then
        ref=HEAD
    else
        case "$CHANGED" in
            *...*)
                lhs="${CHANGED%%...*}"; rhs="${CHANGED#*...}"
                ref="$(git merge-base "${lhs:-HEAD}" "${rhs:-HEAD}" 2>/dev/null)" ;;
            *) ref="${CHANGED%%..*}" ;;
        esac
    fi
    [ -n "$ref" ] || ref=HEAD
    [ -n "$BASE_REL" ] || return 0
    old="$(git show "$ref:$BASE_REL" 2>/dev/null)" || old=""
    if [ "$STAGED" -eq 1 ] && [ -f "$merge_file/MERGE_HEAD" ]; then
        while IFS= read -r parent || [ -n "$parent" ]; do
            if parent_rows=$(git show "$parent:$BASE_REL" 2>/dev/null); then
                old="$old"$'\n'"$parent_rows"
            fi
        done < "$merge_file/MERGE_HEAD"
    fi
    if [ "$STAGED" -eq 1 ]; then
        renames="$(git -c core.quotePath=false diff --cached --name-status -M --diff-filter=R)"
    else
        renames="$(git -c core.quotePath=false diff --name-status -M --diff-filter=R "$CHANGED" --)"
    fi
    # ENVIRON, not `-v`: BSD awk (macOS) refuses a newline in a -v value.
    SL_OLD="$old" SL_REN="$renames" SL_NEW="$BASE_TEXT" awk '
    BEGIN {
        n = split(ENVIRON["SL_OLD"], o, "\n")
        for (i = 1; i <= n; i++) {
            m = split(o[i], p, "\t"); k = p[1] SUBSEP p[2]
            if (m < 3) continue
            if (!(k in before) || p[3] + 0 > before[k]) before[k] = p[3] + 0
            if (m >= 4) breason[k SUBSEP p[4]] = 1
        }
        n = split(ENVIRON["SL_REN"], r, "\n")
        for (i = 1; i <= n; i++) { m = split(r[i], p, "\t"); if (m == 3) from[p[3]] = p[2] }
        n = split(ENVIRON["SL_NEW"], w, "\n")
        for (i = 1; i <= n; i++) {
            m = split(w[i], p, "\t")
            if (m < 3) continue
            k = p[1] SUBSEP p[2]
            if (!(k in before) && (p[1] in from) && ((from[p[1]] SUBSEP p[2]) in before)) bk = from[p[1]] SUBSEP p[2]
            else bk = k
            prev = (bk in before) ? before[bk] : 0
            if (p[3] + 0 <= prev) continue
            if (p[2] ~ /^prim-/) { printf "shell-lint: warn: prim baseline grew: %s\t%s\t%d -> %d\n", p[1], p[2], prev, p[3]; continue }
            if (m >= 4 && p[4] ~ /[^[:space:]]/ && !((bk SUBSEP p[4]) in breason)) continue
            printf "shell-lint: baseline grew without a new reason: %s\t%s\t%d -> %d (add a 4th column reason that differs from the base row'"'"'s, or fix the finding)\n", p[1], p[2], prev, p[3]
            bad = 1
        }
        exit bad
    }'
}

GROWTH_FAIL=0
if [ -n "$BASELINE" ] && [ "$WRITE_BASELINE" -eq 0 ] && { [ "$STAGED" -eq 1 ] || [ -n "$CHANGED" ]; }; then
    if [ "$STAGED" -eq 0 ] || [ ! -f "$merge_file/MERGE_HEAD" ] || [[ $'\n'"$STAGED_FILES" == *$'\n'"$BASE_REL"$'\n'* ]]; then
        _baseline_growth || GROWTH_FAIL=1
    fi
fi

command -v shellcheck >/dev/null 2>&1 && HAVE_SHELLCHECK=1 || HAVE_SHELLCHECK=0
if [ "${SHELL_LINT_SKIP_SHELLCHECK:-0}" = 1 ]; then
    HAVE_SHELLCHECK=0
elif [ "$HAVE_SHELLCHECK" -ne 1 ]; then
    # --staged/--changed are the gate paths: a skipped [shellcheck] check there reads as a clean pass.
    if [ "$STAGED" -eq 1 ] || [ -n "$CHANGED" ]; then
        printf 'shell-lint: shellcheck is required for --staged/--changed but is not on PATH\n' >&2
        exit 2
    fi
    printf 'shell-lint: shellcheck not installed — running errexit checks only\n' >&2
fi
if [ -z "$FILES$STAGED_FILES" ] && [ "$WRITE_BASELINE" -eq 0 ]; then
    printf 'shell-lint: clean (0 file(s) checked)\n'
    exit "$GROWTH_FAIL"
fi

export REGEX_CLASS_CMD PCRE_CLASS MKTEMP_NOARG BASH32 GNU_FLAG_PAT ECHO_FLAG
export PRIM_TMPDIR PRIM_LOCK PRIM_ATOMIC PRIM_CANON PRIM_PROBE PRIM_MESSAGE
python3 "$LINT_DIR/shell-lint-batch.py" "${_root:-}" "$BASELINE" "$WRITE_BASELINE" "$HAVE_SHELLCHECK" "$EXPLICIT" \
    <<< "$FILES" 3<<< "$BASE_TEXT" 4<<< "$STAGED_FILES" || exit "$?"
exit "$GROWTH_FAIL"
