#!/usr/bin/env bash
# scripts/t3/test-harness-links.sh - hermetic sandbox suite for scripts/t3/harness-links.sh,
# scripts/t3/harness-setup.sh, the harness_links step of scripts/himmel-update.sh, and C123.
# Rows L1 through L8c plus S-LIST and S-GATE; uses a mktemp sandbox for HOME and T3CODE_HOME,
# never touching the live home.
set -u
unset T3_HL_REGISTRY T3_HL_MANIFEST T3_HL_APPROVED_SCOPE HIMMEL_PRIMARY_ROOT HIMMEL_DOCTOR_HARNESS_LINKS

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$HERE/../.." && pwd -P)"
HL="$HERE/harness-links.sh"
HS="$HERE/harness-setup.sh"
UPD="$REPO_ROOT/scripts/himmel-update.sh"
DOC="$REPO_ROOT/scripts/himmel-doctor.sh"

# shellcheck source=scripts/lib/himmel-tmp.sh
. "$REPO_ROOT/scripts/lib/himmel-tmp.sh" || exit 1
T="$(himmel_tmp_mkdir t3hl)" || exit 1
T="$(cd "$T" && pwd -P)" || exit 1
trap 'rm -rf "$T"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((10#$PASS + 1)); echo "ok   $1"; }
bad() { FAIL=$((10#$FAIL + 1)); echo "FAIL $1"; }
expect_eq() {
    if [ "$2" = "$3" ]; then
        ok "$1"
    else
        bad "$1 (got: '$2' want: '$3')"
    fi
}
expect_has() {
    if grep -qF -- "$2" <<< "$3"; then
        ok "$1"
    else
        bad "$1 (missing '$2' in: $(printf '%s' "$3" | tr '\n' ' '))"
    fi
}

CLEANBIN="$T/cleanbin"
mkdir -p "$CLEANBIN" || exit 1
for tool in bash sh git jq node python3 sed awk grep sort tr wc cut head tail cat date mktemp mkdir dirname basename uname cp rm mv chmod ln readlink cksum sha256sum shasum find env id; do
    tp="$(command -v "$tool" 2>/dev/null || true)"
    [ -n "$tp" ] && ln -sf "$tp" "$CLEANBIN/$tool" 2>/dev/null
done

fresh_sandbox() {
    unset T3_HL_REGISTRY T3_HL_MANIFEST T3_HL_APPROVED_SCOPE HIMMEL_PRIMARY_ROOT HIMMEL_DOCTOR_HARNESS_LINKS
    rm -rf "${T:?}/home" "${T:?}/t3" "${T:?}/cache"
    mkdir -p "$T/home" "$T/t3" "$T/cache" || exit 1
    export HOME="$T/home"
    export T3CODE_HOME="$T/t3"
    export HIMMELCTL_CACHE_DIR="$T/cache"
    export CLAUDE_CONFIG_DIR="$T/home/.claude"
}

mkskill() {
    mkdir -p "$1" || exit 1
    printf '# skill\n' > "$1/SKILL.md" || exit 1
}

run_hl() {
    HL_OUT=""
    HL_ERR=""
    HL_RC=0
    local outf="$T/hl.out" errf="$T/hl.err"
    PATH="$CLEANBIN" bash "$HL" "$@" >"$outf" 2>"$errf" || HL_RC=$?
    HL_OUT="$(cat "$outf")"
    HL_ERR="$(cat "$errf")"
}

run_upd() {
    UPD_OUT=""
    UPD_RC=0
    UPD_OUT="$(PATH="$CLEANBIN" USERPROFILE='' HERMES_HOME="$T/no-hermes" bash "$UPD" "$@" 2>&1)" || UPD_RC=$?
}

run_c123() {
    DOC_OUT=""
    DOC_RC=0
    DOC_OUT="$(PATH="$CLEANBIN" CLAUDE_DIR="$HOME/.claude" bash "$DOC" --no-color --only C123 --root "$REPO_ROOT" 2>&1)" || DOC_RC=$?
}

make_clone() {
    local dst="$1"
    rm -rf "$dst"
    mkdir -p "$dst/scripts/t3" "$dst/scripts/lib" "$dst/scripts/antigravity" "$dst/scripts/hooks" || exit 1
    git init --quiet "$dst" || exit 1
    git -C "$dst" config user.email "test@example.invalid" || exit 1
    git -C "$dst" config user.name "Test" || exit 1
    cp "$HL" "$dst/scripts/t3/harness-links.sh" || exit 1
    cp "$HS" "$dst/scripts/t3/harness-setup.sh" || exit 1
    cp "$HERE/harness-homes.json" "$dst/scripts/t3/harness-homes.json" || exit 1
    cp "$HERE/test-antigravity-design-manifest.sh" "$dst/scripts/t3/test-antigravity-design-manifest.sh" || exit 1
    cp "$REPO_ROOT/scripts/lib/approved-user-scope.json" "$dst/scripts/lib/approved-user-scope.json" || exit 1
    cp "$REPO_ROOT/scripts/lib/chokepoint-seam-guard.sh" "$dst/scripts/lib/chokepoint-seam-guard.sh" || exit 1
    cp "$REPO_ROOT/scripts/lib/prim.sh" "$dst/scripts/lib/prim.sh" || exit 1
    cp "$REPO_ROOT/scripts/lib/canon-path.sh" "$dst/scripts/lib/canon-path.sh" || exit 1
    cp "$REPO_ROOT/scripts/chokepoints.json" "$dst/scripts/chokepoints.json" || exit 1
    cp "$REPO_ROOT/scripts/antigravity/install-antigravity-backstop.sh" "$dst/scripts/antigravity/install-antigravity-backstop.sh" || exit 1
    printf '#!/usr/bin/env bash\nexit 0\n' > "$dst/scripts/hooks/antigravity-hook-adapter.sh" || exit 1
    chmod +x "$dst/scripts/hooks/antigravity-hook-adapter.sh" || exit 1
    git -C "$dst" add . || exit 1
    git -C "$dst" commit --quiet -m "init" || exit 1
}

echo "== L1: update --only harness_links links every set-up home =="
fresh_sandbox
mkdir -p "$HOME/.claude" "$HOME/.codex" "$HOME/.gemini"
mkskill "$HOME/.agents/skills/synced"
run_upd --only harness_links
expect_eq "L1 --only harness_links exits 0" "$UPD_RC" 0
expect_eq "L1 status table lists harness_links updated" "$(grep -qE 'harness_links[[:space:]]+updated' <<< "$UPD_OUT" && echo yes || echo no)" "yes"
expect_eq "L1 antigravity skills link points to ~/.agents/skills" "$(readlink "$HOME/.gemini/config/skills" 2>/dev/null || echo none)" "$HOME/.agents/skills"
expect_eq "L1 claude approved skill link points to ~/.agents/skills/synced" "$(readlink "$HOME/.claude/skills/synced" 2>/dev/null || echo none)" "$HOME/.agents/skills/synced"

echo "== L2: second --apply prints no change and writes nothing =="
run_hl --apply
expect_eq "L2 second --apply exits 0" "$HL_RC" 0
expect_has "L2 second --apply prints (no change)" "(no change)" "$HL_OUT"
expect_eq "L2 antigravity link preserved" "$(readlink "$HOME/.gemini/config/skills" 2>/dev/null || echo none)" "$HOME/.agents/skills"
expect_eq "L2 claude link preserved" "$(readlink "$HOME/.claude/skills/synced" 2>/dev/null || echo none)" "$HOME/.agents/skills/synced"
run_upd --only harness_links
expect_eq "L2 second --only harness_links exits 0" "$UPD_RC" 0
expect_has "L2 second --only harness_links reports up-to-date" "up-to-date" "$UPD_OUT"

echo "== L3: none of the three Antigravity set-up signs -> not linked, INFO =="
fresh_sandbox
mkskill "$HOME/.agents/skills/synced"
run_hl --apply
expect_eq "L3 --apply with no set-up signs exits 0" "$HL_RC" 0
expect_eq "L3 ~/.gemini is not created" "$([ -e "$HOME/.gemini" ] || [ -L "$HOME/.gemini" ] && echo present || echo absent)" "absent"
run_hl --check
expect_eq "L3 --check with no set-up signs exits 0" "$HL_RC" 0
expect_has "L3 --check emits INFO for antigravity" "INFO antigravity:" "$HL_OUT"
run_c123
expect_eq "L3 C123 exits 0" "$DOC_RC" 0
expect_has "L3 C123 emits INFO for antigravity" "INFO C123-harness-sources: antigravity:" "$DOC_OUT"

echo "== L3b: bare ~/.gemini with no agy on PATH -> set up, linked =="
fresh_sandbox
mkdir -p "$HOME/.gemini"
mkskill "$HOME/.agents/skills/synced"
run_hl --apply
expect_eq "L3b --apply on bare ~/.gemini exits 0" "$HL_RC" 0
expect_eq "L3b ~/.gemini/config/skills links to ~/.agents/skills" "$(readlink "$HOME/.gemini/config/skills" 2>/dev/null || echo none)" "$HOME/.agents/skills"

echo "== L3c: updater backstop and C123 agree on set-up for L3 and L3b sandboxes =="
expect_eq "L3c harness-setup.sh exists" "$([ -f "$HS" ] && echo yes || echo no)" "yes"
backstop_probe() {
    local sub_out
    sub_out="$(
        PATH="$CLEANBIN"
        export ROOT="$REPO_ROOT"
        eval "$(awk '/^update_antigravity_backstop\(\)/,/^}/' "$UPD")"
        update_antigravity_backstop check 2>&1
    )"
    printf '%s' "$sub_out"
}
fresh_sandbox
b_l3="$(backstop_probe)"
run_c123
c_l3="$DOC_OUT"
expect_eq "L3c L3 sandbox: backstop does not fire" "$(grep -qF 'antigravity user-scope hook backstop' <<< "$b_l3" && echo fired || echo skipped)" "skipped"
expect_has "L3c L3 sandbox: C123 reports INFO for antigravity" "INFO C123-harness-sources: antigravity:" "$c_l3"

fresh_sandbox
mkdir -p "$HOME/.gemini"
mkskill "$HOME/.agents/skills/synced"
b_l3b="$(backstop_probe)"
run_c123
c_l3b_before="$DOC_OUT"
run_hl --apply
run_c123
c_l3b_after="$DOC_OUT"
expect_has "L3c L3b sandbox: backstop fires on bare ~/.gemini" "antigravity user-scope hook backstop" "$b_l3b"
expect_has "L3c L3b sandbox: C123 WARNs before link is applied" "WARN C123-harness-sources: antigravity:" "$c_l3b_before"
expect_has "L3c L3b sandbox: C123 reports OK after link is applied" "OK   C123-harness-sources: antigravity:" "$c_l3b_after"

echo "== L4: symlinked home is refused, rc 2 =="
fresh_sandbox
mkdir -p "$T/real-gemini"
ln -s "$T/real-gemini" "$HOME/.gemini"
run_hl --apply
expect_eq "L4 symlinked ~/.gemini refused on --apply with rc 2" "$HL_RC" 2
expect_has "L4 stderr names symlinked home" "symlinked" "$HL_ERR"
run_hl --check
expect_eq "L4 symlinked ~/.gemini refused on --check with rc 2" "$HL_RC" 2

fresh_sandbox
mkdir -p "$T/real-claude"
ln -s "$T/real-claude" "$HOME/.claude"
run_hl --apply
expect_eq "L4 symlinked ~/.claude refused on --apply with rc 2" "$HL_RC" 2

fresh_sandbox
ln -s "$T/home" "$T/sym-home"
HOME="$T/sym-home" run_hl --apply
expect_eq "L4 symlinked HOME itself refused with rc 2" "$HL_RC" 2
rm -f "$T/sym-home"

echo "== L5: existing file or foreign link at target is KEPT, byte-identical =="
fresh_sandbox
mkdir -p "$HOME/.gemini/config" "$HOME/.claude/skills" "$T/foreign-skills" "$T/foreign-synced"
mkskill "$HOME/.agents/skills/synced"
printf 'operator-kept-bytes\n' > "$HOME/.gemini/config/skills"
gem_sum_before="$(cksum < "$HOME/.gemini/config/skills")"
ln -s "$T/foreign-synced" "$HOME/.claude/skills/synced"
run_hl --apply
expect_eq "L5 --apply with existing file and foreign link exits 0" "$HL_RC" 0
expect_has "L5 --apply prints KEPT for ~/.gemini/config/skills" "KEPT" "$HL_OUT"
expect_eq "L5 existing regular file stays regular and byte-identical" "$([ -f "$HOME/.gemini/config/skills" ] && [ ! -L "$HOME/.gemini/config/skills" ] && cksum < "$HOME/.gemini/config/skills" || echo changed)" "$gem_sum_before"
expect_eq "L5 foreign symlink in ~/.claude/skills kept unchanged" "$(readlink "$HOME/.claude/skills/synced" 2>/dev/null || echo none)" "$T/foreign-synced"
run_hl --check
expect_eq "L5 --check accepts KEPT entries with rc 0" "$HL_RC" 0

fresh_sandbox
mkdir -p "$HOME/.gemini/config" "$HOME/.claude/skills" "$T/foreign-agy"
mkskill "$HOME/.agents/skills/synced"
ln -s "$T/foreign-agy" "$HOME/.gemini/config/skills"
printf 'claude-file-bytes\n' > "$HOME/.claude/skills/synced"
cl_sum_before="$(cksum < "$HOME/.claude/skills/synced")"
run_hl --apply
expect_eq "L5b --apply with reversed foreign link and file exits 0" "$HL_RC" 0
expect_eq "L5b foreign symlink at ~/.gemini/config/skills kept" "$(readlink "$HOME/.gemini/config/skills" 2>/dev/null || echo none)" "$T/foreign-agy"
expect_eq "L5b regular file in ~/.claude/skills/synced byte-identical" "$([ -f "$HOME/.claude/skills/synced" ] && [ ! -L "$HOME/.claude/skills/synced" ] && cksum < "$HOME/.claude/skills/synced" || echo changed)" "$cl_sum_before"

echo "== L6: link into a worktree path is refused =="
make_clone "$T/primary"
git -C "$T/primary" worktree add --quiet -b wt-ext "$T/wt-ext"
mkdir -p "$T/primary/.claude/worktrees"
git -C "$T/primary" worktree add --quiet -b wt-in "$T/primary/.claude/worktrees/wt-in"
mkdir -p "$T/wt-ext/.agents/skills" "$T/primary/.claude/worktrees/wt-in/.agents/skills" "$T/outside-skills"
fresh_sandbox
mkdir -p "$HOME/.cursor"

cat > "$T/reg-wt-ext.json" <<JSON
{"version":1,"harnesses":[{"id":"grok-build","home":"~/.cursor","rulesHome":null,"skills":[{"link":"~/.cursor/skills","target":"$T/wt-ext/.agents/skills"}],"mcp":[]}]}
JSON
L6_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-wt-ext.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>"$T/l6.err" || L6_RC=$?
expect_eq "L6 external worktree target refused with rc 2" "$L6_RC" 2
expect_has "L6 external worktree stderr names worktree" "worktree" "$(cat "$T/l6.err")"
expect_eq "L6 external worktree created no link" "$([ -e "$HOME/.cursor/skills" ] || [ -L "$HOME/.cursor/skills" ] && echo present || echo absent)" "absent"

cat > "$T/reg-wt-in.json" <<JSON
{"version":1,"harnesses":[{"id":"grok-build","home":"~/.cursor","rulesHome":null,"skills":[{"link":"~/.cursor/skills","target":"$T/primary/.claude/worktrees/wt-in/.agents/skills"}],"mcp":[]}]}
JSON
L6B_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-wt-in.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>"$T/l6b.err" || L6B_RC=$?
expect_eq "L6 in-tree .claude/worktrees target refused with rc 2" "$L6B_RC" 2
expect_has "L6 in-tree worktree stderr names worktree" "worktree" "$(cat "$T/l6b.err")"
expect_eq "L6 in-tree worktree created no link" "$([ -e "$HOME/.cursor/skills" ] || [ -L "$HOME/.cursor/skills" ] && echo present || echo absent)" "absent"

cat > "$T/reg-out.json" <<JSON
{"version":1,"harnesses":[{"id":"grok-build","home":"~/.cursor","rulesHome":null,"skills":[{"link":"~/.cursor/skills","target":"$T/outside-skills"}],"mcp":[]}]}
JSON
L6C_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-out.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>"$T/l6c.err" || L6C_RC=$?
expect_eq "L6 target outside primary checkout and ~/.agents/skills refused with rc 2" "$L6C_RC" 2
expect_has "L6 outside target stderr names outside primary checkout" "outside primary checkout" "$(cat "$T/l6c.err")"

echo "== L7: --check rc 1 on a missing link, and the doctor WARNs =="
fresh_sandbox
mkdir -p "$HOME/.gemini" "$HOME/.claude"
mkskill "$HOME/.agents/skills/synced"
run_hl --check
expect_eq "L7 --check exits 1 when set-up homes lack skills links" "$HL_RC" 1
run_c123
expect_has "L7 doctor C123 WARNs on missing antigravity link" "WARN C123-harness-sources: antigravity:" "$DOC_OUT"
expect_has "L7 doctor C123 WARNs on missing claude link" "WARN C123-harness-sources: claude:" "$DOC_OUT"

echo "== L8: skill name not in approved-user-scope.json is NEEDS-APPROVAL and not linked =="
fresh_sandbox
mkdir -p "$HOME/.claude"
mkskill "$HOME/.agents/skills/synced"
mkskill "$HOME/.agents/skills/unvetted-skill"
run_hl --apply
expect_eq "L8 --apply exits 0 with NEEDS-APPROVAL skill" "$HL_RC" 0
expect_has "L8 --apply prints NEEDS-APPROVAL" "NEEDS-APPROVAL" "$HL_OUT"
expect_has "L8 --apply names unvetted-skill" "unvetted-skill" "$HL_OUT"
expect_eq "L8 approved skill synced is linked" "$(readlink "$HOME/.claude/skills/synced" 2>/dev/null || echo none)" "$HOME/.agents/skills/synced"
expect_eq "L8 unapproved skill is not linked" "$([ -e "$HOME/.claude/skills/unvetted-skill" ] || [ -L "$HOME/.claude/skills/unvetted-skill" ] && echo present || echo absent)" "absent"
run_hl --check
expect_eq "L8 --check exits 1 when NEEDS-APPROVAL skill exists" "$HL_RC" 1
run_c123
expect_has "L8 doctor C123 WARNs naming NEEDS-APPROVAL" "NEEDS-APPROVAL" "$DOC_OUT"

echo "== L8-agents: an agentsOnlySkills name is never linked into ~/.claude/skills and never NEEDS-APPROVAL =="
fresh_sandbox
mkdir -p "$HOME/.claude" "$HOME/.gemini"
mkskill "$HOME/.agents/skills/synced"
mkskill "$HOME/.agents/skills/deep-research"
run_hl --apply
expect_eq "L8-agents --apply exits 0" "$HL_RC" 0
expect_eq "L8-agents --apply reports no NEEDS-APPROVAL" "$(grep -c 'NEEDS-APPROVAL' <<< "$HL_OUT")" "0"
expect_eq "L8-agents claude still links the approved shared skill" "$(readlink "$HOME/.claude/skills/synced" 2>/dev/null || echo none)" "$HOME/.agents/skills/synced"
expect_eq "L8-agents deep-research is not linked into ~/.claude/skills" "$([ -e "$HOME/.claude/skills/deep-research" ] || [ -L "$HOME/.claude/skills/deep-research" ] && echo present || echo absent)" "absent"
expect_eq "L8-agents antigravity still reaches it through ~/.agents/skills" "$(readlink "$HOME/.gemini/config/skills" 2>/dev/null || echo none)" "$HOME/.agents/skills"
run_hl --check
expect_eq "L8-agents --check exits 0" "$HL_RC" 0
expect_eq "L8-agents --check names no unapproved skill" "$(grep -c 'deep-research' <<< "$HL_OUT")" "0"

echo "== L8b: ten skills with SPARE=8 -> no link, WARN, own link removed, foreign link KEPT =="
fresh_sandbox
mkdir -p "$HOME/.gemini"
for i in 1 2 3 4 5 6 7 8 9 10; do
    mkskill "$HOME/.agents/skills/skill-$i"
done
run_hl --apply
expect_eq "L8b --apply above SPARE exits 0" "$HL_RC" 0
expect_has "L8b --apply above SPARE prints WARN" "WARN" "$HL_OUT"
expect_eq "L8b no link created when skill count exceeds SPARE" "$([ -e "$HOME/.gemini/config/skills" ] || [ -L "$HOME/.gemini/config/skills" ] && echo present || echo absent)" "absent"
run_hl --check
expect_eq "L8b --check above SPARE exits 1" "$HL_RC" 1

mkdir -p "$HOME/.gemini/config"
ln -s "$HOME/.agents/skills" "$HOME/.gemini/config/skills"
run_hl --apply
expect_eq "L8b --apply with pre-existing own link above SPARE exits 0" "$HL_RC" 0
expect_has "L8b --apply removing own link prints WARN" "WARN" "$HL_OUT"
expect_eq "L8b own link removed when skill count exceeds SPARE" "$([ -e "$HOME/.gemini/config/skills" ] || [ -L "$HOME/.gemini/config/skills" ] && echo present || echo absent)" "absent"

rm -f "$HOME/.gemini/config/skills"
mkdir -p "$T/operator-skills"
ln -s "$T/operator-skills" "$HOME/.gemini/config/skills"
run_hl --apply
expect_eq "L8b --apply with foreign operator link above SPARE exits 0" "$HL_RC" 0
expect_has "L8b --apply prints KEPT for foreign link" "KEPT" "$HL_OUT"
expect_has "L8b --apply prints WARN above SPARE" "WARN" "$HL_OUT"
expect_eq "L8b operator foreign link is KEPT" "$(readlink "$HOME/.gemini/config/skills" 2>/dev/null || echo none)" "$T/operator-skills"

printf 'SPARE=8\nSPARE=9\n' > "$T/bad-manifest.sh"
BADM_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_MANIFEST="$T/bad-manifest.sh" bash "$T/primary/scripts/t3/harness-links.sh" --check >/dev/null 2>&1 || BADM_RC=$?
expect_eq "L8b duplicate SPARE line in manifest refused with rc 2" "$BADM_RC" 2

echo "== L8c: after --apply no home holds an AGENTS.md, GEMINI.md or CLAUDE.md link =="
fresh_sandbox
mkdir -p "$HOME/.claude" "$HOME/.codex" "$HOME/.cursor" "$HOME/.grok" "$HOME/.gemini"
mkskill "$HOME/.agents/skills/synced"
run_hl --apply
expect_eq "L8c --apply exits 0" "$HL_RC" 0
expect_eq "L8c positive control: antigravity skills linked" "$(readlink "$HOME/.gemini/config/skills" 2>/dev/null || echo none)" "$HOME/.agents/skills"
rules_links=""
for hdir in "$HOME/.claude" "$HOME/.codex" "$HOME/.cursor" "$HOME/.grok" "$HOME/.gemini"; do
    for rname in AGENTS.md GEMINI.md CLAUDE.md; do
        if [ -L "$hdir/$rname" ] || [ -e "$hdir/$rname" ]; then
            rules_links="$rules_links $hdir/$rname"
        fi
    done
done
expect_eq "L8c no home holds AGENTS.md, GEMINI.md or CLAUDE.md" "$rules_links" ""

cat > "$T/reg-rules.json" <<JSON
{"version":1,"harnesses":[{"id":"codex","home":"~/.codex","rulesHome":"~/.codex","skills":[{"link":"~/.codex/AGENTS.md","target":"$T/primary/AGENTS.md"}],"mcp":[]}]}
JSON
printf '# rules\n' > "$T/primary/AGENTS.md"
L8C_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-rules.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>"$T/l8c.err" || L8C_RC=$?
expect_eq "L8c registry attempting to link AGENTS.md refused with rc 2" "$L8C_RC" 2
expect_has "L8c stderr names rules file" "rules file" "$(cat "$T/l8c.err")"

echo "== R1 regressions: boundary containment, symlink targets, races, and diagnostics =="
fresh_sandbox
mkdir -p "$HOME/.cursor"
R1A_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/wt-ext" T3_HL_REGISTRY="$T/reg-out.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>"$T/r1a.err" || R1A_RC=$?
expect_eq "R1-1 invalid worktree HIMMEL_PRIMARY_ROOT aborts with rc 2" "$R1A_RC" 2
expect_eq "R1-1 invalid HIMMEL_PRIMARY_ROOT never links outside target" "$([ -e "$HOME/.cursor/skills" ] || [ -L "$HOME/.cursor/skills" ] && echo present || echo absent)" "absent"

fresh_sandbox
mkdir -p "$HOME/.claude" "$HOME/.agents/skills" "$T/outside-skills"
ln -s "$T/outside-skills" "$HOME/.agents/skills/synced"
run_hl --apply
expect_eq "R1-2 symlink under shared skills pointing outside permitted roots refused rc 2" "$HL_RC" 2
expect_has "R1-2 stderr names outside primary checkout" "outside primary checkout" "$HL_ERR"

fresh_sandbox
mkdir -p "$HOME/.cursor" "$HOME/.agents/skills"
cat > "$T/reg-dotdot.json" <<JSON
{"version":1,"harnesses":[{"id":"grok-build","home":"~/.cursor","rulesHome":null,"skills":[{"link":"~/.cursor/../../escape-link","target":"~/.agents/skills"}],"mcp":[]}]}
JSON
R1C_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-dotdot.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>"$T/r1c.err" || R1C_RC=$?
expect_eq "R1-3 parent traversal link escaping HOME refused rc 2" "$R1C_RC" 2
expect_eq "R1-3 nothing written outside HOME" "$([ -e "$T/escape-link" ] || [ -L "$T/escape-link" ] && echo present || echo absent)" "absent"

fresh_sandbox
mkdir -p "$HOME/.claude" "$HOME/.agents/skills"
ln -s "$T/primary/AGENTS.md" "$HOME/.agents/skills/synced"
R1D_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>"$T/r1d.err" || R1D_RC=$?
expect_eq "R1-4 ordinary skill name resolving to AGENTS.md refused rc 2" "$R1D_RC" 2
expect_has "R1-4 stderr names rules file" "rules file" "$(cat "$T/r1d.err")"

fresh_sandbox
mkdir -p "$HOME/.gemini" "$HOME/.agents/skills" "$T/racebin"
for f in "$CLEANBIN"/*; do ln -sf "$f" "$T/racebin/$(basename "$f")"; done
rm -f "$T/racebin/node"
cat > "$T/racebin/node" <<SHIM
#!/usr/bin/env bash
"$CLEANBIN/mkdir" -p "$HOME/.gemini/config/skills"
exec "$CLEANBIN/node" "\$@"
SHIM
chmod +x "$T/racebin/node"
R1E_RC=0
R1E_OUT="$(PATH="$T/racebin" bash "$HL" --apply 2>&1)" || R1E_RC=$?
expect_eq "R1-5 concurrent directory at link destination exits 0" "$R1E_RC" 0
expect_has "R1-5 concurrent directory at destination is KEPT" "KEPT" "$R1E_OUT"
expect_eq "R1-5 symlink never created inside concurrent directory" "$([ -L "$HOME/.gemini/config/skills/skills" ] && echo inside || echo clean)" "clean"

fresh_sandbox
mkdir -p "$HOME/.cursor" "$HOME/.agents/skills" "$T/jqracebin"
for f in "$CLEANBIN"/*; do ln -sf "$f" "$T/jqracebin/$(basename "$f")"; done
rm -f "$T/jqracebin/jq"
cat > "$T/reg-mut.json" <<JSON
{"version":1,"harnesses":[{"id":"grok-build","home":"~/.cursor","rulesHome":null,"skills":[{"link":"~/.cursor/skills","target":"~/.agents/skills"}],"mcp":[]}]}
JSON
printf '0\n' > "$T/jq-count"
cat > "$T/jqracebin/jq" <<SHIM
#!/usr/bin/env bash
n=\$(( \$("$CLEANBIN/cat" "$T/jq-count") + 1 ))
printf '%s\n' "\$n" > "$T/jq-count"
if [ "\$n" -eq 1 ]; then
    printf 'corrupt-json\n' > "$T/reg-mut.json"
fi
exec "$CLEANBIN/jq" "\$@"
SHIM
chmod +x "$T/jqracebin/jq"
R1G_RC=0
R1G_OUT="$(PATH="$T/jqracebin" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-mut.json" bash "$T/primary/scripts/t3/harness-links.sh" --check 2>&1)" || R1G_RC=$?
expect_eq "R1-7 shim corrupted on-disk registry during run" "$(cat "$T/reg-mut.json")" "corrupt-json"
expect_eq "R1-7 registry mutated after initial read cannot spoof native paths OK" "$R1G_RC" 1
expect_has "R1-7 preflight-captured pair still reports missing skills link" "WARN grok-build:" "$R1G_OUT"

fresh_sandbox
mkdir -p "$HOME/.claude/skills" "$HOME/.agents/skills"
mkskill "$HOME/.agents/skills/synced"
run_hl --apply
rm -rf "$HOME/.agents/skills/synced"
ln -s "$HOME/.agents/skills/unvetted-gone" "$HOME/.claude/skills/unvetted-gone"
ln -s "$T/missing-foreign-skill" "$HOME/.claude/skills/foreign-gone"
run_hl --check
expect_eq "R1-9 dangling non-registry claude links fail --check with rc 1" "$HL_RC" 1
expect_has "R1-9 --check reports synced dangling link" "synced" "$HL_OUT"
expect_has "R1-9 --check reports unvetted dangling link" "unvetted-gone" "$HL_OUT"
expect_has "R1-9 --check reports foreign dangling link" "foreign-gone" "$HL_OUT"
run_hl --dry-run
expect_eq "R1-9 --dry-run never proposes WOULD-REMOVE on non-registry claude links" "$(grep -qF 'WOULD-REMOVE' <<< "$HL_OUT" && echo bad || echo kept)" "kept"
expect_has "R1-9 --dry-run reports WARN on non-registry dangling claude links" "WARN claude:" "$HL_OUT"
run_hl --apply
expect_eq "R1-9 --apply exits 0 on non-registry dangling claude links" "$HL_RC" 0
expect_has "R1-9 --apply reports WARN on non-registry dangling claude links" "WARN claude:" "$HL_OUT"
expect_eq "R1-9 --apply preserves non-registry approved dangling link" "$(readlink "$HOME/.claude/skills/synced" 2>/dev/null || echo removed)" "$HOME/.agents/skills/synced"
expect_eq "R1-9 --apply preserves non-registry unapproved dangling link" "$(readlink "$HOME/.claude/skills/unvetted-gone" 2>/dev/null || echo removed)" "$HOME/.agents/skills/unvetted-gone"
expect_eq "R1-9 --apply preserves foreign dangling link" "$(readlink "$HOME/.claude/skills/foreign-gone" 2>/dev/null || echo removed)" "$T/missing-foreign-skill"

fresh_sandbox
mkdir -p "$HOME/.claude/skills" "$HOME/.agents/skills"
mkskill "$HOME/.agents/skills/unvetted-skill"
ln -s "$HOME/.agents/skills/unvetted-skill" "$HOME/.claude/skills/unvetted-skill"
run_hl --dry-run
expect_eq "R1-10 --dry-run exits 0 on unapproved claude link" "$HL_RC" 0
expect_has "R1-10 --dry-run reports NEEDS-APPROVAL and C122 path" "C122-user-scope" "$HL_OUT"
expect_eq "R1-10 --dry-run never proposes WOULD-REMOVE for unapproved claude link" "$(grep -qF 'WOULD-REMOVE' <<< "$HL_OUT" && echo bad || echo kept)" "kept"
run_hl --apply
expect_eq "R1-10 --apply exits 0 on unapproved claude link" "$HL_RC" 0
expect_has "R1-10 --apply reports NEEDS-APPROVAL" "NEEDS-APPROVAL" "$HL_OUT"
expect_has "R1-10 --apply names C122-user-scope" "C122-user-scope" "$HL_OUT"
expect_eq "R1-10 --apply never prints REMOVED for unapproved claude link" "$(grep -qF 'REMOVED' <<< "$HL_OUT" && echo bad || echo kept)" "kept"
expect_eq "R1-10 unapproved claude skill link survives --apply" "$(readlink "$HOME/.claude/skills/unvetted-skill" 2>/dev/null || echo gone)" "$HOME/.agents/skills/unvetted-skill"
R110_DOC="$(PATH="$CLEANBIN" CLAUDE_DIR="$HOME/.claude" bash "$DOC" --no-color --only C122,C123 --root "$REPO_ROOT" 2>&1)"
expect_has "R1-10 C122 WARNs on surviving unapproved claude skill link" "WARN C122-user-scope:" "$R110_DOC"
expect_has "R1-10 C123 WARNs NEEDS-APPROVAL on unapproved skill" "WARN C123-harness-sources: claude: NEEDS-APPROVAL" "$R110_DOC"

fresh_sandbox
printf '%s\n%s\n' '{"skills":["synced"]}' '{"skills":["extra"]}' > "$T/stream-scope.json"
R1S_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_APPROVED_SCOPE="$T/stream-scope.json" bash "$T/primary/scripts/t3/harness-links.sh" --check >/dev/null 2>&1 || R1S_RC=$?
expect_eq "R1-13 multi-object JSON stream in approved scope refused rc 2" "$R1S_RC" 2
printf '%s\n' '{"skills":["synced"],"agentsOnlySkills":false}' > "$T/false-scope.json" || exit 1
R1F_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_APPROVED_SCOPE="$T/false-scope.json" bash "$T/primary/scripts/t3/harness-links.sh" --check >/dev/null 2>"$T/r1f.err" || R1F_RC=$?
expect_eq "R1-13 agentsOnlySkills false (not an array) refused rc 2" "$R1F_RC" 2
expect_has "R1-13 agentsOnlySkills false is refused as a malformed scope file" "malformed approved user scope file" "$(cat "$T/r1f.err")"

fresh_sandbox
printf 'SPARE=99999999999999999999\n' > "$T/huge-manifest.sh"
R1M_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_MANIFEST="$T/huge-manifest.sh" bash "$T/primary/scripts/t3/harness-links.sh" --check >/dev/null 2>&1 || R1M_RC=$?
expect_eq "R1-14 oversized SPARE integer refused rc 2" "$R1M_RC" 2

fresh_sandbox
mkdir -p "$HOME/.claude"
mkskill "$HOME/.agents/skills/unvetted-skill"
run_upd --only harness_links
expect_eq "R1-15 updater exits 0" "$UPD_RC" 0
expect_has "R1-15 updater output includes NEEDS-APPROVAL" "NEEDS-APPROVAL" "$UPD_OUT"
expect_has "R1-15 updater summary notes warnings" "no links changed; see warnings above" "$UPD_OUT"
expect_eq "R1-15 updater does not claim all linked when NEEDS-APPROVAL warning fired" "$(grep -qF 'every set-up harness home already linked' <<< "$UPD_OUT" && echo bad || echo clean)" "clean"

fresh_sandbox
DOC_MISS_OUT="$(PATH="$CLEANBIN" HIMMEL_DOCTOR_HARNESS_LINKS="$T/no-such-helper.sh" CLAUDE_DIR="$HOME/.claude" bash "$DOC" --no-color --only C123 --root "$REPO_ROOT" 2>&1)"
expect_has "R1-16 missing helper emits INFO C123-harness-sources" "INFO C123-harness-sources" "$DOC_MISS_OUT"

fresh_sandbox
ln -s "$T/no-such-gemini" "$HOME/.gemini"
b_dang="$(backstop_probe)"
expect_eq "R1-20 dangling ~/.gemini symlink does not trigger updater backstop" "$(grep -qF 'antigravity user-scope hook backstop' <<< "$b_dang" && echo fired || echo skipped)" "skipped"

fresh_sandbox
ln -s "$T/home" "$T/sym-home-slash"
HOME="$T/sym-home-slash/" run_hl --apply
expect_eq "R1-21 trailing-slash symlinked HOME refused rc 2" "$HL_RC" 2
rm -f "$T/sym-home-slash"

echo "== R2 regressions: delimiter-free pairs, O_NOFOLLOW parents, newline symlinks, and stderr =="
fresh_sandbox
mkdir -p "$HOME/.cursor" "$HOME/.agents/skills"
cat > "$T/reg-tab.json" <<'JSON'
{"version":1,"harnesses":[{"id":"grok-build","home":"~/.cursor","rulesHome":null,"skills":[{"link":"~/.cursor/tab\tlink","target":"~/.agents/skills"}],"mcp":[]}]}
JSON
R2A_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-tab.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>"$T/r2a.err" || R2A_RC=$?
expect_eq "R2-1 tab in registry link path applies cleanly rc 0" "$R2A_RC" 0
expect_eq "R2-1 tab-containing link destination created without TSV split" "$(readlink "$HOME/.cursor/tab"$'\t'"link" 2>/dev/null || echo none)" "$HOME/.agents/skills"

fresh_sandbox
mkdir -p "$HOME/.claude" "$HOME/.gemini" "$T/outside-gem" "$T/pnodebin"
mkskill "$HOME/.agents/skills/synced"
for f in "$CLEANBIN"/*; do ln -sf "$f" "$T/pnodebin/$(basename "$f")"; done
rm -f "$T/pnodebin/node"
printf '0\n' > "$T/node-count"
cat > "$T/pnodebin/node" <<SHIM
#!/usr/bin/env bash
n=\$(( \$("$CLEANBIN/cat" "$T/node-count") + 1 ))
printf '%s\n' "\$n" > "$T/node-count"
"$CLEANBIN/node" "\$@"
rc=\$?
if [ "\$n" -eq 1 ]; then
    "$CLEANBIN/rm" -rf "$HOME/.gemini"
    "$CLEANBIN/ln" -s "$T/outside-gem" "$HOME/.gemini"
fi
exit "\$rc"
SHIM
chmod +x "$T/pnodebin/node"
R2C_RC=0
PATH="$T/pnodebin" bash "$HL" --apply >/dev/null 2>"$T/r2c.err" || R2C_RC=$?
expect_eq "R2-3 shim swapped parent to symlink" "$([ -L "$HOME/.gemini" ] && echo swapped || echo no)" "swapped"
expect_eq "R2-3 parent swapped to symlink after preflight refused rc 2" "$R2C_RC" 2
expect_has "R2-3 stderr names symlink failure for antigravity path" ".gemini/config/skills" "$(cat "$T/r2c.err")"
expect_eq "R2-3 symlink never created inside swapped outside directory" "$([ -e "$T/outside-gem/config/skills" ] || [ -L "$T/outside-gem/config/skills" ] && echo leaked || echo clean)" "clean"

fresh_sandbox
mkdir -p "$HOME/.claude/skills" "$HOME/.agents/skills"
ln -s "$HOME/.agents/skills/missing-leaf" "$HOME/.agents/skills/synced"
ln -s "$HOME/.agents/skills/synced" "$HOME/.claude/skills/synced"
run_hl --check
expect_eq "R2-4 source skill that is itself a dangling symlink fails --check rc 1" "$HL_RC" 1

fresh_sandbox
mkdir -p "$HOME/.claude/skills" "$HOME/.agents/skills"
ln -s "$HOME/.agents/skills/synced"$'\n' "$HOME/.claude/skills/synced"
run_hl --apply
expect_eq "R2-5 --apply exits 0" "$HL_RC" 0
expect_eq "R2-5 foreign symlink target with trailing newline is preserved" "$([ -L "$HOME/.claude/skills/synced" ] && echo kept || echo deleted)" "kept"

fresh_sandbox
mkdir -p "$T/nonodebin"
for f in "$CLEANBIN"/*; do
    [ "$(basename "$f")" = "node" ] && continue
    ln -sf "$f" "$T/nonodebin/$(basename "$f")"
done
R2G_RC=0
PATH="$T/nonodebin" bash "$HL" --check >/dev/null 2>&1 || R2G_RC=$?
expect_eq "R2-7 --check succeeds without node on PATH" "$R2G_RC" 0

fresh_sandbox
cat > "$T/mixed-hl.sh" <<'SHIM'
#!/usr/bin/env bash
echo "INFO claude: not set up"
echo "harness-links: fatal boom on stderr" >&2
exit 2
SHIM
chmod +x "$T/mixed-hl.sh"
DOC_MIX_OUT="$(PATH="$CLEANBIN" HIMMEL_DOCTOR_HARNESS_LINKS="$T/mixed-hl.sh" CLAUDE_DIR="$HOME/.claude" bash "$DOC" --no-color --only C123 --root "$REPO_ROOT" 2>&1)"
expect_has "R2-9 C123 emits WARN C123-harness-sources" "WARN C123-harness-sources" "$DOC_MIX_OUT"
expect_has "R2-9 C123 includes rc=2" "rc=2" "$DOC_MIX_OUT"
expect_has "R2-9 C123 reports helper stderr rather than earlier stdout line" "fatal boom on stderr" "$DOC_MIX_OUT"

echo "== R3 regressions: JSON NUL/LF, process-sub jq status, rc=1 stderr, trailing-slash rules =="
fresh_sandbox
mkdir -p "$HOME/.cursor" "$HOME/.agents/skills"
cat > "$T/reg-nul.json" <<'JSON'
{"version":1,"harnesses":[{"id":"grok-build","home":"~/.cursor","rulesHome":null,"skills":[{"link":"~/.cursor/good\u0000bad","target":"~/.agents/skills"}],"mcp":[]}]}
JSON
R3A_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-nul.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>"$T/r3a.err" || R3A_RC=$?
expect_eq "R3-1 JSON NUL in registry path refused rc 2" "$R3A_RC" 2
expect_eq "R3-1 truncated link path never created" "$([ -e "$HOME/.cursor/good" ] || [ -L "$HOME/.cursor/good" ] && echo created || echo clean)" "clean"

fresh_sandbox
mkdir -p "$HOME/.cursor" "$HOME/.agents/skills"
cat > "$T/reg-lf.json" <<'JSON'
{"version":1,"harnesses":[{"id":"grok-build","home":"~/.cursor","rulesHome":null,"skills":[{"link":"~/.cursor/skills\n","target":"~/.agents/skills"}],"mcp":[]}]}
JSON
R3B_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-lf.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>"$T/r3b.err" || R3B_RC=$?
expect_eq "R3-2 trailing LF in registry path refused rc 2" "$R3B_RC" 2
expect_eq "R3-2 stripped link path never created" "$([ -e "$HOME/.cursor/skills" ] || [ -L "$HOME/.cursor/skills" ] && echo created || echo clean)" "clean"

fresh_sandbox
mkdir -p "$HOME/.cursor" "$HOME/.agents/skills" "$T/jqfailbin"
for f in "$CLEANBIN"/*; do ln -sf "$f" "$T/jqfailbin/$(basename "$f")"; done
rm -f "$T/jqfailbin/jq"
printf '0\n' > "$T/jqf-count"
cat > "$T/jqfailbin/jq" <<SHIM
#!/usr/bin/env bash
n=\$(( \$("$CLEANBIN/cat" "$T/jqf-count") + 1 ))
printf '%s\n' "\$n" > "$T/jqf-count"
if [ "\$n" -eq 6 ]; then
    exit 5
fi
exec "$CLEANBIN/jq" "\$@"
SHIM
chmod +x "$T/jqfailbin/jq"
R3C_RC=0
PATH="$T/jqfailbin" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-tab.json" bash "$T/primary/scripts/t3/harness-links.sh" --check >/dev/null 2>"$T/r3c.err" || R3C_RC=$?
expect_eq "R3-3 shim reached pair-extraction jq call" "$(cat "$T/jqf-count")" "6"
expect_eq "R3-3 failed jq pair extraction aborts with rc 2 instead of spoofing OK" "$R3C_RC" 2
expect_has "R3-3 stderr names cannot read skill pairs" "cannot read skill pairs" "$(cat "$T/r3c.err")"

fresh_sandbox
cat > "$T/rc1-stderr-hl.sh" <<'SHIM'
#!/usr/bin/env bash
echo "harness-links: check failed with stderr only" >&2
exit 1
SHIM
chmod +x "$T/rc1-stderr-hl.sh"
DOC_RC1_OUT="$(PATH="$CLEANBIN" HIMMEL_DOCTOR_HARNESS_LINKS="$T/rc1-stderr-hl.sh" CLAUDE_DIR="$HOME/.claude" bash "$DOC" --no-color --only C123 --root "$REPO_ROOT" 2>&1)"
expect_has "R3-6 C123 emits WARN when helper exits 1 with stderr only" "WARN C123-harness-sources" "$DOC_RC1_OUT"
expect_has "R3-6 C123 includes stderr diagnostic on silent-stdout rc=1" "check failed with stderr only" "$DOC_RC1_OUT"

fresh_sandbox
mkdir -p "$HOME/.cursor"
cat > "$T/reg-rules-slash.json" <<JSON
{"version":1,"harnesses":[{"id":"grok-build","home":"~/.cursor","rulesHome":null,"skills":[{"link":"~/.cursor/skills","target":"$T/primary/AGENTS.md/"}],"mcp":[]}]}
JSON
R3G_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-rules-slash.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>"$T/r3g.err" || R3G_RC=$?
expect_eq "R3-7 trailing slash on AGENTS.md/ refused rc 2" "$R3G_RC" 2
expect_has "R3-7 stderr names rules file" "rules file" "$(cat "$T/r3g.err")"

echo "== R4 regressions: hermetic python3, pre-canonicalization newline check, unit-separator filter =="
if command -v python3 >/dev/null 2>&1; then
    expect_eq "R4-1 hermetic CLEANBIN includes python3 for non-procfs hosts" "$([ -x "$CLEANBIN/python3" ] && echo present || echo missing)" "present"
fi

fresh_sandbox
mkdir -p "$T/nlhome" "$T/nlhome"$'\n'"/.gemini"
HOME="$T/nlhome"$'\n' run_hl --apply
expect_eq "R4-2 trailing newline in existing HOME directory refused rc 2" "$HL_RC" 2
expect_eq "R4-2 stripped sibling HOME never written" "$([ -e "$T/nlhome/.gemini" ] && echo leaked || echo clean)" "clean"

fresh_sandbox
mkdir -p "$HOME/.cursor" "$HOME/.agents/skills"
cat > "$T/reg-us.json" <<'JSON'
{"version":1,"harnesses":[{"id":"grok-build","home":"~/.cursor","rulesHome":null,"skills":[{"link":"~/.cursor/bad\u001flink","target":"~/.agents/skills"}],"mcp":[]}]}
JSON
R4C_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-us.json" bash "$T/primary/scripts/t3/harness-links.sh" --check >/dev/null 2>"$T/r4c.err" || R4C_RC=$?
expect_eq "R4-3 unit-separator control byte in registry path refused rc 2" "$R4C_RC" 2

fresh_sandbox
mkdir -p "$HOME/.cursor"
cat > "$T/reg-id-lf.json" <<'JSON'
{"version":1,"harnesses":[{"id":"grok-build\n","home":"~/.cursor","rulesHome":null,"skills":[],"mcp":[]}]}
JSON
R5A_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-id-lf.json" bash "$T/primary/scripts/t3/harness-links.sh" --check >/dev/null 2>"$T/r5a.err" || R5A_RC=$?
expect_eq "R5-1 trailing LF in harness id refused rc 2" "$R5A_RC" 2

printf '%s\n' '{"skills":["synced\n"]}' > "$T/lf-scope.json"
R5B_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_APPROVED_SCOPE="$T/lf-scope.json" bash "$T/primary/scripts/t3/harness-links.sh" --check >/dev/null 2>"$T/r5b.err" || R5B_RC=$?
expect_eq "R5-2 trailing LF in approved skill name refused rc 2" "$R5B_RC" 2

echo "== R6-agents: a claude registry row naming an agentsOnlySkills name is neither linked nor reported =="
fresh_sandbox
mkdir -p "$HOME/.claude/skills" "$T/primary/reg-skills"
mkskill "$T/primary/reg-skills/deep-research"
printf '%s\n' "{\"version\":1,\"harnesses\":[{\"id\":\"claude\",\"home\":\"~/.claude\",\"rulesHome\":\"~/.claude\",\"skills\":[{\"link\":\"~/.claude/skills/deep-research\",\"target\":\"$T/primary/reg-skills/deep-research\"}],\"mcp\":[]}]}" > "$T/reg-agents-only.json" || exit 1
R6A_RC=0
R6A_OUT="$(PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-agents-only.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply 2>&1)" || R6A_RC=$?
expect_eq "R6-agents --apply exits 0" "$R6A_RC" 0
expect_eq "R6-agents registry row is not linked" "$([ -e "$HOME/.claude/skills/deep-research" ] || [ -L "$HOME/.claude/skills/deep-research" ] && echo linked || echo absent)" "absent"
expect_eq "R6-agents registry row is not NEEDS-APPROVAL" "$(grep -c 'NEEDS-APPROVAL' <<< "$R6A_OUT")" "0"

echo "== R6 regressions: registry-target own links and missing targets on --apply, --check and C123 =="
fresh_sandbox
mkdir -p "$HOME/.claude/skills" "$T/primary/reg-skills"
mkskill "$T/primary/reg-skills/synced"
mkskill "$T/primary/reg-skills/unvetted-reg"
mkskill "$HOME/.agents/skills/unvetted-reg"
cat > "$T/reg-claude-own.json" <<JSON
{"version":1,"harnesses":[{"id":"claude","home":"~/.claude","rulesHome":"~/.claude","skills":[{"link":"~/.claude/skills/synced","target":"$T/primary/reg-skills/synced"},{"link":"~/.claude/skills/unvetted-reg","target":"$T/primary/reg-skills/unvetted-reg"},{"link":"~/.claude/skills/unvetted-nested/SKILL.md","target":"$T/primary/reg-skills/unvetted-reg/SKILL.md"}],"mcp":[]}]}
JSON
R62A_RC=0
R62A_OUT="$(PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-claude-own.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply 2>&1)" || R62A_RC=$?
expect_eq "R6-2a registry-declared claude link applies rc 0" "$R62A_RC" 0
expect_eq "R6-2a approved registry claude link points to registry target" "$(readlink "$HOME/.claude/skills/synced" 2>/dev/null || echo none)" "$T/primary/reg-skills/synced"
expect_eq "R6-2a unapproved registry claude skill is not linked" "$([ -e "$HOME/.claude/skills/unvetted-reg" ] || [ -L "$HOME/.claude/skills/unvetted-reg" ] && echo linked || echo absent)" "absent"
expect_eq "R6-2a nested unapproved registry claude skill dir is not created" "$([ -e "$HOME/.claude/skills/unvetted-nested" ] || [ -L "$HOME/.claude/skills/unvetted-nested" ] && echo created || echo absent)" "absent"
expect_eq "R6-2a duplicate unapproved skill across registry and shared skills reported once" "$(grep -cF 'NEEDS-APPROVAL claude: unvetted-reg' <<< "$R62A_OUT" || true)" "1"
expect_has "R6-2a nested unapproved registry claude skill prints NEEDS-APPROVAL" "NEEDS-APPROVAL claude: unvetted-nested" "$R62A_OUT"
rm -rf "$T/primary/reg-skills/synced"
ln -s "$T/missing-other" "$HOME/.claude/skills/non-reg-dangling"
R62B_RC=0
R62B_OUT="$(PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-claude-own.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply 2>&1)" || R62B_RC=$?
expect_eq "R6-2b dangling sweep with registry own link exits 0" "$R62B_RC" 0
expect_has "R6-2b dangling sweep removes registry own link" "REMOVED claude: ~/.claude/skills/synced" "$R62B_OUT"
expect_eq "R6-2b registry own dangling link removed from disk" "$([ -L "$HOME/.claude/skills/synced" ] && echo present || echo removed)" "removed"
expect_has "R6-2b non-registry dangling link reported with WARN" "WARN claude: KEPT dangling skills link ~/.claude/skills/non-reg-dangling" "$R62B_OUT"
expect_eq "R6-2b non-registry dangling link kept on disk" "$(readlink "$HOME/.claude/skills/non-reg-dangling" 2>/dev/null || echo removed)" "$T/missing-other"
rm -f "$HOME/.claude/skills/non-reg-dangling"
cat > "$T/hl-reg-wrap.sh" <<SHIM
#!/usr/bin/env bash
exec env HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-claude-own.json" bash "$T/primary/scripts/t3/harness-links.sh" "\$@"
SHIM
chmod +x "$T/hl-reg-wrap.sh"
R62C_DOC="$(PATH="$CLEANBIN" HIMMEL_DOCTOR_HARNESS_LINKS="$T/hl-reg-wrap.sh" CLAUDE_DIR="$HOME/.claude" bash "$DOC" --no-color --only C123 --root "$REPO_ROOT" 2>&1)"
expect_has "R6-2c C123 missing registry target uses restore-target remedy" "restore the missing skill target" "$R62C_DOC"
expect_has "R6-2c C123 reports NEEDS-APPROVAL for unapproved registry skill" "NEEDS-APPROVAL (not on scripts/lib/approved-user-scope.json): unvetted-reg, unvetted-nested" "$R62C_DOC"

fresh_sandbox
mkdir -p "$HOME/.cursor" "$HOME/.agents/skills"
cat > "$T/reg-claude-whole.json" <<'JSON'
{"version":1,"harnesses":[{"id":"grok-build","home":"~/.cursor","rulesHome":null,"skills":[{"link":"~/.cursor/skills","target":"~/.agents/skills"}],"mcp":[]},{"id":"claude","home":"~/.claude","rulesHome":"~/.claude","skills":[{"link":"~/.claude/skills","target":"~/.agents/skills"}],"mcp":[]}]}
JSON
R62D_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-claude-whole.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>"$T/r62d.err" || R62D_RC=$?
expect_eq "R6-2d whole-directory claude skills link refused in preflight rc 2" "$R62D_RC" 2
expect_eq "R6-2d preflight refusal writes no earlier harness link" "$([ -e "$HOME/.cursor/skills" ] || [ -L "$HOME/.cursor/skills" ] && echo leaked || echo clean)" "clean"

fresh_sandbox
mkdir -p "$T3CODE_HOME/userdata/providers/antigravity"
run_hl --apply
expect_eq "R6-3a --apply with antigravity set up and no shared skills dir exits 0" "$HL_RC" 0
expect_eq "R6-3a --apply creates neither ~/.gemini nor dangling skills link when target missing" "$([ -e "$HOME/.gemini" ] || [ -L "$HOME/.gemini" ] && echo created || echo absent)" "absent"
run_hl --check
expect_eq "R6-3a --check exits 0 when no link exists and ~/.agents/skills is absent" "$HL_RC" 0
run_c123
expect_has "R6-3a C123 reports OK when no link exists and ~/.agents/skills is absent" "OK   C123-harness-sources: antigravity:" "$DOC_OUT"

fresh_sandbox
mkdir -p "$HOME/.gemini/config"
ln -s "$HOME/.agents/skills" "$HOME/.gemini/config/skills"
run_hl --check
expect_eq "R6-3b --check exits 1 when own antigravity link points at missing ~/.agents/skills" "$HL_RC" 1
expect_has "R6-3b --check WARNs on dangling own antigravity link" "WARN antigravity:" "$HL_OUT"
run_c123
expect_has "R6-3b C123 WARNs on dangling own antigravity link" "WARN C123-harness-sources: antigravity:" "$DOC_OUT"
run_hl --apply
expect_eq "R6-3b --apply exits 0 and reports WARN on dangling own antigravity link" "$HL_RC" 0
expect_has "R6-3b --apply WARNs on dangling own antigravity link" "WARN antigravity:" "$HL_OUT"
expect_eq "R6-3b dangling own antigravity link is not deleted by --apply" "$(readlink "$HOME/.gemini/config/skills" 2>/dev/null || echo removed)" "$HOME/.agents/skills"

fresh_sandbox
mkdir -p "$HOME/.gemini/config"
mkskill "$HOME/.agents/skills/synced"
ln -s "$T/no-such-foreign-target" "$HOME/.gemini/config/skills"
run_hl --check
expect_eq "R6-3c --check exits 1 when kept foreign antigravity link points at missing target" "$HL_RC" 1
expect_has "R6-3c --check WARNs on KEPT dangling foreign antigravity link" "WARN antigravity: KEPT" "$HL_OUT"
run_c123
expect_has "R6-3c C123 WARNs on KEPT dangling foreign antigravity link" "WARN C123-harness-sources: antigravity: KEPT" "$DOC_OUT"
run_hl --apply
expect_eq "R6-3c --apply keeps dangling foreign antigravity link and WARNs" "$HL_RC" 0
expect_has "R6-3c --apply WARNs on KEPT dangling foreign antigravity link" "WARN antigravity: KEPT" "$HL_OUT"
expect_eq "R6-3c dangling foreign antigravity link preserved" "$(readlink "$HOME/.gemini/config/skills" 2>/dev/null || echo removed)" "$T/no-such-foreign-target"

fresh_sandbox
mkdir -p "$HOME/.cursor"
cat > "$T/reg-missing-tgt.json" <<JSON
{"version":1,"harnesses":[{"id":"grok-build","home":"~/.cursor","rulesHome":null,"skills":[{"link":"~/.cursor/skills","target":"$T/primary/no-such-skills"}],"mcp":[]}]}
JSON
R63D_RC=0
R63D_OUT="$(PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-missing-tgt.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply 2>&1)" || R63D_RC=$?
expect_eq "R6-3d other harness --apply exits 0 on missing registry target" "$R63D_RC" 0
expect_eq "R6-3d other harness --apply does not create link to missing target" "$([ -e "$HOME/.cursor/skills" ] || [ -L "$HOME/.cursor/skills" ] && echo created || echo absent)" "absent"
expect_has "R6-3d other harness --apply WARNs on missing registry target" "WARN grok-build:" "$R63D_OUT"
R63E_RC=0
R63E_OUT="$(PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-missing-tgt.json" bash "$T/primary/scripts/t3/harness-links.sh" --check 2>&1)" || R63E_RC=$?
expect_eq "R6-3d other harness --check exits 1 on missing registry target" "$R63E_RC" 1
expect_has "R6-3d other harness --check WARNs on missing registry target" "WARN grok-build:" "$R63E_OUT"

echo "== R7 regressions: a leaf swapped between the owned-link check and its removal survives =="
cat > "$T/swap-hook.js" <<'JS'
const fs = require("fs");
if (process.env.HL_SWAP_NO_PROC === "1") {
    const ex = fs.existsSync;
    fs.existsSync = (p) => (p === "/proc/self/fd" ? false : ex(p));
}
const want = process.env.HL_SWAP_LEAF || "";
if (want) {
    const rl = fs.readlinkSync;
    let done = false;
    fs.readlinkSync = function (p, ...rest) {
        const r = rl.call(fs, p, ...rest);
        if (!done && String(p).endsWith("/" + want)) {
            done = true;
            fs.unlinkSync(p);
            if (process.env.HL_SWAP_KIND === "dir") {
                fs.mkdirSync(p);
                fs.writeFileSync(p + "/keep", "operator\n");
            } else {
                fs.writeFileSync(p, "operator\n");
            }
        }
        return r;
    };
}
const thirdKind = process.env.HL_SWAP_THIRD || "0";
if (want && thirdKind !== "0") {
    const ls = fs.lstatSync;
    let third = false;
    fs.lstatSync = function (p, ...rest) {
        const r = ls.call(fs, p, ...rest);
        const s = String(p);
        if (!third && s.includes("/.himmel-unlink-")) {
            third = true;
            const leafPath = s.slice(0, s.lastIndexOf("/") + 1) + want;
            if (thirdKind === "dir") fs.mkdirSync(leafPath);
            else fs.writeFileSync(leafPath, "third\n");
        }
        return r;
    };
}
JS
mkdir -p "$T/pyhook"
cat > "$T/pyhook/sitecustomize.py" <<'PY'
import os
_want = os.environ.get("HL_SWAP_LEAF", "")
if _want:
    _rl = os.readlink
    _done = [False]
    def _readlink(path, *a, **k):
        r = _rl(path, *a, **k)
        if not _done[0] and (path == _want or str(path).endswith("/" + _want)):
            _done[0] = True
            dfd = k.get("dir_fd")
            os.unlink(path, dir_fd=dfd)
            name = path
            if os.environ.get("HL_SWAP_KIND") == "dir":
                os.mkdir(path, dir_fd=dfd)
                dfd = os.open(path, os.O_RDONLY | os.O_DIRECTORY, dir_fd=dfd)
                name = "keep"
            fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644, dir_fd=dfd)
            os.write(fd, b"operator\n")
            os.close(fd)
            if name == "keep":
                os.close(dfd)
        return r
    os.readlink = _readlink
_third_kind = os.environ.get("HL_SWAP_THIRD", "0")
if _want and _third_kind != "0":
    _ls = os.lstat
    _third = [False]
    def _lstat(path, *a, **k):
        r = _ls(path, *a, **k)
        if not _third[0] and str(path).startswith(".himmel-unlink-"):
            _third[0] = True
            if _third_kind == "dir":
                os.mkdir(_want, dir_fd=k.get("dir_fd"))
                return r
            fd = os.open(_want, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644, dir_fd=k.get("dir_fd"))
            os.write(fd, b"third\n")
            os.close(fd)
        return r
    os.lstat = _lstat
PY
run_swap() {
    HL_OUT=""
    HL_RC=0
    HL_OUT="$(PATH="$CLEANBIN" NODE_OPTIONS="--require=$T/swap-hook.js" PYTHONPATH="$T/pyhook" HL_SWAP_LEAF="$1" HL_SWAP_KIND="$2" HL_SWAP_NO_PROC="$3" HL_SWAP_THIRD="${4:-0}" bash "$HL" --apply 2>&1)" || HL_RC=$?
}
spare_sandbox_with_own_link() {
    fresh_sandbox
    mkdir -p "$HOME/.gemini/config"
    for i in 1 2 3 4 5 6 7 8 9 10; do
        mkskill "$HOME/.agents/skills/skill-$i"
    done
    ln -s "$HOME/.agents/skills" "$HOME/.gemini/config/skills"
}
quarantine_left() {
    local n=0 f
    for f in "$HOME/.gemini/config"/.himmel-unlink-*; do
        if [ -e "$f" ] || [ -L "$f" ]; then n=$((n + 1)); fi
    done
    echo "$n"
}
quarantine_content() {
    local f
    for f in "$HOME/.gemini/config"/.himmel-unlink-*; do
        if [ -f "$f" ] && [ ! -L "$f" ]; then cat "$f"; fi
    done
}
third_writer_rows() {
    local tag="$1" no_proc="$2"
    spare_sandbox_with_own_link
    run_swap skills file "$no_proc" 1
    expect_eq "$tag: --apply exits 0 when a third writer re-creates the leaf during restore" "$HL_RC" 0
    expect_eq "$tag: the third writer's file at the leaf is not replaced" "$(cat "$HOME/.gemini/config/skills" 2>/dev/null || echo removed)" "third"
    expect_eq "$tag: the swapped operator file is kept under the quarantine name" "$(quarantine_content)" "operator"
    expect_has "$tag: the kept quarantine name is reported on stderr" "changed during removal; it is kept as .himmel-unlink-" "$HL_OUT"
}
third_writer_dir_rows() {
    local tag="$1" no_proc="$2" f kept=""
    spare_sandbox_with_own_link
    run_swap skills dir "$no_proc" dir
    expect_eq "$tag: --apply exits 0 when a third writer makes an empty directory at the leaf during restore" "$HL_RC" 0
    expect_eq "$tag: the third writer's empty directory is not replaced" "$([ -d "$HOME/.gemini/config/skills" ] && [ ! -e "$HOME/.gemini/config/skills/keep" ] && echo empty-dir || echo replaced)" "empty-dir"
    for f in "$HOME/.gemini/config"/.himmel-unlink-*; do
        if [ -f "$f/keep" ]; then kept="$(cat "$f/keep")"; fi
    done
    expect_eq "$tag: the swapped operator directory is kept under the quarantine name" "$kept" "operator"
    expect_has "$tag: the kept quarantine name is reported on stderr" "changed during removal; it is kept as .himmel-unlink-" "$HL_OUT"
}

spare_sandbox_with_own_link
run_swap skills file 0
expect_eq "R7-1 node: --apply exits 0 when the leaf is swapped after the check" "$HL_RC" 0
expect_eq "R7-1 node: the operator file swapped in after the check survives" "$(cat "$HOME/.gemini/config/skills" 2>/dev/null || echo removed)" "operator"
expect_has "R7-1 node: the swapped leaf is reported KEPT" "KEPT ~/.gemini/config/skills" "$HL_OUT"
expect_eq "R7-1 node: no quarantine name is left behind" "$(quarantine_left)" 0

spare_sandbox_with_own_link
run_swap skills dir 0
expect_eq "R7-2 node: --apply exits 0 when the leaf is swapped for a directory" "$HL_RC" 0
expect_eq "R7-2 node: the operator directory swapped in after the check survives" "$(cat "$HOME/.gemini/config/skills/keep" 2>/dev/null || echo removed)" "operator"
expect_eq "R7-2 node: no quarantine name is left behind" "$(quarantine_left)" 0

third_writer_rows "R7-5 node" 0
third_writer_dir_rows "R7-7 node" 0

if command -v python3 >/dev/null 2>&1; then
    spare_sandbox_with_own_link
    run_swap skills file 1
    expect_eq "R7-3 python: --apply exits 0 when the leaf is swapped after the check" "$HL_RC" 0
    expect_eq "R7-3 python: the operator file swapped in after the check survives" "$(cat "$HOME/.gemini/config/skills" 2>/dev/null || echo removed)" "operator"
    expect_has "R7-3 python: the swapped leaf is reported KEPT" "KEPT ~/.gemini/config/skills" "$HL_OUT"
    expect_eq "R7-3 python: no quarantine name is left behind" "$(quarantine_left)" 0

    spare_sandbox_with_own_link
    run_swap "" file 1
    expect_eq "R7-4 python: --apply removes the own link with no swap" "$HL_RC|$([ -e "$HOME/.gemini/config/skills" ] || [ -L "$HOME/.gemini/config/skills" ] && echo present || echo absent)" "0|absent"
    expect_has "R7-4 python: the removal is reported" "REMOVED own link" "$HL_OUT"
    expect_eq "R7-4 python: no quarantine name is left behind" "$(quarantine_left)" 0

    third_writer_rows "R7-6 python" 1
    third_writer_dir_rows "R7-8 python" 1
fi

echo "== S-LIST and S-GATE: chokepoint seams for harness-links.sh =="
CHOKEPOINTS="$REPO_ROOT/scripts/chokepoints.json"
CSG_LIB="$REPO_ROOT/scripts/lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
. "$CSG_LIB" || { bad "cannot load $CSG_LIB"; exit 1; }
HL_KEY="scripts/t3/harness-links.sh"
HL_SEAMS="HIMMEL_PRIMARY_ROOT T3_HL_APPROVED_SCOPE T3_HL_MANIFEST T3_HL_REGISTRY"
got="$(jq -r --arg k "$HL_KEY" '.[$k].seam_env_vars // [] | sort | join(" ")' "$CHOKEPOINTS" 2>/dev/null)"
expect_eq "S-LIST hl: $HL_KEY equals the fixed list" "$got" "$HL_SEAMS"
if [ -f "$HL" ]; then
    scan="$(grep -ohE '\$\{(T3_HL_|HIMMEL_PRIMARY_ROOT)[A-Z_]*' "$HL")"; rc_scan=$?
else
    scan=""; rc_scan=1
fi
expect_eq "S-LIST hl: scan read harness-links.sh and matched" "$rc_scan" 0
missing=""
while IFS= read -r n; do
    [ -n "$n" ] || continue
    case " $got " in *" $n "*) ;; *) missing="$missing $n" ;; esac
done <<< "$(printf '%s\n' "$scan" | sed 's/^.*\${//' | sort -u)"
expect_eq "S-LIST hl: every seam read by harness-links.sh is registered" "$missing" ""
got_csg="$(_csg_registry_seams "$CHOKEPOINTS" "$HL_KEY" 2>/dev/null | tr ' ' '\n' | sort | tr '\n' ' ')"
expect_eq "S-GATE hl: _csg_registry_seams $HL_KEY equals the fixed list" "${got_csg% }" "$HL_SEAMS"
for n in $HL_SEAMS; do
    out="$(unset "$n"; env -0 > "$T/csg-base"; export "$n=x"; _csg_verdict "$T/csg-base" "$T" "$T" "$HL_SEAMS")"; rc=$?
    expect_eq "S-GATE hl: $n set after launch is refused by name" "$rc|$out" "1|$n"
    out="$(export "$n=x"; env -0 > "$T/csg-base"; _csg_verdict "$T/csg-base" "$T" "$T" "$HL_SEAMS")"; rc=$?
    expect_eq "S-GATE hl: $n equal to the launch value is allowed" "$rc|$out" "0|"
done

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
