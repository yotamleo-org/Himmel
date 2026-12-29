#!/usr/bin/env bash
# evidence: a green sweep whose skipped ci-quick sentinels report their raw name expression closes the main-red issue, and the same sweep with those sentinels failed keeps it open and records the static names.
# verify: fix
# mutate: scripts/ci/main-sweep-red-issue.sh::pass_deferred "$TMP/deferred" "$TMP/passed"
# not-shown: a live sweep closing https://github.com/yotamleo-org/Himmel/issues/7393 (the fixture replays the job names of a real sweep through a stub gh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
script="$PWD/scripts/ci/main-sweep-red-issue.sh"
[ -f "$script" ] || fail "no main-sweep-red-issue.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-13060.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" || fail "fixture folders"

cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    "api "*"/jobs"*) cat "$W/jobs" ;;
    "api "*"/actions/runs/"*) echo "aaaaaaaa success https://example.invalid/runs/900" ;;
    "api "*) : ;;
    "issue list"*"--state open"*) echo 7 ;;
    "issue view"*) printf 'body\n<!-- main-red-failed: bwk-awk-mktemp-gate -->\n<!-- main-red-failed: jira-cli-smoke -->\n' ;;
    "issue close"*) echo closed >> "$W/closed" ;;
esac
exit 0
STUB
chmod +x "$w/bin/gh" || fail "fixture stub"
export W="$w" PATH="$w/bin:$PATH" GITHUB_REPOSITORY=a/b

bwk="needs.ci-quick.outputs.bwk-awk-mktemp-gate != 'pass' && 'bwk-awk-mktemp-gate' || 'bwk-awk-mktemp-gate (deferred)'"
jira="needs.ci-quick.outputs.jira-cli-smoke != 'pass' && 'jira-cli-smoke' || 'jira-cli-smoke (deferred)'"
sweep() {
    printf 'success\tci-quick\n%s\t%s\n%s\t%s\n' "$1" "$bwk" "$1" "$jira" > "$w/jobs"
    rm -f "$w/closed"
    out="$(bash "$script" 900 2>&1)" || fail "the sweep script exited nonzero: $out"
}

sweep skipped
[ -f "$w/closed" ] || fail "the green sweep left the issue open"
echo "1. green sweep with skipped sentinels: issue closed"

sweep failure
[ ! -f "$w/closed" ] || fail "a failed sentinel closed the issue"
[[ $out == *"- failed: bwk-awk-mktemp-gate"$'\n'"- failed: jira-cli-smoke"* ]] || fail "the failed sentinels were not recorded under their static names"
echo "2. failed sentinels: issue kept open, static names recorded"
echo "EVIDENCE-CLAIM holds"
