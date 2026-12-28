#!/usr/bin/env bash
# verify: fix
# evidence: the chief-route.ts reply command in docs/handover/chief-sections/owed.md skips empty and whitespace-only draft files, sends a non-empty draft once, and himmel-ops plugin.json matches docs/tooling-catalog.md.
# mutate: marketplace/plugins/himmel-ops/.claude-plugin/plugin.json::"version": "0.4.
# not-shown: live Telegram delivery and real chief-route.ts execution (a stand-in bun on PATH records calls), and any host other than Linux (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout."
page="docs/handover/chief-sections/owed.md"
manifest="marketplace/plugins/himmel-ops/.claude-plugin/plugin.json"
catalog="docs/tooling-catalog.md"
[ -f "$page" ] && [ -f "$manifest" ] && [ -f "$catalog" ] || fail "owed.md, plugin.json or tooling-catalog.md is absent."

w="$(mktemp -d "${TMPDIR:?}/ev-owed.XXXXXX")" || fail "no scratch folder." # prim-ok: standalone driver in sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" || fail "cannot build scratch folder."
printf '#!/usr/bin/env bash\n{ printf "%%s " "$@" | tr "\\n" " "; echo; } >> "%s"\n' "$w/calls" > "$w/bin/bun"
chmod +x "$w/bin/bun"
[ "$(PATH="$w/bin:$PATH" command -v bun)" = "$w/bin/bun" ] || fail "the stand-in for bun is not the one on PATH."
PATH="$w/bin:$PATH" bun stand-in >/dev/null 2>&1
grep -qx 'stand-in ' "$w/calls" || fail "the stand-in for bun cannot be run."

: > "$w/empty.txt"
printf '   \t\n\n  \n' > "$w/blank.txt"
printf 'Ready for operator review.\n' > "$w/text.txt"
[ -s "$w/blank.txt" ] && [ -s "$w/text.txt" ] || fail "the draft files were not written."

# shellcheck disable=SC2016  # the backticks are page text
cmd="$(grep -o '`[^`]*chief-route\.ts"\{0,1\} reply[^`]*`' "$page" | tr -d '`')"
[ -n "$cmd" ] && [ "$(wc -l <<< "$cmd" | tr -d ' ')" = 1 ] || fail "owed.md does not show exactly one chief-route.ts reply command."
read -r guarded <<'CMD'
test -s "<text file>" && grep -q '[^[:space:]]' "<text file>" && bun "<repo>/scripts/telegram/chief-route.ts" reply --chief <chief> --owed <id> --doc "<absolute chief doc>" --kind chief-ask operator "$(cat "<text file>")"
CMD
read -r unguarded <<'CMD'
bun <repo>/scripts/telegram/chief-route.ts reply --chief <chief> --owed <id> --doc "<absolute chief doc>" --kind chief-ask operator "$(cat "<text file>")"
CMD
[ "$cmd" = "$guarded" ] || [ "$cmd" = "$unguarded" ] || fail "owed.md shows a command this script does not know, so it is not run."
cmd="${cmd//<repo>/\$EV_PAGE_REPO}"
cmd="${cmd//<chief>/ev-chief}"
cmd="${cmd//<id>/OW-1}"
cmd="${cmd//<absolute chief doc>/\$EV_PAGE_DOC}"
echo "1. The reply command is taken from docs/handover/chief-sections/owed.md."

count=""
run_case() {
  local filled="${cmd//<text file>/\$EV_PAGE_TEXT}"
  case "$filled" in *"<"[a-z]*">"*) fail "a placeholder of the command is not known." ;; esac
  : > "$w/calls"
  EV_PAGE_REPO="$PWD" EV_PAGE_DOC="$w/chief.md" EV_PAGE_TEXT="$w/$1" PATH="$w/bin:$PATH" bash -c "$filled" >/dev/null 2>&1
  count="$(wc -l < "$w/calls" | tr -d ' ')"
}
run_case empty.txt; empty="$count"
run_case blank.txt; blank="$count"
run_case text.txt; text="$count"
sentence=no; grep -qF 'Ready for operator review.' "$w/calls" && sentence=yes
echo "2. An empty file is sent $empty times."
echo "3. A file with only blanks is sent $blank times."
echo "4. A file with a sentence is sent $text times, with the sentence in it: $sentence."

plugin_ver="$(sed -n 's/^ *"version": "\([^"]*\)".*/\1/p' "$manifest")"
# shellcheck disable=SC2016  # the backticks are page text
cat_ver="$(sed -n 's/^| `himmel-ops` |.*version `\([^`]*\)`.*/\1/p' "$catalog")"
echo "5. The plugin has version ${plugin_ver:-none}, the catalog says ${cat_ver:-none}."

[ "$empty" = 0 ] && [ "$blank" = 0 ] && [ "$text" = 1 ] || fail "expected 0, 0 and 1 sends, got $empty, $blank and $text."
[ "$sentence" = yes ] || fail "the sentence of the draft is not in the command that sends it."
[ -n "$plugin_ver" ] && [ "$plugin_ver" = "$cat_ver" ] || fail "the plugin version ${plugin_ver:-none} does not match the catalog ${cat_ver:-none}."
echo "EVIDENCE-CLAIM holds"
