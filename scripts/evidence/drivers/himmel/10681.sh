#!/usr/bin/env bash
# evidence: the macOS cadence workflow installs fish and verifies it is on PATH in both of its shell-running jobs, so the remote-setup guide syntax check parses the guide in fish instead of skipping it.
# verify: fix
# not-shown: a live macos-cadence run on a hosted macOS runner, which needs a dispatch after the push
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
wfdir=.github/workflows
wf="$wfdir/macos-cadence.yml"
[ -f "$wf" ] || fail "no macos-cadence workflow at this ref"

echo "1. the workflow parses as YAML"
if command -v ruby > /dev/null 2>&1; then
  ruby -ryaml -e 'YAML.load_file(ARGV[0])' "$wf" || fail "the workflow is not valid YAML"
elif python3 -I -c 'import yaml' 2> /dev/null; then
  python3 -I -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1]))' "$wf" || fail "the workflow is not valid YAML"
else
  fail "no YAML parser (ruby or python3 yaml) to read the workflow"
fi
echo "   parses"

echo "2. each fish install step installs fish and checks it is on PATH"
jobs=" "
while IFS= read -r start; do
  block="$(tail -n +"$start" "$wf" | sed -n '1,6p')"
  printf '%s\n' "$block" | grep -qE '^ +brew install fish$' || fail "install step at line $start does not brew install fish"
  printf '%s\n' "$block" | grep -qE '^ +command -v fish$' || fail "install step at line $start does not check command -v fish"
  job="$(sed -n "1,${start}s/^  \([a-z_-]*\):\$/\1/p" "$wf" | tail -n 1)"
  jobs="$jobs$job "
done < <(grep -n '^ *- name: Install fish (for remote-setup guide syntax checks)' "$wf" | cut -d: -f1)
echo "   install steps in jobs:$jobs"
for job in shell suite; do
  case "$jobs" in *" $job "*) ;; *) fail "job $job has no fish install step" ;; esac
  first="$(awk -v job="  $job:" '$0 == job { f = 1; next } f && /^  [a-z_-]+:$/ { exit } f && /^ *- name: Install fish/ { print "install" } f && /bash scripts\/ci\/run-shell-tests\.sh/ { print "run"; exit }' "$wf" | head -n 1)"
  [ "$first" = install ] || fail "job $job does not install fish before it runs its suites"
done
echo "   in both jobs the step stands before the suite runner"

echo "EVIDENCE-CLAIM holds"
