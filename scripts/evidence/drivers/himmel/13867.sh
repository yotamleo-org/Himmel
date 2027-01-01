#!/usr/bin/env bash
# evidence: the CI failure record calls a red suite left out of the final check only when a final check receipt exists at that head; a quick run alone leaves it unknown.
# verify: fix
# mutate: scripts/handover/ci-fail-record.sh::has_final_receipt=1
# not-shown: GitHub and the network; a gh stand-in answers with one red run (https://cli.github.com)
# not-shown: the real final check and quick run; their receipt files are written by hand
set -u
export HIMMEL_SECRETS_KEYRING=off

repo="$PWD"
fail() { echo "EVIDENCE-CLAIM fails:$1"; exit 1; }
w="$(mktemp -d "${TMPDIR:?}/ev-left.XXXXXX")" || fail " no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/bin" "$w/proj" || fail " no scratch home"
export HOME="$w/home"
cat >"$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *log-failed*) for s in $RED; do printf 'job\tstep\t2026-01-01T00:00:00Z [FAIL] scripts/t/test-%s.sh (rc=1, 3s)\n' "$s"; done ;;
    *api*) echo "$HEAD_SHA" ;;
    *"run download"*shell-unit*)
        while [ "$1" != -D ]; do shift; done
        for s in $RED; do echo "ran 1 scripts/t/test-$s.sh"; done > "$2/manifest-shard1.txt" ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$w/bin/gh"
git init -q "$w/proj" || fail " no-project"
head=1111111111111111111111111111111111111111
printf 'scripts/t/test-other.sh\n' >"$w/impacted"
bad=""

record() {
    rm -f "$w/ledger"
    out="$(cd "$w/proj" && PATH="$w/bin:$PATH" HEAD_SHA=$head RED="$1" READY_CHECK_FAIL_LEDGER="$w/ledger" \
        CI_FAIL_RECORD_IMPACTED="$w/impacted" bash "$repo/scripts/cr/ci-fail-record.sh" o/r 7 "$head" 42 2>&1)" || bad="$bad record-exit"
}
left() { jq -r --arg s "scripts/t/test-$1.sh" 'select(.suite == $s) | .left_out | tostring' "$w/ledger" 2>/dev/null; }
named() { case "$out" in *"add to the list: scripts/t/test-$1.sh"*) echo yes ;; *) echo no ;; esac; }
expect() {
    echo "   $1: left out = $(left "$1"), named for the list = $(named "$1")"
    [ "$(left "$1")" = "$2" ] && [ "$(named "$1")" = "$3" ] || bad="$bad $1-$4"
}

echo "1. a red CI suite, only a quick run recorded at this head"
mkdir -p "$w/proj/.git/fast-local" || fail " no-receipt-folder"
printf 'scripts/t/test-quick.sh\tpass\t0\t1\t2\t3\n' >"$w/proj/.git/fast-local/$head.tsv"
record "short quick"
expect short null no quick-run-only
expect quick false no quick-run-only

echo "2. a final check receipt at this head that did not run it"
mkdir -p "$w/proj/.git/cr-prepublish/fix" || fail " no-receipt-folder"
printf '%s scripts/t/test-ran.sh 0\n' "$head" >"$w/proj/.git/cr-prepublish/fix/topic.suites"
record "short ran"
expect short true yes final-check
expect ran false no final-check

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
