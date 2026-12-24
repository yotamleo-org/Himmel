#!/usr/bin/env bash
# evidence: poc.sh takes --billed as the billed opt-in with HIMMEL_BILLED_OK unset, still refuses a run with neither, the registry defines a worker-gcp profile that carries no bypass variable, and the profile matrix records a decision for it.
# verify: fix
# mutate: scripts/lanes/profile-matrix.json::"worker-gcp": {::+2
# not-shown: a real gcloud call, billed GCP spend, a booted microVM and a T3 thread launched on the worker-gcp profile; gcloud is a missing stub (https://cloud.google.com/sdk/gcloud)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/vm/microvm/poc.sh ] || fail "no poc.sh at this ref"
[ -f scripts/lanes/plugin-profiles.json ] || fail "no profile registry at this ref"

scratch="$(mktemp -d "${TMPDIR:?}/ev-13090.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$scratch"' EXIT

run_poc() {
    env -i PATH="$PATH" HOME="$scratch" GCLOUD="$scratch/no-gcloud" bash scripts/vm/microvm/poc.sh "$@" 2>&1
}

echo "1. no opt-in: refused with exit 2 and a message naming both opt-ins"
out="$(run_poc "$scratch/s" station run)"; rc=$?
printf 'rc=%s %s\n' "$rc" "$out"
[ "$rc" = 2 ] || fail "a run with no opt-in exited $rc, not 2"
grep -q -e '--billed' <<< "$out" || fail "the refusal does not name --billed"
grep -q 'HIMMEL_BILLED_OK=1' <<< "$out" || fail "the refusal does not name HIMMEL_BILLED_OK=1"

echo "2. --billed alone (leading and trailing) passes the gate and stops at the next check"
for form in "--billed|$scratch/s|station|run" "$scratch/s|station|run|--billed"; do
    IFS='|' read -r -a args <<< "$form"
    out="$(run_poc "${args[@]}")"; rc=$?
    printf 'rc=%s %s\n' "$rc" "$out"
    grep -q 'set GCP_WORKER_PROJECT' <<< "$out" || fail "--billed did not pass the opt-in gate ($form)"
done

echo "3. the registry defines worker-gcp and the resolver names it"
reg=scripts/lanes/plugin-profiles.json
node -e '
const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
const p = r.profiles["worker-gcp"];
if (!p) { console.log("missing"); process.exit(0); }
const text = JSON.stringify(p).replace(/\*_OK/g, "");
console.log("defined purpose=" + (String(p.purpose).startsWith("GCP live microVM") ? "gcp" : "other") + " gateAllow=" + p.gateAllow + " env=" + (p.env === undefined ? "none" : "set") + " bypass=" + /_OK|BYPASS/.test(text));
console.log("autocompact=" + r.t3ClaudeAutocompact.profiles.includes("worker-gcp"));
' "$reg" > "$scratch/profile.out" || fail "cannot read the registry"
cat "$scratch/profile.out"
grep -q '^defined purpose=gcp ' "$scratch/profile.out" || fail "worker-gcp is not defined"
grep -q 'gateAllow=true env=none bypass=false' "$scratch/profile.out" || fail "worker-gcp carries an env or a bypass variable"
grep -qx 'autocompact=true' "$scratch/profile.out" || fail "worker-gcp is not in t3ClaudeAutocompact.profiles"
node scripts/lanes/plugin-profiles.mjs --purposes > "$scratch/purposes.json" 2>&1 || fail "plugin-profiles.mjs --purposes failed"
grep -q '"worker-gcp"' "$scratch/purposes.json" || fail "plugin-profiles.mjs does not resolve worker-gcp"
echo "the resolver names worker-gcp"

echo "4. the profile matrix records a decision for worker-gcp"
[ -f scripts/lanes/profile-matrix.mjs ] || fail "no profile matrix at this ref"
node scripts/lanes/profile-matrix.mjs --check > "$scratch/matrix.out" 2>&1; rc=$?
cat "$scratch/matrix.out"
[ "$rc" = 0 ] || fail "profile-matrix --check exited $rc"
echo "the matrix decides every profile"

echo "EVIDENCE-CLAIM holds"
