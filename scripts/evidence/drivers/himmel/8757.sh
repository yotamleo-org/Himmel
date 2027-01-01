#!/usr/bin/env bash
# evidence: When a search collection loses most of its documents, the refresh, every search of it, the session start check and the doctor name it with both numbers until the drop is accepted, and the skill list names a skill after its plugin.
# not-shown: a real qmd with its models; a small stand-in counts the files of a made-up collection
# not-shown: scripts/hooks/qmd-staleness-notice.sh, which passes the session start check's text on; its own test proves it
# verify: fix
# mutate: scripts/luna/qmd-reindex.sh::if (accept == 0 && was >= 20 && now * 2 < was) print "shrunk\t"
# mutate-with: if (accept == 2) print "none"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
. scripts/lib/prim.sh || fail "no prim.sh"
w="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
unset QMD_INDEX_PATH INDEX_PATH QMD_CONFIG_DIR XDG_CONFIG_HOME QMD_REFRESH_STAMP QMD_REINDEX_STATE
export HOME="$w/home" XDG_CACHE_HOME="$w/cache" BUN_INSTALL="$w/no-bun" NOTES="$w/notes" QMD_VOCAB_EXPAND=0
mkdir -p "$HOME" "$w/bin" "$w/cache/qmd" "$NOTES" || fail "no scratch directory"
cat > "$w/bin/qmd" <<'EOF'
#!/bin/sh
case "$1" in
    update) echo "1 collections updated." ;;
    embed) echo "All content hashes already have embeddings." ;;
    status)
        n=$(ls "$NOTES" | wc -l | tr -d ' ')
        printf 'Documents\n  Total:    %s files indexed\n  Vectors:  %s embedded\n  Updated:  1h ago\n\n' "$n" "$n"
        printf 'Collections\n  notes (qmd://notes/)\n    Files:    %s (updated 1h ago)\n' "$n" ;;
    search) echo "No results found." ;;
esac
EOF
chmod +x "$w/bin/qmd"
export PATH="$w/bin:$PATH"

fill() {
    rm -rf "$NOTES"
    mkdir -p "$NOTES" || fail "no made-up collection"
    i=0
    while [ "$i" -lt "$1" ]; do : > "$NOTES/$i.md"; i=$((i + 1)); done
}
refresh() { bash scripts/luna/qmd-reindex.sh --qmd-bin "$w/bin/qmd" "$@" > "$w/out" 2>&1 || fail "the refresh ended with an error"; }
named() { grep -F '"notes" had 60 documents and 4 at the last count' "$w/out" || fail "$1 does not name the collection"; }
silent() { ! grep -F 'at the last count' "$w/out" || fail "$1 still names the collection"; }
search() { bash scripts/lib/qmd-bounded.sh search -c notes "cache" > "$w/out" 2>&1; }

echo "1. the collection has 60 documents, then it is emptied to 4"
fill 60
refresh
silent "the refresh of a normal collection"
fill 4
refresh
named "the refresh"

echo "2. a search of it"
search
named "the search"

echo "3. the session start check"
rc=0
bash scripts/luna/qmd-staleness.sh --quiet --qmd-bin "$w/bin/qmd" > "$w/out" 2>&1 || rc=$?
named "the session start check"
[ "$rc" -eq 9 ] || fail "the session start check ended with $rc, not 9"

echo "4. the doctor"
bash scripts/himmel-doctor.sh --only C83 --no-color > "$w/out" 2>&1
named "the doctor"

echo "5. the drop is accepted"
refresh --accept-sizes
refresh
silent "the refresh"
search
silent "the search"
echo "   nothing names it any more"

echo "6. two plugins of one marketplace, each with a skill named review"
p="$HOME/.claude/plugins"
one="$p/cache/market/one"
two="$p/cache/market/two"
mkdir -p "$one/skills/review" "$two/skills/review" || fail "no made-up plugins"
echo "one" > "$one/skills/review/SKILL.md"
echo "two" > "$two/skills/review/SKILL.md"
printf '{"plugins":{"one@market":[{"installPath":"%s"}],"two@market":[{"installPath":"%s"}]}}\n' "$one" "$two" > "$p/installed_plugins.json"
builder="$PWD/scripts/skill-index/build-skill-index.sh"
( cd "$w" && bash "$builder" --out "$w/list" ) > /dev/null || fail "the skill list was not built"
grep -h '^name: ' "$w/list/"*.md
[ "$(grep -h '^name: ' "$w/list/"*.md | tr '\n' ' ')" = "name: one:review name: two:review " ] || fail "the skills are not named after their plugins"

echo "EVIDENCE-CLAIM holds"
