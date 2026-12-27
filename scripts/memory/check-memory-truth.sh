#!/usr/bin/env bash
# Report memory notes that tell a session something no longer true on main. Reports only (writes, moves, deletes nothing): `dead-path <note>:<line> <path>`, `closed-wait <note>:<line> <KEY>` (a ticket after "wait on|for" or "sync with" the Jira mirror shows Done), `stale-model <note>:<line> <id>`, `known-wrong <note>:<line> <ledger file>:<row>` (a note line holds a line the correction ledger records as wrong), `dead-flag <note>:<line> <script> <flag>` (a backticked call of a script on main with a flag that neither the script nor a script it names has; no finding when the script hands its arguments on), `stale-lane <note>:<line> <lane>` (a line that tells a session to use a lane whose row is gone from the lane registry; a sentence with a word such as not, instead, without or until gives no stale-lane finding, whichever lane the word is about), then one summary line. `info stale-lane` names a lane the registry marks dormant. `info dead-decision <note>:<line> <N>` ("decision N" or "ruling N" with a number at or above the first ledger id that no ledger row, verbatim file or docs/decisions record has) stands apart because the ledger has gaps. An info line is no finding and leaves the exit code alone. An `Incident YYYY-MM-DD:` paragraph is not judged, up to the next blank line or list item; a quoted line is skipped for stale-model, dead-flag, dead-decision and stale-lane only; a note named like a secret (secret, token, credential, password, keyring, private, keys, env) is counted, never opened; symlinks are not followed.
# Env: MEMORY_TRUTH_LEDGER (correction ledger folder; default ~/.himmel/state/memory-corrections), MEMORY_TRUTH_RULINGS (rulings ledger; default <handover folder>/<user>/<repo>/specs/decisions/rulings-in-force.jsonl), MEMDIR (store; default derived by scripts/lib/memory-slug.sh), MEMORY_TRUTH_REPO (default this checkout), MEMORY_TRUTH_REF (default origin/main, else main), MEMORY_TRUTH_MIRROR (default ~/.himmel/state/jira-mirror, read as <mirror>/<PROJECT>/<KEY>.md), JIRA_PROJECT_KEY (default HIMMEL), MEMORY_TRUTH_OWN (the notes' own folder, such as the vault: a path, or a script named with a flag, that exists there is not reported dead; default none).
# Exit: 0 nothing found, 1 findings, 2 setup error (no store, repo or ref, an unreadable note), and 2 when nothing else was found but a note waits on a ticket while the mirror is missing or unreadable.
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
{ [ -r "$MEMDIR" ] && [ -x "$MEMDIR" ]; } || { printf 'memory-truth: cannot read the memory dir: %s\n' "$MEMDIR" >&2; exit 2; }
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

read_notes() {
    local tree="$1" rules="$2" lanes="$3" bodies="$4"
    shift 4
    LC_ALL=C awk -v proj="$PROJ" -v tree="$tree" -v rules="$rules" -v lanelist="$lanes" -v dir="$bodies" '
    function claim(kind, token) { printf "%s\t%s\t%d\t%s\t%s\n", kind, name, FNR, token, set }
    function holds(text, pcs,   a, n, i, pos, k) {
        n = split(pcs, a, "\001"); pos = 1
        for (i = 1; i <= n; i++) {
            k = index(substr(text, pos), a[i]); if (!k) return 0
            pos += k - 1 + length(a[i])
        }
        return 1
    }
    function repo_paths(   line, off, p, before, after, slash, n, comp) {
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
            if (!(p in have)) claim("P", p)
        }
    }
    function waits(   low, line, rest) {
        low = tolower($0); line = $0
        while (match(low, /(wait(s|ed|ing)?[[:space:]]+(on|for)|sync(s|ed|ing)?[[:space:]]+with)[[:space:]]+/)) {
            rest = substr(line, RSTART + RLENGTH)
            low = substr(low, RSTART + RLENGTH); line = rest
            if (match(rest, /[;!?()]|\."?[[:space:]]|\."?$| — /)) rest = substr(rest, 1, RSTART - 1)
            if (match(rest, /^[0-9][0-9][0-9]+/)) claim("W", proj "-" substr(rest, 1, RLENGTH))
            while (match(rest, /[A-Z][A-Z0-9]+-[0-9]+/)) {
                claim("W", substr(rest, RSTART, RLENGTH))
                rest = substr(rest, RSTART + RLENGTH)
            }
        }
    }
    function known_wrong(   line, r) {
        line = $0; gsub(/[ \t]+/, " ", line)
        for (r = 1; r <= nr; r++) if (holds(line, pc[r])) claim("K", id[r])
    }
    function flag_word(script, w,   m, i, alt, f, rest, clean) {
        m = split(w, alt, "|"); clean = 1
        for (i = 1; i <= m; i++) {
            sub(/^\[+/, "", alt[i])
            if (!match(alt[i], /^--[A-Za-z][A-Za-z0-9_-]*/)) { clean = 0; continue }
            f = substr(alt[i], 1, RLENGTH); rest = substr(alt[i], RLENGTH + 1)
            if (f !~ /-$/ && f != "--help" && f != "--version" && rest ~ /^([]=,.:)]|$)/) claim("F", script " " f)
        }
        return clean
    }
    function span_flags(span,   n, w, i, script) {
        n = split(span, w, /[ \t]+/); i = 1
        if (w[1] == "bash" || w[1] == "node" || w[1] == "python3" || w[1] == "bun") i = 2
        script = w[i]; sub(/^\.\//, "", script)
        if (!(script in file)) return
        while (++i <= n && w[i] != "--") {
            if (w[i] ~ /^("[^"]*"|\047[^\047]*\047)$/) continue
            if (w[i] ~ /^\[*--[A-Za-z]/ && w[i] !~ /["\047;&(]/ && flag_word(script, w[i])) continue
            if (w[i] ~ /["\047|;&(]/) return
        }
    }
    function flags(   n, part, bare, i, k, pre, post, said) {
        n = split($0, part, "`")
        if (n % 2 == 0) return
        for (k = 1; k <= n; k++) { bare[k] = part[k]; if (k % 2 == 0) gsub(/[.;!?]/, "", bare[k]) }
        for (i = 2; i < n; i += 2) {
            pre = bare[1]; for (k = 2; k < i; k++) pre = pre " " bare[k]
            post = bare[i + 1]; for (k = i + 2; k <= n; k++) post = post " " bare[k]
            while (match(pre, /[.;!?][ \t]/)) pre = substr(pre, RSTART + RLENGTH)
            if (match(post, /[.;!?]([ \t]|$)/)) post = substr(post, 1, RSTART - 1)
            said = tolower(pre " " part[i] " " post); gsub(/\342\200\231/, "\047", said)
            if (said ~ /(^|[^a-z])(never|not|removed|cannot)([^a-z]|$)/ || said ~ /n\047t([^a-z]|$)/) continue
            span_flags(part[i])
        }
    }
    function decisions(   low, many, rest, len) {
        low = tolower($0)
        while (match(low, /(^|[^a-z0-9_-])(decision|ruling)s?[ \t]+[1-9]/)) {
            many = (substr(low, RSTART, RLENGTH) ~ /s[ \t]+[1-9]$/)
            rest = substr(low, RSTART + RLENGTH - 1); low = rest
            while (match(rest, /^[1-9][0-9]*/)) {
                len = RLENGTH
                if (len > 6 || substr(rest, len + 1) ~ /^([a-z_\/%-]|[.:][0-9]|[ \t]+of[ \t]+[0-9])/ || (!many && substr(rest, len + 1) ~ /^,[0-9]/)) break
                claim("D", substr(rest, 1, len)); rest = substr(rest, len + 1)
                if (!many || !match(rest, /^([ \t]*(,|&|and[ \t]|or[ \t]))+[ \t]*/)) break
                rest = substr(rest, RLENGTH + 1)
            }
        }
    }
    function told(pre, post, needs_word,   near) {
        if (post ~ /^([a-z0-9_\/-]|[.][a-z0-9]|[ \t]+[0-9])/) return 0
        if (pre ~ /(--lane[ =]|_lane=)["`]?$/) return 1
        sub(/["`*]+$/, "", pre)
        near = (pre ~ /[ \t]lane[ \t]+$/ || post ~ /^["`*]*[ \t]+lane([^a-z]|$)/)
        if (needs_word && !near) return 0
        sub(/[ \t]lane[ \t]+$/, " ", pre); sub(/[ \t](the|a|an|our)[ \t]+$/, " ", pre)
        if (pre ~ /(^|[^a-z-])(use|uses|using|pick|choose|prefer|try|launch|start)[ \t]+$/) return 1
        if (pre !~ /[ \t](to|on|via|through|with|over)[ \t]+$/) return 0
        while (match(pre, /[.;:!?][ \t]/)) pre = substr(pre, RSTART + RLENGTH)
        return pre ~ /(^|[^a-z-])((use|route|send|dispatch|delegate|run|hand|give|assign|go|default|fall|switch|move|launch|start|belong|keep|put)s?|goes|dispatches|switches)[ \t]/
    }
    function unsaid(pre, post,   both, task) {
        while (match(pre, /[.;!?][ \t]/)) pre = substr(pre, RSTART + RLENGTH)
        if (match(post, /[.;!?]([ \t]|$)/)) post = substr(post, 1, RSTART - 1)
        both = pre " @ " post
        if (both ~ /(^|[^a-z])(never|not|no|cannot|without|instead|unless|until|avoid|stop|formerly|forbidden|parked)([^a-z]|$)/) return 1
        task = post; sub(/^["`*]*([ \t]+lane)?[ \t]+(to|for)[ \t]+(retir|remov|drop|delet|replac|deprecat|disabl|decommission|refus|supersed)[a-z]*/, "", task)
        if ((pre " @ " task) ~ /retir|remov|drop|delet|replac|deprecat|disabl|dormant|decommission|refus|supersed|n\047t([^a-z]|$)/) return 1
        if (pre ~ /(^|[^a-z])(was|were|had|used)([^a-z]|$)/) return 1
        if (pre ~ /(^|[^a-z])(old|former|dead|down|before|gone)[ \t]+["`*]*$/) return 1
        return post ~ /^["`*]*([ \t]+lane)?([ \t]+(is|was|were|has been|had been))?[ \t]+(old|former|dead|down|gone|was|were|before)([^a-z]|$)/
    }
    function lanes(   low, i, at, off, rest) {
        low = tolower($0); gsub(/\342\200\231/, "\047", low)
        for (i = 1; i <= nl; i++) {
            if (opt[i] != "" && index($0, opt[i])) continue
            rest = low; off = 0
            while ((at = index(rest, lane[i])) > 0) {
                off += at - 1; rest = substr(rest, at + length(lane[i]))
                if (told(substr(low, 1, off), rest, needs[i]) && !unsaid(substr(low, 1, off), rest)) { claim(state[i], lane[i]); break }
                off += length(lane[i])
            }
        }
    }
    BEGIN {
        while ((got = (getline l < lanelist)) > 0) { nl++; split(l, part, "\t"); state[nl] = part[1]; lane[nl] = part[2]; needs[nl] = part[3]; opt[nl] = part[4] }
        if (got < 0) exit 2
        while ((got = (getline l < tree)) > 0) {
            have[l] = file[l] = 1; n = split(l, part, "/"); if (n < 2) continue
            top[part[1]] = 1; have[part[1]] = 1; d = part[1]
            for (i = 2; i < n; i++) { d = d "/" part[i]; have[d] = 1 }
        }
        if (got < 0) exit 2
        while ((got = (getline l < rules)) > 0) {
            split(l, part, "\t")
            if (part[1] == "R") { nr++; id[nr] = part[2]; pc[nr] = part[3] }
        }
        if (got < 0) exit 2
    }
    FNR == 1 {
        if (out != "") close(out)
        name = FILENAME; sub(/.*\//, "", name); out = dir "/" name
        fm = ($0 == "---"); inc = carry = 0
    }
    {
        front = fm; empty = ($0 ~ /^[[:space:]]*$/)
        if (empty || $0 ~ /^[[:space:]]*([-*+]|[0-9]+[.)])[[:space:]]/) inc = carry = 0
        if ($0 ~ /^[[:space:]]*(([-*+]|[0-9]+[.)])[[:space:]]+)?(\*\*|_)?Incident [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]:/) inc = 1
        set = (front ? "f" : "") (inc ? "i" : "") (carry ? "c" : "") ($0 ~ /^[[:space:]]*>/ ? "q" : "")
        if (set == "") set = "-"
        if (front && FNR > 1 && $0 == "---") { fm = 0; carry = inc; inc = 0 }
        print (set ~ /[fiq]/ ? "" : $0) > out
        if (empty) next
        repo_paths(); waits(); known_wrong(); flags(); decisions(); lanes()
    }' "$@"
}

rulings_file() (
    [ -z "${MEMORY_TRUTH_RULINGS+set}" ] || { printf '%s' "$MEMORY_TRUTH_RULINGS"; exit 0; }
    # shellcheck source=../lib/load-dotenv.sh
    . "$HERE/../lib/load-dotenv.sh" || exit 0
    # shellcheck source=../lib/handover-path.sh
    . "$HERE/../lib/handover-path.sh" || exit 0
    root="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" && root="${root%/.git}" && cd "$root" || exit 0
    load_dotenv --root "$root" HANDOVER_DIR USER_SLUG >/dev/null 2>&1
    folder="$(handover_root 2>/dev/null)" && [ -n "${USER_SLUG:-}" ] || exit 0
    printf '%s/%s/%s/specs/decisions/rulings-in-force.jsonl' "$folder" "$USER_SLUG" "${root##*/}"
)

kw_used=0; kw_bad=0
LEDGER="${MEMORY_TRUTH_LEDGER:-${HOME:-}/.himmel/state/memory-corrections}"
ledger_rules() {
    local f lfiles=()
    : > "$TMP/rules"
    for f in "$LEDGER"/*.tsv; do
        [ ! -L "$f" ] && [ -f "$f" ] || continue
        if [ -r "$f" ]; then lfiles+=("$f"); else printf 'memory-truth: ledger file not readable, skipped: %s\n' "${f##*/}" >&2; fi
    done
    [ "${#lfiles[@]}" -gt 0 ] || return 0
    awk -F '\t' -v OFS='\t' '
    function fold(t) { gsub(/[ \t]+/, " ", t); return t }
    function pieces(t,   a, n, i, out) {
        n = split(t, a, / [.][.][.] /); out = ""
        for (i = 1; i <= n; i++) { if (a[i] == "") return ""; out = out (i > 1 ? "\001" : "") a[i] }
        return out
    }
    function holds(text, pcs,   a, n, i, pos, k) {
        n = split(pcs, a, "\001"); pos = 1
        for (i = 1; i <= n; i++) {
            k = index(substr(text, pos), a[i]); if (!k) return 0
            pos += k - 1 + length(a[i])
        }
        return 1
    }
    FNR == 1 { base = FILENAME; sub(/.*\//, "", base); next }
    { sub(/\r$/, "") }
    $0 ~ /^[[:space:]]*$/ { next }
    NF != 7 { print "B"; next }
    $4 != "applied" { next }
    {
        old = fold($5); if (length(old) < 25) next
        p = pieces(old); if (p == "") next
        if (holds(fold($7), p)) next
        print "R", base ":" FNR, p
    }' "${lfiles[@]}" > "$TMP/rules" \
        || { printf 'memory-truth: could not read every ledger file in %s\n' "$LEDGER" >&2; return 2; }
    kw_bad="$(grep -c '^B$' "$TMP/rules")"
    kw_used="$(grep -c '^R' "$TMP/rules")"
    return 0
}
ledger_rules 2> "$TMP/ledger-err"; ledger_rc=$?

: > "$TMP/raw"
if [ "${#notes[@]}" -gt 0 ]; then
    mkdir "$TMP/reg" "$TMP/body" || exit 2
    # shellcheck source=../lib/resolve-node.sh
    . "$HERE/../lib/resolve-node.sh" || exit 2
    node="$(resolve_node)" || { echo 'memory-truth: no node runtime found' >&2; exit 2; }
    "$node" "$HERE/retired-lanes.cjs" "$REPO" "$REF" > "$TMP/lanes" 2> "$TMP/lane-err" \
        || { printf 'memory-truth: cannot read the lane registry at %s in %s\n' "$REF" "$REPO" >&2; exit 2; }
    read_notes "$TMP/tree" "$TMP/rules" "$TMP/lanes" "$TMP/body" "${notes[@]}" > "$TMP/claims" \
        || { printf 'memory-truth: could not read every note in %s\n' "$MEMDIR" >&2; exit 2; }
    awk -F '\t' -v OFS='\t' '
        BEGIN { skip["P"] = skip["W"] = "[fi]"; skip["K"] = "[ic]"; skip["F"] = skip["D"] = skip["L"] = skip["O"] = "[fiq]" }
        $5 !~ skip[$1] { print $1, $2, $3, $4 }' "$TMP/claims" > "$TMP/sifted" \
        || { echo 'memory-truth: could not sort the claims by setting' >&2; exit 2; }
    awk -F '\t' -v asked="$TMP/asked" '$1 == "F" || $1 == "D" { print > asked; next } { print }' "$TMP/sifted" > "$TMP/raw" \
        || { echo 'memory-truth: could not split the claims' >&2; exit 2; }
    if [ -s "$TMP/asked" ]; then
        rulings=""
        ! grep -q '^D' "$TMP/asked" || rulings="$(rulings_file)"
        "$node" "$HERE/judge-claims.cjs" "$REPO" "$REF" "$TMP/tree" "$rulings" < "$TMP/asked" >> "$TMP/raw" 2> "$TMP/judge-err" \
            || { echo 'memory-truth: the flags and decision numbers could not be checked' >&2; exit 2; }
    fi
    reg="$(bash "$HERE/../lib/supported-models.sh" path)" || exit 2
    git -C "$REPO" show "$REF:$reg" > "$TMP/reg/models.json" 2>/dev/null && [ -s "$TMP/reg/models.json" ] \
        || { printf 'memory-truth: cannot read the model registry %s at %s in %s\n' "$reg" "$REF" "$REPO" >&2; exit 2; }
    # shellcheck source=../lib/current-models.sh
    . "$HERE/../lib/current-models.sh" || exit 2
    bodies=("$TMP/body"/*.md)
    : > "$TMP/stale"
    if [ -e "${bodies[0]}" ]; then
        LC_ALL=C SUPPORTED_MODELS_FILE="$TMP/reg/models.json" current_models_stale "${bodies[@]}" > "$TMP/stale" \
            || { echo 'memory-truth: the stale-model scan could not run' >&2; exit 2; }
    fi
    awk -F '\t' '{ name = $1; sub(/.*\//, "", name); printf "M\t%s\t%d\t%s\n", name, $2, $3 }' "$TMP/stale" >> "$TMP/raw" \
        || { echo 'memory-truth: could not record the stale-model findings' >&2; exit 2; }
fi
cat "$TMP/ledger-err" >&2
[ ! -f "$TMP/judge-err" ] || cat "$TMP/judge-err" >&2
[ ! -f "$TMP/lane-err" ] || grep '^memory-truth: ' "$TMP/lane-err" >&2
[ "$ledger_rc" = 0 ] || exit 2
unverified=0; mirror_ok=1
if awk -F '\t' '$1 == "W" { f = 1 } END { exit !f }' "$TMP/raw" && ! { [ -d "$MIRROR" ] && [ -x "$MIRROR" ]; }; then
    unverified=1; mirror_ok=0
fi
awk -F '\t' '$1 == "P" { print $4 }' "$TMP/raw" | git -C "$REPO" check-ignore --no-index --stdin > "$TMP/ignored" 2>/dev/null
awk -F '\t' 'FILENAME == ARGV[1] { ign[$0] = 1; next } !($1 == "P" && ($4 in ign))' "$TMP/ignored" "$TMP/raw" > "$TMP/kept"

found=0
while IFS=$'\t' read -r kind name lno what; do
    case "$kind" in
        P) [ -z "${MEMORY_TRUTH_OWN:-}" ] || [ ! -e "$MEMORY_TRUTH_OWN/$what" ] || continue
           printf 'dead-path %s:%s %s\n' "$name" "$lno" "$what"; found=$((found + 1)) ;;
        M) printf 'stale-model %s:%s %s\n' "$name" "$lno" "$what"; found=$((found + 1)) ;;
        K) printf 'known-wrong %s:%s %s\n' "$name" "$lno" "$what"; found=$((found + 1)) ;;
        F) [ -z "${MEMORY_TRUTH_OWN:-}" ] || [ ! -e "$MEMORY_TRUTH_OWN/${what%% *}" ] || continue
           printf 'dead-flag %s:%s %s\n' "$name" "$lno" "$what"; found=$((found + 1)) ;;
        D) printf 'info dead-decision %s:%s %s\n' "$name" "$lno" "$what" ;;
        L) printf 'stale-lane %s:%s %s\n' "$name" "$lno" "$what"; found=$((found + 1)) ;;
        O) printf 'info stale-lane %s:%s %s (dormant)\n' "$name" "$lno" "$what" ;;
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
[ "$kw_used" -gt 0 ] || printf 'memory-truth: known-wrong is not configured: no usable row in the correction ledger %s\n' "$LEDGER" >&2
kwsum=""
if [ "$kw_used" -gt 0 ] || [ "$kw_bad" -gt 0 ]; then
    kwsum="; known-wrong: $kw_used ledger row(s) used, $kw_bad malformed row(s) skipped"
fi
printf 'memory-truth: %d finding(s) in %d note(s) checked against %s; %d skipped as sensitive%s\n' \
    "$found" "${#notes[@]}" "$REF" "$skipped" "$kwsum"
[ "$found" -eq 0 ] || exit 1
[ "$unverified" = 0 ] || exit 2
