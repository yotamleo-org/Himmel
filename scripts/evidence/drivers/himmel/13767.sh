#!/usr/bin/env bash
# verify: feature
# mutate: scripts/eval/worker-digest/slow_tests.py::            merge(found.setdefault(name, {}), {f[0]: [int(f[2]), int(f[3])], "runs": [run_id]})
# evidence: a slow test file in two CI runs gets one ticket that carries only its name and two numbers, and the next call files nothing (https://docs.github.com/actions)
# not-shown: the real GitHub and Jira answers, the records that CI will write, and two daily runs of the review on the station (https://docs.github.com/actions/reference/limits)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${HOME:?}/ev-13767.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/repo/scripts" "$w/disk" || fail "fixture folders"

fixture_repo() {
  : > "$w/repo/scripts/test-a.sh"
  git -C "$w/repo" init -q || return 1
  git -C "$w/repo" add scripts || return 1
  git -C "$w/repo" -c user.name=t -c user.email=t@example.invalid commit -qm fixture || return 1
  git -C "$w/repo" update-ref refs/remotes/origin/main HEAD
}
fixture_repo || fail "fixture repo"

cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
run() { printf '{"id":%s,"run_attempt":1,"created_at":"2026-10-0%sT01:00:00Z","head_repository":{"full_name":"o/r"},"repository":{"full_name":"o/r"}}' "$1" "$2"; }
arts() { printf '[{"artifacts":[{"id":%s0,"name":"slow-tests-shard1-attempt1"},{"id":%s1,"name":"shell-unit-manifest-ubuntu-latest-shard1"}]}]\n' "$1" "$1"; }
zipped() { python3 -I -c 'import sys, zipfile; z = zipfile.ZipFile(sys.stdout.buffer, "w"); z.writestr(sys.argv[1], sys.stdin.read()); z.close()' "$1"; }
url="$2"
[ "$2" != --paginate ] || url="$4"
case "$url" in
  *created=2026-10-05*) echo "[{\"workflow_runs\":[$(run 101 5)]}]" ;;
  *created=2026-10-06*) echo "[{\"workflow_runs\":[$(run 102 6)]}]" ;;
  *created=*) echo '[{"workflow_runs":[]}]' ;;
  */runs/101/*) arts 101 ;;
  */runs/102/*) arts 102 ;;
  */artifacts/*0/zip)
    id="${url%0/zip}"
    printf 'suite\tscripts/test-a.sh\t%s\t600\nsuite\tscripts/test-a.sh;echo INJECTED\t900\t9\n' "$((${id##*/} + 600))" | zipped slow-tests.tsv ;;
  */artifacts/*1/zip) echo 'ran 0 scripts/test-a.sh' | zipped manifest-shard1.txt ;;
  *) exit 1 ;;
esac
STUB
cat > "$w/bin/jira" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  list) exit 0 ;;
  create)
    echo "$*" >> "$EV/creates"
    while [ $# -gt 0 ]; do [ "$1" != --desc-file ] || cp "$2" "$EV/body" || exit 1; shift; done
    echo "Created ACME-1" ;;
  *) exit 9 ;;
esac
STUB
chmod +x "$w/bin/gh" "$w/bin/jira" || fail "fixture stubs"

collect() {
  rc=0
  HOME="$w" HIMMEL_TMP_ROOT="$w/disk" EV="$w" JIRA_PROJECT_KEY="ACME" FAILURE_ROUTER_NOTIFY_CMD=true \
    CADENCE_ALERT_DEDUPE_DIR="$w/alerts" CADENCE_ALERT_STREAK_DIR="$w/streak" \
    python3 "$src/scripts/eval/worker-digest/slow_tests.py" collect "$1" --repo "$w/repo" --state "$w/state.json" \
    --now 2026-10-07T06:00:00Z --gh-bin "$w/bin/gh" --jira-bin "$w/bin/jira" > "$w/out" 2>&1 || rc=$?
  cat "$w/out"
  echo "exit $rc"
}
creates() { if [ -f "$w/creates" ]; then grep -c '^create ' "$w/creates"; else echo 0; fi; }

echo "a dry run over two runs of one slow file, each with one forged line beside the record"
collect --dry-run
{ [ "$rc" -eq 0 ] && [ "$(creates)" -eq 0 ] && grep -q 'would file slow/test-a.sh: slowest 702 s, cap 600 s, runs 2' "$w/out"; } || fail "the dry run did not name the file and its numbers (exit $rc)"

echo "the live call"
collect --live
{ [ "$rc" -eq 0 ] && [ "$(creates)" -eq 1 ]; } || fail "no single ticket (exit $rc, $(creates) filed)"
echo "the body that leaves the computer:"
cat "$w/body" || fail "no body was sent"
grep -q '^- class: slow/test-a.sh$' "$w/body" || fail "the body does not name the file"
grep -q INJECTED "$w/body" && fail "record text reached the ticket"

echo "the next live call"
collect --live
{ [ "$rc" -eq 0 ] && [ "$(creates)" -eq 1 ]; } || fail "the next call filed again (exit $rc)"
echo "EVIDENCE-CLAIM holds"
exit 0
