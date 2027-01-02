# shellcheck shell=bash
# guard-empty-expansion.sh — re-read a command with its variable expansions
# removed.
# shellcheck disable=SC2016 # sed program text: the `$` is a regex literal
# An escaped backslash and a removed \$name stand as the marks 003 and 002 until
# the awk pass is done; a $ before such a mark must not open a ${ of its own.
_GEE_SED=$'s/\\\\\\\\/\003/g; s/\\\\\\$([A-Za-z_][A-Za-z0-9_]*|[0-9@*#?!])(:[A-Za-z]|\\[[^]]*\\])*/\002/g; s/\\$([A-Za-z_][A-Za-z0-9_]*|[0-9@*#?!])(:[A-Za-z]|\\[[^]]*\\])*//g'
_GEE_MARKS=$'s/[$]\002+/$\\\\/g; s/\002//g; s/\003/\\\\\\\\/g'
# A redirect whose whole target was removed gets an empty word as its target.
_GEE_TARGET=$'s/([<>][ \t]*)([;)\001]|$)/\\1""\\2/g; s/([<>][ \t]+)([|]|&&)/\\1""\\2/g'
# shellcheck disable=SC2016 # awk program text
_GEE_AWK='{
  s = $0; out = ""; n = length(s); i = 1; hard = 0; k = 0; eb = 0; chk = 0
  safe = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_:+=?#%/@*^,.~ -}"
  while (i <= n) {
    if (chk && length(out) == ol && substr(s, i, 1) == "\"" && (ol < 2 || substr(out, ol - 1, 1) != "$")) out = substr(out, 1, ol - 1)
    chk = 0; c = substr(s, i, 1)
    if (c == "$" && substr(s, i + 1, 1) == "{") {
      depth = 1; i += 2; q = ""; bt = 0; L = 0; h0 = hard; hard = 0; bs = i
      chk = eb; eb = 0; ol = length(out)
      while (i <= n && depth > 0) {
        c = substr(s, i, 1)
        if (!(c == "$" && substr(s, i + 1, 1) == "{") && index(safe, c) == 0) hard = 1
        if (q == "\047") { if (c == "\047") q = "" }
        else if (c == "\\") i++
        else if (bt) { if (c == "`") bt = 0 }
        else if (c == "`") { bt = 1; hard = 1 }
        else if (c == "\047" && q == "") q = "\047"
        else if (c == "\"") q = (q == "\"") ? "" : "\""
        else if (c == "$" && substr(s, i + 1, 1) == "(") { L++; sq[L] = q; sp[L] = 0; q = ""; i++; hard = 1 }
        else if (L > 0 && q == "" && c == "(") sp[L]++
        else if (L > 0 && q == "" && c == ")") { if (sp[L] > 0) sp[L]--; else { q = sq[L]; L-- } }
        else if (L == 0 && q == "" && c == "$" && substr(s, i + 1, 1) == "{") { depth++; i++ }
        else if (L == 0 && q == "" && c == "}") depth--
        i++
      }
      if (depth > 0) hard = 1
      else if (!hard && (mode == "dflt" || mode == "count" || mode == "all") && match(substr(s, bs, i - 1 - bs), /^[A-Za-z_][A-Za-z0-9_]*:?[-=+]/)) {
        if (mode == "all" || (mode == "dflt" && int(mask / (2 ^ k)) % 2 == 1)) out = out substr(s, bs + RLENGTH, i - 1 - bs - RLENGTH)
        k++; hard = h0; continue
      }
      if (h0) hard = 1
      if (mode == "dflt" || mode == "all") out = out substr(s, bs - 2, i - bs + 2)
    } else if (c == "\\" && substr(s, i + 1, 1) == "$") { out = out c; eb = (substr(s, i + 2, 1) == "{"); i++ }
    else if (c == "\\") { out = out substr(s, i, 2); i += 2 }
    else { out = out c; i++ }
  }
  if (mode == "hard") print hard + 0; else if (mode == "count") print k; else print out
}'

guard_expansion_recheck() {
    local hook=$1 input=$2 cmd=$3 target=${4:-} hard stripped dflt count full mask depth=${GUARD_EXPANSION_DEPTH:-0} fd last out
    case "$cmd" in *'$'*) ;; *) return 0 ;; esac
    case "$depth" in
        *[!0-9]*|'') depth=0 ;;
    esac
    if [ "$depth" -ge 4 ]; then
        echo "guard-empty-expansion: refusing a command re-read more than 4 levels deep." >&2
        return 2
    fi
    if [ -n "$target" ]; then
        if ! hard=$(printf '%s' "$cmd" | LC_ALL=C tr '\n' '\001' | LC_ALL=C awk -v mode=hard "$_GEE_AWK"); then
            echo "guard-empty-expansion: cannot scan expansions - failing closed" >&2
            return 2
        fi
        if [ "$hard" = 1 ] && printf '%s' "$cmd" | LC_ALL=C tr '\n' ' ' | LC_ALL=C grep -Eqi -- "$target"; then
            echo "guard-empty-expansion: a \${...} holding a command substitution or an unbalanced quote sits in a command that names this guard's target - denied (the scan cannot prove what it expands to)." >&2
            return 2
        fi
    fi
    if ! stripped=$(printf '%s' "$cmd" | LC_ALL=C tr '\n' '\001' \
        | LC_ALL=C sed -E "$_GEE_SED" | LC_ALL=C awk "$_GEE_AWK" | LC_ALL=C sed -E "$_GEE_MARKS; $_GEE_TARGET" | LC_ALL=C tr '\001' '\n'); then
        echo "guard-empty-expansion: cannot strip expansions - failing closed" >&2
        return 2
    fi
    if ! count=$(printf '%s' "$cmd" | LC_ALL=C tr '\n' '\001' | LC_ALL=C awk -v mode=count "$_GEE_AWK"); then
        echo "guard-empty-expansion: cannot count default words - failing closed" >&2
        return 2
    fi
    case "$count" in
        ''|*[!0-9]*) echo "guard-empty-expansion: cannot count default words - failing closed" >&2; return 2 ;;
    esac
    _gee_rerun "$hook" "$input" "$cmd" "$stripped" "$depth" || return 2
    [ "$count" -gt 0 ] || return 0
    if [ "$count" -le 5 ]; then
        mask=1; full=$(( (1 << count) - 1 ))
    else
        mask=0; full=0
        if ! dflt=$(printf '%s' "$cmd" | LC_ALL=C tr '\n' '\001' \
            | LC_ALL=C awk -v mode=all "$_GEE_AWK" | LC_ALL=C tr '\001' '\n'); then
            echo "guard-empty-expansion: cannot read default words - failing closed" >&2
            return 2
        fi
        _gee_rerun "$hook" "$input" "$cmd" "$dflt" "$depth" || return 2
    fi
    while [ "$mask" -ge 1 ] && [ "$mask" -le "$full" ]; do
        if [ "$mask" = 1 ] || [ "$mask" = "$full" ] || [ -n "${GUARD_EXPANSION_ALONE:-}" ]; then
            _gee_mask "$hook" "$input" "$cmd" "$mask" "$depth" || return 2
            mask=$((mask + 1))
            continue
        fi
        fd=3
        while [ "$fd" -lt 7 ] && [ "$mask" -le "$full" ]; do
            eval "exec $fd< <(exec </dev/null 2>/dev/null; _gee_beside \"\$hook\" \"\$input\" \"\$cmd\" $mask $depth)"
            fd=$((fd + 1)) mask=$((mask + 1))
        done
        last=$fd fd=3
        while [ "$fd" -lt "$last" ]; do
            out=''
            IFS= read -r -d '' out <&"$fd" || :
            eval "exec $fd<&-"
            if [ "$out" != allowed ]; then
                printf '%s\n' "${out:-guard-empty-expansion: a reading with default words ended without an answer - denied.}" >&2
                return 2
            fi
            fd=$((fd + 1))
        done
    done
    return 0
}

_gee_mask() {
    local dflt
    if ! dflt=$(printf '%s' "$3" | LC_ALL=C tr '\n' '\001' \
        | LC_ALL=C awk -v mode=dflt -v mask="$4" "$_GEE_AWK" | LC_ALL=C tr '\001' '\n'); then
        echo "guard-empty-expansion: cannot read default words - failing closed" >&2
        return 2
    fi
    _gee_rerun "$1" "$2" "$3" "$dflt" "$5"
}

_gee_beside() {
    local err
    if err=$(export GUARD_EXPANSION_ALONE=1; _gee_mask "$@" 2>&1); then printf allowed; else printf '%s' "$err"; fi
}

_gee_rerun() {
    local hook=$1 input=$2 cmd=$3 form=$4 depth=$5 child err rc
    [ "$form" != "$cmd" ] || return 0
    if ! child=$(jq -c --arg c "$form" '
        if (.tool_input | has("command")) and .tool_input.command != null
        then .tool_input.command = $c else .tool_input.cmd = $c end' <<<"$input" 2>/dev/null); then
        echo "guard-empty-expansion: cannot build the stripped call - failing closed" >&2
        return 2
    fi
    if err=$(GUARD_EXPANSION_DEPTH=$((depth + 1)) "${BASH:-bash}" "$hook" <<<"$child" 2>&1 >/dev/null); then
        return 0
    else
        rc=$?
    fi
    [ -z "$err" ] || printf '%s\n' "$err" >&2
    echo "    (denied with its variable expansions removed or defaulted — a variable that expands to nothing, or to its default word, leaves this command; rc=$rc)" >&2
    printf '%s\n' '    Cause: this guard cannot know what a variable holds, so it also reads the command with every $name and ${…} removed or set to its default word; an escaped \$ and a $ inside single quotes are removed too, because one shell level down (eval, bash -c, a backtick) they expand again. That reading was refused; when the line above it is the guard-unwrap quoting line, the removal left quotes that no longer pair up.' >&2
    printf '%s\n' '    Retry with no $ in the command text: write a literal $ in a regex as [$] (grep '\''a[$]{b'\''), or write the pattern to a file with the Write tool and pass the file (grep -f <file>); spell a variable'\''s value out instead of $NAME; edit a file with the Edit tool.' >&2
    printf '%s\n' '    Single-run bypass: the operator runs the command once in their own terminal, where no hook runs.' >&2
    return 2
}
