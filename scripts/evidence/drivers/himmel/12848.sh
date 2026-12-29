#!/usr/bin/env bash
# evidence: on macOS the lock holder's held() check treats a snapshot directory as unheld only when lsof exits 1 with empty output, and keeps it for a found holder, a timeout, a missing lsof, a warning, an unexpected status, a thrown runner and an unresolvable directory.
# mutate: scripts/cr/coderabbit-local.mjs::return !(out.status === 1 && String(out.stdout ?? '') === '' && String(out.stderr ?? '') === '');
# not-shown: a real lsof on a real Mac (the macOS-only tests in coderabbit-local.test.mjs cover it), the Linux /proc path and the rest of the lock holder's reaping
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
[ -f "$src/scripts/cr/coderabbit-local.mjs" ] || fail "run from the repo root"
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-12848.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

out=$(SRC="$src" W="$w" node --input-type=module -e '
  const { held } = await import(process.env.SRC + "/scripts/cr/coderabbit-local.mjs");
  if (typeof held !== "function") { console.log("   held() is not exported"); process.exit(3); }
  const dir = process.env.W;
  const err = (code) => Object.assign(new Error(code), { code });
  const cases = [
    ["clean no-match", false, { status: 1, stdout: "", stderr: "" }],
    ["holder found", true, { status: 0, stdout: "p123\n", stderr: "" }],
    ["holder with exit 1", true, { status: 1, stdout: "p123\n", stderr: "" }],
    ["timeout", true, { status: null, signal: "SIGTERM", error: err("ETIMEDOUT"), stdout: "", stderr: "" }],
    ["lsof missing", true, { status: null, error: err("ENOENT"), stdout: null, stderr: null }],
    ["warning on stderr", true, { status: 1, stdout: "", stderr: "lsof: WARNING" }],
    ["unexpected status", true, { status: 2, stdout: "", stderr: "" }],
  ];
  let bad = 0;
  const say = (name, want, got) => { console.log("   " + name + ": held=" + got + " (want " + want + ")"); if (got !== want) bad++; };
  for (const [name, want, res] of cases) say(name, want, held(dir, { platform: "darwin", lsof: () => res }));
  say("runner throws", true, held(dir, { platform: "darwin", lsof: () => { throw new Error("boom"); } }));
  say("directory gone", true, held(dir + "/gone", { platform: "darwin", lsof: () => ({ status: 1, stdout: "", stderr: "" }) }));
  process.exit(bad ? 1 : 0);
' 2>&1)
rc=$?
printf '%s\n' "$out"

if [ "$rc" = 0 ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: the macOS holder check answered wrongly or is absent (node exit $rc)"
exit 1
