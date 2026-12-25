#!/usr/bin/env bash
# evidence: owe.sh without flock on the PATH (stock macOS) still creates the ledger on a first add, writes the row, and carries stdin metadata through its locked re-run.
# verify: fix
# mutate: scripts/handover/chief-kit/owe.sh::printf '%s' "$METADATA_RAW" | OWE_LEDGER_LOCKED=1 with_lock "$F.lock" bash "$0" "${OWE_ARGV[@]}"
set -u
# not-shown: a real macOS host, where flock(1) is absent (https://man7.org/); the PATH is rebuilt without it

w="$(mktemp -d -t ev-12714.XXXXXX)" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
src="$PWD/scripts/handover/chief-kit/owe.sh"
[ -f "$src" ] || { echo "setup: owe.sh is absent"; exit 2; }

mkdir -p "$w/bin" "$w/b1" "$w/b2"
for t in bash sh jq python3 git sed date tr head tail cat mktemp dirname basename rm mkdir sleep kill grep sort cut wc awk uname ln cp mv env id; do
    p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$w/bin/$t"
done
[ ! -e "$w/bin/flock" ] || { echo "setup: flock leaked into the scratch PATH"; exit 2; }
nf() { env -i HOME="$w" PATH="$w/bin" OWE_NOW_EPOCH=1800000000 bash "$src" "$@"; }

bad=""
echo "== a first add with no flock creates the ledger"
id="$(printf '%064d' 0)"
got="$(nf add --bucket "$w/b1" --chief c --kind ticket --text 'file the bug' --identity "$id" 2>&1)"
last="${got##*$'\n'}"
echo "   printed: ${last//"$w"/scratch}"
[ "$got" = o1 ] || bad="$bad first-add-not-o1"
[ -s "$w/b1/owed.jsonl" ] || bad="$bad ledger-missing"

echo "== metadata on stdin survives the locked re-run"
got="$(printf '{"actor":"chief","source_pr":7}' | nf add --bucket "$w/b2" --chief c --kind step --key ACME-1 --text 'step' --metadata-stdin 2>&1)"
echo "   printed: ${got##*$'\n'}"
[ "$got" = o1 ] || bad="$bad stdin-add-not-o1"
n="$(jq -r '.source_pr // empty' "$w/b2/owed.jsonl" 2>/dev/null | head -n 1)"
echo "   source_pr in the row: ${n:-none}"
[ "$n" = 7 ] || bad="$bad stdin-metadata-lost"

[ -z "$bad" ] || { echo "EVIDENCE-CLAIM fails:$bad"; exit 1; }
echo "EVIDENCE-CLAIM holds"
exit 0
