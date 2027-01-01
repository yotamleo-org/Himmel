#!/usr/bin/env bash
# Suite for docs/guide/second-model-review.md, the user page on the review.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
PAGE="${1:-$ROOT/docs/guide/second-model-review.md}"

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 required" >&2; exit 1; }

cite_problems() {
  python3 -I - "$1" "$ROOT" <<'PY' || echo "could not read $1"
import os, re, sys
page, root = sys.argv[1], sys.argv[2]
text = open(page, encoding="utf-8").read()
m = re.search(r"^## What a finding does\n(.*?)(?=^## )", text, flags=re.S | re.M)
if not m:
    print("no 'What a finding does' section")
else:
    for line in m.group(1).splitlines():
        if line.startswith("- ") and "<!-- source:" not in line:
            print("rule without a source comment: " + line[:80])
cites = re.findall(r"<!--\s*source:\s*(.*?)\s*-->", text, flags=re.S)
if not cites:
    print("no source comments")
real_root = os.path.realpath(root)
for c in cites:
    for path in (p.strip() for p in c.split(",")):
        full = os.path.realpath(os.path.join(root, path))
        if os.path.isabs(path) or not full.startswith(real_root + os.sep):
            print("cited path outside the tree: " + path)
        elif not os.path.isfile(full):
            print("cited file missing: " + path)
PY
}

page_text() {
  python3 -I -c 'import re,sys; sys.stdout.write(re.sub(r"<!--.*?-->", "", open(sys.argv[1], encoding="utf-8").read(), flags=re.S))' "$1"
}

has_for_now() { local t; t=$(page_text "$1") || return 0; grep -qi 'for now' <<< "$t"; }

reads_trusted_command() { grep -qF "\$HIMMEL_REPO/.claude/commands/pr-check.md" "$1"; }

portable_files() {
  sed -n '/^PORTABLE_FILES=(/,/^)/p' "$ROOT/scripts/adopt.sh" | sed -e 's/^[[:space:]]*//' -e '/^PORTABLE_FILES=(/d' -e '/^)/d' -e '/^#/d' -e '/^$/d'
}

if [ ! -f "$PAGE" ]; then
  bad "page exists" "$PAGE"
  printf '\n%d passed, %d failed\n' "$pass" "$fail"
  exit 1
fi

problems=$(cite_problems "$PAGE")
if [ -z "$problems" ]; then ok "CITES: every rule cites a file that exists"; else bad "CITES: every rule cites a file that exists" "$problems"; fi

if has_for_now "$PAGE"; then bad "NOW: no 'for now' reach tag" "$(page_text "$PAGE" | grep -i 'for now')"; else ok "NOW: no 'for now' reach tag"; fi

portable=$(portable_files)
text=$(page_text "$PAGE" | tr -s ' \n' '  ')
missing=""
for f in scripts/hooks/block-unresolved-cr-merge.sh scripts/lib/review-merge-gate.sh scripts/handover/critics.json; do
  grep -qxF "$f" <<< "$portable" || missing="$missing $f"
done
if ! grep -qF '**In your own project.**' <<< "$text"; then
  bad "REACH: the page states the in-project reach"
elif [ -n "$missing" ]; then
  bad "REACH: the merge gate's reviewer check is copied into a project" "not in adopt.sh PORTABLE_FILES:$missing"
else
  ok "REACH: the merge gate's reviewer check is copied into a project"
fi
if ! grep -qF 'ships with the himmel checkout, not your project' <<< "$text"; then
  bad "REACH: the page says /pr-check stays in the himmel checkout"
elif grep -qxF .claude/commands/pr-check.md <<< "$portable"; then
  bad "REACH: /pr-check is not copied into a project" "adopt.sh now copies .claude/commands/pr-check.md: rewrite 'Where it runs'"
else
  ok "REACH: /pr-check is not copied into a project"
fi
if ! grep -qF 'HIMMEL_REPO' <<< "$text"; then
  bad "REACH: the page names the HIMMEL_REPO anchor"
elif reads_trusted_command "$ROOT/marketplace/plugins/himmel-ops/skills/pr-check/SKILL.md"; then
  ok "REACH: the plugin reads the review command from the HIMMEL_REPO checkout"
else
  bad "REACH: the plugin reads the review command from the HIMMEL_REPO checkout" "marketplace/plugins/himmel-ops/skills/pr-check/SKILL.md names another source"
fi

fx=$(mktemp -d -t smr-page.XXXXXX) || { bad "CONTROL: mktemp"; printf '\n%d passed, %d failed\n' "$pass" "$fail"; exit 1; }
trap 'rm -rf "$fx"' EXIT
if ! { printf '## What a finding does\n\n- A rule. <!-- source: scripts/cr/no-such-script.sh -->\n\n## Next\n' >"$fx/cite.md" &&
  printf '## What a finding does\n\n- A rule. <!-- source: %s -->\n\n## Next\n' "$fx/cite.md" >"$fx/outside.md" &&
  printf 'It runs from your himmel clone, for now.\n' >"$fx/now.md" &&
  printf 'Read .claude/commands/pr-check.md of this repository.\n' >"$fx/skill.md"; }; then
  bad "CONTROL: write the fixtures" "$fx"
  printf '\n%d passed, %d failed\n' "$pass" "$fail"
  exit 1
fi
case "$(cite_problems "$fx/cite.md")" in *"cited file missing: scripts/cr/no-such-script.sh"*) ok "CONTROL: a missing cited script fails CITES" ;; *) bad "CONTROL: a missing cited script fails CITES" ;; esac
case "$(cite_problems "$fx/outside.md")" in *"cited path outside the tree: $fx/cite.md"*) ok "CONTROL: a cited path outside the tree fails CITES" ;; *) bad "CONTROL: a cited path outside the tree fails CITES" ;; esac
if has_for_now "$fx/now.md"; then ok "CONTROL: a 'for now' tag fails NOW"; else bad "CONTROL: a 'for now' tag fails NOW"; fi
if reads_trusted_command "$fx/skill.md"; then bad "CONTROL: a command read from the reviewed repository fails REACH"; else ok "CONTROL: a command read from the reviewed repository fails REACH"; fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
