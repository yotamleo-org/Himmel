#!/usr/bin/env bash
# check-live-caller.sh: does each named script have a live executable caller at <ref>? Sourced by check-added-unwired.sh as its one definition of a caller.
# Usage: check-live-caller.sh <ref> <script>...   (env LIVE_CALLER_PENDING=<file>: paths, one per line, that never count as callers)
# Exit: 0 every script wired, 1 some unwired (one UNWIRED line each), 2 usage / unreadable ref.
ALLOW_PATH_RE='(^|/)(fixtures|testdata|node_modules)/'

lc_show() { git show "$ref:$1" 2>/dev/null; }
lc_exists() { git cat-file -e "$ref:$1" 2>/dev/null; }
lc_bn_re() { printf '(^|[^A-Za-z0-9._-])%s([^A-Za-z0-9._-]|$)' "${1//./\\.}"; }
lc_is_pending() { P="$1" awk -F'|' '$2 == ENVIRON["P"] {f=1} END {exit !f}' "$tmp/pending"; }

lc_load_test_row() {
  TEST_HELPER_RE=$(awk -F'\t' '$1 == "test" { print $2; exit }' "$HERE/../lint/ticket-ref-allow.tsv" 2>/dev/null)
  [ -n "$TEST_HELPER_RE" ] || { echo "check-added-unwired: no test row in $HERE/../lint/ticket-ref-allow.tsv, cannot evaluate" >&2; return 1; }
}

workflow_run_file() {
  lc_show "$1" | RE="$2" awk '
    function ind(s) { match(s, /^ */); return RLENGTH }
    function cut(s,   n, i, q, ch) {
      n = length(s); q = ""
      for (i = 1; i <= n; i++) {
        ch = substr(s, i, 1)
        if (q == "") { if (ch == "\047" || ch == "\"") q = ch; else if (ch == "#" && substr(s, i - 1, 1) ~ /[ \t]/) return substr(s, 1, i - 1) }
        else if (ch == q) q = ""
      }
      return s
    }
    function iv(v) { sub(/^[ \t]+/, "", v); return cut(v ~ /^["\047]/ ? substr(v, 2) : v) }
    { c = cut($0) }
    envon && /^ *[^ #]/ && ind($0) <= envk { envon = 0 }
    envon { next }
    c ~ /^ *(env|with|defaults|inputs|outputs|secrets):[ \t]*$/ { envon = 1; envk = ind($0); inrun = 0; next }
    /^ *(- +)?run:/ {
      k = index($0, "run:") - 1
      if (iv(substr($0, k + 5)) ~ ENVIRON["RE"]) found = 1
      inrun = 1; next
    }
    inrun && /^ *$/ { next }
    inrun && /^ *#/ { next }
    inrun && ind($0) > k { if (c ~ ENVIRON["RE"]) found = 1; next }
    { inrun = 0 }
    END { exit !found }'
}

workflow_runs() {
  local esc wf re
  esc=$(printf '%s' "$1" | sed 's/[][\.*^$+?(){}|]/\\&/g')
  re="(^|[ '\"(=])(\./)?$esc([^A-Za-z0-9._/-]|\$)"
  while IFS= read -r wf; do
    case "$wf" in *.yml|*.yaml) ;; *) continue ;; esac
    workflow_run_file "$wf" "$re" && return 0
  done < <(git ls-tree --name-only "$ref" -- .github/workflows/)
  return 1
}

lc_strip_hash() {
  awk -v py="${1:-}" '
    /^[[:space:]]*#/ { next }
    {
      n = length($0); q = ""; out = ""
      for (i = 1; i <= n; i++) {
        c = substr($0, i, 1)
        if (q == "") {
          if (c == "\047" || c == "\"") q = c
          else if (c == "#" && (py != "" || i == 1 || substr($0, i - 1, 1) ~ /[[:space:];&|(]/)) break
        } else if (c == "\\" && q == "\"") { out = out c; i++; c = substr($0, i, 1) }
        else if (c == q) q = ""
        out = out c
      }
      print out
    }'
}

lc_strip_slash() {
  awk '
    {
      n = length($0); q = ""; out = ""
      for (i = 1; i <= n; i++) {
        c = substr($0, i, 1); d = substr($0, i, 2)
        if (blk) { if (d == "*/") { blk = 0; i++ } continue }
        if (q == "") {
          if (c == "\047" || c == "\"" || c == "`") q = c
          else if (d == "//") break
          else if (d == "/*") { blk = 1; i++; continue }
        } else if (c == "\\") { out = out c; i++; c = substr($0, i, 1) }
        else if (c == q) q = ""
        out = out c
      }
      print out
    }'
}

lc_strip_md_exec() {
  awk '
    /^[[:space:]]*(```+|~~~+)/ {
      f = $0; sub(/^[[:space:]]*/, "", f); fc = substr(f, 1, 1); fl = 0
      while (substr(f, fl + 1, 1) == fc) fl++
      rest = substr(f, fl + 1)
      if (!inf) { lang = tolower(rest); sub(/^[[:space:]]*/, "", lang); sub(/[^a-z].*/, "", lang); inf = 1; ofc = fc; ofl = fl; sh = (lang ~ /^(sh|bash|shell|zsh|console)$/); next }
      if (fc == ofc && fl >= ofl && rest ~ /^[[:space:]]*$/) { inf = 0; sh = 0; next }
    }
    inf { if (sh && $0 !~ /^[[:space:]]*#/) print }'
}

lc_code_text() {
  case "$1" in
    *.json) lc_show "$1" ;;
    *.js|*.mjs|*.cjs|*.ts|*.tsx|*.jsx) lc_show "$1" | lc_strip_slash ;;
    *.py) lc_show "$1" | lc_strip_hash py ;;
    *) lc_show "$1" | lc_strip_hash ;;
  esac
}

lc_names() {
  lc_code_text "$1" | grep -cE -- "$2" >/dev/null
}

lc_skill_entry() {
  case "$1" in
    marketplace/plugins/*/skills/*/SKILL.md|.claude/skills/*/SKILL.md|.agents/skills/*/SKILL.md|marketplace/plugins/*/commands/*.md) ;;
    *) return 1 ;;
  esac
  grep -qE "$ALLOW_PATH_RE" <<<"$1" && return 1
  lc_show "$1" | lc_strip_md_exec | lc_strip_hash | grep -cE -- "$2" >/dev/null
}

lc_code_file() {
  case "$1" in scripts/*|marketplace/*|.github/scripts/*) ;; *) return 1 ;; esac
  case "$1" in *.sh|*.bash|*.py|*.js|*.mjs|*.cjs|*.ts|*.tsx) return 0 ;; esac
  [[ $(git ls-tree "$ref" -- "$1") == 100755* ]]
}

lc_test_file() {
  case "$1" in
    test-*|*/test-*|test_*|*/test_*|*.test.*|*_test.*|tests/*|*/tests/*) return 0 ;;
  esac
  return 1
}

lc_never_caller() {
  local r="$1" t="$2"
  case "$r" in *.md|*.txt|*.rst|*.adoc|*.tsv|*.csv|docs/*|handovers/*|scripts/eval/prose-ablation/*|scripts/observability/ledgers.json) return 0 ;; esac
  case "$r" in scripts/eval/*/grade.py|scripts/eval/grade.py) case "$t" in scripts/eval/*) ;; *) return 0 ;; esac ;; esac
  grep -qE "$ALLOW_PATH_RE" <<<"$r" && return 0
  if lc_test_file "$r"; then grep -qE "$TEST_HELPER_RE" <<<"$t" || return 0; fi
  return 1
}

lc_root_surface() {
  local r="$1" re="$2"
  case "$r" in
    .claude/settings.json|.codex/hooks.json|.codex/hook-chains.conf|marketplace/plugins/*/hooks/hooks.json|.pre-commit-config.yaml|scripts/proof/run.sh|scripts/evidence/record.sh|scripts/ci/run-shell-tests.sh)
      return 0 ;;
    .github/workflows/*.yml|.github/workflows/*.yaml)
      case "${r#.github/workflows/}" in */*) return 1 ;; esac
      workflow_run_file "$r" "$re" ;;
    scripts/himmelctl/lib/cadence-registry.json)
      lc_show "$r" | grep -E '"script"[[:space:]]*:' | grep -cE -- "$re" >/dev/null ;;
    package.json|*/package.json)
      lc_show "$r" | jq -r '(.scripts // {}) | to_entries[] | select(.key | test("^test") | not) | .value' 2>/dev/null | grep -cE -- "$re" >/dev/null ;;
    *) return 1 ;;
  esac
}

lc_registered() {
  local LC_ALL=C proof_path='^scripts/proof/checks/[a-z][a-z0-9]*/[0-9]+[.]sh$'
  local driver_path='^scripts/evidence/drivers/[a-z][a-z0-9]*/[0-9]+[.]sh$'
  if [[ $1 =~ $proof_path ]]; then
    lc_show scripts/proof/run.sh | grep -Fx 'CHECKS=scripts/proof/checks' >/dev/null
  elif [[ $1 =~ $driver_path ]]; then
    lc_show scripts/evidence/record.sh | grep -Fx 'DRIVERS=scripts/evidence/drivers' >/dev/null
  else
    return 1
  fi
}

lc_live() {
  local t="$1" b="${1##*/}" pat generic_pat="" imp r re ok=1
  local -a words=(-e "$b")
  lc_registered "$t" && return 0
  pat="$(lc_bn_re "$b")"
  case "$b" in
    *.ts|*.tsx|*.js|*.mjs)
      case "${b%.*}" in
        index|utils|util|helpers|types|main|config|constants|common)
          imp="${t%/*}"; imp="${imp##*/}/${b%.*}"; words+=(-e "/$imp"); imp="${imp//./\\.}"
          pat="$pat|/${imp}(\\.[jt]sx?|\\.mjs)?['\"]"
          generic_pat="['\"]\\./${b%.*}(\\.[jt]sx?|\\.mjs)?['\"]" ;;
        *) imp="${b%.*}"; words+=(-e "/$imp"); imp="${imp//./\\.}"; pat="$pat|/${imp}(\\.[jt]sx?|\\.mjs)?['\"]" ;;
      esac ;;
  esac
  {
    git grep -lIF "${words[@]}" "$ref" -- . ':(exclude)handovers' 2>/dev/null
    if [ -n "$generic_pat" ]; then
      git grep -lIE -e "$generic_pat" "$ref" -- "${t%/*}" 2>/dev/null | while IFS= read -r g; do
        g="${g#"$ref":}"; [ "${g%/*}" = "${t%/*}" ] && printf '%s:%s\n' "$ref" "$g"
      done
    fi
  } | sed "s#^$ref:##" | grep -vxF "$t" | sort -u > "$tmp/refs"
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    lc_is_pending "$r" && continue
    re="$pat"
    [ -z "$generic_pat" ] || [ "${r%/*}" != "${t%/*}" ] || re="$pat|$generic_pat"
    lc_skill_entry "$r" "$re" && { ok=0; break; }
    lc_never_caller "$r" "$t" && continue
    lc_names "$r" "$re" || continue
    if grep -qxF -- "$r" "$tmp/wired" 2>/dev/null || lc_root_surface "$r" "$re"; then ok=0; break; fi
    if lc_test_file "$r"; then ok=0; break; fi
    if lc_code_file "$r"; then ok=0; break; fi
  done < "$tmp/refs"
  [ "$ok" -eq 0 ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  if [ "$#" -lt 2 ]; then
    echo "usage: check-live-caller.sh <ref> <script>..." >&2
    exit 2
  fi
  ref="$1"; shift
  HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
  git rev-parse --show-toplevel >/dev/null 2>&1 || exit 2
  git cat-file -e "$ref^{commit}" 2>/dev/null || { echo "check-live-caller: cannot read $ref" >&2; exit 2; }
  lc_load_test_row || exit 2
  # prim-ok: private tmpdir; fixture trees carry no scripts/lib to source prim.sh from
  tmp=$(if [ -n "${TMPDIR:-}" ]; then mktemp -d "$TMPDIR/live-caller.XXXXXX"; else mktemp -d -t live-caller.XXXXXX; fi) || exit 2
  trap 'rm -rf "$tmp"' EXIT
  : > "$tmp/wired"; : > "$tmp/pending"
  if [ -n "${LIVE_CALLER_PENDING:-}" ]; then
    lc_pf=$(cd -P -- "$(dirname -- "$LIVE_CALLER_PENDING")" && pwd -P)/$(basename -- "$LIVE_CALLER_PENDING") || exit 2
    lc_tr=$(cd -P -- "$(dirname -- "$tmp")" && pwd -P); lc_gr=$(cd -P -- "$(git rev-parse --show-toplevel)" && pwd -P)
    { [ -f "$LIVE_CALLER_PENDING" ] && [ -r "$LIVE_CALLER_PENDING" ] && [ ! -L "$LIVE_CALLER_PENDING" ] && { [ "${lc_pf#"$lc_tr"/}" != "$lc_pf" ] || [ "${lc_pf#"$lc_gr"/}" != "$lc_pf" ]; }; } || { echo "check-live-caller: LIVE_CALLER_PENDING must be a plain file under the temp dir or the repo" >&2; exit 2; }
    while IFS= read -r lc_p; do [ -n "$lc_p" ] && printf 'x|%s\n' "$lc_p" >> "$tmp/pending"; done < "$lc_pf"
  fi
  rc=0
  for lc_s in "$@"; do
    if ! lc_exists "$lc_s"; then
      echo "UNWIRED $lc_s: not present at $ref"; rc=1; continue
    fi
    lc_live "$lc_s" || { echo "UNWIRED $lc_s: no live executable caller (prose, registries, comments, tests and dead islands do not count)"; rc=1; }
  done
  [ "$rc" -ne 0 ] || echo "LIVE-CALLER OK"
  exit "$rc"
fi
