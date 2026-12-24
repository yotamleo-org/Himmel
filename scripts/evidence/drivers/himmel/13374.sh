#!/usr/bin/env bash
# evidence: a signed spec stays SPEC ok when only the time of its decision file changes, as a checkout does (https://git-scm.com/docs/git-checkout), and turns SPEC-STALE when a byte changes; a decision number taken before a review round is refused after its file is rewritten, one taken after the round is accepted.
# verify: fix
# mutate: scripts/telegram/chief-route.ts::if (Number(taken) <= Math.max(since.round, since.seed)) return older;
# tools: bun
# not-shown: a real branch switch, which spec-sign.test.ts runs (https://git-scm.com/docs/git-switch), the records signed on the station, and a broken line in the rulings ledger, which chief-route.test.ts covers
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

route="$PWD/scripts/telegram/chief-route.ts"
seal="$PWD/scripts/handover/chief-kit/critic-seal.sh"
rulings="$PWD/scripts/handover/chief-kit/rulings-in-force.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-filetime.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HIMMEL_CONSOLE=1
bad=""

echo "1. a signed spec with a pinned decision file"
mkdir "$w/signed" || fail "no folder for the signed spec"
cat >"$w/signed.ts" <<'TS'
import { createHash } from "node:crypto";
import { appendFileSync, readFileSync, rmSync, utimesSync } from "node:fs";
const [repo, scratchRoot] = process.argv.slice(2);
const { specCheck } = await import(`${repo}/scripts/jira/src/release/spec-sign.ts`);
const run = (args: string[], stdin = "") => {
  const p = Bun.spawnSync([process.execPath, ...args], { stdin: Buffer.from(stdin) });
  if (p.exitCode !== 0) throw new Error(p.stderr.toString().trim().split("\n")[0]);
  return JSON.parse(p.stdout.toString());
};
const sha = (path: string) => createHash("sha256").update(readFileSync(path)).digest("hex");
const f = run([`${repo}/scripts/telegram/testlib-capped-fold.ts`], JSON.stringify({ builder: "group", scratchRoot }));
const [spec, plan] = f.verdicts.slice(-2);
const proof = run([`${repo}/scripts/telegram/chief-route.ts`, "capped-fold", "--keys", f.keys.join(","), "--spec", f.spec, "--plan", f.plan, "--spec-return", spec, "--plan-return", plan]);
const record = { id: "O-1", kind: "spec", ts: new Date().toISOString(), keys: f.keys, spec_path: f.spec, spec_sha256: sha(f.spec), plan_path: f.plan, plan_sha256: sha(f.plan),
  verdicts: [spec, plan].map((path) => ({ path, sha256: sha(path) })), residuals: proof.carried.length, capped_carry: proof };
const check = (what: string) => {
  const out = specCheck({}, [f.keys[0]], null, { records: [record], signer: { records: [], unreadable: null, issues: null }, issues: null });
  console.log(`${what}: ${out.lines[0].split(" ").slice(0, out.lines[0].startsWith("SPEC ok") ? 2 : 1).join(" ")}`);
};
check("untouched");
const later = new Date(Date.now() + 3_600_000);
utimesSync(f.decision, later, later); check("only the file time changed");
appendFileSync(f.decision, "x"); check("one byte added");
rmSync(f.decision); check("file removed");
TS
got="$(bun "$w/signed.ts" "$PWD" "$w/signed" 2>"$w/err")" || fail "the signed spec could not be built: $(head -n 1 "$w/err")"
printf '%s\n' "$got" | sed 's/^/   /'
want='untouched: SPEC ok
only the file time changed: SPEC ok
one byte added: SPEC-STALE
file removed: SPEC-STALE'
[ "$got" = "$want" ] || bad="$bad signed-spec"

specs="$(cd "$w" && pwd -P)/state/specs"
mkdir -p "$specs/designs" "$specs/plans" "$specs/decisions" || fail "no specs folder"
bun "$route" round-seed --all "$specs" >/dev/null 2>&1 || fail "round-seed failed"
quote="start this ticket over from scratch"

round() {
    local spec="$specs/designs/$1-a.md" v sum
    v="$spec.critic-spec-r1.md"
    printf -- '---\ntickets: %s\n---\n# %s\n' "$1" "$1" >"$spec"
    sum="$(sha256sum "$spec" | cut -d' ' -f1)"
    printf 'critic return\n%s read %s\n- **M1** (major) still open\nSPEC FINDINGS 1\n' "${v##*/}" "$sum" >"$v"
    bash "$seal" "$v" "$spec" "$sum" >/dev/null 2>&1 || fail "cannot seal the round of $1"
}
number() {
    n="$(bash "$rulings" next-id --bucket "$w/state" 2>"$w/err")" || fail "next-id: $(head -n 1 "$w/err")"
    file="$specs/decisions/verbatim-decision-$n-order.txt"
    printf '%s operator: %s\n' "$1" "$quote" >"$file"
}
reset() { out="$(bun "$route" round-reset "$1" --decision "$n" --quote "$quote" --specs "$specs" 2>&1)"; rc=$?; }

echo "2. a number taken before the round, its file rewritten after it"
number ALPHA-1
round ALPHA-1
sleep 1
printf '%s operator: %s\n' ALPHA-1 "$quote" >"$file" || fail "cannot rewrite the decision file"
reset ALPHA-1
echo "   round-reset: exit $rc"
case "$rc:$out" in
    0:*) bad="$bad old-number-accepted" ;;
    *"is not newer than the latest round of ALPHA-1"*"next-id"*) ;;
    *) fail "refused for another reason: ${out%%$'\n'*}" ;;
esac

echo "3. a number taken after the round"
round BRAVO-2
number BRAVO-2
reset BRAVO-2
echo "   round-reset: exit $rc"
[ "$rc" = 0 ] || { bad="$bad new-number-refused"; echo "   ${out%%$'\n'*}"; }

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
