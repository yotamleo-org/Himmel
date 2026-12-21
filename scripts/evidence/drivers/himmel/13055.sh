#!/usr/bin/env bash
# evidence: boat-run.sh refuses a forbidden station variable and a key-shaped argument before any API call, sends noEnv true and never env on every create and fork, withholds key-shaped output, and deletes every recorded sandbox on exit, all against the fake boat API.
# verify: feature
# mutate: scripts/vm/boat/boat-run.sh:638
# not-shown: a live boat.dev account, real forks, the tunnel and billing (https://docs.boat.dev), which the T0a and T0b run logs record
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/vm/boat/boat-run.sh ] || fail no-boat-run

case_dir="$(mktemp -d "${TMPDIR:?}/ev-13055.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir" "$case_dir.err"' EXIT
out="$(timeout 120 bash scripts/vm/boat/fixtures/netns.sh "$case_dir" bash scripts/vm/boat/fixtures/driver-cases.sh "$case_dir" evidence-claims 2>"$case_dir.err")"
rc=$?
grep -q '^EVIDENCE-SETUP ok$' <<<"$out" || fail "setup-netns-rc-$rc"
grep -vE '^(ok|bad) ' <<<"$out"
claims="$(sed -n 's/^bad evidence-claims: \(claim-[1-5]\):.*/\1/p' <<<"$out" | sort -u | tr '\n' ' ')"
[ -z "$claims" ] || fail "${claims% }"
[ "$rc" = 0 ] && [ "$(grep -c '^ok evidence-claims: claim-' <<<"$out")" -ge 5 ] || fail "setup-case-rc-$rc"
echo "EVIDENCE-CLAIM holds"
