#!/usr/bin/env bash
# shellcheck disable=SC2015
# Hermetic tests for resume.sh — no git repo needed (uses --repo-root override).
set -uo pipefail
KP=ACME

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

HERE="$(cd "$(dirname "$0")" && pwd)"; R="$HERE/resume.sh"
tmp="$(mktemp -d)" || exit 1; tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
fails=0
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
has(){ grepq "$2" "$3" && echo "ok - $1" || { echo "FAIL - $1: missing [$3]"; fails=$((fails+1)); }; }
hasnt(){ grepq "$2" "$3" && { echo "FAIL - $1: unexpected [$3]"; fails=$((fails+1)); } || echo "ok - $1"; }

root="$tmp/handovers"; base="$root/yotamleo/himmel"
mkdir -p "$base/standalones/ACME-389-vault-upgrade" \
         "$base/standalones/#77-bare-item" \
         "$base/epics/ACME-414-cr-epic" \
         "$base/epics/ACME-500-live-epic"

printf '**Status:** pending\n' > "$base/standalones/ACME-389-vault-upgrade/brief.md"
cat > "$base/standalones/ACME-389-vault-upgrade/next-session-1.md" <<'MD'
## Cold-Start Prompt

RESUME-389-V1 old body.

## Overnight Mode Trigger
ignore me
MD
cat > "$base/standalones/ACME-389-vault-upgrade/next-session-2.md" <<'MD'
# Next Session
## Cold-Start Prompt

RESUME-389-V2 line one.
RESUME-389-V2 line two.

## Overnight Mode Trigger
ignore me too
MD

printf '**Status:** in-progress\nBRIEF-77-MARKER body.\n' > "$base/standalones/#77-bare-item/brief.md"

printf '**Status:** done\n' > "$base/epics/ACME-414-cr-epic/master-plan.md"
printf '**Status:** in-progress\n' > "$base/epics/ACME-500-live-epic/master-plan.md"

mkdir -p "$base/epics/ACME-500-live-epic/tasks/ACME-501-first-task"
printf '**Status:** in-progress\nTASK-501-MARKER body.\n' > "$base/epics/ACME-500-live-epic/tasks/ACME-501-first-task/brief.md"

cat > "$root/yotamleo/tech-debt.md" <<'MD'
## Lingering (decompose me)

- **ACME-999** lingering-example — decompose
MD

reg="$tmp/registry.json"
cat > "$reg" <<'JSON'
{ "repos": { "himmel": {
  "path": "c:/work/himmel", "user": "yotamleo", "jira_project": "ACME"
} } }
JSON
RR="C:/Work/Himmel"
run(){ HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg" bash "$R" --repo-root "$RR" "$@"; }

o="$(run "$KP"-389)"
has "key form: latest block"     "$o" "RESUME-389-V2 line one"
hasnt "key form: excludes overnight" "$o" "Overnight Mode Trigger"
hasnt "key form: not the older v1"   "$o" "RESUME-389-V1"
has "key form: stale nudge"      "$o" "lingering-example"

has "bare numeric finds key item" "$(run 389)" "RESUME-389-V2 line one"

o="$(run 77)"
has "bare 77 -> #77 fallback brief" "$o" "BRIEF-77-MARKER"
has "bare 77 -> shows-brief notice" "$o" "no session file yet"
has "hash form 77 -> #77 fallback"  "$(run '#77')" "BRIEF-77-MARKER"

o="$(run "$KP"-501)"
has "epic-task resolves"       "$o" "TASK-501-MARKER"
has "epic-task id not truncated" "$o" "for ACME-501"

o="$(run --list)"
has "list: live standalone"  "$o" "ACME-389"
has "list: #77 item"         "$o" "#77"
has "list: live epic"        "$o" "ACME-500"
has "list: epic-task row"    "$o" "$(printf '%s\tfirst-task\tin-progress\ttask' "$KP-501")"
hasnt "list: excludes done"  "$o" "ACME-414"

run merge >/dev/null 2>&1; check "invalid ID -> rc 2" "$?" "2"
run 999999 >/dev/null 2>&1; check "not found -> rc 3" "$?" "3"
run 1 2 >/dev/null 2>&1; check "too many args -> rc 2" "$?" "2"
HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg" bash "$R" --repo-root >/dev/null 2>&1
check "--repo-root without value -> rc 2" "$?" "2"
HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg" bash "$R" --repo-root "C:/Work/Other" 5 >/dev/null 2>&1
check "unregistered repo -> rc 3" "$?" "3"
run --list ACME-389 >/dev/null 2>&1
check "--list with an ID -> rc 2" "$?" "2"

fakebin="$tmp/fakebin"; mkdir -p "$fakebin"
cat > "$fakebin/node" <<'SH'
#!/usr/bin/env bash
exit 5
SH
chmod +x "$fakebin/node"
PATH="$fakebin:$PATH" HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg" bash "$R" --repo-root "$RR" 389 >/dev/null 2>&1
check "node crash (rc=5) -> hard error, not graceful skip" "$?" "2"

bn_base="$root/yotamleo/renamed-bucket"
mkdir -p "$bn_base/standalones/#610-renamed-item"
printf '**Status:** pending\nBUCKETNAME-610-MARKER body.\n' > "$bn_base/standalones/#610-renamed-item/brief.md"
reg_bn="$tmp/registry-bucketname.json"
cat > "$reg_bn" <<'JSON'
{ "repos": { "myrepo": {
  "path": "c:/work/myrepo", "user": "yotamleo", "jira_project": "ACME", "bucket_name": "renamed-bucket"
} } }
JSON
o="$(HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg_bn" bash "$R" --repo-root "c:/work/myrepo" 610 2>&1)"
has "bucket_name: resume finds the item under the registered bucket" "$o" "BUCKETNAME-610-MARKER"
o="$(HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg_bn" bash "$R" --repo-root "c:/work/myrepo" --list 2>&1)"
has "bucket_name: --list reads the registered bucket" "$o" "#610"

cache="$tmp/cache"; other_root="$tmp/other-root"; fakehome="$tmp/fakehome"
mkdir -p "$cache" "$other_root/yotamleo/himmel" "$fakehome"
printf 'HANDOVER_DIR=%s\n' "$other_root" > "$cache/.env"
run_env(){ HOME="$fakehome" HIMMELCTL_CACHE_DIR="$cache" HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg" bash "$R" --repo-root "$RR" ACME-389; }
err="$(run_env 2>&1 >/dev/null)"
has "env differs: warns about the exported root"  "$err" "exported HANDOVER_DIR"
has "env differs: warning names the .env root"    "$err" "$other_root"
check "env differs: exactly one warning line" "$(printf '%s\n' "$err" | grep -c 'exported HANDOVER_DIR')" "1"
has "env differs: the exported root still wins" "$(run_env 2>/dev/null)" "RESUME-389-V2 line one"
printf 'HANDOVER_DIR=%s\n' "$root" > "$cache/.env"
err="$(run_env 2>&1 >/dev/null)"
hasnt "env matches: no warning" "$err" "exported HANDOVER_DIR"

printf 'HANDOVER_DIR=%s\n' "$other_root" > "$cache/.env"
rc=0
out="$(HOME="$fakehome" HIMMELCTL_CACHE_DIR="$cache" HANDOVER_DIR="PLACEHOLDER-NOT-A-DIR" HANDOVER_REGISTRY="$reg" bash "$R" --repo-root "$RR" 389 2>&1)" || rc=$?
check "exported placeholder + good .env: rc=2" "$rc" "2"
has "exported placeholder + good .env: masks exported value" "$out" "exported HANDOVER_DIR (<not-a-directory>)"
has "exported placeholder + good .env: keeps good .env root" "$out" "($other_root)"
has "exported placeholder + good .env: keeps resolver diagnostic" "$out" "HANDOVER_DIR is set but is not a directory"
hasnt "exported placeholder + good .env: prints no placeholder" "$out" "PLACEHOLDER-NOT-A-DIR"

printf 'HANDOVER_DIR=PLACEHOLDER-NOT-A-DIR\n' > "$cache/.env"
rc=0
out="$(HOME="$fakehome" HIMMELCTL_CACHE_DIR="$cache" HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg" bash "$R" --repo-root "$RR" 389 2>&1)" || rc=$?
check "good exported + placeholder .env: rc=0" "$rc" "0"
has "good exported + placeholder .env: keeps good exported root" "$out" "exported HANDOVER_DIR ($root)"
has "good exported + placeholder .env: masks .env value" "$out" "overrides the configured root (<not-a-directory>)"
has "good exported + placeholder .env: exported root still resolves item" "$out" "RESUME-389-V2 line one"
hasnt "good exported + placeholder .env: prints no placeholder" "$out" "PLACEHOLDER-NOT-A-DIR"

mkdir -p "$tmp/real-repo"; ln -s "$tmp/real-repo" "$tmp/link-repo"
reg_ln="$tmp/registry-symlink.json"
printf '{ "repos": { "himmel": { "path": "%s", "user": "yotamleo", "jira_project": "ACME" } } }\n' "$tmp/link-repo" > "$reg_ln"
has "symlinked registry path matches the physical repo root" \
  "$(HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg_ln" bash "$R" --repo-root "$tmp/real-repo" 389 2>&1)" "RESUME-389-V2 line one"
reg_ph="$tmp/registry-physical.json"
printf '{ "repos": { "himmel": { "path": "%s", "user": "yotamleo", "jira_project": "ACME" } } }\n' "$tmp/real-repo" > "$reg_ph"
has "physical registry path matches the symlinked repo root" \
  "$(HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg_ph" bash "$R" --repo-root "$tmp/link-repo" 389 2>&1)" "RESUME-389-V2 line one"

o="$(grep -nE 'sed .*\\\|' "$R")"
check "resume.sh: no GNU-only \\| alternation in sed" "$o" ""

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
