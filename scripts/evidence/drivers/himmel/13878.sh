#!/usr/bin/env bash
# verify: fix
# mutate: scripts/lib/go-gate.sh::mv -f "$import_tmp" "$target" || exit 2
# evidence: a plain chief approval of a pull request (https://docs.github.com/en/pull-requests) is refused when a signed judge NO-GO was recorded for its branch, and is written when no such record exists
# not-shown: a live pull request and the merge after it (https://cli.github.com/manual/gh_pr_merge), and macOS
set -uo pipefail
cd "${EVIDENCE_REPO:-.}" || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }
[ -e .git ] || { git init -q && git add -A && git -c user.name=evidence -c user.email=evidence@invalid commit -qm tree; } || { echo "EVIDENCE-CLAIM fails: cannot make a throwaway repo"; exit 1; }
export KP=HIMMEL
export HIMMEL_TMP_ROOT="${TMPDIR:?}/himmel_tmp"
# shellcheck source=/dev/null
. "$PWD/scripts/handover/chief-kit/testlib-go.sh" >/dev/null || { echo "EVIDENCE-CLAIM fails: no fixture"; exit 1; }

mkdir -p "$GO_TMP/br-bin" || exit 2
cat > "$GO_TMP/br-bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    "pr view "*"--json headRefName,isCrossRepository") printf '{"headRefName":"feat/refused","isCrossRepository":false}\n'; exit 0 ;;
esac
PATH=${PATH//"${0%/*}:"/} exec "$BR_NEXT" "$@"
STUB
chmod +x "$GO_TMP/br-bin/gh" || exit 2
export BR_NEXT="$GO_TMP/ready-bin/gh" PATH="$GO_TMP/br-bin:$PATH"

approve() {
    rc=0
    out=$(HANDOVER_DIR="$1" bash "$SCRIPT" --no-deliver --contract yes 77 "$SHA" 2>&1) || rc=$?
    shown=${out//"$SHA"/<head>}
    printf '%s -> exit %s\n%s\n' "$2" "$rc" "${shown//"$GO_TMP"/<tmp>}"
}

d="$GO_TMP/refused/$VSCOPE/verdicts/brn"
mkdir -p "$GO_TMP/clean/$VSCOPE/verdicts" "$d"
approve "$GO_TMP/clean" "no branch record"
[ "$rc" = 0 ] || { echo "EVIDENCE-CLAIM fails: a branch without a record is not approved"; exit 1; }

f="$d/judge.md"
# shellcheck disable=SC2016
printf '# VERDICT brn - judge\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\nbranch: feat/refused\nmodel: claude-opus-5-6\neffort: high\n\nreason\n' "$SHA" > "$f"
vsign brn "$f" || exit 2
approve "$GO_TMP/refused" "a NO-GO recorded for the branch"
[ "$rc" = 10 ] || { echo "EVIDENCE-CLAIM fails: wanted exit 10 for a refused branch, got $rc"; exit 1; }
case "$out" in *"verdict brn holds a NO-GO"*) ;; *) echo "EVIDENCE-CLAIM fails: the refusal is not the branch's NO-GO"; exit 1 ;; esac
[ ! -e "$GO_TMP/refused/.locks/go/77.$SHA" ] || { echo "EVIDENCE-CLAIM fails: a GO file was written"; exit 1; }
echo "EVIDENCE-CLAIM holds"
