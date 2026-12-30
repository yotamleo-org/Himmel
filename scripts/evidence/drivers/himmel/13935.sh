#!/usr/bin/env bash
# verify: fix
# evidence: a review started through a link to the Codex program runs every trial call and the review on the program itself.
# mutate: scripts/codex/dispatch-codex-exec.sh::[ ! "$(command -v "$CODEX")" -ef "$REVIEW_NATIVE_DIR/codex" ] || CODEX="$REVIEW_NATIVE_DIR/codex"
# not-shown: the real Codex program and its sandbox (https://github.com/openai/codex), replaced by a made-up program, and a start on macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-13935.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
w="$(cd -P "$w" && pwd -P)" || fail "no scratch directory"
mkdir -p "$w/real/bin" "$w/link" "$w/scratch" "$w/jobs" "$w/home" "$w/codex-home"
cat > "$w/real/bin/codex" <<'EOF'
#!/usr/bin/env bash
printf '%s\t%s\n' "$0" "$1" >> "$STARTED"
case "${1-}" in
    --version) echo "codex-cli 9.9.9" ;;
    sandbox)
        shift 2
        case "$*" in
            true | "cat "*probe-control) "$@" ;;
            *) exit 1 ;;
        esac ;;
    exec) cat > /dev/null; printf '%s\n' '## Critical Issues (0 found)' '## Important Issues (0 found)' '## Suggestions (0 found)' ;;
esac
EOF
{ chmod +x "$w/real/bin/codex" && ln -s ../real/bin/codex "$w/link/codex"; } || fail "no made-up codex"
printf "#!/bin/sh\nexit 0\n" > "$w/reap"; chmod +x "$w/reap"

rc=0
STARTED="$w/started" HOME="$w/home" CODEX_HOME="$w/codex-home" CODEX_BIN="$w/link/codex" CODEX_JOBS_DIR="$w/jobs" \
    CODEX_REAP_HELPER="$w/reap" HIMMEL_FLOW_RUNS_LEDGER="$w/ledger.jsonl" \
    bash "$ROOT/scripts/codex/dispatch-codex-exec.sh" --review-scratch "$w/scratch" --stdin-brief < /dev/null > /dev/null 2>&1 || rc=$?
echo "exit $rc"
[ "$rc" -eq 0 ] || fail "the review did not run"
[ -s "$w/started" ] || fail "no launches recorded"
real=0 other=0 reviews=0
while IFS=$'\t' read -r program subcommand; do
    if [ "$program" = "$w/real/bin/codex" ]; then real=$((real + 1)); else other=$((other + 1)); fi
    if [ "$subcommand" = exec ]; then reviews=$((reviews + 1)); fi
done < "$w/started"
echo "real program $real, other paths $other, reviews $reviews"
[ "$reviews" -eq 1 ] || fail "expected one review"
[ "$real" -gt 0 ] && [ "$other" -eq 0 ] || fail "something started codex through the link"
echo "EVIDENCE-CLAIM holds"
