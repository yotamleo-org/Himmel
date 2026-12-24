#!/usr/bin/env bash
# evidence: The test of a judge call that runs out of time passes when the call needs 5 seconds longer to reserve its money, and fails when the reservation is not settled afterwards.
# not-shown: a real busy machine, and the other rows of the suite, which runs under https://nodejs.org/api/test.html
# verify: fix
# mutate: scripts/api-lane/judge-call.test.mjs::until [ -e "$STUB_LOG" ]; do
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
suite=scripts/api-lane/judge-call.test.mjs
[ -f "$suite" ] || fail "no judge call suite at this ref"

d="$(mktemp -d "${TMPDIR:?}/13416.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT
node="$(type -P node)" || fail "no node"

mkdir "$d/slow" "$d/unsettled"
cat > "$d/slow/node" <<EOF
#!/bin/bash
case "\$*" in *api-credit-state.mjs\ reserve*) echo delayed >> "$d/hits"; sleep 5 ;; esac
exec "$node" "\$@"
EOF
cat > "$d/unsettled/node" <<EOF
#!/bin/bash
case "\$*" in *api-credit-state.mjs\ settle*|*api-credit-state.mjs\ unknown*) echo unsettled >> "$d/hits"; exit 1 ;; esac
exec "$node" "\$@"
EOF
chmod +x "$d/slow/node" "$d/unsettled/node"

run() { : > "$d/hits"; PATH="$d/$1:$PATH" "$node" --test-name-pattern='a timed-out call is TIMEOUT' --test-reporter=tap "$suite" 2>&1; }
show() { printf '%s\n' "$1" | grep -E '^(not )?ok |ENOENT|settled' | head -8; }

echo "1. the reservation takes 5 seconds longer"
out="$(run slow)"; rc=$?
show "$out"
[ -s "$d/hits" ] || fail "the delay was never reached"
[ "$rc" -eq 0 ] || fail "the test is red when the start is slow"

echo "2. the reservation is not settled"
out="$(run unsettled)"; rc=$?
show "$out"
[ -s "$d/hits" ] || fail "the settling was never reached"
[ "$rc" -ne 0 ] || fail "the test passes although nothing is settled"
case "$out" in *"'settled'"*) ;; *) fail "the test is red for another reason" ;; esac
echo "EVIDENCE-CLAIM holds"
