#!/usr/bin/env bash
# Test for scripts/ci/check-lockfile-release-age.mjs.
#
# Runs against two lockfiles copied from the live tree (an npm package-lock.json
# and a bun.lock with a scoped package) and a --times file, so no registry is
# touched. The times file is built from the lint's own UNKNOWN output: every
# entry of the real lockfiles gets a publish time, then one is planted too new.
#
# Usage: bash scripts/ci/test-check-lockfile-release-age.sh
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
LINT="$HERE/check-lockfile-release-age.mjs"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
NPM_LOCK="$REPO_ROOT/scripts/himmel-run/package-lock.json"
BUN_LOCK="$REPO_ROOT/scripts/luna-vitals/bun.lock"
NOW="2026-10-23T00:00:00Z"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/h7173a.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

run() {
  local label="$1" want="$2"; shift 2
  node "$LINT" --now "$NOW" "$@" >"$tmp/out" 2>&1; rc=$?
  if [ "$rc" -eq "$want" ]; then pass "$label -> exit $want"; else fail "$label -> expected $want got $rc"; sed -n '1,6p' "$tmp/out"; fi
}
says() {
  if grep -qF -- "$2" "$tmp/out"; then pass "$1"; else fail "$1 (missing: $2)"; sed -n '1,6p' "$tmp/out"; fi
}

echo '{}' > "$tmp/empty.json"
printf '# no entries\n' > "$tmp/noallow.txt"

echo "== no publish times (the lookup failed) =="
run "an entry without a publish time is UNKNOWN" 2 --times "$tmp/empty.json" --allow "$tmp/noallow.txt" "$NPM_LOCK" "$BUN_LOCK"
says "npm entry is named" "UNKNOWN: scripts/himmel-run/package-lock.json: "
says "scoped bun entry is named" "@types/bun@"

ids=$(sed -n 's/^UNKNOWN: [^:]*: \(.*\) has no publish time$/\1/p' "$tmp/out" | sort -u)
[ -n "$ids" ] || { fail "no entries parsed from the real lockfiles"; exit 1; }
printf '%s\n' "$ids" | awk 'BEGIN { printf "{" } { printf "%s\"%s\":\"2020-01-01T00:00:00Z\"", (NR > 1 ? "," : ""), $0 } END { print "}" }' > "$tmp/old.json"

echo "== every entry old enough =="
run "all-old lockfiles pass" 0 --times "$tmp/old.json" --allow "$tmp/noallow.txt" "$NPM_LOCK" "$BUN_LOCK"
says "summary counts no young entry" "0 young"

echo "== a planted too-new entry =="
victim=$(printf '%s\n' "$ids" | grep '^@types/bun@' | head -1)
mk() { sed "s|\"$victim\":\"[^\"]*\"|\"$victim\":\"$1\"|" "$tmp/old.json" > "$tmp/planted.json"; }
mk "2026-10-22T00:00:00Z"
run "a 1-day-old release is refused" 1 --times "$tmp/planted.json" --allow "$tmp/noallow.txt" "$NPM_LOCK" "$BUN_LOCK"
says "the young entry is named with its age" "YOUNG: scripts/luna-vitals/bun.lock: $victim published 2026-10-22T00:00:00Z (1.0 days old"

mk "2026-10-20T00:00:00Z"
run "a release exactly 3 days old passes" 0 --times "$tmp/planted.json" --allow "$tmp/noallow.txt" "$NPM_LOCK" "$BUN_LOCK"

mk "2026-10-20T00:00:01Z"
run "a release 1 second short of 3 days is refused" 1 --times "$tmp/planted.json" --allow "$tmp/noallow.txt" "$NPM_LOCK" "$BUN_LOCK"

mk "2026-10-22T00:00:00Z"
run "--days 1 accepts a 1-day-old release" 0 --days 1 --times "$tmp/planted.json" --allow "$tmp/noallow.txt" "$NPM_LOCK" "$BUN_LOCK"

echo "== allowlist =="
printf '# GHSA-test security fix\n%s  GHSA-test\n' "$victim" > "$tmp/allow.txt"
mk "2026-10-22T00:00:00Z"
run "an allowlisted security fix passes" 0 --times "$tmp/planted.json" --allow "$tmp/allow.txt" "$NPM_LOCK" "$BUN_LOCK"
says "summary counts it as allowlisted" "1 allowlisted"

printf '%s\n' "other-pkg@9.9.9  some other fix" > "$tmp/allow-other.txt"
run "an allowlist for another entry does not help" 1 --times "$tmp/planted.json" --allow "$tmp/allow-other.txt" "$NPM_LOCK" "$BUN_LOCK"

printf '%s\n' "$victim" > "$tmp/allow-noreason.txt"
run "an allowlist line without a reason is a run failure" 2 --times "$tmp/planted.json" --allow "$tmp/allow-noreason.txt" "$NPM_LOCK" "$BUN_LOCK"
says "the reasonless line is named" "needs a reason"

echo "== timeboxed allowlist (until=) =="
printf '%s  until=2026-10-24  operator exception\n' "$victim" > "$tmp/allow-until-ok.txt"
run "an unexpired until= entry allowlists" 0 --times "$tmp/planted.json" --allow "$tmp/allow-until-ok.txt" "$NPM_LOCK" "$BUN_LOCK"
says "it counts as allowlisted" "1 allowlisted"

printf '%s  until=2026-10-23  operator exception\n' "$victim" > "$tmp/allow-until-today.txt"
run "an until= date equal to today is expired" 1 --times "$tmp/planted.json" --allow "$tmp/allow-until-today.txt" "$NPM_LOCK" "$BUN_LOCK"
says "the expiry is warned" "WARN: expired allowlist entry $victim (until 2026-10-23)"
says "the young entry fails again" "YOUNG: scripts/luna-vitals/bun.lock: $victim"

printf '%s  until=2026-10-01  operator exception\n' "$victim" > "$tmp/allow-until-past.txt"
run "an expired until= entry is ignored" 1 --times "$tmp/planted.json" --allow "$tmp/allow-until-past.txt" "$NPM_LOCK" "$BUN_LOCK"
says "the expiry is warned" "WARN: expired allowlist entry $victim (until 2026-10-01)"

run "RED control: the same young entry with no allowlist fails" 1 --times "$tmp/planted.json" --allow "$tmp/noallow.txt" "$NPM_LOCK" "$BUN_LOCK"

for bad in 2026-13-01 2026-02-30 20261024 tomorrow; do
  printf '%s  until=%s  operator exception\n' "$victim" "$bad" > "$tmp/allow-until-bad.txt"
  run "a malformed until=$bad is a run failure" 2 --times "$tmp/planted.json" --allow "$tmp/allow-until-bad.txt" "$NPM_LOCK" "$BUN_LOCK"
  says "the malformed line is named" "malformed until="
done

printf '%s  until=2026-10-26  operator exception\n' "$victim" > "$tmp/allow-until-max.txt"
run "an until= exactly 3 days ahead is accepted" 0 --times "$tmp/planted.json" --allow "$tmp/allow-until-max.txt" "$NPM_LOCK" "$BUN_LOCK"

printf '%s  until=2026-10-27  operator exception\n' "$victim" > "$tmp/allow-until-far.txt"
run "an until= more than 3 days ahead is a run failure" 2 --times "$tmp/planted.json" --allow "$tmp/allow-until-far.txt" "$NPM_LOCK" "$BUN_LOCK"
says "the overlong date is named" "more than 3 days ahead"

printf '%s  until=2099-01-01  operator exception\n' "$victim" > "$tmp/allow-until-2099.txt"
run "an until=2099-01-01 is a run failure" 2 --times "$tmp/planted.json" --allow "$tmp/allow-until-2099.txt" "$NPM_LOCK" "$BUN_LOCK"

printf '%s  until=2026-10-24\n' "$victim" > "$tmp/allow-until-noreason.txt"
run "an until= line without a reason is a run failure" 2 --times "$tmp/planted.json" --allow "$tmp/allow-until-noreason.txt" "$NPM_LOCK" "$BUN_LOCK"
says "the reasonless line is named" "needs a reason"

echo "== young plus unknown =="
sed 's|,"@types/node@[^"]*":"[^"]*"||; s|"@types/node@[^"]*":"[^"]*",||' "$tmp/planted.json" > "$tmp/partial.json"
run "a young entry wins over an unknown one" 1 --times "$tmp/partial.json" --allow "$tmp/noallow.txt" "$NPM_LOCK" "$BUN_LOCK"
says "the unknown entry is still reported" "UNKNOWN:"

echo "== default discovery =="
run "tracked lockfiles are found under --root" 2 --times "$tmp/empty.json" --allow "$tmp/noallow.txt" --root "$REPO_ROOT"
says "a real lockfile is scanned" "scripts/jira/package-lock.json"
if grep -q 'lanes/bench/fixtures' "$tmp/out"; then fail "benchmark fixture lockfiles must be skipped"; else pass "benchmark fixture lockfiles are skipped"; fi

echo "== --base: only what this change adds =="
repo="$tmp/repo"
mkdir -p "$repo/pkg"
cp "$NPM_LOCK" "$repo/pkg/package-lock.json"
g() { git -C "$repo" -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@"; }
if ! { g init -q -b main && g add -A && g commit -q -m base; }; then fail "could not build the base repo"; exit 1; fi
base=$(g rev-parse HEAD)
oldid=$(printf '%s\n' "$ids" | grep -v '^@types/' | head -1)

run "no change since the base has nothing to check" 0 --root "$repo" --base "$base" --times "$tmp/empty.json" --allow "$tmp/noallow.txt"
says "no entry is examined" "0 unique entries in 1 lockfile(s)"

node -e '
  const fs = require("fs"); const f = process.argv[1];
  const lock = JSON.parse(fs.readFileSync(f, "utf8"));
  lock.packages["node_modules/freshpkg"] = { version: "9.9.9", resolved: "https://registry.npmjs.org/freshpkg/-/freshpkg-9.9.9.tgz", integrity: "sha512-x" };
  fs.writeFileSync(f, JSON.stringify(lock, null, 2) + "\n");
' "$repo/pkg/package-lock.json"

printf '{"freshpkg@9.9.9":"2026-10-22T12:00:00Z"}\n' > "$tmp/fresh.json"
run "a new entry published 12 hours ago is refused" 1 --root "$repo" --base "$base" --times "$tmp/fresh.json" --allow "$tmp/noallow.txt"
says "the new entry is named" "YOUNG: pkg/package-lock.json: freshpkg@9.9.9 published 2026-10-22T12:00:00Z (0.5 days old"
says "only the new entry is examined" "1 unique entry in 1 lockfile(s)"

printf '{"freshpkg@9.9.9":"2026-10-01T00:00:00Z"}\n' > "$tmp/aged.json"
run "a new entry that is 22 days old passes" 0 --root "$repo" --base "$base" --times "$tmp/aged.json" --allow "$tmp/noallow.txt"

printf 'freshpkg@9.9.9  GHSA-test\n' > "$tmp/allow-fresh.txt"
run "a new allowlisted security fix passes" 0 --root "$repo" --base "$base" --times "$tmp/fresh.json" --allow "$tmp/allow-fresh.txt"

printf '{"freshpkg@9.9.9":"2026-10-01T00:00:00Z","%s":"2026-10-22T12:00:00Z"}\n' "$oldid" > "$tmp/base-young.json"
run "an entry already on the base is not checked" 0 --root "$repo" --base "$base" --times "$tmp/base-young.json" --allow "$tmp/noallow.txt"

node -e '
  const fs = require("fs"); const f = process.argv[1];
  const lock = JSON.parse(fs.readFileSync(f, "utf8"));
  lock.packages["node_modules/compat"] = { name: "actualpkg", version: "1.2.3", resolved: "https://registry.npmjs.org/actualpkg/-/actualpkg-1.2.3.tgz", integrity: "sha512-x" };
  fs.writeFileSync(f, JSON.stringify(lock, null, 2) + "\n");
' "$repo/pkg/package-lock.json"
printf '{"freshpkg@9.9.9":"2026-10-01T00:00:00Z","actualpkg@1.2.3":"2026-10-22T12:00:00Z"}\n' > "$tmp/alias.json"
run "an aliased entry is checked under its real package name" 1 --root "$repo" --base "$base" --times "$tmp/alias.json" --allow "$tmp/noallow.txt"
says "the real name is reported" "actualpkg@1.2.3 published 2026-10-22T12:00:00Z"

mkdir -p "$repo/other" && cp "$BUN_LOCK" "$repo/other/bun.lock"
run "a lockfile new since the base is checked whole" 2 --root "$repo" --base "$base" --times "$tmp/aged.json" --allow "$tmp/noallow.txt" "$repo/other/bun.lock"
says "its entries are examined" "UNKNOWN: other/bun.lock: "

echo "== lockfile shapes =="
nores="$tmp/nores"; mkdir -p "$nores"
printf '{"lockfileVersion":3,"packages":{"":{},"node_modules/noresolved":{"version":"2.0.0"},"node_modules/gitdep":{"version":"1.0.0","resolved":"git+ssh://git@github.com/x/y.git#abc"},"node_modules/noresolved/node_modules/bundled":{"version":"3.0.0","inBundle":true},"node_modules/tarball":{"version":"4.0.0","resolved":"https://codeload.github.com/x/y/tar.gz/abc"}}}\n' > "$nores/package-lock.json"
printf '{"noresolved@2.0.0":"2026-10-22T12:00:00Z"}\n' > "$tmp/nores-times.json"
run "an entry without resolved is checked" 1 --times "$tmp/nores-times.json" --allow "$tmp/noallow.txt" "$nores/package-lock.json"
says "the bundled entry is examined too" "UNKNOWN: $nores/package-lock.json: bundled@3.0.0 has no publish time"
says "only the registry entries are examined" "2 unique entries in 1 lockfile(s)"

echo "== every address is read =="
address() {
  printf '%s\n' "$3" > "$tmp/$2"
  run "$1" 1 --times "$tmp/aged.json" --allow "$tmp/allow-fresh.txt" "$tmp/$2"
  says "it is named: $4" "$2: $4 is taken from \"$5\""
}
npm_entry() { address "$1" package-lock.json "{\"packages\":{\"\":{},\"$2\":$3}}" "$4" "$5"; }
bun_entry() { address "$1" bun.lock "{\"packages\":{\"freshpkg\":$2,}}" "$3" "$4"; }
other="https://packages.example/freshpkg-9.9.9.tgz"
npm_entry "npm: another registry" node_modules/freshpkg "{\"version\":\"9.9.9\",\"resolved\":\"$other\"}" freshpkg@9.9.9 "$other"
npm_entry "npm: a git address" node_modules/freshpkg '{"version":"9.9.9","resolved":"git+ssh://git@git.example/x/y.git#abc"}' freshpkg@9.9.9 "git+ssh://git@git.example/x/y.git#abc"
npm_entry "npm: a tarball file" node_modules/freshpkg '{"version":"9.9.9","resolved":"file:freshpkg.tgz"}' freshpkg@9.9.9 "file:freshpkg.tgz"
npm_entry "npm: no version" node_modules/freshpkg "{\"resolved\":\"$other\"}" freshpkg@undefined "$other"
npm_entry "npm: bundled, with an address" node_modules/freshpkg "{\"version\":\"9.9.9\",\"inBundle\":true,\"resolved\":\"$other\"}" freshpkg@9.9.9 "$other"
npm_entry "npm: outside node_modules" lib/freshpkg "{\"version\":\"9.9.9\",\"resolved\":\"$other\"}" lib/freshpkg@9.9.9 "$other"
bun_entry "bun: another registry" "[\"freshpkg@9.9.9\",\"$other\",{},\"sha512-x\"]" freshpkg@9.9.9 "$other"
bun_entry "bun: a tarball address" "[\"freshpkg@$other\",{}]" freshpkg "$other"
bun_entry "bun: an address that ends like a version" '["freshpkg@https://packages.example/x@9.9.9",{}]' freshpkg "https://packages.example/x@9.9.9"
bun_entry "bun: a git address" '["freshpkg@github:x/y#abc",{},"x-y-abc"]' freshpkg "github:x/y#abc"
bun_entry "bun: a tarball file" '["freshpkg@file:freshpkg.tgz",{}]' freshpkg "file:freshpkg.tgz"
reg="https://registry.npmjs.org"
for path in otherpkg/-/otherpkg-9.9.9.tgz freshpkg/-/freshpkg-9.9.8.tgz freshpkg/-/../../otherpkg/-/otherpkg-9.9.9.tgz @x/freshpkg/-/freshpkg-9.9.9.tgz; do
  npm_entry "npm: registry path $path" node_modules/freshpkg "{\"version\":\"9.9.9\",\"resolved\":\"$reg/$path\"}" freshpkg@9.9.9 "$reg/$path"
  bun_entry "bun: registry path $path" "[\"freshpkg@9.9.9\",\"$reg/$path\",{},\"sha512-x\"]" freshpkg@9.9.9 "$reg/$path"
done
printf '%s\n' '{"@x/scoped@1.0.0":"2026-10-01T00:00:00Z"}' > "$tmp/scoped.json"
printf '{"packages":{"node_modules/@x/scoped":{"version":"1.0.0","resolved":"%s/@x/scoped/-/scoped-1.0.0.tgz"}}}\n' "$reg" > "$tmp/package-lock.json"
run "a scoped package at its own address passes" 0 --times "$tmp/scoped.json" --allow "$tmp/noallow.txt" "$tmp/package-lock.json"

bundled() {
  printf '%s\n' "$2" > "$tmp/package-lock.json"
  run "$1" 1 --times "$tmp/fresh.json" --allow "$tmp/noallow.txt" "$tmp/package-lock.json"
  says "it is examined" "YOUNG: "
}
bundled "a bundled direct dependency is read" '{"packages":{"":{"dependencies":{"freshpkg":"9.9.9"},"bundleDependencies":["freshpkg"]},"node_modules/freshpkg":{"version":"9.9.9","inBundle":true}}}'
bundled "a bundled dependency of a local folder is read" '{"packages":{"":{},"lib/a":{"version":"1.0.0"},"lib/a/node_modules/freshpkg":{"version":"9.9.9","inBundle":true}}}'
bundled "a package below a bundled direct dependency is read" '{"packages":{"":{},"node_modules/a":{"version":"1.0.0","inBundle":true},"node_modules/a/node_modules/freshpkg":{"version":"9.9.9","inBundle":true}}}'
bundled "a package bundled inside another package is read" '{"packages":{"":{},"node_modules/a":{"version":"1.0.0"},"node_modules/a/node_modules/freshpkg":{"version":"9.9.9","inBundle":true}}}'

printf '%s\n' '{"packages":{"":{},"lib/a":{"version":"1.0.0"},"node_modules/a":{"resolved":"lib/a","link":true},"node_modules/freshpkg":{"version":"9.9.9"}}}' > "$tmp/package-lock.json"
printf '%s\n' '{"packages":{"a":["a@workspace:lib/a"],"b":["b@file:lib/b",{}],"freshpkg":["freshpkg@9.9.9","https://registry.npmjs.org/freshpkg/-/freshpkg-9.9.9.tgz",{},"sha512-x"],}}' > "$tmp/bun.lock"
run "local folders and registry entries still pass" 0 --times "$tmp/aged.json" --allow "$tmp/noallow.txt" "$tmp/package-lock.json" "$tmp/bun.lock"
says "only the registry entries are examined" "1 unique entry in 2 lockfile(s), 0 young, 0 allowlisted, 0 unknown, 0 from another address"

printf '%s\n' '{"packages":{"node_modules/freshpkg":{"version":"9.9.9","resolved":"https://registry.npmjs.org/freshpkg/-/freshpkg-9.9.9.tgz"}}}' > "$repo/pkg/package-lock.json"
g add -A && g commit -q -m registry; base=$(g rev-parse HEAD)
printf '{"packages":{"node_modules/freshpkg":{"version":"9.9.9","resolved":"%s"}}}\n' "$other" > "$repo/pkg/package-lock.json"
run "--base: the same version from a new address is refused" 1 --root "$repo" --base "$base" --times "$tmp/aged.json" --allow "$tmp/noallow.txt"
g add -A && g commit -q -m moved; base=$(g rev-parse HEAD)
run "--base: an address already on the base is not checked" 0 --root "$repo" --base "$base" --times "$tmp/aged.json" --allow "$tmp/noallow.txt"

v1="$tmp/v1"; mkdir -p "$v1"
printf '{"lockfileVersion":1,"dependencies":{"foo":{"version":"1.0.0"}}}\n' > "$v1/package-lock.json"
run "a version-1 lockfile is a usage error" 2 --times "$tmp/empty.json" --allow "$tmp/noallow.txt" "$v1/package-lock.json"
says "the version is named" "lockfileVersion 1 has no \"packages\" map"

bunempty="$tmp/bunempty"; mkdir -p "$bunempty"
printf '{"lockfileVersion":1,"workspaces":{}}\n' > "$bunempty/bun.lock"
run "a bun.lock without packages is a usage error" 2 --times "$tmp/empty.json" --allow "$tmp/noallow.txt" "$bunempty/bun.lock"
says "bun.lock is named" 'bun.lock has no "packages" map'

echo "== usage errors =="
run "a bad --days is a usage error" 2 --days 0 --times "$tmp/empty.json" "$NPM_LOCK"

if [ "$failures" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$failures FAILED"
exit 1
