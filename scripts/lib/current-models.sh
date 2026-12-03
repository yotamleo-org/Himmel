#!/usr/bin/env bash
# scripts/lib/current-models.sh - SOURCED. The one definition of which model
# ids are current and which spellings name a model, so no checker keeps its own
# model list or regex.
#
# Public functions (stable names; the model-wording drift guard reuses them):
#   current_models_family_regex   print the ERE for a model name of a known
#                                 family: claude-(opus|sonnet|haiku|fable)-N[-N],
#                                 gpt-N[.N]-(sol|astra|terra|luna), gpt-N.N, and
#                                 the prose spellings (Opus 5.5, GPT-6.2 Sol).
#   current_models_ids            print the current ids, one per line, sorted.
#   current_models_stale [FILE..] print FILE<TAB>LINE<TAB>ID<TAB>TEXT for every
#                                 model name on a line that is not current; no
#                                 FILE reads stdin (FILE shown as "-"). rc 0 on
#                                 success, whether or not it printed a row; rc 2
#                                 when a registry or a FILE cannot be read.
#
# An id is the normalised form: lower case, prose spaces to hyphens, and the
# minor of a claude id joined with "-" (claude-opus-5.5 is claude-opus-5-5).
#

_CM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# shellcheck disable=SC2016
_CM_AWK='
function norm(s,   t) {
  t = tolower(s); gsub(/ /, "-", t)
  if (t ~ /^(opus|sonnet|haiku|fable)-/) t = "claude-" t
  if (t ~ /^claude-/) gsub(/\./, "-", t)
  return t
}
function ids_in(line, out,   rest, base, tok, pre, post, n) {
  n = 0; rest = line; base = 0
  while (rest != "" && match(rest, RE)) {
    pre = (base + RSTART > 1) ? substr(line, base + RSTART - 1, 1) : ""
    tok = substr(rest, RSTART, RLENGTH)
    post = substr(rest, RSTART + RLENGTH, 1)
    base += RSTART + RLENGTH - 1
    rest = substr(rest, RSTART + RLENGTH)
    if (pre ~ /[A-Za-z0-9_-]/ || post ~ /[A-Za-z0-9]/) continue
    out[++n] = norm(tok)
  }
  return n
}
function parse(id, p,   rest, a, b) {
  if (id ~ /^gpt-/) {
    split(substr(id, 5), a, "-"); split(a[1], b, ".")
    p["key"] = "gpt:" a[2]; p["v"] = b[1] * 1000 + b[2]
    p["family"] = "gpt"; p["major"] = b[1] + 0; p["minor"] = b[2] + 0
  } else {
    split(substr(id, 8), a, "-")
    p["key"] = "claude:" a[1]; p["v"] = a[2] * 1000000000 + a[3]
    p["family"] = a[1]; p["major"] = a[2] + 0; p["minor"] = (length(a[3]) >= 6) ? 0 : a[3] + 0
  }
}
BEGIN {
  RE = ENVIRON["CM_RE"]
  if (mode == "scan") {
    n = split(ENVIRON["CM_CURRENT"], c, "\n")
    for (i = 1; i <= n; i++) {
      cur[c[i]] = 1
      if (c[i] ~ /^gpt-/) { delete p; parse(c[i], p); if (p["v"] + 0 > newest) newest = p["v"] + 0 }
    }
  }
}
function bare_current(id,   p) {
  if (id !~ /^gpt-[0-9]+(\.[0-9]+)?$/) return 0
  parse(id, p)
  return (p["v"] + 0 == newest)
}
mode == "versions" {
  m = ids_in($0, got)
  for (i = 1; i <= m; i++) {
    delete p; parse(got[i], p)
    printf "%s\t%s\t%d\t%d\n", got[i], p["family"], p["major"], p["minor"]
  }
}
mode == "scan" {
  m = ids_in($0, got); fn = (FILENAME == "" ? "-" : FILENAME)
  for (i = 1; i <= m; i++) {
    id = got[i]
    if ((id in cur) || bare_current(id) || ((fn SUBSEP FNR SUBSEP id) in done)) continue
    done[fn SUBSEP FNR SUBSEP id] = 1
    printf "%s\t%d\t%s\t%s\n", fn, FNR, id, $0
  }
}
'

current_models_family_regex() {
    printf '%s' 'claude-(opus|sonnet|haiku|fable)-[0-9]+([-.][0-9]+)?|gpt-[0-9]+(\.[0-9]+)?-(sol|astra|terra|luna)|gpt-[0-9]+\.[0-9]+|(Opus|Sonnet|Haiku|Fable)[ -][0-9]+([.-][0-9]+)?|GPT-[0-9]+(\.[0-9]+)?[ -](Sol|Astra|Terra|Luna)|GPT-[0-9]+\.[0-9]+'
}

current_models_ids() {
    local raw ids
    raw="$(bash "$_CM_ROOT/scripts/lib/supported-models.sh" list --current)" || return 2
    ids="$(printf '%s\n' "$raw" | grep -Ex "$(current_models_family_regex)")" \
        || { echo 'current-models: the list yields no current id in the scanned families' >&2; return 2; }
    ids="$(printf '%s\n' "$ids" | sort -u)" || { echo 'current-models: sorting the ids failed' >&2; return 2; }
    printf '%s\n' "$ids"
}

current_models_stale() {
    local cur f
    for f in "$@"; do
        [ -r "$f" ] || { printf 'current-models: cannot read %s\n' "$f" >&2; return 2; }
    done
    cur="$(current_models_ids)" || return 2
    [ "$#" -gt 0 ] || set -- -
    CM_RE="$(current_models_family_regex)" CM_CURRENT="$cur" awk -v mode=scan "$_CM_AWK" "$@"
}

current_models_versions() {
    CM_RE="$(current_models_family_regex)" awk -v mode=versions "$_CM_AWK"
}
