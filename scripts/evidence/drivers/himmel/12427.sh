#!/usr/bin/env bash
# evidence: the CR ledger writer refuses a disproved verdict that carries no reason code (exit 2, nothing written) and accepts the same amend once it carries reason_code=wrong.
# not-shown: the other reason-code paths (deferred rows, out-of-vocabulary codes) and the suggestion-alone refusal in clear-review-marker.sh, which the unit suites cover
# not-shown: the live /pr-check panel and review-round.sh callers that write these rows
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12427.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/fh"
export HOME="$w/fh" GIT_CONFIG_GLOBAL="$w/fh/.gitconfig" GIT_CONFIG_NOSYSTEM=1
unset DBUS_SESSION_BUS_ADDRESS CR_LEDGER
git config --global user.name t
git config --global user.email t
git config --global init.defaultBranch main

repo="$w/repo"
git init -q "$repo" || fail "setup: repo"
GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z" git -C "$repo" commit -q --allow-empty -m seed || fail "setup: commit"
head="$(git -C "$repo" rev-parse HEAD)" || fail "setup: head"
ledger="$repo/.git/cr-critic-scores.jsonl"
la="$src/scripts/cr/ledger-append.sh"
[ -f "$la" ] || fail "setup: no scripts/cr/ledger-append.sh"

la_run() { (cd "$repo" && bash "$la" "$@") 2>&1; }
rows() { if [ -f "$ledger" ]; then wc -l < "$ledger" | tr -d ' '; else echo 0; fi; }

echo "== 1. a finding is recorded as agreed on a scratch repo"
out="$(la_run finding --branch feat/x --head "$head" --model codex --id codex-1 --severity imp --file a.sh --line 3 --verdict agreed)"
find_rc=$?
echo "   finding exit $find_rc, ledger rows $(rows)"
[ "$find_rc" -eq 0 ] || { printf '%s\n' "$out" | sed "s#$w#<w>#g" | head -3; fail "setup: finding exited $find_rc"; }
before="$(rows)"

echo
echo "== 2. amend it to disproved with NO reason_code"
out="$(la_run amend --branch feat/x --head "$head" --id codex-1 --set verdict=disproved --reason 'the code path cannot run')"
bare_rc=$?
echo "   amend exit $bare_rc, rows added $(( $(rows) - before ))"
printf '%s\n' "$out" | sed -e "s#$w#<w>#g" -e "s#${head:0:8}#<head>#g" | cut -c1-200 | head -2 | sed 's#^#   #'
bare_added=$(( $(rows) - before ))

echo
echo "== 3. the same amend with reason_code=wrong"
before3="$(rows)"
out="$(la_run amend --branch feat/x --head "$head" --id codex-1 --set verdict=disproved --set reason_code=wrong --reason 'the code path cannot run')"
code_rc=$?
echo "   amend exit $code_rc, rows added $(( $(rows) - before3 ))"
printf '%s\n' "$out" | sed -e "s#$w#<w>#g" -e "s#${head:0:8}#<head>#g" | cut -c1-200 | head -2 | sed 's#^#   #'
code_added=$(( $(rows) - before3 ))

bad=""
[ "$bare_rc" -eq 2 ] || bad="$bad bare-amend-exit-$bare_rc-not-2"
[ "$bare_added" -eq 0 ] || bad="$bad bare-amend-wrote-$bare_added-rows"
[ "$code_rc" -eq 0 ] || bad="$bad coded-amend-exit-$code_rc"
[ "$code_added" -eq 1 ] || bad="$bad coded-amend-wrote-$code_added-rows"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
