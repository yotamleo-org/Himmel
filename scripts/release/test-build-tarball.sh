#!/usr/bin/env bash
# test-build-tarball.sh -- Hermetic (no network, no VM):
# drives scripts/release/build-tarball.sh against a throwaway git fixture and
# asserts .github/workflows/release.yml would publish BOTH assets.
# shellcheck disable=SC2015  # A && pass || fail is the intentional test-assert idiom (pass/fail echo, always rc 0)
set -uo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD="$ROOT/scripts/release/build-tarball.sh"
WORKFLOW="$ROOT/.github/workflows/release.yml"
# shellcheck source=../lib/timeout-bin.sh
. "$ROOT/scripts/lib/timeout-bin.sh" 2>/dev/null

pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS  $1"; }
bad() { fail=$((fail+1)); echo "FAIL  $1"; [ -n "${2:-}" ] && printf '      %s\n' "$2"; }
check() {
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$label"; else bad "$label"; fi
}
check_not() {
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then bad "$label (expected failure, got success)"; else ok "$label"; fi
}

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
tmp="$(mktemp -d "${TMPDIR:-/tmp}/himmel-buildtb-test.XXXXXX")" || { echo "cannot create a scratch dir" >&2; exit 1; }
trap 'rm -rf "$tmp"; [ -z "${srv:-}" ] || kill "$srv" 2>/dev/null' EXIT

python3 - "$tmp/port" <<'PY' &
import socket, sys
s = socket.socket(); s.bind(('127.0.0.1', 0)); s.listen(16)
open(sys.argv[1], 'w').write(str(s.getsockname()[1]))
held = []
while True:
    held.append(s.accept()[0])
PY
srv=$!
for _ in $(seq 1 50); do [ -s "$tmp/port" ] && break; sleep 0.1; done
[ -s "$tmp/port" ] || { echo "FAIL  silent registry did not start"; exit 1; }
port="$(cat "$tmp/port")"
export npm_config_registry="http://127.0.0.1:$port/" npm_config_fetch_retries=0 npm_config_fetch_timeout=5000

fx="$tmp/fx"
mkdir -p "$fx/scripts/jira" "$fx/scripts/fxdep" "$fx/scripts/lib" "$fx/archive/old"
echo "1.2.3" > "$fx/VERSION"
printf '#!/usr/bin/env bash\necho hello\n' > "$fx/scripts/lib/hello.sh"
printf '#!/usr/bin/env bash\necho archived\n' > "$fx/archive/old/feature.sh"
cat > "$fx/scripts/jira/package.json" <<'EOF'
{
  "name": "fx-jira",
  "version": "0.0.0",
  "dependencies": { "fx-dep": "file:../fxdep" },
  "scripts": { "build": "mkdir -p dist && echo 'console.log(1)' > dist/index.js" }
}
EOF
echo '{ "name": "fx-dep", "version": "0.0.0" }' > "$fx/scripts/fxdep/package.json"
printf 'dist/\nnode_modules/\n' > "$fx/.gitignore"
( cd "$fx/scripts/jira" && npm install --package-lock-only --silent --offline --no-audit --no-fund ) >/dev/null 2>&1
git -C "$fx" init -q .
git -C "$fx" add -A
git -C "$fx" -c user.name=t -c user.email=t@e.co commit -q -m fixture
git -C "$fx" rev-parse HEAD >/dev/null 2>&1 || { echo "FAIL  fixture repo could not be created"; exit 1; }

export RELEASE_NODE_PKGS="scripts/jira"

out="$tmp/out"
bash "$BUILD" --version 1.2.3 --src "$fx" --out "$out" >"$tmp/build.log" 2>&1
rc=$?
[ "$rc" -eq 0 ] && ok "build exits 0" || bad "build exits 0" "rc=$rc: $(tail -3 "$tmp/build.log")"
tgz="$out/himmel-1.2.3-linux.tar.gz"
sum="$tgz.sha256"
check "emits himmel-<v>-linux.tar.gz"        test -s "$tgz"
check "emits himmel-<v>-linux.tar.gz.sha256" test -s "$sum"
check "asset paths are printed on stdout (both)" \
  bash -c "grep -Fq 'himmel-1.2.3-linux.tar.gz' '$tmp/build.log' && grep -Fq 'himmel-1.2.3-linux.tar.gz.sha256' '$tmp/build.log'"

expect="$(cd "$out" && sha256sum himmel-1.2.3-linux.tar.gz)"
[ "$(cat "$sum")" = "$expect" ] && ok ".sha256 is exactly 'sha256sum <bare filename>'" || bad ".sha256 format" "got: $(cat "$sum")"
check "GREEN: matching pair verifies with the adopter one-liner" bash -c "cd '$out' && sha256sum -c himmel-1.2.3-linux.tar.gz.sha256"

if [ -n "$_TIMEOUT_BIN" ]; then
  check "RED: the build does not wait on the registry (no fetch bounds, 20 s cap)" \
    env -u npm_config_fetch_retries -u npm_config_fetch_timeout npm_config_audit=true \
      "$_TIMEOUT_BIN" 20 bash "$BUILD" --version 1.2.5 --src "$fx" --out "$tmp/out-silent"
else
  echo "skip - build does not wait on the registry: no timeout binary"
fi

bad_dir="$tmp/tampered"; mkdir -p "$bad_dir"
cp "$sum" "$bad_dir/"
python3 - "$tgz" "$bad_dir/himmel-1.2.3-linux.tar.gz" <<'PY'
import sys
b = bytearray(open(sys.argv[1], 'rb').read())
b[len(b) // 2] ^= 0xFF
open(sys.argv[2], 'wb').write(b)
PY
check "the flipped-byte copy exists, differs and keeps its size" \
  bash -c "[ -s '$bad_dir/himmel-1.2.3-linux.tar.gz' ] && ! cmp -s '$tgz' '$bad_dir/himmel-1.2.3-linux.tar.gz' && [ \"\$(stat -c %s '$tgz' 2>/dev/null || stat -f %z '$tgz')\" = \"\$(stat -c %s '$bad_dir/himmel-1.2.3-linux.tar.gz' 2>/dev/null || stat -f %z '$bad_dir/himmel-1.2.3-linux.tar.gz')\" ]"
check_not "RED: a tarball with one flipped byte FAILS sha256sum -c" \
  bash -c "cd '$bad_dir' && sha256sum -c himmel-1.2.3-linux.tar.gz.sha256"
wrong_dir="$tmp/wronghash"; mkdir -p "$wrong_dir"
cp "$tgz" "$wrong_dir/"
printf '%s  himmel-1.2.3-linux.tar.gz\n' "$(printf 'not this file' | sha256sum | cut -d' ' -f1)" \
  > "$wrong_dir/himmel-1.2.3-linux.tar.gz.sha256"
check "the wrong-hash case holds the intact tarball" cmp -s "$tgz" "$wrong_dir/himmel-1.2.3-linux.tar.gz"
check_not "RED: an intact tarball vs a wrong published hash FAILS sha256sum -c" \
  bash -c "cd '$wrong_dir' && sha256sum -c himmel-1.2.3-linux.tar.gz.sha256"
trunc_dir="$tmp/trunc"; mkdir -p "$trunc_dir"
cp "$sum" "$trunc_dir/"
head -c 100 "$tgz" > "$trunc_dir/himmel-1.2.3-linux.tar.gz"
check "the truncated copy exists and differs from the original" \
  bash -c "[ -s '$trunc_dir/himmel-1.2.3-linux.tar.gz' ] && ! cmp -s '$tgz' '$trunc_dir/himmel-1.2.3-linux.tar.gz'"
check_not "RED: a truncated tarball FAILS sha256sum -c" \
  bash -c "cd '$trunc_dir' && sha256sum -c himmel-1.2.3-linux.tar.gz.sha256"
check_not "RED: verify-then-extract chain stops before tar on a bad hash" \
  bash -c "cd '$bad_dir' && sha256sum -c himmel-1.2.3-linux.tar.gz.sha256 && tar -xzf himmel-1.2.3-linux.tar.gz -C '$bad_dir'"
[ ! -e "$bad_dir/himmel-1.2.3" ] && ok "RED: nothing was extracted after the failed verify" || bad "extraction happened after a failed verify"

list="$tmp/list.txt"
tar -tzf "$tgz" > "$list"
check "tree sits under one top-level himmel-<v>/ dir" bash -c "! grep -v '^himmel-1.2.3/' '$list' | grep -q ."  # pipefail-ok: the child bash -c does not set pipefail, and the listing is a few KiB
check "carries the tracked tree (VERSION, scripts/lib/hello.sh)" \
  bash -c "grep -Fxq 'himmel-1.2.3/VERSION' '$list' && grep -Fxq 'himmel-1.2.3/scripts/lib/hello.sh' '$list'"
check "GREEN: build-complete -- scripts/jira/dist/index.js is IN the tarball" grep -Fxq 'himmel-1.2.3/scripts/jira/dist/index.js' "$list"
check "GREEN: build-complete -- scripts/jira/node_modules/ is IN the tarball" grep -Eq '^himmel-1.2.3/scripts/jira/node_modules/?$' "$list"
check_not "no .git directory in the tarball" grep -Eq '(^|/)\.git(/|$)' "$list"
check "the archive/ control is tracked in the fixture" bash -c "git -C '$fx' ls-files --error-unmatch archive/old/feature.sh"
check_not "the tracked archive/ tree is NOT in the tarball" grep -Fq 'himmel-1.2.3/archive/' "$list"

bash "$BUILD" --version 1.2.3 --src "$fx" --out "$tmp/out-nobuild" --no-build >/dev/null 2>&1 \
  && tar -tzf "$tmp/out-nobuild/himmel-1.2.3-linux.tar.gz" > "$tmp/list-nobuild.txt" 2>/dev/null
check "the --no-build control built and lists the tracked tree" grep -Fxq 'himmel-1.2.3/VERSION' "$tmp/list-nobuild.txt"
check_not "RED: a --no-build tarball does NOT contain scripts/jira/dist/index.js" \
  grep -Fxq 'himmel-1.2.3/scripts/jira/dist/index.js' "$tmp/list-nobuild.txt"

echo "SECRET=1" > "$fx/leak.env"
echo "tampered" > "$fx/scripts/lib/hello.sh"
bash "$BUILD" --version 1.2.4-pre.2 --src "$fx" --out "$tmp/out-dirty" >/dev/null 2>&1 \
  && tar -tzf "$tmp/out-dirty/himmel-1.2.4-pre.2-linux.tar.gz" > "$tmp/list-dirty.txt" 2>/dev/null
check "the dirty-tree build succeeded and lists the tracked tree" grep -Fxq 'himmel-1.2.4-pre.2/VERSION' "$tmp/list-dirty.txt"
check_not "untracked file is NOT packaged" grep -Fq 'leak.env' "$tmp/list-dirty.txt"
tar -xzf "$tmp/out-dirty/himmel-1.2.4-pre.2-linux.tar.gz" -C "$tmp/out-dirty"
grep -Fxq 'echo hello' "$tmp/out-dirty/himmel-1.2.4-pre.2/scripts/lib/hello.sh" \
  && ok "packages the COMMITTED file, not the dirty working copy" || bad "dirty working copy leaked into the tarball"
got="$(bash -c '. "$1/scripts/lib/release-check.sh" && release_installed_version "$2"' _ "$ROOT" "$tmp/out-dirty/himmel-1.2.4-pre.2")"
[ "$got" = "1.2.4-pre.2" ] && ok "the update notice reads the built version from the archive, not the one in git" || bad "the archive's VERSION is not the built version" "got: $got"
git -C "$fx" checkout -q -- scripts/lib/hello.sh; rm -f "$fx/leak.env"

check_not "path-traversal version is rejected"  bash "$BUILD" --version ../evil --src "$fx" --out "$tmp/o1"
check_not "empty invocation (no --version) is rejected" bash "$BUILD" --src "$fx" --out "$tmp/o2"
[ ! -e "$tmp/o1/himmel-../evil-linux.tar.gz" ] && ok "rejected version wrote no asset" || bad "rejected version still wrote an asset"
check_not "non-git --src is rejected" bash "$BUILD" --version 1.2.3 --src "$tmp" --out "$tmp/o3"
check_not "a missing RELEASE_NODE_PKGS package fails the build (no silent skip)" \
  env RELEASE_NODE_PKGS="scripts/jira scripts/nope" bash "$BUILD" --version 1.2.3 --src "$fx" --out "$tmp/o4"

workflow_ok() {
  local f="$1" step
  grep -Eq "^[[:space:]]+tags:[[:space:]]*\[[[:space:]]*'v\*'[[:space:]]*\]" "$f" || return 1
  grep -Fq 'scripts/release/build-tarball.sh' "$f" || return 1
  step="$(awk '/- name: Upload both assets/{on=1;next} on&&/- name:/{on=0} on' "$f")"
  grep -Fq 'gh release upload' <<< "$step" || return 1
  grep -Fq -- '-linux.tar.gz"' <<< "$step" || return 1
  grep -Fq -- '-linux.tar.gz.sha256"' <<< "$step" || return 1
  grep -Fq 'sha256sum -c' "$f" || return 1
  return 0
}
check "workflow: tag-triggered, builds, uploads BOTH assets, verifies" workflow_ok "$WORKFLOW"
check "workflow: contents:write is scoped to the job, top level stays read" \
  bash -c "awk '/^permissions:/{getline; print; exit}' '$WORKFLOW' | grep -Fq 'contents: read' && awk '/^    permissions:/{getline; print; exit}' '$WORKFLOW' | grep -Fq 'contents: write'"  # pipefail-ok: the child bash -c does not set pipefail; awk prints one line and exits
check_not "workflow: does not run on pull_request" grep -Eq '^[[:space:]]*pull_request:' "$WORKFLOW"
# shellcheck disable=SC2016  # the single quotes are deliberate: a literal ${{ to grep for
check_not "workflow: no \${{ secrets.* }} interpolation (check-no-secrets rail)" grep -Fq '${{ secrets.' "$WORKFLOW"

mut="$tmp/mut"; mkdir -p "$mut"
grep -v -- '-linux.tar.gz.sha256"' "$WORKFLOW" > "$mut/no-sha-upload.yml"
check_not "RED: a workflow that uploads only the tarball (no .sha256) is rejected" workflow_ok "$mut/no-sha-upload.yml"
grep -v -- 'gh release upload' "$WORKFLOW" > "$mut/no-upload.yml"
check_not "RED: a workflow with no upload step is rejected" workflow_ok "$mut/no-upload.yml"
sed "s/tags: \['v\*'\]/branches: [main]/" "$WORKFLOW" > "$mut/branch-trigger.yml"
check_not "RED: a workflow triggered on a branch instead of a tag is rejected" workflow_ok "$mut/branch-trigger.yml"
grep -v 'sha256sum -c' "$WORKFLOW" > "$mut/no-verify.yml"
check_not "RED: a workflow that never verifies the published pair is rejected" workflow_ok "$mut/no-verify.yml"

attest_ok() {
  local f="$1" jobperms
  grep -Eq 'uses: actions/attest-build-provenance@[0-9a-f]{40} # v4([. ]|$)' "$f" || return 1
  jobperms="$(awk '/^    permissions:/{p=1;next} p&&/^    [a-z]/{next} p&&/^      /{print;next} p{exit}' "$f")"
  grep -Fq 'id-token: write' <<< "$jobperms" || return 1
  grep -Fq 'attestations: write' <<< "$jobperms" || return 1
  grep -Fq 'gh attestation verify' "$f" || return 1
  return 0
}
check "workflow: attests build provenance, scoped permissions, verifies itself" attest_ok "$WORKFLOW"

grep -v 'actions/attest-build-provenance' "$WORKFLOW" > "$mut/no-attest.yml"
check_not "RED: a workflow with no attest step is rejected" attest_ok "$mut/no-attest.yml"
sed -E 's/(attest-build-provenance@[0-9a-f]{40}) # v4[0-9.]*/\1 # v3.0.0/' "$WORKFLOW" > "$mut/non-v4-pin.yml"
check_not "RED: an attest action pinned with a non-v4 version comment is rejected" attest_ok "$mut/non-v4-pin.yml"
sed 's#actions/attest-build-provenance@#actions/attest-sbom@#' "$WORKFLOW" > "$mut/other-action.yml"
check_not "RED: a different action pinned in place of the attest action is rejected" attest_ok "$mut/other-action.yml"
grep -v 'id-token: write' "$WORKFLOW" > "$mut/no-id-token.yml"
check_not "RED: a workflow missing id-token: write is rejected" attest_ok "$mut/no-id-token.yml"
grep -v 'attestations: write' "$WORKFLOW" > "$mut/no-attestations-perm.yml"
check_not "RED: a workflow missing attestations: write is rejected" attest_ok "$mut/no-attestations-perm.yml"
grep -v 'gh attestation verify' "$WORKFLOW" > "$mut/no-attest-verify.yml"
check_not "RED: a workflow that never verifies its attestation is rejected" attest_ok "$mut/no-attest-verify.yml"
sed '/^      id-token: write/d; /^      attestations: write/d; /^permissions:/a\
id-token: write\
attestations: write' "$WORKFLOW" > "$mut/toplevel-perms.yml"
check_not "RED: id-token/attestations at the top level (not the job) is rejected" attest_ok "$mut/toplevel-perms.yml"

# shellcheck disable=SC2016  # the single quotes are deliberate: literal $VAR text to grep for in the workflow
notes_ok() {
  local f="$1" step
  step="$(awk '/- name: Ensure the release exists/{on=1;next} on&&/- name:/{on=0} on' "$f")"
  [ -n "$step" ] || return 1
  grep -Fq 'gh release view "$TAG"' <<< "$step" || return 1
  grep -Fq 'already exists' <<< "$step" || return 1
  grep -Fq -- '--notes-file "$notes"' <<< "$step" || return 1
  grep -Fq 'notes="docs/release/${TAG}-notes.md"' <<< "$step" || return 1
  grep -Fq -- '--range "$prev" "$TAG"' <<< "$step" || return 1
  grep -Fq 'git fetch --unshallow --tags' <<< "$step" || return 1
  local gate_line path_line
  gate_line="$(grep -n "grep -Eq '\^v\[0-9\]" <<< "$step" | head -1 | cut -d: -f1)"
  path_line="$(grep -n 'notes="docs/release/' <<< "$step" | head -1 | cut -d: -f1)"
  [ -n "$gate_line" ] && [ -n "$path_line" ] && [ "$gate_line" -lt "$path_line" ] || return 1
  ! grep -Fq '${{' <<< "$step" || return 1
  return 0
}
check "workflow: curated notes file, else the notes since the previous tag, tag-shape gate" notes_ok "$WORKFLOW"

cat > "$mut/old-step.yml" <<'EOF'
      - name: Ensure the release exists
        run: |
          flags=()
          case "$TAG" in *-*) flags+=(--prerelease) ;; esac
          gh release view "$TAG" >/dev/null 2>&1 \
            || gh release create "$TAG" --verify-tag --title "$TAG" --generate-notes "${flags[@]}"

      - name: Upload both assets
EOF
check_not "RED: the old bare --generate-notes step is rejected" notes_ok "$mut/old-step.yml"
grep -v -- '--notes-file' "$WORKFLOW" > "$mut/no-notes-file.yml"
check_not "RED: a step with no --notes-file path is rejected" notes_ok "$mut/no-notes-file.yml"
grep -v -- '--range ' "$WORKFLOW" > "$mut/no-start-tag.yml"
check_not "RED: a step whose notes do not start at the previous tag is rejected" notes_ok "$mut/no-start-tag.yml"
sed 's/ --unshallow//' "$WORKFLOW" > "$mut/shallow.yml"
check_not "RED: a step that makes the notes in a shallow checkout is rejected" notes_ok "$mut/shallow.yml"
grep -v 'already exists' "$WORKFLOW" > "$mut/no-skip.yml"
check_not "RED: a step that lost the release-exists skip is rejected" notes_ok "$mut/no-skip.yml"
grep -v "grep -Eq '^v\[0-9\]" "$WORKFLOW" > "$mut/no-tag-gate.yml"
check_not "RED: a step with no tag-shape gate before the notes path is rejected" notes_ok "$mut/no-tag-gate.yml"

run_notes_step() {
  local wf="$1" tag="$2" have_notes="$3" exists="$4" tags="$5" d
  d="$(mktemp -d "$tmp/step.XXXXXX")" || { echo "rc=mktemp-failed"; return 0; }
  mkdir -p "$d/bin" "$d/docs/release" "$d/scripts/release"
  echo 'echo "made with $*"' > "$d/scripts/release/gen-release-notes.sh"
  awk '/- name: Ensure the release exists/{on=1;next} on&&/^ +run: \|/{r=1;next} on&&/- name:/{exit} on&&r{sub(/^          /,"");print}' "$wf" > "$d/step.sh"
  [ "$have_notes" = 1 ] && echo "notes" > "$d/docs/release/${tag}-notes.md"
  cat > "$d/bin/gh" <<'EOF'
#!/usr/bin/env bash
if [ "$1 $2" = "release view" ]; then exit "${STUB_VIEW_RC:-1}"; fi
if [ "$1 $2" = "release create" ]; then
  echo "$*" >> "$STUB_LOG"
  [ ! -f "$RUNNER_TEMP/notes.md" ] || cat "$RUNNER_TEMP/notes.md" >> "$STUB_LOG"
  exit 0
fi
exit 0
EOF
  cat > "$d/bin/git" <<'EOF'
#!/usr/bin/env bash
case " $* " in *" tag "*) printf '%s\n' "$STUB_TAGS" ;; *) : ;; esac
EOF
  chmod +x "$d/bin/gh" "$d/bin/git"
  ( cd "$d" && TAG="$tag" STUB_LOG="$d/log" STUB_VIEW_RC="$([ "$exists" = 1 ] && echo 0 || echo 1)" \
      STUB_TAGS="$tags" RUNNER_TEMP="$d" PATH="$d/bin:$PATH" bash -e -o pipefail step.sh >/dev/null 2>&1 )
  local rc=$?
  [ -f "$d/log" ] && cat "$d/log"
  echo "rc=$rc"
}
tags_list=$'v1.0.0\nv1.0.0-pre.1\nv0.9.0'
out="$(run_notes_step "$WORKFLOW" v1.0.0 1 0 "$tags_list")"
[[ "$out" == *"--notes-file docs/release/v1.0.0-notes.md"* && "$out" != *"--generate-notes"* && "$out" == *"rc=0"* ]] \
  && ok "step: curated notes file present -> --notes-file, never --generate-notes" || bad "step: notes-file branch" "got: $out"
out="$(run_notes_step "$WORKFLOW" v1.0.0 0 0 "$tags_list")"
[[ "$out" == *"/notes.md"* && "$out" == *"made with --range v1.0.0-pre.1 v1.0.0"* && "$out" != *"--generate-notes"* && "$out" == *"rc=0"* ]] \
  && ok "step: no notes file -> the notes of the merges since the previous tag" || bad "step: range branch" "got: $out"
out="$(run_notes_step "$WORKFLOW" v0.9.0 0 0 "$tags_list")"
[[ "$out" == *"--generate-notes"* && "$out" != *"made with"* && "$out" == *"rc=0"* ]] \
  && ok "step: first tag (no predecessor) -> generated notes, no start tag" || bad "step: first-tag branch" "got: $out"
for row in 'v1.0.0 true v1.0.0' 'v1.1.0-pre.1 true v1.1.0-pre.1' 'v1.0.0-pre.1 false v1.0.0' 'v1.0.0 false v1.1.0-pre.1'; do
  read -r row_tag row_latest row_newest <<< "$row"
  out="$(run_notes_step "$WORKFLOW" "$row_tag" 1 0 "$row_newest"$'\n'"$tags_list")"
  [[ "$out" == *"--latest=$row_latest"* && "$out" != *"--prerelease"* && "$out" == *"rc=0"* ]] \
    && ok "step: $row_tag with $row_newest as the newest version -> Latest $row_latest" || bad "step: Latest for $row_tag" "got: $out"
done
out="$(run_notes_step "$WORKFLOW" v1.0.0 1 1 "$tags_list")"
[ "$out" = "rc=0" ] && ok "step: release already exists -> clean exit, no create" || bad "step: exists skip" "got: $out"
out="$(run_notes_step "$WORKFLOW" 'v1/../x' 1 0 "$tags_list")"
[[ "$out" != *"rc=0"* && "$out" != *"--verify-tag"* ]] && ok "step: a malformed tag is refused (non-zero, no create)" || bad "step: malformed tag accepted" "got: $out"
sed '/skipping create/{n;s/exit 0/true/;}' "$WORKFLOW" > "$mut/no-exit.yml"
check_not "the no-exit mutant really differs from the workflow" cmp -s "$WORKFLOW" "$mut/no-exit.yml"
out="$(run_notes_step "$mut/no-exit.yml" v1.0.0 1 1 "$tags_list")"
[[ "$out" == *"--verify-tag"* ]] && ok "RED: dropping the exists-skip 'exit 0' is caught (create still issued)" || bad "RED: no-exit mutant not caught"
# shellcheck disable=SC2016  # literal $notes in the sed pattern
sed 's/^\( *\)if \[ -s "\$notes" \]; then/\1if false; then/' "$WORKFLOW" > "$mut/no-notes-branch.yml"
check_not "the dead-notes mutant really differs from the workflow" cmp -s "$WORKFLOW" "$mut/no-notes-branch.yml"
out="$(run_notes_step "$mut/no-notes-branch.yml" v1.0.0 1 0 "$tags_list")"
[[ "$out" != *"--notes-file docs/release/"* && "$out" == *"rc=0"* ]] && ok "RED: a dead notes-file branch is caught" || bad "RED: dead-notes mutant not caught"

echo
echo "RESULT: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
