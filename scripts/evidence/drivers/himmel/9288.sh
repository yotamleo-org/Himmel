#!/usr/bin/env bash
# evidence: ci-cadence.sh field flags a never-run scheduled workflow as MISSED once its workflow file has been on main past 1.5 periods while keeping a younger never-run workflow as none
# verify: fix
# mutate: scripts/handover/chief-kit/ci-cadence.sh::born="$(workflow_born "$wf")" || born=""
# not-shown: live GitHub Actions API (https://cli.github.com/manual/gh_run_list); gh is stubbed locally with no scheduled runs for the two fixture workflows
# shellcheck disable=SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
sut="$PWD/scripts/handover/chief-kit/ci-cadence.sh"
[ -f "$sut" ] || fail "ci-cadence.sh missing"

w=$(mktemp -d "${TMPDIR:?}/ev-9288.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

r="$w/repo"
mkdir -p "$r/.github/workflows" || fail "no fixture dir"
n=/dev/null
g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR GIT_CONFIG_GLOBAL="$n" GIT_CONFIG_SYSTEM="$n" git -c commit.gpgsign=false -c user.name=fixture -c user.email=fixture -C "$r" "$@"; }

g init -q -b main || fail "git init failed"
printf 'on: schedule\n' > "$r/.github/workflows/main-full.yml"
g add .github/workflows/main-full.yml || fail "git add main-full.yml"
GIT_AUTHOR_DATE="$(date -u -d '5 days ago' +%s) +0000" GIT_COMMITTER_DATE="$(date -u -d '5 days ago' +%s) +0000" g commit -qm 'add ci' || fail "commit ci"
printf 'on: schedule\n' > "$r/.github/workflows/fork-drift.yml"
g add .github/workflows/fork-drift.yml || fail "git add fork-drift.yml"
GIT_AUTHOR_DATE="$(date -u -d '10 hours ago' +%s) +0000" GIT_COMMITTER_DATE="$(date -u -d '10 hours ago' +%s) +0000" g commit -qm 'add fork-drift' || fail "commit fork-drift"

recent="$(date -u -d '2 hours ago' +%Y-%m-%dT%H:%M:%SZ)"
cat > "$w/gh" <<EOF
#!/bin/sh
wf=""
while [ \$# -gt 0 ]; do [ "\$1" = --workflow ] && wf=\$2; shift; done
case "\$wf" in
  main-full.yml|fork-drift.yml) exit 0 ;;
  *) printf 'completed\tsuccess\t%s\t101\n' '$recent' ;;
esac
EOF
chmod +x "$w/gh"

out=$(CI_CADENCE_DIR="$r" CI_CADENCE_GH="$w/gh" CI_CADENCE_STATE="$w/cache" bash "$sut" field 2>&1) || fail "ci-cadence.sh field exited nonzero"
echo "cadence=$out"
case ",$out," in
  *,main-full:none:5d:0:MISSED,*) ;;
  *) fail "old never-run workflow main-full.yml was not flagged MISSED: $out" ;;
esac
case ",$out," in
  *,fork-drift:none,*) ;;
  *) fail "young never-run workflow fork-drift.yml did not stay none: $out" ;;
esac
echo "EVIDENCE-CLAIM holds"
