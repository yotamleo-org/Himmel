#!/usr/bin/env bash
# evidence: worker-pr-open.sh refuses to update an open pull request with a body whose coverage line has no marker, names the line, and still updates it with a sound body.
# verify: fix
# mutate: scripts/lanes/worker-pr-open.sh::update_body_check || exit 1
# not-shown: GitHub (https://cli.github.com/); gh is a stand-in that records its arguments, and no pull request is changed.
set -u

ROOT="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-11848.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" GIT_CONFIG_NOSYSTEM=1 GH_LOG="$w/gh.log" HANDOVER_DIR="$w/handovers"
unset HIMMEL_REPO HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC GH_REPO GH_HOST HIMMEL_WORKER_SESSION_DOC WORKER_SESSION_DOC
mkdir -p "$HOME" "$HANDOVER_DIR" "$w/repo/scripts/cr" || setup "no fixture directories"
cat > "$w/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$1 ${2:-} ${3:-}" >> "$GH_LOG"
case "$* " in
    *"pr list"*"--state open"*) echo 42 ;;
    *"pr view"*) echo 'fix(x): [ACME-1] a title' ;;
    *"repo view"*) echo owner/repo ;;
esac
STUB
chmod +x "$w/gh" || setup "no gh stand-in"

git init -q --bare "$w/origin.git" || setup "no origin"
cd "$w/repo" || setup "no fixture repo"
g() { git -c user.email=evidence -c user.name=t -c commit.gpgsign=false "$@" >/dev/null 2>&1; }
echo 'exit 0' > scripts/cr/pr-check-prepublish.sh
if ! { g init -b main && g remote add origin "$w/origin.git" && g add -A && g commit -m base && g push origin main; }; then setup "no base commit"; fi
echo 'echo hi' > code.sh
if ! { g checkout -b fix/acme-1 && g add -A && g commit -m change && g push -u origin fix/acme-1; }; then setup "no change commit"; fi
echo 'fix(x): [ACME-1] a title' > "$w/title"

update() {
    printf '## User summary\nWorkers can read what this pull request changes for them.\n\n## Ticket coverage\n%s\n\nRED -> GREEN: the new row failed before and passes now\n' "$1" > "$w/body"
    : > "$GH_LOG"
    rc=0
    FORGE=github CR_APP=0 GH_CMD="$w/gh" JIRA_PROJECT_KEY="ACME" bash "$ROOT/scripts/lanes/worker-pr-open.sh" "$w/title" "$w/body" > "$w/out" 2>&1 || rc=$?
    edits=$(grep -c '^pr edit 42' "$GH_LOG")
}

update '- the ask: done'
[ "$rc:$edits" = 0:1 ] || setup "a sound body was not published (exit $rc, edits $edits): $(tail -n 1 "$w/out")"
echo "sound body: updated"
update '- the ask, with no marker'
echo "body with an unmarked coverage line: exit $rc, edits $edits"
[ "$rc:$edits" = 1:0 ] || fail "the body with an unmarked coverage line was published"
grep -Fx 'Invalid Ticket coverage line: - the ask, with no marker' "$w/out" || fail "the refusal does not name the line"
echo "EVIDENCE-CLAIM holds"
