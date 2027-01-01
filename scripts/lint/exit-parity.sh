#!/usr/bin/env bash
# exit-parity.sh — a script's `Exit:` header against its literal `exit N`; --help says more.
# Exit: 0 clean, 1 a new mismatch or a new baseline row, 2 usage or git error.
# bash 3.2-safe.

set -uo pipefail

mode=all
range=""
baseline=""
write_baseline=0

die() { echo "exit-parity: $1" >&2; exit 2; }

usage() {
  cat <<'EOF'
exit-parity.sh: a script's header documents exit codes its body does not match.

For every tracked *.sh whose leading comment block has an `Exit:`, `Exit codes:`
or `Return codes:` section, compares the codes listed there with the literal
`exit N` in the body. Two kinds of finding:
  undocumented  the body says `exit N`, the header does not list N
  unused        the header lists N, nothing in the file produces it literally

Usage:
  bash scripts/lint/exit-parity.sh                    # whole tree
  bash scripts/lint/exit-parity.sh --staged           # staged scripts, from the index
  bash scripts/lint/exit-parity.sh --changed A..B     # scripts changed in the range
  bash scripts/lint/exit-parity.sh --baseline FILE    # accept the rows in FILE
  bash scripts/lint/exit-parity.sh --baseline FILE --write-baseline   # (re)write FILE, whole tree

Baseline: rows of `script<TAB>code<TAB>kind`. It only shrinks: with --staged or
--changed, a row the base did not have is refused, unless it is an old row of a
script that git sees as renamed. The first commit of the file is accepted.

What it cannot see, so does not report:
  - a script with no such header section, or whose section lists no number;
  - a library (no shebang, or a header that says it is sourced);
  - an undocumented 0, or 128 and up (a signal's status);
  - a code the header names anywhere as `exit N` or `rc N`;
  - a non-zero code, when the section says `any other non-zero` or starts a
    clause with `nonzero` (write `0 ok, nonzero on failure`);
  - `return N`: a function's status is not the script's, except in a `main`
    function, whose returns count even when the call is `main ... || exit N`;
    elsewhere it only counts as producing a listed code;
  - `exit "$rc"`, `exit $?`, `set -e` and `exec`: a file with any of these, and
    codes 0, 1 and 124 up, are never `unused`. The last command's status is not
    seen: end with `exit $?` when the header lists a code only it returns;
  - `exit` inside quotes, heredocs and comments is not the script's (awk, jq,
    fixtures, `trap '...'`), though it does count as producing a listed code.
It takes an `exit N` inside a subshell as the script's.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --help|-h) usage; exit 0 ;;
    --staged) mode=staged ;;
    --changed) mode=changed; shift; range="${1:-}"; case "$range" in *..*) ;; *) die "--changed needs a range A..B" ;; esac ;;
    --baseline) shift; baseline="${1:-}"; [ -n "$baseline" ] || die "--baseline needs a file" ;;
    --write-baseline) write_baseline=1 ;;
    *) die "unknown argument: $1" ;;
  esac
  shift
done
if [ "$write_baseline" = 1 ]; then
  [ -n "$baseline" ] || die "--write-baseline needs --baseline FILE"
  [ "$mode" = all ] || die "--write-baseline scans the whole tree"
fi

# shellcheck source=../lib/prim.sh
lib=$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd) || exit 2
. "$lib/prim.sh" || die "cannot load scripts/lib/prim.sh"

root=$(git rev-parse --show-toplevel 2>/dev/null) || die "not a git repository"
cd "$root" || exit 2
case "$baseline" in "$root"/*) baseline=${baseline#"$root"/} ;; esac

tmp=$(tmpdir) || exit 2
trap 'rm -rf "$tmp"' EXIT

src=.
case "$mode" in
  all) git -c core.quotePath=false ls-files -- '*.sh' > "$tmp/files" || die "git ls-files failed" ;;
  changed)
    git -c core.quotePath=false diff --name-only --diff-filter=ACMR "$range" -- '*.sh' > "$tmp/files" || die "cannot diff $range"
    tip=${range##*..}; tip=${tip:-HEAD}
    src="$tmp/tip"
    mkdir "$src" || exit 2
    while IFS= read -r f; do
      mkdir -p "$src/$(dirname "$f")" || exit 2
      git show "$tip:$f" > "$src/$f" || die "cannot read $f at $tip"
    done < "$tmp/files"
    ;;
  staged)
    merge_file=$(git rev-parse --git-path MERGE_HEAD) || exit 2
    if [ -f "$merge_file" ]; then
      . "$lib/staged-net-diff.sh" || exit 2
      staged_merge_paths "$merge_file" || exit 2
      : > "$tmp/files"
      for path in ${STAGED_NET_PATHS[@]+"${STAGED_NET_PATHS[@]}"}; do
        case "$path" in *.sh) printf '%s\n' "$path" >> "$tmp/files" || exit 2 ;; esac
      done
    else
      git -c core.quotePath=false diff --cached --name-only --diff-filter=ACMR -- '*.sh' > "$tmp/files" || die "cannot diff the index"
    fi
    src="$tmp/index"
    mkdir "$src" || exit 2
    git -c core.symlinks=false checkout-index --prefix="$src/" --stdin < "$tmp/files" || die "cannot read the index"
    ;;
esac

: > "$tmp/drift"
if [ -s "$tmp/files" ]; then
  (cd "$src" && export LC_ALL=C && awk -v flist="$tmp/files" '
    BEGIN {
      while ((getline p < flist) > 0) {
        if ((getline q < p) < 0) { print "exit-parity: cannot read " p > "/dev/stderr"; failed = 2; exit 2 }
        close(p)
        ARGV[ARGC++] = p
      }
      close(flist)
      SQ = sprintf("%c", 39)
      if (ARGC == 1) exit 0
    }
    function reset() {
      name = FILENAME; hdr = 1; insec = 0; lib = 0; shebang = 0
      text = ""; st = ""; depth = 0; nh = 0; dynamic = 0; fn = ""; main_call = 0
      split("", used); split("", any); split("", mainret); split("", named)
    }
    function number(s) { sub(/^[^0-9]*/, "", s); return s + 0 }
    function codes(s, set,   n, pre) {
      while (match(s, /[0-9]+/)) {
        n = substr(s, RSTART, RLENGTH)
        pre = substr(s, 1, RSTART - 1)
        if (n + 0 < 256 && pre ~ /(^|[;,|(\/+:=]|\. |  | or | and |([Ee]xits?|rc|then)( code)? |--|\342\200\224|\302\267)[ ]*$/ \
            && substr(s, RSTART + RLENGTH) ~ /^($|[ =:,;)\/|]|-[^A-Za-z0-9]|\.( |$)|\342\200\224)/) set[n + 0] = 1
        s = substr(s, RSTART + RLENGTH)
      }
    }
    function header(line,   t, ind, m) {
      if (line !~ /^#/) return
      t = line; sub(/^#+/, "", t)
      match(t, /^[ \t]*/); ind = RLENGTH; t = substr(t, ind + 1)
      m = tolower(t)
      while (match(m, /(^|[^a-z])(exits?|rc)( code)?[ =]+[0-9]+/)) {
        named[substr(m, RSTART, RLENGTH) ~ /[0-9]+$/ ? number(substr(m, RSTART, RLENGTH)) : -1] = 1
        m = substr(m, RSTART + RLENGTH)
      }
      if (tolower(t) ~ /(^|[^a-z])(sourced (library|helper|by)|source this|source-only|source me|to be sourced|meant to be sourced|source, do)/) lib = 1
      if (t ~ /^(Exit|EXIT|Exits|Exit [Cc]odes?|Exit [Ss]tatus|Return [Cc]odes?)($|[^A-Za-z])/) {
        insec = 1; secind = ind; text = text "  " t; return
      }
      if (!insec) return
      if (t == "" || ind <= secind && t ~ /^[A-Z][A-Za-z -]*( \([^)]*\))?:/) { insec = 0; return }
      text = text (t ~ /^[0-9]/ ? "  " : " ") t
    }
    function unquoted(s, q,   re, m) {
      re = "(exit|return)[ \t]+" q "[0-9]+" q
      while (match(s, re)) {
        m = substr(s, RSTART, RLENGTH); gsub(q, "", m)
        s = substr(s, 1, RSTART - 1) m substr(s, RSTART + RLENGTH)
      }
      return s
    }
    function code(line,   i, c, d, out, n, rest, word) {
      n = length(line); out = ""
      for (i = 1; i <= n; i++) {
        c = substr(line, i, 1)
        if (st == "sq") { if (c == SQ) st = ""; continue }
        if (st == "ansi") { if (c == "\\") i++; else if (c == SQ) st = ""; continue }
        if (c == "\\") { i++; out = out " "; continue }
        if (st == "dq") {
          if (c == "\"") st = ""
          else if (c == "$" && substr(line, i + 1, 1) == "(") { stack[++depth] = 0; st = ""; i++; out = out " ( " }
          continue
        }
        if (c == SQ) { st = (substr(out, length(out), 1) == "$") ? "ansi" : "sq"; out = out "Q"; continue }
        if (c == "\"") { st = "dq"; out = out "Q"; continue }
        if (c == "#" && (i == 1 || substr(line, i - 1, 1) ~ /[ \t;(|&]/)) break
        if (depth && c == "(") stack[depth]++
        if (depth && c == ")") {
          if (stack[depth]) stack[depth]--
          else { depth--; st = "dq"; out = out ")"; continue }
        }
        if (c == "<" && substr(line, i + 1, 1) == "<") {
          if (substr(line, i + 2, 1) == "<") { out = out "<<<"; i += 2; continue }
          rest = substr(line, i + 2); sub(/^-?[ \t]*/, "", rest)
          d = substr(rest, 1, 1)
          if (d == "\"" || d == SQ || d == "\\") rest = substr(rest, 2)
          word = match(rest, /^[A-Za-z_][A-Za-z0-9_-]*/) ? substr(rest, 1, RLENGTH) : ""
          if (word != "" && out !~ /\(\(/) {
            heredoc[++nh] = word
            i = length(line) - length(rest) + length(word)
            if (d == "\"" || d == SQ) i++
            out = out "<<H"; continue
          }
          out = out "<<"; i++; continue
        }
        out = out c
      }
      return out
    }
    function scan(line,   t, s, n, m) {
      s = line = unquoted(unquoted(line, "\""), SQ)
      if (match(s, /exit\(/)) {
        t = substr(s, RSTART + RLENGTH)
        while (match(t, /[0-9]+/)) { any[substr(t, RSTART, RLENGTH) + 0] = 1; t = substr(t, RSTART + RLENGTH) }
      }
      while (match(s, /(exit|return)[ (]+[0-9]+/)) {
        m = substr(s, RSTART, RLENGTH); sub(/^[^0-9]*/, "", m); any[m + 0] = 1
        s = substr(s, RSTART + RLENGTH)
      }
      if (nh) {
        t = line; sub(/^\t+/, "", t)
        if (t == heredoc[1]) { for (n = 1; n < nh; n++) heredoc[n] = heredoc[n + 1]; nh-- }
        return
      }
      s = code(line)
      if (match(s, /^[ \t]*(function[ \t]+)?[A-Za-z_][A-Za-z0-9_:-]*[ \t]*\(\)/)) {
        fn = substr(s, 1, RLENGTH); sub(/^[ \t]*(function[ \t]+)?/, "", fn); sub(/[ \t]*\(\)$/, "", fn)
      }
      if (s ~ /^[ \t]*main([ \t]|$)/ && s !~ /\(\)/) main_call = 1
      if (s ~ /(^|[;&|({ \t])(exit|return)[ \t]+[$Q]/ || s ~ /(^|[;&|({ \t])(exec|errexit)([ \t]|$)/ \
          || s ~ /(^|[;&|({ \t])set[ \t]+-[a-zA-Z]*e/) dynamic = 1
      while (match(s, /(^|[;&|({) \t])(exit|return)[ \t]+[0-9]+/)) {
        m = substr(s, RSTART, RLENGTH); n = m; sub(/^[^0-9]*/, "", n)
        if (m ~ /exit/) used[n + 0] = 1
        else if (fn == "main") mainret[n + 0] = 1
        s = substr(s, RSTART + RLENGTH)
      }
      if (fn != "" && (line ~ /^\}/ || line ~ /\(\)[ \t]*\{.*\}[ \t]*(#.*)?$/)) fn = ""
    }
    function finish(   c, set, has, open) {
      if (name == "" || lib || !shebang) return
      split("", set); codes(text, set); has = 0
      for (c in set) has = 1
      if (!has) return
      if (main_call) for (c in mainret) used[c] = 1
      open = tolower(text) ~ /(any other |[;,.|] *)non-?zero/
      for (c in used) if (c + 0 > 0 && c + 0 < 128 && !(c in set) && !(c in named) && !open) print name "\t" c "\tundocumented"
      if (dynamic) return
      for (c in set) if (c + 0 > 1 && c + 0 < 124 && !(c in any)) print name "\t" c "\tunused"
    }
    FNR == 1 { finish(); reset(); if ($0 ~ /^#!/) { shebang = 1; next } }
    hdr && !/^[ \t]*(#|$)/ { hdr = 0; insec = 0 }
    hdr { header($0); next }
    shebang && !lib && text != "" { scan($0) }
    END { if (failed) exit failed; finish() }
  ') > "$tmp/drift.raw" || die "cannot read a tracked script; refusing to report clean"
  LC_ALL=C sort -u "$tmp/drift.raw" > "$tmp/drift" || exit 2
fi

if [ "$write_baseline" = 1 ]; then
  { if [ -f "$baseline" ]; then grep '^#' "$baseline"; fi; cat "$tmp/drift"; } > "$tmp/newbase"
  cp "$tmp/newbase" "$baseline" || die "cannot write $baseline"
  echo "exit-parity: wrote $(wc -l < "$tmp/drift" | tr -d ' ') baseline rows to $baseline"
  exit 0
fi

: > "$tmp/grown"
if [ "$mode" != all ] && [ -n "$baseline" ]; then
  if [ "$mode" = staged ]; then
    base=HEAD; head_spec=":$baseline"
    git -c core.quotePath=false diff --cached --name-status -M --diff-filter=R > "$tmp/renames" || die "cannot diff the index"
  else
    merge_file=""
    base=${range%%..*}; head_spec="$tip:$baseline"
    git -c core.quotePath=false diff --name-status -M --diff-filter=R "$range" > "$tmp/renames" || die "cannot diff $range"
  fi
  : > "$tmp/new_base"
  if git cat-file -e "$head_spec" 2>/dev/null; then
    git show "$head_spec" > "$tmp/new_base" || die "cannot read the new baseline"
  fi
  if git cat-file -e "$base:$baseline" 2>/dev/null; then
    git show "$base:$baseline" > "$tmp/old" || die "cannot read the base baseline"
    if [ -n "$merge_file" ] && [ -f "$merge_file" ] && git cat-file -e "MERGE_HEAD:$baseline" 2>/dev/null; then
      git show "MERGE_HEAD:$baseline" >> "$tmp/old" || die "cannot read the merged baseline"
    fi
    awk -F'\t' '
      FILENAME == ARGV[1] { was[$3] = $2; next }
      FILENAME == ARGV[2] { old[$0] = 1; next }
      /^#/ || /^$/ || ($0 in old) { next }
      ($1 in was) && ((was[$1] "\t" $2 "\t" $3) in old) { next }
      { print }
    ' "$tmp/renames" "$tmp/old" "$tmp/new_base" > "$tmp/grown" || die "cannot compare baselines"
  fi
  baseline_input="$tmp/new_base"
else
  baseline_input="$baseline"
fi

if [ -n "$baseline" ] && [ -f "$baseline_input" ]; then
  awk 'FILENAME == ARGV[1] { ok[$0] = 1; next } !($0 in ok)' "$baseline_input" "$tmp/drift" > "$tmp/new" || exit 2
else
  cp "$tmp/drift" "$tmp/new" || exit 2
fi

rc=0
if [ -s "$tmp/new" ]; then
  while IFS="$(printf '\t')" read -r script code kind; do
    if [ "$kind" = unused ]; then
      echo "$script: the header lists exit code $code but nothing in the script returns it"
    else
      echo "$script: the script runs 'exit $code' but its header does not list $code"
    fi
  done < "$tmp/new"
  echo "exit-parity: fix the header's Exit line or the script" >&2
  rc=1
fi
if [ -s "$tmp/grown" ]; then
  sed 's/^/new baseline row: /' "$tmp/grown"
  echo "exit-parity: $baseline only shrinks; fix the script instead of adding a row" >&2
  rc=1
fi
[ "$rc" = 0 ] && echo "exit-parity: clean"
exit "$rc"
