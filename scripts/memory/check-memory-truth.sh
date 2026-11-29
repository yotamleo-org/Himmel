#!/usr/bin/env bash
# Report memory notes that tell a session something no longer true on main.
#
# For every top-level *.md of the auto-memory store it reads the body lines
# (front matter skipped) and reports:
#   dead-path   <note>:<line> <path>   a repo path missing on main
#   closed-wait <note>:<line> <KEY>    a ticket named after "wait on|for" or
#                                      "sync with" that the Jira mirror shows Done
#   stale-model <note>:<line> <id>     a model name of a known family that the
#                                      registries on main no longer count as
#                                      current (scripts/lib/current-models.sh)
# then one summary line. It only reports: no note is written, moved or deleted.
#
# A body line starting "Incident YYYY-MM-DD:" (optionally after a list marker or "**")
# records what once went wrong, not what to do, so it is not judged for a dead
# path or a closed wait; nor is any line of its paragraph, up to the next blank
# line or the next list item. The stale-model scan skips only that first line.
# A quoted line (starting ">") is not judged for a stale model either.
# A note whose file name marks it sensitive (secret, token, credential,
# password, keyring, private, keys, env) is never opened, only counted; a
# symlink is never followed.
#
# Env: MEMDIR (store; default derived by scripts/lib/memory-slug.sh),
#      MEMORY_TRUTH_REPO (default this checkout), MEMORY_TRUTH_REF (default
#      origin/main, else main), MEMORY_TRUTH_MIRROR (default
#      ~/.himmel/state/jira-mirror, read as <mirror>/<PROJECT>/<KEY>.md),
#      JIRA_PROJECT_KEY (the project of a bare ticket number; default HIMMEL).
# Exit: 0 nothing found, 1 findings, 2 setup error (no store, repo or ref, or
# a note that cannot be read), and 2 when nothing else was found but some note
# waits on a ticket while the mirror is missing or unreadable.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || exit 2
# shellcheck source=../lib/memory-slug.sh
. "$HERE/../lib/memory-slug.sh"

if [ -z "${MEMDIR:-}" ]; then
    MEMDIR="$(memory_resolve_memdir)" || exit 2
fi
[ -d "$MEMDIR" ] || { printf 'memory-truth: memory dir not found: %s\n' "$MEMDIR" >&2; exit 2; }
REPO="${MEMORY_TRUTH_REPO:-$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)}"
[ -n "$REPO" ] || { echo 'memory-truth: cannot find the repo; set MEMORY_TRUTH_REPO' >&2; exit 2; }
REF="${MEMORY_TRUTH_REF:-}"
if [ -z "$REF" ]; then
    for r in origin/main main; do
        git -C "$REPO" rev-parse -q --verify "$r^{commit}" >/dev/null 2>&1 && { REF="$r"; break; }
    done
fi
[ -n "$REF" ] || { printf 'memory-truth: no origin/main or main in %s; set MEMORY_TRUTH_REF\n' "$REPO" >&2; exit 2; }
MIRROR="${MEMORY_TRUTH_MIRROR:-${HOME:-}/.himmel/state/jira-mirror}"
PROJ="${JIRA_PROJECT_KEY:-HIMMEL}"

TMP="$(tmpdir)" && [ -d "$TMP" ] || exit 2
trap 'rm -rf "$TMP"' EXIT
git -C "$REPO" ls-tree -r --name-only "$REF" > "$TMP/tree" 2>/dev/null && [ -s "$TMP/tree" ] \
    || { printf 'memory-truth: cannot list %s in %s\n' "$REF" "$REPO" >&2; exit 2; }

notes=(); skipped=0
for f in "$MEMDIR"/*.md; do
    [ ! -L "$f" ] && [ -f "$f" ] || continue
    b="$(basename "$f" | tr '[:upper:]' '[:lower:]')"
    if grep -Eq 'secret|token|credential|password|passwd|keyring|private|(^|[-_.])(keys?|env)([-_.]|$)' <<< "$b"; then
        skipped=$((skipped + 1)); continue
    fi
    notes+=("$f")
done

: > "$TMP/raw"
if [ "${#notes[@]}" -gt 0 ]; then
    awk -v proj="$PROJ" '
    FNR == 1 { fileno++ }
    fileno == 1 {
        have[$0] = 1; n = split($0, part, "/"); if (n < 2) next
        top[part[1]] = 1; have[part[1]] = 1; d = part[1]
        for (i = 2; i < n; i++) { d = d "/" part[i]; have[d] = 1 }
        next
    }
    FNR == 1 { fm = ($0 == "---"); inc = 0; name = FILENAME; sub(/.*\//, "", name); if (fm) next }
    fm { if ($0 == "---") fm = 0; next }
    $0 ~ /^[[:space:]]*$/ { inc = 0; next }
    $0 ~ /^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]/ { inc = 0 }
    $0 ~ /^[[:space:]]*(([-*+]|[0-9]+[.)])[[:space:]]+)?(\*\*|_)?Incident [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]:/ { inc = 1; next }
    inc { next }
    {
        line = $0; off = 0
        while (match(line, /[A-Za-z0-9._@+-]+(\/[A-Za-z0-9._@+-]+)+\/?/)) {
            p = substr(line, RSTART, RLENGTH)
            before = (off + RSTART > 1) ? substr($0, off + RSTART - 1, 1) : ""
            after = substr(line, RSTART + RLENGTH, 1)
            off += RSTART + RLENGTH - 1; line = substr(line, RSTART + RLENGTH)
            if (before ~ /[\/~$:]/ || after ~ /[<*{$[]/) continue
            sub(/\.+$/, "", p); slash = (p ~ /\/$/); sub(/\/$/, "", p)
            if (p ~ /-$/) continue
            n = split(p, comp, "/")
            if (!(comp[1] in top)) continue
            if (n < 3 && comp[n] !~ /\./ && !slash && before != "`") continue
            if (!(p in have)) printf "P\t%s\t%d\t%s\n", name, FNR, p
        }
        low = tolower($0); line = $0
        while (match(low, /(wait(s|ed|ing)?[[:space:]]+(on|for)|sync(s|ed|ing)?[[:space:]]+with)[[:space:]]+/)) {
            rest = substr(line, RSTART + RLENGTH)
            low = substr(low, RSTART + RLENGTH); line = rest
            if (match(rest, /[;!?()]|\."?[[:space:]]|\."?$| — /)) rest = substr(rest, 1, RSTART - 1)
            if (match(rest, /^[0-9][0-9][0-9]+/)) printf "W\t%s\t%d\t%s-%s\n", name, FNR, proj, substr(rest, 1, RLENGTH)
            while (match(rest, /[A-Z][A-Z0-9]+-[0-9]+/)) {
                printf "W\t%s\t%d\t%s\n", name, FNR, substr(rest, RSTART, RLENGTH)
                rest = substr(rest, RSTART + RLENGTH)
            }
        }
    }' "$TMP/tree" "${notes[@]}" > "$TMP/raw" \
        || { printf 'memory-truth: could not read every note in %s\n' "$MEMDIR" >&2; exit 2; }
fi
if [ "${#notes[@]}" -gt 0 ]; then
    mkdir "$TMP/reg" "$TMP/body" || exit 2
    for reg in scripts/lanes/lanes.json scripts/cr/critics.json scripts/lanes/lib/model-prices.tsv; do
        git -C "$REPO" show "$REF:$reg" > "$TMP/reg/${reg##*/}" 2>/dev/null && [ -s "$TMP/reg/${reg##*/}" ] \
            || { printf 'memory-truth: cannot read the model registry %s at %s in %s\n' "$reg" "$REF" "$REPO" >&2; exit 2; }
    done
    awk -v dir="$TMP/body" '
    FNR == 1 { if (out != "") close(out); fm = ($0 == "---"); name = FILENAME; sub(/.*\//, "", name); out = dir "/" name }
    fm { print "" > out; if (FNR > 1 && $0 == "---") fm = 0; next }
    /^[[:space:]]*([-*][[:space:]]+)?(\*\*|_)?Incident [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/ || /^[[:space:]]*>/ { print "" > out; next }
    { print > out }' "${notes[@]}" || { printf 'memory-truth: could not read every note in %s\n' "$MEMDIR" >&2; exit 2; }
    # shellcheck source=../lib/current-models.sh
    . "$HERE/../lib/current-models.sh" || exit 2
    bodies=("$TMP/body"/*.md)
    : > "$TMP/stale"
    if [ -e "${bodies[0]}" ]; then
        CURRENT_MODELS_LANES="$TMP/reg/lanes.json" CURRENT_MODELS_CRITICS="$TMP/reg/critics.json" \
            CURRENT_MODELS_PRICES="$TMP/reg/model-prices.tsv" current_models_stale "${bodies[@]}" > "$TMP/stale" \
            || { echo 'memory-truth: the stale-model scan could not run' >&2; exit 2; }
    fi
    awk -F '\t' '{ name = $1; sub(/.*\//, "", name); printf "M\t%s\t%d\t%s\n", name, $2, $3 }' "$TMP/stale" >> "$TMP/raw" \
        || { echo 'memory-truth: could not record the stale-model findings' >&2; exit 2; }
fi
unverified=0; mirror_ok=1
if awk -F '\t' '$1 == "W" { f = 1 } END { exit !f }' "$TMP/raw" && ! { [ -d "$MIRROR" ] && [ -x "$MIRROR" ]; }; then
    unverified=1; mirror_ok=0
fi
awk -F '\t' '$1 == "P" { print $4 }' "$TMP/raw" | git -C "$REPO" check-ignore --no-index --stdin > "$TMP/ignored" 2>/dev/null
awk -F '\t' 'FILENAME == ARGV[1] { ign[$0] = 1; next } !($1 == "P" && ($4 in ign))' "$TMP/ignored" "$TMP/raw" > "$TMP/kept"

found=0
while IFS=$'\t' read -r kind name lno what; do
    case "$kind" in
        P) printf 'dead-path %s:%s %s\n' "$name" "$lno" "$what"; found=$((found + 1)) ;;
        M) printf 'stale-model %s:%s %s\n' "$name" "$lno" "$what"; found=$((found + 1)) ;;
        W)
            [ "$mirror_ok" = 1 ] || continue
            mf="$MIRROR/${what%%-*}/$what.md"
            if { [ -d "${mf%/*}" ] && [ ! -x "${mf%/*}" ]; } || { [ -f "$mf" ] && [ ! -r "$mf" ]; }; then
                unverified=1
            elif [ -f "$mf" ] && grep -q '^statusCategory: "Done"$' "$mf"; then
                printf 'closed-wait %s:%s %s (Done in the Jira mirror)\n' "$name" "$lno" "$what"; found=$((found + 1))
            fi ;;
    esac
done < <(sort -u "$TMP/kept" | sort -t "$(printf '\t')" -k2,2 -k3,3n)

[ "$unverified" = 0 ] || printf 'memory-truth: Jira mirror missing or unreadable at %s; waited-on tickets were not checked\n' "$MIRROR" >&2
printf 'memory-truth: %d finding(s) in %d note(s) checked against %s; %d skipped as sensitive\n' \
    "$found" "${#notes[@]}" "$REF" "$skipped"
[ "$found" -eq 0 ] || exit 1
[ "$unverified" = 0 ] || exit 2
