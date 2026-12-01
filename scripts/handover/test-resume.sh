#!/usr/bin/env bash
# shellcheck disable=SC2015
# Hermetic tests for resume.sh — no git repo needed (uses --repo-root override).
set -uo pipefail
KP=HIMMEL

# grepq <text> [grep-args...] — a `grep -q` test against <text> with NO
# pipeline. printf/echo-into-`grep -q` is a trap under this file's
# `set -o pipefail`: grep -q exits the instant it matches, the producer
# then takes SIGPIPE writing the remainder, and pipefail reports the
# PIPELINE as failed — so a SUCCESSFUL match returns non-zero whenever
# the match lands early in a large input. A here-string is not a pipeline,
# so the status is grep's own verdict alone.
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

HERE="$(cd "$(dirname "$0")" && pwd)"; R="$HERE/resume.sh"
tmp="$(mktemp -d)"; tmp="$(cd "$tmp" && pwd -P)"  # macOS: /var -> /private/var
trap 'rm -rf "$tmp"' EXIT
fails=0
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
has(){ grepq "$2" "$3" && echo "ok - $1" || { echo "FAIL - $1: missing [$3]"; fails=$((fails+1)); }; }
hasnt(){ grepq "$2" "$3" && { echo "FAIL - $1: unexpected [$3]"; fails=$((fails+1)); } || echo "ok - $1"; }

# --- fixture handover tree (Mode B bucket layout) + fake registry ---
root="$tmp/handovers"; base="$root/yotamleo/himmel"
mkdir -p "$base/standalones/HIMMEL-389-vault-upgrade" \
         "$base/standalones/#77-bare-item" \
         "$base/epics/HIMMEL-414-cr-epic" \
         "$base/epics/HIMMEL-500-live-epic"

# Standalone with two session files (latest wins) + a Cold-Start block bounded by a later ## heading.
printf '**Status:** pending\n' > "$base/standalones/HIMMEL-389-vault-upgrade/brief.md"
cat > "$base/standalones/HIMMEL-389-vault-upgrade/next-session-1.md" <<'MD'
## Cold-Start Prompt

RESUME-389-V1 old body.

## Overnight Mode Trigger
ignore me
MD
cat > "$base/standalones/HIMMEL-389-vault-upgrade/next-session-2.md" <<'MD'
# Next Session
## Cold-Start Prompt

RESUME-389-V2 line one.
RESUME-389-V2 line two.

## Overnight Mode Trigger
ignore me too
MD

# #N standalone, no session file -> fallback to brief.md.
printf '**Status:** in-progress\nBRIEF-77-MARKER body.\n' > "$base/standalones/#77-bare-item/brief.md"

# Epics: one done (excluded from --list), one live (included).
printf '**Status:** done\n' > "$base/epics/HIMMEL-414-cr-epic/master-plan.md"
printf '**Status:** in-progress\n' > "$base/epics/HIMMEL-500-live-epic/master-plan.md"

# Epic-task: a task carries its OWN Jira key, NOT epic-key+subnum —
# so the ID extractor takes the full key, no truncation. No session file -> brief fallback.
mkdir -p "$base/epics/HIMMEL-500-live-epic/tasks/HIMMEL-501-first-task"
printf '**Status:** in-progress\nTASK-501-MARKER body.\n' > "$base/epics/HIMMEL-500-live-epic/tasks/HIMMEL-501-first-task/brief.md"

# tech-debt.md with a Lingering entry -> stale nudge.
cat > "$root/yotamleo/tech-debt.md" <<'MD'
## Lingering (decompose me)

- **HIMMEL-999** lingering-example — decompose
MD

reg="$tmp/registry.json"
cat > "$reg" <<'JSON'
{ "repos": { "himmel": {
  "path": "c:/work/himmel", "user": "yotamleo", "jira_project": "HIMMEL"
} } }
JSON
RR="C:/Work/Himmel"   # mixed-case to prove case-insensitive registry match
run(){ HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg" bash "$R" --repo-root "$RR" "$@"; }

# 1. Key form -> latest session's Cold-Start block, trimmed at the next ## heading.
o="$(run "$KP"-389)"
has "key form: latest block"     "$o" "RESUME-389-V2 line one"
hasnt "key form: excludes overnight" "$o" "Overnight Mode Trigger"
hasnt "key form: not the older v1"   "$o" "RESUME-389-V1"
has "key form: stale nudge"      "$o" "lingering-example"

# 2. Bare numeric -> dual scan finds
has "bare numeric finds key item" "$(run 389)" "RESUME-389-V2 line one"

# 3. #N with no session file -> fallback to brief.md.
o="$(run 77)"
has "bare 77 -> #77 fallback brief" "$o" "BRIEF-77-MARKER"
has "bare 77 -> shows-brief notice" "$o" "no session file yet"
has "hash form 77 -> #77 fallback"  "$(run '#77')" "BRIEF-77-MARKER"

# 3b. Epic-task path (own KEY-N) -> resolves + falls back to brief.
o="$(run "$KP"-501)"
has "epic-task resolves"       "$o" "TASK-501-MARKER"
has "epic-task id not truncated" "$o" "for HIMMEL-501"

# 4. --list: active only, excludes the done epic, includes the epic-task.
o="$(run --list)"
has "list: live standalone"  "$o" "HIMMEL-389"
has "list: #77 item"         "$o" "#77"
has "list: live epic"        "$o" "HIMMEL-500"
has "list: epic-task row"    "$o" "$(printf '%s\tfirst-task\tin-progress\ttask' "$KP-501")"
hasnt "list: excludes done"  "$o" "HIMMEL-414"

# 5. Error paths.
run merge >/dev/null 2>&1; check "invalid ID -> rc 2" "$?" "2"
run 999999 >/dev/null 2>&1; check "not found -> rc 3" "$?" "3"
run 1 2 >/dev/null 2>&1; check "too many args -> rc 2" "$?" "2"
HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg" bash "$R" --repo-root >/dev/null 2>&1
check "--repo-root without value -> rc 2" "$?" "2"
HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg" bash "$R" --repo-root "C:/Work/Other" 5 >/dev/null 2>&1
check "unregistered repo -> rc 3" "$?" "3"
run --list HIMMEL-389 >/dev/null 2>&1
check "--list with an ID -> rc 2" "$?" "2"

# 6. node lookup crash (rc neither 0/1/2) -> hard error, not misreported as graceful skip.
fakebin="$tmp/fakebin"; mkdir -p "$fakebin"
cat > "$fakebin/node" <<'SH'
#!/usr/bin/env bash
exit 5
SH
chmod +x "$fakebin/node"
PATH="$fakebin:$PATH" HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg" bash "$R" --repo-root "$RR" 389 >/dev/null 2>&1
check "node crash (rc=5) -> hard error, not graceful skip" "$?" "2"

# 7. The bucket folder is the registry's bucket_name, not the key.
# register-state.sh --bucket-name stores the folder name in bucket_name while
# the registry key stays the repo name; resume must search the folder the
# items were filed under.
bn_base="$root/yotamleo/renamed-bucket"
mkdir -p "$bn_base/standalones/#610-renamed-item"
printf '**Status:** pending\nBUCKETNAME-610-MARKER body.\n' > "$bn_base/standalones/#610-renamed-item/brief.md"
reg_bn="$tmp/registry-bucketname.json"
cat > "$reg_bn" <<'JSON'
{ "repos": { "myrepo": {
  "path": "c:/work/myrepo", "user": "yotamleo", "jira_project": "HIMMEL", "bucket_name": "renamed-bucket"
} } }
JSON
o="$(HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg_bn" bash "$R" --repo-root "c:/work/myrepo" 610 2>&1)"
has "bucket_name: resume finds the item under the registered bucket" "$o" "BUCKETNAME-610-MARKER"
o="$(HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg_bn" bash "$R" --repo-root "c:/work/myrepo" --list 2>&1)"
has "bucket_name: --list reads the registered bucket" "$o" "#610"

# 8. An exported HANDOVER_DIR wins over the .env one (a live value
# always wins in load-dotenv.sh, and settings.json env relies on that). When
# the two differ, resume prints ONE warning naming both roots instead of
# silently searching the other folder.
cache="$tmp/cache"; other_root="$tmp/other-root"; fakehome="$tmp/fakehome"
mkdir -p "$cache" "$other_root/yotamleo/himmel" "$fakehome"
printf 'HANDOVER_DIR=%s\n' "$other_root" > "$cache/.env"
# fake HOME: load-dotenv.sh also reads ~/.himmel/himmel.conf, which must not leak in
run_env(){ HOME="$fakehome" HIMMELCTL_CACHE_DIR="$cache" HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg" bash "$R" --repo-root "$RR" HIMMEL-389; }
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
printf '{ "repos": { "himmel": { "path": "%s", "user": "yotamleo", "jira_project": "HIMMEL" } } }\n' "$tmp/link-repo" > "$reg_ln"
has "symlinked registry path matches the physical repo root" \
  "$(HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg_ln" bash "$R" --repo-root "$tmp/real-repo" 389 2>&1)" "RESUME-389-V2 line one"
reg_ph="$tmp/registry-physical.json"
printf '{ "repos": { "himmel": { "path": "%s", "user": "yotamleo", "jira_project": "HIMMEL" } } }\n' "$tmp/real-repo" > "$reg_ph"
has "physical registry path matches the symlinked repo root" \
  "$(HANDOVER_DIR="$root" HANDOVER_REGISTRY="$reg_ph" bash "$R" --repo-root "$tmp/link-repo" 389 2>&1)" "RESUME-389-V2 line one"

# BSD sed (macOS) has no `\|` alternation in a BRE, so the list
# id split silently fell through. Keep resume.sh free of it (use sed -E).
o="$(grep -nE 'sed .*\\\|' "$R")"
check "resume.sh: no GNU-only \\| alternation in sed" "$o" ""

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
