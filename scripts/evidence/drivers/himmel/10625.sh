#!/usr/bin/env bash
# evidence: A vault note that has been staged for three hours and is in no commit reads STALL although another writer committed just now, and reads ok again once a commit has held it.
# verify: fix
# mutate: scripts/luna/vault-stall-cadence.sh::[ "$STUCK" -eq 0 ] || quiet=0
set -uo pipefail
# not-shown: hours of real time under the real vault sync; the time a pass first saw the note is set back by hand (https://git-scm.com/docs/git-log)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

repo="${EVIDENCE_REPO:-$PWD}"
script="$repo/scripts/luna/vault-stall-cadence.sh"
[ -f "$script" ] || fail "no vault-stall check at this ref"

base="$(mktemp -d "${TMPDIR:?}/ev10625.XXXXXX")" || setup_error tmpdir # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf -- "$base"' EXIT
mkdir -p "$base/home" "$base/vault" "$base/state" || setup_error dirs
export HOME="$base/home"
export VAULT_STALL_MIN=25
vault="$(cd "$base/vault" && pwd -P)" || setup_error vault

git init -q "$vault" || setup_error init
git -C "$vault" config user.email fixture
git -C "$vault" config user.name sync
printf '#!/bin/sh\nexit 0\n' >"$vault/.git/hooks/pre-commit" || setup_error hook
chmod +x "$vault/.git/hooks/pre-commit" || setup_error hook
echo seed >"$vault/seed.md"
git -C "$vault" add seed.md || setup_error seed
git -C "$vault" commit -q -m seed || setup_error seed
echo note >"$vault/note.md"
git -C "$vault" add note.md || setup_error stage

pass() {
    VAULT_STALL_STATE_DIR="$base/state" CADENCE_ALERT_FILE="$base/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$base/dedupe" \
        bash "$script" run --vault "$vault" "$@" 2>/dev/null | grep -E '^vault-stall: (ok|STALL) ' | head -n 1
}

first="$(pass)"
printf 'first pass:\n%s\n' "$first"
case "$first" in 'vault-stall: ok (1 staged'*) ;; *) fail "the first pass does not read ok" ;; esac
record="$base/state/staged-seen.$(printf '%s' "$vault" | cksum | cut -d' ' -f1)"
kept="$(tr '\0' '\n' <"$record" 2>/dev/null | grep -cE '^[0-9]+ note\.md$')"
printf '%s %s\0' "$(($(date +%s) - 10800))" note.md >"$record" || setup_error record
echo clip >"$vault/clip.md"
git -C "$vault" add clip.md || setup_error clip
git -C "$vault" -c user.name=clipper commit -q --only -m clip -- clip.md || setup_error clip

stuck="$(pass --dry-run)"
printf 'three hours later, beside a commit made just now:\n%s\n' "$stuck"
case "$stuck" in 'vault-stall: STALL (1 staged'*'1 stuck, oldest 180m)') ;; *) fail "a note staged for three hours does not read STALL beside another writer's commit" ;; esac

[ "$kept" = 1 ] || fail "the first pass keeps no record of the staged note"

git -C "$vault" commit -q -m sync || setup_error restage
echo newer >"$vault/note.md" || setup_error restage
git -C "$vault" add note.md || setup_error restage
healthy="$(pass --dry-run)"
printf 'after a commit held the note and it was staged again:\n%s\n' "$healthy"
case "$healthy" in 'vault-stall: ok (1 staged'*'0 stuck)') ;; *) fail "a note that a commit held is still reported" ;; esac
echo "EVIDENCE-CLAIM holds"
