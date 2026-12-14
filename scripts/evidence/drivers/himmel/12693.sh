#!/usr/bin/env bash
# evidence: the four bash-3.2-unparseable sites (critic-seal, test-ready-check-b, two docs suites) now use a parse-only form, each file passes bash -n, and the two hoisted heredoc values hash to the base bytes.
# not-shown: the real bash 3.2 parse (no bash 3.2 exists in the sandbox; station run and macOS run prove it)
# not-shown: the four suites' results before and after
set -u

kit=scripts/handover/chief-kit
docs=scripts/docs
seal=$kit/critic-seal.sh
ready=$kit/test-ready-check-b.sh
helpers=$docs/test-plugin-skill-helpers.sh
catalog=$docs/test-tooling-catalog.sh
for f in "$seal" "$ready" "$helpers" "$catalog"; do
    [ -f "$f" ] || { echo "EVIDENCE-CLAIM fails: $f is absent at this commit"; exit 1; }
done

bad=""
expect() {
    local got
    got=$(grep -F -c -- "$4" "$2")
    echo "$1: $got line(s), wanted $3"
    [ "$got" = "$3" ] || bad="$bad $1"
}

IFS= read -r f2_old <<'EOF'
case "$text" in *[!\ -~$'\t']*)
EOF
IFS= read -r f2_new <<'EOF'
case "$text" in (*[!\ -~$'\t']*)
EOF
expect F2-old-form "$seal" 0 "$f2_old"
expect F2-leading-paren "$seal" 1 "$f2_new"

# shellcheck disable=SC2016
{
    expect F3-old-form "$ready" 0 'case "$mode" in no)'
    expect F3-leading-paren "$ready" 1 'case "$mode" in (no) RUN_FLAGS="--contract no" ;; (yes) RUN_FLAGS="--contract yes" ;; (only7) RUN_MODE=only7 ;; esac'
    expect F4-old-S_POS "$helpers" 0 "S_POS=\$(cat <<'EOF'"
    expect F4-old-V_PR "$helpers" 0 "V_PR=\$(cat <<'EOF'"
    expect F4-new-S_POS "$helpers" 1 'S_POS=$(s_pos_text)'
    expect F4-new-V_PR "$helpers" 1 'V_PR=$(v_pr_text)'
    expect F5-old-form "$catalog" 0 "out=\$(python3 -I - \"\$SEEDPAGE\" \"\$ROOT\" <<'PY'"
    expect F5-function "$catalog" 1 'sources_check() {'
    expect F5-call "$catalog" 1 'out=$(sources_check "$SEEDPAGE" "$ROOT")'
}

for f in "$seal" "$ready" "$helpers" "$catalog"; do
    if /bin/bash -n "$f"; then
        echo "bash -n $f: ok"
    else
        echo "bash -n $f: parse error"
        bad="$bad parse"
    fi
done

S_POS=""
V_PR=""
eval "$(sed -n '/^s_pos_text()/,/^}/p; /^v_pr_text()/,/^}/p' "$helpers")"
if command -v s_pos_text >/dev/null && command -v v_pr_text >/dev/null; then
    S_POS=$(s_pos_text)
    V_PR=$(v_pr_text)
fi
got=$(printf '%s|' "$S_POS" "$V_PR" | sha256sum)
got=${got%% *}
if [ "$got" = ef502d01923f2a5ec261b288f6321a5d57c9de8f7c3641e4ac4eb1f5d19a025f ]; then
    echo "F4 values: same bytes as the base"
else
    echo "F4 values: differ from the base"
    bad="$bad F4-values"
fi

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
