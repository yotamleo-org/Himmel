#!/usr/bin/env bash
# scripts/t3/test-harness-links.sh - hermetic sandbox suite for scripts/t3/harness-links.sh,
# scripts/t3/harness-setup.sh, the harness_links step of scripts/himmel-update.sh, and C123.
# Rows L1 through L8c plus S-LIST and S-GATE; uses a mktemp sandbox for HOME and T3CODE_HOME,
# never touching the live home.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$HERE/../.." && pwd -P)"
HL="$HERE/harness-links.sh"
HS="$HERE/harness-setup.sh"
UPD="$REPO_ROOT/scripts/himmel-update.sh"
DOC="$REPO_ROOT/scripts/himmel-doctor.sh"

T="$(mktemp -d "${TMPDIR:-/tmp}/t3hl.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)"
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
mkdir -p "$CLEANBIN"
for tool in bash sh git jq node sed awk grep sort tr wc cut head tail cat date mktemp mkdir dirname basename uname cp rm mv chmod ln readlink cksum sha256sum shasum find env id; do
    tp="$(command -v "$tool" 2>/dev/null || true)"
    [ -n "$tp" ] && ln -sf "$tp" "$CLEANBIN/$tool" 2>/dev/null
done

fresh_sandbox() {
    rm -rf "${T:?}/home" "${T:?}/t3" "${T:?}/cache"
    mkdir -p "$T/home" "$T/t3" "$T/cache"
    export HOME="$T/home"
    export T3CODE_HOME="$T/t3"
    export HIMMELCTL_CACHE_DIR="$T/cache"
    export CLAUDE_CONFIG_DIR="$T/home/.claude"
}

mkskill() {
    mkdir -p "$1"
    printf '# skill\n' > "$1/SKILL.md"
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
    mkdir -p "$dst/scripts/t3" "$dst/scripts/lib" "$dst/scripts/antigravity" "$dst/scripts/hooks"
    git init --quiet "$dst"
    git -C "$dst" config user.email "test@example.invalid"
    git -C "$dst" config user.name "Test"
    if [ -f "$HL" ]; then cp "$HL" "$dst/scripts/t3/harness-links.sh"; fi
    if [ -f "$HS" ]; then cp "$HS" "$dst/scripts/t3/harness-setup.sh"; fi
    cp "$HERE/harness-homes.json" "$dst/scripts/t3/harness-homes.json"
    cp "$HERE/test-antigravity-design-manifest.sh" "$dst/scripts/t3/test-antigravity-design-manifest.sh"
    cp "$REPO_ROOT/scripts/lib/approved-user-scope.json" "$dst/scripts/lib/approved-user-scope.json"
    cp "$REPO_ROOT/scripts/lib/chokepoint-seam-guard.sh" "$dst/scripts/lib/chokepoint-seam-guard.sh"
    cp "$REPO_ROOT/scripts/lib/prim.sh" "$dst/scripts/lib/prim.sh"
    cp "$REPO_ROOT/scripts/lib/canon-path.sh" "$dst/scripts/lib/canon-path.sh"
    cp "$REPO_ROOT/scripts/chokepoints.json" "$dst/scripts/chokepoints.json"
    cp "$REPO_ROOT/scripts/antigravity/install-antigravity-backstop.sh" "$dst/scripts/antigravity/install-antigravity-backstop.sh"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$dst/scripts/hooks/antigravity-hook-adapter.sh"
    chmod +x "$dst/scripts/hooks/antigravity-hook-adapter.sh"
    git -C "$dst" add .
    git -C "$dst" commit --quiet -m "init"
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
expect_eq "L6 external worktree created no link" "$([ -e "$HOME/.cursor/skills" ] || [ -L "$HOME/.cursor/skills" ] && echo present || echo absent)" "absent"

cat > "$T/reg-wt-in.json" <<JSON
{"version":1,"harnesses":[{"id":"grok-build","home":"~/.cursor","rulesHome":null,"skills":[{"link":"~/.cursor/skills","target":"$T/primary/.claude/worktrees/wt-in/.agents/skills"}],"mcp":[]}]}
JSON
L6B_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-wt-in.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>"$T/l6b.err" || L6B_RC=$?
expect_eq "L6 in-tree .claude/worktrees target refused with rc 2" "$L6B_RC" 2
expect_eq "L6 in-tree worktree created no link" "$([ -e "$HOME/.cursor/skills" ] || [ -L "$HOME/.cursor/skills" ] && echo present || echo absent)" "absent"

cat > "$T/reg-out.json" <<JSON
{"version":1,"harnesses":[{"id":"grok-build","home":"~/.cursor","rulesHome":null,"skills":[{"link":"~/.cursor/skills","target":"$T/outside-skills"}],"mcp":[]}]}
JSON
L6C_RC=0
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-out.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>"$T/l6c.err" || L6C_RC=$?
expect_eq "L6 target outside primary checkout and ~/.agents/skills refused with rc 2" "$L6C_RC" 2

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
PATH="$CLEANBIN" HIMMEL_PRIMARY_ROOT="$T/primary" T3_HL_REGISTRY="$T/reg-rules.json" bash "$T/primary/scripts/t3/harness-links.sh" --apply >/dev/null 2>&1 || L8C_RC=$?
expect_eq "L8c registry attempting to link AGENTS.md refused with rc 2" "$L8C_RC" 2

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
