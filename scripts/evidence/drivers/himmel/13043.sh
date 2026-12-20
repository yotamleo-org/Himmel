#!/usr/bin/env bash
# evidence: required.sh e2e refuses a config UI change whose covering browser journey no E2E: line names
# verify: feature
# mutate: scripts/evidence/required.sh:157
set -u
# not-shown: the two merge gates that will call the verb, the VM kind, the feat rule, the keyless path, and the journey itself, which Playwright (https://playwright.dev/docs/intro) runs in a browser

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

fx="$(mktemp -d "${TMPDIR:?}/ev-13043.XXXXXX")" || fail "no fixture dir" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf -- "$fx"' EXIT
printf 'fleet-open\tbrowser\tscripts/config-ui/tests/e2e/fleet.e2e.ts::fleet opens\t^scripts/config-ui/\n' > "$fx/registry" || fail "cannot write the registry"
printf 'browser\n' > "$fx/active" || fail "cannot write the activation file"
printf 'Evidence: none (class: browser-tui; paths: scripts/config-ui/) - the journeys are the proof\n' > "$fx/proof" || fail "cannot write the proof"
printf 'scripts/config-ui/public/app.js\n' > "$fx/changed" || fail "cannot write the change list"

out="$(bash scripts/evidence/required.sh e2e --proof "$fx/proof" --changed "$fx/changed" --title 'fix(config-ui): a change' \
    --main-registry "$fx/registry" --head-registry "$fx/registry" --active "$fx/active" 2>&1)"
rc=$?
case "$out" in "required.sh: usage:"*) echo "(no e2e verb)" ;; *) echo "$out" ;; esac
[ "$rc" -eq 1 ] || fail "a change no E2E: line covers was not refused (exit $rc)"
case "$out" in
    *"e2e: FAIL required journey fleet-open not named"*) ;;
    *) fail "exit 1 without naming the missing journey" ;;
esac
echo "EVIDENCE-CLAIM holds"
