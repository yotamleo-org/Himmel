#!/usr/bin/env bash
# scripts/codex/test-codex-profiles.sh - fixture suite for codex-profiles.sh.
# A fixture HOME, CODEX_HOME and T3 home, a stub `codex` on PATH that records its arguments, and a
# stub Antigravity resolver. Nothing here touches the real ~/.codex, the real T3 settings or the network.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
GEN="$HERE/codex-profiles.sh"
REPO="$(cd "$HERE/../.." && pwd -P)"
T="$(mktemp -d "${TMPDIR:-/tmp}/cxp.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
expect_ok()   { local n="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$n"; else bad "$n"; fi; }
expect_fail() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then bad "$n"; else ok "$n"; fi; }
expect_eq()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got: $2 want: $3)"; fi; }
exists() { if [ -e "$1" ]; then echo yes; else echo no; fi; }

python3 -I -c 'import tomllib' >/dev/null 2>&1 || { echo "SKIP: python3 with tomllib (Python 3.11 or newer) is not available"; exit 0; }
export HOME="$T/home"
export CODEX_HOME="$HOME/.codex"
mkdir -p "$HOME/.himmel" "$CODEX_HOME" "$T/bin"
unset CODEX_EXTERNAL_WRITES_OK T3_THREAD_TOOLS_OK T3CODE_UNWATCH_OK AGY_STUB_RC STUB_ADD_FAIL STUB_BUDGET_OMIT STUB_DROP_SKILL STUB_PI_RC STUB_LIST_FAIL 2>/dev/null || true

SRC="$T/src"
mkskill() { mkdir -p "$1"; printf -- '---\nname: %s\ndescription: a skill\n---\nbody\n' "$(basename "$1")" > "$1/SKILL.md"; }
mkskill "$SRC/p1/skills/alpha"
printf 'see .claude/skills/x and ~/.claude/y\n' >> "$SRC/p1/skills/alpha/SKILL.md"
mkskill "$SRC/p1/skills/beta"
mkdir -p "$SRC/p1/skills/beta/references" "$SRC/p1/skills/beta/scripts"
printf 'ref\n' > "$SRC/p1/skills/beta/references/r.md"
printf '#!/bin/sh\nexit 0\n' > "$SRC/p1/skills/beta/scripts/run.sh"; chmod +x "$SRC/p1/skills/beta/scripts/run.sh"
mkskill "$SRC/p1/skills/gemini-prompting"
mkskill "$SRC/p1/skills/higgsfield-generate"
mkdir -p "$SRC/p1/skills/taste-skill/references" "$SRC/p1/skills/taste-skill/scripts"
cat > "$SRC/p1/skills/taste-skill/SKILL.md" <<'MD'
---
name: design-taste-frontend
description: >-
  a skill with a Claude Stop hook
hooks:
  Stop:
    - hooks:
        - type: command
          command: 'for f in ${CLAUDE_SKILL_DIR:+"$CLAUDE_SKILL_DIR/scripts/gate.mjs"} ${CLAUDE_PLUGIN_ROOT:+"$CLAUDE_PLUGIN_ROOT/scripts/gate.mjs"}; do :; done'
          timeout: 600
---

# taste
Run `$CLAUDE_PLUGIN_ROOT/skills/taste-skill/scripts/gate.mjs` or `${CLAUDE_PLUGIN_ROOT}/scripts/gate.mjs`.
MD
# shellcheck disable=SC2016 # fixture text: the $ is literal
printf 'gate (CLAUDE_PLUGIN_ROOT=...) at $CLAUDE_PROJECT_DIR/.claude/skills/x and ~/.claude/skills/x\n' > "$SRC/p1/skills/taste-skill/references/gate.md"
printf 'console.log(1)\n' > "$SRC/p1/skills/taste-skill/scripts/gate.mjs"
mkskill "$SRC/p1/skills/diagram-design"
mkdir -p "$SRC/p1/skills/diagram-design/references" "$SRC/p1/skills/diagram-design/assets"
# shellcheck disable=SC2016 # fixture text: the backticks are literal
printf '1. `~/.claude/skills/<skill-name>/` (user install)\n2. `.claude/skills/<skill-name>/` (project install)\n' > "$SRC/p1/skills/diagram-design/references/onboarding.md"
printf '<text>~/.claude/ (global)</text>\n' > "$SRC/p1/skills/diagram-design/assets/ex.html"
mkskill "$SRC/p2/skills/linky"
ln -s /etc/hostname "$SRC/p2/skills/linky/leak"
mkskill "$SRC/p3/skills/alpha"

tsv() { local f="$1" d n; shift; : > "$f"; while [ $# -gt 0 ]; do d="$1"; n="$2"; shift 2; printf '%s\t%s\n' "$d" "$n" >> "$f"; done; }
mkdir -p "$T/agy"
S1="$SRC/p1/skills"
tsv "$T/agy/design.tsv" "$S1" alpha "$S1" beta "$S1" gemini-prompting
tsv "$T/agy/creative.tsv" "$S1" alpha "$S1" taste-skill "$S1" diagram-design "$S1" gemini-prompting "$S1" higgsfield-generate
tsv "$T/agy/linky.tsv" "$SRC/p2/skills" linky
tsv "$T/agy/dup.tsv" "$S1" alpha "$SRC/p3/skills" alpha
tsv "$T/agy/evilname.tsv" "$S1" ../alpha
export AGY_STUB_DIR="$T/agy"
cat > "$T/agy-stub.sh" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = --resolve ] && [ "${2:-}" = --profile ] || exit 2
[ -f "${AGY_STUB_DIR:?}/$3.tsv" ] || exit 2
if [ -n "${AGY_STUB_RC:-}" ]; then echo "stub refusal" >&2; exit "$AGY_STUB_RC"; fi
cat "$AGY_STUB_DIR/$3.tsv"
STUB
chmod +x "$T/agy-stub.sh"

write_registry() {
    jq -n '
      def prof($from; $drop; $plugins): {fromAgy: $from, dropSkills: $drop,
        localSkills: [{path: "scripts/codex/profile-skills/skills", include: ["gpt-prompting"]}],
        mcpServers: {context7: {type: "http", url: "https://example.invalid/mcp"}, shadcn: {command: "npx", args: ["-y", "shadcn@1", "mcp"]}},
        optionalMcpServers: {playwright: {command: "stub-cmd", args: ["a"]}, ghost: {command: "definitely-missing-cmd-xyz"}},
        enablePlugins: $plugins};
      {rewriteSkills: ["taste-skill", "diagram-design"],
       profiles: {design: prof("design"; ["gemini-prompting"]; []),
                  creative: prof("creative"; ["gemini-prompting", "higgsfield-generate"]; ["app-1@openai-curated-remote"])}}' > "$T/registry.json"
}
write_registry
printf '#!/bin/sh\nexit 0\n' > "$T/bin/stub-cmd"; chmod +x "$T/bin/stub-cmd"

cat > "$T/bin/codex" <<'STUB'
#!/usr/bin/env bash
S="${CODEX_STUB_STATE:?}"
printf '%s\n' "$*" >> "$S/calls.log"
cfg="${CODEX_HOME:?}/config.toml"
root_of() { awk -F'\t' -v n="$1" '$1 == n { print $2 }' "$S/marketplaces.txt" 2>/dev/null; }
if [ "${STUB_LIST_FAIL:-}" = 1 ] && [ "${1:-}" = plugin ] && { [ "${2:-}" = list ] || [ "${3:-}" = list ]; }; then
    echo "stub: list failed" >&2
    exit 1
elif [ "${1:-}" = plugin ] && [ "${2:-}" = marketplace ] && [ "${3:-}" = list ]; then
    echo "MARKETPLACE  ROOT"
    [ ! -f "$S/marketplaces.txt" ] || awk -F'\t' '{ printf "%s  %s\n", $1, $2 }' "$S/marketplaces.txt"
    exit 0
elif [ "${1:-}" = plugin ] && [ "${2:-}" = marketplace ] && [ "${3:-}" = add ]; then
    n="$(jq -r .name "$4/.claude-plugin/marketplace.json")" || exit 1
    printf '%s\t%s\n' "$n" "$4" >> "$S/marketplaces.txt"
    exit 0
elif [ "${1:-}" = plugin ] && [ "${2:-}" = list ]; then
    echo "PLUGIN  STATUS  VERSION  PATH"
    [ ! -f "$S/plugins.txt" ] || awk -F'\t' '{ printf "%s  %s  %s  /fake/%s\n", $1, $2, $3, $3 }' "$S/plugins.txt"
    exit 0
elif [ "${1:-}" = plugin ] && [ "${2:-}" = add ]; then
    sel="$3"; name="${sel%@*}"; mkt="${sel#*@}"; root="$(root_of "$mkt")"
    [ -n "$root" ] || { echo "no marketplace $mkt" >&2; exit 1; }
    [ "${STUB_ADD_FAIL:-}" != 1 ] || exit 1
    ver="$(jq -r .version "$root/plugins/$name/.claude-plugin/plugin.json")" || exit 1
    touch "$S/plugins.txt"
    grep -vF "$sel" "$S/plugins.txt" > "$S/plugins.new"; mv "$S/plugins.new" "$S/plugins.txt"
    printf '%s\tinstalled, enabled\t%s\n' "$sel" "$ver" >> "$S/plugins.txt"
    grep -qF "[plugins.\"$sel\"]" "$cfg" 2>/dev/null || printf '\n[plugins."%s"]\nenabled = true\n' "$sel" >> "$cfg"
    exit 0
elif [ "${1:-}" = plugin ] && [ "${2:-}" = remove ]; then
    touch "$S/plugins.txt"
    grep -vF "$3" "$S/plugins.txt" > "$S/plugins.new"; mv "$S/plugins.new" "$S/plugins.txt"
    awk -v h="[plugins.\"$3\"]" '$0 == h { skip = 1; next } /^\[/ { skip = 0 } !skip { print }' "$cfg" > "$cfg.new"; mv "$cfg.new" "$cfg"
    exit 0
elif [ "${1:-}" = debug ] && [ "${2:-}" = prompt-input ]; then
    shift 2; ids=""
    while [ $# -gt 0 ]; do
        case "$1" in
            -c) k="${2%%=*}"; v="${2#*=}"
                case "$k" in plugins.*.enabled) if [ "$v" = true ]; then id="${k#plugins.}"; ids="$ids ${id%.enabled}"; fi ;; esac
                shift 2 ;;
            *) shift ;;
        esac
    done
    text="### Available skills"
    for id in $ids; do
        name="${id%@*}"; mkt="${id#*@}"; root="$(root_of "$mkt")"
        for d in "$root/plugins/$name/skills"/*/; do
            [ -f "${d}SKILL.md" ] || continue
            n="$(basename "$d")"; [ "$n" != "${STUB_DROP_SKILL:-}" ] || continue
            text="$text"$'\n'"- $n: a skill (file: ${d}SKILL.md)"
        done
    done
    while IFS= read -r n; do
        [ -n "$n" ] && text="$text"$'\n'"- $n: a skill (file: /cache/himmel/himmel-ops/1/skills/$n/SKILL.md)"
    done < "$S/base-skills.txt"
    [ "${STUB_BUDGET_OMIT:-}" != 1 ] || text="$text"$'\n'"Host skills (2) omitted: the skills context budget was exceeded"
    jq -n --arg t "$text" '[{type: "message", role: "developer", content: [{type: "input_text", text: $t}]}]'
    exit "${STUB_PI_RC:-0}"
fi
exit 0
STUB
chmod +x "$T/bin/codex"

export T3_CP_REGISTRY="$T/registry.json"
export T3_CP_AGY_PROFILES="$T/agy-stub.sh"
export PATH="$T/bin:$PATH"
N=0
fresh() {
    N=$((N+1))
    export HIMMEL_CODEX_PROFILE_ROOT="$T/root-$N" CODEX_STUB_STATE="$T/stub-$N" T3CODE_HOME="$T/t3-$N"
    mkdir -p "$CODEX_STUB_STATE"
    rm -rf "$CODEX_HOME"; mkdir -p "$CODEX_HOME"; : > "$CODEX_HOME/config.toml"
    rm -f "$HOME/.himmel/config.json"
    ls "$REPO/marketplace/plugins/himmel-ops/skills" > "$CODEX_STUB_STATE/base-skills.txt"
}
calls_of() { grep -cF -- "$1" "$CODEX_STUB_STATE/calls.log" 2>/dev/null || true; }
skills_of() {
    local d
    for d in "$HIMMEL_CODEX_PROFILE_ROOT/plugins/himmel-$1/skills"/*/; do [ -d "$d" ] && basename "$d"; done | LC_ALL=C sort | tr '\n' ' '
}
SEL_D='himmel-design@himmel-codex-profiles'
SEL_C='himmel-creative@himmel-codex-profiles'
section_of() { awk -v h="[plugins.\"$2\"]" '$0 == h { f = 1; next } /^\[/ { f = 0 } f' "$1"; }

fresh
expect_eq "L1 --list prints the registry profiles and nothing else" "$(bash "$GEN" --list 2>&1)" "$(printf 'design\ncreative')"
jq '.profiles.relay = .profiles.design' "$T/registry.json" > "$T/registry-relay.json"
env T3_CP_REGISTRY="$T/registry-relay.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
expect_eq "L2 a profile named relay is refused" "$rc" 2

out="$(bash "$GEN" --dry-run --profile creative 2>&1)"; rc=$?
expect_eq "D1 dry-run exits 0" "$rc" 0
expect_ok "D1 dry-run names the plugin" grep -q "$SEL_C" <<<"$out"
expect_ok "D1 dry-run names the launch arguments" grep -qF "plugins.\"$SEL_C\".enabled=true" <<<"$out"
expect_ok "D1 dry-run lists the local skill" grep -q 'gpt-prompting' <<<"$out"
expect_eq "D1 dry-run wrote no profile root" "$(exists "$HIMMEL_CODEX_PROFILE_ROOT")" no
expect_eq "D1 dry-run ran no codex command" "$(exists "$CODEX_STUB_STATE/calls.log")" no
expect_eq "D1 default mode is dry-run" "$(bash "$GEN" --profile creative 2>&1)" "$out"

fresh
bash "$GEN" --apply --profile design >"$T/apply1.out" 2>"$T/apply1.err"; rc=$?
expect_eq "A1 apply exits 0" "$rc" 0
expect_eq "A1 design skill set = the Antigravity set minus gemini-prompting plus gpt-prompting" "$(skills_of design)" "alpha beta gpt-prompting "
bash "$GEN" --apply --profile creative >/dev/null 2>&1; rc=$?
expect_eq "A1 creative apply exits 0" "$rc" 0
expect_eq "A1 creative skill set drops gemini-prompting and the paid Higgsfield CLI skill" "$(skills_of creative)" "alpha diagram-design gpt-prompting taste-skill "
D="$HIMMEL_CODEX_PROFILE_ROOT/plugins/himmel-design"
C="$HIMMEL_CODEX_PROFILE_ROOT/plugins/himmel-creative"
expect_ok "A2 a skill file is copied byte for byte" cmp -s "$D/skills/beta/references/r.md" "$SRC/p1/skills/beta/references/r.md"
expect_ok "A2 a script keeps its exec bit" test -x "$D/skills/beta/scripts/run.sh"
expect_eq "A2 no skill is a symlink" "$(find "$HIMMEL_CODEX_PROFILE_ROOT" -type l | wc -l | tr -d ' ')" 0
expect_eq "A2 a skill outside rewriteSkills keeps its .claude/ text" "$(grep -c 'see .claude/skills/x and ~/.claude/y' "$D/skills/alpha/SKILL.md")" 1
expect_eq "A3 the plugin has no hooks dir or hooks.json" "$(find "$HIMMEL_CODEX_PROFILE_ROOT" \( -name hooks -o -name 'hooks.json' \) | wc -l | tr -d ' ')" 0
expect_eq "A3 plugin.json has no hooks key" "$(jq -r 'has("hooks")' "$C/.claude-plugin/plugin.json")" false
expect_eq "A3 no SKILL.md carries a hooks block" "$(grep -rl '^hooks:' "$HIMMEL_CODEX_PROFILE_ROOT/plugins" | wc -l | tr -d ' ')" 0
expect_eq "A3 the taste-skill frontmatter keeps its name" "$(sed -n '2p' "$C/skills/taste-skill/SKILL.md")" "name: design-taste-frontend"
expect_eq "A3 the taste-skill frontmatter still closes" "$(sed -n '3,8p' "$C/skills/taste-skill/SKILL.md" | grep -c '^---$')" 1
expect_eq "A4 taste-skill text names no CLAUDE_ variable" "$(grep -rlE 'CLAUDE_(PLUGIN_ROOT|SKILL_DIR|PROJECT_DIR)' "$C/skills/taste-skill" | wc -l | tr -d ' ')" 0
expect_ok "A4 taste-skill points at its own folder" grep -qF '<skill folder>/scripts/gate.mjs' "$C/skills/taste-skill/SKILL.md"
expect_ok "A4 taste-skill scripts are copied" test -f "$C/skills/taste-skill/scripts/gate.mjs"
expect_eq "A4 diagram-design text names no .claude/ path" "$(grep -rl '\.claude/' "$C/skills/diagram-design/references" | wc -l | tr -d ' ')" 0
# shellcheck disable=SC2088 # the tilde is literal text in the document
expect_ok "A4 diagram-design points at the Codex user folder" grep -qF '~/.codex/skills/<skill-name>/' "$C/skills/diagram-design/references/onboarding.md"
expect_ok "A4 diagram-design points at the shared project folder" grep -qF '.agents/skills/<skill-name>/' "$C/skills/diagram-design/references/onboarding.md"
# shellcheck disable=SC2088 # the tilde is literal text in the asset
expect_ok "A4 a non-markdown asset is left as it was" grep -qF '~/.claude/ (global)' "$C/skills/diagram-design/assets/ex.html"
expect_eq "A5 .mcp.json is the registry's servers, with an available optional one and not a missing one" "$(jq -cS '.' "$C/.mcp.json")" \
    '{"mcpServers":{"context7":{"type":"http","url":"https://example.invalid/mcp"},"playwright":{"args":["a"],"command":"stub-cmd"},"shadcn":{"args":["-y","shadcn@1","mcp"],"command":"npx"}}}'
expect_ok "A5 a skipped optional server is said on stderr" grep -q "skip optional MCP server 'ghost'" "$T/apply1.err"
expect_eq "A6 plugin.json name" "$(jq -r .name "$C/.claude-plugin/plugin.json")" himmel-creative
expect_ok "A6 plugin.json version is 0.1.<digest>" grep -qE '^0\.1\.[0-9]+$' <<<"$(jq -r .version "$C/.claude-plugin/plugin.json")"
expect_ok "A6 the two plugins carry different versions" test "$(jq -r .version "$C/.claude-plugin/plugin.json")" != "$(jq -r .version "$D/.claude-plugin/plugin.json")"
M="$HIMMEL_CODEX_PROFILE_ROOT/.claude-plugin/marketplace.json"
expect_eq "A7 marketplace name" "$(jq -r .name "$M")" himmel-codex-profiles
expect_eq "A7 marketplace lists both applied plugins" "$(jq -r '[.plugins[].name] | join(",")' "$M")" "himmel-creative,himmel-design"
expect_eq "A7 a marketplace plugin source is its relative folder" "$(jq -r '.plugins[] | select(.name == "himmel-design") | .source' "$M")" ./plugins/himmel-design

expect_eq "A8 the marketplace is registered once" "$(calls_of "plugin marketplace add $HIMMEL_CODEX_PROFILE_ROOT")" 1
expect_eq "A8 the design plugin is installed once" "$(calls_of "plugin add $SEL_D")" 1
expect_eq "A8 the plugin is written disabled" "$(section_of "$CODEX_HOME/config.toml" "$SEL_D")" "enabled = false"
expect_eq "A8 the creative plugin is written disabled" "$(section_of "$CODEX_HOME/config.toml" "$SEL_C")" "enabled = false"

cp "$CODEX_HOME/config.toml" "$T/config.first"
out="$(bash "$GEN" --apply 2>&1)"; rc=$?
expect_eq "A9 a second apply of every profile exits 0" "$rc" 0
expect_ok "A9 a second apply says UNCHANGED" grep -q UNCHANGED <<<"$out"
expect_eq "A9 no second marketplace add" "$(calls_of "plugin marketplace add")" 1
expect_eq "A9 no second plugin add" "$(calls_of "plugin add")" 2
expect_ok "A9 config.toml is byte for byte as before" cmp -s "$CODEX_HOME/config.toml" "$T/config.first"

printf 'new\n' >> "$S1/alpha/SKILL.md"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 a changed source skill makes check exit 1" "$rc" 1
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 apply after a source change exits 0" "$rc" 0
expect_eq "A10 the stale plugin is removed first" "$(calls_of "plugin remove $SEL_D")" 1
expect_eq "A10 the plugin is added again" "$(calls_of "plugin add $SEL_D")" 2
expect_eq "A10 the plugin is disabled again" "$(section_of "$CODEX_HOME/config.toml" "$SEL_D")" "enabled = false"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 check exits 0 after that apply" "$rc" 0
mkskill "$S1/alpha"; printf 'see .claude/skills/x and ~/.claude/y\n' >> "$S1/alpha/SKILL.md"

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1
chmod +x "$S1/beta/references/r.md"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 a source file that gained its exec bit makes check exit 1" "$rc" 1
bash "$GEN" --apply --profile design >/dev/null 2>&1
expect_ok "A10 apply carries the exec bit into the plugin" test -x "$HIMMEL_CODEX_PROFILE_ROOT/plugins/himmel-design/skills/beta/references/r.md"
chmod -x "$S1/beta/references/r.md"

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1
awk '{ sub(/0\.1\.[0-9]+$/, "&9"); print }' FS='\t' OFS='\t' "$CODEX_STUB_STATE/plugins.txt" > "$CODEX_STUB_STATE/plugins.new"
cat "$CODEX_STUB_STATE/plugins.new" > "$CODEX_STUB_STATE/plugins.txt"
out="$(bash "$GEN" --check --profile design 2>&1)"; rc=$?
expect_eq "A10 an installed build that merely starts with the generated version exits 1" "$rc" 1
expect_ok "A10 the reason says another build" grep -q 'installed at another build' <<<"$out"
bash "$GEN" --apply --profile design >/dev/null 2>&1
expect_eq "A10 apply reinstalls the plugin at the exact build" "$(calls_of "plugin add $SEL_D")" 2

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1
D="$HIMMEL_CODEX_PROFILE_ROOT/plugins/himmel-design"
rm "$D/skills/beta/references/r.md"
ln -s "$S1/beta/references/r.md" "$D/skills/beta/references/r.md"
expect_eq "A10 the planted symlink is there" "$(find "$HIMMEL_CODEX_PROFILE_ROOT" -type l | wc -l | tr -d ' ')" 1
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 a symlink planted in the plugin folder exits 1 even with the same contents" "$rc" 1
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 apply after the planted symlink exits 0" "$rc" 0
expect_eq "A10 apply replaces the planted symlink with a copy" "$(find "$HIMMEL_CODEX_PROFILE_ROOT" -type l | wc -l | tr -d ' ')" 0
expect_ok "A10 and the copied file is there" test -f "$D/skills/beta/references/r.md" -a ! -L "$D/skills/beta/references/r.md"

fresh
chmod +x "$S1/beta/references/r.md"
bash "$GEN" --apply --profile design >/dev/null 2>&1
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 an applied plugin with an executable script is ready" "$rc" 0
chmod -x "$HIMMEL_CODEX_PROFILE_ROOT/plugins/himmel-design/skills/beta/references/r.md"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 an installed script that lost its exec bit makes check exit 1" "$rc" 1
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 apply after that exits 0" "$rc" 0
expect_ok "A10 apply makes it executable again" test -x "$HIMMEL_CODEX_PROFILE_ROOT/plugins/himmel-design/skills/beta/references/r.md"
chmod -x "$S1/beta/references/r.md"

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1
chmod 000 "$S1/beta/references/r.md"
if [ "$(id -u)" != 0 ]; then
    out="$(bash "$GEN" --check --profile design 2>&1)"; rc=$?
    expect_eq "A10 a skill that cannot be copied exits 1" "$rc" 1
    expect_ok "A10 a failed copy is reported as a failed build, not a stale folder" grep -q 'cannot build the plugin' <<<"$out"
fi
chmod 644 "$S1/beta/references/r.md"

fresh
mkdir -p "$T/real-target"
ln -s "$T/real-target" "$T/rootlink"
HIMMEL_CODEX_PROFILE_ROOT="$T/rootlink" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 a symlinked root exits 2" "$rc" 2
expect_eq "A10 and its target is left empty" "$(find "$T/real-target" -mindepth 1 | wc -l | tr -d ' ')" 0

fresh
mkdir -p "$T/crlf-src/skills/crlf"
printf -- '---\r\nname: crlf\r\ndescription: d\r\n"hooks":\r\n  Stop:\r\n\r\n# a comment\r\n    - x\r\n---\r\nbody\r\n' > "$T/crlf-src/skills/crlf/SKILL.md"
tsv "$T/agy/hooky.tsv" "$T/crlf-src/skills" crlf
jq '.profiles.design.fromAgy = "hooky"' "$T/registry.json" > "$T/registry-hooky.json"
env T3_CP_REGISTRY="$T/registry-hooky.json" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 a CRLF skill with a quoted hooks key applies" "$rc" 0
expect_eq "A10 its hooks block is removed, blank and comment lines inside it too" "$(grep -c -E 'hooks|Stop|- x|comment' "$HIMMEL_CODEX_PROFILE_ROOT/plugins/himmel-design/skills/crlf/SKILL.md")" 0
expect_eq "A10 its name line is kept" "$(grep -c '^name: crlf' "$HIMMEL_CODEX_PROFILE_ROOT/plugins/himmel-design/skills/crlf/SKILL.md")" 1

SQ="'"
for header in "  [plugins.$SQ$SEL_D$SQ] # mine" "[plugins.$SQ$SEL_D$SQ]" "[\"plugins\".\"$SEL_D\"]" "  [plugins.\"$SEL_D\"]"; do
    fresh
    bash "$GEN" --apply --profile design >/dev/null 2>&1
    printf '%s\nenabled = true\n' "$header" > "$CODEX_HOME/config.toml"
    cp "$CODEX_HOME/config.toml" "$T/config.tricky"
    bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
    expect_eq "A10 the header $header left enabled exits 1" "$rc" 1
    out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
    expect_eq "A10 apply does not add a second table beside the header $header: rc 2" "$rc" 2
    expect_ok "A10 the refusal says the edit could not be verified" grep -q 'did not parse to the same settings plus that one change' <<<"$out"
    expect_ok "A10 and config.toml is left as it was" cmp -s "$CODEX_HOME/config.toml" "$T/config.tricky"
done

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1
printf '[plugins."%s"]\nenabled = true\n["other"]\nenabled = false\n' "$SEL_D" > "$CODEX_HOME/config.toml"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 a following quoted-key table's enabled = false is not the plugin's" "$rc" 1
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 apply sets the plugin's own table before it" "$rc" 0
expect_eq "A10 and leaves the other table alone" "$(awk '$0 == "[\"other\"]" { f = 1; next } f' "$CODEX_HOME/config.toml")" "enabled = false"
expect_eq "A10 and the plugin table now reads disabled" "$(section_of "$CODEX_HOME/config.toml" "$SEL_D" | head -n 1)" "enabled = false"

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1
printf '[plugins."%s"]\nversion = "1"\nenabled = true\n' "$SEL_D" > "$CODEX_HOME/config.toml"
bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 a plugin table that holds another key is edited: rc 0" "$rc" 0
expect_eq "A10 and keeps that key" "$(section_of "$CODEX_HOME/config.toml" "$SEL_D" | tr '\n' ' ')" 'version = "1" enabled = false '

NL='
'
for case_name in array multiline dotted; do
    fresh
    bash "$GEN" --apply --profile design >/dev/null 2>&1
    case "$case_name" in
        array) printf '[plugins."%s"]\nargs = [\n  ["x"],\n]\n' "$SEL_D" > "$CODEX_HOME/config.toml" ;;
        multiline) printf 'note = """%s[plugins."%s"]%senabled = true%s"""%s' "$NL" "$SEL_D" "$NL" "$NL" "$NL" > "$CODEX_HOME/config.toml" ;;
        dotted) printf 'plugins."%s".enabled = true\n' "$SEL_D" > "$CODEX_HOME/config.toml" ;;
    esac
    cp "$CODEX_HOME/config.toml" "$T/config.tricky"
    out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
    expect_eq "A10 a config.toml the edit cannot be verified on ($case_name) exits 2" "$rc" 2
    expect_ok "A10 ($case_name) the refusal says so" grep -q 'did not parse to the same settings plus that one change' <<<"$out"
    expect_ok "A10 ($case_name) and config.toml is left as it was" cmp -s "$CODEX_HOME/config.toml" "$T/config.tricky"
done

fresh
printf 'plugins."%s".enabled = true\n' "$SEL_D" > "$CODEX_HOME/config.toml"
out="$(bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "A10 a config.toml apply could not edit afterwards stops it before the install: rc 2" "$rc" 2
expect_eq "A10 and nothing was installed" "$(calls_of "plugin add")" 0
expect_eq "A10 and no folder was written" "$(exists "$HIMMEL_CODEX_PROFILE_ROOT")" no

fresh
mkdir -p "$T/pybad"
printf '#!/bin/sh\nexit 1\n' > "$T/pybad/python3"; chmod +x "$T/pybad/python3"
bash "$GEN" --apply --profile design >/dev/null 2>&1
out="$(env PATH="$T/pybad:$PATH" bash "$GEN" --check --profile design 2>&1)"; rc=$?
expect_eq "A10 no TOML parser makes check exit 1" "$rc" 1
expect_ok "A10 and the reason says tomllib is missing" grep -q 'python3 with tomllib' <<<"$out"
printf '[plugins."%s"]\nenabled = true\n' "$SEL_D" > "$CODEX_HOME/config.toml"
cp "$CODEX_HOME/config.toml" "$T/config.tricky"
env PATH="$T/pybad:$PATH" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 no TOML parser stops apply before it edits config.toml: rc 2" "$rc" 2
expect_ok "A10 and config.toml is left as it was" cmp -s "$CODEX_HOME/config.toml" "$T/config.tricky"

fresh
bash "$GEN" --apply --profile design >/dev/null 2>&1
chmod 640 "$CODEX_HOME/config.toml"
bash "$GEN" --apply --profile creative >/dev/null 2>&1
expect_eq "A10 editing config.toml keeps its mode" "$(stat -c %a "$CODEX_HOME/config.toml" 2>/dev/null || stat -f %Lp "$CODEX_HOME/config.toml")" 640 # gnu-ok: BSD fallback on the same line
fresh
: > "$T/cfg-target.toml"
rm -f "$CODEX_HOME/config.toml"
ln -s "$T/cfg-target.toml" "$CODEX_HOME/config.toml"
bash "$GEN" --apply --profile design >/dev/null 2>&1
expect_ok "A10 a symlinked config.toml stays a symlink" test -L "$CODEX_HOME/config.toml"
expect_eq "A10 and its target holds the disabled plugin" "$(section_of "$T/cfg-target.toml" "$SEL_D")" "enabled = false"

fresh
out="$(STUB_LIST_FAIL=1 bash "$GEN" --check --profile design 2>&1)"; rc=$?
expect_eq "A10 a failing codex list is a check reason: rc 1" "$rc" 1
STUB_LIST_FAIL=1 bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "A10 a failing codex list stops apply: rc 2" "$rc" 2
expect_eq "A10 and nothing is written" "$(exists "$HIMMEL_CODEX_PROFILE_ROOT")" no
expect_eq "A10 and no marketplace add ran" "$(calls_of "plugin marketplace add")" 0

fresh
STUB_ADD_FAIL=1 bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "A11 a failed plugin add exits 2" "$rc" 2
expect_eq "A11 a failed plugin add leaves no enabled-false line to mislead check" "$(grep -c 'enabled = false' "$CODEX_HOME/config.toml")" 0

fresh
jq '.profiles.design.fromAgy = "linky"' "$T/registry.json" > "$T/registry-linky.json"
out="$(env T3_CP_REGISTRY="$T/registry-linky.json" bash "$GEN" --apply --profile design 2>&1)"; rc=$?
expect_eq "A12 a skill holding a symlink exits 2" "$rc" 2
expect_ok "A12 the error names the symlink" grep -q 'symlink' <<<"$out"
expect_eq "A12 nothing was written" "$(exists "$HIMMEL_CODEX_PROFILE_ROOT")" no
jq '.profiles.design.fromAgy = "dup"' "$T/registry.json" > "$T/registry-dup.json"
env T3_CP_REGISTRY="$T/registry-dup.json" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "A13 two skills with one name exit 2" "$rc" 2
jq '.profiles.design.fromAgy = "evilname"' "$T/registry.json" > "$T/registry-evil.json"
env T3_CP_REGISTRY="$T/registry-evil.json" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "A14 a skill name with .. exits 2" "$rc" 2
expect_eq "A13 and A14 wrote nothing" "$(exists "$HIMMEL_CODEX_PROFILE_ROOT")" no

AGY_STUB_RC=2 bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "A15 a resolver failure exits 2" "$rc" 2
AGY_STUB_RC=3 bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "A15 a resolver fence refusal exits 3" "$rc" 3
expect_eq "A15 a resolver failure wrote nothing" "$(exists "$HIMMEL_CODEX_PROFILE_ROOT")" no

fresh
mkskill "$T3CODE_HOME/userdata/providers/codex/codex_x/shadow/skills/under"
tsv "$T/agy/fenced.tsv" "$T3CODE_HOME/userdata/providers/codex/codex_x/shadow/skills" under
jq '.profiles.design.fromAgy = "fenced"' "$T/registry.json" > "$T/registry-fenced.json"
for mode in --apply --dry-run; do
    out="$(env T3_CP_REGISTRY="$T/registry-fenced.json" bash "$GEN" $mode --profile design 2>&1)"; rc=$?
    expect_eq "F1 a skill under providers/codex exits 3 ($mode)" "$rc" 3
    expect_ok "F1 the refusal says REFUSED ($mode)" grep -q REFUSED <<<"$out"
done
mkskill "$CODEX_HOME/skills/mine"
tsv "$T/agy/fenced2.tsv" "$CODEX_HOME/skills" mine
jq '.profiles.design.fromAgy = "fenced2"' "$T/registry.json" > "$T/registry-fenced2.json"
env T3_CP_REGISTRY="$T/registry-fenced2.json" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "F2 a skill under CODEX_HOME exits 3" "$rc" 3
ln -s "$CODEX_HOME/skills" "$T/via-link"
tsv "$T/agy/fenced3.tsv" "$T/via-link" mine
jq '.profiles.design.fromAgy = "fenced3"' "$T/registry.json" > "$T/registry-fenced3.json"
env T3_CP_REGISTRY="$T/registry-fenced3.json" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "F3 a skill reached through a symlink into CODEX_HOME exits 3" "$rc" 3
env HIMMEL_CODEX_PROFILE_ROOT="$CODEX_HOME/profiles" bash "$GEN" --apply --profile design >/dev/null 2>&1; rc=$?
expect_eq "F4 a profile root under CODEX_HOME exits 3" "$rc" 3
expect_eq "F1-F4 wrote no plugin" "$(exists "$HIMMEL_CODEX_PROFILE_ROOT/plugins")$(exists "$CODEX_HOME/profiles")" nono

fresh
out="$(bash "$GEN" --check --profile design 2>/dev/null)"; rc=$?
expect_eq "C1 check before apply exits 1" "$rc" 1
expect_eq "C1 the line starts NOT OK codex_design; plugin" "$(printf '%s\n' "$out" | head -n 1 | cut -d';' -f1-2)" "NOT OK codex_design; plugin missing"
expect_eq "C1 check wrote nothing" "$(exists "$HIMMEL_CODEX_PROFILE_ROOT")" no
bash "$GEN" --apply --profile design >/dev/null 2>&1
out="$(bash "$GEN" --check --profile design 2>&1)"; rc=$?
expect_eq "C2 check after apply exits 0" "$rc" 0
expect_eq "C2 check after apply prints OK and nothing else" "$out" "OK codex_design"
D="$HIMMEL_CODEX_PROFILE_ROOT/plugins/himmel-design"
printf 'x\n' >> "$D/skills/beta/references/r.md"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "C3 a hand-edited generated file exits 1" "$rc" 1
bash "$GEN" --apply --profile design >/dev/null 2>&1
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "C3 apply repairs it" "$rc" 0
mkdir -p "$D/hooks"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "C3 a hooks folder in the plugin exits 1" "$rc" 1
rm -rf "$D/hooks"
: > "$CODEX_STUB_STATE/marketplaces.txt"
out="$(bash "$GEN" --check --profile design 2>&1)"; rc=$?
expect_eq "C4 an unregistered marketplace exits 1" "$rc" 1
expect_ok "C4 the reason names the marketplace" grep -q 'marketplace himmel-codex-profiles is not registered' <<<"$out"
bash "$GEN" --apply --profile design >/dev/null 2>&1
: > "$CODEX_STUB_STATE/plugins.txt"
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "C5 a plugin that is not installed exits 1" "$rc" 1
bash "$GEN" --apply --profile design >/dev/null 2>&1
sed 's/enabled = false/enabled = true/' "$CODEX_HOME/config.toml" > "$T/config.on"; cat "$T/config.on" > "$CODEX_HOME/config.toml"
out="$(bash "$GEN" --check --profile design 2>&1)"; rc=$?
expect_eq "C6 a plugin left enabled in config.toml exits 1" "$rc" 1
expect_ok "C6 the reason says it must be disabled" grep -q 'not written disabled' <<<"$out"
bash "$GEN" --apply --profile design >/dev/null 2>&1
bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "C6 apply writes it disabled again" "$rc" 0
mkdir -p "$T/farm"
for tool in bash env jq awk sed grep find sort tr cksum xargs diff cut head tail wc date dirname basename mktemp ls cat cp mv rm mkdir rmdir chmod stat readlink uname od ps sleep kill timeout gtimeout id; do
    tp="$(command -v "$tool" 2>/dev/null)" && [ -x "$tp" ] && ln -sf "$tp" "$T/farm/$tool"
done
out="$(env PATH="$T/farm" "$T/farm/bash" "$GEN" --check --profile design 2>&1)"; rc=$?
expect_eq "C7 no codex CLI exits 1" "$rc" 1
expect_ok "C7 the reason says so" grep -q 'codex CLI is not on PATH' <<<"$out"
fresh
out="$(AGY_STUB_RC=2 bash "$GEN" --check --profile design 2>/dev/null)"; rc=$?
expect_eq "C8 a skill set that cannot be resolved is a reason, not an abort: rc 1" "$rc" 1
expect_eq "C8 with no plugin folder the first reason is plugin missing" "$(printf '%s\n' "$out" | cut -d';' -f1-2)" "NOT OK codex_design; plugin missing"
expect_ok "C8 the build failure is named" grep -q 'cannot build the plugin' <<<"$out"
bash "$GEN" --apply --profile design >/dev/null 2>&1
out="$(AGY_STUB_RC=2 bash "$GEN" --check --profile design 2>/dev/null)"; rc=$?
expect_eq "C8 with a plugin folder the first reason is the build failure" "$(printf '%s\n' "$out" | cut -d';' -f1-2)" "NOT OK codex_design; cannot build the plugin: stub refusal"
AGY_STUB_RC=3 bash "$GEN" --check --profile design >/dev/null 2>&1; rc=$?
expect_eq "C8 a resolver fence refusal still exits 3 in check" "$rc" 3

fresh
expect_eq "LA1 design launchArgs line" "$(bash "$GEN" --launch-args design)" "-c plugins.\"$SEL_D\".enabled=true"
expect_eq "LA1 creative launchArgs line" "$(bash "$GEN" --launch-args creative)" "-c plugins.\"$SEL_C\".enabled=true -c plugins.\"app-1@openai-curated-remote\".enabled=true"
bash "$GEN" --launch-args nosuch >/dev/null 2>&1; rc=$?
expect_eq "LA2 an unknown profile exits 2" "$rc" 2
bash "$GEN" --launch-args >/dev/null 2>&1; rc=$?
expect_eq "LA2 no profile exits 2" "$rc" 2
out="$(bash "$GEN" --exec creative -- run hi 2>&1)"; rc=$?
expect_eq "E1 exec before apply exits 1" "$rc" 1
expect_eq "E1 exec before apply ran no codex plugin command but the readiness reads" "$(calls_of ' run hi')" 0
bash "$GEN" --apply --profile creative >/dev/null 2>&1
bash "$GEN" --exec creative -- run hi >/dev/null 2>&1; rc=$?
expect_eq "E2 exec after apply exits with codex's status" "$rc" 0
expect_eq "E2 exec runs codex with the profile's overrides and the caller's arguments" "$(tail -n 1 "$CODEX_STUB_STATE/calls.log")" \
    "-c plugins.$SEL_C.enabled=true -c plugins.app-1@openai-curated-remote.enabled=true run hi"

smoke_ready() {
    mkdir -p "$T3CODE_HOME/userdata"
    jq -n --arg a "$(bash "$GEN" --launch-args creative)" '{providerInstances: {codex_creative: {driver: "codex", enabled: true, config: {launchArgs: $a}}}}' > "$T3CODE_HOME/userdata/settings.json"
    printf '{"t3":{"instance_allowlist":["codex_creative"]}}\n' > "$HOME/.himmel/config.json"
}
fresh
bash "$GEN" --apply --profile creative >/dev/null 2>&1
smoke_ready
out="$(bash "$GEN" --smoke --profile creative 2>&1)"; rc=$?
expect_eq "SM1 smoke exits 0 when every link holds" "$rc" 0
expect_eq "SM1 no line fails" "$(printf '%s\n' "$out" | grep -c '^FAIL')" 0
expect_ok "SM1 skills line counts the profile and himmel-ops skills" grep -qE '^PASS skills: 4 profile skills and [0-9]+ himmel-ops skills listed' <<<"$out"
expect_ok "SM1 the hooks line shows a control read was denied" grep -q '^PASS hooks: .*control read of the shadow auth.json was denied' <<<"$out"
expect_ok "SM1 the plugin line passes" grep -q '^PASS plugin' <<<"$out"
expect_ok "SM1 the instance line passes" grep -q '^PASS instance' <<<"$out"
expect_ok "SM1 the allowlist line passes" grep -q '^PASS allowlist' <<<"$out"
expect_ok "SM1 the sign-in line is INFO only" grep -q '^INFO login' <<<"$out"
expect_ok "SM1 smoke asked codex for the prompt with the launch overrides" grep -q "^debug prompt-input -c plugins.$SEL_C.enabled=true" "$CODEX_STUB_STATE/calls.log"
out="$(STUB_BUDGET_OMIT=1 bash "$GEN" --smoke --profile creative 2>&1)"; rc=$?
expect_eq "SM2 a budget omission warning exits 1" "$rc" 1
expect_ok "SM2 the skills line fails and says why" grep -q '^FAIL skills: .*budget' <<<"$out"
out="$(STUB_DROP_SKILL=taste-skill bash "$GEN" --smoke --profile creative 2>&1)"; rc=$?
expect_eq "SM3 a profile skill missing from the prompt exits 1" "$rc" 1
expect_ok "SM3 the skills line names it" grep -q '^FAIL skills: .*taste-skill' <<<"$out"
out="$(STUB_PI_RC=1 bash "$GEN" --smoke --profile creative 2>&1)"; rc=$?
expect_eq "SM4 a failing debug prompt-input exits 1" "$rc" 1
rm -f "$T3CODE_HOME/userdata/settings.json"
out="$(bash "$GEN" --smoke --profile creative 2>&1)"; rc=$?
expect_eq "SM5 no T3 instance exits 1" "$rc" 1
expect_ok "SM5 the instance line fails" grep -q '^FAIL instance' <<<"$out"
fresh
out="$(bash "$GEN" --smoke --profile creative 2>&1)"; rc=$?
expect_eq "SM6 smoke before apply exits 1" "$rc" 1
expect_ok "SM6 the plugin line fails" grep -q '^FAIL plugin' <<<"$out"
fresh
bash "$GEN" --apply --profile creative >/dev/null 2>&1
smoke_ready
out="$(bash "$GEN" --smoke --profile creative 2>&1)"
expect_ok "SM1 an enabled plugin missing from codex plugin list is an INFO line" grep -q '^INFO plugin: app-1@openai-curated-remote is not an installed plugin' <<<"$out"
printf 'app-1@openai-curated-remote\tinstalled, enabled\t1\n' >> "$CODEX_STUB_STATE/plugins.txt"
out="$(bash "$GEN" --smoke --profile creative 2>&1)"
expect_ok "SM1 an installed one says so" grep -q '^INFO plugin: app-1@openai-curated-remote is installed' <<<"$out"
jq -n --arg a "$(bash "$GEN" --launch-args creative)" '{providerInstances: {codex_creative: {driver: "claudeAgent", enabled: true, config: {launchArgs: $a}}}}' > "$T3CODE_HOME/userdata/settings.json"
out="$(bash "$GEN" --smoke --profile creative 2>&1)"; rc=$?
expect_eq "SM8 an instance with another driver exits 1" "$rc" 1
expect_ok "SM8 the instance line fails" grep -q '^FAIL instance' <<<"$out"

FAKE="$T/fake"
mkdir -p "$FAKE/scripts/codex" "$FAKE/.codex" "$FAKE/marketplace/plugins"
cp "$GEN" "$FAKE/scripts/codex/codex-profiles.sh"
ln -s "$REPO/scripts/lib" "$FAKE/scripts/lib"
ln -s "$REPO/scripts/hooks" "$FAKE/scripts/hooks"
ln -s "$REPO/scripts/chokepoints.json" "$FAKE/scripts/chokepoints.json"
cp -R "$HERE/profile-skills" "$FAKE/scripts/codex/profile-skills"
ln -s "$REPO/marketplace/plugins/himmel-ops" "$FAKE/marketplace/plugins/himmel-ops"
cp "$REPO/.codex/codex-hook-adapter.sh" "$FAKE/.codex/codex-hook-adapter.sh"
cp "$REPO/.codex/run-hook.sh" "$FAKE/.codex/run-hook.sh" 2>/dev/null || true
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"true"}]}]}}\n' > "$FAKE/.codex/hooks.json"
fresh
bash "$FAKE/scripts/codex/codex-profiles.sh" --apply --profile creative >/dev/null 2>&1
smoke_ready
out="$(bash "$FAKE/scripts/codex/codex-profiles.sh" --smoke --profile creative 2>&1)"; rc=$?
expect_eq "SM7 a checkout whose .codex/hooks.json does not run the read fence exits 1" "$rc" 1
expect_ok "SM7 the hooks line fails and names hooks.json" grep -q '^FAIL hooks: .codex/hooks.json has no PreToolUse Read entry' <<<"$out"
for matcher in '"^ReadOnly$"' 'false'; do
    printf '{"hooks":{"PreToolUse":[{"matcher":%s,"hooks":[{"type":"command","command":"x block-read-secrets.sh"}]}]}}\n' "$matcher" > "$FAKE/.codex/hooks.json"
    expect_eq "SM7 the fixture hooks.json for matcher $matcher is written" "$(jq -c '.hooks.PreToolUse[0].matcher' "$FAKE/.codex/hooks.json")" "$matcher"
    out="$(bash "$FAKE/scripts/codex/codex-profiles.sh" --smoke --profile creative 2>&1)"; rc=$?
    expect_eq "SM7 matcher $matcher does not count as a Read entry: rc 1" "$rc" 1
    expect_ok "SM7 matcher $matcher: the hooks line fails" grep -q '^FAIL hooks: .codex/hooks.json has no PreToolUse Read entry' <<<"$out"
done

fresh
bash "$GEN" --bogus >/dev/null 2>&1; rc=$?
expect_eq "U1 an unknown flag exits 2" "$rc" 2
bash "$GEN" --apply --check >/dev/null 2>&1; rc=$?
expect_eq "U1 two modes exit 2" "$rc" 2
bash "$GEN" --dry-run --profile nosuch >/dev/null 2>&1; rc=$?
expect_eq "U1 an unknown --profile exits 2" "$rc" 2
bash "$GEN" --apply --profile 'des.gn' >/dev/null 2>&1; rc=$?
expect_eq "U1 a --profile that only matches as a regex exits 2" "$rc" 2
printf '{"profiles":' > "$T/badreg.json"
env T3_CP_REGISTRY="$T/badreg.json" bash "$GEN" --list >/dev/null 2>&1; rc=$?
expect_eq "R1 a malformed registry exits 2" "$rc" 2
for edit in '.profiles.design.fromAgy = 7' '.profiles.design.dropSkills = "x"' '.profiles.design.localSkills = [{"path":"p"}]' \
            '.profiles.design.mcpServers = []' '.profiles.design.enablePlugins = ["no-at-sign"]' '.rewriteSkills = [1]' \
            '.profiles["bad name"] = .profiles.design'; do
    jq "$edit" "$T/registry.json" > "$T/registry-bad.json"
    env T3_CP_REGISTRY="$T/registry-bad.json" bash "$GEN" --launch-args design >/dev/null 2>&1; rc=$?
    expect_eq "R1 the registry edit '$edit' exits 2" "$rc" 2
done

REAL="$HERE/codex-profiles.json"
REAL_AGY="$REPO/scripts/t3/antigravity-profiles.json"
expect_eq "G1 the shipped registry names design and creative" "$(jq -r '.profiles | keys | join(",")' "$REAL")" "creative,design"
for p in design creative; do
    # shellcheck disable=SC2016
    expect_ok "G1 shipped $p reads an Antigravity profile that exists" jq -e --arg p "$p" --slurpfile a "$REAL_AGY" '.profiles[$p].fromAgy as $f | $a[0].profiles | has($f)' "$REAL"
    expect_eq "G1 shipped $p drops the Gemini guide and the paid Higgsfield CLI skills" "$(jq -r --arg p "$p" '.profiles[$p].dropSkills | sort | join(",")' "$REAL")" "gemini-prompting,higgsfield-faceless-video,higgsfield-generate"
    expect_eq "G1 shipped $p enables the Higgsfield app plugin" "$(jq -r --arg p "$p" '.profiles[$p].enablePlugins | join(",")' "$REAL")" "app-6a3293e129088191abf0875820e839da@openai-curated-remote"
    expect_eq "G1 shipped $p gives playwright the short TMPDIR T3's long one breaks" "$(jq -r --arg p "$p" '.profiles[$p].optionalMcpServers.playwright.env.TMPDIR' "$REAL")" /tmp
    expect_eq "G1 shipped $p adds the GPT guide" "$(jq -r --arg p "$p" '.profiles[$p].localSkills[0].include | join(",")' "$REAL")" gpt-prompting
done
expect_ok "G2 the GPT guide exists" test -f "$HERE/profile-skills/skills/gpt-prompting/SKILL.md"
expect_ok "G2 the GPT guide names its skill" grep -q '^name: gpt-prompting$' "$HERE/profile-skills/skills/gpt-prompting/SKILL.md"
expect_ok "G2 the GPT guide carries the HEVC codec rule" grep -q 'grok_video_v15' "$HERE/profile-skills/skills/gpt-prompting/SKILL.md"
expect_eq "G2 the GPT guide has no Gemini-only advice" "$(grep -ciE 'gemini|antigravity|agy|thought_level' "$HERE/profile-skills/skills/gpt-prompting/SKILL.md")" 0
expect_ok "G2 the source plugin has a manifest" jq -e '.name' "$HERE/profile-skills/.claude-plugin/plugin.json"
expect_eq "G2 the source plugin has no hooks" "$(find "$HERE/profile-skills" \( -name hooks -o -name 'hooks.json' \) | wc -l | tr -d ' ')" 0

fresh
jq -n '{profiles: {creative: {fromProfiles: [], localSkills: [{path: "scripts/t3/agy-skills/skills", include: ["gemini-prompting"]}]}}}' > "$T/agy-real-registry.json"
jq -n '{profiles: {}}' > "$T/agy-real-plugin-profiles.json"
jq '.profiles.creative.enablePlugins = []' "$T/registry.json" > "$T/registry-real.json"
env T3_CP_AGY_PROFILES="$REPO/scripts/t3/antigravity-profiles.sh" T3_AP_REGISTRY="$T/agy-real-registry.json" T3_AP_PLUGIN_PROFILES="$T/agy-real-plugin-profiles.json" \
    T3_CP_REGISTRY="$T/registry-real.json" bash "$GEN" --apply --profile creative >/dev/null 2>&1; rc=$?
expect_eq "I1 apply on the real resolver exits 0" "$rc" 0
expect_eq "I1 the Antigravity set minus gemini-prompting plus gpt-prompting is gpt-prompting" "$(skills_of creative)" "gpt-prompting "

mkdir -p "$T/lonely"
cp "$GEN" "$T/lonely/codex-profiles.sh"
bash "$T/lonely/codex-profiles.sh" --list >/dev/null 2>&1; rc=$?
expect_eq "SG1 without the seam guard library the script exits 96" "$rc" 96

CHOKEPOINTS="$HERE/../chokepoints.json"
CSG_LIB="$HERE/../lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
. "$CSG_LIB" || { bad "cannot load $CSG_LIB"; exit 1; }
CP_KEY="scripts/codex/codex-profiles.sh"
CP_SEAMS="HIMMEL_CODEX_PROFILE_ROOT T3_CP_AGY_PROFILES T3_CP_REGISTRY"
got="$(jq -r --arg k "$CP_KEY" '.[$k].seam_env_vars | sort | join(" ")' "$CHOKEPOINTS" 2>/dev/null)"
expect_eq "S-LIST cp: $CP_KEY equals the fixed list" "$got" "$CP_SEAMS"
scan="$(grep -ohE '\$\{(T3_CP_|HIMMEL_CODEX_PROFILE_)[A-Z_]*' "$GEN")"; rc=$?
expect_eq "S-LIST cp: the scan read the script and matched" "$rc" 0
missing=""
while IFS= read -r n; do
    [ -n "$n" ] || continue
    case " $got " in *" $n "*) ;; *) missing="$missing $n" ;; esac
done <<< "$(printf '%s\n' "$scan" | sed 's/^.*\${//' | sort -u)"
expect_eq "S-LIST cp: every seam the script reads is in $CP_KEY" "$missing" ""
got="$(_csg_registry_seams "$CHOKEPOINTS" "$CP_KEY" | tr ' ' '\n' | sort | tr '\n' ' ')"
expect_eq "S-GATE cp: _csg_registry_seams $CP_KEY equals the fixed list" "${got% }" "$CP_SEAMS"
for n in $CP_SEAMS; do
    out="$(unset "$n"; env -0 > "$T/csg-base"; export "$n=x"; _csg_verdict "$T/csg-base" "$T" "$T" "$CP_SEAMS")"; rc=$?
    expect_eq "S-GATE cp: $n set after launch is refused by name" "$rc|$out" "1|$n"
    out="$(export "$n=x"; env -0 > "$T/csg-base"; _csg_verdict "$T/csg-base" "$T" "$T" "$CP_SEAMS")"; rc=$?
    expect_eq "S-GATE cp: $n equal to the launch value is allowed" "$rc|$out" "0|"
done

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" = 0 ]
