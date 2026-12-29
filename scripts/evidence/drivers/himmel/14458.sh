#!/usr/bin/env bash
# evidence: record.sh --lint prints every static refusal of a proof script at once, judges its class against the title, and runs nothing of it.
# not-shown: what a proof script prints when it runs, and the publish step's list of this computer's own names.
# verify: feature
# mutate: scripts/evidence/record.sh::lint_of="$2"; shift 2
set -u

root=$PWD
rec=$root/scripts/evidence/record.sh
[ -f "$rec" ] || { echo "EVIDENCE-CLAIM fails: recorder-absent"; exit 1; }
command -v node >/dev/null 2>&1 || { echo "setup: node not on PATH"; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "setup: python3 not on PATH"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-14458.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
cd "$w" || { echo "setup: no scratch directory"; exit 2; }

printf '# evidence: demo\n# not-shown: nothing\n# verify: fix\n: > ran\n' >good.sh
printf 'fix: [TEST-1] demo\n' >fix.txt
printf 'refactor: [TEST-1] demo\n' >refactor.txt
long=$(printf '%s' {a..z} {A..N})
printf '# evidence: demo\n# verify: fix\necho scripts/demo/%s.sh\ncd /ho%s/someone\necho a%sexample.com\n: > ran\n' "$long" me @ >bad.sh

lint() {
    out=$(bash "$rec" --lint "$@" 2>&1)
    rc=$?
    [ -z "$out" ] || printf '%s\n' "$out" | head -n 8 | sed 's/^/   /'
    echo "   exit $rc"
}
bad=""

echo "== a good script under its own title passes"
lint good.sh --title-file fix.txt
[ "$rc" = 0 ] && [ -z "$out" ] || bad="$bad good-rc$rc"

echo "== a script with four faults: every line at once"
lint bad.sh
[ "$rc" = 1 ] || bad="$bad faults-rc$rc"
for want in "driver-header bad.sh:1" "high-entropy bad.sh:3" "driver-secret-path bad.sh:4" "identity bad.sh:5"; do
    case "$out" in *"EVIDENCE-REFUSED $want"*) ;; *) bad="$bad missing-${want%% *}" ;; esac
done

echo "== a fix script under a refactor title is refused"
lint good.sh --title-file refactor.txt
[ "$rc" = 1 ] && [ "$out" = "EVIDENCE-REFUSED title-mismatch good.sh: class fix" ] || bad="$bad title-rc$rc"

echo "== nothing of either script ran"
if [ -e ran ]; then bad="$bad script-ran"; else echo "   no marker file"; fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
