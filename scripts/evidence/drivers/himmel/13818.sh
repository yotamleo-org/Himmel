#!/usr/bin/env bash
# evidence: When the merge commit of a pull request cannot be read, the request for a fresh CI run stops with a message and leaves the pull request open.
# verify: fix
# mutate: scripts/handover/chief-kit/fresh-ci.sh::err "cannot read merge commit $mc"
# not-shown: the real service (https://docs.github.com/en/rest); gh is a stand-in here
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tool="$PWD/scripts/handover/chief-kit/fresh-ci.sh"
[ -f "$tool" ] || fail "the command is absent at this ref"
tmp="$(mktemp -d "${TMPDIR:?}/fresh-13818.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" "$tmp/root" "$tmp/config"
: > "$tmp/root/.env"
: > "$tmp/calls"
export GH_READ_ENV_ROOT="$tmp/root" HIMMEL_SECRETS_KEYRING=off HIMMEL_CONFIG_DIR="$tmp/config" HIMMEL_QUOTA_DIR="$tmp/config"
unset GH_TOKEN GITHUB_TOKEN CREDENTIALS_DIRECTORY

cat > "$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$CALLS"
filter=""; prev=""
for a in "$@"; do [ "$prev" != --jq ] || filter=$a; prev=$a; done
out() { if [ -n "$filter" ]; then jq -r "$filter"; else cat; fi; }
case "$*" in
    'pr view '*) echo '{"state":"OPEN","headRefOid":"3333","baseRefName":"main","autoMergeRequest":null,"mergeable":"MERGEABLE","potentialMergeCommit":{"oid":"aaaa"},"url":"https://github.com/o/r/pull/7"}' | out ;;
    'pr close '*|'pr reopen '*) ;;
    *git/ref/heads/main*) echo '{"object":{"sha":"2222"}}' | out ;;
    *git/commits/aaaa*) exit 1 ;;
    */commits/2222*) echo '{"commit":{"committer":{"date":"2030-01-02T00:00:00Z"}}}' | out ;;
    */actions/runs*) echo '{"workflow_runs":[]}' | out ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$tmp/bin/gh" || fail "no stand-in for gh"

out="$(PATH="$tmp/bin:$PATH" CALLS="$tmp/calls" FRESH_CI_WAIT=0 FRESH_CI_TRIES=3 bash "$tool" 7 2>&1)"
rc=$?
closes="$(grep -c '^pr close' "$tmp/calls")"
printf '%s\n' "$out"
echo "exit $rc, times the pull request was closed: $closes"
[ "$closes" = 0 ] || fail "the pull request was closed although its merge commit could not be read"
[ "$rc" = 1 ] || fail "the command did not stop with exit 1"
printf '%s\n' "$out" | grep -qF 'cannot read merge commit aaaa' || fail "the message does not name the merge commit"
echo "EVIDENCE-CLAIM holds"
