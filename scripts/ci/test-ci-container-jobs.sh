#!/usr/bin/env bash
# scripts/ci/test-ci-container-jobs.sh -- the ci.yml Linux jobs that run in the
# prebuilt CI image (.github/ci-image/Dockerfile, docs/internals/ci-image.md).
#
#   K1  each containerized job has a block-form container: with the canonical
#       image expression, registry credentials from github.token, --init (so
#       orphaned descendants are reaped), --user 1001 (plus --privileged where
#       bwrap needs it) and packages: read, and sets defaults.run.shell to
#       bash (a container's default run shell is sh, which has no pipefail)
#   K2  every job names the same default ref, pinned by digest
#   K7  that ref is the rebuilt CI image digest
#   K3  the image expression is EVALUATED (python3 translation of the GitHub
#       expression subset): push, schedule, dispatch and a same-repo PR get the
#       image or the vars.CI_IMAGE override; a fork PR, a dependabot[bot] run
#       and a shell-unit shard on a self-hosted route get '' (the host path)
#   K4  the old `<fork> && '' || <image>` form lets a fork through ('' is
#       falsy); the evaluator must see that, so K3 is not vacuous
#   K5  in those jobs every host setup step (setup-node, setup-bun, apt, pip,
#       the gitleaks download) is gated on !job.container.id, and
#       shell-unit-shard starts atd in the container
#   K6  each containerized job sets LANG and LC_ALL to C.UTF-8 in its job env:
#       the image sets no locale, so bash would count bytes, not characters
#
# Usage: bash scripts/ci/test-ci-container-jobs.sh
# Exit codes: 0 -- all cases passed; 1 -- at least one failed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CI_YML="${CI_YML:-$ROOT/.github/workflows/ci.yml}"
WF_DIR="${WF_DIR:-$ROOT/.github/workflows}"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

JOBS="ci-quick lint lanes-and-trust-suites hook-lib-suites observability-and-himmelctl-suites bun-suites security-scan shell-unit-shard"
PRIVILEGED="ci-quick shell-unit-shard"
SELF_HOSTED="shell-unit-shard"
FORK="github.event_name == 'pull_request' && github.event.pull_request.head.repo.full_name != github.repository || github.actor == 'dependabot[bot]'"
ROUTES=" || vars.HIMMEL_VM_RUNNER == 'on' || vars.CI_GCP == 'on'"
REF_RE='^ghcr\.io/yotamleo-org/himmel-ci@sha256:[0-9a-f]{64}$'

job_block() { awk -v job="$1" '$0 == "  " job ":" { j = 1; print; next } j && /^  [A-Za-z0-9_-]+:[ ]*(#.*)?$/ { exit } j { print }' "$CI_YML" | sed 's/ # env-literal-ok: .*$//'; }
in_list() { case " $2 " in *" $1 "*) return 0 ;; esac; return 1; }
image_of() { sed -n 's/^      image: //p' <<< "$1"; }
k1_shell_ok() {
  awk '$0 == "    defaults:" { d = 1; next }
       d && /^    [^ ]/ { d = 0; r = 0 }
       d && $0 == "      run:" { r = 1; next }
       r && /^      [^ ]/ { r = 0 }
       r && /^        shell: bash( -e [{]0[}])?$/ { f = 1 }
       END { exit !f }' <<< "$1"
}

k6_locale_ok() {
  awk '$0 == "    env:" { e = 1; next }
       e && !/^      / { e = 0 }
       e && $0 == "      LANG: C.UTF-8" { l = 1 }
       e && $0 == "      LC_ALL: C.UTF-8" { a = 1 }
       END { exit !(l && a) }' <<< "$1"
}

evaluate() {
  python3 -I - "$@" <<'PY'
import re, sys
expr, event, head, actor, ci_image, vm, gcp = sys.argv[1:8]
class C(dict):
    def __getattr__(self, k): return self.get(k, "")
def wrap(d): return C({k: wrap(v) if isinstance(v, dict) else v for k, v in d.items()})
ctx = wrap({
    "github": {"event_name": event, "repository": "yotamleo-org/Himmel", "actor": actor,
               "event": {"pull_request": {"head": {"repo": {"full_name": head}}}}},
    "vars": {"CI_IMAGE": ci_image, "HIMMEL_VM_RUNNER": vm, "CI_GCP": gcp},
})
body = re.fullmatch(r"\$\{\{\s*(.*?)\s*\}\}", expr).group(1)
body = body.replace("&&", " and ").replace("||", " or ")
body = re.sub(r"!(?!=)", " not ", body)
print(eval(body, {"__builtins__": {}}, dict(ctx)))
PY
}

bun="$(job_block bun-suites)"
matrix_parts_match() {
  python3 -c 'import collections, sys, yaml
parts = yaml.safe_load(sys.stdin)["bun-suites"]["strategy"]["matrix"]["pkg"]
sys.exit(collections.Counter(parts) != collections.Counter(["telegram", "config-ui"]))'
}
if matrix_parts_match <<< "$bun"; then ok "K8 Bun parts are telegram and config-ui exactly once"
else bad "K8 Bun part selection differs from telegram and config-ui"; fi
for key in pkg '"pkg"' "'pkg'"; do
  if printf '  bun-suites:\n    strategy:\n      matrix:\n        %s: ["telegram", "config-ui"]\n' "$key" | matrix_parts_match; then
    ok "K8 equivalent quoted values and $key key are accepted"
  else bad "K8 equivalent quoted values and $key key are rejected"; fi
done
for line in "      group: bun-suites-\${{ matrix.pkg }}-\${{ matrix.os }}-\${{ github.event_name == 'pull_request' && github.ref || github.run_id }}" \
  "          name: bun-suite-flakes-\${{ matrix.pkg }}-\${{ matrix.os }}-attempt\${{ github.run_attempt }}"; do
  if grep -qxF "$line" <<< "$bun"; then ok "K8 Bun parts: $line"
  else bad "K8 Bun parts missing $line"; fi
done
matrix_first_axis() {
  awk '/^      matrix:/ { m = 1; next }
       m && /^        [^[:space:]#]/ { sub(/^        /, ""); print; exit }'
}
first_axis="$(matrix_first_axis <<< "$bun")"
if grep -qE "^(pkg|\"pkg\"|'pkg')[[:space:]]*:" <<< "$first_axis"; then ok "K8 pkg is the first Bun matrix axis, matching artifact consumers"
else bad "K8 first Bun matrix axis is '$first_axis', not pkg"; fi
for key in '"runner"' "'runner'"; do
  quoted_axis="$(printf '      matrix:\n        %s: [linux]\n        pkg: [telegram, config-ui]\n' "$key" | matrix_first_axis)"
  if [ "$quoted_axis" = "$key: [linux]" ]; then ok "K8 first-axis scanner reads $key before pkg"
  else bad "K8 first-axis scanner skipped $key and read '$quoted_axis'"; fi
done

refs=""
for j in $JOBS; do
  b="$(job_block "$j")"
  if [ -z "$b" ]; then bad "K1 no job $j"; continue; fi
  img="$(image_of "$b")"
  ref="$(sed -nE "s/.*\(vars\.CI_IMAGE \|\| '([^']*)'\).*/\1/p" <<< "$img")"
  routes=""; in_list "$j" "$SELF_HOSTED" && routes="$ROUTES"
  want="\${{ !($FORK$routes) && (vars.CI_IMAGE || '$ref') || '' }}"
  opts="--init --user 1001"; in_list "$j" "$PRIVILEGED" && opts="$opts --privileged"
  miss=""
  for l in "    container:" "      image: $want" "      credentials:" \
           "        username: \${{ github.actor }}" "        password: \${{ github.token }}" \
           "      options: $opts" "      packages: read"; do
    grep -qxF -- "$l" <<< "$b" || miss="$miss [$l]"
  done
  if [ -n "$img" ] && [ -z "$miss" ]; then ok "K1 $j runs in the image ($opts, packages: read)"
  else bad "K1 $j container shape: missing${miss:- image line}"; fi
  if k1_shell_ok "$b"; then ok "K1 $j sets defaults.run.shell: bash"
  else bad "K1 $j has no defaults.run.shell: bash, so its run steps get the container's sh"; fi
  if [[ "$ref" =~ $REF_RE ]]; then ok "K2 $j default ref is digest-pinned"; else bad "K2 $j default ref '${ref:-<none>}' is not ghcr.io/yotamleo-org/himmel-ci@sha256:<64 hex>"; fi
  refs="$refs$ref"$'\n'
  [ -n "$img" ] || continue
  chk() {
    local got; got="$(evaluate "$img" "$3" "$4" "$5" "$6" "$7" "$8" 2>&1)"
    if [ "$got" = "$2" ]; then ok "K3 $j: $1"; else bad "K3 $j: $1: want '$2' got '$got'"; fi
  }
  O='ghcr.io/yotamleo-org/himmel-ci@sha256:1111111111111111111111111111111111111111111111111111111111111111'
  chk "push to main gets the image"              "$ref" push              ""                  yotamleo "" "" ""
  chk "schedule gets the image"                  "$ref" schedule          ""                  yotamleo "" "" ""
  chk "dispatch gets the image"                  "$ref" workflow_dispatch ""                  yotamleo "" "" ""
  chk "same-repo PR gets the image"              "$ref" pull_request      yotamleo-org/Himmel yotamleo "" "" ""
  chk "vars.CI_IMAGE overrides the default"      "$O"   pull_request      yotamleo-org/Himmel yotamleo "$O" "" ""
  chk "fork PR runs on the host"                 ""     pull_request      someone/Himmel      someone  "" "" ""
  chk "fork PR ignores vars.CI_IMAGE"            ""     pull_request      someone/Himmel      someone  "$O" "" ""
  chk "dependabot[bot] PR runs on the host"      ""     pull_request      yotamleo-org/Himmel 'dependabot[bot]' "" "" ""
  chk "dependabot[bot] push runs on the host"    ""     push              ""                  'dependabot[bot]' "" "" ""
  if in_list "$j" "$SELF_HOSTED"; then
    chk "HIMMEL_VM_RUNNER on runs on the host"   ""     pull_request      yotamleo-org/Himmel yotamleo "" on ""
    chk "CI_GCP on runs on the host"             ""     workflow_dispatch ""                  yotamleo "" "" on
  else
    chk "the self-hosted switches leave it in the image" "$ref" pull_request yotamleo-org/Himmel yotamleo "" on on
  fi
done
mut=$'  lint:\n    defaults:\n      run:\n        working-directory: .\n    steps:\n      - run: set -o pipefail\n        shell: bash -e {0}'
if k1_shell_ok "$mut"; then bad "K1 a step-level shell: bash passes for defaults.run.shell"
else ok "K1 a step-level shell: bash is not defaults.run.shell"; fi
if [ "$(sort -u <<< "$refs" | grep -c .)" -eq 1 ]; then ok "K2 every job names the same default ref"; else bad "K2 the jobs name different default refs: $(sort -u <<< "$refs" | tr '\n' ' ')"; fi
if [ "$(sort -u <<< "$refs" | grep .)" = "ghcr.io/yotamleo-org/himmel-ci@sha256:52552a4b10ed7c54e9a5fc97d4c60b58ebd2867a6a66b86ac8421be7eccb81bb" ]; then ok "K7 every job pins the rebuilt CI image digest"; else bad "K7 the jobs pin $(sort -u <<< "$refs" | tr '\n' ' ') instead of the rebuilt image digest"; fi

D='ghcr.io/yotamleo-org/himmel-ci@sha256:2222222222222222222222222222222222222222222222222222222222222222'
old="\${{ ($FORK) && '' || (vars.CI_IMAGE || '$D') }}"
if [ "$(evaluate "$old" pull_request someone/Himmel someone "" "" "")" = "$D" ]; then ok "K4 the old <fork> && '' || <image> form lets a fork through"
else bad "K4 the evaluator no longer sees the old form leak a fork"; fi

for j in $JOBS; do
  b="$(job_block "$j")"
  [ -n "$b" ] || continue
  steps="$(awk '
    function flush() { if (inst) print (cond == "" ? "-" : cond) "\t" body; cond = ""; body = ""; inst = 0 }
    /^    steps:/ { s = 1; next }
    s && /^      - / { flush(); inst = 1 }
    s && inst && /^        if: / { cond = $0; sub(/^        if: /, "", cond) }
    s && inst && /^      - if: / { cond = $0; sub(/^      - if: /, "", cond) }
    s && inst && !/^[[:space:]]*#/ { body = body " " $0 }
    END { flush() }' <<< "$b")"
  n=0
  while IFS=$'\t' read -r cond body; do
    case "$body" in
      *actions/setup-node@*|*oven-sh/setup-bun@*|*apt-install.sh*|*"pip install"*|*"key: apt-"*|*ImageVersion*|*gitleaks/releases/download*) ;;
      *) continue ;;
    esac
    n=$((n + 1))
    case "$cond" in
      *'!job.container.id'*) ;;
      *) bad "K5 $j host setup step runs in the container (if: '$cond'):$(cut -c1-120 <<< "$body")" ;;
    esac
  done <<< "$steps"
  ok "K5 $j: checked $n host setup step(s)"
done
atd_step="$(job_block shell-unit-shard | awk '/^      - name: Start atd \(CI image\)$/ { f = 1; next } f && /^      - / { exit } f')"
# shellcheck disable=SC2016 # a literal ${{ }} GitHub expression
if grep -qxF '        if: ${{ job.container.id }}' <<< "$atd_step" && grep -qE '^          sudo atd$' <<< "$atd_step"; then
  ok "K5 shell-unit-shard starts atd in the container"
else
  bad "K5 shell-unit-shard has no 'Start atd (CI image)' step gated on job.container.id"
fi

for j in $JOBS; do
  b="$(job_block "$j")"
  [ -n "$b" ] || continue
  if k6_locale_ok "$b"; then ok "K6 $j sets LANG and LC_ALL to C.UTF-8"
  else bad "K6 $j has no job-level LANG/LC_ALL C.UTF-8, so the image's POSIX locale counts bytes"; fi
done
mut=$'  lint:\n    steps:\n      - run: true\n        env:\n          LANG: C.UTF-8\n          LC_ALL: C.UTF-8'
if k6_locale_ok "$mut"; then bad "K6 a step-level LANG passes for the job env"
else ok "K6 a step-level LANG is not the job env"; fi

k9_digests() { grep -hoE 'ghcr\.io/yotamleo-org/himmel-ci@sha256:[0-9a-f]{64}' "$1"/*.yml | sort -u; } # env-literal-ok: the CI image's own GHCR path, pinned by digest
k9_agree() { [ "$(k9_digests "$1" | grep -c .)" -eq 1 ]; }
if k9_agree "$WF_DIR"; then ok "K9 every workflow pins the same himmel-ci digest"
else bad "K9 workflows pin different himmel-ci digests: $(k9_digests "$WF_DIR" | tr '\n' ' ')"; fi
k9_tmp="$(mktemp -d -t ci-digest-agree.XXXXXX)" || exit 1
cp "$WF_DIR"/*.yml "$k9_tmp"/
k9_pin="$(grep -lE 'himmel-ci@sha256:[0-9a-f]{64}' "$k9_tmp"/*.yml | head -n 1)"
sed 's#\(himmel-ci@sha256:\)[0-9a-f]\{64\}#\1aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa#' "$k9_pin" > "$k9_tmp/zz-other-digest.yml"
if [ "$(k9_digests "$k9_tmp" | grep -c .)" -eq 2 ] && ! k9_agree "$k9_tmp"; then ok "K9 a workflow pinning another digest is caught"
else bad "K9 a workflow pinning another digest is not caught"; fi
rm -rf "$k9_tmp"

k8_plain() { grep -HE '(^|[[:space:]])curl .* -o ' "$1"/*.yml | grep -vF -- '-o /dev/null' | grep -vE -- '--retry [1-9][0-9]* --retry-all-errors'; }
if [ -z "$(k8_plain "$WF_DIR")" ]; then ok "K8 every download in the workflows tries again"
else bad "K8 downloads with one try: $(k8_plain "$WF_DIR" | tr '\n' ' ')"; fi

k10_tmp="$(mktemp -d -t ci-sandbox-steps.XXXXXX)" || exit 1
printf '%s\n' '#!/bin/sh' 'exit 255' > "$k10_tmp/sudo"
cat > "$k10_tmp/bwrap" <<'BWRAP'
#!/bin/sh
[ "$SANDBOX" = opens ] && exit 0
case " $* " in *" -rn "* | *" --unshare-"*) exit 1 ;; esac
exit 0
BWRAP
cp "$k10_tmp/bwrap" "$k10_tmp/unshare"
chmod +x "$k10_tmp/sudo" "$k10_tmp/bwrap" "$k10_tmp/unshare"
for tool in sudo bwrap unshare; do
  [ "$(PATH="$k10_tmp:$PATH" bash -e -c 'command -v "$1"' bash "$tool")" = "$k10_tmp/$tool" ] ||
    { echo "FAIL - K10 a step would not run the $tool stand-in" >&2; exit 1; }
done
k10_steps() {
  awk '!on && /sysctl -w kernel.apparmor_restrict_unprivileged_userns=0/ {
         ind = match($0, /[^ ]/); one = /^ *run: /; l = $0; sub(/^ *(run: )?/, "", l); print l
         if (one) printf "\036"; else on = 1
         next }
       on && /[^ ]/ && match($0, /[^ ]/) < ind { printf "\036"; on = 0 }
       on { l = $0; sub(/^ */, "", l); print l }' "$1"
}
n=0
while IFS= read -r -d $'\036' step; do
  n=$((n + 1))
  if out="$(SANDBOX=refuses PATH="$k10_tmp:$PATH" bash -e -c "$step" </dev/null 2>&1)"; then
    bad "K10 namespace step $n is green although no sandbox opens"
  elif grep -qF "::error::the sandbox can't be opened" <<< "$out"; then
    ok "K10 namespace step $n is red and says why when no sandbox opens"
  else
    bad "K10 namespace step $n is red for another reason: $out"
  fi
  if SANDBOX=opens PATH="$k10_tmp:$PATH" bash -e -c "$step" </dev/null > /dev/null 2>&1; then
    ok "K10 namespace step $n is green when the setting is missing and a sandbox opens"
  else
    bad "K10 namespace step $n is red although a sandbox opens"
  fi
done < <(k10_steps "$CI_YML"; k10_steps "$WF_DIR/proofs-nightly.yml"; k10_steps "$WF_DIR/pr.yml")
if [ "$n" -eq 7 ]; then ok "K10 ci.yml, proofs-nightly.yml and pr.yml have the seven namespace steps"; else bad "K10 ci.yml, proofs-nightly.yml and pr.yml have $n namespace steps, not 7"; fi
rm -rf "$k10_tmp"

shell_start() {
  CI_YML="$1" job_block "$2" | awk -v first="      - $3" '/^      - / { on = index($0, first) == 1 } on' |
    grep -vE '^ *#| --list ' | grep -E '^ *(HOME_CANARY_|SUITE_RUN_BUDGET)|bash scripts/ci/(home-canary|run-shell-tests)\.sh' |
    sed -E 's/^ *(- run: )?//; s|(\.sh) --only-list "[$]RUNNER_TEMP/shell" --shard "[$]PART" \.$|\1 <its tests>|; s|(\.sh) --shard [$][{][{][^}]*[}][}]/[$][{][{][^}]*[}][}] \.$|\1 <its tests>|' | sort
}
main_start="$(shell_start "$CI_YML" shell-unit-shard "run: bash scripts/ci/home-canary.sh --shard ")"
pr_start="$(shell_start "$WF_DIR/pr.yml" part "name: Run them")"
if grep -qxF 'bash scripts/ci/home-canary.sh <its tests>' <<< "$main_start" && [ "$main_start" = "$pr_start" ]; then
  ok "K11 a pull request starts its shell tests in the made-up home, as the full run does"
else
  bad "K11 the full run starts its shell tests with '$main_start', a pull request with '$pr_start'"
fi
# shellcheck disable=SC2016
k11_args='--only-list "$RUNNER_TEMP/shell" --shard "$PART" .'
# shellcheck disable=SC2016
for other in "run-shell-tests.sh $k11_args" "home-canary.sh --runner other.sh $k11_args" 'home-canary.sh --shard "$PART" .' 'home-canary.sh'; do
  k11_other="$(sed "s|home-canary\.sh --only-list .*|$other|" "$WF_DIR/pr.yml")"
  if [ "$k11_other" != "$(cat "$WF_DIR/pr.yml")" ] && [ "$(shell_start /dev/stdin part "name: Run them" <<< "$k11_other")" != "$main_start" ]; then
    ok "K11 control: a start with '$other' in pr.yml is seen"
  else
    bad "K11 control: a start with '$other' in pr.yml was not seen"
  fi
done
k11_more="$(sed 's|home-canary\.sh --shard .*|& --skip-extra|' "$CI_YML")"
if [ "$(shell_start /dev/stdin shell-unit-shard "run: bash scripts/ci/home-canary.sh --shard " <<< "$k11_more")" != "$main_start" ]; then ok "K11 control: one more argument in ci.yml is seen"; else bad "K11 control: one more argument in ci.yml was not seen"; fi

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed" >&2
exit 1
