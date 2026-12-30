#!/usr/bin/env bash
# evidence: with the shipped scripts/ci/suite-reasons.tsv, pr-check-offbox.sh picks every ready-check part, test-ready-check-c, -f, -g, -h, -i, -j and -k among them, for a head that changes none of the files of their rows, keeps them on the station for a head that edits the test library they share, every file a row names exists, and a row names each library its suite sources. All against a fake boat CLI.
# verify: feature
# mutate: scripts/ci/suite-reasons.tsv::test-ready-check-i.sh scripts/handover/chief-kit/tests/testlib-ready-check.sh
# not-shown: a run of the seven parts on a real sandbox, and that none of them checks less there; the pull request names how that was read and run (https://github.com/yotamleo-org/Himmel)
# not-shown: the client's other refusals and its verdict rule, which test-pr-check-offbox.sh covers (https://github.com/yotamleo-org/Himmel)
# not-shown: a live boat.dev account, real sandboxes and billing (https://docs.boat.dev/cli-reference.md)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -x scripts/cr/pr-check-offbox.sh ] || fail no-offbox-client

case_dir="$(mktemp -d "${TMPDIR:?}/ev-13649.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT

suite="$(HIMMEL_TMP_ROOT="$case_dir" bash scripts/cr/test-pr-check-offbox.sh rows-are-sound shipped-rows-are-sent 2>&1)"
rc=$?
echo "the client's own suite, the shipped table: exit $rc"
missing=""
for part in c f g h i j k; do
    said=yes
    grep -Fxq "PASS shipped-rows-are-sent: test-ready-check-$part.sh is one of them" <<<"$suite" || { said=no; missing="$missing$part"; }
    echo "part $part picked: $said"
done
kept=yes
grep -Fxq 'PASS shipped-rows-are-sent: a head that edits a shared helper keeps its suites' <<<"$suite" || kept=no
echo "shared library edit stays here: $kept"
[ -z "$missing" ] || fail "parts-not-picked-$missing"
[ "$kept" = yes ] || fail shared-helper-head-not-kept
[ "$rc" = 0 ] || fail "shipped-rows-exit-$rc"

echo "EVIDENCE-CLAIM holds"
