#!/usr/bin/env bash
# selector: tree-scan
# test-positioning-words.sh — no tracked README.md, docs/, site/, plugin command or SKILL.md, or scripts/config-ui/public/ line calls himmel a harness, a "software factory" or an "SDLC control plane"; "the harness" alone names Claude Code, Codex and the others and passes.
# Usage: bash scripts/docs/test-positioning-words.sh (lint the repo, then the fixture cases) | --lint [--root DIR] [--allow FILE]. Allowlist rows in positioning-allowlist.txt: path<TAB>text on the line<TAB>reason. Exit 0 clean, 1 hit/bad row/failed case, 2 usage or git error. Platform guard (posix-bash): bash 3.2+, git, awk.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"

W='[^[:alnum:]_]'
PATTERN="himmel harness|harness on top of|software factory|sdlc control plane|himmel as (a|an|the) harness|(^|$W)(himmel|it)($W.{0,40})?${W}is (a|an|the) harness($W|\$)"
USAGE="usage: $0 [--lint [--root DIR] [--allow FILE]]"

lint() {
  local root="$1" allow="$2" hits rc=0
  hits=$(git -C "$root" grep -n -I -i -E -e "$PATTERN" -- README.md docs site \
    ':(glob)marketplace/plugins/*/commands/**' ':(glob)marketplace/plugins/*/skills/*/SKILL.md' \
    scripts/config-ui/public) || rc=$?
  [ "$rc" -le 1 ] || { echo "test-positioning-words: git grep failed in $root (rc $rc)" >&2; return 2; }
  printf '%s\n' "$hits" | awk -v allow="$allow" '
    BEGIN {
      while ((getline line < allow) > 0) {
        n++
        if (line ~ /^[ \t]*(#|$)/) continue
        k = split(line, f, "\t")
        if (k != 3 || f[1] == "" || f[2] == "" || f[3] == "") { printf "FAIL allowlist row %d needs path, text and reason: %s\n", n, line; bad++; continue }
        rows++; rp[rows] = f[1]; rt[rows] = f[2]; rl[rows] = n
      }
      close(allow)
    }
    $0 == "" { next }
    {
      p = substr($0, 1, index($0, ":") - 1); rest = substr($0, length(p) + 2)
      text = substr(rest, index(rest, ":") + 1)
      for (i = 1; i <= rows; i++) if (rp[i] == p && index(text, rt[i]) > 0) { used[i] = 1; next }
      printf "FAIL %s: calls himmel a harness, a software factory or an SDLC control plane\n", $0; bad++
    }
    END {
      for (i = 1; i <= rows; i++) if (!(i in used)) { printf "FAIL stale allowlist row %d matches no hit: %s\n", rl[i], rp[i]; bad++ }
      exit bad ? 1 : 0
    }'
}

if [ "${1:-}" = "--lint" ]; then
  shift
  root="$REPO_ROOT"; allow="$HERE/positioning-allowlist.txt"
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --root) [ "$#" -ge 2 ] || { echo "$USAGE" >&2; exit 2; }; root="$2"; shift 2 ;;
      --allow) [ "$#" -ge 2 ] || { echo "$USAGE" >&2; exit 2; }; allow="$2"; shift 2 ;;
      *) echo "$USAGE" >&2; exit 2 ;;
    esac
  done
  [ -f "$allow" ] || { echo "test-positioning-words: no allowlist: $allow" >&2; exit 2; }
  lint "$root" "$allow"
  exit $?
fi
[ "$#" -eq 0 ] || { echo "$USAGE" >&2; exit 2; }

# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HERE/../lib/fixture-tempdir.sh"

pass=0; fail=0
ok() { pass=$((pass + 1)); }
bad() { echo "FAIL: $*" >&2; fail=$((fail + 1)); }

OUT=$(lint "$REPO_ROOT" "$HERE/positioning-allowlist.txt"); RC=$?
if [ "$RC" -eq 0 ]; then ok; else bad "repo lint, rc $RC:"; printf '%s\n' "$OUT" >&2; fi

SB=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$SB"' EXIT
put() { mkdir -p "$SB/$(dirname "$1")" && printf '%s\n' "$2" >"$SB/$1"; }
git -C "$SB" init -q || exit 1
put README.md "Claude Code is the harness; himmel governs it. It is not a harness."
put docs/a.md "Run the harness, then restart the harness."
put scripts/notes.md "the himmel harness, out of scope"
put .claude/commands/x.md "description: Diagnose himmel harness health."
put scripts/docs/allow.txt ""
git -C "$SB" add -A || exit 1
run() { OUT=$(lint "$SB" "$SB/scripts/docs/allow.txt"); RC=$?; }
has() { case "$OUT" in *"$1"*) return 0 ;; esac; return 1; }

run
if [ "$RC" -eq 0 ]; then ok; else bad "GREEN: 'the harness', 'is not a harness' and out-of-scope paths pass, got rc $RC: $OUT"; fi

put docs/b.md "Update the himmel harness."
put docs/c.md "a harness on top of Claude Code's own harness"
put site/d.md "so the fleet runs as one Software Factory"
put marketplace/plugins/p/commands/e.md "description: an SDLC control plane for teams"
put marketplace/plugins/p/skills/s/SKILL.md "himmel is a harness for agents"
put scripts/config-ui/public/f.js "label: 'It is the harness you need'"
put docs/g.md "adopters who only run himmel as a harness"
git -C "$SB" add -A || exit 1
run
n=$(printf '%s\n' "$OUT" | grep -c '^FAIL ')
if [ "$RC" -eq 1 ] && [ "$n" -eq 7 ]; then ok; else bad "RED: want rc 1 and 7 hits, got rc $RC and $n: $OUT"; fi
for f in docs/b.md docs/c.md site/d.md marketplace/plugins/p/commands/e.md \
  marketplace/plugins/p/skills/s/SKILL.md scripts/config-ui/public/f.js docs/g.md; do
  if has "FAIL $f:1:"; then ok; else bad "RED: no hit named for $f: $OUT"; fi
done

git -C "$SB" rm -q --cached docs/c.md site/d.md marketplace/plugins/p/commands/e.md \
  marketplace/plugins/p/skills/s/SKILL.md scripts/config-ui/public/f.js docs/g.md || exit 1
printf 'docs/b.md\tthe himmel harness\tquotes the old wording on purpose\n' >"$SB/scripts/docs/allow.txt"
run
if [ "$RC" -eq 0 ]; then ok; else bad "ALLOW: a row with a reason lets its line through, got rc $RC: $OUT"; fi

printf 'docs/b.md\tthe himmel harness\t\n' >"$SB/scripts/docs/allow.txt"
run
if [ "$RC" -eq 1 ] && has "FAIL allowlist row 1 needs path, text and reason"; then ok; else bad "ALLOW: a row with no reason is refused, got rc $RC: $OUT"; fi

printf 'docs/b.md\tthe himmel harness\tok\ndocs/a.md\tgone text\tok\n' >"$SB/scripts/docs/allow.txt"
run
if [ "$RC" -eq 1 ] && has "FAIL stale allowlist row 2" && ! has "docs/b.md:1:"; then ok; else bad "ALLOW: a stale row is refused, got rc $RC: $OUT"; fi

echo "test-positioning-words: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
