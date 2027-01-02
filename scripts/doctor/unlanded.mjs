import process from "node:process";
import { gitIsNewEnough, resolves, scanBranches, topOfRepository } from "./branches.mjs";

const CLASSES = ["ACTIVE", "LANDED-ELSEWHERE", "STALE", "SUPERSEDED", "FIXTURE", "UNLANDED-LIVE"];
const USAGE = `Usage: unlanded-work.sh [--tsv] [--age-hours N] [--no-forge] [--class CLASS] [--base REF] [--health] [-h|--help]

  --tsv            One row per branch, tab-separated, no header:
                    CLASS  BRANCH  AHEAD  AGE_HOURS  AGED(0|1)  EVIDENCE  WORKTREE_PATH_OR_EMPTY
  --age-hours N    Age threshold in hours for the AGED flag (default 24).
  --no-forge       Skip the gh PR lookup; classification falls through to the
                    git-only rules.
  --class CLASS    Only report this class: ${CLASSES.join(" | ")}.
  --base REF       Compare against REF instead of origin/main.
  --health         Print only alarm lines (LOST-COMMITS / SWEEP-ERROR); empty =
                    healthy. Exit 1 when any alarm was printed. Excludes --tsv
                    and --class. Fetches missing merged PR heads by sha first
                    (objects only, no ref written). Names a branch whose commit
                    or tree cannot be read; does not check anything below the
                    tree: git fsck does.
  -h, --help       This message.

UNLANDED_BUDGET_SECS=N stops the scan after N seconds: --tsv then ends with
"PARTIAL <looked at> <of>", --health with a SWEEP-ERROR line.
UNLANDED_REMEMBER=1 keeps answers in ~/.himmel/state/unlanded-work: a later run
asks GitHub only for news and compares only what changed since.
`;

const say = (text) => process.stdout.write(`${text}\n`);
const warn = (text) => process.stderr.write(`unlanded-work: ${text}\n`);

function stop(text, status = 2) {
  warn(text);
  process.exit(status);
}

function readOptions(words) {
  const options = { tsv: false, ageLimit: 24, forge: true, only: "", baseRef: "origin/main", health: false };
  const value = (name, text) => (words.length ? words.shift() : stop(`${name} requires ${text}`));
  const on = {
    "--tsv": () => (options.tsv = true),
    "--no-forge": () => (options.forge = false),
    "--health": () => (options.health = true),
    "--base": () => (options.baseRef = value("--base", "a REF")),
    "--age-hours": () => {
      const text = value("--age-hours", "N");
      if (!/^\d+$/.test(text)) stop(`--age-hours must be a non-negative integer, got '${text}'`);
      options.ageLimit = Number(text);
    },
    "--class": () => {
      options.only = value("--class", "a value");
      if (!CLASSES.includes(options.only)) stop(`--class must be one of ${CLASSES.join("|")}, got '${options.only}'`);
    },
  };
  while (words.length) {
    const word = words.shift();
    if (word === "-h" || word === "--help") {
      process.stdout.write(USAGE);
      process.exit(0);
    }
    if (!Object.hasOwn(on, word)) stop(`unknown arg '${word}'`);
    on[word]();
  }
  if (options.health && (options.tsv || options.only)) stop("--health cannot be combined with --tsv or --class");
  return options;
}

function nothing(options, cause, hint) {
  warn(`${cause}${hint} — nothing to report`);
  if (!options.health) return 0;
  say(`SWEEP-ERROR (sweep) ${cause} — nothing was checked`);
  return 1;
}

const quoted = (text) => text.replace(/[^\w@%+=:,./-]/gu, "\\$&");

function report(options, { rows, partial }) {
  const count = (name) => rows.filter((row) => row.kind === name).length;
  const aged = rows.filter((row) => row.kind === "UNLANDED-LIVE" && row.aged).length;
  say(`unlanded-work: local branches ahead of ${options.baseRef}`);
  say(`  ${CLASSES.map((name) => `${name}=${count(name)}`).join("  ")} (aged=${aged})\n`);
  const part = (name, title) => {
    if (options.only && options.only !== name) return;
    const own = rows.filter((row) => row.kind === name);
    say(`== ${title} ==`);
    for (const row of own) say(`  ${row.name} (+${row.ahead}, age ${row.age}h)${row.aged ? " [AGED]" : ""} — ${row.evidence || "—"}`);
    if (!own.length) say("  (none)");
    say("");
    if (own.length && name === "LANDED-ELSEWHERE") dropCommands(own);
    if (own.length && name === "STALE") say("  No ready-to-run destructive command here on purpose: a STALE branch\n  may carry never-landed work that merely no longer applies against main.\n");
  };
  part("ACTIVE", "ACTIVE — open PR exists, no action needed");
  part("LANDED-ELSEWHERE", "LANDED-ELSEWHERE — safe to drop");
  part("STALE", "STALE — review before dropping");
  part("SUPERSEDED", "SUPERSEDED — head of a closed PR, review before dropping");
  part("FIXTURE", "FIXTURE — lane-quality test branch, never meant to land");
  part("UNLANDED-LIVE", "UNLANDED-LIVE — active work, never opened as a PR");
  if (partial) say(`PARTIAL ${partial.join(" ")}`);
}

function dropCommands(rows) {
  say("  Drop commands:");
  for (const { name, worktree } of rows) {
    if (!worktree) {
      say(`    git branch -D ${quoted(name)}`);
      continue;
    }
    say(`    git -C ${quoted(worktree)} status --short --ignored --untracked-files=all`);
    say("    # Save any files you need. Run cleanup from the parent checkout. Stop on failure.");
    say("    # Refused because the branch was never pushed? Push it, then run cleanup again.");
    say(`    # bash scripts/clean.sh --only ${quoted(worktree)} --only-allow-unmerged`);
  }
  say("");
}

async function main() {
  const options = readOptions(process.argv.slice(2));
  const top = topOfRepository();
  if (!top) return nothing(options, "not inside a git repo", "");
  process.chdir(top);
  if (!resolves(options.baseRef)) return nothing(options, `base ref '${options.baseRef}' does not resolve here`, " (fetch it, or pass --base)");
  if (!gitIsNewEnough()) return nothing(options, "git is older than 2.40", " (update git)");
  const answer = await scanBranches(options);
  if (options.health) {
    for (const line of answer.alarms) say(line);
    return answer.alarms.length ? 1 : 0;
  }
  if (!options.tsv) {
    report(options, answer);
    return 0;
  }
  for (const row of answer.rows) {
    if (!options.only || row.kind === options.only) say([row.kind, row.name, row.ahead, row.age, row.aged ? 1 : 0, row.evidence, row.worktree].join("\t"));
  }
  if (answer.partial) say(`PARTIAL ${answer.partial.join(" ")}`);
  return 0;
}

process.exitCode = await main();
