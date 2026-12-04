#!/usr/bin/env bash
# Generate CHANGELOG.md from conventional-commit history (newest first), grouped
# by version tag: `## [Unreleased]` for commits after the newest version tag,
# then one `## [<tag>] - <date>` section per release, newest release first.
# With NO version tags (the pre-first-release state) the output is a single
# `## [Unreleased]` over all history — byte-identical to the pre-version-tag
# generator, so a tagless repo sees no churn.
# Non-conventional/merge/revert → ### Other.
# Ticket keys (any case) and a trailing `(#n)` are stripped from every subject.
# A tag whose docs/release/<tag>-notes.md passes gen-release-notes.sh --check
# renders that file (the tag's own copy) as its section; while VERSION names no
# tag yet, the working tree's notes file is read the same way and a failing
# file, or one with no release date, exits 1.
# Fully generated; do not hand-edit. Idempotent on immediate re-run.
#
# Usage:
#   gen-changelog.sh            regenerate CHANGELOG.md in place
#   gen-changelog.sh --check    write nothing; exit 1 if the committed file is
#                               stale (prints the missing-entry count). This is
#                               the staleness primitive the morning report and
#                               the release step read.
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
OUT="$ROOT/CHANGELOG.md"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

kill_tree() {
    local c
    for c in $(pgrep -P "$1" 2>/dev/null || true); do kill_tree "$c"; done
    kill "$1" 2>/dev/null || true
}
tmp=""
mb_err_file=""
notes_tmp=""
gen_pid=""
trap '[ -z "$gen_pid" ] || kill_tree "$gen_pid"; rm -f -- "$tmp" "$mb_err_file" "$notes_tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/commit-class.sh"

VERSION_TAG_GLOB='v[0-9]*'
VERSION_TAG_RE='^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$'

render() {
    local heading="$1" range="${2:-}"
    local added="" fixed="" changed="" other="" subj
    while IFS= read -r subj; do
        case "$(cc_classify "$subj")" in
            feat)    added="${added}- ${subj#*: }"$'\n';;
            fix)     fixed="${fixed}- ${subj#*: }"$'\n';;
            changed) changed="${changed}- ${subj}"$'\n';;
            *)       other="${other}- ${subj}"$'\n';;
        esac
    done < <(git log --no-merges --format='%s' ${range:+"$range"} | cc_strip_keys)
    echo
    echo "$heading"
    [ -n "$added" ]   && { echo; echo "### Added";   printf '%s' "$added"; }
    [ -n "$fixed" ]   && { echo; echo "### Fixed";   printf '%s' "$fixed"; }
    [ -n "$changed" ] && { echo; echo "### Changed"; printf '%s' "$changed"; }
    [ -n "$other" ]   && { echo; echo "### Other";   printf '%s' "$other"; }
    return 0
}

notes_valid() {
    bash "$SCRIPT_DIR/release/gen-release-notes.sh" --check "$1" >/dev/null 2>&1
}

notes_date() {
    sed -nE 's/^\*\*Release date:\*\* ([0-9]{4}-[0-9]{2}-[0-9]{2})[.]?$/\1/p' "$1" | head -1
}

emit_notes() {
    echo
    echo "$1"
    echo
    awk '/^## /{s=1; sub(/^## /,"### ")} s{b[n++]=$0} END{while(n>0&&b[n-1]=="")n--; for(i=0;i<n;i++)print b[i]}' "$2" | cc_strip_keys
}

notes_section() {
    local d
    d="$(notes_date "$2")"
    if [ -z "$d" ]; then
        echo "gen-changelog: ERROR: $1 notes pass the shape check but carry no '**Release date:** YYYY-MM-DD' line" >&2
        exit 1
    fi
    emit_notes "## [$1] - $d" "$2"
}

generate() {
    local tags=() t prev date
    while IFS= read -r t; do
        [ -n "$t" ] && tags+=("$t")
    done < <(
        while IFS= read -r vt; do
            [ -n "$vt" ] || continue
            mb_rc=0
            git merge-base --is-ancestor "$vt" HEAD 2>/dev/null || mb_rc=$?
            if [ "$mb_rc" -gt 1 ]; then
                echo "gen-changelog: ERROR: git merge-base --is-ancestor failed for tag '$vt' (exit $mb_rc)" >&2
                echo "$mb_rc" > "$mb_err_file"
                exit 1
            elif [ "$mb_rc" -eq 1 ]; then
                echo "gen-changelog: WARNING: version tag '$vt' is not an ancestor of HEAD (side branch) — excluded from CHANGELOG.md" >&2
                continue
            fi
            case "$vt" in
                (*-*) rank=0 ;;
                (*)   rank=1 ;;
            esac
            printf '%s\t%s\t%s\n' "$(git rev-list --count "$vt")" "$rank" "$vt"
        done < <(git tag --list "$VERSION_TAG_GLOB" | grep -E "$VERSION_TAG_RE") \
          | sort -t $'\t' -k1,1nr -k2,2nr -k3,3r | cut -f3
    )
    if [ -s "$mb_err_file" ]; then
        rm -f -- "$mb_err_file"
        exit 1
    fi
    rm -f -- "$mb_err_file"

    local kept=() ft ct
    for t in ${tags[@]+"${tags[@]}"}; do
        case "$t" in
            (*-*)
                ct="$(git rev-parse "$t^{commit}")"
                for ft in "${tags[@]}"; do
                    case "$ft" in (*-*) continue ;; esac
                    case "$t" in ("$ft"-*)
                        [ "$(git rev-parse "$ft^{commit}")" = "$ct" ] && continue 2 ;;
                    esac
                done
                ;;
        esac
        kept+=("$t")
    done
    tags=(${kept[@]+"${kept[@]}"})

    echo "<!-- generated by scripts/gen-changelog.sh; do not hand-edit -->"
    echo "# Changelog"
    if [ "${#tags[@]}" -eq 0 ]; then
        render "## [Unreleased]"
        return 0
    fi
    local ver=""
    if [ -f "$ROOT/VERSION" ]; then
        ver="v$(tr -d '[:space:]' < "$ROOT/VERSION")"
    fi
    if [[ "$ver" =~ $VERSION_TAG_RE ]] \
       && ! git rev-parse -q --verify "refs/tags/$ver" >/dev/null \
       && [ -f "$ROOT/docs/release/$ver-notes.md" ]; then
        if ! notes_valid "$ROOT/docs/release/$ver-notes.md"; then
            echo "gen-changelog: ERROR: docs/release/$ver-notes.md fails 'gen-release-notes.sh --check'; fix it before generating" >&2
            exit 1
        fi
        echo
        echo "## [Unreleased]"
        notes_section "$ver" "$ROOT/docs/release/$ver-notes.md"
    else
        render "## [Unreleased]" "${tags[0]}..HEAD"
    fi
    local i=0
    while [ "$i" -lt "${#tags[@]}" ]; do
        t="${tags[$i]}"
        prev=""
        [ $((i + 1)) -lt "${#tags[@]}" ] && prev="${tags[$((i + 1))]}"
        if git show "$t:docs/release/$t-notes.md" > "$notes_tmp" 2>/dev/null && notes_valid "$notes_tmp"; then
            notes_section "$t" "$notes_tmp"
        else
            date="$(git log -1 --format=%ad --date=short "$t")"
            render "## [$t] - $date" "${prev:+$prev..}$t"
        fi
        i=$((i + 1))
    done
    return 0
}

run_generate() {
    mb_err_file="$(mktemp "${TMPDIR:-/tmp}/gen-changelog-mb-err.XXXXXX")" || {
        echo "gen-changelog: mktemp failed" >&2
        exit 1
    }
    notes_tmp="$(mktemp "${TMPDIR:-/tmp}/gen-changelog-notes.XXXXXX")" || {
        echo "gen-changelog: mktemp failed" >&2
        exit 1
    }
    local rc=0
    generate > "$1" &
    gen_pid=$!
    wait "$gen_pid" || rc=$?
    gen_pid=""
    return "$rc"
}

if [ "${1:-}" = "--check" ]; then
    if [ ! -f "$OUT" ]; then
        echo "STALE gen-changelog: CHANGELOG.md is missing — run scripts/gen-changelog.sh"
        exit 1
    fi
    tmp="$(mktemp "${TMPDIR:-/tmp}/gen-changelog.XXXXXX")" || {
        echo "gen-changelog: mktemp failed" >&2
        exit 1
    }
    run_generate "$tmp"
    if cmp -s "$tmp" "$OUT"; then
        echo "OK gen-changelog: CHANGELOG.md is current"
        exit 0
    fi
    missing="$(diff "$OUT" "$tmp" 2>/dev/null | grep -c '^> - ' || true)"
    if [ "$missing" -eq 0 ]; then
        echo "STALE gen-changelog: CHANGELOG.md structure changed with no new entries — run scripts/gen-changelog.sh"
    else
        echo "STALE gen-changelog: CHANGELOG.md is $missing entr(ies) behind — run scripts/gen-changelog.sh"
    fi
    exit 1
fi

tmp="$(mktemp "${TMPDIR:-/tmp}/gen-changelog.XXXXXX")" || {
    echo "gen-changelog: mktemp failed" >&2
    exit 1
}
run_generate "$tmp"
cat "$tmp" > "$OUT"
