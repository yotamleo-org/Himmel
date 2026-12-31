#!/usr/bin/env bash
# Read-only migration advisories against real engines and isolated install state.
# --real-clip <path> or --real-vault <path> replays private station samples.
# shellcheck disable=SC2154 # Shared fixture initializes the assertion counters.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/himmel-update.sh"
SOURCE_ROOT="$(cd "$(dirname "$SCRIPT")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/himmel-update-migrations.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" CLAUDE_CONFIG_DIR="$TMP/claude" HERMES_HOME="$TMP/hermes"
export HIMMELCTL_CACHE_DIR="$TMP/cache" USERPROFILE=''
export CODEX_BIN="$TMP/not-installed" CLAUDE_BIN="$TMP/not-installed"
export HIMMEL_UPDATE_CLAUDE_BIN="$TMP/not-installed"
unset HIMMEL_UPDATE_CHANNEL
mkdir -p "$HOME" "$CLAUDE_CONFIG_DIR" "$HIMMELCTL_CACHE_DIR"
# shellcheck source=scripts/lib/himmel-update-fixtures.sh
. "$SOURCE_ROOT/scripts/lib/himmel-update-fixtures.sh"
make_repo_channel
ROOT="$CHECKOUT_DIR"
mkdir -p "$ROOT/marketplace/plugins/handover/scripts" "$ROOT/marketplace/plugins/obsidian-triage/tools/lib"
cp "$SOURCE_ROOT/scripts/lib/handover-path.sh" "$ROOT/scripts/lib/"
cp "$SOURCE_ROOT/scripts/lib/timeout-bin.sh" "$ROOT/scripts/lib/"
mkdir -p "$ROOT/scripts/handover"
cp "$SOURCE_ROOT/scripts/lib/git-clean.sh" "$SOURCE_ROOT/scripts/lib/rename-aliases.tsv" "$ROOT/scripts/lib/"
cp "$SOURCE_ROOT/scripts/handover/move-renamed-dirs.sh" "$ROOT/scripts/handover/"
mkdir -p "$ROOT/scripts/setup" "$HOME/.claude"
cp "$SOURCE_ROOT/scripts/setup/migrate-renamed-names.py" "$ROOT/scripts/setup/"
cp "$SOURCE_ROOT/marketplace/plugins/handover/scripts/migrate-v1-to-v2.sh" "$ROOT/marketplace/plugins/handover/scripts/"
cp "$SOURCE_ROOT/marketplace/plugins/obsidian-triage/tools/migrate-clip-lifecycle.mjs" "$ROOT/marketplace/plugins/obsidian-triage/tools/"
cp "$SOURCE_ROOT/marketplace/plugins/obsidian-triage/tools/lib/evidence-kind.mjs" "$ROOT/marketplace/plugins/obsidian-triage/tools/lib/"
printf 'marketplace/\n.env\n' >> "$ROOT/.git/info/exclude"
export HANDOVER_DIR="$TMP/state repo/handovers" LUNA_VAULT_PATH="$TMP/vault sample"
mkdir -p "$HANDOVER_DIR/tester/standalones/#7-legacy" "$LUNA_VAULT_PATH/Clippings"
printf '%s\n' '---' 'template_version: 1' 'jira: TEST-7' '---' > "$HANDOVER_DIR/tester/standalones/#7-legacy/brief.md"
printf '%s\n' '---' 'processed: true' '---' 'legacy clip' > "$LUNA_VAULT_PATH/Clippings/legacy.md"
printf '%s\n' 'run scripts/handover/console-kit/go.sh' > "$HANDOVER_DIR/tester/moved-dir.md"
printf '%s\n' 'open it with bash scripts/lanes/leg-pr-open.sh t b' > "$HANDOVER_DIR/tester/moved-path.md"
printf '%s\n' 'CONSOLE_CONTEXT=1m' > "$ROOT/.env"
MANIFEST="$HANDOVER_DIR/tester/old-chief.fleet.json"
old_rows_key=legs # old-term-ok: the pre-rename fleet manifest key the migration rewrites
printf '{"schema":1,"%s":[{"doc":"/w/a.md","label":"N1"},{"doc":"/w/b.md","label":"N2"}],"watch":[]}\n' "$old_rows_key" > "$MANIFEST"
SETTINGS="$HOME/.claude/settings.json"
printf '%s\n' '{"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "bash scripts/hooks/guard-console-foreground.sh"}]}]}, "permissions": {"allow": ["Bash(bash scripts/cr/clear-cr-marker.sh:*)"]}}' > "$SETTINGS"
case "${1:-}" in
    --real-clip) cp "$2" "$LUNA_VAULT_PATH/Clippings/legacy.md" ;;
    --real-vault) cp -R "$2/." "$LUNA_VAULT_PATH/" ;;
esac

snapshot() {
    python3 -I - "$HANDOVER_DIR" "$LUNA_VAULT_PATH" "$ROOT/.env" "$SETTINGS" <<'PY'
import hashlib, os, sys
skip_fleet = os.environ.get('SNAP_SKIP_FLEET') == '1'
for root in sys.argv[1:]:
    if os.path.isfile(root):
        with open(root, 'rb') as f:
            print(root, hashlib.sha256(f.read()).hexdigest())
        continue
    for base, dirs, files in os.walk(root):
        dirs.sort()
        print(os.path.relpath(base, root), 'directory')
        for name in sorted(files):
            if skip_fleet and '.fleet.json' in name:
                continue
            p = os.path.join(base, name)
            with open(p, 'rb') as f:
                print(os.path.relpath(p, root), hashlib.sha256(f.read()).hexdigest())
PY
}
run_check() {
    rc=0
    out="$(bash "$ROOT/scripts/himmel-update.sh" --check 2>&1)" || rc=$?
}
assert_warning() {
    local kind="$1" install="$2" command="$3"
    local line
    line="$(grep -F "$kind migration needed" <<< "$out" || true)"
    if [ -n "$line" ] && grep -Fq "$install" <<< "$line" && grep -Fq "$command" <<< "$line"; then
        assert_pass "$kind: names install and exact preview command"
    else
        assert_fail "$kind: missing advisory with install and command (output: $out)"
    fi
}

assert_unchanged() {
    local after
    if after="$(snapshot)"; then
        assert_eq "$1" "$2" "$after"
    else
        assert_fail "$1: snapshot failed"
    fi
}

before="$(snapshot)" || exit 1
before_others="$(SNAP_SKIP_FLEET=1 snapshot)" || exit 1
run_check
assert_eq 'check: exits successfully' 0 "$rc"
assert_warning handover "$HANDOVER_DIR" 'migrate-v1-to-v2.sh'
assert_warning clip-lifecycle "$LUNA_VAULT_PATH" 'migrate-clip-lifecycle.mjs'
assert_warning 'handover directory-rename' "$HANDOVER_DIR" 'move-renamed-dirs.sh --slice M'
assert_warning 'handover directory-rename' "$HANDOVER_DIR" 'move-renamed-dirs.sh --slice W'
assert_warning 'renamed-names' "$ROOT/.env" 'migrate-renamed-names.py --dry-run'
assert_warning 'renamed-names' "$SETTINGS" 'migrate-renamed-names.py --dry-run'
assert_warning 'renamed-names' "1 fleet manifests under $HANDOVER_DIR" 'migrate-renamed-names.py --dry-run'
assert_unchanged 'check: fixture trees and files byte-identical' "$before"

migrator="$ROOT/scripts/setup/migrate-renamed-names.py"
preview="$(python3 -I "$migrator" --dry-run "$SETTINGS" 2>&1)"
if grep -Eq '^[+].*clear-review-marker[.]sh' <<< "$preview"; then
    assert_pass 'renamed-names: the preview adds the renamed allow rule for a retired script name'
else
    assert_fail "renamed-names: no renamed allow rule in the preview ($preview)"
fi
settings_copy="$TMP/settings-apply.json"
cp "$SETTINGS" "$settings_copy"
python3 -I "$migrator" --apply "$settings_copy" > /dev/null 2>&1
check_rc=0
python3 -I "$migrator" --check "$settings_copy" > /dev/null 2>&1 || check_rc=$?
if grep -Fq '"Bash(bash scripts/cr/clear-review-marker.sh:*)"' "$settings_copy" && [ "$check_rc" = 0 ]; then
    assert_pass 'renamed-names: --apply adds the renamed allow rule and a second --check finds nothing'
else
    assert_fail "renamed-names: --apply left the allow list unrenamed or still pending (check rc $check_rc)"
fi

manifest_copy="$TMP/apply.fleet.json"
cp "$MANIFEST" "$manifest_copy"
python3 -I "$migrator" --apply "$manifest_copy" > /dev/null 2>&1
check_rc=0
python3 -I "$migrator" --check "$manifest_copy" > /dev/null 2>&1 || check_rc=$?
if [ "$(jq -c '[keys_unsorted, [.workers[].label]]' "$manifest_copy")" = '[["schema","workers","watch"],["N1","N2"]]' ] && [ "$check_rc" = 0 ] \
    && [ -f "$manifest_copy.bak-renamed-names" ] && [ ! -e "$manifest_copy.tmp-renamed-names" ]; then
    assert_pass 'renamed-names: --apply renames the old worker array of a fleet manifest to workers, rows and key order kept'
else
    assert_fail "renamed-names: --apply left the manifest unrenamed or reordered ($(cat "$manifest_copy"), check rc $check_rc)"
fi
printf '{"schema":1,"%s":[{"doc":"/w/old.md"}],"workers":[{"doc":"/w/new.md"}]}\n' "$old_rows_key" > "$manifest_copy"
python3 -I "$migrator" --apply "$manifest_copy" > /dev/null 2>&1
if [ "$(jq -c '[keys_unsorted, [.workers[].doc]]' "$manifest_copy")" = '[["schema","workers"],["/w/new.md"]]' ]; then
    assert_pass 'renamed-names: a manifest already carrying workers keeps them and loses the old array'
else
    assert_fail "renamed-names: a manifest with both arrays migrated wrong ($(cat "$manifest_copy"))"
fi
for missing_workers in null false; do
    printf '{"schema":1,"workers":%s,"%s":[{"doc":"/w/old.md","label":"N1"}]}\n' "$missing_workers" "$old_rows_key" > "$manifest_copy"
    if python3 -I "$migrator" --apply "$manifest_copy" &&
        jq -e --arg old "$old_rows_key" 'has($old) == false and .workers == [{"doc":"/w/old.md","label":"N1"}]' "$manifest_copy" > /dev/null; then
        assert_pass "renamed-names: workers=$missing_workers preserves the legacy rows"
    else
        assert_fail "renamed-names: workers=$missing_workers lost the legacy rows"
    fi
done
printf '{"schema":1,"%s":[{"doc":"/w/old.md"}],"workers":[]}\n' "$old_rows_key" > "$manifest_copy"
if python3 -I "$migrator" --apply "$manifest_copy" && jq -e '.workers == []' "$manifest_copy" > /dev/null; then
    assert_pass 'renamed-names: an explicitly empty workers array stays empty'
else
    assert_fail 'renamed-names: an explicitly empty workers array was repopulated'
fi
printf '{"schema":1,"%s":[]}\n' "$old_rows_key" > "$manifest_copy"
ln -sf "$TMP/elsewhere.lock" "$manifest_copy.lock"
link_out="$(python3 -I "$migrator" --apply "$manifest_copy" 2>&1)"
if jq -e --arg k "$old_rows_key" 'has($k)' "$manifest_copy" > /dev/null && grep -Fq 'its lock is a link; skipped' <<< "$link_out"; then
    assert_pass 'renamed-names: --apply skips a manifest whose lock is a link'
else
    assert_fail "renamed-names: --apply rewrote a manifest through a linked lock ($link_out)"
fi
rm -f "$manifest_copy.lock"
held_out="$(python3 -I -c 'import fcntl, subprocess, sys
with open(sys.argv[1] + ".lock", "a") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    r = subprocess.run([sys.executable, "-I", sys.argv[2], "--apply", sys.argv[1]], capture_output=True, text=True)
print(r.returncode, r.stderr)' "$manifest_copy" "$migrator" 2>&1)"
if jq -e --arg k "$old_rows_key" 'has($k)' "$manifest_copy" > /dev/null && grep -Fq 'its lock is held; skipped' <<< "$held_out"; then
    assert_pass 'renamed-names: --apply skips, with a warning, a manifest whose lock another writer holds'
else
    assert_fail "renamed-names: --apply did not skip a manifest under a held lock ($held_out)"
fi

other_settings="$TMP/settings-other-project.json"
own_root="$(cd "$ROOT" && pwd -P)"
printf '{"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "/some/other/project/console.sh"}]}]}, "permissions": {"allow": ["Bash(/some/other/project/console.sh:*)", "Bash(/some/other/project/scripts/console.sh:*)", "Bash(/backup%s/scripts/console.sh:*)", "Bash(/backup+%s/scripts/console.sh:*)", "Bash(%s/scripts/../../other/scripts/console.sh:*)"]}}\n' "$own_root" "$own_root" "$own_root" > "$other_settings"
other_before="$(cat "$other_settings")"
other_rc=0
python3 -I "$migrator" --apply "$other_settings" > /dev/null 2>&1 || other_rc=$?
if [ "$other_rc" = 0 ] && [ "$(cat "$other_settings")" = "$other_before" ] && [ ! -e "$other_settings.bak-renamed-names" ]; then
    assert_pass 'renamed-names: --apply leaves another project script sharing a retired bare name unchanged'
else
    assert_fail "renamed-names: --apply rewrote another project's script ($(cat "$other_settings"))"
fi
own_settings="$TMP/settings-own-root.json"
# shellcheck disable=SC2016 # the literal $HIMMEL_REPO belongs in the settings file
printf '{"permissions": {"allow": ["Bash(%s/scripts/console.sh:*)", "Bash($HIMMEL_REPO/scripts/console.sh:*)"]}}\n' "$own_root" > "$own_settings"
own_rc=0
python3 -I "$migrator" --apply "$own_settings" > /dev/null 2>&1 || own_rc=$?
# shellcheck disable=SC2016 # matching the literal $HIMMEL_REPO
if [ "$own_rc" = 0 ] && grep -Fq "Bash($own_root/scripts/console.sh:*)" "$own_settings" && grep -Fq "Bash($own_root/scripts/chief.sh:*)" "$own_settings" \
    && grep -Fq 'Bash($HIMMEL_REPO/scripts/console.sh:*)' "$own_settings" && grep -Fq 'Bash($HIMMEL_REPO/scripts/chief.sh:*)' "$own_settings"; then
    assert_pass 'renamed-names: --apply still renames a retired script under this install'"'"'s own scripts/ path'
else
    assert_fail "renamed-names: --apply left this install's own script unrenamed ($(cat "$own_settings"))"
fi

masked_env="$TMP/masked.env"
old_name="$(awk -F'\t' '$2 == "CHIEF_CONTEXT" && $3 == "env" { print $1; exit }' "$ROOT/scripts/lib/rename-aliases.tsv")"
printf '%s\n' 'himmel_github_token_vm=PLACEHOLDER-CONTEXT-ONE' "export $old_name=PLACEHOLDER-CHANGED" 'PLACEHOLDER-BARE-LINE' \
    'himmel_github_token_vm2: PLACEHOLDER-COLON' >"$masked_env"
masked_rc=0
preview="$(python3 -I "$migrator" --dry-run "$masked_env" 2>&1)" || masked_rc=$?
assert_eq 'renamed-names: env preview succeeds' 0 "$masked_rc"
if [ -n "$old_name" ] && grep -Fxq -- "-export $old_name=<masked>" <<< "$preview" && grep -Fxq '+export CHIEF_CONTEXT=<masked>' <<< "$preview"; then
    assert_pass 'renamed-names: env preview shows both names, values masked'
else
    assert_fail 'renamed-names: env preview does not show the masked rename'
fi
leaked="$(grep -oE 'PLACEHOLDER-(CONTEXT-ONE|CHANGED|BARE-LINE|COLON)' <<< "$preview" | sort -u | tr '\n' ' ')"
assert_eq 'renamed-names: env preview prints no value' '' "$leaked"
masked_settings="$TMP/masked-settings.json"
jq -c '. + {env: {himmel_github_token_vm: "PLACEHOLDER-SETTINGS"}}' "$SETTINGS" >"$masked_settings"
preview="$(python3 -I "$migrator" --dry-run "$masked_settings" 2>&1)" || preview="preview failed"
if grep -Eq '^[+].*guard-chief-foreground' <<< "$preview"; then
    assert_pass 'renamed-names: settings preview shows the renamed hook'
else
    assert_fail 'renamed-names: settings preview does not show the renamed hook'
fi
leaked="$(grep -oF 'PLACEHOLDER-SETTINGS' <<< "$preview" | sort -u)"
assert_eq 'renamed-names: settings preview prints no env value' '' "$leaked"
apply_rc=0
python3 -I "$migrator" --apply "$masked_env" >/dev/null 2>&1 || apply_rc=$?
if [ "$apply_rc" = 0 ] && grep -Fxq 'export CHIEF_CONTEXT=PLACEHOLDER-CHANGED' "$masked_env" \
    && grep -Fxq 'himmel_github_token_vm=PLACEHOLDER-CONTEXT-ONE' "$masked_env"; then
    assert_pass 'renamed-names: --apply keeps every value unmasked in the file'
else
    assert_fail "renamed-names: --apply lost a value (rc $apply_rc)"
fi

if [ "$fail" -eq 0 ]; then
    while IFS= read -r line; do
        command="${line#*preview: }"
        rc=0
        preview="$(bash -c "$command" 2>&1)" || rc=$?
        assert_eq 'printed preview command: rc 0' 0 "$rc"
        if grep -Eq 'rename:|PLAN |^total: |^[+].*(CHIEF_CONTEXT|guard-chief-foreground|"workers")' <<< "$preview"; then
            assert_pass 'printed preview command: finds legacy data'
        else
            assert_fail "printed preview command: no plan ($preview)"
        fi
    done < <(grep -E '(handover|handover directory-rename|clip-lifecycle|renamed-names) migration needed' <<< "$out")
    assert_unchanged 'printed previews: fixture trees byte-identical' "$before"
fi

LINKED="$HANDOVER_DIR/tester/linked.fleet.json"
printf '{"schema":1,"%s":[{"doc":"/w/c.md","label":"N3"}]}\n' "$old_rows_key" > "$LINKED"
: > "$TMP/linked-target.lock"
ln -s "$TMP/linked-target.lock" "$LINKED.lock"
rc=0
out="$(bash "$ROOT/scripts/himmel-update.sh" 2>&1)" || rc=$?
assert_eq 'apply: updater succeeds' 0 "$rc"
assert_warning handover "$HANDOVER_DIR" 'migrate-v1-to-v2.sh'
assert_warning clip-lifecycle "$LUNA_VAULT_PATH" 'migrate-clip-lifecycle.mjs'
assert_warning 'handover directory-rename' "$HANDOVER_DIR" 'move-renamed-dirs.sh --slice M'
assert_warning 'handover directory-rename' "$HANDOVER_DIR" 'move-renamed-dirs.sh --slice W'
assert_warning 'renamed-names' "$SETTINGS" 'migrate-renamed-names.py --dry-run'
SNAP_SKIP_FLEET=1 assert_unchanged 'apply: every fixture but the fleet manifests is byte-identical' "$before_others"
backups="$(sed -n "s|^renamed-names: migrated 1 fleet manifests under $HANDOVER_DIR; the originals are in ||p" <<< "$out")"
case "$backups" in "$HOME/.himmel/state/renamed-names-backups/"?*) ;; *) backups="" ;; esac
if [ -n "$backups" ] && [ "$(jq -c '[keys_unsorted, [.workers[].label]]' "$MANIFEST")" = '[["schema","workers","watch"],["N1","N2"]]' ] \
    && jq -e --arg k "$old_rows_key" 'has($k)' "$backups/tester/old-chief.fleet.json" > /dev/null; then
    assert_pass 'apply: the update migrates an old fleet manifest itself, rows and key order kept, the original kept in the state folder it names'
else
    assert_fail "apply: the update did not migrate the fleet manifest or back it up in the state folder ($(cat "$MANIFEST"); output: $out)"
fi
left="$(find "$HANDOVER_DIR" -name '*renamed-names*' | head -n 3)"
assert_eq 'apply: the migration leaves no backup or temp file under the handover root' '' "$left"
if grep -Fq "warn: migrate-renamed-names: $LINKED: its lock is a link; skipped" <<< "$out" && jq -e --arg k "$old_rows_key" 'has($k)' "$LINKED" > /dev/null; then
    assert_pass 'apply: a manifest whose lock is a link is skipped with a warning and the update goes on'
else
    assert_fail "apply: the linked-lock manifest was not skipped with a warning (output: $out)"
fi
rm -f "$LINKED" "$LINKED.lock"
migrated="$(cat "$MANIFEST")"
rc=0
out="$(bash "$ROOT/scripts/himmel-update.sh" 2>&1)" || rc=$?
assert_eq 'apply again: updater succeeds' 0 "$rc"
if ! grep -Fq 'fleet manifest' <<< "$out" && [ "$(cat "$MANIFEST")" = "$migrated" ]; then
    assert_pass 'apply again: a migrated fleet manifest is left alone and the update says nothing about it'
else
    assert_fail "apply again: the second update touched or named the fleet manifest (output: $out)"
fi
printf '%s\n' "$out" | grep -E '(handover|clip-lifecycle) migration needed' || true

mv "$HANDOVER_DIR/tester/standalones/#7-legacy" "$HANDOVER_DIR/tester/standalones/TEST-7-legacy"
mkdir -p "$LUNA_VAULT_PATH/Clippings/_evidence"
printf '%s\n' 'run scripts/handover/chief-kit/go.sh' > "$HANDOVER_DIR/tester/moved-dir.md"
printf '%s\n' 'open it with bash scripts/lanes/worker-pr-open.sh t b' > "$HANDOVER_DIR/tester/moved-path.md"
printf '%s\n' 'CHIEF_CONTEXT=1m' > "$ROOT/.env"
printf '%s\n' '{"schema":1,"workers":[{"doc":"/w/a.md","label":"N1"}]}' > "$MANIFEST"
printf '%s\n' '{"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "command": "bash scripts/hooks/guard-chief-foreground.sh"}]}]}}' > "$SETTINGS"
mv "$LUNA_VAULT_PATH/Clippings/legacy.md" "$LUNA_VAULT_PATH/Clippings/_evidence/legacy.md"
mkdir -p "$LUNA_VAULT_PATH/Clippings/month/deep"
printf '%s\n' '---' 'processed: true' 'ig_media_pending: true' '---' > "$LUNA_VAULT_PATH/Clippings/pending.md"
printf '%s\n' '---' 'processed: true' '---' > "$LUNA_VAULT_PATH/Clippings/_deferred.md"
printf '%s\n' 'body only: processed: true' > "$LUNA_VAULT_PATH/Clippings/body.md"
printf '%s\n' '---' 'processed: true' '---' > "$LUNA_VAULT_PATH/Clippings/month/deep/nested.md"
run_check
assert_eq 'already migrated: updater succeeds' 0 "$rc"
if grep -q 'migration needed' <<< "$out"; then assert_fail 'already migrated: silent'; else assert_pass 'already migrated: silent'; fi

HANDOVER_DIR="$TMP/missing-state" LUNA_VAULT_PATH="$TMP/missing-vault" run_check
assert_eq 'unresolvable inputs: updater succeeds' 0 "$rc"
if grep -q 'migration needed' <<< "$out"; then assert_fail 'unresolvable inputs: silent'; else assert_pass 'unresolvable inputs: silent'; fi

rc=0
out="$(unset HANDOVER_DIR LUNA_VAULT_PATH; bash "$ROOT/scripts/himmel-update.sh" --check 2>&1)" || rc=$?
assert_eq 'unset inputs: updater succeeds' 0 "$rc"
if grep -q 'migration needed' <<< "$out"; then assert_fail 'unset inputs: silent'; else assert_pass 'unset inputs: silent'; fi

printf '%s=glued_name=PLACEHOLDER-GLUED-%s\n' HANDOVER_DIR ONE LUNA_VAULT_PATH TWO HIMMEL_UPDATE_AUTOSTASH THREE > "$HIMMELCTL_CACHE_DIR/.env"
rc=0
out="$(unset HANDOVER_DIR LUNA_VAULT_PATH HIMMEL_UPDATE_AUTOSTASH; bash "$ROOT/scripts/himmel-update.sh" --check 2>&1)" || rc=$?
rm -f "$HIMMELCTL_CACHE_DIR/.env"
assert_eq 'glued env lines: updater succeeds' 0 "$rc"
if grep -Fq 'LUNA_VAULT_PATH is set but is not a directory' <<< "$out"; then
    assert_pass 'glued env lines: the vault row names the key'
else
    assert_fail 'glued env lines: no vault row naming the key'
fi
leaked="$(grep -oE 'PLACEHOLDER-GLUED-(ONE|TWO|THREE)' <<< "$out" | sort -u | tr '\n' ' ')"
assert_eq 'glued env lines: --check prints no value' '' "$leaked"

printf '#!/usr/bin/env bash\nexit 2\n' > "$ROOT/marketplace/plugins/handover/scripts/migrate-v1-to-v2.sh"
printf 'process.exit(2);\n' > "$ROOT/marketplace/plugins/obsidian-triage/tools/migrate-clip-lifecycle.mjs"
run_check
assert_eq 'probe errors: updater succeeds' 0 "$rc"
if grep -q 'migration needed' <<< "$out"; then assert_fail 'probe errors: silent'; else assert_pass 'probe errors: silent'; fi

printf 'console.log("PLAN partial"); process.exit(2);\n' > "$ROOT/marketplace/plugins/obsidian-triage/tools/migrate-clip-lifecycle.mjs"
run_check
assert_eq 'partial probe errors: updater succeeds' 0 "$rc"
if grep -q 'migration needed' <<< "$out"; then assert_fail 'partial probe errors: silent'; else assert_pass 'partial probe errors: silent'; fi

printf '#!/usr/bin/env bash\nexec sleep 30\n' > "$ROOT/marketplace/plugins/handover/scripts/migrate-v1-to-v2.sh"
printf 'setInterval(() => {}, 1000);\n' > "$ROOT/marketplace/plugins/obsidian-triage/tools/migrate-clip-lifecycle.mjs"
start=$SECONDS
run_check
elapsed=$((SECONDS - start))
assert_eq 'hung probes: updater succeeds' 0 "$rc"
if [ "$elapsed" -lt 12 ]; then assert_pass 'hung probes: bounded'; else assert_fail "hung probes: took ${elapsed}s"; fi
if grep -q 'migration needed' <<< "$out"; then assert_fail 'hung probes: silent'; else assert_pass 'hung probes: silent'; fi

printf '_TIMEOUT_BIN=""\n' > "$ROOT/scripts/lib/timeout-bin.sh"
start=$SECONDS
run_check
assert_eq 'timer unavailable: updater succeeds' 0 "$rc"
if [ "$((SECONDS - start))" -lt 3 ]; then assert_pass 'timer unavailable: skips probes'; else assert_fail 'timer unavailable: unbounded fallback'; fi

mkdir -p "$ROOT/scripts/eval/worker-digest" "$ROOT/scripts/lib"
cp "$SOURCE_ROOT/scripts/eval/worker-digest/failure-review-cadence.sh" "$ROOT/scripts/eval/worker-digest/"
cp "$SOURCE_ROOT/scripts/lib/resolve-user-home.sh" "$ROOT/scripts/lib/"
cp "$SOURCE_ROOT/scripts/lib/crontab-locked-rmw.sh" "$SOURCE_ROOT/scripts/lib/prim.sh" "$ROOT/scripts/lib/"
export FAKECRON_FILE="$TMP/fakecron.txt" FAILREV_CRONTAB="$TMP/fakecron" FAILREV_RUNNER_DIR="$TMP/frrunner"
# shellcheck disable=SC2016 # the stub's own $1 and $FAKECRON_FILE stay literal
printf '%s\n' '#!/bin/sh' 'case "$1" in' '    -l) if [ -f "$FAKECRON_FILE" ]; then cat "$FAKECRON_FILE"; else echo "no crontab for t" >&2; exit 1; fi ;;' '    -) cat > "$FAKECRON_FILE" ;;' '    *) exit 2 ;;' 'esac' > "$FAILREV_CRONTAB"
chmod +x "$FAILREV_CRONTAB"
RUNNER="$FAILREV_RUNNER_DIR/failure-review-cadence.sh"
CADENCE="$ROOT/scripts/eval/worker-digest/failure-review-cadence.sh"
arm_old_layout() {
    if ! JIRA_PROJECT_KEY=TESTPROJ bash "$CADENCE" arm --force --time "$1" --vault "${ARM_VAULT:-$LUNA_VAULT_PATH}" ${2:+"$2"} > /dev/null 2>&1; then
        assert_fail "arm_old_layout $1: the arm failed"
        return 0
    fi
    sed -i.bak 's#/scripts/eval/worker-digest/#/scripts/eval/leg-digest/#' "$RUNNER" && rm -f "$RUNNER.bak"
    if ! grep -Fq '/scripts/eval/leg-digest/' "$RUNNER"; then
        assert_fail "arm_old_layout $1: the runner is not on the retired path"
    fi
}
arm_old_layout 07:40 --live
runner_before="$(cat "$RUNNER")"; cron_before="$(cat "$FAKECRON_FILE")"
run_check
assert_eq 'cron runner: check exits successfully' 0 "$rc"
line="$(grep -F 'cron runner migration needed' <<< "$out" || true)"
if [ -n "$line" ] && grep -Fq '07:40' <<< "$line" && grep -Fq 'live' <<< "$line"; then
    assert_pass 'cron runner: check names the time and mode'
else
    assert_fail "cron runner: check advisory missing or wrong (output: $out)"
fi
if grep -Fq 'TESTPROJ' <<< "$out"; then assert_fail 'cron runner: check printed the project key'; else assert_pass 'cron runner: check prints no project key'; fi
assert_eq 'cron runner: check leaves the runner unchanged' "$runner_before" "$(cat "$RUNNER")"
assert_eq 'cron runner: check leaves the crontab unchanged' "$cron_before" "$(cat "$FAKECRON_FILE")"

rc=0
out="$(bash "$ROOT/scripts/himmel-update.sh" 2>&1)" || rc=$?
assert_eq 'cron runner: apply succeeds' 0 "$rc"
if grep -Fq 'TESTPROJ' <<< "$out"; then assert_fail 'cron runner: apply printed the project key'; else assert_pass 'cron runner: apply prints no project key'; fi
if grep -Fq "$ROOT/scripts/eval/worker-digest/failure-review-cadence.sh run --vault" "$RUNNER" && ! grep -Fq 'leg-digest' "$RUNNER"; then
    assert_pass 'cron runner: apply points the runner at worker-digest'
else
    assert_fail "cron runner: runner still on the old path ($(grep -F 'run --vault' "$RUNNER"))"
fi
if grep -Fq ' --live' "$RUNNER" && grep -Fq 'JIRA_PROJECT_KEY=TESTPROJ' "$RUNNER"; then
    assert_pass 'cron runner: apply keeps live mode and its project key'
else
    assert_fail 'cron runner: apply dropped live mode or the key'
fi
if grep -Eq '^40 07 \* \* \* .* # HIMMEL-FailureReview$' "$FAKECRON_FILE"; then
    assert_pass 'cron runner: apply keeps the cron time 07:40'
else
    assert_fail "cron runner: cron time changed ($(cat "$FAKECRON_FILE"))"
fi
run_check
if grep -Fq 'cron runner migration needed' <<< "$out"; then assert_fail 'cron runner: re-armed runner is silent'; else assert_pass 'cron runner: re-armed runner is silent'; fi

arm_old_layout 03:20
rc=0
out="$(bash "$ROOT/scripts/himmel-update.sh" 2>&1)" || rc=$?
assert_eq 'cron runner: dry-run apply succeeds' 0 "$rc"
if grep -Fq 'worker-digest/failure-review-cadence.sh run --vault' "$RUNNER" && ! grep -Fq -- '--live' "$RUNNER" && ! grep -Fq 'JIRA_PROJECT_KEY' "$RUNNER" \
    && grep -Eq '^20 03 \* \* \* .* # HIMMEL-FailureReview$' "$FAKECRON_FILE"; then
    assert_pass 'cron runner: a dry-run runner stays dry-run at 03:20'
else
    assert_fail "cron runner: dry-run runner changed mode or time ($(cat "$RUNNER"))"
fi

cron_case() {
    local label="$1" rb cb
    rb="$(cat "$RUNNER")"; cb="$(cat "$FAKECRON_FILE")"
    run_check
    assert_eq "cron runner: $label: check succeeds" 0 "$rc"
    if grep -Fq 'cron runner migration needed' <<< "$out"; then assert_fail "cron runner: $label: check advised a re-arm"; else assert_pass "cron runner: $label: check is silent"; fi
    rc=0
    out="$(bash "$ROOT/scripts/himmel-update.sh" 2>&1)" || rc=$?
    assert_eq "cron runner: $label: apply succeeds" 0 "$rc"
    assert_eq "cron runner: $label: runner untouched" "$rb" "$(cat "$RUNNER")"
    assert_eq "cron runner: $label: crontab untouched" "$cb" "$(cat "$FAKECRON_FILE")"
}
cron_failed_case() {
    local label="$1" rb cb
    rb="$(cat "$RUNNER")"; cb="$(cat "$FAKECRON_FILE")"
    rc=0
    out="$(bash "$ROOT/scripts/himmel-update.sh" 2>&1)" || rc=$?
    if grep -Eq 'cron_runner +failed' <<< "$out"; then assert_pass "cron runner: $label: status reads failed"; else assert_fail "cron runner: $label: no failed status (output: $out)"; fi
    assert_eq "cron runner: $label: runner untouched" "$rb" "$(cat "$RUNNER")"
    assert_eq "cron runner: $label: crontab untouched" "$cb" "$(cat "$FAKECRON_FILE")"
}
arm_old_layout 07:40 --live
sed -i.bak 's/^\(40 07\) \* \* \*/\1 * * 1/' "$FAKECRON_FILE" && rm -f "$FAKECRON_FILE.bak"
cron_case 'a weekly row'
arm_old_layout 07:40 --live
: > "$FAKECRON_FILE"
cron_case 'no cron row for the runner'
arm_old_layout 07:40
sed -i.bak 's#/scripts/eval/leg-digest/#/scripts/eval/other-dir/#' "$RUNNER" && rm -f "$RUNNER.bak"
cron_case 'a dead path with no alias'
arm_old_layout 07:40
sed -i.bak 's/^/# /' "$FAKECRON_FILE" && rm -f "$FAKECRON_FILE.bak"
cron_case 'a commented-out row'
arm_old_layout 07:40 --live
sed -i.bak 's/# HIMMEL-FailureReview$/# HIMMEL-FailureReviewOther/' "$FAKECRON_FILE" && rm -f "$FAKECRON_FILE.bak"
cron_case 'a row whose tag only starts with the failure-review tag'
arm_old_layout 07:40 --live
sed -i.bak '/^JIRA_PROJECT_KEY=/d' "$RUNNER" && rm -f "$RUNNER.bak"
cron_failed_case 'a live runner with no readable project key'
mkdir -p "$TMP/gone-vault"
ARM_VAULT="$TMP/gone-vault" arm_old_layout 03:20
rmdir "$TMP/gone-vault"
cron_failed_case 'an arm that fails (vault gone)'

cat > "$ROOT/scripts/setup/migrate-env.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$ENV_STUB_LOG"
case "$ENV_STUB_MODE" in
    owed)
        echo "scrub only: 2 backup file(s) hold secret lines whose value matches the keyring item; the scrub drops only those."
        case "$*" in
            *--dry-run*) echo "dry run: nothing written."
                echo "migrate-env: WARN config backup X keeps a line for STUB_NAME: the scrub skips that backup." ;;
            *) exit 3 ;;
        esac ;;
    none)
        echo "env migration for fixture/.env (key names only):"
        echo "  OTHER_APP  unowned  stays"
        echo "nothing to move: every key stays in .env." ;;
    quote)
        echo "  OTHER_APP  unowned  stays"
        echo "migrate-env: WARN the quote opened at line 3 of fixture/.env never closes"
        echo "nothing to move: every key stays in .env." ;;
    quoteowed)
        echo "  OTHER_APP  unowned  stays"
        echo "migrate-env: WARN the quote opened at line 3 of fixture/.env never closes"
        echo "scrub only: 1 backup file(s) hold secret lines whose value matches the keyring item; the scrub drops only those."
        echo "dry run: nothing written." ;;
    move)
        echo "env migration for fixture/.env (key names only):"
        echo "  STUB_OWNED_KEY  behaviour  → himmel.conf"
        case "$*" in
            *--dry-run*) echo "dry run: nothing written." ;;
            *) echo "migrate-env: nothing written; rerun with -y"; exit 3 ;;
        esac ;;
esac
STUB
export ENV_STUB_LOG="$TMP/env-stub.log"
env_case() {
    export ENV_STUB_MODE="$1"; shift
    : > "$ENV_STUB_LOG"
    rc=0
    out="$(bash "$ROOT/scripts/himmel-update.sh" "$@" 2>&1)" || rc=$?
}
has_out() { if grep -Eq -- "$2" <<< "$out"; then assert_pass "$1"; else assert_fail "$1 — expected '$2' (output: $out)"; fi; }
lacks_out() { if grep -Eq -- "$2" <<< "$out"; then assert_fail "$1 — must not print '$2' (output: $out)"; else assert_pass "$1"; fi; }

env_case owed --check
has_out 'env: an owed cleanup alone reads up-to-date' 'env_migration +up-to-date'
has_out 'env: the owed cleanup is one line naming the command' 'backup cleanup owed: 2 file\(s\).*bash .*/scripts/setup/migrate-env\.sh -y'
if grep -Fq -- "bash $(printf '%q' "$ROOT/scripts/setup/migrate-env.sh") -y" <<< "$out"; then assert_pass 'env: the command names this checkout in full'; else assert_fail "env: the command names this checkout in full (output: $out)"; fi
lacks_out 'env: no warnings or plan for an owed cleanup' 'WARN config backup|scrub only|dry run'
env_case owed --check -v
has_out 'env: -v prints the full plan' 'WARN config backup X'
env_case owed
has_out 'env: apply with an owed cleanup reads up-to-date' 'env_migration +up-to-date'
assert_eq 'env: the update never runs the scrub' "--dry-run --env $ROOT/.env" "$(cat "$ENV_STUB_LOG")"
env_case none --check
has_out 'env: nothing to move reads up-to-date' 'env_migration +up-to-date'
lacks_out 'env: nothing to move prints no plan' 'OTHER_APP'
env_case quote --check
has_out 'env: an unclosed quote is still warned when nothing moves' 'WARN the quote opened at line 3'
has_out 'env: an unclosed quote alone reads up-to-date' 'env_migration +up-to-date'
lacks_out 'env: the warning comes without the plan' 'OTHER_APP'
env_case quoteowed --check
has_out 'env: an unclosed quote is warned beside an owed cleanup' 'WARN the quote opened at line 3'
has_out 'env: the owed cleanup still shows beside the warning' 'backup cleanup owed: 1 file\(s\)'
lacks_out 'env: warning and cleanup come without the plan' 'OTHER_APP'
env_case move --check
has_out 'env: an owned key to move reads pending' 'env_migration +pending'
has_out 'env: an owned key to move prints the plan' 'STUB_OWNED_KEY'

HSTAND="$TMP/hermes stand-in"
HBARE="$TMP/hbare/NousResearch/hermes-agent.git"
HSRC="$HSTAND/hermes-agent"
HLOG="$TMP/hermes-program.log"
ENVLOG="$TMP/env-migrator.log"
mkdir -p "$HBARE" "$HSTAND" "$TMP/stubs"
git init -q --bare "$HBARE"
git clone -q "$HBARE" "$TMP/hseed" 2>/dev/null
git -C "$TMP/hseed" config user.email "test@test.test"
git -C "$TMP/hseed" config user.name "Test"
hseed_commit() {
    printf '%s\n' "$1" > "$TMP/hseed/f.txt"
    git -C "$TMP/hseed" add f.txt
    git -C "$TMP/hseed" commit -q -m "$1"
    git -C "$TMP/hseed" push -q origin HEAD:main
}
hseed_commit v1
git -C "$HBARE" symbolic-ref HEAD refs/heads/main
git clone -q "$HBARE" "$HSRC"
git -C "$HSRC" config user.email "test@test.test"
git -C "$HSRC" config user.name "Test"
mkdir -p "$HSRC/.hermes/bin"
printf '#!/bin/sh\necho "$*" >> "%s"\nexit 1\n' "$HLOG" > "$HSRC/.hermes/bin/hermes"
printf '#!/bin/sh\nexit 0\n' > "$TMP/stubs/systemctl"
chmod +x "$HSRC/.hermes/bin/hermes" "$TMP/stubs/systemctl"
hseed_commit v2
printf '#!/usr/bin/env bash\necho "$*" >> "%s"\necho "nothing to move"\n' "$ENVLOG" > "$ROOT/scripts/setup/migrate-env.sh"

hermes_tree() { find "$HSTAND" -type f -exec cksum {} + | sort; }
run_update() {
    rm -f "$ENVLOG" "$HLOG"
    rc=0
    out="$(PATH="$TMP/stubs:$PATH" HERMES_HOME="$HSTAND" bash "$ROOT/scripts/himmel-update.sh" -v "$@" 2>&1)" || rc=$?
}
assert_left_out() {
    if grep -Eq "^ +$1 +left out +asked for with --skip" <<< "$out"; then
        assert_pass "skip: the table shows $1 as left out"
    else
        assert_fail "skip: no left out row for $1 (output: $out)"
    fi
}
assert_not_started() {
    if [ ! -e "$2" ]; then assert_pass "$1"; else assert_fail "$1: started, $2 exists"; fi
}
hbefore="$(hermes_tree)"
if [ -n "$hbefore" ]; then assert_pass 'skip: the stand-in hermes tree was read'; else assert_fail 'skip: the stand-in hermes tree read is empty'; fi

run_update --skip hermes,nosuch
assert_eq 'skip: an unknown name is a usage error' 2 "$rc"
assert_contains 'skip: an unknown name lists the known names' "unknown item 'nosuch'.*env_migration" "$out"
assert_eq 'skip: an unknown name leaves hermes unchanged' "$hbefore" "$(hermes_tree)"
assert_not_started 'skip: an unknown name starts no env migration' "$ENVLOG"

run_update --only hermes --skip hermes
assert_eq 'skip: refused together with --only' 2 "$rc"
assert_eq 'skip: refused with --only, hermes unchanged' "$hbefore" "$(hermes_tree)"

run_update --check --skip env_migration
assert_eq 'skip: preview succeeds' 0 "$rc"
assert_not_started 'skip: the preview starts no env migration' "$ENVLOG"
assert_left_out env_migration
if grep -Fq '==> .env migration' <<< "$out"; then assert_fail 'skip: the preview still shows the env migration'; else assert_pass 'skip: the preview does not show the env migration'; fi

run_update --check --skip plugins,plugin-refresh
assert_contains 'skip: the plugins row says plugins are still installed and updated' 'plugins  *left out  *report left out with --skip; plugins are still installed and updated' "$out"
assert_contains 'skip: the plugin-refresh row says installed plugins are still updated' 'plugin-refresh  *left out  *refresh left out with --skip; installed plugins are still updated' "$out"

run_update --skip hermes,env_migration
assert_eq 'skip: full update succeeds' 0 "$rc"
assert_contains 'skip: the marketplace step is attempted' 'claude plugin marketplace update himmel' "$out"
assert_eq 'skip: hermes is byte-identical' "$hbefore" "$(hermes_tree)"
assert_not_started 'skip: no hermes program is started' "$HLOG"
assert_not_started 'skip: the full update starts no env migration' "$ENVLOG"
assert_left_out hermes
assert_left_out env_migration
if grep -Fq 'was pulled + reinstalled' <<< "$out"; then assert_fail 'skip: the end text still says hermes was pulled'; else assert_pass 'skip: the end text does not say hermes was pulled'; fi

printf '#!/bin/sh\necho "0.0.1 (Claude Code)"\n' > "$TMP/old-claude"
chmod +x "$TMP/old-claude"
HIMMEL_UPDATE_CLAUDE_BIN="$TMP/old-claude" run_update --skip pull
assert_eq 'skip pull below the floor: the update ends with an error' 1 "$rc"
assert_contains 'skip pull below the floor: the version is named' 'nothing was pulled. Claude Code 0.0.1 is too old' "$out"
assert_contains 'skip pull below the floor: the pull row says failed' 'pull  *failed' "$out"
if grep -Fq 'claude plugin marketplace update himmel' <<< "$out"; then assert_fail 'skip pull below the floor: the marketplace step was attempted'; else assert_pass 'skip pull below the floor: the marketplace step is not attempted'; fi

hhead="$(git -C "$HSRC" rev-parse HEAD)"
run_update
assert_eq 'no skip: update succeeds' 0 "$rc"
assert_eq 'no skip: the same stand-in hermes is updated' "$(git -C "$TMP/hseed" rev-parse HEAD)" "$(git -C "$HSRC" rev-parse HEAD)"
if [ "$hhead" != "$(git -C "$HSRC" rev-parse HEAD)" ] && [ -s "$ENVLOG" ]; then
    assert_pass 'no skip: hermes moved and the env migration ran'
else
    assert_fail "no skip: hermes did not move or the env migration did not run (output: $out)"
fi

git -C "$HSRC" commit -q --allow-empty -m 'local unpushed'
hseed_commit v3
run_update
assert_eq 'failed hermes: the update ends with an error' 1 "$rc"
assert_contains 'failed hermes: the error names hermes' 'update: the hermes step failed' "$out"
if grep -Eq '^ +luna_template +not-attempted' <<< "$out" || ! grep -Eq '^ +luna_template ' <<< "$out"; then
    assert_fail "failed hermes: the luna template step did not run (output: $out)"
else
    assert_pass 'failed hermes: the luna template step still runs'
fi
if [ -s "$ENVLOG" ]; then assert_pass 'failed hermes: the env migration still runs'; else assert_fail 'failed hermes: the env migration did not run'; fi

CTL="$TMP/stubs/himmelctl"
REPAIRED="$TMP/drift-repaired"
cat > "$CTL" <<EOF
#!/usr/bin/env bash
export STAND_CALL="\$1"
. "$ROOT/scripts/lib/resolve-hermes-py.sh"
resolve_hermes_py >/dev/null 2>&1 || true
case "\$1" in
    status)
        if [ -e "$REPAIRED" ]; then echo '{"items":[{"id":"hermes-lanes","severity":"red","desired":true,"actual":"absent","detail":"y"}]}'; else
            echo '{"items":[{"id":"pre-commit-hooks","severity":"red","desired":true,"actual":"absent","detail":"x"},{"id":"hermes-lanes","severity":"red","desired":true,"actual":"absent","detail":"y"}]}'
        fi ;;
    ensure) : > "$REPAIRED" ;;
esac
EOF
cat > "$HSRC/.hermes/bin/hermes" <<EOF
#!/bin/sh
echo "\$STAND_CALL \$*" >> "$HLOG"
exit 1
EOF
chmod +x "$CTL"
export HIMMEL_DRIFT_CTL="$CTL"

rm -f "$REPAIRED"
run_update --skip hermes
assert_eq 'skip drift: full update succeeds' 0 "$rc"
assert_not_started 'skip drift: neither the drift read nor the repair starts hermes' "$HLOG"
assert_contains 'skip drift: the item is repaired' 'converged pre-commit-hooks' "$out"
assert_contains 'skip drift: the drift step says hermes is left out' 'hermes is left out of this drift read because of --skip hermes' "$out"
if grep -Fq 'hermes-lanes' <<< "$out"; then assert_fail 'skip drift: a hermes row is still listed'; else assert_pass 'skip drift: no hermes row'; fi

rm -f "$REPAIRED"
run_update --skip hermes,drift-check
assert_eq 'skip drift-check: full update succeeds' 0 "$rc"
assert_contains 'skip drift-check: the drift repair still runs' 'converged pre-commit-hooks' "$out"
assert_contains 'skip drift-check: the row says the repair ran' 'drift-check  *left out  *read-only pass of --check left out with --skip; the drift repair still ran' "$out"

printf '#!/bin/sh\nexit 1\n' > "$TMP/stubs/ctl-unreadable"
chmod +x "$TMP/stubs/ctl-unreadable"
HIMMEL_DRIFT_CTL="$TMP/stubs/ctl-unreadable" run_update --skip drift-check
assert_contains 'skip drift-check, status unreadable: the drift step skips itself' 'himmelctl status --json unavailable' "$out"
assert_contains 'skip drift-check, status unreadable: the row does not say the repair ran' 'drift-check  *left out  *asked for with --skip' "$out"

mkdir -p "$TMP/no-node"
(
    IFS=:
    for d in $PATH; do ln -s "$d"/* "$TMP/no-node/" 2>/dev/null; done
)
rm -f "$TMP/no-node/node"
PATH="$TMP/no-node" run_update --skip drift-check
assert_contains 'skip drift-check, no node: the drift step skips itself' 'skip: node not on PATH' "$out"
assert_contains 'skip drift-check, no node: the row does not say the repair ran' 'drift-check  *left out  *asked for with --skip' "$out"

rm -f "$REPAIRED"
run_update --check --skip hermes
assert_eq 'skip drift: preview succeeds' 0 "$rc"
assert_not_started 'skip drift: the preview starts no hermes program' "$HLOG"

run_update --check
assert_contains 'no skip: the preview shows the env migration' '==> .env migration' "$out"
assert_contains 'no skip drift: the preview read starts hermes' '^status ' "$(cat "$HLOG" 2>/dev/null)"
run_update --only drift
assert_contains 'no skip drift: the repair starts hermes' '^ensure ' "$(cat "$HLOG" 2>/dev/null)"

cp "$SOURCE_ROOT/scripts/lib/gap-audit.sh" "$ROOT/scripts/lib/"
DOCTOR="$TMP/stubs/doctor"
cat > "$DOCTOR" <<EOF
#!/usr/bin/env bash
export STAND_CALL=doctor
. "$ROOT/scripts/lib/resolve-hermes-py.sh"
resolve_hermes_py >/dev/null 2>&1 || true
EOF
chmod +x "$DOCTOR"
export GAP_AUDIT_DOCTOR_CMD="$DOCTOR"

run_update --skip hermes
assert_contains 'skip gap audit: the audit runs' '==> gap audit' "$out"
assert_not_started 'skip gap audit: the doctor run starts no hermes program' "$HLOG"

run_update
assert_contains 'no skip gap audit: the doctor run starts hermes' '^doctor ' "$(cat "$HLOG" 2>/dev/null)"
unset GAP_AUDIT_DOCTOR_CMD HIMMEL_DRIFT_CTL

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
