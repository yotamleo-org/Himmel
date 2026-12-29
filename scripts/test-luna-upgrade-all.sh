#!/usr/bin/env bash
# Tests for scripts/luna-upgrade-all.sh; no case touches a real vault.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

HERE="$(cd "$(dirname "$0")" && pwd)"
ENGINE="$HERE/luna-upgrade-all.sh"
REAL_UPGRADE="$HERE/../templates/luna-second-brain/scripts/upgrade.sh"

FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1 — $2"; FAILED=$((FAILED + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$2', got '$3'"; fi; }

command -v python3 >/dev/null 2>&1 || { echo "SKIP all — python3 not on PATH"; exit 0; }
command -v git >/dev/null 2>&1     || { echo "SKIP all — git not on PATH"; exit 0; }
command -v sha256sum >/dev/null 2>&1 || { echo "SKIP all — sha256sum not on PATH"; exit 0; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

THOME="$TMP/home"
mkdir -p "$THOME"

sha_of() { if [ -f "$1" ]; then sha256sum "$1" | cut -d' ' -f1; else echo MISSING; fi; }

make_template() {
    local d="$1" ver="$2"
    mkdir -p "$d/marketplace/.claude-plugin" \
             "$d/scripts/hooks" \
             "$d/.obsidian/plugins/calendar" \
             "$d/_Templates" \
             "$d/docs"
    printf '{"metadata":{"version":"%s"}}\n' "$ver" \
        > "$d/marketplace/.claude-plugin/marketplace.json"
    printf '# Operating Manual\n\nline-a\nline-b\nline-c\n' > "$d/_CLAUDE.md"
    printf '#!/usr/bin/env bash\necho "template hook vTEMPLATE"\n' \
        > "$d/scripts/hooks/check-commit-msg.sh"
    printf '%s\n' '["dataview","calendar","new"]' \
        > "$d/.obsidian/community-plugins.json"
    printf '{"weekStart":"locale","wordsPerDot":250}\n' \
        > "$d/.obsidian/plugins/calendar/data.json"
    printf 'CALENDAR-MAIN-JS-TEMPLATE\n' \
        > "$d/.obsidian/plugins/calendar/main.js"
    printf '# Optional plugins\n\n| Plugin | License |\n| --- | --- |\n| Charts | AGPL |\n' \
        > "$d/.obsidian/PLUGINS-SETUP.md"
    printf '# Daily Note Template\n{{date}}\n' > "$d/_Templates/Daily-Note.md"
    printf '.env\n.env.*\n' > "$d/.gitignore"
    printf 'DEFAULT_X=1\n' > "$d/.env.example"
    printf '# Vault README vTEMPLATE\n' > "$d/README.md"
    printf '# template doc\n' > "$d/docs/guide.md"
    mkdir -p "$d/scripts"
    cp "$REAL_UPGRADE" "$d/scripts/upgrade.sh"
}

stamp_vault() {
    local d="$1" ver="$2"
    printf '{"template":"luna-second-brain","version":"%s","upgraded_at":"2026-01-01T00:00:00Z"}\n' \
        "$ver" > "$d/.vault-template.json"
}

make_luna_vault() {
    local d="$1" ver="$2" tmpl="$3"
    mkdir -p "$d"
    cp -r "$tmpl/." "$d/"
    if [ -n "$ver" ]; then
        stamp_vault "$d" "$ver"
    else
        rm -f "$d/.vault-template.json"
    fi
}

make_unstamped_vault() {
    local d="$1"
    mkdir -p "$d/.obsidian"
    printf '# My vault\n' > "$d/_CLAUDE.md"
}

make_foreign_vault() {
    local d="$1"
    mkdir -p "$d/.obsidian"
}

make_conflict_vault() {
    local d="$1" tmpl="$2"
    mkdir -p "$d/.vault-template.base"
    make_luna_vault "$d" "0.9.0" "$tmpl"
    cp "$tmpl/_CLAUDE.md" "$d/.vault-template.base/_CLAUDE.md"
    printf '# Operating Manual OURS\n\nline-a\nline-b\nline-c\n' > "$d/_CLAUDE.md"
    printf '# Operating Manual THEIRS\n\nline-a\nline-b\nline-c\n' > "$tmpl/_CLAUDE.md"
    printf '{"metadata":{"version":"1.0.0"}}\n' \
        > "$tmpl/marketplace/.claude-plugin/marketplace.json"
}

git_init_dirty() {
    local d="$1"
    git -C "$d" init -q
    git -C "$d" config user.email "test@example.com"
    git -C "$d" config user.name "Test"
    git -C "$d" add -A
    git -C "$d" commit -q -m "initial"
    printf 'DIRTY-CONTENT\n' > "$d/dirty-file.txt"
}

git_init_dirty_owned() {
    local d="$1"
    git_init_dirty "$d"
    printf 'LOCAL EDIT\n' >> "$d/scripts/hooks/check-commit-msg.sh"
}

git_init_dirty_handovers() {
    local d="$1"
    git -C "$d" init -q
    git -C "$d" config user.email "test@example.com"
    git -C "$d" config user.name "Test"
    git -C "$d" add -A
    git -C "$d" commit -q -m "initial"
    mkdir -p "$d/handovers/sub"
    printf 'wip\n' > "$d/handovers/sub/note.md"
}

run_engine() {
    HOME="$THOME" bash "$ENGINE" "$@"
}

out=$(run_engine --help 2>&1); rc=$?
assert_eq "T-help exit 0" "0" "$rc"
case "$out" in *"sweep"*) pass "T-help contains sweep usage" ;; *) fail "T-help contains sweep usage" "got: $out" ;; esac

out=$(run_engine unknown-subcommand --template-dir /nonexistent 2>&1); rc=$?
assert_eq "T-unknown-sub exits 2" "2" "$rc"

T_BAD_TMPL_ROOTS="$TMP/t-bad-tmpl-roots"; mkdir -p "$T_BAD_TMPL_ROOTS"
out=$(run_engine sweep --template-dir /nonexistent/not-a-template --roots "$T_BAD_TMPL_ROOTS" 2>&1); rc=$?
assert_eq "T-bad-template-dir exits 2" "2" "$rc"
case "$out" in
    *"template"*|*"marketplace"*|*"luna-second-brain"*)
        pass "T-bad-template-dir mentions missing template/marketplace" ;;
    *) fail "T-bad-template-dir mentions missing template/marketplace" "got: $out" ;;
esac

V_EMPTY="$TMP/t-empty-vault"; mkdir -p "$V_EMPTY"
T_LOOSE_ENGINE="$TMP/t-loose/scripts/luna-upgrade-all.sh"
mkdir -p "$(dirname "$T_LOOSE_ENGINE")"
cp "$ENGINE" "$T_LOOSE_ENGINE"
out=$(HOME="$TMP/emptyhome" HIMMEL_DIR='' HIMMEL_REPO='' bash "$T_LOOSE_ENGINE" \
    sweep --roots "$TMP/no-roots-here" 2>&1); rc=$?
assert_eq "T-no-template exits 2" "2" "$rc"
case "$out" in *"could not locate"*|*"HIMMEL_DIR"*|*"template"*) pass "T-no-template prints helpful message" ;; *) fail "T-no-template prints helpful message" "got: $out" ;; esac

T_BASE="$TMP/t-base-tmpl"
make_template "$T_BASE" "1.0.0"
EMPTY_ROOTS="$TMP/empty-roots"
mkdir -p "$EMPTY_ROOTS"
out=$(run_engine sweep --template-dir "$T_BASE" --roots "$EMPTY_ROOTS" 2>&1); rc=$?
assert_eq "T-with-template empty-roots exits 0" "0" "$rc"

T_DISC="$TMP/disc-tmpl"; make_template "$T_DISC" "1.0.0"
DISC_ROOTS="$TMP/disc-roots"; mkdir -p "$DISC_ROOTS"

LF_VAULT="$DISC_ROOTS/luna-family"
make_luna_vault "$LF_VAULT" "1.0.0" "$T_DISC"

UNS_VAULT="$DISC_ROOTS/unstamped-vault"
make_unstamped_vault "$UNS_VAULT"

FOR_VAULT="$DISC_ROOTS/foreign-vault"
make_foreign_vault "$FOR_VAULT"

REG_VAULT="$TMP/registry-only"
make_luna_vault "$REG_VAULT" "1.0.0" "$T_DISC"

DISC_REG="$TMP/disc-reg.json"
printf '{"vaults":{"reg-vault":"%s"}}\n' "$REG_VAULT" > "$DISC_REG"

disc_out=$(run_engine sweep --porcelain \
    --template-dir "$T_DISC" \
    --roots "$DISC_ROOTS" \
    --registry "$DISC_REG" 2>&1)

case "$disc_out" in *"$LF_VAULT"*) pass "T-disc luna-family appears in sweep" ;; *) fail "T-disc luna-family appears in sweep" "got: $disc_out" ;; esac
case "$disc_out" in *"$UNS_VAULT"*) pass "T-disc unstamped appears in sweep" ;; *) fail "T-disc unstamped appears in sweep" "got: $disc_out" ;; esac
case "$disc_out" in *"$REG_VAULT"*) pass "T-disc registry-only vault appears in sweep" ;; *) fail "T-disc registry-only vault appears in sweep" "got: $disc_out" ;; esac

case "$disc_out" in *"$FOR_VAULT"*) pass "T-disc foreign-vault (.obsidian only) appears as unstamped" ;; *) fail "T-disc foreign-vault (.obsidian only) appears as unstamped" "got: $disc_out" ;; esac

lf_line=$(printf '%s\n' "$disc_out" | grep "$LF_VAULT" | head -1)
case "$lf_line" in
    already-current*|*"already-current"*) pass "T-disc luna-family classified as already-current" ;;
    *) fail "T-disc luna-family classified as already-current" "got: $lf_line" ;;
esac

uns_line=$(printf '%s\n' "$disc_out" | grep "$UNS_VAULT" | head -1)
case "$uns_line" in
    unstamped*) pass "T-disc unstamped classified correctly" ;;
    *) fail "T-disc unstamped classified correctly" "got: $uns_line" ;;
esac

DEDUP_ROOT="$TMP/dedup-roots"; mkdir -p "$DEDUP_ROOT"
DEDUP_VAULT="$DEDUP_ROOT/dedup-vault"
make_luna_vault "$DEDUP_VAULT" "1.0.0" "$T_DISC"
DEDUP_REG="$TMP/dedup-reg.json"
printf '{"vaults":{"dup":"%s"}}\n' "$DEDUP_VAULT" > "$DEDUP_REG"
dedup_out=$(run_engine sweep --porcelain \
    --template-dir "$T_DISC" \
    --roots "$DEDUP_ROOT" \
    --registry "$DEDUP_REG" 2>&1)
dedup_count=$(printf '%s\n' "$dedup_out" | grep -c "$DEDUP_VAULT" || true)
assert_eq "T-disc dedup: vault in both sources appears once" "1" "$dedup_count"

T_SW="$TMP/sw-tmpl"; make_template "$T_SW" "1.0.0"
SW_ROOTS="$TMP/sw-roots"; mkdir -p "$SW_ROOTS"

SW_CURR="$SW_ROOTS/current-vault"
make_luna_vault "$SW_CURR" "1.0.0" "$T_SW"

SW_BEHIND="$SW_ROOTS/behind-vault"
mkdir -p "$SW_BEHIND"
make_luna_vault "$SW_BEHIND" "0.9.0" "$T_SW"
printf 'STALE HOOK\n' > "$SW_BEHIND/scripts/hooks/check-commit-msg.sh"

T_SW_CONF="$TMP/sw-conf-tmpl"; make_template "$T_SW_CONF" "0.9.0"
SW_CONF_ROOTS="$TMP/sw-conf-roots"; mkdir -p "$SW_CONF_ROOTS"
SW_CONF="$SW_CONF_ROOTS/conflict-vault"
make_conflict_vault "$SW_CONF" "$T_SW_CONF"
SW_CONF_REG="$TMP/sw-conf-reg.json"
printf '{"vaults":{}}\n' > "$SW_CONF_REG"

SW_UNS="$SW_ROOTS/unstamped-vault"
make_unstamped_vault "$SW_UNS"

SW_DIRTY="$SW_ROOTS/dirty-vault"
mkdir -p "$SW_DIRTY"
make_luna_vault "$SW_DIRTY" "0.9.0" "$T_SW"
printf 'STALE HOOK\n' > "$SW_DIRTY/scripts/hooks/check-commit-msg.sh"
git_init_dirty_owned "$SW_DIRTY"

SW_HDIRTY="$SW_ROOTS/handovers-dirty-vault"
mkdir -p "$SW_HDIRTY"
make_luna_vault "$SW_HDIRTY" "0.9.0" "$T_SW"
printf 'STALE HOOK\n' > "$SW_HDIRTY/scripts/hooks/check-commit-msg.sh"
git_init_dirty_handovers "$SW_HDIRTY"

SW_SPACE_DIR="$TMP/sw space roots"; mkdir -p "$SW_SPACE_DIR"
SW_SPACE="$SW_SPACE_DIR/space vault"
mkdir -p "$SW_SPACE"
make_luna_vault "$SW_SPACE" "0.9.0" "$T_SW"
printf 'STALE HOOK\n' > "$SW_SPACE/scripts/hooks/check-commit-msg.sh"
SW_MULTI_ROOTS="$SW_ROOTS,$SW_SPACE_DIR"

SW_REG="$TMP/sw-reg.json"
printf '{"vaults":{}}\n' > "$SW_REG"

sw_out=$(run_engine sweep --porcelain \
    --template-dir "$T_SW" \
    --roots "$SW_MULTI_ROOTS" \
    --registry "$SW_REG" 2>&1)

curr_line=$(printf '%s\n' "$sw_out" | grep "$SW_CURR" | head -1)
case "$curr_line" in
    already-current*) pass "T-sw already-current state" ;;
    *) fail "T-sw already-current state" "got: $curr_line" ;;
esac

behind_line=$(printf '%s\n' "$sw_out" | grep "$SW_BEHIND" | head -1)
case "$behind_line" in
    clean-upgrade*) pass "T-sw clean-upgrade state for behind vault" ;;
    *) fail "T-sw clean-upgrade state for behind vault" "got: $behind_line" ;;
esac
behind_from=$(printf '%s\n' "$behind_line" | cut -f2)
behind_to=$(printf '%s\n' "$behind_line" | cut -f3)
assert_eq "T-sw behind-clean from version" "0.9.0" "$behind_from"
assert_eq "T-sw behind-clean to version" "1.0.0" "$behind_to"

behind_dry=$(HOME="$THOME" bash "$T_SW/scripts/upgrade.sh" \
    --template-dir "$T_SW" --vault-dir "$SW_BEHIND" --dry-run 2>&1)
if grepq "$behind_dry" -E '^ +(WRITE|MERGE-JSON|MERGE-3WAY)'; then
    pass "T-sw behind-clean has ≥1 plan line in dry-run"
else
    fail "T-sw behind-clean has ≥1 plan line in dry-run" "no plan lines in: $behind_dry"
fi

conf_sw_out=$(run_engine sweep --porcelain \
    --template-dir "$T_SW_CONF" \
    --roots "$SW_CONF_ROOTS" \
    --registry "$SW_CONF_REG" 2>&1)
conf_line=$(printf '%s\n' "$conf_sw_out" | grep "$SW_CONF" | head -1)
case "$conf_line" in
    conflict*) pass "T-sw conflict state for conflict vault" ;;
    *) fail "T-sw conflict state for conflict vault" "got: $conf_line (full: $conf_sw_out)" ;;
esac

uns_line=$(printf '%s\n' "$sw_out" | grep "$SW_UNS" | head -1)
case "$uns_line" in
    unstamped*) pass "T-sw unstamped state" ;;
    *) fail "T-sw unstamped state" "got: $uns_line" ;;
esac
uns_from=$(printf '%s\n' "$uns_line" | cut -f2)
uns_to=$(printf '%s\n' "$uns_line" | cut -f3)
assert_eq "T-sw unstamped from is empty" "" "$uns_from"
assert_eq "T-sw unstamped to is empty" "" "$uns_to"

dirty_line=$(printf '%s\n' "$sw_out" | grep "$SW_DIRTY" | head -1)
case "$dirty_line" in
    local-config-edits*) pass "T-sw owned-dirty vault still classified (sweep advisory only)" ;;
    *) fail "T-sw owned-dirty vault still classified" "got: $dirty_line" ;;
esac
dirty_col=$(printf '%s\n' "$dirty_line" | cut -f4)
assert_eq "T-sw dirty vault dirty=true" "true" "$dirty_col"

hdirty_line=$(printf '%s\n' "$sw_out" | grep "$SW_HDIRTY" | head -1)
assert_eq "T-sw handovers-only dirty vault dirty=false" "false" "$(printf '%s\n' "$hdirty_line" | cut -f4)"

space_line=$(printf '%s\n' "$sw_out" | grep "space vault" | head -1)
case "$space_line" in
    clean-upgrade*) pass "T-sw space-in-path vault detected as clean-upgrade" ;;
    *) fail "T-sw space-in-path vault detected as clean-upgrade" "got: $space_line" ;;
esac
space_from=$(printf '%s\n' "$space_line" | cut -f2)
space_to=$(printf '%s\n' "$space_line" | cut -f3)
assert_eq "T-sw space-path from version" "0.9.0" "$space_from"
assert_eq "T-sw space-path to version" "1.0.0" "$space_to"

T_SW_ERR="$TMP/sw-err-tmpl"
mkdir -p "$T_SW_ERR/marketplace/.claude-plugin" \
         "$T_SW_ERR/scripts"
printf '{"metadata":{"version":"1.0.0"}}\n' \
    > "$T_SW_ERR/marketplace/.claude-plugin/marketplace.json"
printf '#!/usr/bin/env bash\necho "upgrade: simulated error" >&2\nexit 2\n' \
    > "$T_SW_ERR/scripts/upgrade.sh"
chmod +x "$T_SW_ERR/scripts/upgrade.sh"

SW_ERR_ROOTS="$TMP/sw-err-roots"; mkdir -p "$SW_ERR_ROOTS"
SW_CORRUPT="$SW_ERR_ROOTS/corrupt-vault"
mkdir -p "$SW_CORRUPT"
stamp_vault "$SW_CORRUPT" "0.9.0"
mkdir -p "$SW_CORRUPT/.obsidian"

SW_CORRUPT_AFTER="$SW_ERR_ROOTS/after-vault"
make_luna_vault "$SW_CORRUPT_AFTER" "0.9.0" "$T_SW"
printf 'STALE HOOK\n' > "$SW_CORRUPT_AFTER/scripts/hooks/check-commit-msg.sh"

SW_ERR_REG="$TMP/sw-err-reg.json"
printf '{"vaults":{}}\n' > "$SW_ERR_REG"

corrupt_out=$(run_engine sweep --porcelain \
    --template-dir "$T_SW_ERR" \
    --roots "$SW_ERR_ROOTS" \
    --registry "$SW_ERR_REG" 2>&1)

corrupt_line=$(printf '%s\n' "$corrupt_out" | grep "$SW_CORRUPT$" | head -1)
case "$corrupt_line" in
    error*) pass "T-sw best-effort: corrupt vault gets state=error" ;;
    *) fail "T-sw best-effort: corrupt vault gets state=error" "got: $corrupt_line (full: $corrupt_out)" ;;
esac

case "$corrupt_out" in
    *"$SW_CORRUPT_AFTER"*) pass "T-sw best-effort: later vault appears after error vault" ;;
    *) fail "T-sw best-effort: later vault appears after error vault" "corrupt_out had no expected later vault; got: $corrupt_out" ;;
esac

human_out=$(run_engine sweep \
    --template-dir "$T_SW" \
    --roots "$SW_ROOTS" \
    --registry "$SW_REG" 2>&1)
case "$human_out" in
    *"STATE"*"VAULT"*) pass "T-sw human table has header" ;;
    *) fail "T-sw human table has header" "got: $human_out" ;;
esac

REAL_HOME_BACKUP_DIR="$HOME/.claude/luna-upgrade-backups"
_real_home_pre_slugs=""
if [ -d "$REAL_HOME_BACKUP_DIR" ]; then
    _real_home_pre_slugs="$(ls -1 "$REAL_HOME_BACKUP_DIR" 2>/dev/null || true)"
fi

T5_TMPL="$TMP/t5-tmpl"; make_template "$T5_TMPL" "1.0.0"
T5_VAULT="$TMP/t5-vault"
make_luna_vault "$T5_VAULT" "0.9.0" "$T5_TMPL"
mkdir -p "$T5_VAULT/scripts"
printf 'echo x\n' > "$T5_VAULT/scripts/x"
rm -f "$T5_VAULT/.obsidian/community-plugins.json"
rm -rf "$T5_VAULT/.vault-template.base"

t5_apply_out=$(run_engine apply --template-dir "$T5_TMPL" --vault "$T5_VAULT" 2>&1) || true
t5_backup_dest=$(printf '%s\n' "$t5_apply_out" | grep '^BACKUP	' | head -1 | cut -f2)

if [ -n "$t5_backup_dest" ] && [ -d "$t5_backup_dest" ]; then
    pass "T5-a: backup dir created"
else
    fail "T5-a: backup dir created" "apply out: $t5_apply_out"
fi

if [ -f "$t5_backup_dest/manifest.tsv" ]; then
    pass "T5-a: manifest.tsv exists"

    t5_manifest=$(cat "$t5_backup_dest/manifest.tsv")

    if grepq "$t5_manifest" "^new	.obsidian/community-plugins.json"; then
        pass "T5-a: absent community-plugins.json recorded as new"
    else
        fail "T5-a: absent community-plugins.json recorded as new" "manifest: $t5_manifest"
    fi

    if grepq "$t5_manifest" "^new	.vault-template.base$"; then
        pass "T5-a: absent .vault-template.base recorded as new"
    else
        fail "T5-a: absent .vault-template.base recorded as new" "manifest: $t5_manifest"
    fi

    if grepq "$t5_manifest" "^existing	_Templates/"; then
        fail "T5-a: REPORT lines excluded from manifest" "manifest has _Templates/ entry"
    elif grepq "$t5_manifest" "^new	_Templates/"; then
        fail "T5-a: REPORT lines excluded from manifest" "manifest has _Templates/ entry"
    else
        pass "T5-a: REPORT lines excluded from manifest"
    fi

    if grepq "$t5_manifest" "^existing	.vault-template.json"; then
        pass "T5-a: .vault-template.json recorded as existing"
    else
        fail "T5-a: .vault-template.json recorded as existing" "manifest: $t5_manifest"
    fi
else
    fail "T5-a: manifest.tsv exists" "no manifest at: $t5_backup_dest"
fi

T5B_TMPL="$TMP/t5b-tmpl"; make_template "$T5B_TMPL" "1.0.0"
T5B_VAULT="$TMP/t5b-vault"
make_luna_vault "$T5B_VAULT" "0.9.0" "$T5B_TMPL"
mkdir -p "$T5B_VAULT/.vault-template.base"
printf '# Operating Manual BASE\n' > "$T5B_VAULT/.vault-template.base/_CLAUDE.md"

t5b_apply_out=$(run_engine apply --template-dir "$T5B_TMPL" --vault "$T5B_VAULT" 2>&1) || true
t5b_backup_dest=$(printf '%s\n' "$t5b_apply_out" | grep '^BACKUP	' | head -1 | cut -f2)

if [ -n "$t5b_backup_dest" ] && [ -d "$t5b_backup_dest" ]; then
    t5b_manifest=$(cat "$t5b_backup_dest/manifest.tsv" 2>/dev/null || true)

    if grepq "$t5b_manifest" "^existing	.vault-template.base$"; then
        pass "T5-b: present .vault-template.base recorded as existing"
    else
        fail "T5-b: present .vault-template.base recorded as existing" "manifest: $t5b_manifest"
    fi

    if [ -f "$t5b_backup_dest/.vault-template.base/_CLAUDE.md" ]; then
        pass "T5-b: .vault-template.base/_CLAUDE.md has byte copy in backup"
    else
        fail "T5-b: .vault-template.base/_CLAUDE.md has byte copy in backup" "not found at $t5b_backup_dest/.vault-template.base/_CLAUDE.md"
    fi

    if grepq "$t5b_manifest" "^existing	.vault-template.base/_CLAUDE.md"; then
        pass "T5-b: .vault-template.base/_CLAUDE.md in manifest as existing"
    else
        fail "T5-b: .vault-template.base/_CLAUDE.md in manifest as existing" "manifest: $t5b_manifest"
    fi
else
    fail "T5-b: backup dir created" "apply out: $t5b_apply_out"
fi

T5C_TMPL="$TMP/t5c-tmpl"; make_template "$T5C_TMPL" "1.0.0"
T5C_SPACE_PARENT="$TMP/t5c space parent"; mkdir -p "$T5C_SPACE_PARENT"
T5C_VAULT="$T5C_SPACE_PARENT/my vault"
make_luna_vault "$T5C_VAULT" "0.9.0" "$T5C_TMPL"
printf 'STALE\n' > "$T5C_VAULT/scripts/hooks/check-commit-msg.sh"

t5c_out=$(run_engine apply --template-dir "$T5C_TMPL" --vault "$T5C_VAULT" 2>&1) || true
t5c_backup=$(printf '%s\n' "$t5c_out" | grep '^BACKUP	' | head -1 | cut -f2)
if [ -n "$t5c_backup" ] && [ -d "$t5c_backup" ]; then
    t5c_slug_dir="$(dirname "$t5c_backup")"
    t5c_slug_name="$(basename "$t5c_slug_dir")"
    case "$t5c_slug_name" in
        *" "*) fail "T5-c: slug has no spaces" "slug: $t5c_slug_name" ;;
        *)     pass "T5-c: slug sanitization (spaces->_)" ;;
    esac
else
    fail "T5-c: backup created for vault with spaces in path" "out: $t5c_out"
fi

T6_TMPL="$TMP/t6-tmpl"; make_template "$T6_TMPL" "1.0.0"
T6_VAULT="$TMP/t6-vault"
make_luna_vault "$T6_VAULT" "0.9.0" "$T6_TMPL"
printf 'STALE HOOK\n' > "$T6_VAULT/scripts/hooks/check-commit-msg.sh"

t6_dry=$(HOME="$THOME" bash "$T6_TMPL/scripts/upgrade.sh" \
    --template-dir "$T6_TMPL" --vault-dir "$T6_VAULT" --dry-run 2>&1)
if grepq "$t6_dry" -E '^ +(WRITE|MERGE-JSON|MERGE-3WAY)'; then
    pass "T6-a: behind-clean dry-run has ≥1 plan line"
else
    fail "T6-a: behind-clean dry-run has ≥1 plan line" "dry-run: $t6_dry"
fi

t6_out=$(run_engine apply --template-dir "$T6_TMPL" --vault "$T6_VAULT" 2>&1)
t6_rc=$?
assert_eq "T6-a: apply exits 0 for behind-clean" "0" "$t6_rc"
if grepq "$t6_out" "^OK	"; then
    pass "T6-a: apply emits OK line"
else
    fail "T6-a: apply emits OK line" "got: $t6_out"
fi

t6_backup=$(printf '%s\n' "$t6_out" | grep '^BACKUP	' | cut -f2)
if [ -n "$t6_backup" ] && [ -d "$t6_backup" ]; then
    pass "T6-a: backup dir exists"
    if [ -f "$t6_backup/manifest.tsv" ]; then
        pass "T6-a: manifest.tsv exists"
    else
        fail "T6-a: manifest.tsv exists" "not found"
    fi
else
    fail "T6-a: backup dir exists" "BACKUP line: '$t6_backup'"
fi

t6_stamp=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version",""))' \
    "$T6_VAULT/.vault-template.json" 2>/dev/null)
assert_eq "T6-a: stamp == template version after apply" "1.0.0" "$t6_stamp"

T6B_TMPL="$TMP/t6b-tmpl"; make_template "$T6B_TMPL" "0.9.0"
T6B_VAULT="$TMP/t6b-vault"
make_conflict_vault "$T6B_VAULT" "$T6B_TMPL"

t6b_rc=0
t6b_out=$(run_engine apply --template-dir "$T6B_TMPL" --vault "$T6B_VAULT" 2>&1) || t6b_rc=$?
assert_eq "T6-b: CONFLICT apply exits 1" "1" "$t6b_rc"

if grepq "$t6b_out" "^CONFLICT	"; then
    pass "T6-b: apply emits CONFLICT line"
else
    fail "T6-b: apply emits CONFLICT line" "got: $t6b_out"
fi

if [ -f "$T6B_VAULT/_CLAUDE.md.template-merge" ]; then
    pass "T6-b: sidecar _CLAUDE.md.template-merge present"
else
    fail "T6-b: sidecar _CLAUDE.md.template-merge present" "not found"
fi

t6b_backup=$(printf '%s\n' "$t6b_out" | grep '^BACKUP	' | cut -f2)
if [ -n "$t6b_backup" ] && [ -d "$t6b_backup" ]; then
    pass "T6-b: backup retained after CONFLICT"
else
    fail "T6-b: backup retained after CONFLICT" "BACKUP line: '$t6b_backup'"
fi

T6E_TMPL="$TMP/t6e-tmpl"; make_template "$T6E_TMPL" "1.0.0"
mkdir -p "$T6E_TMPL/scripts/extra"
printf '#!/usr/bin/env bash\necho "extra tool"\n' > "$T6E_TMPL/scripts/extra/tool.sh"

T6E_VAULT="$TMP/t6e-vault"
make_luna_vault "$T6E_VAULT" "0.9.0" "$T6E_TMPL"
rm -rf "$T6E_VAULT/scripts/extra"
printf 'I AM A FILE NOT A DIR\n' > "$T6E_VAULT/scripts/extra"
cp "$T6E_TMPL/_CLAUDE.md" "$T6E_VAULT/_CLAUDE.md"

t6e_rc=0
t6e_out=$(run_engine apply --template-dir "$T6E_TMPL" --vault "$T6E_VAULT" 2>&1) || t6e_rc=$?

assert_eq "T6-e: PARTIAL apply exits 1" "1" "$t6e_rc"
if grepq "$t6e_out" "^PARTIAL	"; then
    pass "T6-e: apply emits PARTIAL line (not CONFLICT)"
else
    fail "T6-e: apply emits PARTIAL line (not CONFLICT)" "got: $t6e_out"
fi
if [ -f "$T6E_VAULT/_CLAUDE.md.template-merge" ]; then
    fail "T6-e: PARTIAL has NO sidecar" "sidecar found (should not exist for write-failure)"
else
    pass "T6-e: PARTIAL has NO sidecar"
fi

T6C_TMPL="$TMP/t6c-tmpl"; make_template "$T6C_TMPL" "1.0.0"
T6C_VAULT="$TMP/t6c-vault"
make_luna_vault "$T6C_VAULT" "0.9.0" "$T6C_TMPL"
git_init_dirty_owned "$T6C_VAULT"

t6c_rc=0
t6c_out=$(run_engine apply --template-dir "$T6C_TMPL" --vault "$T6C_VAULT" 2>&1) || t6c_rc=$?
assert_eq "T6-c: dirty git exits 3" "3" "$t6c_rc"
if grepq "$t6c_out" "^SKIPPED-DIRTY	"; then
    pass "T6-c: apply emits SKIPPED-DIRTY"
else
    fail "T6-c: apply emits SKIPPED-DIRTY" "got: $t6c_out"
fi
if grepq "$t6c_out" "^BACKUP	"; then
    fail "T6-c: no backup created for dirty vault" "BACKUP line found: $t6c_out"
else
    pass "T6-c: no backup created for dirty vault"
fi

T6C2_TMPL="$TMP/t6c2-tmpl"; make_template "$T6C2_TMPL" "1.0.0"
T6C2_VAULT="$TMP/t6c2-vault"
make_luna_vault "$T6C2_VAULT" "0.9.0" "$T6C2_TMPL"
git_init_dirty "$T6C2_VAULT"
mkdir -p "$T6C2_VAULT/handovers/sub"; printf 'wip\n' > "$T6C2_VAULT/handovers/sub/note.md"
t6c2_rc=0
t6c2_out=$(run_engine apply --template-dir "$T6C2_TMPL" --vault "$T6C2_VAULT" 2>&1) || t6c2_rc=$?
assert_eq "T6-c2: non-owned-only dirty applies (exit 0)" "0" "$t6c2_rc"
if grepq "$t6c2_out" "^OK	"; then
    pass "T6-c2: apply emits OK"
else
    fail "T6-c2: apply emits OK" "got: $t6c2_out"
fi
if grepq "$t6c2_out" "SKIPPED-DIRTY"; then
    fail "T6-c2: no SKIPPED-DIRTY for non-owned dirt" "got: $t6c2_out"
else
    pass "T6-c2: no SKIPPED-DIRTY for non-owned dirt"
fi

T6C3_TMPL="$TMP/t6c3-tmpl"; make_template "$T6C3_TMPL" "1.0.0"
T6C3_VAULT="$TMP/t6c3-vault"
make_luna_vault "$T6C3_VAULT" "0.9.0" "$T6C3_TMPL"
git_init_dirty_handovers "$T6C3_VAULT"
rm -f "$T6C3_VAULT/scripts/hooks/check-commit-msg.sh"
ln -s /dev/null "$T6C3_VAULT/scripts/hooks/check-commit-msg.sh"
t6c3_rc=0
t6c3_out=$(run_engine apply --template-dir "$T6C3_TMPL" --vault "$T6C3_VAULT" 2>&1) || t6c3_rc=$?
assert_eq "T6-c3: owned type-change dirty exits 3" "3" "$t6c3_rc"
if grepq "$t6c3_out" "^SKIPPED-DIRTY	"; then
    pass "T6-c3: owned type-change emits SKIPPED-DIRTY"
else
    fail "T6-c3: owned type-change emits SKIPPED-DIRTY" "got: $t6c3_out"
fi

T6C4_TMPL="$TMP/t6c4-tmpl"; make_template "$T6C4_TMPL" "1.0.0"
printf 'paren v1\n' > "$T6C4_TMPL/docs/Note (1).md"
T6C4_VAULT="$TMP/t6c4-vault"
make_luna_vault "$T6C4_VAULT" "0.9.0" "$T6C4_TMPL"
printf 'paren v2\n' > "$T6C4_TMPL/docs/Note (1).md"
git_init_dirty_handovers "$T6C4_VAULT"
printf 'LOCAL EDIT\n' >> "$T6C4_VAULT/docs/Note (1).md"
t6c4_rc=0
t6c4_out=$(run_engine apply --template-dir "$T6C4_TMPL" --vault "$T6C4_VAULT" 2>&1) || t6c4_rc=$?
assert_eq "T6-c4: dirty paren-named owned file exits 3" "3" "$t6c4_rc"
if grepq "$t6c4_out" "^SKIPPED-DIRTY	"; then
    pass "T6-c4: paren-named owned file emits SKIPPED-DIRTY"
else
    fail "T6-c4: paren-named owned file emits SKIPPED-DIRTY" "got: $t6c4_out"
fi

T6C5_TMPL="$TMP/t6c5-tmpl"; make_template "$T6C5_TMPL" "1.0.0"
printf 'paren v1\n' > "$T6C5_TMPL/docs/Note (vault has local edits).md"
T6C5_VAULT="$TMP/t6c5-vault"
make_luna_vault "$T6C5_VAULT" "0.9.0" "$T6C5_TMPL"
printf 'paren v2\n' > "$T6C5_TMPL/docs/Note (vault has local edits).md"
git_init_dirty_handovers "$T6C5_VAULT"
printf 'LOCAL EDIT\n' >> "$T6C5_VAULT/docs/Note (vault has local edits).md"
t6c5_rc=0
t6c5_out=$(run_engine apply --template-dir "$T6C5_TMPL" --vault "$T6C5_VAULT" 2>&1) || t6c5_rc=$?
assert_eq "T6-c5: dirty annotation-lookalike owned file exits 3" "3" "$t6c5_rc"
if grepq "$t6c5_out" "^SKIPPED-DIRTY	"; then
    pass "T6-c5: annotation-lookalike owned name emits SKIPPED-DIRTY"
else
    fail "T6-c5: annotation-lookalike owned name emits SKIPPED-DIRTY" "got: $t6c5_out"
fi

T6C6_TMPL="$TMP/t6c6-tmpl"; make_template "$T6C6_TMPL" "1.0.0"
printf 'paren v1\n' > "$T6C6_TMPL/docs/Note (vault has local edits)"
T6C6_VAULT="$TMP/t6c6-vault"
make_luna_vault "$T6C6_VAULT" "0.9.0" "$T6C6_TMPL"
git_init_dirty_handovers "$T6C6_VAULT"
rm -f "$T6C6_VAULT/docs/Note (vault has local edits)"
t6c6_rc=0
t6c6_out=$(run_engine apply --template-dir "$T6C6_TMPL" --vault "$T6C6_VAULT" 2>&1) || t6c6_rc=$?
assert_eq "T6-c6: dirty WRITE-NEW lookalike-named file exits 3" "3" "$t6c6_rc"
if grepq "$t6c6_out" "^SKIPPED-DIRTY	"; then
    pass "T6-c6: WRITE-NEW lookalike-named file emits SKIPPED-DIRTY"
else
    fail "T6-c6: WRITE-NEW lookalike-named file emits SKIPPED-DIRTY" "got: $t6c6_out"
fi

T6C7_TMPL="$TMP/t6c7-tmpl"; make_template "$T6C7_TMPL" "1.0.0"
sed 's/--plan-paths/--no-such-flag/g' "$REAL_UPGRADE" > "$T6C7_TMPL/scripts/upgrade.sh"
printf 'paren v1\n' > "$T6C7_TMPL/docs/Note (1).md"
T6C7_VAULT="$TMP/t6c7-vault"
make_luna_vault "$T6C7_VAULT" "0.9.0" "$T6C7_TMPL"
printf 'paren v2\n' > "$T6C7_TMPL/docs/Note (1).md"
git_init_dirty_handovers "$T6C7_VAULT"
printf 'LOCAL EDIT\n' >> "$T6C7_VAULT/docs/Note (1).md"
t6c7_rc=0
t6c7_out=$(run_engine apply --template-dir "$T6C7_TMPL" --vault "$T6C7_VAULT" 2>&1) || t6c7_rc=$?
assert_eq "T6-c7: flagless engine, dirty paren-named owned file exits 3" "3" "$t6c7_rc"
if grepq "$t6c7_out" "^SKIPPED-DIRTY	"; then
    pass "T6-c7: flagless engine emits SKIPPED-DIRTY"
else
    fail "T6-c7: flagless engine emits SKIPPED-DIRTY" "got: $t6c7_out"
fi

T6C8_VAULT="$TMP/t6c8-vault"
make_luna_vault "$T6C8_VAULT" "0.9.0" "$T6C6_TMPL"
rm -f "$T6C8_VAULT/docs/Note (vault has local edits)"
t6c8_plain=$(bash "$REAL_UPGRADE" --template-dir "$T6C6_TMPL" --vault-dir "$T6C8_VAULT" --dry-run 2>&1)
t6c8_flag=$(bash "$REAL_UPGRADE" --template-dir "$T6C6_TMPL" --vault-dir "$T6C8_VAULT" --dry-run --plan-paths 2>&1)
if grepq "$t6c8_plain" "PLAN-PATH"; then
    fail "T6-c8: default output has no PLAN-PATH rows" "got: $t6c8_plain"
else
    pass "T6-c8: default output has no PLAN-PATH rows"
fi
assert_eq "T6-c8: flag output minus PLAN-PATH rows equals default output" \
    "$t6c8_plain" "$(printf '%s\n' "$t6c8_flag" | grep -v '^PLAN-PATH	')"
if grepq "$t6c8_flag" "^PLAN-PATH	WRITE	docs/Note (vault has local edits)$"; then
    pass "T6-c8: flag adds the annotation-free path row"
else
    fail "T6-c8: flag adds the annotation-free path row" "got: $t6c8_flag"
fi

T6D_VAULT="$TMP/t6d-vault"
make_unstamped_vault "$T6D_VAULT"
T6D_TMPL="$TMP/t6d-tmpl"; make_template "$T6D_TMPL" "1.0.0"

t6d_rc=0
run_engine apply --template-dir "$T6D_TMPL" --vault "$T6D_VAULT" >/dev/null 2>&1 || t6d_rc=$?
assert_eq "T6-d: unstamped exits 2 without --force-unstamped" "2" "$t6d_rc"

t6d_force_rc=0
t6d_force_out=$(run_engine apply --template-dir "$T6D_TMPL" --vault "$T6D_VAULT" \
    --force-unstamped 2>&1) || t6d_force_rc=$?
if [ "$t6d_force_rc" -le 1 ]; then
    pass "T6-d: unstamped + --force-unstamped proceeds (exits 0 or 1)"
else
    fail "T6-d: unstamped + --force-unstamped proceeds" "rc=$t6d_force_rc, out: $t6d_force_out"
fi

T7_TMPL="$TMP/t7-tmpl"; make_template "$T7_TMPL" "1.0.0"
T7_VAULT="$TMP/t7-vault"
make_luna_vault "$T7_VAULT" "0.9.0" "$T7_TMPL"
printf 'STALE HOOK\n' > "$T7_VAULT/scripts/hooks/check-commit-msg.sh"

t7_pre_hook_sha=$(sha_of "$T7_VAULT/scripts/hooks/check-commit-msg.sh")
t7_pre_stamp_sha=$(sha_of "$T7_VAULT/.vault-template.json")

t7_apply_rc=0
run_engine apply --template-dir "$T7_TMPL" --vault "$T7_VAULT" >/dev/null 2>&1 || t7_apply_rc=$?
assert_eq "T7-a: apply exits 0" "0" "$t7_apply_rc"
t7_restore_out=$(run_engine restore --template-dir "$T7_TMPL" --vault "$T7_VAULT" 2>&1)
t7_restore_rc=$?
assert_eq "T7-a: restore exits 0" "0" "$t7_restore_rc"

if grepq "$t7_restore_out" "^RESTORED	"; then
    pass "T7-a: restore emits RESTORED line"
else
    fail "T7-a: restore emits RESTORED line" "got: $t7_restore_out"
fi

t7_post_hook_sha=$(sha_of "$T7_VAULT/scripts/hooks/check-commit-msg.sh")
assert_eq "T7-a: hook file sha matches pre-apply after restore" "$t7_pre_hook_sha" "$t7_post_hook_sha"

t7_post_stamp_sha=$(sha_of "$T7_VAULT/.vault-template.json")
assert_eq "T7-a: stamp sha matches pre-apply after restore" "$t7_pre_stamp_sha" "$t7_post_stamp_sha"

if [ -d "$T7_VAULT/.vault-template.base" ]; then
    fail "T7-b: .vault-template.base absent again after restore" "dir exists"
else
    pass "T7-b: .vault-template.base absent after restore (was new, deleted on restore)"
fi

T7C_TMPL="$TMP/t7c-tmpl"; make_template "$T7C_TMPL" "1.0.0"
T7C_VAULT="$TMP/t7c-vault"
make_luna_vault "$T7C_VAULT" "0.9.0" "$T7C_TMPL"
rm -f "$T7C_VAULT/.obsidian/community-plugins.json"
printf 'STALE\n' > "$T7C_VAULT/scripts/hooks/check-commit-msg.sh"

run_engine apply --template-dir "$T7C_TMPL" --vault "$T7C_VAULT" >/dev/null 2>&1
run_engine restore --template-dir "$T7C_TMPL" --vault "$T7C_VAULT" >/dev/null 2>&1 || true
if [ -f "$T7C_VAULT/.obsidian/community-plugins.json" ]; then
    fail "T7-c: community-plugins.json absent after restore (was new)" "file exists"
else
    pass "T7-c: community-plugins.json absent after restore (was new, deleted)"
fi

T7D_TMPL="$TMP/t7d-tmpl"; make_template "$T7D_TMPL" "1.0.0"
T7D_VAULT="$TMP/t7d-vault"
make_luna_vault "$T7D_VAULT" "0.9.0" "$T7D_TMPL"
mkdir -p "$T7D_VAULT/.vault-template.base"
printf '# Base content BEFORE apply\n' > "$T7D_VAULT/.vault-template.base/_CLAUDE.md"
t7d_pre_base_sha=$(sha_of "$T7D_VAULT/.vault-template.base/_CLAUDE.md")
printf 'STALE\n' > "$T7D_VAULT/scripts/hooks/check-commit-msg.sh"

t7d_apply_rc=0
run_engine apply --template-dir "$T7D_TMPL" --vault "$T7D_VAULT" >/dev/null 2>&1 || t7d_apply_rc=$?
assert_eq "T7-d: apply exits 0" "0" "$t7d_apply_rc"

run_engine restore --template-dir "$T7D_TMPL" --vault "$T7D_VAULT" >/dev/null 2>&1 || true

t7d_post_base_sha=$(sha_of "$T7D_VAULT/.vault-template.base/_CLAUDE.md")
assert_eq "T7-d: base file sha == PRE-apply after restore" "$t7d_pre_base_sha" "$t7d_post_base_sha"

T7E_TMPL="$TMP/t7e-tmpl"; make_template "$T7E_TMPL" "1.0.0"
T7E_PARENT_A="$TMP/t7e-parent-a"; mkdir -p "$T7E_PARENT_A"
T7E_PARENT_B="$TMP/t7e-parent-b"; mkdir -p "$T7E_PARENT_B"
T7E_VAULT_A="$T7E_PARENT_A/myvault"
T7E_VAULT_B="$T7E_PARENT_B/myvault"
make_luna_vault "$T7E_VAULT_A" "0.9.0" "$T7E_TMPL"
make_luna_vault "$T7E_VAULT_B" "0.9.0" "$T7E_TMPL"
printf 'STALE\n' > "$T7E_VAULT_A/scripts/hooks/check-commit-msg.sh"

t7e_apply_out=$(run_engine apply --template-dir "$T7E_TMPL" --vault "$T7E_VAULT_A" 2>&1) || true
t7e_backup=$(printf '%s\n' "$t7e_apply_out" | grep '^BACKUP	' | cut -f2)
if [ -z "$t7e_backup" ]; then
    fail "T7-e: backup created for vault A" "apply out: $t7e_apply_out"
fi

t7e_ts=$(basename "$t7e_backup")
t7e_mismatch_rc=0
t7e_mismatch_out=$(run_engine restore --vault "$T7E_VAULT_B" --from "$t7e_ts" \
    --template-dir "$T7E_TMPL" 2>&1) || t7e_mismatch_rc=$?
assert_eq "T7-e: restore mismatch exits 2" "2" "$t7e_mismatch_rc"
case "$t7e_mismatch_out" in
    *"mismatch"*|*"vault"*) pass "T7-e: restore mismatch prints error about mismatch" ;;
    *) fail "T7-e: restore mismatch prints error about mismatch" "got: $t7e_mismatch_out" ;;
esac

t7f_list_out=$(run_engine restore --vault "$T7E_VAULT_A" --list \
    --template-dir "$T7E_TMPL" 2>&1)
t7f_rc=$?
assert_eq "T7-f: --list exits 0" "0" "$t7f_rc"
case "$t7f_list_out" in
    *"$t7e_ts"*) pass "T7-f: --list shows vault A backup" ;;
    *) fail "T7-f: --list shows vault A backup" "got: $t7f_list_out" ;;
esac

t7f_list_b=$(run_engine restore --vault "$T7E_VAULT_B" --list \
    --template-dir "$T7E_TMPL" 2>&1)
case "$t7f_list_b" in
    *"$t7e_ts"*) fail "T7-f: --list for vault B does NOT show vault A backup" "got: $t7f_list_b" ;;
    *) pass "T7-f: --list for vault B does not show vault A backup" ;;
esac

T8_TMPL="$TMP/t8-tmpl"; make_template "$T8_TMPL" "0.9.0"
T8_VAULT="$TMP/t8-vault"
make_conflict_vault "$T8_VAULT" "$T8_TMPL"

t8_apply1_rc=0
t8_apply1_out=$(run_engine apply --template-dir "$T8_TMPL" --vault "$T8_VAULT" 2>&1) || t8_apply1_rc=$?
assert_eq "T8: first apply exits 1 (CONFLICT)" "1" "$t8_apply1_rc"
if grepq "$t8_apply1_out" "^CONFLICT	"; then
    pass "T8: first apply emits CONFLICT"
else
    fail "T8: first apply emits CONFLICT" "got: $t8_apply1_out"
fi
t8_backup1=$(printf '%s\n' "$t8_apply1_out" | grep '^BACKUP	' | cut -f2)

cp "$T8_TMPL/_CLAUDE.md" "$T8_VAULT/_CLAUDE.md"
rm -f "$T8_VAULT/_CLAUDE.md.template-merge"

t8_apply2_out=$(run_engine apply --template-dir "$T8_TMPL" --vault "$T8_VAULT" 2>&1)
t8_apply2_rc=$?
assert_eq "T8: second apply exits 0 (OK)" "0" "$t8_apply2_rc"
if grepq "$t8_apply2_out" "^OK	"; then
    pass "T8: second apply emits OK"
else
    fail "T8: second apply emits OK" "got: $t8_apply2_out"
fi
t8_backup2=$(printf '%s\n' "$t8_apply2_out" | grep '^BACKUP	' | cut -f2)

t8_stamp=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version",""))' \
    "$T8_VAULT/.vault-template.json" 2>/dev/null || true)
assert_eq "T8: stamp == template version after second apply" "1.0.0" "$t8_stamp"

t8_slug=$(basename "$T8_VAULT" | sed 's/[^A-Za-z0-9._-]/_/g')
t8_backup_base="${THOME}/.claude/luna-upgrade-backups/$t8_slug"

if [ -n "$t8_backup1" ] && [ -n "$t8_backup2" ] && [ "$t8_backup1" != "$t8_backup2" ]; then
    pass "T8: two distinct backup dirs created"
else
    fail "T8: two distinct backup dirs created" "backup1=$t8_backup1 backup2=$t8_backup2"
fi

t8_backup_count=0
for bdir in "${t8_backup_base}"/*/; do
    [ -d "$bdir" ] && t8_backup_count=$((t8_backup_count + 1))
done
assert_eq "T8: exactly 2 backup dirs exist for this vault's slug" "2" "$t8_backup_count"

T8_COLL_TMPL="$TMP/t8-coll-tmpl"; make_template "$T8_COLL_TMPL" "1.0.0"
T8_COLL_VAULT="$TMP/t8-coll-vault"
make_luna_vault "$T8_COLL_VAULT" "0.9.0" "$T8_COLL_TMPL"
printf 'STALE HOOK\n' > "$T8_COLL_VAULT/scripts/hooks/check-commit-msg.sh"

T8_COLL_SLUG="$(basename "$T8_COLL_VAULT" | sed 's/[^A-Za-z0-9._-]/_/g')"
T8_COLL_BASE="${THOME}/.claude/luna-upgrade-backups/${T8_COLL_SLUG}"
T8_FIXED_TS="20260101T000000Z"
T8_FIRST_DEST="${T8_COLL_BASE}/${T8_FIXED_TS}"
T8_SECOND_DEST="${T8_FIRST_DEST}-2"

mkdir -p "$T8_FIRST_DEST"

t8_coll_out=$(LUNA_UPGRADE_BACKUP_TS="$T8_FIXED_TS" run_engine apply \
    --template-dir "$T8_COLL_TMPL" --vault "$T8_COLL_VAULT" 2>&1) || true
t8_coll_backup=$(printf '%s\n' "$t8_coll_out" | grep '^BACKUP	' | head -1 | cut -f2)

if [ "$(basename "$t8_coll_backup")" = "${T8_FIXED_TS}-2" ] && [ -d "$T8_SECOND_DEST" ]; then
    pass "T8-uniquifier: -2 suffix created on same-ts collision"
else
    fail "T8-uniquifier: -2 suffix created on same-ts collision" \
        "expected $T8_SECOND_DEST; backup line: '$t8_coll_backup'"
fi

t8_restore_rc=0
run_engine restore --vault "$T8_VAULT" --template-dir "$T8_TMPL" >/dev/null 2>&1 || t8_restore_rc=$?
assert_eq "T8: restore exits 0" "0" "$t8_restore_rc"

t8_restored_stamp=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version",""))' \
    "$T8_VAULT/.vault-template.json" 2>/dev/null || true)
assert_eq "T8: restore selects newest backup (pre-second-apply stamp = 0.9.0)" "0.9.0" "$t8_restored_stamp"

C1_TMPL="$TMP/c1-tmpl"; make_template "$C1_TMPL" "1.0.0"
C1_PARENT="$TMP/tmp"; mkdir -p "$C1_PARENT"
C1_VAULT="$C1_PARENT/test-vault-with-t"
make_luna_vault "$C1_VAULT" "0.9.0" "$C1_TMPL"

c1_apply_out=$(run_engine apply --template-dir "$C1_TMPL" --vault "$C1_VAULT" 2>&1) || true
c1_backup_dest=$(printf '%s\n' "$c1_apply_out" | grep '^BACKUP	' | head -1 | cut -f2)

if [ -n "$c1_backup_dest" ] && [ -f "$c1_backup_dest/manifest.tsv" ]; then
    c1_hdr=$(head -1 "$c1_backup_dest/manifest.tsv")
    case "$c1_hdr" in
        "# vault=${C1_VAULT}"*)
            pass "C1-t-in-path: manifest header vault field not truncated at 't'"
            ;;
        *)
            fail "C1-t-in-path: manifest header vault field not truncated at 't'" \
                "header='$c1_hdr' expected vault='$C1_VAULT'"
            ;;
    esac

    c1_list_out=$(run_engine restore --vault "$C1_VAULT" --template-dir "$C1_TMPL" --list 2>&1) || true
    case "$c1_list_out" in
        *"$C1_VAULT"*|*"test-vault-with-t"*) ;;
        *)  ;;
    esac
    c1_list_rc=0
    run_engine restore --vault "$C1_VAULT" --template-dir "$C1_TMPL" --list >/dev/null 2>&1 || c1_list_rc=$?
    assert_eq "C1-t-in-path: restore --list exits 0 (vault with 't' found)" "0" "$c1_list_rc"
else
    fail "C1-t-in-path: apply produced backup for vault path with 't'" \
        "apply out: $c1_apply_out"
fi

thome_backup_base="${THOME}/.claude/luna-upgrade-backups"
if [ -d "$thome_backup_base" ]; then
    _thome_count=0
    for _tbd in "$thome_backup_base"/*/; do
        [ -d "$_tbd" ] && _thome_count=$((_thome_count + 1))
    done
    if [ "$_thome_count" -gt 0 ]; then
        pass "SAFETY: backups landed under hermetic THOME ($thome_backup_base; count=$_thome_count)"
    else
        fail "SAFETY: backups landed under hermetic THOME" \
            "dir exists but is empty — HOME redirect may not have taken effect"
    fi
else
    fail "SAFETY: backups landed under hermetic THOME" \
        "no backup dir at $thome_backup_base — HOME redirect did not take effect"
fi

if [ -d "$REAL_HOME_BACKUP_DIR" ]; then
    _new_slugs=""
    for _post_slug in "$REAL_HOME_BACKUP_DIR"/*/; do
        [ -d "$_post_slug" ] || continue
        _ps_name="$(basename "$_post_slug")"
        if grepq "$_real_home_pre_slugs" -xF "$_ps_name"; then
            :
        else
            _new_slugs="${_new_slugs:+$_new_slugs }$_ps_name"
            echo "SAFETY FAIL: backup slug appeared in real HOME during suite: $REAL_HOME_BACKUP_DIR/$_ps_name" >&2
        fi
    done
    if [ -z "$_new_slugs" ]; then
        pass "SAFETY: real HOME backup dir gained no new slugs during suite"
    else
        fail "SAFETY: real HOME backup dir gained no new slugs during suite" \
            "new: $_new_slugs"
    fi
else
    pass "SAFETY: real HOME backup dir does not exist (nothing could have leaked)"
fi

C1_INJ_TMPL="$TMP/c1-inj-tmpl"; make_template "$C1_INJ_TMPL" "1.0.0"
C1_INJ_VAULT="$TMP/c1-inj-vault"
make_luna_vault "$C1_INJ_VAULT" "0.9.0" "$C1_INJ_TMPL"
printf 'STALE HOOK\n' > "$C1_INJ_VAULT/scripts/hooks/check-commit-msg.sh"

c1_inj_pre_stamp=$(python3 -c \
    'import json,sys; print(json.load(open(sys.argv[1])).get("version",""))' \
    "$C1_INJ_VAULT/.vault-template.json" 2>/dev/null || true)

c1_inj_slug="$(basename "$C1_INJ_VAULT" | sed 's/[^A-Za-z0-9._-]/_/g')"
c1_inj_block_parent="${THOME}/.claude/luna-upgrade-backups"
mkdir -p "$c1_inj_block_parent"
printf 'BLOCKING FILE\n' > "$c1_inj_block_parent/$c1_inj_slug"

c1_inj_rc=0
c1_inj_out=$(run_engine apply --template-dir "$C1_INJ_TMPL" --vault "$C1_INJ_VAULT" 2>&1) \
    || c1_inj_rc=$?

if [ "$c1_inj_rc" -ne 0 ]; then
    pass "C1-injection: apply exits non-zero when backup fails"
else
    fail "C1-injection: apply exits non-zero when backup fails" \
        "rc=0; out: $c1_inj_out"
fi

if grepq "$c1_inj_out" "^OK	"; then
    fail "C1-injection: no OK line emitted when backup fails" "got: $c1_inj_out"
else
    pass "C1-injection: no OK line emitted when backup fails"
fi

c1_inj_post_stamp=$(python3 -c \
    'import json,sys; print(json.load(open(sys.argv[1])).get("version",""))' \
    "$C1_INJ_VAULT/.vault-template.json" 2>/dev/null || true)
assert_eq "C1-injection: vault stamp unchanged after backup failure" \
    "$c1_inj_pre_stamp" "$c1_inj_post_stamp"

if grepq "$c1_inj_out" "^BACKUP	"; then
    fail "C1-injection: no false BACKUP line when backup fails" "got: $c1_inj_out"
else
    pass "C1-injection: no false BACKUP line when backup fails"
fi

rm -f "$c1_inj_block_parent/$c1_inj_slug"

C3_INJ_TMPL="$TMP/c3-inj-tmpl"; make_template "$C3_INJ_TMPL" "1.0.0"
C3_INJ_VAULT="$TMP/c3-inj-vault"
make_luna_vault "$C3_INJ_VAULT" "0.9.0" "$C3_INJ_TMPL"
printf 'STALE HOOK\n' > "$C3_INJ_VAULT/scripts/hooks/check-commit-msg.sh"

c3_apply_rc=0
c3_apply_out=$(run_engine apply --template-dir "$C3_INJ_TMPL" --vault "$C3_INJ_VAULT" 2>&1) \
    || c3_apply_rc=$?
assert_eq "C3-injection: apply succeeds (setup)" "0" "$c3_apply_rc"

c3_backup_dest=$(printf '%s\n' "$c3_apply_out" | grep '^BACKUP	' | head -1 | cut -f2)
if [ -z "$c3_backup_dest" ] || [ ! -d "$c3_backup_dest" ]; then
    fail "C3-injection: backup dir created (setup)" "apply out: $c3_apply_out"
fi

c3_existing_rel=$(grep "^existing	" "$c3_backup_dest/manifest.tsv" | grep -v "^existing	.vault-template.base$" | head -1 | cut -f2)
if [ -n "$c3_existing_rel" ] && [ -f "$c3_backup_dest/$c3_existing_rel" ]; then
    rm -f "$c3_backup_dest/$c3_existing_rel"
    pass "C3-injection: deleted existing-class file from backup (setup): $c3_existing_rel"
else
    fail "C3-injection: found deletable existing-class file in backup (setup)" \
        "existing_rel='$c3_existing_rel'; backup: $c3_backup_dest"
fi

c3_restore_rc=0
c3_restore_out=$(run_engine restore --template-dir "$C3_INJ_TMPL" --vault "$C3_INJ_VAULT" 2>&1) \
    || c3_restore_rc=$?

if [ "$c3_restore_rc" -ne 0 ]; then
    pass "C3-injection: restore exits non-zero on missing backup source"
else
    fail "C3-injection: restore exits non-zero on missing backup source" \
        "rc=0; out: $c3_restore_out"
fi

if grepq "$c3_restore_out" "^RESTORED	"; then
    fail "C3-injection: no false RESTORED line on missing backup source" \
        "got: $c3_restore_out"
else
    pass "C3-injection: no false RESTORED line on missing backup source"
fi

case "$c3_restore_out" in
    *"WARNING"*|*"missing"*|*"backup source"*)
        pass "C3-injection: WARNING about missing source printed" ;;
    *)
        fail "C3-injection: WARNING about missing source printed" \
            "got: $c3_restore_out" ;;
esac

after_vault_line=$(printf '%s\n' "$corrupt_out" | grep "$SW_CORRUPT_AFTER" | head -1)
after_state=$(printf '%s\n' "$after_vault_line" | cut -f1)
if [ -n "$after_state" ]; then
    pass "I4: after-error vault has non-empty state field in sweep output (state='$after_state')"
else
    fail "I4: after-error vault has non-empty state field in sweep output" \
        "line: $after_vault_line"
fi

I2_TMPL="$TMP/i2-tmpl"; make_template "$I2_TMPL" "1.0.0"
I2_ROOTS="$TMP/i2-roots"; mkdir -p "$I2_ROOTS"
I2_VAULT="$I2_ROOTS/i2-vault"
make_luna_vault "$I2_VAULT" "1.0.0" "$I2_TMPL"

I2_REG="$TMP/i2-malformed-reg.json"
printf 'NOT VALID JSON { broken\n' > "$I2_REG"

i2_out=$(run_engine sweep --porcelain \
    --template-dir "$I2_TMPL" \
    --roots "$I2_ROOTS" \
    --registry "$I2_REG" 2>&1)
i2_rc=$?

assert_eq "I2-malformed-registry: sweep exits 0" "0" "$i2_rc"

case "$i2_out" in
    *"WARNING"*|*"registry"*|*"could not parse"*)
        pass "I2-malformed-registry: WARNING printed for bad registry" ;;
    *)
        fail "I2-malformed-registry: WARNING printed for bad registry" "got: $i2_out" ;;
esac

case "$i2_out" in
    *"$I2_VAULT"*)
        pass "I2-malformed-registry: roots-scan vault still discovered after registry warning" ;;
    *)
        fail "I2-malformed-registry: roots-scan vault still discovered after registry warning" \
            "got: $i2_out" ;;
esac

I3_ERR_ROOTS="$TMP/i3-err-roots"; mkdir -p "$I3_ERR_ROOTS"
I3_CORRUPT="$I3_ERR_ROOTS/only-corrupt-vault"
mkdir -p "$I3_CORRUPT"
stamp_vault "$I3_CORRUPT" "0.9.0"
mkdir -p "$I3_CORRUPT/.obsidian"

I3_REG="$TMP/i3-err-reg.json"
printf '{"vaults":{}}\n' > "$I3_REG"

i3_out=$(run_engine sweep --porcelain \
    --template-dir "$T_SW_ERR" \
    --roots "$I3_ERR_ROOTS" \
    --registry "$I3_REG" 2>&1)
i3_rc=$?

assert_eq "I3-all-errored: sweep exits 0" "0" "$i3_rc"

case "$i3_out" in
    *"WARNING"*"all"*"error"*|*"WARNING"*"returned error"*)
        pass "I3-all-errored: all-errored warning printed" ;;
    *)
        fail "I3-all-errored: all-errored warning printed" "got: $i3_out" ;;
esac

i3_corrupt_line=$(printf '%s\n' "$i3_out" | grep "$I3_CORRUPT" | head -1)
case "$i3_corrupt_line" in
    error*) pass "I3-all-errored: corrupt vault line has state=error" ;;
    *) fail "I3-all-errored: corrupt vault line has state=error" "got: $i3_corrupt_line" ;;
esac

TR_HOME="$TMP/tr-home"
TR_A="$TR_HOME/work/himmel-main"
TR_B="$TR_HOME/Documents/github/himmel"
TR_VAULT="$TR_HOME/vault"
TR_REL="templates/luna-second-brain"

mk_tr_checkout() {
    local root="$1" marker="$2"
    mkdir -p "$root/$TR_REL/marketplace/.claude-plugin" "$root/$TR_REL/scripts" "$root/scripts"
    printf '{"name":"luna","plugins":[]}\n' \
        > "$root/$TR_REL/marketplace/.claude-plugin/marketplace.json"
    cat > "$root/$TR_REL/scripts/upgrade.sh" <<STUB
#!/usr/bin/env bash
set -uo pipefail
tdir=""; vdir=""; mode=dry
while [ \$# -gt 0 ]; do
    case "\$1" in
        --template-dir) tdir="\$2"; shift 2 ;;
        --vault-dir)    vdir="\$2"; shift 2 ;;
        --dry-run)      mode=dry; shift ;;
        --yes)          mode=yes; shift ;;
        *)              shift ;;
    esac
done
echo "  template : \$tdir (v9.9.9)"
echo "  vault    : \$vdir (v0.0.1)"
echo "  WRITE  MARKER.md"
if [ "\$mode" = yes ]; then printf '%s\n' "$marker" > "\$vdir/MARKER.md"; fi
exit 0
STUB
    chmod +x "$root/$TR_REL/scripts/upgrade.sh"
}

mk_tr_checkout "$TR_A" A
mk_tr_checkout "$TR_B" B
cp "$ENGINE" "$TR_A/scripts/luna-upgrade-all.sh"

mkdir -p "$TR_VAULT"
printf '{"template":"luna-second-brain","version":"0.0.1"}\n' > "$TR_VAULT/.vault-template.json"
printf '# vault\n' > "$TR_VAULT/_CLAUDE.md"

tr_out=$(HOME="$TR_HOME" HIMMEL_DIR='' bash "$TR_A/scripts/luna-upgrade-all.sh" \
    apply --vault "$TR_VAULT" 2>&1); tr_rc=$?
tr_marker=$(cat "$TR_VAULT/MARKER.md" 2>/dev/null || echo "<none>")

assert_eq "T-RESOLVE: apply exits 0" 0 "$tr_rc"
assert_eq "T-RESOLVE: vault upgraded from the INVOKING checkout" A "$tr_marker"
if grepq "$tr_out" -F "$TR_A"; then
    pass "T-RESOLVE: banner names the source checkout"
else
    fail "T-RESOLVE: banner names the source checkout" "got: $tr_out"
fi
if grepq "$tr_out" -E 'template source:.*\(own checkout\)'; then
    pass "T-RESOLVE: banner states how the template was resolved"
else
    fail "T-RESOLVE: banner states how the template was resolved" "got: $tr_out"
fi

rm -f "$TR_VAULT/MARKER.md"
HOME="$TR_HOME" HIMMEL_DIR='' bash "$TR_A/scripts/luna-upgrade-all.sh" \
    apply --vault "$TR_VAULT" --template-dir "$TR_B/$TR_REL" >/dev/null 2>&1; tr_b_rc=$?
tr_b_marker=$(cat "$TR_VAULT/MARKER.md" 2>/dev/null || echo "<none>")
assert_eq "T-RESOLVE: explicit --template-dir apply exits 0" 0 "$tr_b_rc"
assert_eq "T-RESOLVE: explicit --template-dir still wins" B "$tr_b_marker"

rm -f "$TR_VAULT/MARKER.md"
HOME="$TR_HOME" HIMMEL_DIR="$TR_B" HIMMEL_REPO="$TR_B" \
    bash "$TR_A/scripts/luna-upgrade-all.sh" apply --vault "$TR_VAULT" >/dev/null 2>&1; tr_c_rc=$?
tr_c_marker=$(cat "$TR_VAULT/MARKER.md" 2>/dev/null || echo "<none>")
assert_eq "T-RESOLVE: ambient-env apply exits 0" 0 "$tr_c_rc"
assert_eq "T-RESOLVE: own checkout beats an ambient HIMMEL_DIR/HIMMEL_REPO" A "$tr_c_marker"

TR_LOOSE="$TR_HOME/loose"
mkdir -p "$TR_LOOSE/scripts"
cp "$ENGINE" "$TR_LOOSE/scripts/luna-upgrade-all.sh"
rm -f "$TR_VAULT/MARKER.md"
HOME="$TR_HOME" HIMMEL_DIR='' HIMMEL_REPO="$TR_A" bash "$TR_LOOSE/scripts/luna-upgrade-all.sh" \
    apply --vault "$TR_VAULT" >/dev/null 2>&1; tr_d_rc=$?
tr_d_marker=$(cat "$TR_VAULT/MARKER.md" 2>/dev/null || echo "<none>")
assert_eq "T-RESOLVE: template-less checkout apply exits 0" 0 "$tr_d_rc"
assert_eq "T-RESOLVE: HIMMEL_REPO beats the \$HOME scan" A "$tr_d_marker"

T30_TMPL="$TMP/t30-tmpl"; make_template "$T30_TMPL" "0.9.0"
printf 'gitleaks-content-v1\n' > "$T30_TMPL/.gitleaks.toml"
T30_ROOTS="$TMP/t30-roots"; mkdir -p "$T30_ROOTS"
T30_VAULT="$T30_ROOTS/vault"
make_luna_vault "$T30_VAULT" "0.9.0" "$T30_TMPL"
git -C "$T30_VAULT" init -q
git -C "$T30_VAULT" config user.email "test@example.com"
git -C "$T30_VAULT" config user.name "Test"
git -C "$T30_VAULT" add -A
git -C "$T30_VAULT" commit -q -m "initial stamp 0.9.0"; t30_commit1_rc=$?
assert_eq "T30 setup: initial commit landed" "0" "$t30_commit1_rc"
printf 'gitleaks-content-v1\nlocal-allowlist-line\n' > "$T30_VAULT/.gitleaks.toml"
git -C "$T30_VAULT" add -A
git -C "$T30_VAULT" commit -q -m "add local allowlist line"; t30_commit2_rc=$?
assert_eq "T30 setup: local-edit commit landed" "0" "$t30_commit2_rc"
assert_eq "T30 setup: working tree is clean (matches the incident's shape)" "" "$(git -C "$T30_VAULT" status --porcelain)"
printf '{"metadata":{"version":"1.0.0"}}\n' > "$T30_TMPL/marketplace/.claude-plugin/marketplace.json"
printf 'gitleaks-content-v2\n' > "$T30_TMPL/.gitleaks.toml"

t30_sweep=$(run_engine sweep --porcelain --template-dir "$T30_TMPL" --roots "$T30_ROOTS" 2>&1)
t30_line=$(printf '%s\n' "$t30_sweep" | grep "$T30_VAULT" | head -1)
case "$t30_line" in
    local-config-edits*) pass "T30 sweep classifies local-config-edits, not clean-upgrade" ;;
    *) fail "T30 sweep classifies local-config-edits, not clean-upgrade" "got: $t30_line" ;;
esac

t31_rc=0
t31_out=$(run_engine apply --template-dir "$T30_TMPL" --vault "$T30_VAULT" 2>&1) || t31_rc=$?
assert_eq "T31 withheld-local-edits-only apply exits 3" "3" "$t31_rc"
if grepq "$t31_out" "^NEEDS-RECONCILE	$T30_VAULT\$"; then
    pass "T31 apply emits the NEEDS-RECONCILE signal line"
else
    fail "T31 apply emits the NEEDS-RECONCILE signal line" "got: $t31_out"
fi
if grepq "$t31_out" "^PARTIAL	"; then
    fail "T31 the signal is not PARTIAL" "got: $t31_out"
else
    pass "T31 the signal is not PARTIAL"
fi
t31_stamp=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version",""))' "$T30_VAULT/.vault-template.json" 2>/dev/null)
assert_eq "T31 stamp NOT advanced" "0.9.0" "$t31_stamp"

for opt in --vault --roots --registry --template-dir --from; do
    python3 - "$ENGINE" "$opt" <<'PY'
import subprocess, sys
engine, option = sys.argv[1:]
for suffix in ([], ["--roots", "--help"], [""]):
    p = subprocess.run(["bash", engine, "sweep", option, *suffix],
                       capture_output=True, text=True, timeout=20)
    if p.returncode != 2 or p.stderr.strip() != f"luna-upgrade-all: {option} needs a value":
        sys.exit(f"unexpected result for {option} {suffix}: {p.returncode} {p.stderr}")
PY
    assert_eq "$opt without a value is a bounded usage error" "0" "$?"
done

echo
if [ "$FAILED" -eq 0 ]; then
    echo "All luna-upgrade-all tests passed."
else
    echo "$FAILED test(s) failed."
    exit 1
fi
