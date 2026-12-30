#!/usr/bin/env bash
# Generate CHANGELOG.md in plain English from the commit history, newest release first.
# Usage: bash scripts/gen-changelog.sh [--check]   (--check prints OK or STALE and writes nothing)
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

# shellcheck disable=SC2016
CL_CLASSIFY_AWK='
function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
function cap(s) { return toupper(substr(s, 1, 1)) substr(s, 2) }
function jargon(t, skipid,   l) {
    l = tolower(t)
    if (l ~ /scripts\/|docs\/|\.github|node_modules/) return 1
    if (l ~ /\.(sh|mjs|cjs|js|ts|py|json|jsonl|tsv|yml|yaml|toml|md|html|lock)([^a-z0-9]|$)/) return 1
    if (l ~ /(^|[^a-z0-9-])--[a-z]/) return 1
    if (l ~ /(^|[^a-z0-9])(feat|fix|chore|docs|test|refactor|perf|ci|build|style)(\([^)]*\))?:/) return 1
    if (l ~ /#[0-9]+/ || (!skipid && l ~ /[a-z]+-[0-9]+/)) return 1
    if (l ~ /(^|[^a-z0-9])(guard|block|require|wire|enforce|deny|chief|worker)-[a-z]/) return 1
    if (l ~ /[a-z]+-[a-z]+-[a-z]+/) return 1
    if (l ~ /(pre|post)-(commit|push|merge|tool)|session-(start|end)|(pre|post)tooluse|session(start|end)/) return 1
    if (l ~ /(^|[^a-z0-9])(hooks?|guards?|chiefs?|workers?|critics?|subagents?|retask|nonce|allowlist|denylist|sentinel|shards?|lint|linter|linters|fixtures?|ledger|mcp|stdin|stdout|stderr|pid|symlinks?|regex|argv|bash|awk|sed|bus|pr|prs|ci|cr|operator|bank|banks|ruling|ruled|specs?|escalations?|dispatch|dispatched|legs?|daem(on)|bridge|probe|preflight|profiles?|bypass|claudex|sandbox|srt|agy|slice|wave|usd)([^a-z0-9]|$)/) return 1
    if (l ~ /(^|[^a-z0-9])[a-z][0-9]+[a-z]?([^a-z0-9]|$)/ || l ~ /\$[0-9]/) return 1
    if (l ~ /[a-z]+_[a-z]+/ || t ~ /[A-Z][A-Z0-9]*_[A-Z0-9_]+/) return 1
    if (l ~ /\/[a-z0-9_.-]+\/[a-z]/) return 1
    if (l ~ /[a-z][a-z]+\.[a-z][a-z][a-z]+/) return 1
    return 0
}
function sentence(s) {
    if (match(s, /[.!?]( |$)/)) return substr(s, 1, RSTART)
    return s
}
function summary(body,   n, ln, i, started, out, s1, rest, s2, both) {
    n = split(body, ln, "\n"); started = 0; out = ""
    for (i = 1; i <= n; i++) {
        if (!started) { if (ln[i] ~ /^## User summary[ \t]*$/) started = 1; continue }
        if (ln[i] ~ /^##/) break
        if (ln[i] ~ /^[ \t]*$/) { if (out != "") break; continue }
        out = out (out == "" ? "" : " ") trim(ln[i])
    }
    if (out == "" || out ~ /^([-*|`]|[0-9]+[.)] )/) return ""
    s1 = sentence(out)
    rest = trim(substr(out, length(s1) + 1))
    both = s1
    if (rest != "") { s2 = sentence(rest); both = s1 " " s2 }
    if (length(both) <= 300 && !jargon(both)) return both
    if (length(s1) <= 200 && !jargon(s1)) return s1
    return ""
}
BEGIN {
    RS = "\036"
    n = split("config-ui:Config UI|jira:Jira|telegram:Telegram|graphify:Graphify|lanes:Model lanes|api-lane:API lane|qmd:Search|himmelctl:himmelctl|update:Updates|doctor:Doctor|obsidian-triage:Obsidian triage|release:Releases|setup:Setup|t3:T3 Code|codex:Codex|ci:CI", pair, "|")
    for (i = 1; i <= n; i++) { split(pair[i], kv, ":"); area[kv[1]] = kv[2] }
    n = split("config-ui jira telegram graphify qmd himmelctl update doctor obsidian-triage release setup codex", uf, " ")
    for (i = 1; i <= n; i++) user[uf[i]] = 1
}
{
    rec = $0; sub(/^\n+/, "", rec)
    if (rec == "") next
    nl = index(rec, "\n")
    if (nl == 0) { subj = rec; body = "" }
    else {
        subj = substr(rec, 1, nl - 1)
        rest = substr(rec, nl + 1); k = index(rest, "\037")
        body = k ? substr(rest, k + 2) : ""
    }
    TAB = "\t"
    if (match(subj, /^[a-z]+\([^)]*\)!?:+ /)) {
        type = substr(subj, 1, index(subj, "(") - 1)
        scope = substr(subj, index(subj, "(") + 1, index(subj, ")") - index(subj, "(") - 1)
        text = trim(substr(subj, RLENGTH + 1))
        lab = (scope in area) ? area[scope] : cap(scope)
        head = text; sub(/\.+$/, "", head); head = cap(head)
        sm = summary(body)
        if (jargon(head) && sm != "") {
            head = sentence(sm); sm = trim(substr(sm, length(head) + 1))
            sub(/\.+$/, "", head)
        }
        if ((type == "feat" || type == "fix") && (scope in user) && head != "" && length(head) <= 160 && !jargon(head)) {
            print (type == "feat" ? 1 : 2) TAB lab TAB "- **" head "**" (sm == "" ? "" : " — " sm)
        } else print 5 TAB lab TAB 1
        next
    }
    if (subj ~ /^feat[:(]/) { rank = 1; legacy = 1 }
    else if (subj ~ /^fix[:(]/) { rank = 2; legacy = 1 }
    else if (match(subj, /^(chore|refactor|docs|test|ci|build|perf|style)[:(]/)) { ty = substr(subj, 1, RLENGTH - 1); print 5 TAB ((ty in area) ? area[ty] : cap(ty)) TAB 1; next }
    else { rank = 4; legacy = 0 }
    t = subj
    if (legacy) { i = index(subj, ": "); if (i) t = substr(subj, i + 2) }
    if ((legacy || rank == 4) && jargon(t, 1)) { print 5 TAB "Other" TAB 1; next }
    print rank TAB "" TAB "- " t
}
'

# shellcheck disable=SC2016
CL_FORMAT_AWK='
function flush_hood() {
    if (hood_area == "") return
    if (hood_n >= 20) printf "- %s: %d change%s\n", hood_area, hood_n, (hood_n == 1 ? "" : "s")
    else { rest_n += hood_n; rest_areas++ }
    hood_area = ""; hood_n = 0
}
BEGIN { FS = "\t"; rank = 0 }
{
    if ($1 != rank) {
        flush_hood()
        rank = $1; cur = ""
        print ""
        if (rank == 1) print "### Added"
        else if (rank == 2) print "### Fixed"
        else if (rank == 4) print "### Other"
        else {
            print "### Under the hood"; print ""
            print "Internal work and changes too technical to describe here; the git log has the per-commit record."
            print ""
        }
    }
    if (rank == 5) {
        if ($2 != hood_area) { flush_hood(); hood_area = $2 }
        hood_n++
        next
    }
    if ($2 != "" && $2 != cur) { print ""; print "#### " $2; cur = $2 }
    print $3
}
END {
    flush_hood()
    if (rest_n > 0) printf "- Everything else: %d change%s across %d area%s\n", rest_n, (rest_n == 1 ? "" : "s"), rest_areas, (rest_areas == 1 ? "" : "s")
}
'

render_notes() {
    echo
    echo "## [Unreleased]"
    git log --invert-grep --grep='^chore(release): .*list the new release notes under Unreleased' \
        --format='%x1e%b' "$1" \
        | python3 -I "$SCRIPT_DIR/lib/release_note.py" render
}

render() {
    local heading="$1" range="${2:-}"
    echo
    echo "$heading"
    git log --no-merges --format='%s%n%x1f%n%b%x1e' ${range:+"$range"} \
        | cc_strip_keys \
        | LC_ALL=C awk "$CL_CLASSIFY_AWK" \
        | LC_ALL=C sort -s -t $'\t' -k1,1n -k2,2 \
        | LC_ALL=C awk "$CL_FORMAT_AWK"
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
        if [ -n "$(notes_date "$ROOT/docs/release/$ver-notes.md")" ]; then
            echo
            echo "## [Unreleased]"
            notes_section "$ver" "$ROOT/docs/release/$ver-notes.md"
        else
            render_notes "${tags[0]}..HEAD"
        fi
    else
        render_notes "${tags[0]}..HEAD"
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
