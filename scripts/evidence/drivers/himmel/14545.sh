#!/usr/bin/env bash
# verify: fix
# mutate: scripts/luna-vitals/connectors/fetch/dataType.ts::seenTokens.add(pageToken);
# tools: bun
# evidence: the health-data fetch reads a made-up list of 250 pages to its end, and still fails when the same page token comes back
# not-shown: a live call to the health service, real page sizes, and why one data type needs more than 100 pages
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${HOME:?}/ev-14545.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

cat > "$w/check.ts" <<'TS' || fail "the check was not written"
const { fetchDataPoints } = await import(`${process.argv[2]}/scripts/luna-vitals/connectors/fetch/dataType.ts`);

let calls = 0;
let sent: string | undefined;
const served = (token: (n: number) => string | undefined) => async (url: string) => {
  calls++;
  if (calls > 400) throw new Error('the fake service gave up');
  const asked = new URL(url).searchParams.get('pageToken') ?? undefined;
  if (calls > 1 && asked !== sent) throw new Error(`request ${calls} did not carry the last page token`);
  const nextPageToken = token(calls);
  sent = nextPageToken;
  return { ok: true, status: 200, json: async () => ({ dataPoints: [{ n: calls }], nextPageToken }) };
};
const args = { dataTypeId: 'steps', accessToken: 'made-up', baseUrl: 'https://fake.invalid/v4' };
const fails = (why: string) => {
  console.log(`EVIDENCE-CLAIM fails: ${why}`);
  process.exit(1);
};

try {
  const points = await fetchDataPoints(args, served((n) => (n < 250 ? `p${n}` : undefined)));
  console.log(`250 made-up pages: ${calls} read, ${points.length} points`);
  if (points.length !== 250) fails('pages are missing');
} catch (e) {
  fails(`250 made-up pages: stopped after ${calls}: ${(e as Error).message}`);
}

calls = 0;
try {
  await fetchDataPoints(args, served(() => 'same'));
  fails('a repeated token ended without an error');
} catch (e) {
  console.log(`repeated token: stopped after ${calls}: ${(e as Error).message}`);
  if (!(e as Error).message.includes('repeated page token')) fails('a repeated token was not caught');
}
console.log('EVIDENCE-CLAIM holds');
TS

bun "$w/check.ts" "$src"
