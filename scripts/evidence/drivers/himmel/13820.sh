#!/usr/bin/env bash
# evidence: a free review round past the cap whose outside reviewer did not answer can be started again at the same head, and only an outside answer makes that head count as reviewed
# verify: feature
# mutate: scripts/cr/review-round.sh::            delta_from="$repeat_from"
# not-shown: the real critic panel with Codex (https://github.com/openai/codex), whose rows are written directly here, the push gate, and macOS
set -u

ROOT="${EVIDENCE_REPO:-$PWD}"
no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
work="$(mktemp -d "${TMPDIR:?}/ev-13820.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
rr="$ROOT/scripts/cr/review-round.sh"
repo="$work/repo"
mkdir -p "$work/bin" "$repo/handovers" || setup "no demo repository"
{ printf '#!/bin/sh\nexit 0\n' > "$work/bin/gh" && chmod +x "$work/bin/gh"; } || setup "no gh stand-in"
export PATH="$work/bin:$PATH" HOME="$work" GIT_AUTHOR_NAME=demo GIT_AUTHOR_EMAIL=demo@invalid GIT_COMMITTER_NAME=demo GIT_COMMITTER_EMAIL=demo@invalid
export HIMMEL_CONFIG_DIR="$work/config"
export HIMMEL_SECRETS_KEYRING=off
cd "$repo" || setup "no demo repository"
{ git init -q -b main . && git commit -q --allow-empty -m base && git checkout -q -b demo; } || setup "no demo branch"
ledger="$repo/.git/cr-critic-scores.jsonl"
row() { CR_LEDGER="$ledger" bash "$ROOT/scripts/cr/ledger-append.sh" avail --branch demo --head "$1" "${@:2}" >/dev/null || setup "no ledger row"; }
change() { echo "$2" >> "$1" && git add "$1" && git commit -q -m "$2" && git rev-parse HEAD; }
start() { bash "$rr" start --branch demo --head "$1" 2>&1; }

for n in 1 2 3; do
    r=$(change code.txt "round $n") || setup "no commit"
    start "$r" >/dev/null || setup "round $n did not start"
    row "$r" --model codex --status ok
done
h=$(change test-demo.sh 'echo t') || setup "no commit"
start "$h" >/dev/null || setup "the free round did not start"
row "$h" --model claude --status ok
row "$h" --model codex --status unavailable --reason other

rc=0; out=$(start "$h") || rc=$?
printf 'second start, the outside reviewer had not answered:\n%s\n' "$out"
[ "$rc" = 0 ] || no "the unanswered free round could not be started again"
case "$out" in *"$r"*) ;; *) no "it does not review from the last reviewed head" ;; esac
[ "$(cat .git/cr-review-rounds/demo.round)" = 3 ] || no "the round count changed"
[ "$(wc -l < .git/cr-review-rounds/demo.free | tr -d ' ')" = 2 ] || no "the repeat was not recorded as a free round"

row "$h" --model codex --status ok
rc=0; out=$(start "$h") || rc=$?
printf 'start after the outside answer:\n%s\n' "$out"
[ "$rc" = 8 ] || no "a head with an outside answer was started again"
case "$out" in *"is the last reviewed head"*) ;; *) no "the head does not count as reviewed" ;; esac
echo "EVIDENCE-CLAIM holds"
