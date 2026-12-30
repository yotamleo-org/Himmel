#!/usr/bin/env bash
# Tests for scripts/upgrade.sh (content-preserving vault/template upgrade).
# Each case builds a throwaway template + vault under a temp dir and passes explicit --template-dir / --vault-dir.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
UPGRADE="$HERE/upgrade.sh"

FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1 — $2"; FAILED=$((FAILED + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$2', got '$3'"; fi; }

PY=""
SHA256=()
_resolve_py() {
    for c in python3 python; do
        command -v "$c" >/dev/null 2>&1 && [ "$("$c" -c 'print(1)' 2>/dev/null)" = "1" ] && { PY="$c"; return 0; }
    done
    return 1
}
_resolve_py || { echo "SKIP all — no working python (python3/python) on PATH"; exit 0; }
command -v git >/dev/null 2>&1 || { echo "SKIP all — git not on PATH"; exit 0; }
if command -v sha256sum >/dev/null 2>&1; then
    SHA256=(sha256sum)
elif command -v shasum >/dev/null 2>&1; then
    SHA256=(shasum -a 256)
else
    echo "SKIP all — no SHA-256 tool (sha256sum/shasum) on PATH"
    exit 0
fi

TMP=$(mktemp -d -t luna-upgrade.XXXXXX)
trap 'rm -rf "$TMP"' EXIT

check_nested_heredoc_quotes() {
    "$PY" - "$1" <<'PY'
import pathlib, re, sys
text = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
# Group 1 captures the '-' of a <<- opener, or is None (not merely empty)
# for plain <<. Bash strips leading TABS from a <<- terminator line only;
# a plain << terminator must stay at column zero. (?(1)\t*) applies that
# asymmetry: tabs before the terminator are permitted only when group 1
# actually matched '-'.
pattern = re.compile(r"\$\([^)]*?<<(-)?\s*'([A-Za-z_][A-Za-z_0-9]*)'[^\n]*\n(.*?)^(?(1)\t*)\2[ \t]*$", re.M | re.S)
failed = False
for match in pattern.finditer(text):
    body = match.group(3)
    for quote in ("'", "`"):
        if body.count(quote) % 2:
            line = text.count("\n", 0, match.start()) + 1
            print("%s:%s: unbalanced %r in nested heredoc" % (sys.argv[1], line, quote))
            failed = True
sys.exit(1 if failed else 0)
PY
}

cat > "$TMP/bash32-repro.sh" <<'REPRO'
#!/usr/bin/env bash
M="$(python3 - 2>/dev/null <<'PY'
# this script's own writer
PY
)"
echo "tail (paren)"
REPRO
check_nested_heredoc_quotes "$UPGRADE"; rc=$?
assert_eq "T0 upgrade nested heredocs have balanced quotes" "0" "$rc"
check_nested_heredoc_quotes "$TMP/bash32-repro.sh"; rc=$?
assert_eq "T0 structural RED control rejects reporter repro" "1" "$rc"
"$PY" - "$TMP" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
repro = (root / "bash32-repro.sh").read_text(encoding="utf-8")
(root / "bash32-fixed.sh").write_text(repro.replace("script's", "script"), encoding="utf-8")
(root / "bash32-backtick.sh").write_text(repro.replace("script's", "script`s"), encoding="utf-8")
(root / "bash32-multiline.sh").write_text(repro.replace("$(python3", "$(\npython3"), encoding="utf-8")
# <<- opener with a TAB-indented terminator: bash strips the leading tab,
# so this is a real, unbalanced heredoc.
tab_repro = repro.replace("<<'PY'", "<<-'PY'")
tab_repro = tab_repro.replace("\n# this script's own writer\n", "\n\t# this script's own writer\n")
tab_repro = tab_repro.replace("\nPY\n", "\n\tPY\n")
(root / "bash32-tab-repro.sh").write_text(tab_repro, encoding="utf-8")
# Same <<- + tab-terminator shape, but balanced — proves the fix matches
# the tab terminator without spuriously flagging it every time.
(root / "bash32-tab-fixed.sh").write_text(tab_repro.replace("script's", "script"), encoding="utf-8")
# Plain << (no dash) with a TAB-indented "PY" line before the real,
# column-zero terminator: bash never strips tabs for a plain heredoc, so
# that tab-indented line is body text, not a terminator. The checker must
# keep scanning past it to the real terminator and still catch the
# unmatched apostrophe in the body.
notab_guard = repro.replace(
    "<<'PY'\n# this script's own writer\n",
    "<<'PY'\n\tPY\n# this script's own writer\n",
)
(root / "bash32-notab-guard.sh").write_text(notab_guard, encoding="utf-8")
PY
check_nested_heredoc_quotes "$TMP/bash32-fixed.sh"; rc=$?
assert_eq "T0 structural control accepts repaired repro" "0" "$rc"
for fixture in backtick multiline; do
    check_nested_heredoc_quotes "$TMP/bash32-$fixture.sh"; rc=$?
    assert_eq "T0 structural RED control rejects $fixture repro" "1" "$rc"
done

check_nested_heredoc_quotes "$TMP/bash32-tab-repro.sh"; rc=$?
assert_eq "T0 structural RED control rejects tab-indented <<- terminator repro" "1" "$rc"
check_nested_heredoc_quotes "$TMP/bash32-tab-fixed.sh"; rc=$?
assert_eq "T0 structural control accepts balanced <<- tab-terminator repro" "0" "$rc"
check_nested_heredoc_quotes "$TMP/bash32-notab-guard.sh"; rc=$?
assert_eq "T0 structural control still requires column-zero terminator for plain << (tab line is not a terminator)" "1" "$rc"

bash32="${BASH32:-}"
if [ -z "$bash32" ]; then
    for candidate in bash-3.2 bash32 bash3.2 bash /bin/bash; do
        if command -v "$candidate" >/dev/null 2>&1; then
            case "$("$candidate" --version 2>/dev/null)" in
                *'version 3.2.'*) bash32="$candidate"; break ;;
            esac
        fi
    done
fi
if [ -n "$bash32" ]; then
    # shellcheck disable=SC2016
    if [ "$("$bash32" -c 'printf "%s.%s" "${BASH_VERSINFO[0]}" "${BASH_VERSINFO[1]}"')" = "3.2" ]; then
        "$bash32" -n "$UPGRADE"; rc=$?
        assert_eq "T0 real bash 3.2 parses upgrade" "0" "$rc"
        "$bash32" -n "$TMP/bash32-repro.sh" 2>/dev/null; rc=$?
        assert_eq "T0 real bash 3.2 rejects reporter repro" "2" "$rc"
    else
        fail "T0 bash 3.2 interpreter" "$bash32 is not bash 3.2"
    fi
else
    echo "SKIP T0 real bash 3.2 — not available; structural gate ran"
fi

sha_of() { if [ -f "$1" ]; then "${SHA256[@]}" "$1" | cut -d' ' -f1; else echo MISSING; fi; }

make_template() {
    local d="$1" ver="$2"
    mkdir -p "$d/marketplace/.claude-plugin" "$d/scripts/hooks" "$d/.obsidian/plugins/calendar" "$d/_Templates" "$d/docs" "$d/50-Journal"
    printf '{"metadata":{"version":"%s"}}\n' "$ver" > "$d/marketplace/.claude-plugin/marketplace.json"
    printf '# Operating Manual\n\nline-a\nline-b\nline-c\n' > "$d/_CLAUDE.md"
    printf '#!/usr/bin/env bash\necho "template no-force-push vTEMPLATE"\n' > "$d/scripts/hooks/check-no-force-push.sh"
    printf '%s\n' '["dataview","calendar","new"]' > "$d/.obsidian/community-plugins.json"
    printf '{"weekStart":"locale","wordsPerDot":250}\n' > "$d/.obsidian/plugins/calendar/data.json"
    printf 'CALENDAR-MAIN-JS-TEMPLATE\n' > "$d/.obsidian/plugins/calendar/main.js"
    printf '# Optional plugins\n\n| Plugin | License |\n| --- | --- |\n| Charts | AGPL |\n' > "$d/.obsidian/PLUGINS-SETUP.md"
    printf '# Daily Note Template\n{{date}}\n' > "$d/_Templates/Daily-Note.md"
    printf '.env\n.env.*\n' > "$d/.gitignore"
    printf 'DEFAULT_X=1\n' > "$d/.env.example"
    printf '# Vault README vTEMPLATE\n' > "$d/README.md"
    printf '# template doc\n' > "$d/docs/guide.md"
}

stamp_vault() {
    local d="$1" ver="$2"
    [ -z "$ver" ] && return 0
    printf '{"template":"luna-second-brain","version":"%s","upgraded_at":"2026-01-01T00:00:00Z"}\n' "$ver" > "$d/.vault-template.json"
}

sha_of_str() { printf '%s\n' "$1" | "${SHA256[@]}" | cut -d' ' -f1; }

run_upgrade() { bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" "$@"; }

T="$TMP/t1-tmpl"; V="$TMP/t1-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; stamp_vault "$V" "1.0.0"
out=$(run_upgrade --yes 2>&1); rc=$?
assert_eq "T1 equal-version rc" "0" "$rc"
case "$out" in *already*current*) pass "T1 equal-version reports already-current" ;; *) fail "T1 equal-version reports already-current" "got: $out" ;; esac

T="$TMP/t1b-tmpl"; V="$TMP/t1b-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/scripts/hooks"; stamp_vault "$V" "0.9.0"
printf 'STALE\n' > "$V/scripts/hooks/check-no-force-push.sh"
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T1b behind-version rc" "0" "$rc"
assert_eq "T1b behind-version ran (hook updated)" "$(sha_of "$T/scripts/hooks/check-no-force-push.sh")" "$(sha_of "$V/scripts/hooks/check-no-force-push.sh")"

T="$TMP/t2-tmpl"; V="$TMP/t2-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/scripts/hooks"; stamp_vault "$V" "0.1.0"
printf '#!/usr/bin/env bash\necho "USER HACKED THIS"\n' > "$V/scripts/hooks/check-no-force-push.sh"
run_upgrade --yes >/dev/null 2>&1
assert_eq "T2 diverged script restored to template" "$(sha_of "$T/scripts/hooks/check-no-force-push.sh")" "$(sha_of "$V/scripts/hooks/check-no-force-push.sh")"

T="$TMP/t3-tmpl"; V="$TMP/t3-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/.obsidian"; stamp_vault "$V" "0.1.0"
printf '%s\n' '["dataview","calendar","user-added"]' > "$V/.obsidian/community-plugins.json"
run_upgrade --yes >/dev/null 2>&1
merged=$("$PY" -c 'import json,sys;print(",".join(sorted(json.load(open(sys.argv[1])))))' "$V/.obsidian/community-plugins.json")
assert_eq "T3 merge keeps user-added + adds new" "calendar,dataview,new,user-added" "$merged"

T="$TMP/t4-tmpl"; V="$TMP/t4-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/.obsidian/plugins/calendar"; stamp_vault "$V" "0.1.0"
printf '{"weekStart":"monday","wordsPerDot":999}\n' > "$V/.obsidian/plugins/calendar/data.json"
before=$(sha_of "$V/.obsidian/plugins/calendar/data.json")
run_upgrade --yes >/dev/null 2>&1
assert_eq "T4 existing data.json untouched" "$before" "$(sha_of "$V/.obsidian/plugins/calendar/data.json")"

T="$TMP/t5-tmpl"; V="$TMP/t5-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/.vault-template.base"; stamp_vault "$V" "0.1.0"
cp "$T/_CLAUDE.md" "$V/.vault-template.base/_CLAUDE.md"
printf '# Operating Manual\n\nline-a\nline-b\nline-c\nVAULT-ADDED-TAIL\n' > "$V/_CLAUDE.md"
printf '# Operating Manual v2\n\nline-a\nline-b\nline-c\n' > "$T/_CLAUDE.md"
run_upgrade --yes >/dev/null 2>&1
merged="$V/_CLAUDE.md"
if grep -q 'VAULT-ADDED-TAIL' "$merged" && grep -q 'Operating Manual v2' "$merged"; then pass "T5 clean merge keeps both edits"; else fail "T5 clean merge keeps both edits" "got: $(cat "$merged")"; fi
if [ ! -f "$V/_CLAUDE.md.template-merge" ]; then pass "T5 no conflict sidecar on clean merge"; else fail "T5 no conflict sidecar on clean merge" "sidecar present"; fi
assert_eq "T5 base snapshot advanced to theirs" "$(sha_of "$T/_CLAUDE.md")" "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"

T="$TMP/t6-tmpl"; V="$TMP/t6-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/.vault-template.base"; stamp_vault "$V" "0.1.0"
cp "$T/_CLAUDE.md" "$V/.vault-template.base/_CLAUDE.md"
printf '# Operating Manual OURS\n\nline-a\nline-b\nline-c\n' > "$V/_CLAUDE.md"
printf '# Operating Manual THEIRS\n\nline-a\nline-b\nline-c\n' > "$T/_CLAUDE.md"
ours_before=$(sha_of "$V/_CLAUDE.md")
out=$(run_upgrade --yes 2>&1); rc=$?
assert_eq "T6 conflict leaves _CLAUDE.md untouched" "$ours_before" "$(sha_of "$V/_CLAUDE.md")"
if [ -f "$V/_CLAUDE.md.template-merge" ]; then pass "T6 conflict writes sidecar"; else fail "T6 conflict writes sidecar" "no sidecar"; fi
case "$out" in *_CLAUDE.md.template-merge*|*conflict*|*CONFLICT*) pass "T6 conflict alerts loudly" ;; *) fail "T6 conflict alerts loudly" "got: $out" ;; esac
if [ "$rc" -ne 0 ]; then pass "T6 conflict exits non-zero"; else fail "T6 conflict exits non-zero" "rc=0"; fi
got_ver=$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$V/.vault-template.json" 2>/dev/null)
assert_eq "T6 conflict does not advance the stamp" "0.1.0" "$got_ver"

sec_base() { printf '# Operating Manual\n\nline-a\n\n## Repo conventions\n\n- never edit on main\n- all changes via PR\n\n## Tail\n\nline-z\n'; }
sec_gone() { printf '# Operating Manual\n\nline-a\n\n## Tail\n\nline-z\n'; }
for variant in unchanged modified; do
    T="$TMP/t6s-$variant-tmpl"; V="$TMP/t6s-$variant-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/.vault-template.base"; stamp_vault "$V" "0.1.0"
    sec_base > "$V/.vault-template.base/_CLAUDE.md"
    sec_gone > "$V/_CLAUDE.md"
    if [ "$variant" = unchanged ]; then sec_base > "$T/_CLAUDE.md"
    else sec_base | sed 's/all changes via PR/all changes via reviewed PR/' > "$T/_CLAUDE.md"; fi
    out=$(run_upgrade --yes 2>&1); rc=$?
    assert_eq "T6s-$variant first run exits 0" "0" "$rc"
    assert_eq "T6s-$variant section stays deleted" "$(sha_of_str "$(sec_gone)")" "$(sha_of_str "$(cat "$V/_CLAUDE.md")")"
    if [ ! -f "$V/_CLAUDE.md.template-merge" ]; then pass "T6s-$variant no sidecar"; else fail "T6s-$variant no sidecar" "sidecar present"; fi
    assert_eq "T6s-$variant base advanced to theirs" "$(sha_of "$T/_CLAUDE.md")" "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"
    got_ver=$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$V/.vault-template.json" 2>/dev/null)
    assert_eq "T6s-$variant stamp advanced" "1.0.0" "$got_ver"
    if [ "$variant" = modified ]; then
        case "$out" in *"deleted by the vault"*"all changes via reviewed PR"*) pass "T6s-modified report names the dropped template change" ;; *) fail "T6s-modified report names the dropped template change" "got: $out" ;; esac
    fi
    make_template_ver_bump() { printf '{"metadata":{"version":"1.0.1"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"; }
    make_template_ver_bump
    run_upgrade --yes >/dev/null 2>&1; rc2=$?
    assert_eq "T6s-$variant second run exits 0" "0" "$rc2"
    if [ ! -f "$V/_CLAUDE.md.template-merge" ]; then pass "T6s-$variant second run no sidecar"; else fail "T6s-$variant second run no sidecar" "sidecar present"; fi
    assert_eq "T6s-$variant second run section still deleted" "$(sha_of_str "$(sec_gone)")" "$(sha_of_str "$(cat "$V/_CLAUDE.md")")"
done

T="$TMP/t6d-tmpl"; V="$TMP/t6d-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/.vault-template.base"; stamp_vault "$V" "0.1.0"
printf '# Operating Manual\n\nfoo\nbar\n\n## Tail\n\nline-z\n' > "$V/.vault-template.base/_CLAUDE.md"
printf '# Operating Manual\n\n=======\nvault-text\n\n## Tail\n\nline-z\n' > "$V/_CLAUDE.md"
printf '# Operating Manual\n\nx\ny\n\n## Tail\n\nline-z\n' > "$T/_CLAUDE.md"
out=$(run_upgrade --yes 2>&1); rc=$?
if grep -q 'vault-text' "$V/_CLAUDE.md"; then pass "T6d setext ======= hunk keeps the vault text"; else fail "T6d setext ======= hunk keeps the vault text" "vault text dropped"; fi
if [ -f "$V/_CLAUDE.md.template-merge" ]; then pass "T6d setext ======= hunk conflicts to the sidecar"; else fail "T6d setext ======= hunk conflicts to the sidecar" "no sidecar"; fi
if [ "$rc" -ne 0 ]; then pass "T6d setext ======= hunk exits non-zero"; else fail "T6d setext ======= hunk exits non-zero" "rc=0"; fi

lit_base() { printf '# Operating Manual\n\n<<<<<<< example\nyours\n=======\ntheirs\n>>>>>>> example\n\n## Repo conventions\n\n- never edit on main\n\n## Tail\n\nline-z\n'; }
T="$TMP/t6e-tmpl"; V="$TMP/t6e-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/.vault-template.base"; stamp_vault "$V" "0.1.0"
lit_base > "$V/.vault-template.base/_CLAUDE.md"
lit_base | sed '/^## Repo conventions$/,/^- never edit on main$/d' > "$V/_CLAUDE.md"
lit_base | sed 's/never edit on main/never edit on trunk/' > "$T/_CLAUDE.md"
out=$(run_upgrade --yes 2>&1); rc=$?
assert_eq "T6e literal markers in the manual: deletion resolves, exits 0" "0" "$rc"
if grep -q '^<<<<<<< example$' "$V/_CLAUDE.md" && grep -q '^>>>>>>> example$' "$V/_CLAUDE.md" && ! grep -q 'Repo conventions' "$V/_CLAUDE.md"; then pass "T6e literal marker lines kept, deleted section stays deleted"; else fail "T6e literal marker lines kept, deleted section stays deleted" "got: $(cat "$V/_CLAUDE.md")"; fi
if [ ! -f "$V/_CLAUDE.md.template-merge" ]; then pass "T6e no sidecar"; else fail "T6e no sidecar" "sidecar present"; fi

T="$TMP/t7-tmpl"; V="$TMP/t7-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/.obsidian"; stamp_vault "$V" "0.1.0"
printf '# Optional plugins\n\n| Plugin | License |\n| --- | --- |\n| OldPlugin | MIT |\n' > "$V/.obsidian/PLUGINS-SETUP.md"
out=$(run_upgrade --yes 2>&1)
case "$out" in *"manual-install table"*) pass "T7 reprints PLUGINS-SETUP when changed" ;; *) fail "T7 reprints PLUGINS-SETUP when changed" "got: $out" ;; esac

T="$TMP/t8-tmpl"; V="$TMP/t8-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
run_upgrade --yes >/dev/null 2>&1
out=$(run_upgrade --yes 2>&1); rc=$?
assert_eq "T8 second-run rc" "0" "$rc"
case "$out" in *already*current*) pass "T8 second run is a no-op" ;; *) fail "T8 second run is a no-op" "got: $out" ;; esac

T="$TMP/t9-tmpl"; V="$TMP/t9-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/scripts/hooks"; stamp_vault "$V" "0.1.0"
printf 'STALE\n' > "$V/scripts/hooks/check-no-force-push.sh"
before=$(find "$V" -type f -exec "${SHA256[@]}" {} \; | sort)
run_upgrade --dry-run >/dev/null 2>&1; rc=$?
after=$(find "$V" -type f -exec "${SHA256[@]}" {} \; | sort)
assert_eq "T9 dry-run rc" "0" "$rc"
assert_eq "T9 dry-run made zero changes" "$before" "$after"

T="$TMP/t10-tmpl"; V="$TMP/t10-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/scripts/hooks"
printf 'STALE\n' > "$V/scripts/hooks/check-no-force-push.sh"
[ ! -f "$V/.vault-template.json" ] || rm -f "$V/.vault-template.json"
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T10 pre-versioning rc" "0" "$rc"
if [ -f "$V/.vault-template.json" ]; then pass "T10 stamp written at end"; else fail "T10 stamp written at end" "no stamp"; fi
got_ver=$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$V/.vault-template.json" 2>/dev/null)
assert_eq "T10 stamp records template version" "1.0.0" "$got_ver"

T="$TMP/t12-tmpl"; V="$TMP/t12-vault"; make_template "$T" "1.0.0"
mkdir -p "$T/50-Journal" "$V/50-Journal/Daily" "$V/scripts/hooks"; stamp_vault "$V" "0.1.0"
printf '# Vault Index (template ships this; skip-classed)\n' > "$T/index.md"
printf '# Journal index template\n' > "$T/50-Journal/_index.md"
printf '# MY EDITED INDEX — keep me\n' > "$V/index.md"
printf '# MY EDITED JOURNAL INDEX\n' > "$V/50-Journal/_index.md"
printf 'my private daily note body\n' > "$V/50-Journal/Daily/2026-06-19.md"
printf 'SECRET=should-never-be-touched\n' > "$V/.env"
printf 'STALE\n' > "$V/scripts/hooks/check-no-force-push.sh"
ut_before=$( { sha_of "$V/index.md"; sha_of "$V/50-Journal/_index.md"; sha_of "$V/50-Journal/Daily/2026-06-19.md"; sha_of "$V/.env"; } )
run_upgrade --yes >/dev/null 2>&1
ut_after=$( { sha_of "$V/index.md"; sha_of "$V/50-Journal/_index.md"; sha_of "$V/50-Journal/Daily/2026-06-19.md"; sha_of "$V/.env"; } )
assert_eq "T12 user content (shipped-skip + never-shipped + .env) untouched" "$ut_before" "$ut_after"
assert_eq "T12 the run still applied the owned file" "$(sha_of "$T/scripts/hooks/check-no-force-push.sh")" "$(sha_of "$V/scripts/hooks/check-no-force-push.sh")"

T="$TMP/t13-tmpl"; V="$TMP/t13-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/scripts/hooks"; stamp_vault "$V" "2.0.0"
printf 'STALE\n' > "$V/scripts/hooks/check-no-force-push.sh"
before=$(find "$V" -type f -exec "${SHA256[@]}" {} \; | sort)
out=$(run_upgrade --yes 2>&1); rc=$?
after=$(find "$V" -type f -exec "${SHA256[@]}" {} \; | sort)
assert_eq "T13 vault-ahead rc" "0" "$rc"
case "$out" in *already*current*) pass "T13 vault-ahead reports already-current" ;; *) fail "T13 vault-ahead reports already-current" "got: $out" ;; esac
assert_eq "T13 vault-ahead made zero changes" "$before" "$after"

T="$TMP/t14-tmpl"; V="$TMP/t14-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/.obsidian"; stamp_vault "$V" "0.1.0"
printf '%s\n' '{"corrupt":"not an array"}' > "$V/.obsidian/community-plugins.json"
cp_before=$(sha_of "$V/.obsidian/community-plugins.json")
out=$(run_upgrade --yes 2>&1)
assert_eq "T14 malformed community-plugins untouched" "$cp_before" "$(sha_of "$V/.obsidian/community-plugins.json")"
case "$out" in *"not a JSON array"*|*"unreadable"*) pass "T14 malformed community-plugins warns" ;; *) fail "T14 malformed community-plugins warns" "got: $out" ;; esac

T="$TMP/t15-tmpl"; V="$TMP/t15-vault"; make_template "$T" "1.0.0"
mkdir -p "$T/scripts/extra" "$V/scripts" "$V/.obsidian"; stamp_vault "$V" "0.1.0"
printf '#!/usr/bin/env bash\necho extra\n' > "$T/scripts/extra/tool.sh"
printf '%s\n' '["dataview"]' > "$V/.obsidian/community-plugins.json"
printf 'I AM A FILE NOT A DIR\n' > "$V/scripts/extra"
out=$(run_upgrade --yes 2>&1); rc=$?
if [ "$rc" -ne 0 ]; then pass "T15 write-failure exits non-zero"; else fail "T15 write-failure exits non-zero" "rc=0"; fi
case "$out" in *"NOT writing the version stamp"*) pass "T15 write-failure refuses the stamp" ;; *) fail "T15 write-failure refuses the stamp" "got: $out" ;; esac
got_ver=$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$V/.vault-template.json" 2>/dev/null)
assert_eq "T15 write-failure does not advance stamp" "0.1.0" "$got_ver"

T16HOME="$TMP/t16-home"; T="$T16HOME/github/himmel/templates/luna-second-brain"; make_template "$T" "1.0.0"
V="$TMP/t16-vault"; mkdir -p "$V/scripts/hooks"; stamp_vault "$V" "0.1.0"
printf 'STALE\n' > "$V/scripts/hooks/check-no-force-push.sh"
out=$(env -u HIMMEL_DIR HOME="$T16HOME" bash "$UPGRADE" --vault-dir "$V" --dry-run 2>&1); rc=$?
assert_eq "T16 candidate-path rc" "0" "$rc"
case "$out" in *"t16-home/github/himmel/templates/luna-second-brain"*) pass "T16 resolves via generic candidate path" ;; *) fail "T16 resolves via generic candidate path" "got: $out" ;; esac
case "$out" in *"multiple himmel checkouts"*) fail "T16 single clone: no false multi-checkout warn" "warned: $out" ;; *) pass "T16 single clone: no false multi-checkout warn (dedup branch)" ;; esac

T17HOME="$TMP/t17-home"; CAND="$T17HOME/github/himmel/templates/luna-second-brain"; make_template "$CAND" "9.9.9"
HD="$TMP/t17-hd"; make_template "$HD/templates/luna-second-brain" "2.0.0"
TDARG="$TMP/t17-td"; make_template "$TDARG" "3.0.0"
V="$TMP/t17-vault"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
out=$(HOME="$T17HOME" HIMMEL_DIR="$HD" bash "$UPGRADE" --vault-dir "$V" --dry-run 2>&1)
case "$out" in *"t17-hd/templates/luna-second-brain"*) pass "T17a HIMMEL_DIR wins over candidate path" ;; *) fail "T17a HIMMEL_DIR wins over candidate path" "got: $out" ;; esac
case "$out" in *"t17-home/github/himmel"*) fail "T17a HIMMEL_DIR wins over candidate path" "candidate leaked: $out" ;; *) pass "T17a candidate path not used when HIMMEL_DIR set" ;; esac
out=$(HOME="$T17HOME" HIMMEL_DIR="$HD" bash "$UPGRADE" --template-dir "$TDARG" --vault-dir "$V" --dry-run 2>&1)
case "$out" in *"t17-td"*) pass "T17b --template-dir wins over HIMMEL_DIR + candidate" ;; *) fail "T17b --template-dir wins over HIMMEL_DIR + candidate" "got: $out" ;; esac

V="$TMP/t18-iso/vault"; mkdir -p "$V"
out=$(env -u HIMMEL_DIR HOME="$TMP/t18-emptyhome" bash "$UPGRADE" --vault-dir "$V" --dry-run 2>&1); rc=$?
assert_eq "T18 no-resolve rc" "2" "$rc"
case "$out" in *"set HIMMEL_DIR"*) pass "T18 prints the set-HIMMEL_DIR hint" ;; *) fail "T18 prints the set-HIMMEL_DIR hint" "got: $out" ;; esac

T19HOME="$TMP/t19-home"
make_template "$T19HOME/github/himmel/templates/luna-second-brain" "1.1.1"
make_template "$T19HOME/Documents/github/himmel/templates/luna-second-brain" "2.2.2"
V="$TMP/t19-vault"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
out=$(env -u HIMMEL_DIR HOME="$T19HOME" bash "$UPGRADE" --vault-dir "$V" --dry-run 2>&1); rc=$?
assert_eq "T19 multi-checkout rc" "0" "$rc"
case "$out" in *"multiple himmel checkouts"*) pass "T19 warns on multiple distinct checkouts" ;; *) fail "T19 warns on multiple distinct checkouts" "got: $out" ;; esac
case "$out" in *"(v1.1.1)"*) pass "T19 resolves to first candidate (github/himmel, v1.1.1)" ;; *) fail "T19 resolves to first candidate (github/himmel, v1.1.1)" "got: $out" ;; esac
case "$out" in *"(v2.2.2)"*) fail "T19 must not pick the later Documents candidate" "v2.2.2 leaked: $out" ;; *) pass "T19 does not pick the later Documents candidate" ;; esac

T20HOME="$TMP/t20-home"
mkdir -p "$T20HOME/github/himmel/templates/luna-second-brain"
make_template "$T20HOME/Documents/github/himmel/templates/luna-second-brain" "3.3.3"
V="$TMP/t20-vault"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
out=$(env -u HIMMEL_DIR HOME="$T20HOME" bash "$UPGRADE" --vault-dir "$V" --dry-run 2>&1); rc=$?
assert_eq "T20 decoy-skip rc" "0" "$rc"
case "$out" in *"(v3.3.3)"*) pass "T20 skips the decoy and resolves the valid candidate" ;; *) fail "T20 skips the decoy and resolves the valid candidate" "got: $out" ;; esac
case "$out" in *"multiple himmel checkouts"*) fail "T20 must not warn (only one valid)" "warned: $out" ;; *) pass "T20 no false multi-checkout warn with a decoy present" ;; esac

T21BASE="$TMP/t21-base"
mkdir -p "$T21BASE/himmel/templates/luna-second-brain"
make_template "$T21BASE/ztools-himmel/templates/luna-second-brain" "4.4.4"
V="$T21BASE/vault"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
out=$(env -u HIMMEL_DIR HOME="$TMP/t21-emptyhome" bash "$UPGRADE" --vault-dir "$V" --dry-run 2>&1); rc=$?
assert_eq "T21 sibling decoy-skip rc" "0" "$rc"
case "$out" in *"(v4.4.4)"*) pass "T21 sibling scan skips the decoy and resolves the valid sibling" ;; *) fail "T21 sibling scan skips the decoy and resolves the valid sibling" "got: $out" ;; esac
case "$out" in *"multiple himmel checkouts"*) fail "T21 sibling must not warn (only one valid)" "warned: $out" ;; *) pass "T21 sibling no false multi-checkout warn with a decoy present" ;; esac

T22BASE="$TMP/t22-base"
make_template "$T22BASE/himmel/templates/luna-second-brain" "5.5.5"
make_template "$T22BASE/zzz-himmel/templates/luna-second-brain" "6.6.6"
V="$T22BASE/vault"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
out=$(env -u HIMMEL_DIR HOME="$TMP/t22-emptyhome" bash "$UPGRADE" --vault-dir "$V" --dry-run 2>&1); rc=$?
assert_eq "T22 sibling multi rc" "0" "$rc"
case "$out" in *"multiple himmel checkouts"*) pass "T22 sibling scan warns on multiple distinct checkouts" ;; *) fail "T22 sibling scan warns on multiple distinct checkouts" "got: $out" ;; esac
case "$out" in *"(v5.5.5)"*) pass "T22 sibling resolves to explicit 'himmel' first" ;; *) fail "T22 sibling resolves to explicit 'himmel' first" "got: $out" ;; esac
case "$out" in *"(v6.6.6)"*) fail "T22 must not pick the later glob match zzz-himmel" "v6.6.6 leaked: $out" ;; *) pass "T22 sibling does not pick the later glob match" ;; esac

T="$TMP/t23-tmpl"; V="$TMP/t23-vault"; make_template "$T" "2.0.0"; mkdir -p "$V/scripts/hooks"; stamp_vault "$V" "1.0.0"
printf 'STALE\n' > "$V/scripts/hooks/check-no-force-push.sh"
before=$(find "$V" -type f -exec "${SHA256[@]}" {} \; | sort)
out=$(run_upgrade --check 2>&1); rc=$?
after=$(find "$V" -type f -exec "${SHA256[@]}" {} \; | sort)
assert_eq "T23 --check behind rc" "0" "$rc"
case "$out" in *"template v2.0.0 available"*) pass "T23 --check prints the upgrade-available nudge" ;; *) fail "T23 --check prints the upgrade-available nudge" "got: $out" ;; esac
assert_eq "T23 --check made zero changes" "$before" "$after"
case "$out" in *"==> luna-second-brain upgrade"*) fail "T23 --check must not print the upgrade banner" "got: $out" ;; *) pass "T23 --check emits no upgrade banner/plan" ;; esac

T="$TMP/t24-tmpl"; V="$TMP/t24-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; stamp_vault "$V" "1.0.0"
out=$(run_upgrade --check 2>&1); rc=$?
assert_eq "T24 --check current rc" "0" "$rc"
case "$out" in *"vault is current (v1.0.0)"*) pass "T24 --check reports current" ;; *) fail "T24 --check reports current" "got: $out" ;; esac

T="$TMP/t25-tmpl"; V="$TMP/t25-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"
out=$(run_upgrade --check 2>&1); rc=$?
assert_eq "T25 --check un-stamped rc" "0" "$rc"
case "$out" in *"(vault is v0.0.0)"*) pass "T25 --check treats un-stamped vault as v0.0.0 (available)" ;; *) fail "T25 --check treats un-stamped vault as v0.0.0 (available)" "got: $out" ;; esac

REALTMPL="$(cd "$HERE/.." && pwd)"
VC="$TMP/luna-fixture"
mkdir -p "$VC"
(cd "$REALTMPL" && tar -cf - .) | (cd "$VC" && tar -xf -)
rm -rf "$VC/.git"
stamp_vault "$VC" "0.0.1"
printf '# stale setup\n' > "$VC/scripts/setup.sh"
mkdir -p "$VC/50-Journal/Daily" "$VC/.vault-template.base"
printf '# Journal entry\n\nmy private notes\n' > "$VC/50-Journal/Daily/2026-01-01.md"
printf '# Journal entry two\n\nmore private notes\n' > "$VC/50-Journal/Daily/2026-01-02.md"
sed '$d' "$REALTMPL/_CLAUDE.md" > "$VC/.vault-template.base/_CLAUDE.md"
{ printf '# My Own Vault Title\n'; tail -n +2 "$VC/.vault-template.base/_CLAUDE.md"; } > "$VC/_CLAUDE.md"
journal_before=$(find "$VC/50-Journal" -type f -exec "${SHA256[@]}" {} \; 2>/dev/null | sort)
claude_title_before=$(head -n 1 "$VC/_CLAUDE.md")
bash "$UPGRADE" --template-dir "$REALTMPL" --vault-dir "$VC" --yes >/dev/null 2>&1; rc=$?
journal_after=$(find "$VC/50-Journal" -type f -exec "${SHA256[@]}" {} \; 2>/dev/null | sort)
assert_eq "T11 acceptance rc" "0" "$rc"
assert_eq "T11 journal bodies unchanged" "$journal_before" "$journal_after"
if grep -q '^<<<<<<<' "$VC/_CLAUDE.md"; then
    fail "T11 _CLAUDE.md merged without conflict markers" "conflict markers present"
else
    pass "T11 _CLAUDE.md merged without conflict markers"
fi
if [ "$(head -n 1 "$VC/_CLAUDE.md")" = "$claude_title_before" ]; then
    pass "T11 _CLAUDE.md user content survived the merge (title line intact)"
else
    fail "T11 _CLAUDE.md user content survived the merge (title line intact)" "title line changed"
fi
if [ -f "$VC/.vault-template.json" ]; then pass "T11 stamp written on fixture vault"; else fail "T11 stamp written on fixture vault" "no stamp"; fi
assert_eq "T11 template-owned setup.sh updated to template" "$(sha_of "$REALTMPL/scripts/setup.sh")" "$(sha_of "$VC/scripts/setup.sh")"
T11NEW="$TMP/luna-fixture-newer"
mkdir -p "$T11NEW"
(cd "$REALTMPL" && tar -cf - .) | (cd "$T11NEW" && tar -xf -)
printf '{"metadata":{"version":"999.0.0"}}\n' > "$T11NEW/marketplace/.claude-plugin/marketplace.json"
printf 'gitleaks-incoming-template-change\n' > "$T11NEW/.gitleaks.toml"
printf '# operator local edit\n' > "$VC/.gitleaks.toml"
t11_edit_sha=$(sha_of "$VC/.gitleaks.toml")
t11_out=$(bash "$UPGRADE" --template-dir "$T11NEW" --vault-dir "$VC" --backup-dir "$TMP/t11-backup" --yes 2>&1); t11_rc=$?
if [ "$t11_rc" -ne 0 ]; then pass "T11 control: a locally edited template-owned file exits non-zero"; else fail "T11 control: a locally edited template-owned file exits non-zero" "rc=0, out: $t11_out"; fi
case "$t11_out" in
    *"local edits withheld (not overwritten): "*".gitleaks.toml"*) pass "T11 control: the edited file is named as withheld" ;;
    *) fail "T11 control: the edited file is named as withheld" "got: $t11_out" ;;
esac
assert_eq "T11 control: the edited file is left untouched" "$t11_edit_sha" "$(sha_of "$VC/.gitleaks.toml")"

REALTMPL="$(cd "$HERE/.." && pwd)"
mkt_ver=$("$PY" -c 'import json,sys; print(json.load(open(sys.argv[1]))["metadata"]["version"])' "$REALTMPL/marketplace/.claude-plugin/marketplace.json" 2>/dev/null)
seed_ver=$("$PY" -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$REALTMPL/.vault-template.json" 2>/dev/null)
if [ -z "$mkt_ver" ] || [ -z "$seed_ver" ]; then
    fail "T26 marketplace.json metadata.version == .vault-template.json version (no drift)" "could not read a version (marketplace='$mkt_ver' seed='$seed_ver')"
else
    assert_eq "T26 marketplace.json metadata.version == .vault-template.json version (no drift)" "$mkt_ver" "$seed_ver"
fi

T="$TMP/t27-tmpl"; V="$TMP/t27-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/.vault-template.base"; stamp_vault "$V" "0.1.0"
gen_claude() {
    local pfx="$1"
    local i
    printf '# Operating Manual\n'
    for i in 1 2 3 4 5; do
        printf 'c1\nc2\nc3\nc4\nc5\nc6\nc7\nc8\nc9\nc10\n'
        printf '%s-marker-%s\n' "$pfx" "$i"
    done
}
gen_claude BASE   > "$V/.vault-template.base/_CLAUDE.md"
gen_claude OURS   > "$V/_CLAUDE.md"
gen_claude THEIRS > "$T/_CLAUDE.md"
ours_before=$(sha_of "$V/_CLAUDE.md")
out=$(run_upgrade --yes 2>&1); rc=$?
if [ -f "$V/_CLAUDE.md.template-merge" ]; then pass "T27 multi-hunk classified as conflict (sidecar written)"; else fail "T27 multi-hunk classified as conflict (sidecar written)" "no sidecar — a multi-hunk conflict fell into the merge-file error branch"; fi
case "$out" in *"ERROR — git merge-file failed"*) fail "T27 multi-hunk not classified as error" "error plan hit: $out" ;; *) pass "T27 multi-hunk not classified as error" ;; esac
if [ -f "$V/_CLAUDE.md.template-merge" ]; then markers=$(grep -c '<<<<<<<' "$V/_CLAUDE.md.template-merge"); else markers=0; fi
if [ "$markers" -ge 2 ]; then pass "T27 sidecar holds $markers conflict hunks"; else fail "T27 sidecar holds 2+ conflict hunks" "markers=$markers"; fi
assert_eq "T27 multi-hunk leaves _CLAUDE.md untouched" "$ours_before" "$(sha_of "$V/_CLAUDE.md")"
got_ver=$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$V/.vault-template.json" 2>/dev/null)
assert_eq "T27 multi-hunk does not advance the stamp" "0.1.0" "$got_ver"
if [ "$rc" -ne 0 ]; then pass "T27 multi-hunk conflict exits non-zero"; else fail "T27 multi-hunk conflict exits non-zero" "rc=0"; fi

T="$TMP/t28-tmpl"; V="$TMP/t28-vault"; make_template "$T" "1.0.0"
mkdir -p "$V/.obsidian/plugins/obsidian-local-rest-api"; stamp_vault "$V" "0.1.0"
mkdir -p "$T/.obsidian/plugins/obsidian-local-rest-api"
printf '{"id":"obsidian-local-rest-api","version":"4.0.1"}\n' > "$T/.obsidian/plugins/obsidian-local-rest-api/manifest.json"
printf 'TEMPLATE-MAIN-JS-4.0.1\n'                              > "$T/.obsidian/plugins/obsidian-local-rest-api/main.js"
printf 'TEMPLATE-STYLES-4.0.1\n'                               > "$T/.obsidian/plugins/obsidian-local-rest-api/styles.css"
printf '{"id":"obsidian-local-rest-api","version":"4.1.3"}\n' > "$V/.obsidian/plugins/obsidian-local-rest-api/manifest.json"
printf 'VAULT-MAIN-JS-4.1.3\n'                                 > "$V/.obsidian/plugins/obsidian-local-rest-api/main.js"
printf 'VAULT-STYLES-4.1.3\n'                                  > "$V/.obsidian/plugins/obsidian-local-rest-api/styles.css"
m_before=$(sha_of "$V/.obsidian/plugins/obsidian-local-rest-api/manifest.json")
j_before=$(sha_of "$V/.obsidian/plugins/obsidian-local-rest-api/main.js")
s_before=$(sha_of "$V/.obsidian/plugins/obsidian-local-rest-api/styles.css")
run_upgrade --yes >/dev/null 2>&1
assert_eq "T28 newer manifest.json NOT downgraded" "$m_before" "$(sha_of "$V/.obsidian/plugins/obsidian-local-rest-api/manifest.json")"
assert_eq "T28 newer main.js NOT downgraded"       "$j_before" "$(sha_of "$V/.obsidian/plugins/obsidian-local-rest-api/main.js")"
assert_eq "T28 newer styles.css NOT downgraded"    "$s_before" "$(sha_of "$V/.obsidian/plugins/obsidian-local-rest-api/styles.css")"
V2="$TMP/t28-vault-fp"; mkdir -p "$V2"; stamp_vault "$V2" "0.1.0"
test ! -e "$V2/.obsidian/plugins/obsidian-local-rest-api"
bash "$UPGRADE" --template-dir "$T" --vault-dir "$V2" --yes >/dev/null 2>&1
assert_eq "T28 first-population seeds absent manifest.json" "$(sha_of "$T/.obsidian/plugins/obsidian-local-rest-api/manifest.json")" "$(sha_of "$V2/.obsidian/plugins/obsidian-local-rest-api/manifest.json")"
assert_eq "T28 first-population seeds absent main.js"       "$(sha_of "$T/.obsidian/plugins/obsidian-local-rest-api/main.js")"       "$(sha_of "$V2/.obsidian/plugins/obsidian-local-rest-api/main.js")"
assert_eq "T28 first-population seeds absent styles.css"    "$(sha_of "$T/.obsidian/plugins/obsidian-local-rest-api/styles.css")"    "$(sha_of "$V2/.obsidian/plugins/obsidian-local-rest-api/styles.css")"

V3="$TMP/t28b-vault"; mkdir -p "$V3/.obsidian/plugins/obsidian-local-rest-api"; stamp_vault "$V3" "0.1.0"
printf '{"id":"obsidian-local-rest-api","version":"4.1.3"}\n' > "$V3/.obsidian/plugins/obsidian-local-rest-api/manifest.json"
printf 'VAULT-STYLES-4.1.3\n'                                  > "$V3/.obsidian/plugins/obsidian-local-rest-api/styles.css"
m3=$(sha_of "$V3/.obsidian/plugins/obsidian-local-rest-api/manifest.json")
s3=$(sha_of "$V3/.obsidian/plugins/obsidian-local-rest-api/styles.css")
out3=$(bash "$UPGRADE" --template-dir "$T" --vault-dir "$V3" --yes 2>&1)
test ! -e "$V3/.obsidian/plugins/obsidian-local-rest-api/main.js" && has_main=absent || has_main=present
assert_eq "T28b partial install: older main.js NOT seeded beside newer siblings" "absent" "$has_main"
assert_eq "T28b partial install: manifest.json untouched" "$m3" "$(sha_of "$V3/.obsidian/plugins/obsidian-local-rest-api/manifest.json")"
assert_eq "T28b partial install: styles.css untouched"    "$s3" "$(sha_of "$V3/.obsidian/plugins/obsidian-local-rest-api/styles.css")"
case "$out3" in *"partial plugin install"*) pass "T28b partial install is reported";; *) fail "T28b partial install is reported" "$out3";; esac

T="$TMP/t29-tmpl"; V="$TMP/t29-vault"
make_template "$T" "0.9.0"
printf 'gitleaks-content-v1\n' > "$T/.gitleaks.toml"
mkdir -p "$V"; cp -r "$T/." "$V/"; rm -f "$V/marketplace/.claude-plugin/marketplace.json"
stamp_vault "$V" "0.9.0"
git -C "$V" init -q
git -C "$V" config user.email "test@example.com"
git -C "$V" config user.name "Test"
git -C "$V" add -A
git -C "$V" commit -q -m "initial stamp 0.9.0"; t29_commit1_rc=$?
assert_eq "T29 setup: initial commit landed" "0" "$t29_commit1_rc"
printf 'gitleaks-content-v1\nlocal-allowlist-line\n' > "$V/.gitleaks.toml"
git -C "$V" add -A
git -C "$V" commit -q -m "add local allowlist line"; t29_commit2_rc=$?
assert_eq "T29 setup: local-edit commit landed" "0" "$t29_commit2_rc"
assert_eq "T29 setup: working tree is clean (matches the incident's shape, not a dirty-tree case)" "" "$(git -C "$V" status --porcelain)"
printf '{"metadata":{"version":"1.0.0"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"
printf 'gitleaks-content-v2\n' > "$T/.gitleaks.toml"

t29_pre_sha=$(sha_of "$V/.gitleaks.toml")
t29_dry=$(bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --dry-run 2>&1)
case "$t29_dry" in
    *"LOCAL-EDIT"*".gitleaks.toml"*) pass "T29 dry-run surfaces LOCAL-EDIT for .gitleaks.toml" ;;
    *) fail "T29 dry-run surfaces LOCAL-EDIT for .gitleaks.toml" "got: $t29_dry" ;;
esac
case "$t29_dry" in
    *"local edits withheld (not overwritten): .gitleaks.toml"*) pass "T29 dry-run prints local-edits-withheld line" ;;
    *) fail "T29 dry-run prints local-edits-withheld line" "got: $t29_dry" ;;
esac

t29_out=$(bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --backup-dir "$TMP/t29-backup" --yes 2>&1)
t29_rc=$?
assert_eq "T29 apply does NOT overwrite the locally-edited file" "$t29_pre_sha" "$(sha_of "$V/.gitleaks.toml")"
case "$t29_out" in
    *"local edits withheld (not overwritten): .gitleaks.toml (backup: $TMP/t29-backup/.gitleaks.toml)"*)
        pass "T29 apply names the backup path" ;;
    *) fail "T29 apply names the backup path" "got: $t29_out" ;;
esac
if [ "$t29_rc" -ne 0 ]; then
    pass "T29 apply exits non-zero (not a clean upgrade)"
else
    fail "T29 apply exits non-zero (not a clean upgrade)" "rc=0, out: $t29_out"
fi
t29_stamp=$("$PY" -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version",""))' "$V/.vault-template.json" 2>/dev/null)
assert_eq "T29 stamp NOT advanced while a local edit is withheld" "0.9.0" "$t29_stamp"

T="$TMP/t30-tmpl"; V="$TMP/t30-vault"
make_template "$T" "0.9.0"
printf 'gitleaks-content-v1\n' > "$T/.gitleaks.toml"
mkdir -p "$V"; cp -r "$T/." "$V/"; rm -f "$V/marketplace/.claude-plugin/marketplace.json"
stamp_vault "$V" "0.1.0"
git -C "$V" init -q
git -C "$V" config user.email "test@example.com"
git -C "$V" config user.name "Test"
git -C "$V" add -A
git -C "$V" commit -q -m "initial"
bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes >/dev/null 2>&1
t30_snap=$("$PY" -c 'import json,sys; print(json.load(open(sys.argv[1])).get("files",{}).get(".gitleaks.toml",""))' "$V/.vault-template.json" 2>/dev/null)
assert_eq "T30 stamp records a content snapshot for .gitleaks.toml" "sha256:$(sha_of "$V/.gitleaks.toml")" "$t30_snap"
printf 'gitleaks-content-v1\nlocal-allowlist-line\n' > "$V/.gitleaks.toml"
git -C "$V" add -A
git -C "$V" commit -q -m "autosync: local allowlist line + stamp 0.9.0"
t30_stamp_commit=$(git -C "$V" log -1 --format=%H -- .vault-template.json)
git -C "$V" show "$t30_stamp_commit:./.gitleaks.toml" > "$TMP/t30-git-baseline" 2>/dev/null
assert_eq "T30 setup: the git baseline is poisoned (it already carries the edit)" "$(sha_of "$V/.gitleaks.toml")" "$(sha_of "$TMP/t30-git-baseline")"
printf '{"metadata":{"version":"1.0.0"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"
printf 'gitleaks-content-v2\n' > "$T/.gitleaks.toml"
t30_pre_sha=$(sha_of "$V/.gitleaks.toml")
t30_dry=$(bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --dry-run 2>&1)
case "$t30_dry" in
    *"local edits withheld (not overwritten): .gitleaks.toml"*"[baseline: snapshot]"*)
        pass "T30 dry-run withholds .gitleaks.toml naming the snapshot provenance" ;;
    *) fail "T30 dry-run withholds .gitleaks.toml naming the snapshot provenance" "got: $t30_dry" ;;
esac
case "$t30_dry" in
    *"withheld (not overwritten): marketplace/.claude-plugin/marketplace.json"*)
        fail "T30 dry-run still WRITES an unedited snapshot-matching file" "marketplace.json was withheld" ;;
    *"WRITE        marketplace/.claude-plugin/marketplace.json"*)
        pass "T30 dry-run still WRITES an unedited snapshot-matching file" ;;
    *) fail "T30 dry-run still WRITES an unedited snapshot-matching file" "got: $t30_dry" ;;
esac
bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes >/dev/null 2>&1; t30_rc=$?
assert_eq "T30 apply does NOT overwrite the edit the git baseline cannot see" "$t30_pre_sha" "$(sha_of "$V/.gitleaks.toml")"
if [ "$t30_rc" -ne 0 ]; then pass "T30 apply exits non-zero (not a clean upgrade)"; else fail "T30 apply exits non-zero (not a clean upgrade)" "rc=0"; fi

T="$TMP/t31-tmpl"; V="$TMP/t31-vault"
make_template "$T" "0.9.0"
printf 'gitleaks-content-v1\n' > "$T/.gitleaks.toml"
mkdir -p "$V"; cp -r "$T/." "$V/"; rm -f "$V/marketplace/.claude-plugin/marketplace.json"
stamp_vault "$V" "0.9.0"
git -C "$V" init -q
git -C "$V" config user.email "test@example.com"
git -C "$V" config user.name "Test"
git -C "$V" add -A
git -C "$V" commit -q -m "initial stamp 0.9.0"
printf 'gitleaks-content-v1\nlocal-allowlist-line\n' > "$V/.gitleaks.toml"
git -C "$V" add -A
git -C "$V" commit -q -m "local edit after the stamp"
printf '{"metadata":{"version":"1.0.0"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"
printf 'gitleaks-content-v2\n' > "$T/.gitleaks.toml"
t31_stub="$TMP/t31-stub"; mkdir -p "$t31_stub"
t31_real_git="$(command -v git)"
# shellcheck disable=SC2016  # the single-quoted lines are the STUB's source, not this shell's
{
    echo '#!/usr/bin/env bash'
    echo 'for a in "$@"; do'
    echo '    if [ "$a" = "log" ]; then echo "fatal: simulated git log failure" >&2; exit 128; fi'
    echo 'done'
    printf 'exec "%s" "$@"\n' "$t31_real_git"
} > "$t31_stub/git"
chmod +x "$t31_stub/git"
t31_log_rc=$(PATH="$t31_stub:$PATH" git -C "$V" log -1 --format=%H >/dev/null 2>&1; echo $?)
assert_eq "T31 setup: the stub makes git log fail operationally" "128" "$t31_log_rc"
assert_eq "T31 setup: the stub passes other subcommands through" "true" "$(PATH="$t31_stub:$PATH" git -C "$V" rev-parse --is-inside-work-tree 2>/dev/null)"
t31_pre_sha=$(sha_of "$V/.gitleaks.toml")
t31_out=$(PATH="$t31_stub:$PATH" bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes 2>&1); t31_rc=$?
assert_eq "T31 a failing git log withholds the write (fails closed)" "$t31_pre_sha" "$(sha_of "$V/.gitleaks.toml")"
case "$t31_out" in
    *"could not determine the upgrade baseline (git log failed) — withholding .gitleaks.toml as a precaution"*)
        pass "T31 names the failed baseline in the withheld line" ;;
    *) fail "T31 names the failed baseline in the withheld line" "got: $t31_out" ;;
esac
if [ "$t31_rc" -ne 0 ]; then pass "T31 apply exits non-zero (not a clean upgrade)"; else fail "T31 apply exits non-zero (not a clean upgrade)" "rc=0"; fi

T="$TMP/t32-tmpl"; V="$TMP/t32-vault"
make_template "$T" "1.0.0"
printf 'gitleaks-content-v2\n' > "$T/.gitleaks.toml"
mkdir -p "$V"; cp -r "$T/." "$V/"
printf 'gitleaks-content-v1\n' > "$V/.gitleaks.toml"
stamp_vault "$V" "0.9.0"
git -C "$V" init -q
git -C "$V" config user.email "test@example.com"
git -C "$V" config user.name "Test"
if git -C "$V" rev-parse --verify -q HEAD >/dev/null 2>&1; then
    fail "T32 setup: the vault repo has no commits yet" "HEAD resolves"
else
    pass "T32 setup: the vault repo has no commits yet"
fi
bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes >/dev/null 2>&1; t32_rc=$?
assert_eq "T32 first upgrade of a commitless vault still writes the template file" "$(sha_of "$T/.gitleaks.toml")" "$(sha_of "$V/.gitleaks.toml")"
assert_eq "T32 first upgrade of a commitless vault exits 0" "0" "$t32_rc"

T="$TMP/t33-tmpl"; V="$TMP/t33-vault"
make_template "$T" "0.9.0"
printf 'gitleaks-content-v1\n' > "$T/.gitleaks.toml"
mkdir -p "$V"; cp -r "$T/." "$V/"; rm -f "$V/marketplace/.claude-plugin/marketplace.json"
stamp_vault "$V" "0.9.0"
git -C "$V" init -q
git -C "$V" config user.email "test@example.com"
git -C "$V" config user.name "Test"
git -C "$V" add -A
git -C "$V" commit -q -m "initial stamp 0.9.0"
printf 'gitleaks-content-v1\nlocal-allowlist-line\n' > "$V/.gitleaks.toml"
git -C "$V" add -A
git -C "$V" commit -q -m "local edit after the stamp"
printf '{"metadata":{"version":"1.0.0"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"
printf 'gitleaks-content-v2\n' > "$T/.gitleaks.toml"
t33_stub="$TMP/t33-stub"; mkdir -p "$t33_stub"
t33_real_git="$(command -v git)"
# shellcheck disable=SC2016  # the single-quoted lines are the STUB's source, not this shell's
{
    echo '#!/usr/bin/env bash'
    echo 'saw_rp=0; saw_verify=0'
    echo 'for a in "$@"; do'
    echo '    [ "$a" = "rev-parse" ] && saw_rp=1'
    echo '    [ "$a" = "--verify" ] && saw_verify=1'
    echo 'done'
    echo 'if [ "$saw_rp" = 1 ] && [ "$saw_verify" = 1 ]; then echo "fatal: simulated refs failure" >&2; exit 128; fi'
    printf 'exec "%s" "$@"\n' "$t33_real_git"
} > "$t33_stub/git"
chmod +x "$t33_stub/git"
t33_verify_rc=$(PATH="$t33_stub:$PATH" git -C "$V" rev-parse --verify -q HEAD >/dev/null 2>&1; echo $?)
assert_eq "T33 setup: the stub fails rev-parse --verify with 128, not 1" "128" "$t33_verify_rc"
assert_eq "T33 setup: the stub leaves --is-inside-work-tree working" "true" "$(PATH="$t33_stub:$PATH" git -C "$V" rev-parse --is-inside-work-tree 2>/dev/null)"
t33_pre_sha=$(sha_of "$V/.gitleaks.toml")
t33_out=$(PATH="$t33_stub:$PATH" bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes 2>&1); t33_rc=$?
assert_eq "T33 an operational rev-parse failure withholds the write (fails closed)" "$t33_pre_sha" "$(sha_of "$V/.gitleaks.toml")"
case "$t33_out" in
    *"could not determine the upgrade baseline (git rev-parse failed) — withholding .gitleaks.toml as a precaution"*)
        pass "T33 names rev-parse (not git log) as the failed baseline step" ;;
    *) fail "T33 names rev-parse (not git log) as the failed baseline step" "got: $t33_out" ;;
esac
if [ "$t33_rc" -ne 0 ]; then pass "T33 apply exits non-zero (not a clean upgrade)"; else fail "T33 apply exits non-zero (not a clean upgrade)" "rc=0"; fi

T="$TMP/t34-tmpl"; V="$TMP/t34-vault"
make_template "$T" "0.9.0"
printf 'gitleaks-content-v1\n' > "$T/.gitleaks.toml"
mkdir -p "$V"; cp -r "$T/." "$V/"
stamp_vault "$V" "0.1.0"
bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes >/dev/null 2>&1
t34_files_before=$("$PY" -c 'import json,sys; print(len(json.load(open(sys.argv[1])).get("files",{})))' "$V/.vault-template.json" 2>/dev/null)
if [ "${t34_files_before:-0}" -gt 0 ]; then
    pass "T34 setup: the vault carries a content snapshot to protect"
else
    fail "T34 setup: the vault carries a content snapshot to protect" "files keys=$t34_files_before"
fi
t34_stamp_before=$(sha_of "$V/.vault-template.json")
printf '{"metadata":{"version":"1.0.0"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"
printf 'gitleaks-content-v2\n' > "$T/.gitleaks.toml"
t34_notdir="$TMP/t34-not-a-dir"; printf 'x\n' > "$t34_notdir"
t34_mktemp_rc=$(TMPDIR="$t34_notdir" mktemp -t luna-upgrade-probe.XXXXXX >/dev/null 2>&1; echo $?)
if [ "$t34_mktemp_rc" -eq 0 ]; then
    echo "SKIP T34: mktemp -t succeeds under a non-directory TMPDIR on this platform"
else
pass "T34 setup: mktemp fails under the broken TMPDIR"
t34_gitleaks_before=$(sha_of "$V/.gitleaks.toml")
t34_out=$(TMPDIR="$t34_notdir" bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes 2>&1); t34_rc=$?
assert_eq "T34 a failed snapshot scratch file aborts rather than writing" "$t34_gitleaks_before" "$(sha_of "$V/.gitleaks.toml")"
assert_eq "T34 the existing stamp (and its snapshot) is left intact" "$t34_stamp_before" "$(sha_of "$V/.vault-template.json")"
assert_eq "T34 the abort exits 2" "2" "$t34_rc"
case "$t34_out" in
    *"aborting before any change"*) pass "T34 says it aborted before changing anything" ;;
    *) fail "T34 says it aborted before changing anything" "got: $t34_out" ;;
esac
fi

mk_mktemp_stub() {
    local dir="$1" mode="$2" real; real="$(command -v mktemp)"
    mkdir -p "$dir"
    # shellcheck disable=SC2016  # the single-quoted lines are the STUB's source, not this shell's
    {
        echo '#!/usr/bin/env bash'
        printf 'real=%s\n' "$real"
        printf 'mode=%s\n' "$mode"
        echo 'for a in "$@"; do'
        echo '    if [ "$a" = "luna-upgrade-snapshot.XXXXXX" ]; then'
        echo '        f="$("$real" "$@")" || exit $?'
        echo '        chmod "$mode" "$f" || exit 1'
        printf '%s\n' '        printf "%s\\n" "$f"'
        echo '        exit 0'
        echo '    fi'
        echo 'done'
        echo 'exec "$real" "$@"'
    } > "$dir/mktemp"
    chmod +x "$dir/mktemp"
}

t35_fixture() {
    local t="$1" v="$2"
    make_template "$t" "0.9.0"
    printf 'gitleaks-content-v1\n' > "$t/.gitleaks.toml"
    mkdir -p "$v"; cp -r "$t/." "$v/"
    stamp_vault "$v" "0.1.0"
    bash "$UPGRADE" --template-dir "$t" --vault-dir "$v" --yes >/dev/null 2>&1
    printf '{"metadata":{"version":"1.0.0"}}\n' > "$t/marketplace/.claude-plugin/marketplace.json"
    printf 'gitleaks-content-v2\n' > "$t/.gitleaks.toml"
}

snap_keys() { "$PY" -c 'import json,sys; print(len(json.load(open(sys.argv[1])).get("files",{})))' "$1" 2>/dev/null; }

T="$TMP/t35-tmpl"; V="$TMP/t35-vault"
t35_fixture "$T" "$V"
t35_keys_before=$(snap_keys "$V/.vault-template.json")
if [ "${t35_keys_before:-0}" -gt 0 ]; then pass "T35 setup: the vault carries a complete content snapshot"; else fail "T35 setup: the vault carries a complete content snapshot" "keys=$t35_keys_before"; fi
t35_stamp_before=$(sha_of "$V/.vault-template.json")
t35_stub="$TMP/t35-stub"; mk_mktemp_stub "$t35_stub" 0444
t35_probe=$(PATH="$t35_stub:$PATH" mktemp -t luna-upgrade-snapshot.XXXXXX)
if printf 'x\n' >> "$t35_probe" 2>/dev/null; then fail "T35 setup: the stub's snapshot file rejects appends" "append succeeded"; else pass "T35 setup: the stub's snapshot file rejects appends"; fi
t35_other=$(PATH="$t35_stub:$PATH" mktemp)
if printf 'x\n' >> "$t35_other" 2>/dev/null; then pass "T35 setup: the stub passes other mktemp calls through writable"; else fail "T35 setup: the stub passes other mktemp calls through writable" "append failed"; fi
t35_out=$(PATH="$t35_stub:$PATH" bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes 2>&1); t35_rc=$?
assert_eq "T35 an unrecordable snapshot leaves the stamp byte-identical" "$t35_stamp_before" "$(sha_of "$V/.vault-template.json")"
assert_eq "T35 the existing snapshot survives intact" "$t35_keys_before" "$(snap_keys "$V/.vault-template.json")"
if [ "$t35_rc" -ne 0 ]; then pass "T35 exits non-zero rather than stamping"; else fail "T35 exits non-zero rather than stamping" "rc=0, out: $t35_out"; fi

T="$TMP/t36-tmpl"; V="$TMP/t36-vault"
t35_fixture "$T" "$V"
t36_keys_before=$(snap_keys "$V/.vault-template.json")
t36_stamp_before=$(sha_of "$V/.vault-template.json")
t36_stub="$TMP/t36-stub"; mk_mktemp_stub "$t36_stub" 0200
t36_probe=$(PATH="$t36_stub:$PATH" mktemp -t luna-upgrade-snapshot.XXXXXX)
if printf 'x\n' >> "$t36_probe" 2>/dev/null; then pass "T36 setup: the stub's snapshot file accepts appends"; else fail "T36 setup: the stub's snapshot file accepts appends" "append failed"; fi
if cat "$t36_probe" >/dev/null 2>&1; then fail "T36 setup: the stub's snapshot file rejects reads" "read succeeded"; else pass "T36 setup: the stub's snapshot file rejects reads"; fi
t36_out=$(PATH="$t36_stub:$PATH" bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes 2>&1); t36_rc=$?
assert_eq "T36 an unreadable snapshot leaves the stamp byte-identical" "$t36_stamp_before" "$(sha_of "$V/.vault-template.json")"
assert_eq "T36 the existing snapshot survives intact" "$t36_keys_before" "$(snap_keys "$V/.vault-template.json")"
if [ "$t36_rc" -ne 0 ]; then pass "T36 exits non-zero rather than stamping"; else fail "T36 exits non-zero rather than stamping" "rc=0, out: $t36_out"; fi

T="$TMP/t37-tmpl"; V="$TMP/t37-vault"
make_template "$T" "0.9.0"
printf 'gitleaks-content-v1\n' > "$T/.gitleaks.toml"
mkdir -p "$V"; cp -r "$T/." "$V/"; rm -f "$V/marketplace/.claude-plugin/marketplace.json"
stamp_vault "$V" "0.1.0"
git -C "$V" init -q
git -C "$V" config user.email "test@example.com"
git -C "$V" config user.name "Test"
git -C "$V" add -A
git -C "$V" commit -q -m "initial"
bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes >/dev/null 2>&1
t37_snap_before=$("$PY" -c 'import json,sys; print(json.load(open(sys.argv[1])).get("files",{}).get(".gitleaks.toml",""))' "$V/.vault-template.json" 2>/dev/null)
if [ -n "$t37_snap_before" ]; then pass "T37 setup: the vault carries a content snapshot to corrupt"; else fail "T37 setup: the vault carries a content snapshot to corrupt" "empty"; fi
printf 'gitleaks-content-v1\nlocal-allowlist-line\n' > "$V/.gitleaks.toml"
git -C "$V" add -A
git -C "$V" commit -q -m "autosync: local allowlist line + stamp 0.9.0"
t37_stamp_commit=$(git -C "$V" log -1 --format=%H -- .vault-template.json)
git -C "$V" show "$t37_stamp_commit:./.gitleaks.toml" > "$TMP/t37-git-baseline" 2>/dev/null
assert_eq "T37 setup: the git baseline is poisoned (it already carries the edit)" "$(sha_of "$V/.gitleaks.toml")" "$(sha_of "$TMP/t37-git-baseline")"
"$PY" - "$V/.vault-template.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p, encoding="utf-8"))
d["files"] = "not-a-dict"
with open(p, "w", encoding="utf-8") as fh:
    json.dump(d, fh)
PY
printf '{"metadata":{"version":"1.0.0"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"
printf 'gitleaks-content-v2\n' > "$T/.gitleaks.toml"
t37_pre_sha=$(sha_of "$V/.gitleaks.toml")
t37_out=$(bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes 2>&1); t37_rc=$?
assert_eq "T37 a malformed files map withholds the write (fails closed)" "$t37_pre_sha" "$(sha_of "$V/.gitleaks.toml")"
case "$t37_out" in
    *"could not determine the upgrade baseline (snapshot unreadable) — withholding .gitleaks.toml as a precaution"*)
        pass "T37 names the unreadable snapshot in the withheld line" ;;
    *) fail "T37 names the unreadable snapshot in the withheld line" "got: $t37_out" ;;
esac
if [ "$t37_rc" -ne 0 ]; then pass "T37 apply exits non-zero (not a clean upgrade)"; else fail "T37 apply exits non-zero (not a clean upgrade)" "rc=0"; fi

T="$TMP/t37b-tmpl"; V="$TMP/t37b-vault"
make_template "$T" "0.9.0"
printf 'gitleaks-content-v1\n' > "$T/.gitleaks.toml"
mkdir -p "$V"; cp -r "$T/." "$V/"; rm -f "$V/marketplace/.claude-plugin/marketplace.json"
stamp_vault "$V" "0.9.0"
git -C "$V" init -q
git -C "$V" config user.email "test@example.com"
git -C "$V" config user.name "Test"
git -C "$V" add -A
git -C "$V" commit -q -m "initial stamp 0.9.0"
printf 'gitleaks-content-v1\nlocal-allowlist-line\n' > "$V/.gitleaks.toml"
git -C "$V" add -A
git -C "$V" commit -q -m "local edit after the stamp"
printf '{"metadata":{"version":"1.0.0"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"
printf 'gitleaks-content-v2\n' > "$T/.gitleaks.toml"
t37b_dry=$(bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --dry-run 2>&1)
case "$t37b_dry" in
    *"local edits withheld (not overwritten): .gitleaks.toml"*"[baseline: git]"*)
        pass "T37b a legacy stamp (no files key) still falls back to the git baseline" ;;
    *) fail "T37b a legacy stamp (no files key) still falls back to the git baseline" "got: $t37b_dry" ;;
esac

T="$TMP/t38-tmpl"; V="$TMP/t38-vault"
t35_fixture "$T" "$V"
t38_keys_before=$(snap_keys "$V/.vault-template.json")
if [ "${t38_keys_before:-0}" -gt 0 ]; then pass "T38 setup: the vault carries a complete content snapshot"; else fail "T38 setup: the vault carries a complete content snapshot" "keys=$t38_keys_before"; fi
t38_stamp_before=$(sha_of "$V/.vault-template.json")
t38_target="$V/.gitleaks.toml"
t38_stub="$TMP/t38-stub"; mkdir -p "$t38_stub"
t38_real_sha256sum="$(command -v sha256sum)"
t38_count_file="$TMP/t38-count"; : > "$t38_count_file"
# shellcheck disable=SC2016  # the single-quoted lines are the STUB's source, not this shell's
{
    echo '#!/usr/bin/env bash'
    printf 'target=%s\n' "$t38_target"
    printf 'countfile=%s\n' "$t38_count_file"
    echo 'match=0'
    echo 'for a in "$@"; do [ "$a" = "$target" ] && match=1; done'
    echo 'if [ "$match" = 1 ]; then'
    printf '%s\n' '    printf "x\n" >> "$countfile"'
    echo '    n=$(wc -l < "$countfile")'
    echo '    if [ "$n" -ge 5 ]; then echo "sha256sum: simulated read failure" >&2; exit 1; fi'
    echo 'fi'
    printf 'exec "%s" "$@"\n' "$t38_real_sha256sum"
} > "$t38_stub/sha256sum"
chmod +x "$t38_stub/sha256sum"
t38_other=$(PATH="$t38_stub:$PATH" sha256sum "$T/.gitleaks.toml" 2>/dev/null | cut -d' ' -f1)
if [ -n "$t38_other" ]; then pass "T38 setup: the stub passes other files through"; else fail "T38 setup: the stub passes other files through" "empty"; fi
t38_out=$(PATH="$t38_stub:$PATH" bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes 2>&1); t38_rc=$?
t38_calls=$(wc -l < "$t38_count_file" | tr -d ' ')
assert_eq "T38 setup: the target file's sha256sum was called exactly 5 times, and the 5th failed" "5" "$t38_calls"
assert_eq "T38 the pre-existing stamp is left byte-identical" "$t38_stamp_before" "$(sha_of "$V/.vault-template.json")"
assert_eq "T38 the pre-existing snapshot map is untouched" "$t38_keys_before" "$(snap_keys "$V/.vault-template.json")"
if [ "$t38_rc" -ne 0 ]; then pass "T38 exits non-zero rather than stamping an incomplete snapshot"; else fail "T38 exits non-zero rather than stamping an incomplete snapshot" "rc=0, out: $t38_out"; fi
case "$t38_out" in
    *"could not record the content snapshot for .gitleaks.toml"*)
        pass "T38 warns about the unrecordable digest" ;;
    *) fail "T38 warns about the unrecordable digest" "got: $t38_out" ;;
esac

add_optional_github_sync() {
    local d="$1"
    mkdir -p "$d/optional/plugins/github-sync"
    printf '{"id":"github-sync","name":"GitHub Sync","version":"1.0.7"}\n' > "$d/optional/plugins/github-sync/manifest.json"
    printf 'GITHUB-SYNC-MAIN-JS-TEMPLATE\n' > "$d/optional/plugins/github-sync/main.js"
    printf '{"remoteURL":"","gitLocation":""}\n' > "$d/optional/plugins/github-sync/data.json"
    printf '.gh-sync {}\n' > "$d/optional/plugins/github-sync/styles.css"
    printf 'MIT License\n\nGITHUB-SYNC-LICENSE-FIXTURE\n' > "$d/optional/plugins/github-sync/LICENSE"
}

T="$TMP/t39-tmpl"; V="$TMP/t39-vault"; make_template "$T" "1.0.0"; add_optional_github_sync "$T"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
run_upgrade --yes >/dev/null 2>&1
if [ ! -e "$V/.obsidian/plugins/github-sync" ]; then pass "T39 no-flag fresh vault: github-sync directory not created"; else fail "T39 no-flag fresh vault: github-sync directory not created" "exists"; fi
merged=$("$PY" -c 'import json,sys;print(",".join(sorted(json.load(open(sys.argv[1])))))' "$V/.obsidian/community-plugins.json")
case ",$merged," in *,github-sync,*) fail "T39 no-flag fresh vault: community-plugins.json excludes github-sync" "got: $merged" ;; *) pass "T39 no-flag fresh vault: community-plugins.json excludes github-sync" ;; esac

T="$TMP/t40-tmpl"; V="$TMP/t40-vault"; make_template "$T" "1.0.0"; add_optional_github_sync "$T"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
run_upgrade --yes --with-github-sync >/dev/null 2>&1
assert_eq "T40 --with-github-sync writes manifest.json" "$(sha_of "$T/optional/plugins/github-sync/manifest.json")" "$(sha_of "$V/.obsidian/plugins/github-sync/manifest.json")"
assert_eq "T40 --with-github-sync writes main.js" "$(sha_of "$T/optional/plugins/github-sync/main.js")" "$(sha_of "$V/.obsidian/plugins/github-sync/main.js")"
assert_eq "T40 --with-github-sync writes data.json" "$(sha_of "$T/optional/plugins/github-sync/data.json")" "$(sha_of "$V/.obsidian/plugins/github-sync/data.json")"
merged=$("$PY" -c 'import json,sys;print(",".join(sorted(json.load(open(sys.argv[1])))))' "$V/.obsidian/community-plugins.json")
case ",$merged," in *,github-sync,*) pass "T40 --with-github-sync adds github-sync to community-plugins.json" ;; *) fail "T40 --with-github-sync adds github-sync to community-plugins.json" "got: $merged" ;; esac

T="$TMP/t41-tmpl"; V="$TMP/t41-vault"; make_template "$T" "1.0.0"; add_optional_github_sync "$T"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
LUNA_WITH_GITHUB_SYNC=1 run_upgrade --yes >/dev/null 2>&1
assert_eq "T41 env twin writes manifest.json" "$(sha_of "$T/optional/plugins/github-sync/manifest.json")" "$(sha_of "$V/.obsidian/plugins/github-sync/manifest.json")"

T="$TMP/t42-tmpl"; V="$TMP/t42-vault"; make_template "$T" "1.0.0"; add_optional_github_sync "$T"; mkdir -p "$V/.obsidian/plugins/github-sync"; stamp_vault "$V" "0.1.0"
printf '{"remoteURL":"git@github.com:example/real-vault.git","gitLocation":"/real/path"}\n' > "$V/.obsidian/plugins/github-sync/data.json"
printf 'REAL-INSTALLED-MAIN-JS-DIFFERENT-FROM-TEMPLATE\n' > "$V/.obsidian/plugins/github-sync/main.js"
printf '{"id":"github-sync","name":"GitHub Sync","version":"1.0.7"}\n' > "$V/.obsidian/plugins/github-sync/manifest.json"
printf '%s\n' '["dataview","calendar","new","github-sync"]' > "$V/.obsidian/community-plugins.json"
t42_data_before=$(sha_of "$V/.obsidian/plugins/github-sync/data.json")
t42_mainjs_before=$(sha_of "$V/.obsidian/plugins/github-sync/main.js")
run_upgrade --yes >/dev/null 2>&1
assert_eq "T42 already-installed, no flag: data.json stays byte-identical" "$t42_data_before" "$(sha_of "$V/.obsidian/plugins/github-sync/data.json")"
assert_eq "T42 already-installed, no flag: main.js stays byte-identical (skipexists)" "$t42_mainjs_before" "$(sha_of "$V/.obsidian/plugins/github-sync/main.js")"
if [ -f "$V/.obsidian/plugins/github-sync/manifest.json" ]; then pass "T42 already-installed, no flag: plugin stays installed"; else fail "T42 already-installed, no flag: plugin stays installed" "manifest.json missing"; fi
merged=$("$PY" -c 'import json,sys;print(",".join(sorted(json.load(open(sys.argv[1])))))' "$V/.obsidian/community-plugins.json")
case ",$merged," in *,github-sync,*) pass "T42 already-installed, no flag: community-plugins.json still lists github-sync" ;; *) fail "T42 already-installed, no flag: community-plugins.json still lists github-sync" "got: $merged" ;; esac

T="$TMP/t43-tmpl"; V="$TMP/t43-vault"; make_template "$T" "1.0.0"; add_optional_github_sync "$T"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
out=$(run_upgrade --with-github-sync --dry-run 2>&1)
case "$out" in *"WRITE-NEW    .obsidian/plugins/github-sync/manifest.json"*) pass "T43 dry-run plans github-sync install" ;; *) fail "T43 dry-run plans github-sync install" "got: $out" ;; esac
if [ ! -e "$V/.obsidian/plugins/github-sync" ]; then pass "T43 dry-run makes zero changes"; else fail "T43 dry-run makes zero changes" "directory created"; fi

T="$TMP/t44-tmpl"; V="$TMP/t44-vault"; make_template "$T" "1.0.0"; add_optional_github_sync "$T"; mkdir -p "$V/.obsidian/plugins/github-sync"; stamp_vault "$V" "0.1.0"
printf '{"remoteURL":"git@github.com:example/real-vault.git","gitLocation":"/real/path"}\n' > "$V/.obsidian/plugins/github-sync/data.json"
printf '{"id":"github-sync","name":"GitHub Sync","version":"1.0.7"}\n' > "$V/.obsidian/plugins/github-sync/manifest.json"
printf '%s\n' '["dataview","calendar","new"]' > "$V/.obsidian/community-plugins.json"
run_upgrade --yes >/dev/null 2>&1
merged=$("$PY" -c 'import json,sys;print(",".join(sorted(json.load(open(sys.argv[1])))))' "$V/.obsidian/community-plugins.json")
case ",$merged," in *,github-sync,*) fail "T44 disabled + no flag: community-plugins.json stays without github-sync" "got: $merged" ;; *) pass "T44 disabled + no flag: community-plugins.json stays without github-sync" ;; esac

T="$TMP/t45-tmpl"; V="$TMP/t45-vault"; make_template "$T" "1.0.0"; add_optional_github_sync "$T"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
run_upgrade --yes --with-github-sync >/dev/null 2>&1
assert_eq "T45 --with-github-sync writes LICENSE" "$(sha_of "$T/optional/plugins/github-sync/LICENSE")" "$(sha_of "$V/.obsidian/plugins/github-sync/LICENSE")"

t46_realpy=$(command -v "$PY")
t46_realmktemp=$(command -v mktemp)
t46_bin="$TMP/t46-bin"; t47_bin="$TMP/t47-bin"; mkdir -p "$t46_bin" "$t47_bin"
printf '#!/bin/sh\ncase "$*" in *luna-upgrade-gh-sync-cp*) exit 1 ;; esac\nexec "%s" "$@"\n' "$t46_realmktemp" > "$t46_bin/mktemp"
# shellcheck disable=SC2016  # the stub's own $1/$in/$@ must stay literal
printf '#!/bin/sh\ncase "$1" in -c) exec "%s" "$@" ;; esac\nin="$(cat)"\ncase "$in" in *"json.dump(tmpl, fh)"*) exit 1 ;; esac\nprintf "%%s\\n" "$in" | exec "%s" "$@"\n' "$t46_realpy" "$t46_realpy" > "$t47_bin/python3"
chmod +x "$t46_bin/mktemp" "$t47_bin/python3"
t46_pre=$(PATH="$t46_bin:$PATH" mktemp "$TMP/luna-upgrade-gh-sync-cp.XXXXXX" >/dev/null 2>&1; echo $?)
assert_eq "T46 setup: mktemp stub fails for the github-sync scratch file" "1" "$t46_pre"
t46_pre=$(PATH="$t46_bin:$PATH" mktemp "$TMP/other.XXXXXX" >/dev/null 2>&1; echo $?)
assert_eq "T46 setup: mktemp stub passes through for other files" "0" "$t46_pre"
t46_pre=$(printf 'json.dump(tmpl, fh)\n' | PATH="$t47_bin:$PATH" python3 - >/dev/null 2>&1; echo $?)
assert_eq "T46 setup: python3 stub fails for the github-sync merge script" "1" "$t46_pre"
t46_pre=$(printf 'print(7)\n' | PATH="$t47_bin:$PATH" python3 - 2>/dev/null)
assert_eq "T46 setup: python3 stub passes through other scripts" "7" "$t46_pre"

t46_check() {
    local merged
    case "$2" in
        *"WARNING — could not prepare the github-sync plugin enablement"*) pass "$1 warns that github-sync enablement could not be prepared" ;;
        *) fail "$1 warns that github-sync enablement could not be prepared" "got: $2" ;;
    esac
    merged=$("$PY" -c 'import json,sys;print(",".join(sorted(json.load(open(sys.argv[1])))))' "$V/.obsidian/community-plugins.json" 2>/dev/null)
    assert_eq "$1 still merges the template's own plugin list" "calendar,dataview,new" "$merged"
}

T="$TMP/t46-tmpl"; V="$TMP/t46-vault"; make_template "$T" "1.0.0"; add_optional_github_sync "$T"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
t46_out=$(PATH="$t46_bin:$PATH" run_upgrade --yes --with-github-sync 2>&1)
t46_check "T46 mktemp fails:" "$t46_out"

T="$TMP/t47-tmpl"; V="$TMP/t47-vault"; make_template "$T" "1.0.0"; add_optional_github_sync "$T"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
t47_out=$(PATH="$t47_bin:$PATH" run_upgrade --yes --with-github-sync 2>&1)
t46_check "T47 merge step fails:" "$t47_out"

T="$TMP/t48-tmpl"; V="$TMP/t48-vault"; make_template "$T" "1.0.0"; add_optional_github_sync "$T"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
t48_out=$(run_upgrade --yes --with-github-sync 2>&1)
case "$t48_out" in
    *"could not prepare the github-sync plugin enablement"*) fail "T48 normal path: no github-sync warning" "got: $t48_out" ;;
    *) pass "T48 normal path: no github-sync warning" ;;
esac
merged=$("$PY" -c 'import json,sys;print(",".join(sorted(json.load(open(sys.argv[1])))))' "$V/.obsidian/community-plugins.json")
assert_eq "T48 normal path: community-plugins.json includes github-sync" "calendar,dataview,github-sync,new" "$merged"

T="$TMP/t49-tmpl"; V="$TMP/t49-vault"; make_template "$T" "1.0.0"; add_optional_github_sync "$T"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
printf '%s\n' '{"calendar":true}' > "$T/.obsidian/community-plugins.json"
t49_out=$(run_upgrade --yes --with-github-sync 2>&1)
case "$t49_out" in
    *"WARNING — could not prepare the github-sync plugin enablement"*) pass "T49 non-array template: warns that github-sync enablement could not be prepared" ;;
    *) fail "T49 non-array template: warns that github-sync enablement could not be prepared" "got: $t49_out" ;;
esac
case "$(cat "$V/.obsidian/community-plugins.json" 2>/dev/null)" in
    *github-sync*) fail "T49 non-array template: github-sync is not injected" "got: $(cat "$V/.obsidian/community-plugins.json")" ;;
    *) pass "T49 non-array template: github-sync is not injected" ;;
esac

T="$TMP/t50-tmpl"; V="$TMP/t50-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/.obsidian"; stamp_vault "$V" "0.1.0"
printf '%s\n' '["dataview"]' > "$V/.obsidian/community-plugins.json"
printf '%s\n' '{"calendar":true}' > "$T/.obsidian/community-plugins.json"
t50_pre_sha=$(sha_of "$V/.obsidian/community-plugins.json")
t50_out=$(run_upgrade --yes 2>&1); t50_rc=$?
assert_eq "T50 non-array template: vault plugin list untouched" "$t50_pre_sha" "$(sha_of "$V/.obsidian/community-plugins.json")"
assert_eq "T50 non-array template: run still exits 0 (warn-and-continue)" "0" "$t50_rc"
case "$t50_out" in
    *"template plugin list "*"is not a JSON array; leaving the vault's list untouched"*) pass "T50 non-array template: warns that the template plugin list is not an array" ;;
    *) fail "T50 non-array template: warns that the template plugin list is not an array" "got: $t50_out" ;;
esac
T="$TMP/t51-tmpl"; V="$TMP/t51-vault"; make_template "$T" "1.0.0"; add_optional_github_sync "$T"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
printf '%s\n' '{"calendar":true}' > "$T/.obsidian/community-plugins.json"
run_upgrade --yes --with-github-sync >/dev/null 2>&1
if [ -e "$V/.obsidian/community-plugins.json" ]; then
    fail "T51 non-array template: no plugin list is created in a vault that lacks one" "got: $(cat "$V/.obsidian/community-plugins.json")"
else
    pass "T51 non-array template: no plugin list is created in a vault that lacks one"
fi
T="$TMP/t52-tmpl"; V="$TMP/t52-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/.obsidian"; stamp_vault "$V" "0.1.0"
printf '%s\n' '["dataview"]' > "$V/.obsidian/community-plugins.json"
run_upgrade --yes >/dev/null 2>&1
merged=$("$PY" -c 'import json,sys;print(",".join(sorted(json.load(open(sys.argv[1])))))' "$V/.obsidian/community-plugins.json" 2>/dev/null)
assert_eq "T52 list template: still merges add-only" "calendar,dataview,new" "$merged"

t53_seed() {
    T="$TMP/$1-tmpl"; V="$TMP/$1-vault"
    make_template "$T" "1.0.0"
    printf '{"promptDelete":false,"alwaysUpdateLinks":true}\n' > "$T/.obsidian/app.json"
    mkdir -p "$V"; stamp_vault "$V" "0.1.0"
    run_upgrade --yes >/dev/null 2>&1
    printf '{"metadata":{"version":"1.0.1"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"
}
t53_stamp_version() { "$PY" -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version",""))' "$V/.vault-template.json" 2>/dev/null; }

t53_seed t53
printf '{"promptDelete":false,"alwaysUpdateLinks":true}' > "$V/.obsidian/app.json"
t53_out=$(run_upgrade --yes 2>&1); t53_rc=$?
assert_eq "T53 trailing-newline-only .obsidian/app.json: run exits 0" "0" "$t53_rc"
case "$t53_out" in
    *LOCAL-EDIT*|*"local edits withheld"*) fail "T53 trailing-newline-only .obsidian/app.json is not a local edit" "got: $t53_out" ;;
    *) pass "T53 trailing-newline-only .obsidian/app.json is not a local edit" ;;
esac
assert_eq "T53 stamp advances to the template version" "1.0.1" "$(t53_stamp_version)"
if [ "$(cat "$V/.obsidian/app.json")" = '{"promptDelete":false,"alwaysUpdateLinks":true}' ]; then
    pass "T53 the vault's Obsidian-written file is left as Obsidian wrote it"
else
    fail "T53 the vault's Obsidian-written file is left as Obsidian wrote it" "got: $(cat "$V/.obsidian/app.json")"
fi

t53_seed t54
printf '{"promptDelete":true,"alwaysUpdateLinks":true}' > "$V/.obsidian/app.json"
t54_out=$(run_upgrade --yes 2>&1); t54_rc=$?
if [ "$t54_rc" -ne 0 ]; then pass "T54 a real value change in app.json still exits non-zero"; else fail "T54 a real value change in app.json still exits non-zero" "rc=0, out: $t54_out"; fi
case "$t54_out" in
    *"local edits withheld (not overwritten): .obsidian/app.json"*) pass "T54 a real value change in app.json is still withheld" ;;
    *) fail "T54 a real value change in app.json is still withheld" "got: $t54_out" ;;
esac
assert_eq "T54 stamp NOT advanced (still the first upgrade's)" "1.0.0" "$(t53_stamp_version)"

t53_seed t55
printf 'DEFAULT_X=1\n\n\n' > "$V/.env.example"
t55_dry=$(run_upgrade --dry-run 2>&1)
case "$t55_dry" in
    *"LOCAL-EDIT"*".env.example"*|*"WRITE"*".env.example"*) pass "T55 extra blank lines at EOF are still a difference (not ignored)" ;;
    *) fail "T55 extra blank lines at EOF are still a difference (not ignored)" "got: $t55_dry" ;;
esac

if jq -n . >/dev/null 2>&1; then
    t53_seed t56
    printf '{\n\t"alwaysUpdateLinks": true,\n\t"promptDelete": false\n}' > "$V/.obsidian/app.json"
    t56_out=$(run_upgrade --yes 2>&1); t56_rc=$?
    assert_eq "T56 re-indented/re-ordered .obsidian/app.json (same JSON): run exits 0" "0" "$t56_rc"
    case "$t56_out" in
        *LOCAL-EDIT*|*"local edits withheld"*) fail "T56 same-JSON app.json is not a local edit" "got: $t56_out" ;;
        *) pass "T56 same-JSON app.json is not a local edit" ;;
    esac
    assert_eq "T56 stamp advances" "1.0.1" "$(t53_stamp_version)"
else
    echo "SKIP T56 — no working jq on PATH"
fi

t57_bin="$TMP/t57-bin"; mkdir -p "$t57_bin"
printf '#!/bin/sh\nexit 127\n' > "$t57_bin/jq"; chmod +x "$t57_bin/jq"
t53_seed t57
printf '{"promptDelete":false,"alwaysUpdateLinks":true}' > "$V/.obsidian/app.json"
t57_out=$(PATH="$t57_bin:$PATH" run_upgrade --yes 2>&1); t57_rc=$?
if [ "$t57_rc" -eq 0 ]; then pass "T57 no jq: the trailing-newline-only case still exits 0"; else fail "T57 no jq: the trailing-newline-only case still exits 0" "rc=$t57_rc, out: $t57_out"; fi
t53_seed t57b
printf '{\n"promptDelete": false,\n"alwaysUpdateLinks": true\n}' > "$V/.obsidian/app.json"
t57b_out=$(PATH="$t57_bin:$PATH" run_upgrade --yes 2>&1); t57b_rc=$?
if [ "$t57b_rc" -ne 0 ]; then pass "T57 no jq: JSON-formatting-only difference falls back to the byte rule (withheld)"; else fail "T57 no jq: JSON-formatting-only difference falls back to the byte rule (withheld)" "rc=0, out: $t57b_out"; fi
case "$t57b_out" in
    *"jq"*"trailing-newline"*) pass "T57 no jq: the run notes the reduced comparison" ;;
    *) fail "T57 no jq: the run notes the reduced comparison" "got: $t57b_out" ;;
esac

T="$TMP/t58-tmpl"; V="$TMP/t58-vault"
make_template "$T" "0.9.0"
printf '{"promptDelete":false}\n' > "$T/.obsidian/app.json"
mkdir -p "$V"; cp -r "$T/." "$V/"; rm -f "$V/marketplace/.claude-plugin/marketplace.json"
stamp_vault "$V" "0.9.0"
git -C "$V" init -q
git -C "$V" config user.email "test@example.com"
git -C "$V" config user.name "Test"
git -C "$V" add -A
git -C "$V" commit -q -m "stamp 0.9.0"
printf '{"promptDelete":false}' > "$V/.obsidian/app.json"
git -C "$V" add -A
git -C "$V" commit -q -m "Obsidian rewrote app.json without the final newline"
printf '{"metadata":{"version":"1.0.0"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"
printf '{"promptDelete":true}\n' > "$T/.obsidian/app.json"
t58_out=$(run_upgrade --yes 2>&1); t58_rc=$?
if [ "$t58_rc" -eq 0 ]; then pass "T58 git baseline: newline-only vault drift + a real template change exits 0"; else fail "T58 git baseline: newline-only vault drift + a real template change exits 0" "rc=$t58_rc, out: $t58_out"; fi
assert_eq "T58 git baseline: the template's new app.json was written" "$(sha_of "$T/.obsidian/app.json")" "$(sha_of "$V/.obsidian/app.json")"

t62_seed() {
    T="$TMP/$1-tmpl"; V="$TMP/$1-vault"
    make_template "$T" "1.0.0"
    printf '{"promptDelete":false,"alwaysUpdateLinks":true}\n' > "$T/.obsidian/app.json"
    mkdir -p "$V"; stamp_vault "$V" "0.1.0"
    git -C "$V" init -q
    git -C "$V" config user.email "test@example.com"
    git -C "$V" config user.name "Test"
    git -C "$V" add -A
    git -C "$V" commit -q --no-verify -m "seed"
    run_upgrade --yes >/dev/null 2>&1
    git -C "$V" add -A
    git -C "$V" commit -q --no-verify -m "upgrade 1.0.0"
    printf '{"metadata":{"version":"1.0.1"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"
    printf '{"promptDelete":true,"alwaysUpdateLinks":true}\n' > "$T/.obsidian/app.json"
}
t62_expect_taken() {
    assert_eq "$1: run exits 0" "0" "$t62_rc"
    assert_eq "$1: the template's new app.json was written" "$(sha_of "$T/.obsidian/app.json")" "$(sha_of "$V/.obsidian/app.json")"
    assert_eq "$1: stamp advances" "1.0.1" "$(t53_stamp_version)"
}
t62_expect_withheld() {
    assert_eq "$1: run exits 3 (NEEDS-RECONCILE)" "3" "$t62_rc"
    case "$t62_out" in
        *"local edits withheld (not overwritten): .obsidian/app.json"*) pass "$1: app.json is withheld as a local edit" ;;
        *) fail "$1: app.json is withheld as a local edit" "got: $t62_out" ;;
    esac
    assert_eq "$1: stamp NOT advanced" "1.0.0" "$(t53_stamp_version)"
}

t62_seed t62a
printf '{"promptDelete":false,"alwaysUpdateLinks":true}' > "$V/.obsidian/app.json"
t62_out=$(run_upgrade --yes 2>&1); t62_rc=$?
t62_expect_taken "T62a newline-only rewrite + later template change"
if jq -n . >/dev/null 2>&1; then
    t62_seed t62b
    printf '{\n\t"alwaysUpdateLinks": true,\n\t"promptDelete": false\n}' > "$V/.obsidian/app.json"
    t62_out=$(run_upgrade --yes 2>&1); t62_rc=$?
    t62_expect_taken "T62b re-indented rewrite + later template change"
else
    echo "SKIP T62b — no working jq on PATH"
fi
t62_seed t62c
printf '{"promptDelete":"edited-by-hand","alwaysUpdateLinks":true}' > "$V/.obsidian/app.json"
t62_out=$(run_upgrade --yes 2>&1); t62_rc=$?
t62_expect_withheld "T62c real local edit over a snapshot"
t53_seed t62d
printf '{"promptDelete":false,"alwaysUpdateLinks":true}' > "$V/.obsidian/app.json"
printf '{"promptDelete":true,"alwaysUpdateLinks":true}\n' > "$T/.obsidian/app.json"
t62_out=$(run_upgrade --yes 2>&1); t62_rc=$?
t62_expect_withheld "T62d snapshot-only vault, no git baseline"
t62_seed t62e
printf '{"promptDelete":"poisoned","alwaysUpdateLinks":true}' > "$V/.obsidian/app.json"
git -C "$V" add -A
git -C "$V" commit -q --no-verify -m "autosync: edit + stamp in one commit"
printf '{"template":"luna-second-brain","version":"1.0.0","upgraded_at":"2026-01-02T00:00:00Z","files":%s}\n' "$("$PY" -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])).get("files",{})))' "$V/.vault-template.json")" > "$V/.vault-template.json"
git -C "$V" add -A
git -C "$V" commit -q --no-verify -m "stamp re-touched"
t62_out=$(run_upgrade --yes 2>&1); t62_rc=$?
t62_expect_withheld "T62e local edit committed alongside the stamp"

t53_seed t59
printf '{"promptDelete":true,"alwaysUpdateLinks":true}' > "$V/.obsidian/app.json"
t59_pre_sha=$(sha_of "$V/.obsidian/app.json")
t59_out=$(run_upgrade --yes 2>/dev/null); t59_rc=$?
assert_eq "T59 withheld-local-edits-only run exits 3" "3" "$t59_rc"
case "$t59_out" in
    *"upgrade: NEEDS-RECONCILE — 1 local edit(s) withheld, version stamp NOT written"*) pass "T59 stdout carries the stable NEEDS-RECONCILE line" ;;
    *) fail "T59 stdout carries the stable NEEDS-RECONCILE line" "got: $t59_out" ;;
esac
t59_last=$(printf '%s\n' "$t59_out" | tail -n 1)
case "$t59_last" in
    "upgrade: NEEDS-RECONCILE"*) pass "T59 the NEEDS-RECONCILE line is the LAST stdout line (callers show it as the detail)" ;;
    *) fail "T59 the NEEDS-RECONCILE line is the LAST stdout line (callers show it as the detail)" "last: $t59_last" ;;
esac
assert_eq "T59 the withheld file is untouched" "$t59_pre_sha" "$(sha_of "$V/.obsidian/app.json")"
assert_eq "T59 stamp NOT advanced" "1.0.0" "$(t53_stamp_version)"
t59_check=$(run_upgrade --check 2>&1)
case "$t59_check" in
    *"template v1.0.1 available (vault is v1.0.0)"*) pass "T59 --check afterwards still reports the template update as available" ;;
    *) fail "T59 --check afterwards still reports the template update as available" "got: $t59_check" ;;
esac
t53_seed t60
printf '{"promptDelete":true,"alwaysUpdateLinks":true}' > "$V/.obsidian/app.json"
mkdir -p "$V/.vault-template.base"; cp "$T/_CLAUDE.md" "$V/.vault-template.base/_CLAUDE.md"
printf '# Operating Manual OURS\n\nline-a\nline-b\nline-c\n' > "$V/_CLAUDE.md"
printf '# Operating Manual THEIRS\n\nline-a\nline-b\nline-c\n' > "$T/_CLAUDE.md"
t60_out=$(run_upgrade --yes 2>&1); t60_rc=$?
assert_eq "T60 local edit + _CLAUDE.md conflict stays rc 1" "1" "$t60_rc"
case "$t60_out" in
    *NEEDS-RECONCILE*) fail "T60 a mixed failure is not labelled NEEDS-RECONCILE" "got: $t60_out" ;;
    *) pass "T60 a mixed failure is not labelled NEEDS-RECONCILE" ;;
esac
t53_seed t61
mkdir -p "$T/_Templates" "$V/_Templates"
printf 'template body\n' > "$T/_Templates/daily.md"
printf 'vault body\n' > "$V/_Templates/daily.md"
t61_out=$(run_upgrade --dry-run 2>&1)
case "$t61_out" in
    *"REPORT       _Templates/daily.md (template changed"*) pass "T61 REPORT plan row keeps its column alignment" ;;
    *) fail "T61 REPORT plan row keeps its column alignment" "got: $t61_out" ;;
esac

t63_gl1() { cat > "$1" <<'EOF'
title = "vault gitleaks"

[extend]
useDefault = true

[allowlist]
description = "shipped allowlist"
regexes = ['''sk-test-[0-9]+''']
EOF
}
t63_gl2() { cat > "$1" <<'EOF'
# shipped by the template
title = "vault gitleaks"

[extend]
useDefault = true

[[rules]]
id = "rule-a"
regex = '''AAA[0-9]+'''

[[rules]]
id = "rule-b"
regex = '''BBB[0-9]+'''

[allowlist]
description = "shipped allowlist"
regexes = ['''sk-test-[0-9]+''', '''ghp_EXAMPLE''']
paths = ['''graphify-out/.*''']
stopwords = ["example"]
EOF
}
t63_gl2_hand() { cat > "$1" <<'EOF'
title = "vault gitleaks"
[extend]
useDefault = true   # keep the shipped rules

# hand-landed: the shipped fix
[[rules]]
id = "rule-b"
regex = '''BBB[0-9]+'''
[[rules]]
id = "rule-a"
regex = '''AAA[0-9]+'''

[allowlist]
description = "shipped allowlist"
stopwords = ["example"]
paths = ['''graphify-out/.*''']
regexes = ['''ghp_EXAMPLE''', '''sk-test-[0-9]+''']
EOF
}
t63_gi1() { printf '.env\n.env.*\n' > "$1"; }
t63_gi2() { printf '.env\n.env.*\n# graphify output\ngraphify-out/\n*.cache\n' > "$1"; }
t63_gi2_hand() { printf '# my own block\n*.cache\n\ngraphify-out/   \n.env.*\n.env\n' > "$1"; }
t63_seed() {
    T="$TMP/$1-tmpl"; V="$TMP/$1-vault"
    make_template "$T" "1.0.0"
    t63_gl1 "$T/.gitleaks.toml"; t63_gi1 "$T/.gitignore"
    mkdir -p "$V"; stamp_vault "$V" "0.1.0"
    run_upgrade --yes >/dev/null 2>&1
    printf '{"metadata":{"version":"1.0.1"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"
    t63_gl2 "$T/.gitleaks.toml"; t63_gi2 "$T/.gitignore"
}
t63_expect_taken() {
    local lbl="$1" f; shift
    assert_eq "$lbl: run exits 0" "0" "$t63_rc"
    for f in "$@"; do assert_eq "$lbl: $f is the template copy" "$(sha_of "$T/$f")" "$(sha_of "$V/$f")"; done
    assert_eq "$lbl: stamp advances" "1.0.1" "$(t53_stamp_version)"
    case "$t63_out" in
        *"local edits withheld"*) fail "$lbl: nothing is withheld" "got: $t63_out" ;;
        *) pass "$lbl: nothing is withheld" ;;
    esac
}
t63_expect_withheld() {
    assert_eq "$1: run exits 3 (NEEDS-RECONCILE)" "3" "$t63_rc"
    case "$t63_out" in
        *"local edits withheld (not overwritten): $2"*) pass "$1: $2 is withheld as a local edit" ;;
        *) fail "$1: $2 is withheld as a local edit" "got: $t63_out" ;;
    esac
    assert_eq "$1: the vault copy is untouched" "$3" "$(sha_of "$V/$2")"
    assert_eq "$1: stamp NOT advanced" "1.0.0" "$(t53_stamp_version)"
}

t63_seed t63a
t63_gl2_hand "$V/.gitleaks.toml"; t63_gi2_hand "$V/.gitignore"
t63_out=$(run_upgrade --yes 2>&1); t63_rc=$?
t63_expect_taken "T63a converged .gitleaks.toml + .gitignore" .gitleaks.toml .gitignore
t63_seed t63b
t63_gl2_hand "$V/.gitleaks.toml"; t63_gi2_hand "$V/.gitignore"
t63_out=$(run_upgrade --dry-run 2>&1)
case "$t63_out" in
    *"WRITE        .gitleaks.toml (converged"*"WRITE        .gitignore (converged"*|*"WRITE        .gitignore (converged"*"WRITE        .gitleaks.toml (converged"*) pass "T63b plan rows say converged" ;;
    *) fail "T63b plan rows say converged" "got: $t63_out" ;;
esac
case "$t63_out" in
    *LOCAL-EDIT*) fail "T63b no LOCAL-EDIT row" "got: $t63_out" ;;
    *) pass "T63b no LOCAL-EDIT row" ;;
esac

t63_control_gl() {
    t63_seed "$1"
    t63_gl2_hand "$V/.gitleaks.toml"
    sed -i.bak "$2" "$V/.gitleaks.toml" && rm -f "$V/.gitleaks.toml.bak"
    t63_pre=$(sha_of "$V/.gitleaks.toml")
    t63_out=$(run_upgrade --yes 2>&1); t63_rc=$?
}
t63_control_gl t63c "s#^regexes = .*#regexes = ['''ghp_EXAMPLE''', '''sk-test-[0-9]+''', '''extra''']#"
t63_expect_withheld "T63c extra allowlist regex" .gitleaks.toml "$t63_pre"
t63_control_gl t63d "s#^regexes = .*#regexes = ['''sk-test-[0-9]+''']#"
t63_expect_withheld "T63d dropped allowlist regex" .gitleaks.toml "$t63_pre"
t63_control_gl t63e "s#AAA\\[0-9\\]+#AAA[0-9]*#"
t63_expect_withheld "T63e changed rule regex" .gitleaks.toml "$t63_pre"
t63_control_gl t63f 's#^stopwords = .*#stopwords = ["example", "more"]#'
t63_expect_withheld "T63f extra stopword" .gitleaks.toml "$t63_pre"
t63_control_gl t63g "s#^paths = .*#paths = ['''graphify-out/.*''', '''extra-dir/.*''']#"
t63_expect_withheld "T63g extra path" .gitleaks.toml "$t63_pre"
t63_control_gl t63h 's#^title = .*#title = #'
t63_expect_withheld "T63h TOML parse error" .gitleaks.toml "$t63_pre"
t63_seed t63i
t63_gl2_hand "$V/.gitleaks.toml"
t63_pre=$(sha_of "$V/.gitleaks.toml")
t63_shim="$TMP/t63i-shim"; mkdir -p "$t63_shim"
t63_real_py="$(command -v python3 || command -v python)"
printf '#!/bin/sh\ncase "$*" in *tomllib*) exit 1 ;; esac\nexec "%s" "$@"\n' "$t63_real_py" > "$t63_shim/python3"
chmod +x "$t63_shim/python3"
t63_out=$(PATH="$t63_shim:$PATH" run_upgrade --yes 2>&1); t63_rc=$?
t63_expect_withheld "T63i no tomllib" .gitleaks.toml "$t63_pre"
case "$t63_out" in
    *"tomllib"*) pass "T63i the missing parser is named in a note" ;;
    *) fail "T63i the missing parser is named in a note" "got: $t63_out" ;;
esac
t63_seed t63j
printf '.env\n*.cache\n!keep.cache\ngraphify-out/\n' > "$T/.gitignore"
printf '.env\ngraphify-out/\n!keep.cache\n*.cache\n' > "$V/.gitignore"
t63_pre=$(sha_of "$V/.gitignore")
t63_out=$(run_upgrade --yes 2>&1); t63_rc=$?
t63_expect_withheld "T63j reordered .gitignore with a ! line" .gitignore "$t63_pre"
t63_seed t63k
t63_gi2_hand "$V/.gitignore"; printf 'secret.txt\n' >> "$V/.gitignore"
t63_pre=$(sha_of "$V/.gitignore")
t63_out=$(run_upgrade --yes 2>&1); t63_rc=$?
t63_expect_withheld "T63k extra .gitignore pattern" .gitignore "$t63_pre"
t63_seed t63l
t63_gi2_hand "$V/.gitignore"; sed -i.bak 's#^graphify-out/ *$# graphify-out/#' "$V/.gitignore" && rm -f "$V/.gitignore.bak"
t63_pre=$(sha_of "$V/.gitignore")
t63_out=$(run_upgrade --yes 2>&1); t63_rc=$?
t63_expect_withheld "T63l leading-space pattern" .gitignore "$t63_pre"

T="$TMP/t64-tmpl"; V="$TMP/t64-vault"
make_template "$T" "1.0.0"
mkdir -p "$V"; cp -r "$T/." "$V/"
stamp_vault "$V" "0.9.0"
printf 'DEFAULT_X=1\r\n' > "$V/.env.example"
t64_pre=$(sha_of "$V/.env.example")
t64_dry=$(run_upgrade --dry-run 2>&1)
case "$t64_dry" in
    *"LOCAL-EDIT"*".env.example"*) fail "T64 EOL-only CRLF/LF is not a local edit" "got: $t64_dry" ;;
    *) pass "T64 EOL-only CRLF/LF is not a local edit" ;;
esac
case "$t64_dry" in
    *"WRITE        .env.example"*) fail "T64 EOL-only CRLF/LF file is not rewritten (reads as identical)" "got: $t64_dry" ;;
    *) pass "T64 EOL-only CRLF/LF file is not rewritten (reads as identical)" ;;
esac
run_upgrade --yes >/dev/null 2>&1; t64_rc=$?
assert_eq "T64 apply exits 0 (nothing withheld)" "0" "$t64_rc"
assert_eq "T64 apply leaves the CRLF file's bytes untouched" "$t64_pre" "$(sha_of "$V/.env.example")"
assert_eq "T64 stamp advances" "1.0.0" "$(t53_stamp_version)"

T="$TMP/t65-tmpl"; V="$TMP/t65-vault"
make_template "$T" "1.0.0"
printf '# template doc v1\n' > "$T/docs/guide.md"
mkdir -p "$V"; cp -r "$T/." "$V/"
stamp_vault "$V" "0.1.0"
run_upgrade --yes >/dev/null 2>&1
t65_snap=$("$PY" -c 'import json,sys; print(json.load(open(sys.argv[1])).get("files",{}).get("docs/guide.md",""))' "$V/.vault-template.json" 2>/dev/null)
assert_eq "T65 setup: stamp records a content snapshot for docs/guide.md" "sha256:$(sha_of "$V/docs/guide.md")" "$t65_snap"

printf '# template doc v1\nmy own local note\n' > "$V/docs/guide.md"
t65_pre=$(sha_of "$V/docs/guide.md")
printf '{"metadata":{"version":"1.1.0"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"
printf '# template doc v2\n' > "$T/docs/guide.md"
t65_dry=$(run_upgrade --dry-run 2>&1)
case "$t65_dry" in
    *"LOCAL-EDIT"*"docs/guide.md"*) pass "T65 dry-run surfaces LOCAL-EDIT for docs/guide.md (no --keep)" ;;
    *) fail "T65 dry-run surfaces LOCAL-EDIT for docs/guide.md (no --keep)" "got: $t65_dry" ;;
esac
run_upgrade --yes >/dev/null 2>&1; t65_rc=$?
assert_eq "T65 apply does NOT overwrite the local edit (default, no --keep)" "$t65_pre" "$(sha_of "$V/docs/guide.md")"
assert_eq "T65 apply exits 3 (NEEDS-RECONCILE)" "3" "$t65_rc"
assert_eq "T65 stamp NOT advanced" "1.0.0" "$(t53_stamp_version)"

t66_out=$(run_upgrade --yes --keep docs/guide.md 2>&1); t66_rc=$?
case "$t66_out" in
    *"KEEP-MINE"*"docs/guide.md"*) pass "T66 plan names docs/guide.md as kept" ;;
    *) fail "T66 plan names docs/guide.md as kept" "got: $t66_out" ;;
esac
assert_eq "T66 apply with --keep exits 0" "0" "$t66_rc"
assert_eq "T66 apply with --keep leaves the vault's content untouched" "$t65_pre" "$(sha_of "$V/docs/guide.md")"
assert_eq "T66 stamp advances" "1.1.0" "$(t53_stamp_version)"
t66_kept=$("$PY" -c 'import json,sys; print(json.load(open(sys.argv[1])).get("kept",{}).get("docs/guide.md",""))' "$V/.vault-template.json" 2>/dev/null)
assert_eq "T66 stamp records the keep-mine decision (template sha at decision time)" "sha256:$(sha_of "$T/docs/guide.md")" "$t66_kept"

printf '{"metadata":{"version":"1.2.0"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"
t67_dry=$(run_upgrade --dry-run 2>&1)
case "$t67_dry" in
    *"LOCAL-EDIT"*"docs/guide.md"*) fail "T67 kept file is NOT re-surfaced when the template hasn't changed it" "got: $t67_dry" ;;
    *) pass "T67 kept file is NOT re-surfaced when the template hasn't changed it" ;;
esac
run_upgrade --yes >/dev/null 2>&1; t67_rc=$?
assert_eq "T67 apply exits 0 (no re-prompt)" "0" "$t67_rc"
assert_eq "T67 apply leaves the kept file's content untouched" "$t65_pre" "$(sha_of "$V/docs/guide.md")"
assert_eq "T67 stamp advances" "1.2.0" "$(t53_stamp_version)"
t67_kept=$("$PY" -c 'import json,sys; print(json.load(open(sys.argv[1])).get("kept",{}).get("docs/guide.md",""))' "$V/.vault-template.json" 2>/dev/null)
assert_eq "T67 the keep-mine decision persists across a no-op re-prompt run" "sha256:$(sha_of "$T/docs/guide.md")" "$t67_kept"

printf '{"metadata":{"version":"1.3.0"}}\n' > "$T/marketplace/.claude-plugin/marketplace.json"
printf '# template doc v3\n' > "$T/docs/guide.md"
t68_dry=$(run_upgrade --dry-run 2>&1)
case "$t68_dry" in
    *"LOCAL-EDIT"*"docs/guide.md"*) pass "T68 a later template change to the kept file re-surfaces it (negative control)" ;;
    *) fail "T68 a later template change to the kept file re-surfaces it (negative control)" "got: $t68_dry" ;;
esac
run_upgrade --yes >/dev/null 2>&1; t68_rc=$?
assert_eq "T68 apply does NOT overwrite (re-surfaced local edit)" "$t65_pre" "$(sha_of "$V/docs/guide.md")"
assert_eq "T68 apply exits 3 (NEEDS-RECONCILE)" "3" "$t68_rc"
assert_eq "T68 stamp NOT advanced" "1.2.0" "$(t53_stamp_version)"

t69_timeout_bin=""
for t69_bin in timeout gtimeout; do
    if command -v "$t69_bin" >/dev/null 2>&1; then
        t69_timeout_bin="$t69_bin"
        break
    fi
done
if [ -n "$t69_timeout_bin" ]; then
    T="$TMP/t69-tmpl"; V="$TMP/t69-vault"
    make_template "$T" "1.0.0"; mkdir -p "$V"; stamp_vault "$V" "0.9.0"
    t69_out=$("$t69_timeout_bin" 5 bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes --keep 2>&1); t69_rc=$?
    if [ "$t69_rc" -eq 124 ]; then
        fail "T69 trailing --keep with no value does not hang" "timed out under $t69_timeout_bin (rc=124) — the arg parser hung"
    else
        assert_eq "T69 trailing --keep with no value exits 2" "2" "$t69_rc"
    fi
    case "$t69_out" in
        *"--keep requires a value"*) pass "T69 trailing --keep with no value reports a usage error" ;;
        *) fail "T69 trailing --keep with no value reports a usage error" "got: $t69_out" ;;
    esac
else
    echo "SKIP T69 trailing --keep with no value — no timeout/gtimeout binary"
fi

T="$TMP/t70-tmpl"; V="$TMP/t70-vault"
make_template "$T" "1.0.0"
mkdir -p "$V"; cp -r "$T/." "$V/"
stamp_vault "$V" "0.9.0"
printf 'DEFAULT_X=1\r' > "$V/.env.example"
t70_dry=$(run_upgrade --dry-run 2>&1)
case "$t70_dry" in
    *"WRITE        .env.example"*) pass "T70 a standalone trailing CR is a real difference (not converged)" ;;
    *) fail "T70 a standalone trailing CR is a real difference (not converged)" "got: $t70_dry" ;;
esac
run_upgrade --yes >/dev/null 2>&1; t70_rc=$?
assert_eq "T70 apply exits 0" "0" "$t70_rc"
assert_eq "T70 apply overwrites the bare-CR file with the template's" "$(sha_of "$T/.env.example")" "$(sha_of "$V/.env.example")"

rr_tmpl() {
    printf '# Operating Manual\n\nline-a\n\n---\n\n## Retrieval Routing — which organ answers what\n\nroute-body-1\nroute-body-2\n\n---\n\n## Vault Identity\n\nidentity-body\n' > "$1"
}
rr_old() {
    printf '# My Own Vault Title\n\nline-a\n\n---\n\n## Vault Identity\n\nidentity-body\n' > "$1"
}
rr_count() { grep -c '^## Retrieval Routing' "$1" 2>/dev/null; }
T="$TMP/t71-tmpl"; V="$TMP/t71-vault"; make_template "$T" "1.0.0"; rr_tmpl "$T/_CLAUDE.md"
mkdir -p "$V"; stamp_vault "$V" "0.3.6"; rr_old "$V/_CLAUDE.md"
dry=$(run_upgrade --dry-run 2>&1)
out=$(run_upgrade --yes 2>&1); rc=$?
assert_eq "T71 base-less upgrade rc" "0" "$rc"
case "$dry|$out" in
    *"_CLAUDE.md (only the Retrieval Routing section will be added"*"other template changes will not be merged"*"|"*"NOTE: only the Retrieval Routing section was added"*"other template changes were not merged"*) pass "T71 both the plan and the note name the only addition" ;;
    *) fail "T71 both the plan and the note name the only addition" "$dry | $out" ;;
esac
assert_eq "T71 base-less vault receives the Retrieval Routing section" "1" "$(rr_count "$V/_CLAUDE.md")"
assert_eq "T71 routing migration saves the template for the next merge" "$(sha_of "$T/_CLAUDE.md")" "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"
case "$(cat "$V/_CLAUDE.md")" in *route-body-2*) pass "T71 the section body arrived" ;; *) fail "T71 the section body arrived" "body missing" ;; esac
assert_eq "T71 the vault's own title line survives" "# My Own Vault Title" "$(head -n 1 "$V/_CLAUDE.md")"
case "$(cat "$V/_CLAUDE.md")" in *identity-body*) pass "T71 existing vault sections survive" ;; *) fail "T71 existing vault sections survive" "identity section lost" ;; esac
got_ver=$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$V/.vault-template.json" 2>/dev/null)
assert_eq "T71 stamp advances once the section is in" "1.0.0" "$got_ver"
t71_once=$(find "$V" -type f ! -name .vault-template.json -exec "${SHA256[@]}" {} \; | sort)
stamp_vault "$V" "0.3.6"
run_upgrade --yes >/dev/null 2>&1
assert_eq "T71 control: a second run adds no second copy" "1" "$(rr_count "$V/_CLAUDE.md")"
assert_eq "T71 control: a second run changes nothing" "$t71_once" "$(find "$V" -type f ! -name .vault-template.json -exec "${SHA256[@]}" {} \; | sort)"
rr_old "$V/_CLAUDE.md"; printf '\nline-newer\n' >> "$T/_CLAUDE.md"; stamp_vault "$V" "0.3.6"
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T71 an upgrade after the owner deleted the section rc" "0" "$rc"
assert_eq "T71 a section the owner deleted stays deleted" "0" "$(rr_count "$V/_CLAUDE.md")"
T="$TMP/t71b-tmpl"; V="$TMP/t71b-vault"; make_template "$T" "1.0.0"; rr_tmpl "$T/_CLAUDE.md"
mkdir -p "$V"; stamp_vault "$V" "0.3.6"
printf '# My Own Vault Title\n\n## Retrieval Routing — my wording\n\nmine-only\n\n## Vault Identity\n\nidentity-body\n' > "$V/_CLAUDE.md"
t71b_before=$(sha_of "$V/_CLAUDE.md")
run_upgrade --yes >/dev/null 2>&1
assert_eq "T71 control: an existing section is not duplicated" "1" "$(rr_count "$V/_CLAUDE.md")"
assert_eq "T71 control: an existing section leaves _CLAUDE.md untouched" "$t71b_before" "$(sha_of "$V/_CLAUDE.md")"
rr_old "$V/_CLAUDE.md"; printf '\nline-newer\n' >> "$T/_CLAUDE.md"; stamp_vault "$V" "0.3.6"
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T71b upgrade after the owner deleted their own section rc" "0" "$rc"
assert_eq "T71b a section the vault had before its first upgrade stays deleted" "0" "$(rr_count "$V/_CLAUDE.md")"
T="$TMP/t71c-tmpl"; V="$TMP/t71c-vault"; make_template "$T" "1.0.0"; rr_tmpl "$T/_CLAUDE.md"
mkdir -p "$V/.vault-template.base"; stamp_vault "$V" "0.3.6"
rr_old "$V/_CLAUDE.md"; rr_old "$V/.vault-template.base/_CLAUDE.md"
run_upgrade --yes >/dev/null 2>&1
assert_eq "T71 control: a vault with a base still gets the section once" "1" "$(rr_count "$V/_CLAUDE.md")"
assert_eq "T71 control: the base snapshot advances to the template" "$(sha_of "$T/_CLAUDE.md")" "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"

t72_installer() {
    # shellcheck disable=SC2016
    printf '#!/usr/bin/env bash\nrc=%s\nprintf "ran\\n" >> "$(dirname "$0")/../../installer-ran"\nexit "$rc"\n' "$2" > "$1/scripts/hooks/install-nostash-hooks.sh"
}
T="$TMP/t72-tmpl"; V="$TMP/t72-vault"; make_template "$T" "1.0.0"; t72_installer "$T" 0
mkdir -p "$V/.git"; stamp_vault "$V" "0.9.0"
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T72 upgrade rc" "0" "$rc"
assert_eq "T72 the hook installer ran once, from the refreshed vault copy" "1" "$(grep -c '^ran$' "$V/installer-ran" 2>/dev/null)"
T="$TMP/t72b-tmpl"; V="$TMP/t72b-vault"; make_template "$T" "1.0.0"; t72_installer "$T" 1
mkdir -p "$V/.git"; stamp_vault "$V" "0.9.0"
out=$(run_upgrade --yes 2>&1); rc=$?
assert_eq "T72 a failing installer fails the upgrade" "1" "$rc"
got_ver=$("$PY" -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$V/.vault-template.json" 2>/dev/null)
assert_eq "T72 a failing installer leaves the stamp behind so a re-run retries" "0.9.0" "$got_ver"
case "$out" in *"secret scan"*) pass "T72 the failure says the secret scan is off" ;; *) fail "T72 the failure says the secret scan is off" "got: $out" ;; esac
T="$TMP/t72c-tmpl"; V="$TMP/t72c-vault"; make_template "$T" "1.0.0"; t72_installer "$T" 1
mkdir -p "$V"; stamp_vault "$V" "0.9.0"
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T72 control: a vault with no .git skips the installer" "0" "$rc"

T="$TMP/t73-tmpl"; V="$TMP/t73-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; stamp_vault "$V" "0.9.0"
printf '# starter feeds\nhttps://example.invalid/releases.atom Example skip=alpha\n' > "$T/.feed-clip-feeds"
out=$(run_upgrade 2>&1)
case "$out" in *"WRITE-NEW    .feed-clip-feeds"*) pass "T73 dry run plans the feed list as a new file" ;; *) fail "T73 dry run plans the feed list as a new file" "got: $out" ;; esac
assert_eq "T73 dry run writes nothing" "MISSING" "$(sha_of "$V/.feed-clip-feeds")"
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T73 upgrade rc" "0" "$rc"
assert_eq "T73 a vault without the feed list gets the template's" "$(sha_of "$T/.feed-clip-feeds")" "$(sha_of "$V/.feed-clip-feeds")"

T="$TMP/t73b-tmpl"; V="$TMP/t73b-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; stamp_vault "$V" "0.9.0"
printf '# starter feeds\nhttps://example.invalid/releases.atom Example skip=alpha\n' > "$T/.feed-clip-feeds"
printf '# my feeds\nhttps://example.invalid/mine.atom Mine\n' > "$V/.feed-clip-feeds"
mine=$(sha_of "$V/.feed-clip-feeds")
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T73 upgrade rc over an edited feed list" "0" "$rc"
assert_eq "T73 an edited feed list is left byte for byte" "$mine" "$(sha_of "$V/.feed-clip-feeds")"
printf '# starter feeds, newer\nhttps://example.invalid/releases.atom Example skip=alpha,rc\n' > "$T/.feed-clip-feeds"
stamp_vault "$V" "0.9.0"
run_upgrade --yes >/dev/null 2>&1
assert_eq "T73 a later template change to the feed list does not overwrite the vault's" "$mine" "$(sha_of "$V/.feed-clip-feeds")"

T="$TMP/t74-tmpl"; V="$TMP/t74-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; stamp_vault "$V" "0.9.0"
printf '<!-- pointer -->\n\nRules live in _CLAUDE.md.\n\n## Antigravity\nUse bash scripts/lib/qmd-bounded.sh.\n' > "$T/AGENTS.md"
mkdir -p "$T/.agents"; printf '{}\n' > "$T/.agents/hooks.json"
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T74 upgrade rc" "0" "$rc"
assert_eq "T74 a vault without AGENTS.md receives the template's" "$(sha_of "$T/AGENTS.md")" "$(sha_of "$V/AGENTS.md")"
assert_eq "T74 no workspace .agents/hooks.json is copied into the vault" "MISSING" "$(sha_of "$V/.agents/hooks.json")"
T="$TMP/t74b-tmpl"; V="$TMP/t74b-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; stamp_vault "$V" "0.9.0"
printf 'new AGENTS.md\n' > "$T/AGENTS.md"; printf 'old AGENTS.md\n' > "$V/AGENTS.md"
run_upgrade --yes >/dev/null 2>&1
assert_eq "T74 a stale vault AGENTS.md is refreshed" "$(sha_of "$T/AGENTS.md")" "$(sha_of "$V/AGENTS.md")"
SETUP_SH="$HERE/setup.sh"; REAL_AGENTS="$HERE/../AGENTS.md"
if grep -E 'README\.md.*_CLAUDE\.md' "$SETUP_SH" | grep -q 'AGENTS\.md'; then pass "T74 setup.sh initial commit list includes AGENTS.md"; else fail "T74 setup.sh initial commit list includes AGENTS.md" "AGENTS.md absent from the _p list"; fi
if grep -q '_CLAUDE\.md' "$REAL_AGENTS" && grep -q 'scripts/lib/qmd-bounded\.sh' "$REAL_AGENTS" && grep -qi 'antigravity' "$REAL_AGENTS"; then pass "T74 template AGENTS.md keeps the _CLAUDE.md pointer and has the Antigravity addendum"; else fail "T74 template AGENTS.md keeps the _CLAUDE.md pointer and has the Antigravity addendum" "missing pointer, qmd-bounded or Antigravity"; fi
if [ ! -e "$HERE/../.agents/hooks.json" ]; then pass "T74 the template ships no .agents/hooks.json"; else fail "T74 the template ships no .agents/hooks.json" "present"; fi

T="$TMP/t75-tmpl"; V="$TMP/t75-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; stamp_vault "$V" "0.9.0"
printf '# Pointer\n\nRead _CLAUDE.md first.\n' > "$T/CLAUDE.md"
printf '# Luna\n\nNew machine: python -m pre_commit install\n' > "$V/CLAUDE.md"
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T75 upgrade rc" "0" "$rc"
assert_eq "T75 a vault root CLAUDE.md carrying pre_commit install gets the template pointer" "$(sha_of "$T/CLAUDE.md")" "$(sha_of "$V/CLAUDE.md")"
REAL_CLAUDE="$HERE/../CLAUDE.md"
if [ -f "$REAL_CLAUDE" ] && grep -q 'install-nostash-hooks\.sh' "$REAL_CLAUDE" && ! grep -Eiq 'pre[-_]commit install\b' "$REAL_CLAUDE"; then pass "T75 template CLAUDE.md names the no-stash installer and never says pre-commit install"; else fail "T75 template CLAUDE.md names the no-stash installer and never says pre-commit install" "missing, or it carries pre-commit install"; fi

for t76_case in untracked committed warns; do
    T="$TMP/t76-$t76_case-tmpl"; V="$TMP/t76-$t76_case-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; stamp_vault "$V" "0.9.0"
    printf '# Pointer\n\nRead _CLAUDE.md first.\n' > "$T/CLAUDE.md"
    printf '# My rules\n\nAlways answer in Hebrew.\n' > "$V/CLAUDE.md"
    [ "$t76_case" != warns ] || printf 'Never run pre-commit install here.\n' >> "$V/CLAUDE.md"
    if [ "$t76_case" = committed ]; then
        git -C "$V" init -q && git -C "$V" add -A && git -C "$V" -c user.email=t@t -c user.name=t commit -qm stamp
    fi
    mine="$(sha_of "$V/CLAUDE.md")"
    out="$(run_upgrade --yes 2>&1)"; rc=$?
    assert_eq "T76 $t76_case: the run needs a reconcile" "3" "$rc"
    assert_eq "T76 $t76_case: the user's CLAUDE.md is byte-identical" "$mine" "$(sha_of "$V/CLAUDE.md")"
    case "$out" in *"LOCAL-EDIT"*"CLAUDE.md"*"--keep CLAUDE.md"*) pass "T76 $t76_case: the plan names the file and how to keep it" ;; *) fail "T76 $t76_case: the plan names the file and how to keep it" "got: $out" ;; esac
    run_upgrade --yes --keep CLAUDE.md >/dev/null 2>&1; rc=$?
    assert_eq "T76 $t76_case: --keep finishes the upgrade" "0" "$rc"
    assert_eq "T76 $t76_case: the kept file is byte-identical" "$mine" "$(sha_of "$V/CLAUDE.md")"
done

T="$TMP/t77-tmpl"; V="$TMP/t77-vault"; make_template "$T" "1.0.0"; rr_tmpl "$T/_CLAUDE.md"
mkdir -p "$V"; stamp_vault "$V" "0.3.6"; rr_old "$V/_CLAUDE.md"
t77_stub="$TMP/t77-bin"; t77_tmpdir="$TMP/t77-tmpdir"; mkdir -p "$t77_stub" "$t77_tmpdir"
t77_git="$(command -v git)"
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" = "--version" ] && exit 1\nexec "%s" "$@"\n' "$t77_git" > "$t77_stub/git"; chmod +x "$t77_stub/git"
t77_out=$(PATH="$t77_stub:$PATH" TMPDIR="$t77_tmpdir" bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes 2>&1)
case "$t77_out" in *"git is missing or not runnable"*) pass "T77 setup: the git preflight failure branch ran" ;; *) fail "T77 setup: the git preflight failure branch ran" "got: $t77_out" ;; esac
assert_eq "T77 no migrated temp file is left behind when git is not runnable" "" "$(ls -A "$t77_tmpdir")"

T="$TMP/t78-tmpl"; V="$TMP/t78-vault"; make_template "$T" "1.0.0"; rr_tmpl "$T/_CLAUDE.md"
mkdir -p "$V"; stamp_vault "$V" "0.3.6"; rr_old "$V/_CLAUDE.md"
t78_stub="$TMP/t78-bin"; t78_tmpdir="$TMP/t78-tmpdir"; mkdir -p "$t78_stub" "$t78_tmpdir"
t78_mktemp="$(command -v mktemp)"
# shellcheck disable=SC2016
printf '#!/bin/sh\nfor f in "$TMPDIR"/luna-upgrade.*; do [ -s "$f" ] && grep -q "^## Retrieval Routing" "$f" 2>/dev/null && exit 1; done\nexec "%s" "$@"\n' "$t78_mktemp" > "$t78_stub/mktemp"; chmod +x "$t78_stub/mktemp"
t78_out=$(PATH="$t78_stub:$PATH" TMPDIR="$t78_tmpdir" bash "$UPGRADE" --template-dir "$T" --vault-dir "$V" --yes 2>&1)
case "$t78_out" in *"could not create a temp file"*) pass "T78 setup: the temp-file failure branch ran" ;; *) fail "T78 setup: the temp-file failure branch ran" "got: $t78_out" ;; esac
assert_eq "T78 no migrated temp file is left behind when a later temp file cannot be created" "" "$(ls -A "$t78_tmpdir")"

ver() { printf '{"metadata":{"version":"%s"}}\n' "$2" > "$1/marketplace/.claude-plugin/marketplace.json"; }
stamp_field() { "$PY" -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get(sys.argv[2],{}).get(sys.argv[3],""))' "$V/.vault-template.json" "$1" "$2"; }
kept_then_deleted_fixture() {
    T="$TMP/$1-tmpl"; V="$TMP/$1-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; cp -r "$T/." "$V/"
    stamp_vault "$V" "0.1.0"; run_upgrade --yes >/dev/null 2>&1
    printf 'my own note\n' > "$V/docs/guide.md"; ver "$T" 1.1.0
    printf '# template doc v2\n' > "$T/docs/guide.md"
    run_upgrade --yes --keep docs/guide.md >/dev/null 2>&1
    rm -f "$V/docs/guide.md"; ver "$T" 1.2.0
}

for t79_case in unchanged changed rekeep; do
    kept_then_deleted_fixture "t79-$t79_case"
    [ "$t79_case" = unchanged ] || printf '# template doc v3\n' > "$T/docs/guide.md"
    t79_args=(); [ "$t79_case" != rekeep ] || t79_args=(--keep docs/guide.md)
    run_upgrade --yes ${t79_args[@]+"${t79_args[@]}"} >/dev/null 2>&1; rc=$?
    assert_eq "T79 $t79_case: deleted kept file upgrade rc" "0" "$rc"
    assert_eq "T79 $t79_case: deleted kept file takes the template copy" "$(sha_of "$T/docs/guide.md")" "$(sha_of "$V/docs/guide.md")"
    assert_eq "T79 $t79_case: kept is cleared" "" "$(stamp_field kept docs/guide.md)"
done

for t80_flag in --take --take-all --take-template; do
    T="$TMP/t80$t80_flag-tmpl"; V="$TMP/t80$t80_flag-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; cp -r "$T/." "$V/"
    stamp_vault "$V" "0.1.0"; run_upgrade --yes >/dev/null 2>&1
    printf 'my own note\n' > "$V/docs/guide.md"; ver "$T" 1.1.0
    printf '# template doc v2\n' > "$T/docs/guide.md"
    out=$(run_upgrade --yes 2>&1); rc=$?
    assert_eq "T80 $t80_flag: without it the run needs a reconcile" "3" "$rc"
    case "$out" in *"--take <rel>"*"--keep <rel>"*) pass "T80 $t80_flag: the reconcile help names --take and --keep" ;; *) fail "T80 $t80_flag: the reconcile help names --take and --keep" "got: $out" ;; esac
    t80_args=("$t80_flag"); [ "$t80_flag" != --take ] || t80_args+=(docs/guide.md)
    if [ "$t80_flag" != --take ]; then
        out=$(run_upgrade --dry-run "$t80_flag" 2>&1)
        case "$out" in *WRITE*docs/guide.md*"overwrites local edit"*) pass "T80 $t80_flag: the dry-run warns that a local edit is overwritten" ;; *) fail "T80 $t80_flag: the dry-run warns that a local edit is overwritten" "got: $out" ;; esac
        assert_eq "T80 $t80_flag: the dry-run writes nothing" "$(sha_of_str 'my own note')" "$(sha_of "$V/docs/guide.md")"
    fi
    run_upgrade --yes "${t80_args[@]}" >/dev/null 2>&1; rc=$?
    assert_eq "T80 $t80_flag: rc" "0" "$rc"
    assert_eq "T80 $t80_flag: the template copy is taken" "$(sha_of "$T/docs/guide.md")" "$(sha_of "$V/docs/guide.md")"
    assert_eq "T80 $t80_flag: the stamp advances" "1.1.0" "$(t53_stamp_version)"
    assert_eq "T80 $t80_flag: the stamp records the template content" "sha256:$(sha_of "$T/docs/guide.md")" "$(stamp_field files docs/guide.md)"
done

kept_then_deleted_fixture t80k
printf 'my own note\n' > "$V/docs/guide.md"
ver "$T" 1.3.0; run_upgrade --yes --take-all >/dev/null 2>&1
assert_eq "T80 --take-all leaves a still-valid keep decision alone" "$(sha_of_str 'my own note')" "$(sha_of "$V/docs/guide.md")"
run_upgrade --yes --take docs/guide.md >/dev/null 2>&1; rc=$?
assert_eq "T80 --take on an already-current vault rc" "0" "$rc"
assert_eq "T80 --take overrides a keep, even on a current vault" "$(sha_of "$T/docs/guide.md")" "$(sha_of "$V/docs/guide.md")"
assert_eq "T80 --take clears kept" "" "$(stamp_field kept docs/guide.md)"
run_upgrade --yes --take docs/guide.md --keep docs/guide.md >/dev/null 2>&1; rc=$?
assert_eq "T80 --take and --keep on one file is a usage error" "2" "$rc"

T="$TMP/t80c-tmpl"; V="$TMP/t80c-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; stamp_vault "$V" "0.9.0"
printf '# Pointer\n' > "$T/CLAUDE.md"; printf '# My rules\n' > "$V/CLAUDE.md"
mine=$(sha_of "$V/CLAUDE.md")
run_upgrade --yes --take-all >/dev/null 2>&1; rc=$?
assert_eq "T80 --take-all still withholds your own root CLAUDE.md" "3" "$rc"
assert_eq "T80 your own root CLAUDE.md is byte-identical" "$mine" "$(sha_of "$V/CLAUDE.md")"
run_upgrade --yes --take CLAUDE.md >/dev/null 2>&1
assert_eq "T80 --take CLAUDE.md by name takes the template's" "$(sha_of "$T/CLAUDE.md")" "$(sha_of "$V/CLAUDE.md")"

T="$TMP/t81-tmpl"; V="$TMP/t81-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/scripts/hooks" "$V/.claude"; stamp_vault "$V" "0.9.0"
printf 'template-side stray\n' > "$T/scripts/hooks/mine.local.sh"; printf 'template-side stray\n' > "$T/CLAUDE.local.md"
printf 'my hook\n' > "$V/scripts/hooks/mine.local.sh"; printf 'my rules\n' > "$V/CLAUDE.local.md"
printf 'my untracked script\n' > "$V/scripts/mine.sh"; printf '{}\n' > "$V/.claude/settings.local.json"
t81_mine() { cat "$V/scripts/hooks/mine.local.sh" "$V/CLAUDE.local.md" "$V/scripts/mine.sh" "$V/.claude/settings.local.json"; }
t81_before="$(t81_mine)"
run_upgrade --yes --take-all >/dev/null 2>&1; rc=$?
assert_eq "T81 upgrade rc" "0" "$rc"
assert_eq "T81 local override and untracked files survive untouched" "$t81_before" "$(t81_mine)"
T81_REPO="$TMP/t81-ignore"; mkdir -p "$T81_REPO"; git -C "$T81_REPO" init -q; cp "$HERE/../.gitignore" "$T81_REPO/"
for f in scripts/hooks/mine.local.sh scripts/mine.local CLAUDE.local.md; do
    if git -C "$T81_REPO" check-ignore -q "$f"; then pass "T81 the template gitignore ignores $f"; else fail "T81 the template gitignore ignores $f" "not ignored"; fi
done
if git -C "$T81_REPO" check-ignore -q "30-Resources/printer.local.md"; then fail "T81 a note with .local in its name stays tracked" "ignored"; else pass "T81 a note with .local in its name stays tracked"; fi

T="$TMP/t82-repo/templates/x"; V="$TMP/t82-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; cp -r "$T/." "$V/"; stamp_vault "$V" "0.1.0"
t82_git() { git -C "$TMP/t82-repo" -c user.email=t@t -c user.name=t "$@"; }
t82_git init -q; t82_git add -A; t82_git commit -qm v1
run_upgrade --yes >/dev/null 2>&1
printf '# template doc v2\n' > "$T/docs/guide.md"; t82_git commit -qam v2
cp "$T/docs/guide.md" "$V/docs/guide.md"
printf 'my env\n' > "$V/.env.example"
printf '# template doc v3\n' > "$T/docs/guide.md"; ver "$T" 1.1.0; t82_git commit -qam v3
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T82 an older template copy and a real edit need a reconcile" "3" "$rc"
assert_eq "T82 the older template copy is withheld" "$(sha_of_str '# template doc v2')" "$(sha_of "$V/docs/guide.md")"
assert_eq "T82 the real edit is left alone" "$(sha_of_str 'my env')" "$(sha_of "$V/.env.example")"
run_upgrade --yes --take-template >/dev/null 2>&1; rc=$?
assert_eq "T82 --take-template rc" "0" "$rc"
assert_eq "T82 --take-template resolves the older template copy" "$(sha_of "$T/docs/guide.md")" "$(sha_of "$V/docs/guide.md")"

T="$TMP/t83-repo/templates/x"; V="$TMP/t83-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; cp -r "$T/." "$V/"; stamp_vault "$V" "0.1.0"
t83_git() { git -C "$TMP/t83-repo" -c user.email=t@t -c user.name=t "$@"; }
t83_git init -q; t83_git add -A; t83_git commit -qm v1
printf '# template doc v2\n' > "$T/docs/guide.md"; t83_git commit -qam v2
cp "$T/docs/guide.md" "$V/docs/guide.md"
run_upgrade --yes >/dev/null 2>&1
t83_git show HEAD~1:templates/x/docs/guide.md > "$V/docs/guide.md"
t83_mine=$(sha_of "$V/docs/guide.md")
printf '# template doc v3\n' > "$T/docs/guide.md"; ver "$T" 1.1.0; t83_git commit -qam v3
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T83 a roll back to a version older than the last upgrade needs a reconcile" "3" "$rc"
assert_eq "T83 the rolled-back file is left alone" "$t83_mine" "$(sha_of "$V/docs/guide.md")"
run_upgrade --yes --take docs/./guide.md >/dev/null 2>&1; rc=$?
assert_eq "T83 --take with a non-canonical path is a usage error" "2" "$rc"

T="$TMP/t84-repo/templates/x"; V="$TMP/t84-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; cp -r "$T/." "$V/"; stamp_vault "$V" "0.1.0"
t84_git() { git -C "$TMP/t84-repo" -c user.email=t@t -c user.name=t "$@"; }
t84_git init -q; t84_git add -A; t84_git commit -qm a
cp "$T/docs/guide.md" "$TMP/t84-a.md"
run_upgrade --yes >/dev/null 2>&1
printf '# template doc b\n' > "$T/docs/guide.md"; t84_git commit -qam b
cp "$T/docs/guide.md" "$V/docs/guide.md"
cp "$TMP/t84-a.md" "$T/docs/guide.md"; ver "$T" 1.1.0; t84_git commit -qam revert
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T84 with the template back at the installed content, a different copy needs a reconcile" "3" "$rc"
assert_eq "T84 a possible deliberate roll back is left alone" "$(sha_of_str '# template doc b')" "$(sha_of "$V/docs/guide.md")"

setup_fixture() {
    V="$TMP/$1-vault"; mkdir -p "$V/scripts/lib" "$V/scripts/hooks" "$TMP/$1-bin" "$TMP/$1-home"
    cp "$HERE/setup.sh" "$V/scripts/setup.sh"
    printf '#!/usr/bin/env bash\necho t85\n' > "$V/scripts/lib/check-user-slug.sh"
    printf 'handover_mode() { echo local; }\nhandover_root_ensure() { echo none; }\n' > "$V/scripts/lib/handover-path.sh"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$V/scripts/hooks/install-nostash-hooks.sh"
    printf '#!/bin/sh\nexit 0\n' > "$TMP/$1-bin/pre-commit"; chmod +x "$TMP/$1-bin/pre-commit"
    cp "$HERE/../_CLAUDE.md" "$V/_CLAUDE.md"
}
setup_run() {
    (cd "$V" && HOME="$TMP/$1-home" PATH="$TMP/$1-bin:$PATH" GIT_CEILING_DIRECTORIES="$TMP" \
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t \
        GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t bash scripts/setup.sh >/dev/null 2>&1)
}
for variant in copy init; do
    setup_fixture "t85-$variant"
    [ "$variant" = init ] && git init -q "$V"
    setup_run "t85-$variant"; rc=$?
    assert_eq "T85-$variant setup rc" "0" "$rc"
    assert_eq "T85-$variant fresh setup records the _CLAUDE.md base" "$(sha_of "$V/_CLAUDE.md")" "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"
done
setup_fixture t85-used; git init -q "$V"
git -C "$V" -c user.email=t@t -c user.name=t commit -q --allow-empty -m used
setup_run t85-used; rc=$?
assert_eq "T85 control: setup on a vault with history rc" "0" "$rc"
assert_eq "T85 control: setup on a vault with history records no base" "MISSING" "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"

for variant in copy init; do
    setup_fixture "t85-edited-$variant"; printf '\nMY-EARLY-EDIT\n' >> "$V/_CLAUDE.md"
    [ "$variant" = init ] && git init -q "$V"
    t85_mine=$(sha_of "$V/_CLAUDE.md")
    setup_run "t85-edited-$variant"; rc=$?
    assert_eq "T85-edited-$variant setup rc" "0" "$rc"
    assert_eq "T85-edited-$variant setup records no base from an edited _CLAUDE.md" "MISSING" "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"
    T="$TMP/t85-edited-$variant-tmpl"; make_template "$T" "9.0.0"; stamp_vault "$V" "0.1.0"
    { cat "$HERE/../_CLAUDE.md"; printf '\nNEW-TEMPLATE-LINE\n'; } > "$T/_CLAUDE.md"
    out=$(run_upgrade --yes 2>&1); rc=$?
    assert_eq "T85-edited-$variant upgrade rc" "0" "$rc"
    assert_eq "T85-edited-$variant an edit made before setup survives the upgrade" "$t85_mine" "$(sha_of "$V/_CLAUDE.md")"
    case "$out" in *"could not be merged into your _CLAUDE.md"*) pass "T85-edited-$variant the run says the changes were not merged" ;; *) fail "T85-edited-$variant the run says the changes were not merged" "got: $out" ;; esac
done

setup_fixture t85-raced
printf '#!/bin/sh\ncase "$*" in *.vault-template.base/_CLAUDE.md*) printf "RACED-EDIT\\n" >> _CLAUDE.md ;; esac\nexec "%s" "$@"\n' "$(command -v cp)" > "$TMP/t85-raced-bin/cp"
chmod +x "$TMP/t85-raced-bin/cp"
setup_run t85-raced; rc=$?
assert_eq "T85-raced setup rc" "0" "$rc"
assert_eq "T85-raced the save happened" "1" "$(grep -c RACED-EDIT "$V/_CLAUDE.md")"
assert_eq "T85-raced a save during setup never becomes the base" "MISSING" "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"

setup_fixture t85-cut; printf '\nMY-EARLY-EDIT\n' >> "$V/_CLAUDE.md"
cat > "$TMP/t85-cut-bin/cp" <<CUT
#!/bin/sh
"$(command -v cp)" "\$@"
case "\$*" in *.vault-template.base/_CLAUDE.md*) kill -9 "\$PPID" ;; esac
CUT
chmod +x "$TMP/t85-cut-bin/cp"
setup_run t85-cut; rc=$?
assert_eq "T85-cut setup was killed at the copy" "137" "$rc"
assert_eq "T85-cut a killed setup leaves no base from an edited _CLAUDE.md" "MISSING" "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"

setup_fixture t85-overlap
cat > "$TMP/t85-overlap-bin/mv" <<OVERLAP
#!/bin/sh
case "\$*" in *.vault-template.base/_CLAUDE.md) printf 'OTHER-RUN-EDIT\n' >> _CLAUDE.md; cp _CLAUDE.md .vault-template.base/_CLAUDE.md.new ;; esac
exec "$(command -v mv)" "\$@"
OVERLAP
chmod +x "$TMP/t85-overlap-bin/mv"
setup_run t85-overlap; rc=$?
assert_eq "T85-overlap setup rc" "0" "$rc"
assert_eq "T85-overlap the other run happened" "1" "$(grep -c OTHER-RUN-EDIT "$V/_CLAUDE.md")"
assert_eq "T85-overlap another run's copy never becomes the base" "$(sha_of "$HERE/../_CLAUDE.md")" "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"

nb_old() { printf '# Operating Manual\n\nline-a\n\nremoved-line\n\nline-b\n\nline-c\n'; }
nb_new() { printf '# Operating Manual\n\nline-a\n\nline-b\n\nline-c\n'; }
T="$TMP/t86-tmpl"; V="$TMP/t86-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
nb_new > "$T/_CLAUDE.md"; { nb_old; printf '\nMY-OWN-LINE\n'; } > "$V/_CLAUDE.md"
t86_mine=$(sha_of "$V/_CLAUDE.md")
dry=$(run_upgrade --dry-run 2>&1)
assert_eq "T86 a preview writes no base" MISSING "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"
case "$dry" in *"your text is kept"*"save the template for the next upgrade"*) pass "T86 plan explains automatic recovery" ;; *) fail "T86 missing plan" "$dry" ;; esac
out=$(run_upgrade --yes 2>&1); rc=$?
assert_eq "T86 base-less upgrade rc" "0" "$rc"
assert_eq "T86 the vault's _CLAUDE.md is kept" "$t86_mine" "$(sha_of "$V/_CLAUDE.md")"
assert_eq "T86 saves the template, without user edits" "$(sha_of "$T/_CLAUDE.md")" "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"
case "$out" in
    *"copy $T/_CLAUDE.md"*) fail "T86 manual copy requested" "$out" ;;
    *"could not be merged into your _CLAUDE.md"*"Saved $T/_CLAUDE.md as the base for the next upgrade"*) pass "T86 run reports the skipped changes and saved base" ;;
    *) fail "T86 missing recovery result" "$out" ;;
esac
ver "$T" "1.1.0"
nb_new | sed 's/Operating Manual/New Manual/' > "$T/_CLAUDE.md"
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T86 second upgrade merges automatically" 0 "$rc"
assert_eq "T86 second upgrade keeps all local changes and takes the new line" "$({ nb_old | sed 's/Operating Manual/New Manual/'; printf '\nMY-OWN-LINE\n'; })" "$(cat "$V/_CLAUDE.md")"
assert_eq "T86 second upgrade advances the base" "$(sha_of "$T/_CLAUDE.md")" "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"

V="$TMP/t86-blocked"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
nb_old > "$V/_CLAUDE.md"; touch "$V/.vault-template.base"
t86_stamp=$(sha_of "$V/.vault-template.json")
out=$(run_upgrade --yes 2>&1); rc=$?
assert_eq "T86 blocked base write fails the upgrade" 1 "$rc"
assert_eq "T86 blocked base leaves version retryable" "$t86_stamp" "$(sha_of "$V/.vault-template.json")"
case "$out" in *"Saved $T/_CLAUDE.md"*) fail "T86 falsely reported a saved base" "$out" ;; *) pass "T86 no false success on failure" ;; esac

V="$TMP/t86-routing"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
printf '## Retrieval Routing\nroute-body\n\n## Tooling\nother template text\n' > "$T/_CLAUDE.md"
printf '# Local manual\n\n## Tooling\nmy own text\n' > "$V/_CLAUDE.md"
run_upgrade --yes >/dev/null 2>&1
assert_eq "T86 routing ends at the next heading without a divider" 1 "$(grep -c '^## Tooling' "$V/_CLAUDE.md")"
assert_eq "T86 only the routing body is added" 'my own text
route-body' "$(grep -E 'text|route-body' "$V/_CLAUDE.md")"

V="$TMP/t86-race"; mkdir -p "$V" "$TMP/t86-bin"; stamp_vault "$V" "0.1.0"
nb_new > "$T/_CLAUDE.md"; nb_old > "$V/_CLAUDE.md"
t86_compared=$(sha_of "$T/_CLAUDE.md")
cat > "$TMP/t86-bin/git" <<'STUB'
#!/bin/sh
"$REAL_GIT" "$@" || exit $?
if [ "$1" = merge-file ]; then
    if [ -f "$PREVIEW_MARKER" ]; then printf 'later edit\n' >> "$EDIT_TARGET"; fi
    touch "$PREVIEW_MARKER"
fi
STUB
chmod +x "$TMP/t86-bin/git"
REAL_GIT="$(command -v git)" PREVIEW_MARKER="$TMP/t86-template-preview" EDIT_TARGET="$T/_CLAUDE.md" PATH="$TMP/t86-bin:$PATH" run_upgrade --yes >/dev/null 2>&1
assert_eq "T86 template changed after the comparison" 'later edit' "$(tail -1 "$T/_CLAUDE.md")"
assert_eq "T86 the later edit never enters the saved base" "$t86_compared" "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"

T="$TMP/t86-saving-tmpl"; V="$TMP/t86-saving"; make_template "$T" "1.0.0"; rr_tmpl "$T/_CLAUDE.md"
mkdir -p "$V"; stamp_vault "$V" "0.1.0"; rr_old "$V/_CLAUDE.md"
REAL_GIT="$(command -v git)" PREVIEW_MARKER="$TMP/t86-vault-preview" EDIT_TARGET="$V/_CLAUDE.md" PATH="$TMP/t86-bin:$PATH" run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T86 an edit during routing stops the upgrade" 1 "$rc"
assert_eq "T86 the owner's save survives" 'later edit' "$(tail -1 "$V/_CLAUDE.md")"
assert_eq "T86 a skipped migration records no base" MISSING "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"

T="$TMP/t87-tmpl"; V="$TMP/t87-vault"; make_template "$T" "1.0.0"; mkdir -p "$V"; stamp_vault "$V" "0.1.0"
nb_new > "$T/_CLAUDE.md"; nb_new > "$V/_CLAUDE.md"
out=$(run_upgrade --yes 2>&1); rc=$?
assert_eq "T87 base-less identical upgrade rc" "0" "$rc"
assert_eq "T87 an identical _CLAUDE.md records the base" "$(sha_of "$T/_CLAUDE.md")" "$(sha_of "$V/.vault-template.base/_CLAUDE.md")"
case "$out" in *"could not be merged"*) fail "T87 no unmerged notice" "got: $out" ;; *) pass "T87 no unmerged notice" ;; esac

T="$TMP/t88-tmpl"; V="$TMP/t88-vault"; make_template "$T" "1.0.0"; mkdir -p "$V/.vault-template.base"; stamp_vault "$V" "0.1.0"
nb_new > "$T/_CLAUDE.md"; nb_old > "$V/.vault-template.base/_CLAUDE.md"; { nb_old; printf '\nMY-OWN-LINE\n'; } > "$V/_CLAUDE.md"
run_upgrade --yes >/dev/null 2>&1; rc=$?
assert_eq "T88 control: upgrade with a base rc" "0" "$rc"
assert_eq "T88 control: the removed line goes" "0" "$(grep -c '^removed-line$' "$V/_CLAUDE.md")"
assert_eq "T88 control: the adopter's line stays" "1" "$(grep -c '^MY-OWN-LINE$' "$V/_CLAUDE.md")"

T89_REPO="$(cd "$HERE/../../.." 2>/dev/null && pwd)"
T89_PS1S=(
    "scripts/setup.ps1"
    "scripts/upgrade.ps1"
    "scripts/test-upgrade.ps1"
    "scripts/test-vault-git.ps1"
    "scripts/test-vault-sweeper.ps1"
    "scripts/vault-autosync.ps1"
    "scripts/Test-SalusOverlay.ps1"
    "scripts/lib/Salus-Overlay.ps1"
)
if git -C "$T89_REPO" cat-file -e cf569dc176:templates/luna-second-brain/scripts/setup.ps1 2>/dev/null \
    && git -C "$T89_REPO" cat-file -e d82892d2d9:templates/luna-second-brain/scripts/setup.ps1 2>/dev/null; then
    T="$TMP/t89-tmpl"; V="$TMP/t89-vault"; make_template "$T" "1.0.0"
    mkdir -p "$V/scripts/lib"; stamp_vault "$V" "0.9.0"
    for p in "${T89_PS1S[@]}"; do
        git -C "$T89_REPO" show "cf569dc176:templates/luna-second-brain/$p" > "$V/$p" \
            || fail "T89 extract cf569dc176:$p" "git show failed"
    done
    git -C "$T89_REPO" show "d82892d2d9:templates/luna-second-brain/scripts/setup.ps1" > "$V/scripts/setup.ps1" \
        || fail "T89 extract d82892d2d9:scripts/setup.ps1" "git show failed"
    "$PY" -c 'import sys; p=sys.argv[1]; d=open(p,"rb").read().replace(b"\r\n",b"\n").replace(b"\n",b"\r\n"); open(p,"wb").write(d)' "$V/scripts/upgrade.ps1" \
        || fail "T89 convert upgrade.ps1 to CRLF" "python failed"
    printf '* text=auto\n' > "$V/.gitattributes"
    if ! (git -C "$V" init -q && git -C "$V" add -A && git -C "$V" -c user.email=t@t -c user.name=t commit -qm seed); then
        fail "T89 git fixture commit" "git setup failed"
    fi
    out=$(run_upgrade --dry-run --plan-paths 2>&1); rc=$?
    assert_eq "T89 dry-run rc" "0" "$rc"
    for p in "${T89_PS1S[@]}"; do
        case "$out" in *"PLAN-PATH	REMOVE	$p"*) pass "T89 dry-run plans removal of $p" ;; *) fail "T89 dry-run plans removal of $p" "got: $out" ;; esac
        if [ -f "$V/$p" ]; then pass "T89 dry-run leaves $p on disk"; else fail "T89 dry-run leaves $p on disk" "missing"; fi
    done
    out=$(run_upgrade --yes 2>&1); rc=$?
    assert_eq "T89 upgrade rc" "0" "$rc"
    for p in "${T89_PS1S[@]}"; do
        if [ ! -e "$V/$p" ]; then pass "T89 upgrade removes unmodified $p"; else fail "T89 upgrade removes unmodified $p" "still present"; fi
    done
    assert_eq "T89 git ls-files scripts/*.ps1 empty after upgrade" "" "$(git -C "$V" ls-files 'scripts/*.ps1')"

    T="$TMP/t89b-tmpl"; V="$TMP/t89b-vault"; make_template "$T" "1.0.0"
    mkdir -p "$V/scripts/lib"; stamp_vault "$V" "0.9.0"
    git -C "$T89_REPO" show "cf569dc176:templates/luna-second-brain/scripts/setup.ps1" > "$V/scripts/setup.ps1" \
        || fail "T89b extract setup.ps1" "git show failed"
    printf '\n# local edit\n' >> "$V/scripts/setup.ps1"
    t89_edited_sha="$(sha_of "$V/scripts/setup.ps1")"
    git -C "$T89_REPO" show "cf569dc176:templates/luna-second-brain/scripts/test-upgrade.ps1" > "$V/scripts/test-upgrade.ps1" \
        || fail "T89b extract test-upgrade.ps1" "git show failed"
    git -C "$T89_REPO" show "cf569dc176:templates/luna-second-brain/scripts/vault-autosync.ps1" > "$V/scripts/vault-autosync.ps1" \
        || fail "T89b extract vault-autosync.ps1" "git show failed"
    git -C "$T89_REPO" show "cf569dc176:templates/luna-second-brain/scripts/test-vault-git.ps1" > "$V/scripts/test-vault-git.ps1" \
        || fail "T89b extract test-vault-git.ps1" "git show failed"
    git -C "$T89_REPO" show "cf569dc176:templates/luna-second-brain/scripts/test-vault-sweeper.ps1" > "$V/scripts/test-vault-sweeper.ps1" \
        || fail "T89b extract test-vault-sweeper.ps1" "git show failed"
    printf 'keep target\n' > "$V/keep-target.md"
    ln -s "$V/keep-target.md" "$V/scripts/upgrade.ps1"
    printf 'custom script\n' > "$V/scripts/custom.ps1"
    t89_custom_sha="$(sha_of "$V/scripts/custom.ps1")"
    if ! (git -C "$V" init -q && git -C "$V" add scripts/setup.ps1 scripts/test-upgrade.ps1 scripts/test-vault-git.ps1 scripts/upgrade.ps1 scripts/custom.ps1 scripts/test-vault-sweeper.ps1 .vault-template.json && git -C "$V" -c user.email=t@t -c user.name=t commit -qm seed && git -C "$V" ls-files --error-unmatch scripts/test-upgrade.ps1 >/dev/null 2>&1); then
        fail "T89b git fixture setup" "git setup failed"
    fi
    printf '\n# uncommitted edit\n' >> "$V/scripts/test-vault-git.ps1"
    t89_dirty_sha="$(sha_of "$V/scripts/test-vault-git.ps1")"
    git -C "$V" update-index --assume-unchanged scripts/test-vault-sweeper.ps1 || fail "T89b assume-unchanged setup" "git update-index failed"
    printf '\n# hidden edit\n' >> "$V/scripts/test-vault-sweeper.ps1"
    t89_hidden_sha="$(sha_of "$V/scripts/test-vault-sweeper.ps1")"
    out=$(run_upgrade --dry-run 2>&1)
    case "$out" in *"scripts/test-vault-git.ps1 (retired Windows script, edited or not tracked by git — kept"*) pass "T89b dry-run keeps a tracked script with an uncommitted edit" ;; *) fail "T89b dry-run keeps a tracked script with an uncommitted edit" "got: $out" ;; esac
    out=$(run_upgrade --yes 2>&1); rc=$?
    assert_eq "T89b mixed retired upgrade rc" "0" "$rc"
    assert_eq "T89b a kept script does not block the version stamp" "1.0.0" "$("$PY" -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$V/.vault-template.json")"
    assert_eq "T89b keeps the uncommitted edit byte-identical" "$t89_dirty_sha" "$(sha_of "$V/scripts/test-vault-git.ps1")"
    if [ ! -e "$V/scripts/test-upgrade.ps1" ]; then pass "T89b removes tracked unmodified retired script"; else fail "T89b removes tracked unmodified retired script" "still present"; fi
    if [ -f "$V/scripts/vault-autosync.ps1" ]; then pass "T89b keeps untracked retired script"; else fail "T89b keeps untracked retired script" "removed"; fi
    case "$out" in *"scripts/vault-autosync.ps1 (retired Windows script, edited or not tracked by git — kept"*) pass "T89b names untracked retired script as kept" ;; *) fail "T89b names untracked retired script as kept" "got: $out" ;; esac
    assert_eq "T89b keeps modified retired script byte-identical" "$t89_edited_sha" "$(sha_of "$V/scripts/setup.ps1")"
    case "$out" in *"scripts/setup.ps1 (retired Windows script, edited or not tracked by git — kept"*) pass "T89b names modified retired script as kept" ;; *) fail "T89b names modified retired script as kept" "got: $out" ;; esac
    if [ -L "$V/scripts/upgrade.ps1" ] && [ -f "$V/keep-target.md" ]; then pass "T89b keeps symlink retired script and target"; else fail "T89b keeps symlink retired script and target" "removed"; fi
    case "$out" in *"scripts/upgrade.ps1 (retired Windows script, edited or not tracked by git — kept"*) pass "T89b names symlink retired script as kept" ;; *) fail "T89b names symlink retired script as kept" "got: $out" ;; esac
    assert_eq "T89b leaves non-retired custom ps1 untouched" "$t89_custom_sha" "$(sha_of "$V/scripts/custom.ps1")"
    assert_eq "T89b keeps an edit hidden by assume-unchanged" "$t89_hidden_sha" "$(sha_of "$V/scripts/test-vault-sweeper.ps1")"
    case "$out" in *"scripts/test-vault-sweeper.ps1 (retired Windows script, edited or not tracked by git — kept"*) pass "T89b names the hidden edit as kept" ;; *) fail "T89b names the hidden edit as kept" "got: $out" ;; esac

    T="$TMP/t89c-tmpl"; V="$TMP/t89c-vault"; EXT="$TMP/t89c-ext"; make_template "$T" "1.0.0"
    mkdir -p "$V" "$EXT"; stamp_vault "$V" "0.9.0"
    git -C "$T89_REPO" show "cf569dc176:templates/luna-second-brain/scripts/setup.ps1" > "$EXT/setup.ps1" \
        || fail "T89c extract setup.ps1" "git show failed"
    t89c_ext_sha="$(sha_of "$EXT/setup.ps1")"
    ln -s "$EXT" "$V/scripts"
    out=$(run_upgrade --yes 2>&1); rc=$?
    assert_eq "T89c symlinked scripts dir upgrade rc" "0" "$rc"
    if [ -f "$EXT/setup.ps1" ]; then pass "T89c symlinked scripts dir keeps external file intact"; else fail "T89c symlinked scripts dir keeps external file intact" "deleted"; fi
    assert_eq "T89c external setup.ps1 byte-identical" "$t89c_ext_sha" "$(sha_of "$EXT/setup.ps1")"
    case "$out" in *"scripts/setup.ps1 (retired Windows script, edited or not tracked by git — kept"*) pass "T89c reports symlinked parent dir as kept" ;; *) fail "T89c reports symlinked parent dir as kept" "got: $out" ;; esac

    if [ "$(id -u)" -ne 0 ]; then
        T="$TMP/t89d-tmpl"; V="$TMP/t89d-vault"; make_template "$T" "1.0.0"
        mkdir -p "$V/scripts"; stamp_vault "$V" "0.9.0"
        git -C "$T89_REPO" show "cf569dc176:templates/luna-second-brain/scripts/setup.ps1" > "$V/scripts/setup.ps1" \
            || fail "T89d extract setup.ps1" "git show failed"
        if ! (git -C "$V" init -q && git -C "$V" add -A && git -C "$V" -c user.email=t@t -c user.name=t commit -qm seed); then
            fail "T89d git fixture setup" "git setup failed"
        fi
        chmod 000 "$V/scripts/setup.ps1"
        out=$(run_upgrade --yes 2>&1); rc=$?
        chmod 644 "$V/scripts/setup.ps1"
        assert_eq "T89d unreadable retired script upgrade rc" "0" "$rc"
        if [ -f "$V/scripts/setup.ps1" ]; then pass "T89d keeps unreadable retired script"; else fail "T89d keeps unreadable retired script" "deleted"; fi
        case "$out" in *"scripts/setup.ps1 (retired Windows script, edited or not tracked by git — kept"*) pass "T89d names unreadable retired script as kept" ;; *) fail "T89d names unreadable retired script as kept" "got: $out" ;; esac
    else
        echo "SKIP T89d — running as root"
    fi

    T="$TMP/t89e-tmpl"; V="$TMP/t89e-vault"; make_template "$T" "1.0.0"
    mkdir -p "$V/scripts"; stamp_vault "$V" "0.9.0"
    git -C "$T89_REPO" show "cf569dc176:templates/luna-second-brain/scripts/setup.ps1" > "$V/scripts/setup.ps1" \
        || fail "T89e extract setup.ps1" "git show failed"
    if ! (git -C "$V" init -q && git -C "$V" add -A && git -C "$V" -c user.email=t@t -c user.name=t commit -qm seed); then
        fail "T89e git fixture setup" "git setup failed"
    fi
    if ! printf 'not-a-git-index\n' > "$V/.git/index"; then
        fail "T89e corrupt git index write" "write failed"
    fi
    out=$(run_upgrade --yes 2>&1); rc=$?
    if [ "$rc" -eq 0 ] && [ -f "$V/scripts/setup.ps1" ] && [[ "$out" == *"kept: retired Windows script scripts/setup.ps1"* ]]; then
        pass "T89e corrupt git index keeps the script, names it and finishes"
    else
        fail "T89e corrupt git index keeps the script, names it and finishes" "rc=$rc exists=$([ -f "$V/scripts/setup.ps1" ] && echo y || echo n) out=$out"
    fi
elif [ "$(git -C "$T89_REPO" rev-parse --is-shallow-repository 2>/dev/null)" = "true" ]; then
    echo "SKIP T89 — shallow checkout lacks historical commit cf569dc176"
elif [ -d "$T89_REPO/templates/luna-second-brain" ]; then
    fail "T89 himmel history for retired ps1 scripts reachable" "commit cf569dc176 missing"
else
    echo "SKIP T89 — himmel repo history not reachable from $HERE"
fi

echo
if [ "$FAILED" -eq 0 ]; then echo "All upgrade tests passed."; else echo "$FAILED test(s) failed."; exit 1; fi
