#!/usr/bin/env bash
# evidence: A T3 Code database that is there but cannot be read shows as an error on the Cost page, and a missing one still shows no T3 Code section.
# verify: fix
# mutate: scripts/config-ui/cost.ts::if (!turns && t3Db && mayExist(t3Db))
# tools: bun
# not-shown: the read of a WAL database with no writer through Apple's SQLite, which needs macOS (https://sqlite.org/wal.html#read_only_databases)
set -u

cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
command -v bun >/dev/null 2>&1 || { echo "setup: bun is absent"; exit 2; }
[ -f scripts/config-ui/cost.ts ] && [ -f scripts/config-ui/public/cost.js ] || { echo "setup: the cost reader or its page is absent"; exit 2; }
repo="$(pwd)"
w="$(mktemp -d "${TMPDIR:?}/ev-13307.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat >"$w/cost.ts" <<'TS'
const [repo, home, t3] = process.argv.slice(2);
const { readCost } = await import(`${repo}/scripts/config-ui/cost.ts`);
const { renderCost } = await import(`${repo}/scripts/config-ui/public/cost.js`);
const m = readCost({ HOME: home, T3CODE_HOME: t3, HIMMEL_USAGE_STORE: `${home}/usage` });
const html = renderCost(m, { open: [] });
console.log(`${m.t3.state} ${html.includes("T3 Code database is there but cannot be read") ? "explained" : html.includes("T3 Code") ? "shown" : "hidden"}`);
TS

mkdir -p "$w/home" || { echo "setup: no scratch home"; exit 2; }
missing="$(HOME="$w/home" bun "$w/cost.ts" "$repo" "$w/home" "$w/t3home")" || { echo "setup: the cost reader did not run"; exit 2; }
mkdir -p "$w/t3home/userdata" || { echo "setup: no broken store"; exit 2; }
echo "not a database" >"$w/t3home/userdata/statev2.sqlite" || { echo "setup: no broken store"; exit 2; }
broken="$(HOME="$w/home" bun "$w/cost.ts" "$repo" "$w/home" "$w/t3home")" || { echo "setup: the cost reader did not run"; exit 2; }
echo "missing store: $missing"
echo "broken store: $broken"

[ "$missing" = "nostore hidden" ] || { echo "EVIDENCE-CLAIM fails: a missing store is not reported as missing"; exit 1; }
[ "$broken" = "error explained" ] || { echo "EVIDENCE-CLAIM fails: a store that cannot be read is not shown as an error"; exit 1; }
echo "EVIDENCE-CLAIM holds"
