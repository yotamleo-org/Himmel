#!/usr/bin/env bash
# scripts/ci/check-docs-decision-records.sh — refuse docs pages and script readmes
# that are work records instead of user documents or public decision records.
#
# The public repo describes what himmel has and the choices it made, not research
# or the options it turned down. Research, results, findings, rejections, specs
# and plans belong in the state repo (specs/<type>/) or Jira. A public decision
# record belongs in docs/decisions/ with Context, Decision and Consequences
# sections and no rejected options. Deterministic; no model.
#
# Listed paths: everything under docs/, and scripts/**/readme.md or readme.markdown
# in any letter case. Every line of a listed markdown or HTML file is read, no
# code fence hides anything, and heading and table-cell text is normalized.
#
# Refused: rejected-option headings and rejection cells, dated and result
# headings, spec and plan markers, record-shaped names on new paths, new docs/
# files in another prose format, symlinks and gitlinks. Outside docs/decisions/
# also decision-record headings and the record form. In docs/decisions/ a
# <name>.md needs the level-2 headings Context, Decision, Consequences in order.
# A changed file is refused only for findings its base blob did not have.
#
# Usage:
#   check-docs-decision-records.sh [--base <rev>]      # staged and working changes vs the base
#   check-docs-decision-records.sh --all               # every listed path in the index
#   check-docs-decision-records.sh [file ...]          # explicit files, judged whole
# The base is --base, else the merge base with origin/main, else HEAD, else the empty tree.
#
# Exit codes:
#   0 — nothing refused
#   1 — at least one finding
#   2 — cannot evaluate: bad --base, no work tree, missing key row, unreadable file
set -uo pipefail
export LC_ALL=C

IFS= read -r -d '' PROG <<'EOF'
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function collapse(s) { gsub(/[ \t]+/, " ", s); return trim(s) }
function replall(t, pat, rep,   out, k) {
  out = ""
  while ((k = index(t, pat)) > 0) { out = out substr(t, 1, k - 1) rep; t = substr(t, k + length(pat)) }
  return out t
}
function hexval(h,   v, k) {
  v = 0; h = tolower(h)
  for (k = 1; k <= length(h); k++) v = v * 16 + index("0123456789abcdef", substr(h, k, 1)) - 1
  return v
}
function ent(s,   n) {
  if (substr(s, 1, 1) == "#") {
    if (substr(s, 2, 1) == "x" || substr(s, 2, 1) == "X") n = hexval(substr(s, 3)); else n = substr(s, 2) + 0
    if (n >= 128 || n < 1) return " "
    return sprintf("%c", n)
  }
  if (s == "nbsp" || s == "ensp" || s == "emsp" || s == "thinsp" || s == "Tab" || s == "NewLine") return " "
  if (s == "quot") return "\""
  if (s == "apos") return "'"
  if (s == "lt") return "<"
  if (s == "gt") return ">"
  return "&" s ";"
}
function decode(t,   out, k, s) {
  out = ""
  while ((k = index(t, "&")) > 0) {
    out = out substr(t, 1, k - 1)
    t = substr(t, k)
    if (match(t, /^&(#[0-9]+|#[xX][0-9a-fA-F]+|[A-Za-z]+);/)) {
      s = substr(t, 2, RLENGTH - 2)
      t = substr(t, RLENGTH + 1)
      out = out ent(s)
    } else { out = out "&"; t = substr(t, 2) }
  }
  return replall(out t, "&amp;", "&")
}
function uspace(t,   u, k, n) {
  t = replall(t, "\302\240", " ")
  t = replall(t, "\342\200\257", " ")
  t = replall(t, "\342\201\237", " ")
  t = replall(t, "\343\200\200", " ")
  n = split("\200 \201 \202 \203 \204 \205 \206 \207 \210 \211 \212", u, " ")
  for (k = 1; k <= n; k++) t = replall(t, "\342\200" u[k], " ")
  return t
}
function unesc(t,   out, k, c) {
  out = ""
  while ((k = index(t, "\\")) > 0) {
    out = out substr(t, 1, k - 1)
    c = substr(t, k + 1, 1)
    if (c != "" && index("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~", c) > 0) { out = out c; t = substr(t, k + 2) }
    else { out = out "\\"; t = substr(t, k + 1) }
  }
  return out t
}
function linktext(x,   a, b) { a = index(x, "["); b = index(x, "]"); return substr(x, a + 1, b - a - 1) }
function dolinks(t,   out) {
  out = ""
  while (match(t, /!?\[[^]]*\]\([^)]*\)/)) { out = out substr(t, 1, RSTART - 1) linktext(substr(t, RSTART, RLENGTH)); t = substr(t, RSTART + RLENGTH) }
  t = out t
  out = ""
  while (match(t, /\[[^]]*\]\[[^]]*\]/)) { out = out substr(t, 1, RSTART - 1) linktext(substr(t, RSTART, RLENGTH)); t = substr(t, RSTART + RLENGTH) }
  return out t
}
function norm(t) {
  gsub(/<[^>]*>/, "", t)
  t = decode(t)
  t = uspace(t)
  t = unesc(t)
  t = dolinks(t)
  gsub(/[*_`~]/, "", t)
  sub(/[ \t]+#+[ \t]*$/, "", t)
  t = trim(t)
  if (t ~ /^#+$/) t = ""
  gsub(/[ \t\n]+/, " ", t)
  t = trim(t)
  sub(/^[^A-Za-z0-9]+/, "", t)
  sub(/^[0-9]+([.)][0-9]+)*[.)]?[ ]+/, "", t)
  sub(/^[^A-Za-z0-9]+/, "", t)
  sub(/[^A-Za-z0-9)]+$/, "", t)
  return t
}
function rejcell(c) { c = tolower(c); return (c == "rejected" || c == "not adopted" || c == "declined") }
function emit(ln, rule, text, raw) {
  gsub(/\t/, " ", raw); gsub(/\t/, " ", text)
  print TAG "\t" ln "\t" rule "\t" text "\t" raw
}
function addh(rule, text) { HN++; HR[HN] = rule; HT[HN] = text }
function heading(text, bold,   tl, t2) {
  HN = 0
  tl = tolower(text)
  if (tl ~ /rejected|why not|alternatives considered|options considered|not adopted|declined|comparison/) addh("rejected-option", text)
  if (tl ~ /^(results?|findings|verdict|pilot verdict|recorded results|first run|measured([^a-z].*)?)( *\([^)]*\))?$/ && index(" " ALLOW " ", " result-heading ") == 0) addh("result-heading", text)
  if (bold) return
  if (!IND && (tl ~ /decision records?([^a-z]|$)/ || tl == "decision" || tl == "consequences")) addh("decision-record", text)
  t2 = tl
  gsub(/(protocol|revision|rev|version)[ :]+20[0-9][0-9]-[0-9][0-9](-[0-9][0-9])?/, "", t2)
  if (t2 ~ /^20[0-9][0-9]-[0-9][0-9]/ || t2 ~ /[^0-9]20[0-9][0-9]-[0-9][0-9]/) addh("dated-heading", text)
  if (tl ~ /^(critic rounds|invariant trace|open rulings|definition of done)$/) addh("spec-plan-marker", text)
}
function flush(ln,   q) { for (q = 1; q <= HN; q++) emit(ln, HR[q], HT[q], L[ln]) }
function closeh(n, ln, txt,   t) {
  t = norm(txt)
  heading(t, 0)
  flush(ln)
  if (n == "2") h2[++nh2] = tolower(t)
}
function findcloser(lc, n) {
  if (match(lc, "</h" n "[ \t]*>")) { CLEN = RLENGTH; return RSTART }
  return 0
}
function html_line(raw, i,   rest, lc, k, n) {
  rest = raw
  if (hb) {
    k = findcloser(tolower(rest), hn)
    if (!k) { hbuf = hbuf " " rest; return }
    hbuf = hbuf " " substr(rest, 1, k - 1)
    closeh(hn, hln, hbuf)
    hb = 0
    rest = substr(rest, k + CLEN)
  }
  while (1) {
    lc = tolower(rest)
    if (!match(lc, "<h[1-6]([ \t>/]|$)")) return
    n = substr(lc, RSTART + 2, 1)
    rest = substr(rest, RSTART)
    k = findcloser(tolower(rest), n)
    if (k) { closeh(n, i, substr(rest, 1, k - 1)); rest = substr(rest, k + CLEN) }
    else { hb = 1; hn = n; hln = i; hbuf = rest; return }
  }
}
function strip(l) {
  while (match(l, /^[ \t]*(>[ ]?|([-*+]|[0-9]+[.)])[ \t]+)/)) l = substr(l, RLENGTH + 1)
  return l
}
function cells(raw, i,   lc, rr, a, b, c, body, nc, q, joined, hit) {
  lc = tolower(raw); rr = raw
  while (match(lc, /<t[dh]([ \t][^>]*)?>/)) {
    a = RSTART + RLENGTH
    lc = substr(lc, a); rr = substr(rr, a)
    if (!match(lc, /<\/t[dh][ \t]*>/)) break
    b = RSTART; c = RLENGTH
    body = norm(substr(rr, 1, b - 1))
    if (rejcell(body)) emit(i, "rejection-row", body, raw)
    lc = substr(lc, b + c); rr = substr(rr, b + c)
  }
}
BEGIN {
  TAG = ENVIRON["DDR_TAG"]; PTH = ENVIRON["DDR_PATH"]; HTML = (ENVIRON["DDR_HTML"] == "1")
  KEY = ENVIRON["DDR_KEY_RE"]; IND = (ENVIRON["DDR_IND"] == "1"); WHOLE = (ENVIRON["DDR_WHOLE"] == "1")
  ALLOW = ENVIRON["DDR_ALLOW"]
  tmp = PTH; ns = gsub(/\//, "/", tmp)
  IDX = (tolower(PTH) == "docs/decisions/readme.md")
  FORM = (IND && WHOLE && !IDX && ns == 2 && PTH ~ /\.md$/)
  if (IND && WHOLE && !IDX && !FORM) emit(0, "decision-not-md", PTH, "")
  if (ENVIRON["DDR_NAME"] == "1") {
    base = PTH; sub(/^.*\//, "", base)
    lb = tolower(base)
    if (lb ~ /research|comparison|rejected|rejection|findings|result|-vs-/ || lb ~ /^(spec|plan)\.(md|markdown|html?)$/ || lb ~ /-(spec|plan)\.(md|markdown|html?)$/ || match(base, KEY)) emit(0, "record-name", base, "")
    if (!IND && index(lb, "decision-record") > 0) emit(0, "decision-record", base, "")
    if (ENVIRON["DDR_PROSE"] == "1" && lb ~ /\.(rst|adoc|asciidoc|org|mdx|mkd|mdown|markdn|mdwn|textile|rdoc|pod|wiki|mediawiki|creole|txt)$/) emit(0, "prose-format", base, "")
  }
}
{ sub(/\r$/, ""); L[NR] = $0 }
END {
  n = NR; fm = 0; np = 0; hb = 0; nh2 = 0
  if (!HTML && n >= 1 && L[1] == "---") {
    for (j = 2; j <= n; j++) if (L[j] == "---" || L[j] == "...") { fm = j; break }
  }
  for (i = 1; i <= n; i++) {
    raw = L[i]
    if (i <= fm) {
      if (i > 1 && i < fm && raw ~ /^(tickets?|spec_sha256|plan)[ \t]*:/) emit(i, "spec-plan-marker", collapse(raw), raw)
      continue
    }
    if (hb && !HTML && trim(raw) == "") { closeh(hn, hln, hbuf); hb = 0 }
    html_line(raw, i)
    if (substr(raw, 1, 16) == "Estimate record:") emit(i, "spec-plan-marker", collapse(raw), raw)
    s = HTML ? raw : strip(raw)
    if (index(s, "|") > 0) {
      body = trim(s)
      if (substr(body, 1, 1) == "|") body = substr(body, 2)
      if (length(body) > 0 && substr(body, length(body), 1) == "|") body = substr(body, 1, length(body) - 1)
      nc = split(body, cl, "[|]"); hit = 0; joined = ""
      for (q = 1; q <= nc; q++) { cl[q] = norm(cl[q]); joined = (q > 1 ? joined "|" : "") cl[q]; if (rejcell(cl[q])) hit = 1 }
      if (hit) emit(i, "rejection-row", joined, raw)
    }
    cells(raw, i)
    if (HTML) continue
    if (match(s, /^[ \t]*#+/)) {
      tmp = s; sub(/^[ \t]+/, "", tmp)
      match(tmp, /^#+/)
      lv = RLENGTH
      rest = substr(tmp, lv + 1)
      if (lv <= 6 && (rest == "" || rest ~ /^[ \t]/)) {
        t = norm(rest)
        heading(t, 0); flush(i)
        if (lv == 2) h2[++nh2] = tolower(t)
        np = 0
        continue
      }
    }
    if (np > 0 && s ~ /^[ \t]*(=+|-+)[ \t]*$/) {
      dash = (index(s, "-") > 0)
      split("", seen); acc = ""
      for (j = np; j >= 1; j--) {
        acc = (j == np) ? trim(para[j]) : trim(para[j]) " " acc
        t = norm(acc)
        heading(t, 0)
        for (q = 1; q <= HN; q++) if (!(HR[q] in seen)) { seen[HR[q]] = 1; emit(i, HR[q], HT[q], raw) }
        if (dash) h2[++nh2] = tolower(t)
      }
      np = 0
      continue
    }
    bt = trim(s)
    if (bt ~ /:$/) { sub(/:$/, "", bt); bt = trim(bt) }
    if (length(bt) >= 5 && (substr(bt, 1, 2) == "**" || substr(bt, 1, 2) == "__") && (substr(bt, length(bt) - 1) == "**" || substr(bt, length(bt) - 1) == "__")) {
      heading(norm(substr(bt, 3, length(bt) - 4)), 1); flush(i)
    }
    if (trim(s) == "") np = 0; else para[++np] = s
  }
  if (hb) closeh(hn, hln, hbuf)
  if (FORM) {
    g = ""
    for (q = 1; q <= nh2; q++) if (h2[q] == "context" || h2[q] == "decision" || h2[q] == "consequences") g = g (g == "" ? "" : ",") h2[q]
    if (g != "context,decision,consequences") emit(0, "decision-form", (g == "" ? "none" : g), "")
  }
}
EOF

IFS= read -r -d '' CMP <<'EOF'
$1 == "B" { cb[$3 SUBSEP $4]++; next }
$1 == "N" { k = $3 SUBSEP $4; cn[k]++; n++; rec[n] = $0; key[n] = k }
END { for (q = 1; q <= n; q++) if (cn[key[q]] > cb[key[q]]) print rec[q] }
EOF

IFS= read -r -d '' FMT <<'EOF'
BEGIN { p = ENVIRON["DDR_PATH"] }
NF >= 5 {
  raw = $5; if (raw == "") raw = $4
  sub(/^[ \t]+/, "", raw); sub(/[ \t]+$/, "", raw)
  if (length(raw) > 120) raw = substr(raw, 1, 120)
  print "ERROR: " p ":" $2 ": " $3 ": " raw
}
EOF

KEYFILE=scripts/lint/ticket-ref-allow.tsv
found=0
sha=""
top=""

die2() { printf 'check-docs-decision-records: %s\n' "$1" >&2; exit 2; }

base_arg=""
all=0
files=()
while [ $# -gt 0 ]; do
  case "$1" in
    --base) [ $# -ge 2 ] || die2 "--base needs a revision"; base_arg=$2; shift 2 ;;
    --all) all=1; shift ;;
    *) files+=("$1"); shift ;;
  esac
done
if [ "$all" -eq 1 ] && [ "${#files[@]}" -gt 0 ]; then die2 "--all takes no files"; fi

if [ "$all" -eq 1 ]; then mode=all
elif [ "${#files[@]}" -gt 0 ]; then mode=files
else mode=gate; fi

if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then top=$(git rev-parse --show-toplevel); fi
if [ "$mode" != files ] && [ -z "$top" ]; then die2 "not inside a git work tree"; fi

root=$(cd "$(dirname "$0")/../.." && pwd -P) || die2 "cannot locate the gate's own checkout"

if [ "$mode" = gate ] || [ -n "$base_arg" ]; then
  [ -n "$top" ] || die2 "--base needs a git work tree"
  if [ -n "$base_arg" ]; then
    case "$base_arg" in -*) die2 "bad --base: $base_arg" ;; esac
    sha=$(git rev-parse --verify --quiet "$base_arg^{commit}") || die2 "bad --base: $base_arg"
  elif sha=$(git rev-parse --verify --quiet 'HEAD^{commit}'); then
    if git rev-parse --verify --quiet 'refs/remotes/origin/main^{commit}' >/dev/null; then
      mb=$(git merge-base origin/main HEAD) && sha=$mb
    fi
  else
    sha=$(git hash-object -t tree /dev/null) || die2 "cannot compute the empty tree"
  fi
fi

if [ "$mode" = gate ] && [ "$root" = "$top" ] && git cat-file -e "$sha:$KEYFILE" >/dev/null 2>&1; then
  keyre=$(git cat-file blob "$sha:$KEYFILE" | awk -F'\t' '$1 == "key" { print $3; exit }')
else
  [ -r "$root/$KEYFILE" ] || die2 "cannot read the key row at $root/$KEYFILE"
  keyre=$(awk -F'\t' '$1 == "key" { print $3; exit }' < "$root/$KEYFILE")
fi
[ -n "$keyre" ] || die2 "the key row of $KEYFILE is missing or empty"

export DDR_TAG DDR_PATH DDR_HTML DDR_IND DDR_NAME DDR_PROSE DDR_WHOLE DDR_ALLOW DDR_KEY_RE
DDR_KEY_RE=$keyre

in_l() {
  case "$1" in
    docs/*|scripts/[Rr][Ee][Aa][Dd][Mm][Ee].[Mm][Dd]|scripts/[Rr][Ee][Aa][Dd][Mm][Ee].[Mm][Aa][Rr][Kk][Dd][Oo][Ww][Nn]|scripts/*/[Rr][Ee][Aa][Dd][Mm][Ee].[Mm][Dd]|scripts/*/[Rr][Ee][Aa][Dd][Mm][Ee].[Mm][Aa][Rr][Kk][Dd][Oo][Ww][Nn]) return 0 ;;
  esac
  return 1
}

in_c() {
  case "$1" in
    *.[Mm][Dd]|*.[Mm][Aa][Rr][Kk][Dd][Oo][Ww][Nn]|*.[Hh][Tt][Mm][Ll]|*.[Hh][Tt][Mm]) return 0 ;;
  esac
  return 1
}

allow_rules() {
  local d n r
  DDR_ALLOW=""
  while IFS=$'\t' read -r d n r _; do
    [ "${1%/*}" = "$d" ] || continue
    # shellcheck disable=SC2254
    case "${1##*/}" in $n) DDR_ALLOW="$DDR_ALLOW $r" ;; esac
  done <<'EOF'
docs/handover	*template*.md	result-heading	a brief template names the Results section a worker fills in
EOF
}

say() { found=1; printf 'ERROR: %s:%s: %s: %s\n' "$1" "$2" "$3" "$4"; }

report() {
  [ -n "$2" ] || return 0
  found=1
  printf '%s\n' "$2" | DDR_PATH=$1 awk -F'\t' "$FMT"
}

judge() {
  local f=$1 kind=$2 loc=$3 rd=$4 scan=0 bo no res
  DDR_PATH=$f DDR_IND=0 DDR_NAME=0 DDR_PROSE=0 DDR_WHOLE=0 DDR_HTML=0 DDR_ALLOW=""
  if [ "$loc" = 1 ]; then
    allow_rules "$f"
    case "$f" in docs/decisions/*) DDR_IND=1; DDR_WHOLE=1 ;; esac
  fi
  if [ "$kind" != chg ]; then
    DDR_NAME=1; DDR_WHOLE=1
    if [ "$loc" = 1 ]; then case "$f" in docs/*) DDR_PROSE=1 ;; esac; fi
  fi
  if [ "$kind" = expl ] || in_c "$f"; then scan=1; fi
  case "$f" in *.[Hh][Tt][Mm][Ll]|*.[Hh][Tt][Mm]) DDR_HTML=1 ;; esac
  if [ "$scan" = 0 ] && [ "$DDR_IND" = 0 ] && [ "$kind" = chg ]; then return 0; fi
  if [ "$scan" = 1 ]; then
    [ -r "$rd" ] || die2 "cannot read $f"
    if [ "$kind" = chg ]; then
      git cat-file -e "$sha:$f" >/dev/null 2>&1 || die2 "cannot read the base copy of $f"
      bo=$(git cat-file blob "$sha:$f" | DDR_TAG=B DDR_WHOLE=0 awk "$PROG") || die2 "scanner failed on the base copy of $f"
      no=$(DDR_TAG=N awk "$PROG" < "$rd") || die2 "scanner failed on $f"
      res=$(printf '%s\n%s\n' "$bo" "$no" | awk -F'\t' "$CMP") || die2 "comparison failed on $f"
      report "$f" "$res"
    else
      no=$(DDR_TAG=N awk "$PROG" < "$rd") || die2 "scanner failed on $f"
      report "$f" "$no"
    fi
  else
    no=$(DDR_TAG=N awk "$PROG" < /dev/null) || die2 "scanner failed on $f"
    report "$f" "$no"
  fi
}

if [ "$mode" = files ]; then
  for arg in "${files[@]}"; do
    [ -f "$arg" ] || [ -L "$arg" ] || continue
    case "$arg" in
      */*) dir=${arg%/*}; [ -n "$dir" ] || dir=/; b=${arg##*/} ;;
      *) dir=.; b=$arg ;;
    esac
    rel=$arg; loc=0
    if [ -n "$top" ] && [ -d "$dir" ]; then
      phys=$(cd "$dir" && pwd -P)/$b
      case "$phys" in "$top"/*) rel=${phys#"$top"/}; loc=1 ;; esac
    fi
    if [ -L "$arg" ]; then say "$rel" 0 symlink "$rel"; continue; fi
    judge "$rel" expl "$loc" "$arg"
  done
else
  cd "$top" || die2 "cannot enter $top"
  if [ "$mode" = all ]; then
    git ls-files -s -z > /dev/null || die2 "git ls-files failed"
    while IFS= read -r -d '' rec; do
      p=${rec#*$'\t'}; meta=${rec%%$'\t'*}; nm=${meta%% *}
      in_l "$p" || continue
      case "$nm" in 120000|160000) say "$p" 0 symlink "$p"; continue ;; esac
      judge "$p" new 1 "$p"
    done < <(git ls-files -s -z)
  else
    git diff --raw -z --no-renames --no-color --no-ext-diff --no-textconv --abbrev=40 "$sha" -- > /dev/null || die2 "git diff failed"
    while IFS= read -r -d '' meta && IFS= read -r -d '' p; do
      in_l "$p" || continue
      IFS=' ' read -r _ nm _ _ st <<< "${meta#:}"
      case "$st" in D*) continue ;; esac
      case "$nm" in 120000|160000) say "$p" 0 symlink "$p"; continue ;; esac
      case "$st" in M*) judge "$p" chg 1 "$p" ;; *) judge "$p" new 1 "$p" ;; esac
    done < <(git diff --raw -z --no-renames --no-color --no-ext-diff --no-textconv --abbrev=40 "$sha" --)
  fi
fi

if [ "$found" -eq 1 ]; then
  printf 'A public decision record goes in docs/decisions/ with Context, Decision and Consequences sections and no rejected options.\n'
  printf 'Research, results, findings, rejections, specs and plans go to the state repo (specs/<type>/) or Jira.\n'
  exit 1
fi
exit 0
