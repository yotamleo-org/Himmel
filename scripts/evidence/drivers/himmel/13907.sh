#!/usr/bin/env bash
# evidence: listing and downloading the attachments of a Confluence page with 60 files gives all 60 when the service answers 25 at a time (https://developer.atlassian.com/cloud/confluence/rest/v2/api-group-attachment/)
# verify: fix
# mutate: scripts/jira/src/commands/confluence/attachments.ts::if (!next) return found;
# tools: bun
# not-shown: the real Confluence service, whose page size and links are taken from a stand-in here (https://developer.atlassian.com/cloud/confluence/rest/v2/intro/)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${HOME:?}/ev-13907.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/out" || fail "fixture folders"
cat > "$w/run.ts" <<'TS'
globalThis.fetch = (async (input: unknown) => {
  const url = new URL(String(input));
  if (url.pathname !== '/wiki/api/v2/pages/1/attachments') return new Response('made-up');
  const at = Number(url.searchParams.get('cursor') ?? 0);
  const results = Array.from({ length: Math.max(0, Math.min(25, 60 - at)) }, (_, i) => (
    { id: `a${at + i + 1}`, title: `file-${at + i + 1}.txt`, downloadLink: `/wiki/dl/${at + i + 1}` }));
  const _links = at + 25 < 60 ? { next: `/wiki/api/v2/pages/1/attachments?cursor=${at + 25}` } : {};
  return new Response(JSON.stringify({ results, _links }));
}) as typeof fetch;

const actions: Record<string, (...a: unknown[]) => Promise<void>> = {};
const program = {
  command(spec: string) {
    const chain = {
      description: () => chain,
      option: () => chain,
      action: (fn: (...a: unknown[]) => Promise<void>) => { actions[spec.split(' ')[0]] = fn; return chain; },
    };
    return chain;
  },
};
const { registerAttachments } = await import(`${process.env.SRC}/scripts/jira/src/commands/confluence/attachments.ts`);
registerAttachments(program);
if (process.argv[2] === 'list') await actions.attachments('1');
else await actions.download('1', undefined, { all: true, out: process.argv[3] });
TS

export SRC="$src" HOME="$w/home" HIMMEL_CONFIG_DIR="$w/conf" HIMMEL_SECRETS_KEYRING=off
export JIRA_EMAIL=someone@example.invalid JIRA_API_TOKEN=made-up JIRA_BASE_URL=https://jira.example.invalid JIRA_ALLOW_HOST=jira.example.invalid
unset CONFLUENCE_EMAIL CONFLUENCE_API_TOKEN CREDENTIALS_DIRECTORY HIMMEL_REPO

(cd "$w" && bun run.ts list > "$w/list" 2> "$w/err") || { cat "$w/err"; fail "the list command did not succeed"; }
echo "listed: $(grep -c . "$w/list")"
(cd "$w" && bun run.ts download "$w/out" > "$w/log" 2> "$w/err") || { cat "$w/err"; fail "the download did not succeed"; }
files=("$w/out"/*)
echo "downloaded: ${#files[@]}"
[ "$(grep -c . "$w/list")" -eq 60 ] || fail "the list is not complete"
[ "${#files[@]}" -eq 60 ] || fail "the download is not complete"
echo "EVIDENCE-CLAIM holds"
exit 0
