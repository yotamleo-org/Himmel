#!/usr/bin/env bash
# parity.sh -- diff Check 25 verify output recorded on two hosts; exit 0 only when both agree.
# standalone-cli: operator — after recording the same evidence recording run locally and on a GCP runner
# parity.sh --run-local --ticket <K> --base <sha> --head <sha> --mutate <path::text[::+k] or path:line> --local-dir <dir> --remote-dir <dir>
set -uo pipefail

PROJECT='{
  exit, claim, text_hashes, driver_blob, toolchain, sandbox, opened_sha256, tools
}'
SIDES="before after mutant"

usage() {
    echo "usage: parity.sh --local-dir <dir> --remote-dir <dir> [--run-local --ticket <K> --base <sha> --head <sha> --mutate <path::text[::+k] or path:line>]" >&2
    echo "  a dir holds {before,after,mutant}/side.json and negative/{before-holds,mutate-blank}.txt (the refusal stderr)" >&2
    exit 2
}

local_dir="" remote_dir="" run_local=0 ticket="" base="" head="" mutate=""
while [ $# -gt 0 ]; do
    case "$1" in
        --local-dir) [ $# -ge 2 ] || usage; local_dir="$2"; shift 2 ;;
        --remote-dir) [ $# -ge 2 ] || usage; remote_dir="$2"; shift 2 ;;
        --run-local) run_local=1; shift ;;
        --ticket) [ $# -ge 2 ] || usage; ticket="$2"; shift 2 ;;
        --base) [ $# -ge 2 ] || usage; base="$2"; shift 2 ;;
        --head) [ $# -ge 2 ] || usage; head="$2"; shift 2 ;;
        --mutate) [ $# -ge 2 ] || usage; mutate="$2"; shift 2 ;;
        *) usage ;;
    esac
done
[ -n "$local_dir" ] && [ -n "$remote_dir" ] || usage
command -v jq > /dev/null 2>&1 || { echo "parity: jq is required" >&2; exit 2; }

refusal_of() {
    sed -n 's/^EVIDENCE-REFUSED \([a-z-]*\).*/\1/p' "$1" 2> /dev/null | head -n 1
}

run_local_side() {
    local root side path blank src out
    root="$(git rev-parse --show-toplevel)" || { echo "parity: not in a git checkout" >&2; exit 2; }
    [ -n "$ticket" ] && [ -n "$base" ] && [ -n "$head" ] && [ -n "$mutate" ] || usage
    path="${mutate%%:*}"
    out="$(mkdir -p "$local_dir" && cd "$local_dir" && pwd)" || exit 2
    rm -rf "$out/before" "$out/after" "$out/mutant" "$out/negative"
    mkdir -p "$out/negative" || exit 2
    rec() { (cd "$root" && bash scripts/evidence/record.sh --mode verify --ticket "$ticket" --driver-ref "$head" "$@"); }
    local num="${ticket#*-}" project drv="" before=fails control=holds
    project="$(printf '%s' "${ticket%%-*}" | tr '[:upper:]' '[:lower:]')"
    if git -C "$root" show "$head:scripts/evidence/drivers/$project/$num.sh" > "$out/driver.sh" 2>/dev/null; then
        drv="$(cd "$root" && bash scripts/evidence/record.sh --print-header "$out/driver.sh" | awk -F'\t' '$1 == "verify" { print $2 }')"
    fi
    rm -f "$out/driver.sh"
    [ "$drv" != refactor ] || { before=holds control=fails; }
    rec --side before --ref "$base" --expect "$before" --out "$out/before" > "$out/before.log" 2>&1 || true
    rec --side after --ref "$head" --expect holds --out "$out/after" > "$out/after.log" 2>&1 || true
    rec --side mutant --ref "$head" --expect fails --base "$base" --mutate "$mutate" --out "$out/mutant" > "$out/mutant.log" 2>&1 || true
    rec --side before --ref "$base" --expect "$control" --out "$out/negative/before-out" > "$out/negative/before-holds.txt" 2>&1 || true
    src="$(git -C "$root" show "$head:$path")" || { echo "parity: cannot read $path at $head" >&2; exit 2; }
    blank="$(awk 'NF == 0 { print NR; exit }' <<< "$src")"
    [ -n "$blank" ] || { echo "parity: $path has no blank line for the mutate-invalid control" >&2; exit 2; }
    rec --side mutant --ref "$head" --expect fails --base "$base" --mutate "$path:$blank" --out "$out/negative/mutant-out" > "$out/negative/mutate-blank.txt" 2>&1 || true
}

[ "$run_local" -eq 0 ] || run_local_side

fail=0
for side in $SIDES; do
    for d in "$local_dir" "$remote_dir"; do
        [ -s "$d/$side/side.json" ] || { echo "parity: missing $d/$side/side.json" >&2; fail=1; }
    done
    [ -s "$local_dir/$side/side.json" ] && [ -s "$remote_dir/$side/side.json" ] || continue
    l="$(jq -S "$PROJECT" "$local_dir/$side/side.json")" || { echo "parity: unreadable $local_dir/$side/side.json" >&2; fail=1; continue; }
    r="$(jq -S "$PROJECT" "$remote_dir/$side/side.json")" || { echo "parity: unreadable $remote_dir/$side/side.json" >&2; fail=1; continue; }
    if [ "$l" = "$r" ]; then
        echo "ok - $side matches"
    else
        echo "FAIL - $side differs (local vs remote):" >&2
        diff <(printf '%s\n' "$l") <(printf '%s\n' "$r") >&2
        fail=1
    fi
done

for pair in "before-holds:claim-mismatch" "mutate-blank:mutate-invalid"; do
    ctl="${pair%%:*}" want="${pair##*:}"
    lr="$(refusal_of "$local_dir/negative/$ctl.txt")" rr="$(refusal_of "$remote_dir/negative/$ctl.txt")"
    if [ "$lr" = "$want" ] && [ "$rr" = "$want" ]; then
        echo "ok - negative control $ctl refuses $want on both hosts"
    else
        echo "FAIL - negative control $ctl: local='$lr' remote='$rr' want='$want'" >&2
        fail=1
    fi
done

[ "$fail" -eq 0 ] || { echo "parity: MISMATCH" >&2; exit 1; }
echo "parity: local and remote Check 25 agree"
