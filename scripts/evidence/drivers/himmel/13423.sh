#!/usr/bin/env bash
# verify: fix
# mutate: scripts/lib/ticket-status.sh::[ "$scp" -eq 0 ] || u=
# evidence: The shell lint identifies five nonportable substitutions, the six updated scripts are clean of them and the ticket reader normalizes a repository address (https://github.com/yotamleo-org/Himmel).
# not-shown: the native Mac guard runs and the full shell lint suite, which run separately (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
. scripts/lib/ticket-status.sh || fail "no ticket reader"
work=$(tmpdir) || exit 2
trap 'rm -rf "$work"' EXIT
cat > "$work/sample.sh" <<EOF || exit 2
#!/bin/bash
set -uo pipefail
s="\${s//\/\//\/}"
u="\${u/:/\/}"
t="\${t//"\$d/"/x}"
x="pre \$(printf '%s' "\${s//\/.\//\/}") post"
refuse "\${first//"\$run/ev/driver.sh"/\$path}" 1
EOF

rows="$(bash scripts/lint/shell-lint.sh "$work/sample.sh" 2>&1)"
[ $? -eq 1 ] || fail "the lint did not report the sample"
for n in 3 4 5 6 7; do
    case "$rows" in *"[bash32] line $n:"*) echo "lint flags form on line $n" ;; *) fail "the lint passes the form on line $n" ;; esac
done

key=$(GH_REPO=example.org:group/project.git _ts_repo_key) || fail "cannot read repository address"
[ "$key" = 'example.org@group@project' ] || fail "wrong repository key"
echo "The ticket reader recognized the repository."

checked=0
for f in scripts/guardrails/lesson-write-fence.sh scripts/hooks/block-antigravity-read-fence.sh \
    scripts/state/observe.sh scripts/lib/ticket-status.sh scripts/lib/gh-ci-cache.sh scripts/evidence/record.sh; do
    out="$(bash scripts/lint/shell-lint.sh "$f" 2>&1)"
    case "$?:$out" in
        *"[bash32]"*) fail "one of the forms is left after $checked clean scripts" ;;
        *"[parse]"*) fail "a script does not parse after $checked clean scripts" ;;
        0:*"clean (1 file(s) checked)"*|1:*"1 file(s) with issues"*) checked=$((checked + 1)) ;;
        *) fail "lint did not confirm a file check" ;;
    esac
done
[ "$checked" = 6 ] || fail "expected to check six scripts"
echo "The lint checked $checked scripts and found none of these forms."

echo "EVIDENCE-CLAIM holds"
