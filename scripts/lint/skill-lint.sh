#!/usr/bin/env bash
# skill-lint.sh — in-tree SKILL.md frontmatter hygiene gate.
#
# A v1 regression guard, not a platform: mechanically-checkable rules over the
# repo-owned SKILL.md corpus (frontmatter presence, name==dirname, no
# duplicate name, body size cap) plus one description check: each description
# is parsed as YAML and must read whole (a ` #` or a second `: ` in a plain
# value cuts it or breaks it). Description-LENGTH policy is NOT this script's
# job — that is the existing `skill-description-cap` pre-commit hook
# (scripts/lanes/skill-cost.mjs --max-desc 120), which is vendoring-aware;
# duplicating it here would be a second, weaker length policy.
#
# In-scope roots (repo-owned, hand-authored SKILL.md):
#   marketplace/plugins/*/skills/*/SKILL.md
#   .claude/skills/*/SKILL.md
#   plugins/himmel-gh/skills/*/SKILL.md
#   plugins/himmel-jira/skills/*/SKILL.md
# Slash-command bodies get the SIZE check, the description parse check and
# the [redirect-only] check (they carry no name:/directory contract):
#   marketplace/plugins/*/commands/*.md
#   .claude/commands/*.md
# Reference files (any other .md at any depth under a skill directory of the
# four skill roots above) get only the [ref-no-contents] check.
# Deliberately out of scope: .agents/skills/** (generated Codex-compat
# mirror), the bench-scorecard test fixture, and any externally-sourced
# marketplace skill not vendored in this repo. The [mo-no-codex-policy] row
# alone reads the mirror: its folder names, each folder's SKILL.md
# frontmatter switch, and its agents/openai.yaml policy line.
#
# Usage:
#   bash scripts/lint/skill-lint.sh              # scan the full in-scope tree
#   bash scripts/lint/skill-lint.sh --staged     # lint the STAGED (index) content
#                                                 # of in-scope SKILL.md paths, not
#                                                 # whatever is currently on disk
#   bash scripts/lint/skill-lint.sh FILE...      # lint exactly the named files
#   bash scripts/lint/skill-lint.sh --changed RANGE
#                                                 # lint only the in-scope files that
#                                                 # `git diff --name-only --diff-filter=ACMR
#                                                 # RANGE` lists (added, copied, modified
#                                                 # or renamed; working-tree content, e.g.
#                                                 # origin/main...HEAD). Deletions are skipped.
#                                                 # Exclusive with --staged and FILE...
#   bash scripts/lint/skill-lint.sh --help
#
# Checks:
#   [no-frontmatter]  file does not open with a `---`/`---` frontmatter block.
#   [no-name]         frontmatter has no non-empty `name:` field.
#   [no-description]  frontmatter has no non-empty `description:` field.
#   [name-mismatch]   `name:` does not equal the skill's parent directory name.
#   [dup-name]        two or more scanned SKILL.md files share the same
#                     `name:` value (routing collision risk).
#   [redirect-only]   a command file only points at a skill: its description
#                     is only `Use <plugin>:<skill>.` (optionally after
#                     `Wrapper; `), or its body invokes a skill of its own
#                     name (`Skill { skill: "<plugin>:<name>"` or ``Invoke the
#                     `<plugin>:<name>` skill``). Delete it: the skill answers
#                     to its own name. Exit 1.
#   [mo-no-codex-policy]
#                     a folder under .agents/skills is a manual-only skill's
#                     shared copy (a scanned SKILL.md of its name carries
#                     `disable-model-invocation: true`, or the copy's own
#                     SKILL.md does) and has no agents/openai.yaml setting
#                     `allow_implicit_invocation: false` under `policy:`.
#                     Every mode reads every mirror folder. The Claude
#                     switch works only in Claude Code; without the policy
#                     file Codex may start the skill itself. Exit 1.
#
#   [desc-truncated]  a plain `description:` reads shorter as YAML than it is
#                     written (a ` #` starts a YAML comment, so the model sees
#                     half of it): quote the value. Exit 1.
#   [desc-yaml-error] the `description:` does not parse as YAML, or parses as
#                     a non-string or empty value (`true`, `123`, a date):
#                     quote the value. Exit 1. Both rows come from
#                     scripts/lint/skill-desc-yaml.py, run once after the
#                     per-file loop as `"$SKILL_LINT_PYTHON" -I` (default
#                     python3) over every scanned file, and printed as their
#                     own `<path>:` block.
#   [frontmatter-yaml-error]
#                     a COMMAND file's whole frontmatter does not parse as a
#                     YAML mapping (an unquoted `argument-hint: [--a] [--b]`
#                     is the usual break; Claude Code tolerates it, a strict
#                     reader drops the header): quote the value. Exit 1. Same
#                     helper and run as the description rows; SKILL.md headers
#                     are not checked here, and a description that already
#                     failed is reported once, as [desc-yaml-error].
#   [desc-yaml-unchecked]
#                     PyYAML is not importable (helper exit 3): the parse rows
#                     are skipped, with a stderr note. Exit 2 when CI=true (CI
#                     fails closed), otherwise the status is unchanged. Any
#                     other helper failure (a missing interpreter, a traceback)
#                     prints the helper's stderr and exits 2.
#
#   [size-fail]       body is MORE than SKILL_LINT_FAIL_BYTES (default 20000)
#                     bytes (exactly 20000 passes, 20001 fails; bytes, not
#                     characters, so a multibyte body is never counted more
#                     leniently): split it into a core body plus reference
#                     files the body reads on demand. Exit 1.
#   [size-warn]       body is at least SKILL_LINT_WARN_BYTES (default 16000,
#                     80% of the limit) bytes — an early heads-up before the
#                     body reaches the fail line. Advisory: printed, exit code
#                     unchanged. Both thresholds are env-overridable integers
#                     (at most 15 digits).
#
#   [ref-no-contents] a reference file is over 100 lines and none of its
#                     first 30 lines is a `Contents` or `Table of contents`
#                     heading: a model that reads only the top misses the
#                     rest. Add a `## Contents` list of its sections at the
#                     top. Advisory: printed, exit code unchanged.
#
# Upstream-owned bodies (vendored/forked, so trimming them would only drift
# from upstream) and bodies owned by another ticket are exempt via
# SKILL_LINT_SIZE_ALLOWLIST (default scripts/lint/skill-size-allowlist.txt):
# one `<repo-relative path><TAB><reason>` per line, `#` comments allowed.
# A vendored reference file listed there is exempt from [ref-no-contents]:
# it stays as upstream wrote it.
#
# Note on [dup-name] scope: duplicates are detected only within the set of
# files actually scanned this run (the full tree by default, or the staged/
# explicit subset otherwise) — mirroring how the rest of this repo's
# pre-commit hooks reason about staged content, and keeping fixture-based
# tests self-contained. CI runs this script over the full tree, so a
# duplicate introduced against an unstaged sibling is still caught there.
#
# Exit: 0 = clean, 1 = findings, 2 = usage error, or the description parse
# helper could not check (it failed, or PyYAML is missing under CI=true).
# bash 3.2-safe (no arrays); POSIX ERE only.

set -uo pipefail

usage() {
    awk 'NR==1{next} /^#/{sub(/^# ?/,""); print; next} {exit}' "$0"
}

# Print the frontmatter's non-empty `name:` value for $1, or nothing.
# Trim whitespace BEFORE stripping quotes, so `name: "foo"  ` (trailing
# spaces after the closing quote) unquotes to `foo`, not `foo"`.
_fm_name() {
    awk '
        NR==1 && /^---[[:space:]]*$/ { in_fm=1; next }
        in_fm && /^---[[:space:]]*$/ { exit }
        in_fm && /^name:/ {
            v = $0
            sub(/^name:/, "", v)
            sub(/^[[:space:]]+/, "", v)
            sub(/[[:space:]]+$/, "", v)
            gsub(/^["'"'"']|["'"'"']$/, "", v)
            print v; exit
        }
    ' "$1"
}

# Print the frontmatter's non-empty `description:` value for $1, or nothing.
# A value that is only a `# comment` (no real content before it) counts as
# empty; a trailing ` # comment` after real content is stripped, not kept.
# The comment is only stripped OUTSIDE quotes: a ` #` inside a quoted scalar is
# content (`description: " # TODO"` is non-empty), and anything after the
# closing quote is discarded. Double quotes skip a backslash-
# escaped char; single quotes treat a doubled quote as escaped. An unterminated
# quote keeps the rest of the line.
_fm_description() {
    awk -v sq="'" '
        NR==1 && /^---[[:space:]]*$/ { in_fm=1; next }
        in_fm && /^---[[:space:]]*$/ { exit }
        in_fm && /^description:/ {
            v = $0
            sub(/^description:/, "", v)
            sub(/^[[:space:]]+/, "", v)
            q = substr(v, 1, 1)
            if (v ~ /^#/) {
                v = ""
            } else if (q == "\"" || q == sq) {
                n = length(v); out = ""; closed = 0
                for (i = 2; i <= n; i++) {
                    c = substr(v, i, 1)
                    if (q == "\"" && c == "\\") { out = out substr(v, i, 2); i++; continue }
                    if (c == q) {
                        if (q == sq && substr(v, i + 1, 1) == sq) { out = out c c; i++; continue }
                        closed = 1; break
                    }
                    out = out c
                }
                v = out
                if (!closed) sub(/[[:space:]]+$/, "", v)
            } else {
                sub(/[[:space:]]+#.*$/, "", v)
                sub(/[[:space:]]+$/, "", v)
                gsub(/^["'"'"']|["'"'"']$/, "", v)
            }
            print v; exit
        }
    ' "$1"
}

_redirect_target() {
    awk -v name="$2" -v desc="$3" '
        function chk(line, re, off, tail,   t, p) {
            while (match(line, re)) {
                t = substr(line, RSTART + off, RLENGTH - off - tail)
                p = t; sub(/^[^:]*:/, "", p)
                if (p == name) { print t; return 1 }
                line = substr(line, RSTART + RLENGTH)
            }
            return 0
        }
        BEGIN {
            if (desc ~ /^(Wrapper; )?[Uu]se [a-z0-9-]+:[a-z0-9-]+\.?$/) {
                t = desc; sub(/^(Wrapper; )?[Uu]se /, "", t); sub(/\.$/, "", t)
                print t; exit
            }
        }
        NR == 1 && /^---[[:space:]]*$/ { fm = 1; next }
        fm && /^---[[:space:]]*$/ { fm = 0; next }
        fm { next }
        chk($0, "Skill \\{ skill: \"[a-z0-9-]+:[A-Za-z0-9_-]+\"", 16, 1) { exit }
        chk($0, "Invoke the `[a-z0-9-]+:[A-Za-z0-9_-]+` skill", 12, 7) { exit }
    ' "$1"
}

_is_manual_only() {
    awk '
        NR==1 && /^---[[:space:]]*$/ { in_fm=1; next }
        in_fm && /^---[[:space:]]*$/ { exit }
        in_fm && /^disable-model-invocation:[[:space:]]*["'"'"']?true["'"'"']?[[:space:]]*$/ { found=1; exit }
        END { exit !found }
    ' "$1"
}

_policy_off() {
    awk '
        /^policy:[[:space:]]*$/ { in_p=1; child=0; next }
        /^[^[:space:]#]/ { in_p=0 }
        in_p && /^[[:space:]]+[^[:space:]#]/ {
            match($0, /^[[:space:]]+/)
            if (!child) child = RLENGTH
            if (RLENGTH == child && $0 ~ /^[[:space:]]+allow_implicit_invocation:[[:space:]]*false[[:space:]]*$/) found=1
        }
        END { exit !found }
    ' "$1"
}

_has_contents() {
    awk 'NR > 30 { exit }
         tolower($0) ~ /^#+[[:space:]]+(table of )?contents[[:space:]]*$/ { found = 1; exit }
         END { exit !found }' "$1"
}

# True if $1 opens with a `---` / `---` frontmatter block.
_has_frontmatter() {
    _first_line="$(head -n1 "$1" 2>/dev/null)"
    [[ "$_first_line" =~ ^---[[:space:]]*$ ]] || return 1
    awk 'NR==1{next} /^---[[:space:]]*$/{found=1; exit} END{exit !found}' "$1"
}

STAGED=0
EXPLICIT=0
CHANGED=""
# ALTERNATING newline-separated lines (bash 3.2-safe; no arrays): a display
# path on one line, its content path on the next. display-path is what gets
# printed; content-path is what gets linted. They differ only under --staged,
# where content-path is a temp copy of the file's INDEX content, not the
# working-tree file. Not TAB-delimited pairs: a path can hold a TAB.
FILES=""
STAGE_TMP=""
YAML_ERR=""
_cleanup_stage_tmp() {
    [ -n "$STAGE_TMP" ] && rm -rf "$STAGE_TMP" 2>/dev/null
    [ -n "$YAML_ERR" ] && rm -f "$YAML_ERR" 2>/dev/null
    :
}
trap _cleanup_stage_tmp EXIT
while [ $# -gt 0 ]; do
    case "$1" in
        --staged) STAGED=1; shift ;;
        --changed)
            if [ $# -lt 2 ] || [ -z "$2" ] || [[ "$2" == -* ]]; then
                printf 'skill-lint: --changed needs a git range argument\n' >&2; exit 2
            fi
            CHANGED="$2"; shift 2 ;;
        --help|-h) usage; exit 0 ;;
        --) shift; while [ $# -gt 0 ]; do FILES="$FILES$1"$'\n'"$1"$'\n'; EXPLICIT=1; shift; done ;;
        -*) printf 'skill-lint: unknown option: %s\n' "$1" >&2; exit 2 ;;
        *) FILES="$FILES$1"$'\n'"$1"$'\n'; EXPLICIT=1; shift ;;
    esac
done

# In-scope path patterns (ERE, matched against a repo-root-relative path).
IN_SCOPE_RE='^(marketplace/plugins/[^/]+/skills/[^/]+/SKILL\.md|\.claude/skills/[^/]+/SKILL\.md|plugins/(himmel-gh|himmel-jira)/skills/[^/]+/SKILL\.md|marketplace/plugins/[^/]+/commands/[^/]+\.md|\.claude/commands/[^/]+\.md)$'
REF_RE='(^|/)(marketplace/plugins/[^/]+/skills|\.claude/skills|plugins/(himmel-gh|himmel-jira)/skills)/[^/]+/(.+/)?[^/]+\.md$'
_is_ref() {
    [ "$(basename "$1")" != "SKILL.md" ] && [[ "$1" =~ $REF_RE ]]
}

WARN_BYTES="${SKILL_LINT_WARN_BYTES:-16000}"
FAIL_BYTES="${SKILL_LINT_FAIL_BYTES:-20000}"
case "$WARN_BYTES$FAIL_BYTES" in
    *[!0-9]*|'') printf 'skill-lint: SKILL_LINT_WARN_BYTES/SKILL_LINT_FAIL_BYTES must be integers\n' >&2; exit 2 ;;
esac
# More than 15 digits overflows bash's integer range and would silently skip the comparison.
if [ "${#WARN_BYTES}" -gt 15 ] || [ "${#FAIL_BYTES}" -gt 15 ]; then
    printf 'skill-lint: SKILL_LINT_WARN_BYTES/SKILL_LINT_FAIL_BYTES must be at most 15 digits\n' >&2; exit 2
fi

_root="$(git rev-parse --show-toplevel 2>/dev/null)"
[ -n "$_root" ] || { printf 'skill-lint: not inside a git work tree\n' >&2; exit 2; }

if [ "$STAGED" -eq 1 ] && [ "$EXPLICIT" -eq 1 ]; then
    printf 'skill-lint: --staged and explicit file args are mutually exclusive\n' >&2
    exit 2
fi

if [ -n "$CHANGED" ] && { [ "$STAGED" -eq 1 ] || [ "$EXPLICIT" -eq 1 ]; }; then
    printf 'skill-lint: --changed is mutually exclusive with --staged and explicit file args\n' >&2
    exit 2
fi

if [ -n "$CHANGED" ]; then
    if ! _changed="$(cd "$_root" && git diff --name-only --diff-filter=ACMR "$CHANGED" -- 2>/dev/null)"; then
        printf 'skill-lint: --changed: git diff failed for range: %s\n' "$CHANGED" >&2; exit 2
    fi
    while IFS= read -r _f; do
        [ -n "$_f" ] || continue
        [[ "$_f" =~ $IN_SCOPE_RE ]] || _is_ref "$_f" || continue
        [ -f "$_root/$_f" ] || continue
        FILES="$FILES$_root/$_f"$'\n'"$_root/$_f"$'\n'
    done <<EOF
$_changed
EOF
elif [ "$STAGED" -eq 1 ]; then
    command -v git >/dev/null 2>&1 || { printf 'skill-lint: --staged needs git on PATH\n' >&2; exit 2; }
    if ! _staged="$(cd "$_root" && git diff --cached --name-only --diff-filter=ACMR)"; then
        printf 'skill-lint: --staged: git diff --cached failed\n' >&2; exit 2
    fi
    # shellcheck source=../lib/prim.sh
    . "$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/prim.sh" || {
        printf 'skill-lint: --staged: cannot load scripts/lib/prim.sh\n' >&2; exit 2
    }
    STAGE_TMP="$(tmpdir)" || {
        printf 'skill-lint: --staged: could not create a scratch directory\n' >&2; exit 2
    }
    while IFS= read -r _f; do
        [ -n "$_f" ] || continue
        [[ "$_f" =~ $IN_SCOPE_RE ]] || _is_ref "$_f" || continue
        _dest="$STAGE_TMP/$_f"
        mkdir -p "$(dirname "$_dest")"
        if ! (cd "$_root" && git show ":$_f") > "$_dest" 2>/dev/null; then
            printf 'skill-lint: --staged: git show failed for %s\n' "$_f" >&2
            exit 2
        fi
        FILES="$FILES$_root/$_f"$'\n'"$_dest"$'\n'
    done <<EOF
$_staged
EOF
elif [ "$EXPLICIT" -eq 0 ]; then
    # Default: scan the full in-scope tree.
    for _pat in \
        "$_root"/marketplace/plugins/*/skills/*/SKILL.md \
        "$_root"/.claude/skills/*/SKILL.md \
        "$_root"/plugins/himmel-gh/skills/*/SKILL.md \
        "$_root"/plugins/himmel-jira/skills/*/SKILL.md \
        "$_root"/marketplace/plugins/*/commands/*.md \
        "$_root"/.claude/commands/*.md
    do
        for _f in $_pat; do
            [ -f "$_f" ] && FILES="$FILES$_f"$'\n'"$_f"$'\n'
        done
    done
    for _d in \
        "$_root"/marketplace/plugins/*/skills/* \
        "$_root"/.claude/skills/* \
        "$_root"/plugins/himmel-gh/skills/* \
        "$_root"/plugins/himmel-jira/skills/*
    do
        [ -d "$_d" ] || continue
        _refs="$(find "$_d" -type f -name '*.md' ! -name SKILL.md | LC_ALL=C sort)"
        while IFS= read -r _f; do
            [ -n "$_f" ] && FILES="$FILES$_f"$'\n'"$_f"$'\n'
        done <<EOF
$_refs
EOF
    done
fi

ALLOWLIST="${SKILL_LINT_SIZE_ALLOWLIST:-$_root/scripts/lint/skill-size-allowlist.txt}"
ALLOWED=$'\n'   # newline-delimited repo-relative paths exempt from the size check
if [ -f "$ALLOWLIST" ]; then
    while IFS= read -r _al || [ -n "$_al" ]; do
        case "$_al" in ''|'#'*) continue ;; esac
        ALLOWED="$ALLOWED${_al%%$'\t'*}"$'\n'
    done < "$ALLOWLIST"
fi

CHECKED=0
REF_CHECKED=0
MISSING=0
ISSUE_FILES=0
NAMES=""   # newline-separated "name<TAB>file" for the dup-name pass
MO_NAMES=$'\n'
DESC_DISPLAY=""
COUNTED=$'\n'
HELPER_FAIL=0

while IFS= read -r f && IFS= read -r content_src; do
    [ -n "$f" ] || continue
    [ -n "$content_src" ] || content_src="$f"
    if [ ! -f "$content_src" ]; then
        printf 'skill-lint: skipping missing file: %s\n' "$f" >&2
        MISSING=$((MISSING + 1))
        continue
    fi
    _rel="${f#"$_root"/}"
    if _is_ref "$_rel"; then
        REF_CHECKED=$((REF_CHECKED + 1))
        case "$ALLOWED" in *$'\n'"$_rel"$'\n'*) continue ;; esac
        _lines="$(awk 'END { print NR }' "$content_src")"
        if [ "$_lines" -gt 100 ] && ! _has_contents "$content_src"; then
            printf '%s:\n  [ref-no-contents] %s lines and no contents heading in the first 30 lines — add a ## Contents list of its sections at the top, or allowlist a vendored file in scripts/lint/skill-size-allowlist.txt\n' "$f" "$_lines"
        fi
        continue
    fi
    set -- "$@" "$content_src"
    DESC_DISPLAY="$DESC_DISPLAY$f"$'\n'
    CHECKED=$((CHECKED + 1))
    file_issues=0
    file_report=""

    _is_command=0
    [ "$(basename "$f")" = "SKILL.md" ] || _is_command=1

    _bytes="$(wc -c < "$content_src" | tr -d '[:space:]')"
    _allowed=0
    case "$ALLOWED" in *$'\n'"$_rel"$'\n'*) _allowed=1 ;; esac
    if [ "$_allowed" -eq 0 ]; then
        if [ "$_bytes" -gt "$FAIL_BYTES" ]; then
            file_report="$file_report  [size-fail] body is $_bytes bytes (limit $FAIL_BYTES) — split into a core body plus on-demand reference files, or allowlist it with a reason in scripts/lint/skill-size-allowlist.txt"$'\n'
            file_issues=$((file_issues + 1))
        elif [ "$_bytes" -ge "$WARN_BYTES" ]; then
            printf '%s:\n  [size-warn] body is %s bytes (warn threshold %s, fail %s)\n' "$f" "$_bytes" "$WARN_BYTES" "$FAIL_BYTES"
        fi
    fi

    if [ "$_is_command" -eq 1 ]; then
        _cname="$(basename "$f" .md)"
        _redir="$(_redirect_target "$content_src" "$_cname" "$(_fm_description "$content_src")")"
        if [ -n "$_redir" ]; then
            file_report="$file_report  [redirect-only] $_cname only points at $_redir — delete it; the target answers to /$_redir"$'\n'
            file_issues=$((file_issues + 1))
        fi
    elif ! _has_frontmatter "$content_src"; then
        file_report="$file_report  [no-frontmatter] file does not open with a ---/--- frontmatter block"$'\n'
        file_issues=$((file_issues + 1))
    else
        name_val="$(_fm_name "$content_src")"
        desc_val="$(_fm_description "$content_src")"

        if [ -z "$name_val" ]; then
            file_report="$file_report  [no-name] frontmatter has no non-empty name: field"$'\n'
            file_issues=$((file_issues + 1))
        else
            dir_name="$(basename "$(dirname "$f")")"
            if [ "$name_val" != "$dir_name" ]; then
                file_report="$file_report  [name-mismatch] name: '$name_val' != parent directory '$dir_name'"$'\n'
                file_issues=$((file_issues + 1))
            fi
            NAMES="$NAMES$name_val	$f"$'\n'
            _is_manual_only "$content_src" && MO_NAMES="$MO_NAMES$name_val"$'\n'
        fi

        if [ -z "$desc_val" ]; then
            file_report="$file_report  [no-description] frontmatter has no non-empty description: field"$'\n'
            file_issues=$((file_issues + 1))
        fi
    fi

    if [ "$file_issues" -gt 0 ]; then
        ISSUE_FILES=$((ISSUE_FILES + 1))
        COUNTED="$COUNTED$((CHECKED - 1))"$'\n'
        printf '%s:\n' "$f"
        printf '%s' "$file_report"
    fi
done <<EOF
$FILES
EOF

if [ "$CHECKED" -gt 0 ]; then
    _helper="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/skill-desc-yaml.py"
    _py="${SKILL_LINT_PYTHON:-python3}"
    YAML_ERR="$(mktemp "${TMPDIR:-/tmp}/skill-lint-yaml.XXXXXX")" || {
        printf 'skill-lint: could not create a scratch file\n' >&2; exit 2
    }
    _yout="$("$_py" -I "$_helper" "$@" 2>"$YAML_ERR")"; _yrc=$?
    case "$_yrc" in
        0)
            _last=""
            while IFS=$'\t' read -r _yi _ytag _ymsg; do
                case "$_yi" in *[!0-9]*|'') continue ;; esac
                if [ "$_yi" != "$_last" ]; then
                    _last="$_yi"
                    _ydisp="$(printf '%s' "$DESC_DISPLAY" | awk -v n="$_yi" 'NR==n+1{print; exit}')"
                    printf '%s:\n' "$_ydisp"
                    case "$COUNTED" in
                        *$'\n'"$_yi"$'\n'*) ;;
                        *) ISSUE_FILES=$((ISSUE_FILES + 1)); COUNTED="$COUNTED$_yi"$'\n' ;;
                    esac
                fi
                printf '  %s %s\n' "$_ytag" "$_ymsg"
            done <<EOF
$_yout
EOF
            ;;
        3)
            printf 'skill-lint: [desc-yaml-unchecked] PyYAML not importable by %s; description parse rows skipped\n' "$_py" >&2
            [ "${CI:-}" = "true" ] && HELPER_FAIL=1
            ;;
        *)
            printf 'skill-lint: the description parse helper failed (exit %s):\n' "$_yrc" >&2
            cat "$YAML_ERR" >&2
            HELPER_FAIL=1
            ;;
    esac
fi

# [dup-name] pass — over the same scanned set collected above.
_dup_names="$(printf '%s' "$NAMES" | awk -F'\t' '{print $1}' | sort | uniq -d)"
if [ -n "$_dup_names" ]; then
    while IFS= read -r _dn; do
        [ -n "$_dn" ] || continue
        _dup_files="$(printf '%s' "$NAMES" | awk -F'\t' -v n="$_dn" '$1==n{print substr($0, length($1) + 2)}')"
        printf 'skill-lint: [dup-name] name "%s" claimed by multiple SKILL.md files:\n' "$_dn"
        printf '%s\n' "$_dup_files" | sed 's/^/  /'
        ISSUE_FILES=$((ISSUE_FILES + 1))
    done <<EOF
$_dup_names
EOF
fi

for _md in "$_root"/.agents/skills/*/; do
    [ -d "$_md" ] || continue
    _mn="$(basename "$_md")"
    _mo=0
    case "$MO_NAMES" in *$'\n'"$_mn"$'\n'*) _mo=1 ;; esac
    if [ "$_mo" -eq 0 ] && [ -f "$_md/SKILL.md" ] && _is_manual_only "$_md/SKILL.md"; then
        _mo=1
    fi
    [ "$_mo" -eq 1 ] || continue
    [ -f "$_md/agents/openai.yaml" ] && _policy_off "$_md/agents/openai.yaml" && continue
    printf 'skill-lint: [mo-no-codex-policy] .agents/skills/%s has no agents/openai.yaml setting policy: allow_implicit_invocation: false — add it, so Codex runs it only on request\n' "$_mn"
    ISSUE_FILES=$((ISSUE_FILES + 1))
done

if [ "$EXPLICIT" -eq 1 ] && [ $((CHECKED + REF_CHECKED)) -eq 0 ] && [ "$MISSING" -gt 0 ]; then
    printf 'skill-lint: none of the named files exist (%d missing) — checked nothing\n' "$MISSING" >&2
    exit 2
fi

if [ "$HELPER_FAIL" -eq 1 ]; then
    exit 2
fi

if [ "$ISSUE_FILES" -gt 0 ]; then
    printf 'skill-lint: %d issue(s) found — fix before committing\n' "$ISSUE_FILES"
    exit 1
fi
printf 'skill-lint: clean (%d file(s) checked)\n' $((CHECKED + REF_CHECKED))
