#!/usr/bin/env bash
# Promise: the night run's list counts only when it names every driver exactly once.
# Layer: runs proofs-join.sh over synthetic parts.
# Nearest test: test-rerun-drivers.sh writes the rows the parts hold.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
. scripts/lib/prim.sh || exit 1
scratch=$(tmpdir) || exit 1
trap 'rm -rf "$scratch"' EXIT

fail=0
mkdir -p "$scratch/d"
for n in 1 2 3; do : > "$scratch/d/$n.sh"; done
row() { printf '%s/d/%s.sh\t%s\tdetail\n' "$scratch" "$1" "$2"; }
{ row 1 holds; row 2 broken; } > "$scratch/a"
row 3 holds > "$scratch/b"
row 2 broken > "$scratch/short"
repo=$(pwd -P)
join() { (cd "$scratch" && bash "$repo/scripts/evidence/proofs-join.sh" "$scratch/d" "$scratch/out" "$@") > /dev/null 2>&1; }
check() {
    local name=$1 want=$2 rc=0
    shift 2
    join "$@" || rc=$?
    if [ "$rc" = "$want" ]; then echo "ok   $name"; else echo "FAIL $name (rc $rc, want $want)"; fail=1; fi
}

check "a complete set passes" 0 "$scratch/a" "$scratch/b"
if [ "$(cut -f1 "$scratch/out-failing.tsv")" = "$scratch/d/2.sh" ]; then echo "ok   the failing list holds the broken driver only"; else echo "FAIL failing list"; fail=1; fi
printf 'elsewhere/3.sh\tholds\tdetail\n' > "$scratch/other"
check "a different driver with the same basename fails" 1 "$scratch/a" "$scratch/other"
check "a missing part fails" 1 "$scratch/a"
cut -f1 "$scratch/b" > "$scratch/paths"
check "a path without a result fails" 1 "$scratch/a" "$scratch/paths"
check "a short part fails" 1 "$scratch/short" "$scratch/b"
check "a driver twice fails" 1 "$scratch/a" "$scratch/b" "$scratch/b"
check "a part outside the working directory is refused" 2 "$scratch/a" "$repo/scripts/evidence/test-proofs-join.sh"
cat > "$scratch/gh" <<'STUB'
#!/usr/bin/env bash
case "$1" in
    run) echo "$AGE" ;;
    repo) [ "$FORK" != unknown ] || exit 1; echo "$FORK" ;;
esac
STUB
chmod +x "$scratch/gh"
for row in 108000:false:OK 108001:false:WARN 111600:false:WARN :false:WARN :true:INFO :unknown:INFO; do
    IFS=: read -r age fork level <<< "$row"
    out=$(AGE="$age" FORK="$fork" HIMMEL_DOCTOR_GH="$scratch/gh" HIMMEL_DOCTOR_STATE_DIR="$scratch/doctor" bash scripts/himmel-doctor.sh --root "$repo" --only C150 2>&1)
    if grep -Eq "^$level.*C150-proofs-night" <<< "$out"; then echo "ok   nightly age $row"; else echo "FAIL nightly age $row: $out"; fail=1; fi
done
exit "$fail"
