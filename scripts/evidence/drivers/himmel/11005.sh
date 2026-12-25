#!/usr/bin/env bash
# evidence: after opening a pull request, worker-pr-open.sh prints the row.sh ready NUMBER and exit 9 fallback hint on stderr while leaving its PR stdout line byte-for-byte unchanged
# verify: feature
# mutate: scripts/lanes/worker-pr-open.sh::row.sh ready
# not-shown: live GitHub PR creation and CI completion on a real remote (https://cli.github.com)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC GH_REPO GH_HOST HIMMEL_WORKER_SESSION_DOC WORKER_SESSION_DOC
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
sut="$PWD/scripts/lanes/worker-pr-open.sh"
[ -f "$sut" ] || { echo "setup: missing $sut"; exit 2; }
# shellcheck source=/dev/null
. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/home" || fail "cannot create home"
bare="$w/origin.git"
repo="$w/repo"
git init -q --bare "$bare" || fail "git init bare"
git init -q -b main "$repo" 2>/dev/null || { git init -q "$repo" && git -C "$repo" checkout -q -b main; } || fail "git init repo"
git -C "$repo" config user.email test@example.invalid
git -C "$repo" config user.name test
git -C "$repo" remote add origin "$bare"
printf 'base\n' > "$repo/f"
git -C "$repo" add f || fail "add base"
git -C "$repo" commit -qm base || fail "base commit"
git -C "$repo" push -q origin main || fail "push main"
git -C "$repo" checkout -q -b feat/acme-3031-ready-hint || fail "branch"
printf 'change\n' > "$repo/f"
git -C "$repo" add f || fail "add change"
git -C "$repo" commit -qm change || fail "change commit"
git -C "$repo" push -q -u origin feat/acme-3031-ready-hint || fail "push branch"
head_sha="$(git -C "$repo" rev-parse HEAD)" || fail "head sha"

printf '{"kind":"avail","ts":"2026-10-25T00:00:00Z","branch":"feat/acme-3031-ready-hint","head":"%s","model":"codex","status":"ok","artifact":"diff","perspective":"off"}\n' \
    "$head_sha" > "$repo/.git/cr-critic-scores.jsonl"

printf 'feat(lanes): [ACME-3031] print row ready hint\n' > "$w/title.txt"
printf '## User summary\nBuilders see the row.sh ready command after opening a PR.\n\n## Ticket coverage\n- the ask: done\n' > "$w/body.txt"

cat > "$w/gh-stub.sh" <<'STUB'
#!/usr/bin/env bash
case "$* " in
    *"pr list"*"--state open"*) ;;
    *"pr create"*) echo "https://github.com/owner/repo/pull/9" ;;
    *) echo "stub: unhandled gh args: $*" >&2; exit 99 ;;
esac
STUB
chmod +x "$w/gh-stub.sh" || fail "chmod stub"

rc=0
(
    cd "$repo" || exit 99
    HOME="$w/home" FORGE=github CR_APP=0 GH_CMD="$w/gh-stub.sh" \
        JIRA_PROJECT_KEY=ACME WORKER_SESSION_JIRA_STATUS=0 \
        bash "$sut" "$w/title.txt" "$w/body.txt"
) > "$w/out.txt" 2> "$w/err.txt" || rc=$?

out="$(cat "$w/out.txt")"
err="$(cat "$w/err.txt")"
echo "exit: $rc"
echo "stdout: $out"
echo "stderr:"
printf '%s\n' "$err"

[ "$rc" -eq 0 ] || fail "worker-pr-open.sh exited $rc"
want="PR 9 https://github.com/owner/repo/pull/9 $head_sha"
[ "$out" = "$want" ] || fail "stdout changed: expected '$want', got '$out'"
case "$err" in
    *"row.sh ready 9"*) ;;
    *) fail "stderr did not name row.sh ready 9" ;;
esac
case "$err" in
    *"exit 9"*) ;;
    *) fail "stderr did not name the exit 9 fallback" ;;
esac

echo "EVIDENCE-CLAIM holds"
