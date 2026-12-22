#!/usr/bin/env bash
# test-judge-heredoc.sh - judge_heredoc_write_ok passes one quoted `cat > <judge scratch>.md <<'TAG'` heredoc and
# nothing else. Usage: bash scripts/lib/test-judge-heredoc.sh. bash 3.2+.
# Promise: a heredoc outside the judge scratch roots, or with anything chained, never skips the Bash text guards.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd -P)
LIB="$HERE/judge-heredoc.sh"
REPO=$(cd "$HERE/../.." && pwd -P)
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq not on PATH"; exit 1; }

T=$(. "$HERE/himmel-tmp.sh" && himmel_tmp_mkdir judge-heredoc) || { echo "FATAL: cannot make the scratch dir"; exit 1; }
T=$(cd -P "$T" && pwd -P)
U=$(id -u)
LEGACY=$(. "$HERE/himmel-tmp.sh" && himmel_judge_scratch_legacy_root "$U") || { echo "FATAL: no legacy judge root"; exit 1; }
made_legacy=0
LJ=""
cleanup() {
    [ -z "$LJ" ] || rm -rf "$LJ"
    [ "$made_legacy" = 0 ] || rmdir "$LEGACY" 2>/dev/null
    rm -rf "$T"
}
trap cleanup EXIT
export HIMMEL_TMP_ROOT="$T/disk"
mkdir -m 700 "$T/disk" "$T/disk/claude-$U" "$T/outside" || { echo "FATAL: cannot create fixture roots"; exit 1; }
ROOT="$T/disk/claude-$U"
mkdir -m 700 "$ROOT/j9301" "$ROOT/j9301/deep"
JD="$ROOT/j9301"
if [ ! -d "$LEGACY" ]; then
    mkdir -m 700 "$LEGACY" && made_legacy=1
fi
LJ=$(mktemp -d "$LEGACY/j9302.XXXXXX") || { echo "FATAL: no legacy-root fixture dir"; exit 1; }

# shellcheck source=judge-heredoc.sh
. "$LIB"

pass=0
fail=0
NL=$'\n'
BODY="Checked scripts/handover/chief-kit/go.sh:40 and scripts/cr/review-round.sh:2929.${NL}go.sh refuses under HIMMEL_CONSOLE_LEG=1; HIMMEL_CONSOLE_LEG=1 bash scripts/handover/merge-on-green.sh is the chief's.${NL}arm-resume.sh is untouched; \$(bash scripts/handover/merge-on-green.sh) is quoted data."
ok_case() {
    if judge_heredoc_write_ok "$2"; then pass=$((pass + 1)); echo "PASS $1"; else fail=$((fail + 1)); echo "FAIL $1: want 0, got non-zero"; fi
}
no_case() {
    if judge_heredoc_write_ok "$2"; then fail=$((fail + 1)); echo "FAIL $1: want non-zero, got 0"; else pass=$((pass + 1)); echo "PASS $1"; fi
}

echo "=== A: the evidence shape passes"
ok_case A1-disk-root "cat > $JD/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
ok_case A2-tag-first "cat <<'EOF' > $JD/evidence.md${NL}${BODY}${NL}EOF"
ok_case A3-trailing-empty-lines "cat > $JD/evidence.md <<'EOF'${NL}${BODY}${NL}EOF${NL}${NL}"
ok_case A4-txt-deep "cat >$JD/deep/notes.txt <<'EV_1'${NL}${BODY}${NL}EV_1"
ok_case A5-legacy-root "cat > $LJ/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
printf 'old\n' > "$JD/old.md"
ok_case A6-overwrite-regular-file "cat > $JD/old.md <<'EOF'${NL}${BODY}${NL}EOF"
ok_case A7-tag-text-inside-a-line "cat > $JD/evidence.md <<'EOF'${NL}not EOF here${NL} EOF${NL}EOF"

echo "=== D: anything else is refused"
no_case D1-unquoted-tag "cat > $JD/evidence.md <<EOF${NL}${BODY}${NL}EOF"
no_case D2-double-quoted-tag "cat > $JD/evidence.md <<\"EOF\"${NL}${BODY}${NL}EOF"
no_case D3-chained-and "cat > $JD/evidence.md <<'EOF' && bash scripts/handover/chief-kit/go.sh 1 abc${NL}${BODY}${NL}EOF"
no_case D4-command-after-terminator "cat > $JD/evidence.md <<'EOF'${NL}${BODY}${NL}EOF${NL}HIMMEL_CONSOLE_LEG=1 bash scripts/handover/merge-on-green.sh"
no_case D5-semicolon "cat > $JD/evidence.md <<'EOF'; bash $JD/evidence.md${NL}${BODY}${NL}EOF"
no_case D6-pipe "cat <<'EOF' | bash${NL}${BODY}${NL}EOF"
no_case D7-outside-root "cat > $T/outside/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
no_case D7b-repo-file "cat > $REPO/docs/glossary.md <<'EOF'${NL}${BODY}${NL}EOF"
no_case D8-dotdot "cat > $JD/../../../outside/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
no_case D9-sh-suffix "cat > $JD/evidence.sh <<'EOF'${NL}${BODY}${NL}EOF"
ln -s "$T/outside/target.md" "$JD/link.md" || { echo "FATAL: cannot make the symlink fixture"; exit 1; }
no_case D10-symlink-target "cat > $JD/link.md <<'EOF'${NL}${BODY}${NL}EOF"
printf 'x\n' > "$T/outside/hard.md"
ln "$T/outside/hard.md" "$JD/hard.md" || { echo "FATAL: cannot make the hard-link fixture"; exit 1; }
no_case D11-hard-link "cat > $JD/hard.md <<'EOF'${NL}${BODY}${NL}EOF"
ln -s "$T/outside" "$JD/out" || { echo "FATAL: cannot make the symlinked-dir fixture"; exit 1; }
no_case D12-symlinked-dir "cat > $JD/out/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
no_case D13-no-terminator "cat > $JD/evidence.md <<'EOF'${NL}${BODY}"
no_case D14-carriage-return "cat > $JD/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"$'\r'
no_case D15-dash-heredoc "cat > $JD/evidence.md <<-'EOF'${NL}${BODY}${NL}EOF"
no_case D16-variable-path "cat > \$D/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
no_case D17-append "cat >> $JD/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
no_case D18-missing-dir "cat > $JD/nodir/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
no_case D19-not-cat "bash > $JD/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
no_case D20-wrapped-cat "command cat > $JD/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
no_case D21-leading-space " cat > $JD/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
mkdir -m 700 "$T/disk/claude-$((U + 1))"
no_case D22-other-uid-root "cat > $T/disk/claude-$((U + 1))/evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
no_case D23-single-line "cat > $JD/evidence.md <<'EOF'"
no_case D24-two-heredocs "cat > $JD/evidence.md <<'EOF' <<'TWO'${NL}${BODY}${NL}EOF${NL}TWO"
no_case D25-relative-path "cat > evidence.md <<'EOF'${NL}${BODY}${NL}EOF"
no_case D26-trailing-comment "cat > $JD/evidence.md <<'EOF' # c${NL}${BODY}${NL}EOF"

printf 'test-judge-heredoc: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
