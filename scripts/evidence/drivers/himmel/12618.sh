#!/usr/bin/env bash
# evidence: the live-verification gate ships in observe mode and its path list puts sample paths in the right classes.
# not-shown: check 26 reading these files (a later slice) and the trust rows' effect on merge routing (test-pr-plan.sh, CI)
set -u

MODE="scripts/verify/gate-mode"
TSV="scripts/verify/paths.tsv"
TAB=$(printf '\t')

if [ ! -f "$MODE" ] || [ ! -f "$TSV" ]; then
    echo "1. $MODE and $TSV are absent at this ref"
    echo "EVIDENCE-CLAIM fails: no gate-mode or paths.tsv"
    exit 1
fi

echo "1. $MODE"
cat "$MODE"

echo "2. bash scripts/verify/test-paths.sh"
bash scripts/verify/test-paths.sh
suite_rc=$?
echo "   exit $suite_rc"

classes() {
    while IFS="$TAB" read -r class ere; do
        [ "$class" = ui-deps ] && continue
        printf '%s\n' "$1" | grep -qE -- "$ere" && echo "$class"
    done < "$TSV" | sort -u | paste -sd' ' -
}

echo "3. classes from $TSV"
vm=$(classes scripts/vm/x.sh)
ui=$(classes scripts/config-ui/public/x.js)
echo "   scripts/vm/x.sh -> $vm"
echo "   scripts/config-ui/public/x.js -> $ui"

bad=""
[ "$suite_rc" -eq 0 ] || bad="$bad test-paths-failed"
[ "$vm" = "t3 vm-only" ] || bad="$bad vm-class"
[ "$ui" = "ui" ] || bad="$bad ui-class"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
