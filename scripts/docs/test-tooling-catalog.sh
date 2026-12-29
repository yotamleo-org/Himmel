#!/usr/bin/env bash
# selector: tree-scan
# Suite for the generated plugin blocks of docs/tooling-catalog.md and their generator gen-tooling-catalog.sh.
# Usage: bash scripts/docs/test-tooling-catalog.sh; exit 0 = every case passed, 1 = at least one failed.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
GEN="$HERE/gen-tooling-catalog.sh"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
subst() { local f="$1"; shift; sed "$@" "$f" >"$f.new" && mv "$f.new" "$f"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

SCRIPT_LIST=$(sed -n '/^SCRIPTS = \[/,/^\]/p' "$GEN" | grep -o '"scripts/[^"]*"' | tr -d '"')

named_script_paths() {
    grep -oE '(^|[^[:alnum:]_./}$-]|\.\./)(\./)?scripts/[A-Za-z0-9_./-]+' | sed -E 's/^\.\.\///; s/^[^s.]//; s/^\.\///'
}

mkfix() {
    local d="$TMP/$1" files
    mkdir -p "$d/docs" "$d/marketplace/.claude-plugin" "$d/scripts/lanes" "$d/.claude" || return 1
    cp "$ROOT/docs/tooling-catalog.md" "$d/docs/" || return 1
    cp "$ROOT/marketplace/.claude-plugin/marketplace.json" "$d/marketplace/.claude-plugin/" || return 1
    cp "$ROOT/scripts/lanes/plugin-profiles.json" "$d/scripts/lanes/" || return 1
    cp "$ROOT/scripts/plugin-upstreams.json" "$d/scripts/" || return 1
    cp "$ROOT/.claude/settings.json" "$d/.claude/" || return 1
    files=$(cd "$ROOT" && find marketplace/plugins \( -path '*/.claude-plugin/plugin.json' -o -path '*/skills/*/SKILL.md' -o -path '*/commands/*.md' -o -name hooks.json \) -type f; echo "$SCRIPT_LIST"; echo scripts/handover/chief-kit/platform-dropped.re)
    (cd "$ROOT" && printf '%s\n' "$files" | tar cf - -T -) | (cd "$d" && tar xf -) || return 1
    local p
    while IFS= read -r p; do
        p="${p%%[.,]}"
        [ -e "$ROOT/$p" ] && [ ! -e "$d/$p" ] || continue
        if [ -d "$ROOT/$p" ]; then mkdir -p "$d/$p"; else mkdir -p "$(dirname "$d/$p")" && : >"$d/$p"; fi
    done < <(named_script_paths <"$ROOT/docs/tooling-catalog.md")
    echo "$d"
}

FIXROOT=$(mkfix seed) || { echo "FAIL could not copy the seed fixture"; exit 1; }
bash "$GEN" --root "$FIXROOT" >/dev/null 2>&1 || { echo "FAIL could not regenerate the seed fixture"; exit 1; }
SEEDPAGE="$FIXROOT/docs/tooling-catalog.md"

fixture() {
    cp -a "$FIXROOT" "$TMP/$1" && echo "$TMP/$1"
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

err=$(bash "$GEN" --check --root "$FIXROOT" 2>&1 >/dev/null)
rc=$?
if [ "$rc" -eq 0 ]; then ok "fresh: a regenerated page equals the generated blocks"; else bad "fresh: a regenerated page equals the generated blocks" "rc=$rc: $err"; fi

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

if d=$(fixture ownraise); then
    python3 -I -c 'import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
data["version"] = "999.0.0"
json.dump(data, open(p, "w", encoding="utf-8"))' "$d/marketplace/plugins/lean-skills/.claude-plugin/plugin.json"
    if err=$(bash "$GEN" --check --root "$d" 2>&1 >/dev/null); then
        ok "own raise: a raised number of an own plugin leaves the page current"
    else
        bad "own raise: a raised number of an own plugin leaves the page current" "$err"
    fi
else
    bad "own raise: fixture" "could not build the fixture"
fi

if d=$(fixture pin); then
    python3 -I -c 'import json, sys
p = sys.argv[1]
data = json.load(open(p, encoding="utf-8"))
src = next(x["source"] for x in data["plugins"] if isinstance(x["source"], dict) and x["source"].get("sha"))
src["sha"] = "0" * 40
json.dump(data, open(p, "w", encoding="utf-8"))' "$d/marketplace/.claude-plugin/marketplace.json"
    expect_fail "pin: a new pin of a foreign plugin fails as stale" "$d" "docs/tooling-catalog.md is stale"
else
    bad "pin: fixture" "could not build the fixture"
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

if d=$(fixture nodropped); then
    rm -f "$d/scripts/handover/chief-kit/platform-dropped.re"
    expect_fail "no pattern file: a deleted platform-dropped.re fails, naming it" "$d" "missing source scripts/handover/chief-kit/platform-dropped.re"
else
    bad "no pattern file: fixture" "could not build the fixture"
fi

if d=$(fixture emptydropped); then
    printf '# comment only\n' >"$d/scripts/handover/chief-kit/platform-dropped.re"
    expect_fail "empty pattern file: a comment-only platform-dropped.re fails, naming it" "$d" "platform-dropped.re holds no pattern"
else
    bad "empty pattern file: fixture" "could not build the fixture"
fi

if d=$(fixture nomarker); then
    grep -v 'GENERATED plugins-dormant' "$SEEDPAGE" >"$d/docs/tooling-catalog.md"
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

block_ids=$(grep -o '^<!-- BEGIN GENERATED [a-z-]* -->' "$SEEDPAGE" | awk '{print $4}')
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

if d=$(fixture hand-gone); then
    rm -f "$d/scripts/lib/qmd-bin.sh"
    expect_fail "existence: a script named only in hand-written text is gone" "$d" "docs/tooling-catalog.md names scripts/lib/qmd-bin.sh, which does not exist"
    : >"$d/scripts/lib/qmd-bin.sh"
    if bash "$GEN" --check --root "$d" >/dev/null 2>&1; then
        ok "existence: restoring the named script clears the failure"
    else
        bad "existence: restoring the named script clears the failure"
    fi
else
    bad "existence: fixture" "could not build the fixture"
fi

if d=$(fixture rel-link); then
    printf '\nSee [x](../scripts/ghost-relative.sh).\n' >>"$d/docs/tooling-catalog.md"
    expect_fail "existence: a relative ../scripts link to a missing script fails" "$d" "names scripts/ghost-relative.sh, which does not exist"
else
    bad "rel-link: fixture" "could not build the fixture"
fi

# shellcheck disable=SC2016
got=$(printf 'See [x](../scripts/lib/rel-only.sh) and `scripts/a/b.sh`, ./scripts/c.sh ok\n' | named_script_paths | tr '\n' ' ')
if [ "$got" = "scripts/lib/rel-only.sh scripts/a/b.sh scripts/c.sh " ]; then
    ok "fixture: a ../scripts relative link is extracted as a path to stub"
else
    bad "fixture: a ../scripts relative link is extracted as a path to stub" "got: $got"
fi

if d=$(fixture qprose); then
    if printf '\nIs it scripts/ghost-prose.sh? Or (scripts/ghost-prose2.sh?) too.\n' >>"$d/docs/tooling-catalog.md"; then
        expect_fail "existence: a missing script followed by a prose ? still fails" "$d" "names scripts/ghost-prose.sh, which does not exist"
        expect_fail "existence: a missing script followed by ?) still fails" "$d" "names scripts/ghost-prose2.sh, which does not exist"
    else
        bad "qprose: fixture" "could not append to the fixture page"
    fi
else
    bad "qprose: fixture" "could not build the fixture"
fi

if d=$(fixture qglob); then
    if ! printf '\nGlob form scripts/test-?.sh and scripts/test-??.sh is not a path.\n' >>"$d/docs/tooling-catalog.md"; then
        bad "qglob: fixture" "could not append to the fixture page"
    elif bash "$GEN" --check --root "$d" >/dev/null 2>&1; then
        ok "existence: a ? glob is not read as a missing path"
    else
        bad "existence: a ? glob is not read as a missing path"
    fi
else
    bad "qglob: fixture" "could not build the fixture"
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
    : >"$d/scripts/hooks/second-chained.sh"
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
    cp "$SEEDPAGE" "$TMP/outside.md"
    rm -f "$d/docs/tooling-catalog.md"
    ln -s "$TMP/outside.md" "$d/docs/tooling-catalog.md"
    err=$(bash "$GEN" --root "$d" 2>&1 >/dev/null)
    rc=$?
    if [ "$rc" -eq 1 ] && [[ "$err" == *"is a symlink"* ]] && cmp -s "$TMP/outside.md" "$SEEDPAGE"; then
        ok "symlink: write mode refuses a symlinked page and leaves its target alone"
    else
        bad "symlink: write mode refuses a symlinked page and leaves its target alone" "rc=$rc, got: $err"
    fi
else
    bad "symlink: fixture" "could not build the fixture"
fi

if d=$(fixture intro); then
    subst "$d/docs/tooling-catalog.md" "s/^| \`lean-skills\` | .*/| \`lean-skills\` | stale |/"
    cmp -s "$d/docs/tooling-catalog.md" "$SEEDPAGE" && bad "intro: the planted edit did not change the page"
    strip() { awk '/^<!-- BEGIN GENERATED /{skip=1} !skip{print} /^<!-- END GENERATED /{skip=0}' "$1"; }
    if bash "$GEN" --root "$d" >/dev/null 2>&1 && bash "$GEN" --check --root "$d" >/dev/null 2>&1 \
        && [ "$(strip "$d/docs/tooling-catalog.md")" = "$(strip "$SEEDPAGE")" ] \
        && cmp -s "$d/docs/tooling-catalog.md" "$SEEDPAGE"; then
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
    cmp -s "$d/docs/tooling-catalog.md" "$SEEDPAGE" && bad "mode: the planted edit did not change the page"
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

sources_check() { python3 -I - "$@" <<'PY'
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
}

if [ -f "$SEEDPAGE" ]; then
    out=$(sources_check "$SEEDPAGE" "$ROOT")
    rc=$?
    if [ "$rc" -eq 0 ]; then ok "sources: $out each name an existing source and keep their columns"; else bad "sources: every block names its source and keeps its columns" "$out"; fi
else
    bad "sources: every block names its source and keeps its columns" "docs/tooling-catalog.md missing"
fi

hook=$(awk '/- id: tooling-catalog-drift/{f=1;next} f&&/^      - id:/{f=0} f' "$ROOT/.pre-commit-config.yaml")
WRAPPER="$ROOT/scripts/hooks/check-tooling-catalog-drift.sh"
if [[ "$hook" == *"entry: bash scripts/hooks/check-tooling-catalog-drift.sh"* && "$hook" == *"pass_filenames: false"* \
    && "$hook" == *"always_run: true"* && "$hook" == *"stages: [pre-commit]"* ]]; then
    ok "hook: .pre-commit-config.yaml runs the catalog drift wrapper at pre-commit on every commit"
else
    bad "hook: .pre-commit-config.yaml runs the catalog drift wrapper at pre-commit on every commit" "tooling-catalog-drift entry missing or wrong"
fi

wrapper_ran() {
    local mutate="$2" arg="$3" d="$TMP/wrap-$1" out
    mkdir -p "$d/scripts/docs" "$d/scripts/never" "$d/scripts/lanes" "$d/marketplace" "$d/docs" || return 2
    printf 'SCRIPTS = [\n"scripts/old.sh",\n]\necho GEN-RAN\n' >"$d/scripts/docs/gen-tooling-catalog.sh"
    git -C "$d" init -q && git -C "$d" config user.email t@t && git -C "$d" config user.name t || return 2
    : >"$d/scripts/never/x.txt" && : >"$d/docs/other.md" && : >"$d/scripts/old.sh" && : >"$d/scripts/lanes/plugin-profiles.json" && : >"$d/marketplace/m.json"
    git -C "$d" add -A && git -C "$d" commit -qm base || return 2
    case "$mutate" in
        delete) git -C "$d" rm -q "$arg" ;;
        rename) git -C "$d" mv "$arg" scripts/never/renamed.txt ;;
        *) echo x >>"$d/$arg" && git -C "$d" add "$arg" ;;
    esac || return 2
    out=$(cd "$d" && bash "$WRAPPER") || return 3
    [[ "$out" == *GEN-RAN* ]]
}
for row in "delete scripts/old.sh" "rename scripts/old.sh" "edit scripts/old.sh" "edit scripts/lanes/plugin-profiles.json" "edit marketplace/m.json"; do
    read -r kind path <<<"$row"
    if wrapper_ran "in-$kind-${path//\//_}" "$kind" "$path"; then
        ok "hook: a staged $kind of $path runs the check"
    else
        bad "hook: a staged $kind of $path runs the check"
    fi
done
for row in "edit scripts/never/x.txt" "edit docs/other.md" "delete scripts/never/x.txt"; do
    read -r kind path <<<"$row"
    wrapper_ran "out-$kind-${path//\//_}" "$kind" "$path"
    rc=$?
    if [ "$rc" -eq 1 ]; then
        ok "hook: a staged $kind of $path skips the check"
    else
        bad "hook: a staged $kind of $path skips the check" "wrapper_ran rc=$rc, wanted 1 (ran clean, check skipped)"
    fi
done

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
