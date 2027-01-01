#!/usr/bin/env bash
# Platform guard: POSIX bash 3.2+, git, awk.
# Flags newly added shell code that reads a file named by argv or the environment with no allowlist.
# Exit: 0 clean, 1 findings, 2 usage or git error.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
check-host-file-read-sinks.sh: flag newly added shell lines that read a file named by argv or the
environment with no allowlist near them.
Usage: check-host-file-read-sinks.sh --range <base> | --range --merge-ref
Only added lines of *.sh and *.bash count. --merge-ref: the range is HEAD^1..HEAD.
A line passes with an allowlist check within 3 lines, or `# read-sink-ok: <why>` on it or above it.
Exit: 0 clean, 1 findings (file:line), 2 usage or git error.
EOF
  exit 2 ;;
esac

usage() { echo "usage: check-host-file-read-sinks.sh --range [--merge-ref] <base>" >&2; exit 2; }

MODE="" MERGE_REF=0 BASE=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --range) MODE=range ;;
    --merge-ref) MERGE_REF=1 ;;
    -*) usage ;;
    *) BASE="$1" ;;
  esac
  shift
done
[ "$MODE" = range ] || usage
[ "$MERGE_REF" = 1 ] || [ -n "$BASE" ] || usage

if [ "$MERGE_REF" = 1 ]; then
  OLD="$(git rev-parse --verify -q 'HEAD^1')" || OLD=""
else
  OLD="$(git merge-base "$BASE" HEAD)" || OLD=""
fi
if [ -z "$OLD" ]; then
  echo "FAIL: check-host-file-read-sinks: cannot resolve the range base '${BASE:-HEAD^1}' (fail-closed)" >&2
  exit 2
fi

FILES_LIST="$(mktemp "${TMPDIR:-/tmp}/read-sinks.XXXXXX")" || { echo "FAIL: check-host-file-read-sinks: cannot allocate scratch file (fail-closed)" >&2; exit 2; }
: "${FILES_LIST:?}"
trap 'rm -f "$FILES_LIST"' EXIT
git diff -z -M --name-status --diff-filter=AMRT "$OLD" HEAD -- '*.sh' '*.bash' > "$FILES_LIST" || {
  echo "FAIL: check-host-file-read-sinks: git diff failed (fail-closed)" >&2
  exit 2
}

found=0
while IFS= read -r -d '' status; do
  IFS= read -r -d '' path || { echo "FAIL: check-host-file-read-sinks: truncated git diff record (fail-closed)" >&2; exit 2; }
  from=""
  case "$status" in
    R*) from="$path"
        IFS= read -r -d '' path || { echo "FAIL: check-host-file-read-sinks: truncated git diff record (fail-closed)" >&2; exit 2; } ;;
  esac
  case "$path" in archive/*|*/testdata/*) continue ;; esac
  added="$(git diff -M -U0 "$OLD" HEAD -- ${from:+"$from"} "$path" | awk '
    /^@@ / {
      s = $3; sub(/^\+/, "", s)
      n = split(s, p, ","); start = p[1] + 0; cnt = (n > 1) ? p[2] + 0 : 1
      for (i = 0; i < cnt; i++) printf "%d,", start + i
    }')" || { echo "FAIL: check-host-file-read-sinks: diff of $path failed (fail-closed)" >&2; exit 2; }
  [ -n "$added" ] || continue
  body="$(git show "HEAD:$path")" || { echo "FAIL: check-host-file-read-sinks: cannot read $path at HEAD (fail-closed)" >&2; exit 2; }
  out="$(printf '%s\n' "$body" | awk -v ADDED=",$added" -v FILE="$path" '
    function is_added(n) { return index(ADDED, "," n ",") > 0 }
    function varname(tok,   t) {
      t = tok; gsub(/["\047{}]/, "", t); sub(/^\$/, "", t)
      if (match(t, /^([0-9@*]|[A-Za-z_][A-Za-z0-9_]*)/)) return substr(t, 1, RLENGTH)
      return ""
    }
    function allow_near(n,   i, w) {
      for (i = n - 3; i <= n + 3; i++) {
        if (i < 1 || i > total) continue
        w = line[i]
        if (w ~ /(^|[ \t;])case[ \t].*[ \t]in([ \t]|$)/) return 1
        if (w ~ /allowlist|allowed/) return 1
        if (w ~ /(realpath|readlink -f)/ && w ~ /(==|=~|#)/) return 1
      }
      return 0
    }
    BEGIN {
      VAL = "^(\"[^\"]*\"|\047[^\047]*\047|\\$\\([^)]*\\)|\\$\\{[^}]*\\}|\\$[A-Za-z0-9_@*#?!-]|`[^`]*`|[^ \t\"\047`$;&|)}])*"
      HPRE = "^[ \t]*((local|export|readonly|declare|typeset)([ \t]+-[A-Za-z]+)*[ \t]+)?"
    }
    function hrun(l,   s, nm) {
      HCNT = 0; HREST = ""; s = l
      match(s, HPRE); s = substr(s, RLENGTH + 1)
      while (match(s, /^[A-Za-z_][A-Za-z0-9_]*=/)) {
        nm = substr(s, 1, RLENGTH - 1); s = substr(s, RLENGTH + 1)
        HCNT++; HN[HCNT] = nm; HP[HCNT] = length(l) - length(s) + 1
        match(s, VAL); HV[HCNT] = substr(s, 1, RLENGTH); s = substr(s, RLENGTH + 1)
        if (match(s, /^[ \t]+/)) s = substr(s, RLENGTH + 1); else break
      }
      HREST = s
    }
    { line[NR] = $0; total = NR
      hrun($0)
      for (k = 1; k <= HCNT; k++) assigned[HN[k]] = 1
    }
    END {
      OPER = "\"?\\$(\\{[^}]*\\}|[A-Za-z0-9_@*]+)\"?"
      CMD  = "(^|[;&|({`]|[ \t](then|do|else))[ \t]*(cat|head|tail|less|more|source|\\.)([ \t]+(-[A-Za-z0-9]+([ \t]+[0-9]+)?|--))*[ \t]+"
      RED  = "(^|[^<0-9&>])<[ \t]*"
      for (n = 1; n <= total; n++) {
        if (!is_added(n)) continue
        l = line[n]
        if (l ~ /^[ \t]*#/) continue
        hrun(l)
        lasting = (HREST == "" || HREST ~ /^[;&|)}#]/)
        for (k = 1; k <= HCNT; k++) {
          if (lasting && HV[k] ~ /^"?(\$\([ \t]*|`[ \t]*)mktemp([ \t][^)`]*)?[)`]"?$/) delete tainted[HN[k]]
          else if (substr(l, HP[k]) ~ /\$(\{[1-9@*][^}]*\}|[1-9@*])/ && (k == 1 || HN[k] ~ /^[A-Z][A-Z0-9_]*$/)) tainted[HN[k]] = 1
        }
        hit = ""
        s = l
        while (match(s, CMD OPER "([ \t;|&)]|$)")) {
          ms = RSTART; ml = RLENGTH
          tok = substr(s, ms, ml); sub(/^.*[ \t]+("|\047)?\$/, "$", tok)
          v = varname(tok); hit = v
          if (v ~ /^[1-9@*]$/ || (v in tainted) || (v ~ /^[A-Z][A-Z0-9_]*$/ && !(v in assigned))) break
          hit = ""; s = substr(s, ms + ml)
        }
        if (hit == "") {
          s = l
          while (match(s, RED OPER "([ \t;|&)]|$)")) {
            ms = RSTART; ml = RLENGTH
            tok = substr(s, ms, ml); sub(/^[^$]*\$/, "$", tok)
            v = varname(tok); hit = v
            if (v ~ /^[1-9@*]$/ || (v in tainted) || (v ~ /^[A-Z][A-Z0-9_]*$/ && !(v in assigned))) break
            hit = ""; s = substr(s, ms + ml)
          }
        }
        if (hit == "") continue
        if (l ~ /read-sink-ok:[ \t]*[^ \t]/ || (n > 1 && line[n-1] ~ /read-sink-ok:[ \t]*[^ \t]/)) continue
        if (allow_near(n)) continue
        printf "%s:%d: reads a file named by %s with no allowlist: %s\n", FILE, n, (hit ~ /^[1-9@*]$/ ? "argv $" hit : "$" hit), l
      }
    }')" || { echo "FAIL: check-host-file-read-sinks: scan of $path failed (fail-closed)" >&2; exit 2; }
  if [ -n "$out" ]; then
    printf '%s\n' "$out" >&2
    found=1
  fi
done < "$FILES_LIST"

if [ "$found" -ne 0 ]; then
  echo "FAIL: check-host-file-read-sinks: added code reads a host file from argv/env without an allowlist. Add a realpath prefix check (case \"\$real\" in \"\$ROOT\"/*) ...) within 3 lines, or mark a reviewed read with '# read-sink-ok: <why>'." >&2
  exit 1
fi
echo "OK: check-host-file-read-sinks: no unguarded host-file read sink added"
