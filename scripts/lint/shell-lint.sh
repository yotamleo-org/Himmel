#!/usr/bin/env bash
# shellcheck disable=SC2089,SC2090
# shell-lint.sh — Pre-emptive advisory shell lint.
# Exit: 0 clean, 1 findings, 2 usage or cannot evaluate.

set -uo pipefail

LINT_DIR="$(cd "$(dirname "$0")" && pwd)"

usage() {
    cat <<'EOF'
shellcheck disable=SC2089,SC2090
shell-lint.sh — Pre-emptive advisory shell lint.

Runs shellcheck plus advisory byte/regex portability checks (errexit leak, POSIX-ERE classes, mktemp template, bash-3.2 constructs, GNU-only
flags, echo -e/-n) BEFORE the commit attempt, so the autonomous loop fixes
issues instead of bouncing off the real pre-commit gate mid-run. The
authoritative gate (.pre-commit-config.yaml) stays the source of truth and is
UNCHANGED — this is additive and runs earlier. Advisory: it reports findings
and exits non-zero if any are found; it never modifies files.

Usage:
  bash scripts/lint/shell-lint.sh [FILE...]   # lint the named shell files
  bash scripts/lint/shell-lint.sh --staged    # lint staged shell files (git)
  bash scripts/lint/shell-lint.sh --changed BASE..HEAD   # lint shell files changed in a git range
  bash scripts/lint/shell-lint.sh --changed BASE..HEAD --with-sources   # ShellCheck them as main's sweep does
  bash scripts/lint/shell-lint.sh --baseline FILE [...]  # accept findings up to FILE's per-file counts
  bash scripts/lint/shell-lint.sh --baseline FILE --write-baseline [...]  # (re)write FILE from the findings
  bash scripts/lint/shell-lint.sh --help

Checks:
  [parse]       the file does not parse (`bash -n`). A hook file is LIVE the
                instant it is written, so a parse error denies EVERY command
                fleet-wide before any commit gate can run. The commonest cause
                is an apostrophe in prose inside a single-quoted awk/sed/perl
                program (`# it's the entry point`) — it ends the shell string
                early.
  [quote-break] an apostrophe that TERMINATED a single-quoted awk/sed/perl
                program body: the closing quote is immediately followed by a
                word character, the signature of prose (`it's`, `don't`)
                rather than an intended end-of-program. Catches the same class
                as [parse] in the case where the file still happens to parse
                (the stray quote re-balanced) but awk receives a TRUNCATED
                program.
  [errexit]     `set -e` / `-eu` / `-euo` / `-o errexit` — errexit leaks into a
                sourcing shell; himmel convention is `set -uo pipefail`.
  [shellcheck]  batched locally, or run by the dedicated ShellCheck hook when SHELL_LINT_SKIP_SHELLCHECK=1.
                With --with-sources it also reads the files a changed file
                sources, and checks the files that source a changed one.
  [regex-class] \s / \d / \w in a grep -E / egrep / sed -E / sed -e pattern —
                POSIX ERE has no such classes (they match a literal letter).
  [mktemp]      `mktemp` / `mktemp -d` with no template arg (BSD/macOS needs one).
  [bash32]      bash 4+ constructs (declare -A, mapfile/readarray, ${var,,}/
                ${var^^}, |&, &>>; a $(case ... in arm) without its leading
                paren) — not 3.2-safe, the macOS default.
  [gnu-flag]    GNU-only flags and Linux/GNU habits (sed -i no-suffix, date -d,
                readlink -f, grep -P, stat -c, touch -d, seq -s, \b in sed,
                realpath -m, /proc/ paths, hard-coded /usr/bin/bash) without a
                same-line BSD fallback; exempt via `# gnu-ok: <reason>`.
  [cd-temp]     a `cd` straight into the result of `mktemp` or `tmpdir`. When no folder
                can be made, `cd ""` stays in the current one before bash 5.3, and
                the cleanup then removes that. Take the folder first:
                `t=$(mktemp -d ...) && t=$(cd "$t" && pwd -P) || exit 1`.
  [echo-e]      `echo -e` / `echo -n` — non-portable; use printf.
  [lang-fork]   `$(LC_ALL=C tool ... 2>&1)`: a language set for one command in a
                command substitution, where the command has a redirection of its
                own or is not the last one. Homebrew's bash on a Mac can crash
                there when no language is set, and the exit code is lost. Use
                `$(env LC_ALL=C tool ...)` or `$(export LC_ALL=C; tool ...)`,
                or make this the first command of the script:
                `[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C`.
                It reads one line at a time: a function or builtin called in
                `$( )`, a `( )` group and `local LC_ALL=` are not seen, and
                the inner lines of a quoted text over several lines are.
  [prim-tmpdir] a `mktemp -d` that breaks on Linux or on a Mac, in a non-test script:
                `--suffix`, `-p`, `-u` and long options, text after the X's, fewer than
                three X's, two patterns, a folder after `-t`. A plain folder with a
                name pattern (`mktemp -d "$dir/x.XXXXXX"`) is fine.
  [prim-lock]   `flock` in a script that neither asks whether it is there nor says it
                is for Linux only (a Mac has none): use `with_lock` or `himmel_flock`
                from scripts/lib/flock.sh.
  [prim-atomic] a `mv` into place from a temporary file that lies in TMPDIR (another
                disk copies it, and a reader can see half) or whose name two runs
                share, and `sed -i ''`: use `atomic_write`, or make the file with
                `mktemp "$file.XXXXXX"`.
  [prim-canon]  `readlink -f` or `realpath` whose failure nobody looks at, in a script
                for both systems: a Mac refuses a missing path and every option but
                `-q`. Use `canon_path`, or handle the failure.
                The four [prim-*] tags skip test-* files, tests/, fixtures/ and testdata/
                paths and prim.sh / canon-path.sh themselves. No comment quiets them.
  [octal-arith] a variable assigned from `date +%m|%d|%H|%M|%S|%j|%U|%V|%W`
                (or a `cut` of such a value) that later appears inside
                $(( )), (( )) or `let` without 10# normalization — a leading
                zero (08, 09) is octal there and errors. Normalize with
                $((10#$var)). A single-bracket [ "$m" -gt 5 ] is decimal and
                never flagged. Exempt via a same-line `# octal-ok: <reason>`.
  [mkdir-claim] a plain `mkdir` whose exit code decides who comes first, whatever
                the folder is called: some `mkdir` programs let two callers
                win. Use `with_lock` or take a `claim_file` claim before doing
                the protected work. Ordinary creates inside a fresh temporary
                folder, `mkdir -p`, tests and proof drivers are fine.
                `# prim-ok:` does not exempt it; a known place has a
                baseline row with its reason.
  [kill-after]  a soft kill, then a bare fixed `sleep <n>`, then `kill -9`/`-KILL`
                (on consecutive code lines, or all on one line). The grace is
                wall-clock: on a loaded runner the process has not settled when
                the KILL lands, so the cleanup it was trapping never runs. Poll
                `kill -0` against a bounded deadline instead. Exempt via
                `# kill-after-ok: <reason>` on the sleep or the KILL line.

Baseline: rows of `path<TAB>tag<TAB>count`. A (file, tag) with at most `count`
findings is accepted; one above it reports every finding of that tag in the
file, so the gate lands green and refuses only NEW findings. [parse]
is never baselined.
Growth: under --staged / --changed the baseline may not grow silently. A row above
its count at the base ref (HEAD, or the left side of the range), or a new row,
fails unless the row carries a 4th column holding a reason. A row that follows a
renamed file inherits the old row's count. [prim-*] growth only warns.

Exit: 0 = clean, 1 = findings, 2 = usage error.
bash 3.2-safe; shellcheck-clean; cross-platform (macOS / Linux).
EOF
}


REGEX_CLASS_CMD='(^|[^[:alnum:]_-])(grep[[:space:]]+-[A-Za-z]*E|egrep|sed[[:space:]]+(-[A-Za-z]*E|-[A-Za-z]*e))'
PCRE_CLASS='\\[sdw]'

MKTEMP_NOARG='(^|[^[:alnum:]_-])mktemp([[:space:]]+-[A-Za-z]+)*[[:space:]]*($|\)|\||&|;)'

BASH32='(^|[^[:alnum:]_])(declare[[:space:]]+-[A-Za-z]*A[A-Za-z]*|mapfile|readarray)([^[:alnum:]_]|$)|\$\{[A-Za-z_][A-Za-z0-9_]*,,|\$\{[A-Za-z_][A-Za-z0-9_]*\^\^|[[:space:]]\|&[[:space:]]|[[:space:]]&>>|\$\(case[[:space:]].*[[:space:]]in[[:space:]]+[^[:space:](]'

COPIED_PROGRAM='(^|[^[:alnum:]_./-])cp([[:space:]]+-[A-Za-z-]+)*[[:space:]]+["'"'"']?(\$\((command[[:space:]]+-v|type[[:space:]]+-[pP]|which)[[:space:]]|/(usr/)?s?bin/|\$[{]?BASH[}"[:space:]])'

GNU_FLAG_PAT='(^|[^[:alnum:]_-])(sed[[:space:]]+-i([[:space:]]|$)|date[[:space:]]+(-d|--date)|readlink[[:space:]]+-f|grep[[:space:]]+-[A-Za-z]*P|stat[[:space:]]+(-c|--format))'
GNU_SHEBANG_BASH_PAT='^#![[:space:]]*(/usr/bin/env[[:space:]]+(-S[[:space:]]+)?)?/usr/bin/bash($|[^[:alnum:]_./-])'

ECHO_FLAG='(^|[^[:alnum:]_-])echo[[:space:]]+-[A-Za-z]*[en][A-Za-z]*'

LANG_FORK='^\$\([[:space:]]*([^()|]*[;&{][[:space:]]*)?([A-Za-z_][A-Za-z0-9_]*=[^[:space:];|&()]*[[:space:]]+)*(LC_[A-Z]+|LANG)=[^[:space:];|&()]*[[:space:]]+[^()|;&[:space:]][^()|]*(\|\||&&|;|[<>][^()|]*(\)|$))'

PRIM_TMPDIR='(^|[^[:alnum:]_-])mktemp[[:space:]]+(-[A-Za-z]*d|-[A-Za-z]+[[:space:]]+-d)'
PLAIN_TMPDIR='(^|[^[:alnum:]_-])mktemp([[:space:]]+-[dqt]+)+[[:space:]]+("[^"]*"|'"'"'[^'"'"']*'"'"'|[^][:space:]"'"'"';|&()<>])*("[^"]*XXX+\\?"|'"'"'[^'"'"']*XXX+'"'"'|XXX+)([[:space:]]*[0-9]*[<>]+&?[[:space:]]*("[^"]*"|[^[:space:]"<>;|&()]+))*(["'"'"']([[:space:];|&<>)`]|$)|'\`'([[:space:];|&<>)"'"'"']|$)|[[:space:]]+#|[[:space:]]*([;|)]|&([^>]|$)|$))'
PRIM_PROBE='(^|[^[:alnum:]_./-])(command[[:space:]]+-v|type|which)[[:space:]]+(flock|realpath|mktemp)($|[[:space:];&|()<>])'

STAGED=0
CHANGED=""
WITH_SOURCES=""
BASELINE=""
WRITE_BASELINE=0
BASE_TEXT=""
BASE_REL=""
STAGED_FILES=""
EXPLICIT=0
FILES=""
while [ $# -gt 0 ]; do
    case "$1" in
        --staged) STAGED=1; shift ;;
        --changed) [ $# -ge 2 ] || { printf 'shell-lint: --changed needs a git range\n' >&2; exit 2; }
                   CHANGED="$2"; shift 2 ;;
        --with-sources) WITH_SOURCES=1; shift ;;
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
if [ -n "$WITH_SOURCES" ] && [ -z "$CHANGED" ]; then
    printf 'shell-lint: --with-sources needs --changed\n' >&2; exit 2
fi
if [ -n "$BASELINE" ] || [ "$STAGED" -eq 1 ] || [ -n "$CHANGED" ]; then
    command -v git >/dev/null 2>&1 || { printf 'shell-lint: --staged/--changed/--baseline need git on PATH\n' >&2; exit 2; }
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

_baseline_growth() {
    local ref lhs rhs parent growth_dir rc=0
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
    growth_dir="$(mktemp -d -t shell-lint-growth.XXXXXX)" || exit 2
    : > "$growth_dir/old"
    if git show "$ref:$BASE_REL" >> "$growth_dir/old" 2>/dev/null; then
        printf '\n' >> "$growth_dir/old"
    fi
    if [ "$STAGED" -eq 1 ] && [ -f "$merge_file/MERGE_HEAD" ]; then
        while IFS= read -r parent || [ -n "$parent" ]; do
            if git show "$parent:$BASE_REL" >> "$growth_dir/old" 2>/dev/null; then
                printf '\n' >> "$growth_dir/old"
            fi
        done < "$merge_file/MERGE_HEAD"
    fi
    if [ "$STAGED" -eq 1 ]; then
        git -c core.quotePath=false diff --cached --name-status -M --diff-filter=R > "$growth_dir/ren"
    else
        git -c core.quotePath=false diff --name-status -M --diff-filter=R "$CHANGED" -- > "$growth_dir/ren"
    fi
    printf '%s\n' "$BASE_TEXT" > "$growth_dir/new"
    awk '
    FILENAME == ARGV[1] {
        m = split($0, p, "\t"); k = p[1] SUBSEP p[2]
        if (m >= 3) {
            if (!(k in before) || p[3] + 0 > before[k]) before[k] = p[3] + 0
            if (m >= 4) breason[k SUBSEP p[4]] = 1
        }
        next
    }
    FILENAME == ARGV[2] {
        m = split($0, p, "\t")
        if (m == 3) from[p[3]] = p[2]
        next
    }
    {
        m = split($0, p, "\t")
        if (m < 3) next
        k = p[1] SUBSEP p[2]
        if (!(k in before) && (p[1] in from) && ((from[p[1]] SUBSEP p[2]) in before)) bk = from[p[1]] SUBSEP p[2]
        else bk = k
        prev = (bk in before) ? before[bk] : 0
        if (p[3] + 0 <= prev) next
        if (p[2] ~ /^prim-/) { printf "shell-lint: warn: prim baseline grew: %s\t%s\t%d -> %d\n", p[1], p[2], prev, p[3]; next }
        if (m >= 4 && p[4] ~ /[^[:space:]]/ && !((bk SUBSEP p[4]) in breason)) next
        printf "shell-lint: baseline grew without a new reason: %s\t%s\t%d -> %d (add a 4th column reason that differs from the base row'"'"'s, or fix the finding)\n", p[1], p[2], prev, p[3]
        bad = 1
    }
    END { exit bad + 0 }
    ' "$growth_dir/old" "$growth_dir/ren" "$growth_dir/new" || rc=$?
    rm -rf "$growth_dir"
    return "$rc"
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
    if [ "$STAGED" -eq 1 ] || [ -n "$CHANGED" ]; then
        printf 'shell-lint: shellcheck is required for --staged/--changed but is not on PATH\n' >&2
        exit 2
    fi
    printf 'shell-lint: shellcheck not installed — running errexit checks only\n' >&2
elif [ -z "$WITH_SOURCES" ] && [ "${SHELL_LINT_REUSE_SHELLCHECK:-0}" = 1 ] && [ "$CHANGED" = 'HEAD^1..HEAD' ] && [ "$STAGED" -eq 0 ]; then
    HAVE_SHELLCHECK=2
fi
if [ -z "$FILES$STAGED_FILES$WITH_SOURCES" ] && [ "$WRITE_BASELINE" -eq 0 ]; then
    printf 'shell-lint: clean (0 file(s) checked)\n'
    exit "$GROWTH_FAIL"
fi

export REGEX_CLASS_CMD PCRE_CLASS MKTEMP_NOARG BASH32 GNU_FLAG_PAT GNU_SHEBANG_BASH_PAT ECHO_FLAG LANG_FORK
export PRIM_TMPDIR PLAIN_TMPDIR PRIM_PROBE
export COPIED_PROGRAM
python3 -I "$LINT_DIR/shell-lint-batch.py" "${_root:-}" "$BASELINE" "$WRITE_BASELINE" "$HAVE_SHELLCHECK" "$EXPLICIT" "${WITH_SOURCES:+$CHANGED}" \
    <<< "$FILES" 3<<< "$BASE_TEXT" 4<<< "$STAGED_FILES" || exit "$?"
exit "$GROWTH_FAIL"
