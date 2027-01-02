#!/usr/bin/env bash
# evidence: with a stub in place of snyk, a mark counts only when the finding's id, rule and file all match it, so an id that moved to another finding is untriaged and the summary names what the row holds.
# verify: fix
# not-shown: a live Snyk scan
# mutate: scripts/security/snyk-triage.py::if (row[2], row[3]) != (rule, path):
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
sec="$PWD/scripts/security"
[ -f "$sec/snyk-scan.sh" ] || fail "no scan script at this ref"

w="$(mktemp -d "${TMPDIR:?}/scan-mark.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
mkdir -p "$HOME" "$w/repo"
printf '{}\n' >"$w/repo/package.json"
printf '{}\n' >"$w/repo/package-lock.json"
{ git init -q "$w/repo" && git -C "$w/repo" add -A &&
    git -C "$w/repo" -c user.name=t -c user.email=t@t commit -q -m fixture; } >/dev/null 2>&1 || fail "no fixture repository"

cat >"$w/snyk" <<'SH'
#!/usr/bin/env bash
case "$1" in
    whoami) exit 0 ;;
    test) cat "$STUB_OS"; exit 0 ;;
    code) cat "$STUB_CODE"; exit 1 ;;
esac
exit 2
SH
chmod +x "$w/snyk"
id=finding-1
jq --arg id "$id" '.runs[0].results[0].fingerprints = {identity: $id}' "$sec/fixtures/snyk-code-high.json" >"$w/code.json" 2>/dev/null || fail "no finding"
export SNYK_BIN="$w/snyk" STUB_OS="$sec/fixtures/snyk-os-clean.json" STUB_CODE="$w/code.json"
export SNYK_SCAN_STATE_DIR="$w/state" SNYK_SCAN_TRIAGE="$w/triage.tsv"

scan() {
    printf '%s\tfalse-positive\t%s\t%s\ta reason\n' "$id" "$1" "$2" >"$SNYK_SCAN_TRIAGE"
    rm -rf "$w/out" "$SNYK_SCAN_STATE_DIR"
    bash "$sec/snyk-scan.sh" --repo "$w/repo" --out-dir "$w/out" --date 2026-10-23 >/dev/null 2>&1
    rc=$?
    echo "   exit $rc"
}

echo "1. a triage row for the finding's id, rule and file"
scan javascript/DOMXSS app.js
[ "$rc" -eq 0 ] || fail "a matching row did not count"

echo "2. the same id, the row names another file"
scan javascript/DOMXSS other.js
[ "$rc" -eq 1 ] || fail "a moved id was counted as triaged"
grep -qF "its triage row names javascript/DOMXSS in other.js" "$w/out/2026-10-23.summary.md" || fail "the summary did not name what the row holds"
echo "   the summary names the file the row holds"

echo "3. the same id, the row names another rule"
scan javascript/reDOS app.js
[ "$rc" -eq 1 ] || fail "a changed rule was counted as triaged"

echo "EVIDENCE-CLAIM holds"
