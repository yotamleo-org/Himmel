#!/usr/bin/env bash
# evidence: A user can create, list, edit and remove their own promises from the command line, the store is plain JSON, and a store holding a promise with an empty title is refused with exit 2 instead of being read.
# verify: feature
# mutate: scripts/lib/user-promises.mjs::if (!nonEmpty(rec.title)) fail(`promise ${rec.id}.title must be a non-empty string`);
# not-shown: the web view of user promises, which is a later slice, and the real home-directory store, which the driver never touches (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
cli=scripts/lib/user-promises.mjs
[ -f "$cli" ] || fail "no user-promises CLI at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13099.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
store="$w/promises.json"
export HIMMEL_PROMISES_NOW=2026-01-02T03:04:05.000Z

p() { node "$cli" "$@" --file "$store"; }

echo "1. create, list, edit and remove one promise"
p create --title "Keep the build green" --ticket DEMO-7 >/dev/null || fail "create refused a valid promise"
listed="$(p list --json)" || fail "list failed"
printf '%s\n' "$listed"
grep -q '"owner": "user"' <<< "$listed" || fail "the promise is not marked user-authored"
p edit --id up-1 --status met >/dev/null || fail "edit refused a valid change"
listed="$(p list --json)"
grep -q '"status": "met"' <<< "$listed" || fail "edit did not change the status"
p remove --id up-1 >/dev/null || fail "remove refused a known id"
[ "$(p list --json)" = "[]" ] || fail "remove left the promise behind"

echo "2. an empty title in the store is refused "
printf '%s\n' '{"version":1,"promises":[{"id":"a","title":"","owner":"user","status":"active","createdAt":"x","updatedAt":"x"}]}' > "$store"
p list >/dev/null 2>&1
rc=$?
echo "rc=$rc "
[ "$rc" -eq 2 ] || fail "an empty title was accepted (exit $rc)"
echo "EVIDENCE-CLAIM holds"
