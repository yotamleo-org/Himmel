#!/usr/bin/env bash
# Promise: a clip gets finds from the vault's knowledge pages without any outside search, and a private, medical or archived page is never named.
set -u -o pipefail

PLUGIN="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/related-notes.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
pass=0
fail=0
assert() {
    if [ "$2" = "$3" ]; then
        echo "  PASS  $1"
        pass=$((pass + 1))
    else
        printf '  FAIL  %s\n    expected: %s\n    actual:   %s\n' "$1" "$2" "$3"
        fail=$((fail + 1))
    fi
}

TOOLS="$TMP/himmel/marketplace/plugins/obsidian-triage/tools"
mkdir -p "$TOOLS" "$TMP/himmel/scripts/lib"
cp "$PLUGIN/tools/related-notes.py" "$TOOLS/"
cat > "$TMP/himmel/scripts/lib/qmd-bounded.sh" <<'STUB'
touch "$STUB_DIR/search-called"
printf '[]\n'
STUB
export STUB_DIR="$TMP"
cat > "$TMP/watched.py" <<'PYEOF'
import runpy
import sys

def watch(event, args):
    if event.split(".")[0] in ("subprocess", "socket", "os") and event.split(".")[1] in (
            "Popen", "connect", "getaddrinfo", "system", "exec", "posix_spawn", "fork", "forkpty"):
        sys.exit(f"OUTSIDE: {event}")
    if event == "open" and "READ-ME-NOT" in str(args[0]):
        sys.exit(f"OPENED: {args[0]}")

sys.addaudithook(watch)
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
PYEOF

VAULT="$TMP/a vault"
CLIP="Clippings/my clip.md"
# page <path> <frontmatter line> <text>
page() {
    mkdir -p "$VAULT/$(dirname "$1")"
    printf -- '---\ntitle: a page\n%s\n---\n%s\n' "$2" "$3" > "$VAULT/$1"
}
BEST="Context engineering for agents: agent memory, context engineering, agent memory"
mkdir -p "$VAULT/Clippings"
cat > "$VAULT/$CLIP" <<'CLIPEOF'
---
title: "Context engineering: $(touch pwned) for agents"
tags:
  - agent-memory
  - 2031112857430196630
source: https://example.com/secret-path
---
The zettelkasten method.

## Related Notes
- [[ornithology]]
CLIPEOF
names() { python3 "$TMP/watched.py" "$TOOLS/related-notes.py" "$VAULT" "$CLIP" 2>&1 | sed 's/\]\].*/]]/'; }

assert "a vault without knowledge pages" "SEARCH-UNAVAILABLE: no knowledge pages in 20-Areas, 30-Resources or 60-Maps" "$(names)"
page "30-Resources/2026.md" "tags: []" "https://example.com/1"
assert "the only page holds no word" "NONE" "$(names)"
page "60-Maps/Gardening.md" "tags: [garden]" "Tomatoes and soil."
assert "no page shares a word" "NONE" "$(names)"

page "30-Resources/Concepts/Context Engineering.md" "tags: [agent-memory]" "How to fill the window."
page "30-Resources/Zettelkasten.md" "tags: []" "A box of cards."
page "20-Areas/Ada Example.md" "tags: [person]" "Writes about agents."
page "60-Maps/Ornithology.md" "tags: []" "Ornithology: birds."
page "Clippings/_evidence/other.md" "tags: [agent-memory]" "$BEST"
page "sessions/2026/READ-ME-NOT.md" "tags: [agent-memory]" "$BEST"
page "handovers/READ-ME-NOT.md" "tags: [agent-memory]" "$BEST"
page "40-Archive/READ-ME-NOT.md" "tags: [agent-memory]" "$BEST"
page "30-Resources/Archive/READ-ME-NOT.md" "tags: [agent-memory]" "$BEST"
page "30-Resources/Private/READ-ME-NOT.md" "tags: [agent-memory]" "$BEST"
page "30-Resources/Health/READ-ME-NOT.md" "tags: [agent-memory]" "$BEST"
page "30-Resources/Tech/himmel READ-ME-NOT.md" "tags: [agent-memory]" "$BEST"
page "20-Areas/Life/READ-ME-NOT.md" "tags: [agent-memory]" "$BEST"
page "30-Resources/Marked/READ-ME-NOT.md" "tags: [agent-memory]" "$BEST"
touch "$VAULT/30-Resources/Marked/.salus"
page "30-Resources/Tech/Agents one.md" "private: true" "$BEST"
page "30-Resources/Tech/Agents two.md" "tags: [agent-memory, health]" "$BEST"
page "30-Resources/Tech/Agents three.md" "sensitivity: high" "$BEST"
page "30-Resources/Tech/Agents five.md" "tags: [archived]" "$BEST"
page "30-Resources/Tech/Agents six.md" "tags: [life/mental-health]" "$BEST"
page "outside/Agents four.md" "tags: [agent-memory]" "$BEST"
ln -s "$VAULT/outside/Agents four.md" "$VAULT/30-Resources/Tech/Agents four.md"
before="$(cd "$VAULT" && find . -type f -exec cksum {} + | sort)"
assert "knowledge, map and person pages, best first; nothing private, medical, archived, internal or linked from outside" \
    "[[30-Resources/Concepts/Context Engineering]]
[[20-Areas/Ada Example]]
[[30-Resources/Zettelkasten]]" "$(names)"
assert "no search program was started" no "$([ -e "$TMP/search-called" ] && echo yes || echo no)"
assert "the vault is unchanged" "$before" "$(cd "$VAULT" && find . -type f -exec cksum {} + | sort)"
assert "a find carries the start of its page" "[[30-Resources/Zettelkasten]] A box of cards." \
    "$(python3 "$TOOLS/related-notes.py" "$VAULT" "$CLIP" | grep Zettelkasten)"

sed 's/^source:/harvest_flag: injection-suspect\
&/' "$VAULT/$CLIP" > "$VAULT/Clippings/flagged.md"
assert "of a flagged clip only title and tags are used" "[[30-Resources/Concepts/Context Engineering]]
[[20-Areas/Ada Example]]" "$(CLIP="Clippings/flagged.md" names)"

sed 's/^title:.*/title: Lessons from ornithology/' "$VAULT/Clippings/flagged.md" > "$VAULT/Clippings/from.md"
assert "a title with the word from is used" "[[60-Maps/Ornithology]]" "$(CLIP="Clippings/from.md" names | grep Ornithology)"
for mark in .salus .salus-profile; do
    touch "$VAULT/$mark"
    assert "nothing is read in a vault marked $mark" "SEARCH-UNAVAILABLE: no knowledge pages in 20-Areas, 30-Resources or 60-Maps" "$(names)"
    rm "$VAULT/$mark"
done

for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do page "30-Resources/Tech/Agents and $i.md" "private: false" "Agents."; done
assert "at most 14 finds" 14 "$(names | grep -c '^\[\[')"

python3 "$TOOLS/related-notes.py" "$VAULT" "Clippings/none.md" > /dev/null 2>&1
assert "a missing clip is a wrong call" 2 "$?"
cp "$VAULT/$CLIP" "$TMP/outside.md"
ln -s "$TMP/outside.md" "$VAULT/Clippings/link.md"
for clip in "Clippings/link.md" "../outside.md" "$TMP/outside.md"; do
    python3 "$TOOLS/related-notes.py" "$VAULT" "$clip" > /dev/null 2>&1
    assert "a clip outside the vault is refused: ${clip##*/}" 2 "$?"
done

PHASE4="$(awk '/^\*\*Phase 4 /{p=1} /^\*\*Phase 5 /{p=0} p' "$PLUGIN/references/triage-clips/phases-1-5-annotate.md")"
case "$PHASE4" in *'python3 "<plugin>/tools/related-notes.py" "<vault>" "<clip>"'*) r=yes ;; *) r=no ;; esac
assert "Phase 4 runs the tool" yes "$r"

echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
