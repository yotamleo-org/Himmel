#!/usr/bin/env bash
# evidence: the re-run command that a halted uninstall prints keeps --keep-backups
# verify: fix
# mutate: scripts/uninstall.sh::[ "$KEEP_BACKUPS" -eq 1 ] && cmd="$cmd --keep-backups"
# not-shown: a whole halted uninstall, which scripts/test-uninstall.sh runs (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/uninstall.sh ] || fail "no uninstall.sh"

printed() { bash -c '. ./scripts/uninstall.sh --source-only "$@" || exit 9; rerun_command; rerun_command --skip-hooks' _ "$@" </dev/null; }

with="$(printed --yes --purge-state --keep-backups)" || fail "cannot build the command"
echo "1. asked with --keep-backups:"
echo "$with"
[ "$(grep -c -- ' --keep-backups' <<<"$with")" = 2 ] || fail "a printed command forgets --keep-backups"

without="$(printed --yes --purge-state)" || fail "cannot build the command"
echo "2. asked without it:"
echo "$without"
[ "$(grep -c -- 'scripts/uninstall.sh ' <<<"$without")" = 2 ] || fail "two commands were not printed"
[ "$(grep -c -- ' --keep-backups' <<<"$without")" = 0 ] || fail "a printed command adds --keep-backups by itself"

echo "EVIDENCE-CLAIM holds"
