#!/usr/bin/env bash
# evidence: a Codex lane stopped as Codex is being started, or as the clean-up begins, ends its Codex process and leaves no job open.
# verify: fix
# mutate: scripts/codex/dispatch-codex-exec.sh::[ -z "$STOP_RC" ] ||
# not-shown: a real Codex process (https://github.com/openai/codex is not run; a stub stands in), and the interrupt and hang-up signals, which the launcher's suite sends
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
w="$(mktemp -d "${TMPDIR:?}/ev-13804.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
wt="$w/.claude/worktrees/wt"
mkdir -p "$wt" || exit 2

printf '#!/usr/bin/env bash\nexit 0\n' >"$w/quiet"
cat >"$w/sleeps" <<'SH'
#!/usr/bin/env bash
echo $$ > "$STOP_ROW/pid"
exec sleep 60
SH
cat >"$w/ends" <<'SH'
#!/usr/bin/env bash
echo $$ > "$STOP_ROW/pid"
SH
cat >"$w/early.sh" <<'SH'
trap 'if [ "$BASH_COMMAND" = "CODEX_CHILD_PID=\$!" ] && [ ! -e "$STOP_ROW/held" ]; then
    n=0; while [ ! -s "$STOP_ROW/pid" ] && [ "$n" -lt 200 ]; do sleep 0.05; n=$((n + 1)); done
    [ ! -s "$STOP_ROW/pid" ] || : > "$STOP_ROW/held"
    n=0; while [ ! -e "$STOP_ROW/sent" ] && [ "$n" -lt 400 ]; do sleep 0.05; n=$((n + 1)); done
fi' DEBUG
SH
: >"$w/late.sh"
cat >"$w/reap.sh" <<'SH'
: > "$STOP_ROW/held"
n=0; while [ ! -e "$STOP_ROW/sent" ] && [ "$n" -lt 400 ]; do sleep 0.05; n=$((n + 1)); done
: > "$STOP_ROW/reaped"
SH
chmod +x "$w/quiet" "$w/sleeps" "$w/ends"

cat >"$w/run.js" <<'JS'
const { spawn } = require("child_process");
const fs = require("fs"), path = require("path");
const [root, wt] = process.argv.slice(2);
const nap = ms => new Promise(done => setTimeout(done, ms));
const until = async (check, ms) => { for (const end = Date.now() + ms; !check() && Date.now() < end;) await nap(10); return check(); };
const read = file => { try { return fs.readFileSync(file, "utf8"); } catch { return ""; } };
const alive = pid => { try { process.kill(pid, 0); return true; } catch { return false; } };
(async () => {
  let failed = 0;
  for (const [moment, codex, hold] of [["early", "sleeps", "early.sh"], ["late", "ends", "late.sh"]]) {
    const dir = path.join(root, moment), jobs = path.join(dir, "jobs");
    fs.mkdirSync(jobs, { recursive: true });
    const out = fs.openSync(path.join(dir, "out"), "w");
    const child = spawn("bash", ["scripts/codex/dispatch-codex-exec.sh", "--worktree", wt, "--model", "stub-model", "do-it"], {
      detached: true, stdio: ["ignore", out, out],
      env: { ...process.env, HOME: dir, STOP_ROW: dir, BASH_ENV: path.join(root, hold), CODEX_EXEC_TIMEOUT: "20",
        CODEX_BIN: path.join(root, codex), CODEX_HOOK_TRUST_CHECK: path.join(root, "quiet"), CODEX_REAP_HELPER: path.join(root, moment === "late" ? "reap.sh" : "quiet"),
        CODEX_JOBS_DIR: jobs, HIMMEL_FLOW_RUNS_LEDGER: path.join(dir, "ledger") },
    });
    let rc;
    child.on("exit", (code, sig) => { rc = sig || code; });
    const held = await until(() => fs.existsSync(path.join(dir, "held")) || rc !== undefined, 15000) && rc === undefined;
    let sent = false;
    try { sent = process.kill(child.pid, "SIGTERM"); } catch {}
    fs.writeFileSync(path.join(dir, "sent"), "");
    const stopped = await until(() => rc !== undefined, 8000);
    const pid = Number(read(path.join(dir, "pid")));
    const started = Number.isSafeInteger(pid) && pid > 1;
    const running = started && alive(pid);
    if (running) process.kill(pid, "SIGKILL");
    try { process.kill(-child.pid, "SIGKILL"); } catch {}
    const open = fs.readdirSync(jobs).filter(name => name.endsWith(".json")).length;
    console.log(`Stopped at the ${moment} moment: held ${held ? "yes" : "no"}, exit ${rc}, Codex stub ${running ? "running" : "ended"}, jobs open ${open}`);
    const end = read(path.join(dir, "ledger")).trim().split("\n").filter(Boolean).map(JSON.parse).filter(row => row.ev === "end");
    if (!held || !sent || !stopped || rc !== 143 || !started || running || open || end.length !== 1 || end[0].exit_code !== rc ||
        (moment === "late" && !fs.existsSync(path.join(dir, "reaped")))) failed++;
  }
  console.log(failed ? `EVIDENCE-CLAIM fails: ${failed} of 2 stopped lanes did not end cleanly` : "EVIDENCE-CLAIM holds");
  process.exit(failed ? 1 : 0);
})();
JS
node "$w/run.js" "$w" "$wt"
