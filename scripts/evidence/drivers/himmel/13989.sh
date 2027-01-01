#!/usr/bin/env bash
# evidence: a comment read of more than one page is refused when comments are deleted and added while it runs, and returns every comment when nothing changes (https://developer.atlassian.com/cloud/jira/platform/rest/v3/)
# verify: fix
# tools: bun
# mutate: scripts/jira/src/commands/comments.ts::throw new Error(`Comments changed while reading
# not-shown: a real Jira and its real page size, the fake request serves 100 per page; the built dist and the command line, a stand-in takes the argument parser's place (https://vitest.dev/guide/)
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off
cd "${EVIDENCE_REPO:-.}" || exit 2

command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
[ -f scripts/jira/src/commands/comments.ts ] || { echo "setup: no comments.ts"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-13989.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/conf" || { echo "setup: fixture folders"; exit 2; }

cat >"$w/run.ts" <<'TS'
const commander = { InvalidArgumentError: class extends Error {}, Command: class {} };
Bun.plugin({ name: "stand-in", setup: (build) => { build.module("commander", () => ({ exports: commander, loader: "object" })); } });
const { fetchAllComments } = await import(process.cwd() + "/scripts/jira/src/commands/comments.ts");
for (const [name, size, change] of [["unchanged", 150, ""], ["moved", 150, "move"], ["shrunk", 101, "drop"]] as const) {
  let list = Array.from({ length: size }, (_, i) => ({ id: String(i + 1) })), requests = 0;
  const req = async (_method: string, path: string) => {
    const at = Number(new URL(path, "https://example.invalid").searchParams.get("startAt"));
    const page = { comments: list.slice(at, at + 100), total: list.length };
    if (++requests === 1 && change) list = change === "move" ? [...list.slice(1), { id: "new" }] : list.slice(1);
    return page;
  };
  try {
    const got = (await fetchAllComments("ACME-1", req as never)).map((c: { id: string }) => c.id);
    console.log(`${name}: ${got.join() === list.map((c) => c.id).join() ? "all" : "LOST"}`);
  } catch (e) {
    console.log(`${name}: ${String(e).includes("Comments changed while reading") ? "refused" : String(e)}`);
  }
}
TS

out="$(HOME="$w/home" HIMMEL_CONFIG_DIR="$w/conf" bun "$w/run.ts" 2>&1)" || { echo "setup: the reader did not run: $out"; exit 2; }
printf '%s\n' "$out"
for want in "unchanged: all" "moved: refused" "shrunk: refused"; do
    grep -qx "$want" <<<"$out" || { echo "EVIDENCE-CLAIM fails: wanted $want"; exit 1; }
done
echo "EVIDENCE-CLAIM holds"
