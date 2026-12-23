#!/usr/bin/env bash
# evidence: pr-stall.sh reports a mergeable PR with a failed check, tells a named chief about it, and the plain suite listing over 50 names --plan.
# verify: fix
# mutate: scripts/handover/chief-kit/pr-stall.sh::then ["failing",
# not-shown: a live GitHub read (https://cli.github.com/manual/gh_pr_list), a real inbox send, the tick and waiter, and macOS
set -u

tree=$PWD
w="$(mktemp -d "${TMPDIR:?}/ev-13227.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" HIMMEL_IMPACTED_MEMO=0 HIMMEL_QUOTA_DIR="$w/quota" XDG_RUNTIME_DIR="$w/run"
export HIMMEL_SECRETS_KEYRING=off GH_READ_ENV_ROOT="$w/envroot"
unset GH_TOKEN GITHUB_TOKEN CREDENTIALS_DIRECTORY
mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$w/bin" "$w/envroot"
: > "$w/envroot/.env"

[ -f "$tree/scripts/handover/chief-kit/pr-stall.sh" ] || { echo "EVIDENCE-CLAIM fails: run this driver from the repository root"; exit 1; }

cat > "$w/pr.json" <<'JSON'
[{"number":42,"headRefName":"feat/x","headRefOid":"abcdef0123456789","mergeable":"MERGEABLE","mergeStateStatus":"UNSTABLE",
"updatedAt":"2026-10-17T01:00:00Z","createdAt":"2026-10-17T00:00:00Z",
"statusCheckRollup":[{"__typename":"CheckRun","workflowName":"CI","name":"lint","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-10-17T00:10:00Z"}]}]
JSON
cat > "$w/bin/gh" <<STUB
#!/usr/bin/env bash
case "\$1 \$2" in "pr list") cat "$w/pr.json" ;; "run list") echo '[]' ;; *) exit 1 ;; esac
STUB
cat > "$w/send" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$w/sent"
STUB
chmod +x "$w/bin/gh" "$w/send"
: > "$w/sent"

bad=""
echo "1. a mergeable PR with a failed check"
out="$(PATH="$w/bin:$PATH" PR_STALL_NOW=2026-10-17T01:10:00Z PR_STALL_INBOX_SEND="$w/send" \
    bash "$tree/scripts/handover/chief-kit/pr-stall.sh" --repo o/r --notify --chief chief-x 2>&1)"
printf '%s\n' "$out" | sed 's|^|   |'
printf '%s\n' "$out" | grep -q '^STALL 42 failing ' || bad="$bad failing-row"
grep -q '^chief-x PR 42 ' "$w/sent" || bad="$bad chief-message"

echo "2. a plain listing of 51 suites"
r="$w/repo"
mkdir -p "$r/scripts"
g() { git -C "$r" -c user.email=evidence-driver -c user.name=ev -c core.hooksPath=/dev/null "$@"; }
git -C "$r" init -q
echo '# t' > "$r/scripts/many-target.sh"
i=0
# shellcheck disable=SC2016
while [ "$i" -lt 51 ]; do
    i=$((i + 1))
    echo 'bash "$d/many-target.sh"' > "$r/scripts/test-many-$i.sh"
done
g add -A; g commit -qm base
echo '# x' >> "$r/scripts/many-target.sh"
g commit -qam change
(cd "$r" && bash "$tree/scripts/cr/impacted-suites.sh" 'HEAD~1..HEAD' > "$w/list" 2> "$w/err")
rc=$?
n=$(wc -l < "$w/list" | tr -d ' ')
echo "   exit $rc, $n names"
sed 's|^|   |' "$w/err"
{ [ "$rc" -eq 0 ] && [ "$n" -eq 51 ] && grep -Fq -- '--plan HEAD~1..HEAD' "$w/err"; } || bad="$bad plan-hint"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
