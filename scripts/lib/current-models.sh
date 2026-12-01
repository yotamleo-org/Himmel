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
# Current = the ids the registries name, minus any id that a newer generation
# of the same line supersedes. A line is the family and tier (gpt-*-sol,
# gpt-*-astra, claude-fable); a re-pin that adds gpt-6.3-sol makes gpt-6.2-sol
# stale with no edit here. A line with one id keeps it. A bare generation name
# (GPT-6.2, no tier) is current when it is the newest generation of any current
# gpt id, and stale when it is an older one, also when a registry names it. The
# rule needs a minor version: a bare "GPT-6" is not matched at all.
#
# The registries (a missing or empty one is an error, never an empty set):
#   lanes.json   every models[].id and profileDefaultModel of a lane
#   critics.json every panel[].model and claude_floor.model
#   model-prices.tsv  the first column of every row
# Env overrides, for a fixture or another checkout: CURRENT_MODELS_ROOT (repo
# root, default this checkout), CURRENT_MODELS_LANES, CURRENT_MODELS_CRITICS,
# CURRENT_MODELS_PRICES (file paths).
#
# Platform guard: bash 3.2+; jq, awk. No shell option is changed.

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
mode == "ids" {
  m = ids_in($0, got)
  for (i = 1; i <= m; i++) {
    id = got[i]; delete p; parse(id, p)
    seen[id] = 1; key[id] = p["key"]; ver[id] = p["v"] + 0
    if (!(p["key"] in best) || ver[id] > best[p["key"]]) best[p["key"]] = ver[id]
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
END {
  if (mode == "ids") {
    for (id in seen) if (id ~ /^gpt-/ && ver[id] > newest) newest = ver[id]
    for (id in seen) {
      if (ver[id] != best[key[id]]) continue
      if (id ~ /^gpt-[0-9]+(\.[0-9]+)?$/ && ver[id] != newest) continue
      print id
    }
  }
}'

current_models_family_regex() {
    printf '%s' 'claude-(opus|sonnet|haiku|fable)-[0-9]+([-.][0-9]+)?|gpt-[0-9]+(\.[0-9]+)?-(sol|astra|terra|luna)|gpt-[0-9]+\.[0-9]+|(Opus|Sonnet|Haiku|Fable)[ -][0-9]+([.-][0-9]+)?|GPT-[0-9]+(\.[0-9]+)?[ -](Sol|Astra|Terra|Luna)|GPT-[0-9]+\.[0-9]+'
}

current_models_ids() {
    local root lanes critics prices raw ids f
    root="${CURRENT_MODELS_ROOT:-$_CM_ROOT}"
    lanes="${CURRENT_MODELS_LANES:-$root/scripts/lanes/lanes.json}"
    critics="${CURRENT_MODELS_CRITICS:-$root/scripts/cr/critics.json}"
    prices="${CURRENT_MODELS_PRICES:-$root/scripts/lanes/lib/model-prices.tsv}"
    command -v jq > /dev/null 2>&1 || { echo 'current-models: jq is required' >&2; return 2; }
    for f in "$lanes" "$critics" "$prices"; do
        [ -r "$f" ] || { printf 'current-models: cannot read registry %s\n' "$f" >&2; return 2; }
    done
    local part
    raw=""
    for f in lanes critics prices; do
        case "$f" in
            lanes) part="$(jq -r '.lanes[]? | ((.models // [])[]? | .id? // empty), (.profileDefaultModel // empty)' "$lanes")" ;;
            critics) part="$(jq -r '(.panel[]? | .model? // empty), (.claude_floor.model? // empty)' "$critics")" ;;
            prices) part="$(awk -F '\t' '!/^#/ && NF { print $1 }' "$prices")" ;;
        esac || { printf 'current-models: cannot read the %s registry\n' "$f" >&2; return 2; }
        ids="$(printf '%s\n' "$part" | CM_RE="$(current_models_family_regex)" awk -v mode=ids "$_CM_AWK")"
        [ -n "$ids" ] || { printf 'current-models: the %s registry names no model id\n' "$f" >&2; return 2; }
        raw="$raw
$part"
    done
    ids="$(printf '%s\n' "$raw" | CM_RE="$(current_models_family_regex)" awk -v mode=ids "$_CM_AWK")" \
        || { echo 'current-models: the id scan failed' >&2; return 2; }
    ids="$(printf '%s\n' "$ids" | sort -u)" || { echo 'current-models: sorting the ids failed' >&2; return 2; }
    [ -n "$ids" ] || { echo 'current-models: the registries yield no current id' >&2; return 2; }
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
