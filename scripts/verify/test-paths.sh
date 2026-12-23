#!/usr/bin/env bash
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
MODE="$DIR/gate-mode"
TSV="$DIR/paths.tsv"
TAB=$(printf '\t')
FAILS=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILS=$((FAILS + 1)); }

if printf 'observe\n' | cmp -s - "$MODE"; then pass "gate-mode is the one line observe"
else fail "gate-mode is not the one line observe"; fi

if [ ! -s "$TSV" ]; then
  fail "missing $TSV"
  exit 1
fi

bad=""
while IFS="$TAB" read -r class ere extra; do
  if [ -z "$class" ] || [ -z "$ere" ] || [ -n "$extra" ]; then bad="$bad [$class: not two columns]"; continue; fi
  case "$class" in
    ui-deps) continue ;;
    ui | non-ui | t2 | t3 | vm-only | darwin | browser) ;;
    *) bad="$bad [unknown class $class]"; continue ;;
  esac
  printf '' | grep -E -- "$ere" >/dev/null 2>&1
  [ $? -le 1 ] || bad="$bad [$class: $ere]"
done < "$TSV"
if [ -z "$bad" ]; then pass "every row is well formed and compiles"
else fail "bad rows:$bad"; fi

classes() {
  while IFS="$TAB" read -r class ere; do
    [ "$class" = ui-deps ] && continue
    printf '%s\n' "$1" | grep -qE -- "$ere" && echo "$class"  # pipefail-ok: one line
  done < "$TSV" | sort -u | paste -sd' ' -
}
is() {
  got=$(classes "$1")
  if [ "$got" = "$2" ]; then pass "$1 is $2"; else fail "$1: want '$2', got '$got'"; fi
}
is scripts/config-ui/public/x.js "browser ui"
is scripts/machine-setup/x.sh "t2 t3"
is scripts/vm/x.sh "t3 vm-only"
is scripts/config-ui/x.json "browser ui"
is site/src/x.json ui
is launchd/x.plist darwin
is launchd/x.sh darwin
is x/y.plist darwin
is scripts/setup.sh t2
is scripts/machine-setup/macos.sh "darwin t2 t3"

is marketplace/plugins/himmel-ops/skills/s/t.html "non-ui ui"
is docs/page.html "non-ui ui"
is scripts/evidence/x.html "non-ui ui"
is scripts/eval/x.html "non-ui ui"
is scripts/config-ui/public/x.html "browser ui"

nonui=$(grep "^non-ui$TAB" "$TSV" | cut -f2 | paste -sd' ' -)
if [ "$nonui" = "^marketplace/plugins/ ^docs/ ^scripts/evidence/ ^scripts/eval/" ]; then pass "non-ui holds only the plugin, docs, evidence and eval trees"
else fail "non-ui rows: $nonui"; fi

vm=$(grep "^vm-only$TAB" "$TSV")
if [ "$vm" = "vm-only$TAB^scripts/vm/" ]; then pass "vm-only holds only scripts/vm/"
else fail "vm-only rows: $vm"; fi

[ "$FAILS" -eq 0 ]
