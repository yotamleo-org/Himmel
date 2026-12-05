#!/usr/bin/env bash
# selector: tree-scan
# Suite for the generated plugin blocks of docs/tooling-catalog.md and their
# generator scripts/docs/gen-tooling-catalog.sh.
#
#   1. FRESH    — the committed page equals what the generator builds from the
#                 manifests (gen-tooling-catalog.sh --check exits 0).
#   2. CONTROL  — an untouched fixture copy passes, so 3 to 9 fail for their
#                 planted cause and not for the copy.
#   3. EDITED   — a hand edit inside a generated block fails as stale.
#   4. REMOVED  — a plugin deleted from marketplace.json fails as stale (its row
#                 is still on the page).
#   5. ADDED    — a plugin added to marketplace.json fails as stale (it has no
#                 row yet).
#   6. NO SOURCE— a deleted plugin-upstreams.json fails, naming the file.
#   7. NO MARKER— a page without a block marker fails, naming the marker.
#   8. NO ID    — a marketplace entry with no catalog id fails, naming it.
#   9. SYMLINK  — write mode refuses a docs/tooling-catalog.md that is a symlink
#                 and leaves the link's target untouched.
#  10. INTRO    — text outside the blocks survives a write unchanged.
#  11. SOURCES  — every block names its source on its first line, each named
#                 source exists, and each table row has the header's columns.
#  12. PLANTED  — a line added inside each generated block, one case per block,
#                 fails as stale.
#  13. SOURCES GONE OR DRIFTED — a script named in the headers table deleted or
#                 stripped of its header, a changed header, a skill that lost its
#                 description or was deleted, a hook removed from hooks.json, a
#                 deny entry removed from settings.json and a kit profile removed
#                 from the registry each fail, naming the source where they can.
#
# Usage: bash scripts/docs/test-tooling-catalog.sh
# Exit:  0 = every case passed, 1 = at least one failed (all are reported).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
GEN="$HERE/gen-tooling-catalog.sh"
PAGE="$ROOT/docs/tooling-catalog.md"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
subst() { local f="$1"; shift; sed "$@" "$f" >"$f.new" && mv "$f.new" "$f"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

SCRIPT_LIST=$(sed -n '/^SCRIPTS = \[/,/^\]/p' "$GEN" | grep -o '"scripts/[^"]*"' | tr -d '"')

fixture() {
    local d="$TMP/$1" files
    mkdir -p "$d/docs" "$d/marketplace/.claude-plugin" "$d/scripts/lanes" "$d/.claude" || return 1
    cp "$ROOT/docs/tooling-catalog.md" "$d/docs/" || return 1
    cp "$ROOT/marketplace/.claude-plugin/marketplace.json" "$d/marketplace/.claude-plugin/" || return 1
    cp "$ROOT/scripts/lanes/plugin-profiles.json" "$d/scripts/lanes/" || return 1
    cp "$ROOT/scripts/plugin-upstreams.json" "$d/scripts/" || return 1
    cp "$ROOT/.claude/settings.json" "$d/.claude/" || return 1
    files=$(cd "$ROOT" && find marketplace/plugins \( -path '*/.claude-plugin/plugin.json' -o -path '*/skills/*/SKILL.md' -o -path '*/commands/*.md' -o -name hooks.json \) -type f; echo "$SCRIPT_LIST")
    (cd "$ROOT" && printf '%s\n' "$files" | tar cf - -T -) | (cd "$d" && tar xf -) || return 1
    echo "$d"
}

expect_fail() {
    local err rc
    err=$(bash "$GEN" --check --root "$2" 2>&1 >/dev/null)
    rc=$?
    if [ "$rc" -eq 1 ] && [[ "$err" == *"$3"* ]]; then
        ok "$1"
    else
        bad "$1" "rc=$rc, wanted 1 with '$3'; got: $err"
    fi
}

err=$(bash "$GEN" --check 2>&1 >/dev/null)
rc=$?
if [ "$rc" -eq 0 ]; then ok "fresh: docs/tooling-catalog.md equals the generated blocks"; else bad "fresh: docs/tooling-catalog.md equals the generated blocks" "rc=$rc: $err"; fi

if d=$(fixture control); then
    err=$(bash "$GEN" --check --root "$d" 2>&1 >/dev/null)
    rc=$?
    if [ "$rc" -eq 0 ]; then ok "control: an untouched fixture copy passes"; else bad "control: an untouched fixture copy passes" "rc=$rc: $err"; fi
else
    bad "control: fixture copy" "could not build the fixture"
fi

if d=$(fixture edited); then
    subst "$d/docs/tooling-catalog.md" "s/^| \`lean-skills\` | /| \`lean-skills\` | EDITED BY HAND. /"
    expect_fail "edited: a hand edit inside a generated block fails" "$d" "docs/tooling-catalog.md is stale"
else
    bad "edited: fixture" "could not build the fixture"
fi

if d=$(fixture removed); then
    python3 -I -c 'import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
data["plugins"] = [x for x in data["plugins"] if x["name"] != "humanizer"]
json.dump(data, open(p, "w", encoding="utf-8"))' "$d/marketplace/.claude-plugin/marketplace.json"
    expect_fail "removed: a plugin deleted from marketplace.json fails" "$d" "docs/tooling-catalog.md is stale"
else
    bad "removed: fixture" "could not build the fixture"
fi

if d=$(fixture added); then
    python3 -I -c 'import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
data["plugins"].append({"name": "handover", "source": "./plugins/handover", "description": "A second row."})
json.dump(data, open(p, "w", encoding="utf-8"))' "$d/marketplace/.claude-plugin/marketplace.json"
    expect_fail "added: a plugin added to marketplace.json fails" "$d" "docs/tooling-catalog.md is stale"
else
    bad "added: fixture" "could not build the fixture"
fi

if d=$(fixture nosource); then
    rm -f "$d/scripts/plugin-upstreams.json"
    expect_fail "no source: a deleted plugin-upstreams.json fails" "$d" "missing source scripts/plugin-upstreams.json"
else
    bad "no source: fixture" "could not build the fixture"
fi

if d=$(fixture nomarker); then
    grep -v 'GENERATED plugins-dormant' "$ROOT/docs/tooling-catalog.md" >"$d/docs/tooling-catalog.md"
    expect_fail "no marker: a page without a block marker fails" "$d" "<!-- BEGIN GENERATED plugins-dormant -->"
else
    bad "no marker: fixture" "could not build the fixture"
fi

if d=$(fixture noid); then
    python3 -I -c 'import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
data["plugins"].append({"name": "ghost-plugin", "source": "./plugins/ghost-plugin", "description": "No catalog id."})
json.dump(data, open(p, "w", encoding="utf-8"))' "$d/marketplace/.claude-plugin/marketplace.json"
    expect_fail "no id: a marketplace entry with no catalog id fails" "$d" "marketplace entry ghost-plugin has no ghost-plugin@himmel id"
else
    bad "no id: fixture" "could not build the fixture"
fi

block_ids=$(grep -o '^<!-- BEGIN GENERATED [a-z-]* -->' "$PAGE" | awk '{print $4}')
for bid in $block_ids; do
    if d=$(fixture "planted-$bid"); then
        awk -v b="<!-- BEGIN GENERATED $bid -->" '{print} $0 == b {print "PLANTED BY HAND"}' "$d/docs/tooling-catalog.md" >"$d/page.new" && mv "$d/page.new" "$d/docs/tooling-catalog.md"
        expect_fail "planted: a line added inside the $bid block fails" "$d" "docs/tooling-catalog.md is stale"
    else
        bad "planted $bid: fixture" "could not build the fixture"
    fi
done

if d=$(fixture noscript); then
    rm -f "$d/scripts/ci/tmp-sweep.sh"
    expect_fail "no script: a script named in the headers table is gone" "$d" "missing source scripts/ci/tmp-sweep.sh"
else
    bad "no script: fixture" "could not build the fixture"
fi

if d=$(fixture noheader); then
    printf '#!/usr/bin/env bash\nset -u\n' >"$d/scripts/ci/tmp-sweep.sh"
    expect_fail "no header: a script that lost its header comment fails" "$d" "no header comment in scripts/ci/tmp-sweep.sh"
else
    bad "no header: fixture" "could not build the fixture"
fi

if d=$(fixture headerdrift); then
    subst "$d/scripts/ci/tmp-sweep.sh" '2s/.*/# tmp-sweep.sh — a different purpose entirely./'
    expect_fail "header drift: a changed script header fails as stale" "$d" "docs/tooling-catalog.md is stale"
else
    bad "header drift: fixture" "could not build the fixture"
fi

if d=$(fixture nodesc); then
    subst "$d/marketplace/plugins/himmel-ops/skills/vm/SKILL.md" '/^description:/d'
    expect_fail "no description: a skill with no frontmatter description fails" "$d" "no frontmatter description: in marketplace/plugins/himmel-ops/skills/vm/SKILL.md"
else
    bad "no description: fixture" "could not build the fixture"
fi

if d=$(fixture folded); then
    printf -- '---\nname: vm\ndescription: >-\n  folded text\n---\n\nbody\n' >"$d/marketplace/plugins/himmel-ops/skills/vm/SKILL.md"
    expect_fail "folded: a multi-line frontmatter description fails instead of printing its marker" "$d" "frontmatter description: is a multi-line value"
else
    bad "folded: fixture" "could not build the fixture"
fi

if d=$(fixture plainwrap); then
    printf -- '---\nname: vm\ndescription: first line\n  and a second line\n---\n\nbody\n' >"$d/marketplace/plugins/himmel-ops/skills/vm/SKILL.md"
    expect_fail "plain wrap: a description continued on the next line fails" "$d" "frontmatter description: continues on a following line"
else
    bad "plain wrap: fixture" "could not build the fixture"
fi

if d=$(fixture nested); then
    awk '{print} $0 == "<!-- BEGIN GENERATED permissions -->" {print "<!-- BEGIN GENERATED plugins-dormant -->"}' "$d/docs/tooling-catalog.md" >"$d/page.new" && mv "$d/page.new" "$d/docs/tooling-catalog.md"
    expect_fail "nested: a block marker inside another block fails" "$d" "another generated block is nested inside"
else
    bad "nested: fixture" "could not build the fixture"
fi

if d=$(fixture chain); then
    python3 -I -c 'import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
data["hooks"]["Notification"][0]["hooks"][0]["command"] += " " + sys.argv[2]
json.dump(data, open(p, "w", encoding="utf-8"))' "$d/marketplace/plugins/himmel-ops/hooks/hooks.json" "\"\$CLAUDE_PROJECT_DIR/scripts/hooks/second-chained.sh\""
    if bash "$GEN" --root "$d" >/dev/null 2>&1 && grep -q 'scripts/hooks/second-chained.sh' "$d/docs/tooling-catalog.md" && grep -q 'scripts/hooks/telegram-notification.sh' "$d/docs/tooling-catalog.md"; then
        ok "chain: every script of a chained hook command gets a row"
    else
        bad "chain: every script of a chained hook command gets a row"
    fi
else
    bad "chain: fixture" "could not build the fixture"
fi

if d=$(fixture noskill); then
    rm -rf "$d/marketplace/plugins/himmel-ops/skills/vm"
    expect_fail "no skill: a skill deleted from the plugin fails as stale" "$d" "docs/tooling-catalog.md is stale"
else
    bad "no skill: fixture" "could not build the fixture"
fi

if d=$(fixture nohook); then
    python3 -I -c 'import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
data["hooks"]["Notification"] = []
json.dump(data, open(p, "w", encoding="utf-8"))' "$d/marketplace/plugins/himmel-ops/hooks/hooks.json"
    expect_fail "no hook: a hook removed from hooks.json fails as stale" "$d" "docs/tooling-catalog.md is stale"
else
    bad "no hook: fixture" "could not build the fixture"
fi

if d=$(fixture nodeny); then
    python3 -I -c 'import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
data["permissions"]["deny"].pop(0)
json.dump(data, open(p, "w", encoding="utf-8"))' "$d/.claude/settings.json"
    expect_fail "no deny: a deny entry removed from settings.json fails as stale" "$d" "docs/tooling-catalog.md is stale"
else
    bad "no deny: fixture" "could not build the fixture"
fi

if d=$(fixture nokit); then
    python3 -I -c 'import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
del data["profiles"]["code-ui"]
json.dump(data, open(p, "w", encoding="utf-8"))' "$d/scripts/lanes/plugin-profiles.json"
    expect_fail "no kit: a kit profile deleted from the registry fails" "$d" "has no profile code-ui with members"
else
    bad "no kit: fixture" "could not build the fixture"
fi

if d=$(fixture symlink); then
    cp "$ROOT/docs/tooling-catalog.md" "$TMP/outside.md"
    rm -f "$d/docs/tooling-catalog.md"
    ln -s "$TMP/outside.md" "$d/docs/tooling-catalog.md"
    err=$(bash "$GEN" --root "$d" 2>&1 >/dev/null)
    rc=$?
    if [ "$rc" -eq 1 ] && [[ "$err" == *"is a symlink"* ]] && cmp -s "$TMP/outside.md" "$ROOT/docs/tooling-catalog.md"; then
        ok "symlink: write mode refuses a symlinked page and leaves its target alone"
    else
        bad "symlink: write mode refuses a symlinked page and leaves its target alone" "rc=$rc, got: $err"
    fi
else
    bad "symlink: fixture" "could not build the fixture"
fi

if d=$(fixture intro); then
    subst "$d/docs/tooling-catalog.md" "s/^| \`lean-skills\` | .*/| \`lean-skills\` | stale |/"
    cmp -s "$d/docs/tooling-catalog.md" "$ROOT/docs/tooling-catalog.md" && bad "intro: the planted edit did not change the page"
    strip() { awk '/^<!-- BEGIN GENERATED /{skip=1} !skip{print} /^<!-- END GENERATED /{skip=0}' "$1"; }
    if bash "$GEN" --root "$d" >/dev/null 2>&1 && bash "$GEN" --check --root "$d" >/dev/null 2>&1 \
        && [ "$(strip "$d/docs/tooling-catalog.md")" = "$(strip "$ROOT/docs/tooling-catalog.md")" ] \
        && cmp -s "$d/docs/tooling-catalog.md" "$ROOT/docs/tooling-catalog.md"; then
        ok "intro: a write repairs a hand-edited block and leaves the hand-written text byte for byte"
    else
        bad "intro: a write repairs a hand-edited block and leaves the hand-written text byte for byte"
    fi
else
    bad "intro: fixture" "could not build the fixture"
fi

if d=$(fixture mode); then
    subst "$d/docs/tooling-catalog.md" "s/^| \`lean-skills\` | .*/| \`lean-skills\` | stale |/"
    chmod 640 "$d/docs/tooling-catalog.md"
    cmp -s "$d/docs/tooling-catalog.md" "$ROOT/docs/tooling-catalog.md" && bad "mode: the planted edit did not change the page"
    wrote=0
    bash "$GEN" --root "$d" >/dev/null 2>&1 && wrote=1
    leftover=$(find "$d/docs" -name '.tooling-catalog.*' | wc -l)
    kept=$(find "$d/docs/tooling-catalog.md" -perm 640 | wc -l)
    if [ "$wrote" -eq 1 ] && [ "$kept" -eq 1 ] && [ "$leftover" -eq 0 ] \
        && bash "$GEN" --check --root "$d" >/dev/null 2>&1; then
        ok "mode: a write keeps the page's permission bits and leaves no temp file"
    else
        bad "mode: a write keeps the page's permission bits and leaves no temp file" "mode kept $kept, leftover $leftover"
    fi
else
    bad "mode: fixture" "could not build the fixture"
fi

if [ -f "$PAGE" ]; then
    out=$(python3 -I - "$PAGE" "$ROOT" <<'PY'
import os, re, sys
page, root = sys.argv[1], sys.argv[2]
text = open(page, encoding="utf-8").read()
blocks = re.findall(r"<!-- BEGIN GENERATED (\S+) -->\n(.*?)\n<!-- END GENERATED \1 -->", text, re.S)
if len(blocks) < 9:
    print(f"found {len(blocks)} blocks, wanted at least 9")
    sys.exit(1)
bad = []
for bid, body in blocks:
    lines = body.split("\n")
    m = re.match(r"_Generated from (.*) by `scripts/docs/gen-tooling-catalog\.sh`\. Edit ", lines[0])
    if not m:
        bad.append(f"{bid}: first line does not name its sources")
        continue
    for path in re.findall(r"`((?:marketplace|scripts|\.claude)/[^`*]*\.json)`", m.group(1)):
        if not os.path.exists(os.path.join(root, path)):
            bad.append(f"{bid}: names {path}, which does not exist")
    rows = [l for l in lines if l.startswith("|")]
    cols = lambda l: len(re.findall(r"(?<!\\)\|", l)) - 1
    if rows and (len(rows) < 3 or any(cols(r) != cols(rows[0]) for r in rows)):
        bad.append(f"{bid}: table rows do not all have the header's columns")
print("; ".join(bad) if bad else f"{len(blocks)} blocks")
sys.exit(1 if bad else 0)
PY
    )
    rc=$?
    if [ "$rc" -eq 0 ]; then ok "sources: $out each name an existing source and keep their columns"; else bad "sources: every block names its source and keeps its columns" "$out"; fi
else
    bad "sources: every block names its source and keeps its columns" "docs/tooling-catalog.md missing"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
