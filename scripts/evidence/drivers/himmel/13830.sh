#!/usr/bin/env bash
# evidence: a review round starts the local CodeRabbit review by itself and prints its serious points as advice after the panel report, with the round's exit unchanged
# verify: feature
# mutate: scripts/cr/panel-first-pass.sh::    cr_start
# not-shown: the real CodeRabbit command line (https://docs.coderabbit.ai/cli) and the real critic panel (stand-ins answer here), the deadline, the packet of pr-check-collect.sh, and macOS
set -u
export HIMMEL_SECRETS_KEYRING=off

ROOT="${EVIDENCE_REPO:-$PWD}"
no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
work="$(mktemp -d "${TMPDIR:?}/ev-13830.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CR_LEDGER CR_PROFILE HIMMEL_SESSION_LANE HIMMEL_CR_CODERABBIT_DEADLINE_SECS

mkdir -p "$work/anchor" "$work/bin" "$work/scratch-user" "$work/repo" || setup "no folders"
cp -R "$ROOT/scripts" "$work/anchor/" || setup "cannot copy the scripts"
cat > "$work/anchor/scripts/cr/critic-panel.sh" <<'PANEL'
#!/usr/bin/env bash
cat >/dev/null
echo "panel report line"
PANEL
cat > "$work/anchor/scripts/cr/coderabbit-local.mjs" <<'TOOL'
import { execFileSync } from 'node:child_process';
const head = execFileSync('git', ['rev-parse', 'HEAD']).toString().trim();
process.stdout.write(`${JSON.stringify({ outcome: 'completed', head, base: process.argv[3], findings: [{ severity: 'major', fileName: 'f.txt', startLine: 2, title: 'planted point' }] })}\n`);
TOOL
cat > "$work/bin/gh" <<'GH'
#!/usr/bin/env bash
case "${2:-}" in
    'repos/{owner}/{repo}') echo main ;;
    repos/*/compare/*) echo ahead ;;
    *) exit 1 ;;
esac
GH
chmod +x "$work/bin/gh" "$work/anchor/scripts/cr/critic-panel.sh" || setup "no stand-ins"

export HOME="$work/scratch-user" HIMMEL_POLICY_FOLLOWS_HOME=1 PATH="$work/bin:$PATH" HIMMEL_REPO="$work/anchor" HIMMEL_CEILINGS_LEDGER="$work/ceilings.tsv"
cd "$work/repo" || setup "no demo repository"
export GIT_AUTHOR_NAME=demo GIT_AUTHOR_EMAIL=demo GIT_COMMITTER_NAME=demo GIT_COMMITTER_EMAIL=demo
git init -q -b main || setup "no demo repository"
echo base > f.txt || setup "no file"
git add f.txt || setup "cannot stage"
git commit -qm base || setup "no base commit"
git checkout -qb feature || setup "no branch"
echo change >> f.txt || setup "no change"
git commit -qam change || setup "no change commit"
head="$(git rev-parse HEAD)" || setup "no head"

rc=0
out="$(bash "$work/anchor/scripts/cr/panel-first-pass.sh" --head "$head" --branch feature 2>"$work/err")" || rc=$?
printf '%s\n' "$out"
[ "$rc" = 0 ] || { tail -n 5 "$work/err"; no "the round did not end with exit 0"; }
case "$out" in *"coderabbit-local: reviewed at $head: 1 findings"*) ;; *) no "the round did not report a review at its head" ;; esac
case "$out" in *'panel report line'*'## CodeRabbit (advice)'*'- major f.txt:2 planted point'*) ;; *) no "the advice does not stand after the panel report" ;; esac
echo "EVIDENCE-CLAIM holds"
