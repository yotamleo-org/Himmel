#!/usr/bin/env node
/**
 * grow-feed-log.mjs — grow-tent feed/watering log append tool.
 *
 * Deterministic APPEND half of the grow-feed-log skill (the extract half is
 * the LLM runbook in skills/grow-feed-log/SKILL.md). Appends ONE feed row to
 * the `## Log` table, or ONE product subsection to `## Products`, in
 * `<vault>/20-Areas/Grow/Grow-Feeding-Log.md`. Pure Node, no network, no LLM
 * — invoke with the Bash tool only, never a headless claude run.
 *
 * Idempotent per `--msg-id`, SCOPED PER MODE: the dedup match is anchored
 * to the tool's own `<!-- tg:<id> <mode> ...` provenance comment, so a
 * product-mode call and a feed-mode call sharing ONE msg-id (the SKILL.md
 * Step 0 flow: file a new product, then its feed row, same message) both
 * write — and free-form note/body text merely CONTAINING a `tg:<id> <mode>`
 * -looking token (accidentally, or via a prompt-injected extraction) can't
 * false-trigger a skip, since `<!--`/`-->` are neutralized in all
 * operator/LLM-authored text before it lands in the file. A product-mode
 * re-run for an already-present `### <product>` heading is ALSO a no-op,
 * independently, even under a fresh msg-id. Product body text additionally
 * has heading-shaped line starts entity-escaped (`## x` → `&#35;# x`), so
 * no body line can terminate the `## Products` block it is inserted into
 * (the heading-escape rule).
 *
 * Usage:
 *   node grow-feed-log.mjs --mode feed --msg-id <id> --sender <name> \
 *       --date <YYYY-MM-DD> --vessel <text> [--water <text>] \
 *       [--product <name>] [--dose <text>] [--ec <text>] \
 *       [--note-file <path>] [--ts <iso>] [--vault <path>] [--dry-run]
 *
 *   node grow-feed-log.mjs --mode product --msg-id <id> --sender <name> \
 *       --product <name> --body-file <path> [--ts <iso>] [--vault <path>] \
 *       [--dry-run]
 *
 * Exit codes:
 *   0 — appended, or skipped because already-logged / product-exists,
 *       or --dry-run printed the would-be write
 *   1 — bad usage / missing required arg or flag value (--msg-id,
 *       --mode-specific flags, a flag given with no following value, a
 *       flag-shaped token where a value belongs, an explicitly blank value
 *       — `--vault ""` must never fall through to the default vault — a
 *       flag inapplicable to the selected --mode, a malformed --msg-id
 *       (charset [A-Za-z0-9._:-]) or --date (YYYY-MM-DD), an invalid
 *       --product name, an unreadable --note-file/--body-file path)
 *   2 — env unusable (vault missing / missing .obsidian/ marker, target file
 *       missing, no `## Log` table / `## Products` section, no --sender,
 *       path-safety violation, read/write failure, a concurrent-write race
 *       lost after retrying, a test-only env hook set without
 *       GROW_FEED_LOG_TEST_HOOKS=1)
 *
 * Writes are atomic (temp file + rename beside the target) — a crash or I/O
 * failure mid-write never leaves the operator's hand-kept log truncated.
 */
import { appendFileSync, existsSync, readFileSync, writeFileSync, statSync, renameSync, unlinkSync, realpathSync } from "node:fs";
import { resolve, join, dirname } from "node:path";
import { homedir } from "node:os";
import { splitLines, stripCR, frontmatterBounds, hasKey } from "./lib/frontmatter.mjs";

const TODAY = process.env.GROW_FEED_LOG_TODAY || new Date().toISOString().slice(0, 10);
const TARGET_REL = "20-Areas/Grow/Grow-Feeding-Log.md";

function die(code, msg) {
  process.stderr.write(`grow-feed-log: ${msg}\n`);
  process.exit(code);
}

/** Reject a required string flag whose value is blank AFTER trimming — never
 * on raw truthiness. A bare `if (!value)` guard is truthy for a
 * whitespace-only value (`" "`), which then sanitizes down to an empty
 * idempotency key / provenance field / table cell — the same silent
 * data-loss shape as the mode-scoping and boundary-safety dedup bugs fixed
 * earlier in this file. One shared validation point for every required
 * string flag, so a future new flag can't reintroduce this by hand-rolling
 * its own `!value` guard. Returns the trimmed value on success; dies with
 * `code` + `msg` otherwise. */
function requireNonBlank(value, code, msg) {
  const trimmed = String(value ?? "").trim();
  if (trimmed === "") die(code, msg);
  return trimmed;
}

function parseArgs(argv) {
  const a = { dryRun: false, mode: "feed" };
  for (let i = 0; i < argv.length; i++) {
    const k = argv[i];
    const next = () => {
      const v = argv[++i];
      if (v === undefined) die(1, `${k} requires a value.\n${USAGE}`);
      if (v.startsWith("--")) die(1, `${k} requires a value (got the flag-like token ${v}).\n${USAGE}`);
      return v;
    };
    switch (k) {
      case "-h": case "--help": a.help = true; break;
      case "--dry-run": a.dryRun = true; break;
      case "--vault": a.vault = next(); break;
      case "--mode": a.mode = next(); break;
      case "--msg-id": a.msgId = next(); break;
      case "--sender": a.sender = next(); break;
      case "--ts": a.ts = next(); break;
      case "--date": a.date = next(); break;
      case "--vessel": a.vessel = next(); break;
      case "--water": a.water = next(); break;
      case "--product": a.product = next(); break;
      case "--dose": a.dose = next(); break;
      case "--ec": a.ec = next(); break;
      case "--note-file": a.noteFile = next(); break;
      case "--body-file": a.bodyFile = next(); break;
      default: die(1, `unknown arg: ${k}`);
    }
  }
  return a;
}

const USAGE = `Usage:
  node grow-feed-log.mjs --mode feed --msg-id <id> --sender <name> \\
      --date <YYYY-MM-DD> --vessel <text> [--water <text>] [--product <name>] \\
      [--dose <text>] [--ec <text>] [--note-file <path>] [--ts <iso>] \\
      [--vault <path>] [--dry-run]
  node grow-feed-log.mjs --mode product --msg-id <id> --sender <name> \\
      --product <name> --body-file <path> [--ts <iso>] [--vault <path>] [--dry-run]`;

function resolveVault(arg) {
  if (arg !== undefined) arg = requireNonBlank(arg, 1, `--vault requires a non-blank value.\n${USAGE}`);
  const candidate = arg || process.env.OBSIDIAN_VAULT_PATH || join(homedir(), "Documents", "luna");
  if (!existsSync(candidate) || !statSync(candidate).isDirectory()) {
    die(2, `vault path not found: ${candidate} (pass --vault or set OBSIDIAN_VAULT_PATH)`);
  }
  if (!existsSync(join(candidate, ".obsidian"))) {
    die(2, `missing vault marker (.obsidian/): ${candidate}`);
  }
  return resolve(candidate);
}

/** Positive containment proof: true iff `base` is `full` itself or an
 * ancestor of it, established by walking `full`'s parent chain (dirname)
 * until it either REACHES `base` — membership proven — or tops out at a
 * filesystem root — membership disproven. Both arguments must already be
 * absolute paths (resolve()/realpathSync output; the callers below
 * guarantee it).
 *
 * The shape is deliberate. The previous predicate INFERRED containment from
 * the shape of relative(base, full) — "doesn't start with '..', and
 * resolve()s back" — and was bypassed twice: a symlinked directory passed
 * the pure string comparison (CR round 2), and an absolute relative() result
 * neither starts with ".." nor changes under resolve(), so both guards passed
 * (CR round 4). A parent-chain walk proves the membership relation directly
 * instead of interpreting an escape-shaped string. Exported for the unit cases in
 * tests/test-grow-feed-log.sh (Test 22). */
export function isContainedIn(base, full) {
  let cur = full;
  for (;;) {
    if (cur === base) return true;
    const parent = dirname(cur);
    if (parent === cur) return false;
    cur = parent;
  }
}

/** Refuse (exit 2) unless `full` is PROVEN inside `base` (isContainedIn).
 * Shared by both the lexical containment check (resolve()d path strings,
 * cheap, runs even when `full` doesn't exist yet) and the real-path
 * re-check below (realpathSync output, resolves through symlinks,
 * needs both paths to exist). `label` is folded into the error message to
 * distinguish which check failed. */
function assertContained(base, full, label) {
  if (!isContainedIn(base, full)) {
    die(2, `path-safety: refusing to write outside the vault${label ? ` (${label})` : ""}: ${full}`);
  }
}

/** Break any literal `<!--` / `-->` sequence so operator/LLM-authored text
 * can never forge a well-formed HTML comment — in particular our own
 * `tg:<id> <mode>` provenance marker, which the idempotency dedup below
 * anchors to that exact comment form. Entity-escapes rather than stripping,
 * so the text stays legible. */
function neutralizeComments(s) {
  return String(s).replace(/<!--/g, "&lt;!--").replace(/-->/g, "--&gt;");
}

/** Break any heading-shaped line start — a line-initial `#` followed by up
 * to five more `#`s and then whitespace or end-of-line (the ATX heading
 * grammar Obsidian itself renders) — by entity-escaping that FIRST `#` to
 * `&#35;`: the same escape-not-strip posture as neutralizeComments above, so
 * the text stays legible. Applied to product BODY text only, at the same
 * single chokepoint: findProductsBlock/productHeadingExists below decide
 * section membership and product identity from `^## …` / `^### …` line
 * shapes, so a body line reading as a heading could otherwise PREMATURELY
 * TERMINATE the `## Products` block it is inserted into —
 * content inside the section ending the section, the third door into the
 * same room as the `relative()` containment and `\b` dedup-boundary bugs,
 * both of which were replaced with proven relations for exactly this
 * reason: membership must not be inferred from an escape-shaped proxy over
 * caller-controlled bytes. After this escape, every line the tool inserts
 * into the section provably starts with a non-`#` byte, so no caller text
 * can form a section terminator or forge a `### <name>` product heading.
 * Table cells never need this: sanitizeCell collapses newlines, and a cell
 * sits mid-line inside a `| … |` row, never at a line start. Idempotent by
 * construction — the escaped line starts with `&`, which no rule here
 * matches again. A `#`-run NOT followed by whitespace (`#5 bolt`,
 * `####### seven` — 7+ is not an ATX heading) is not a heading anywhere and
 * is left byte-identical. Exported for the unit cases in
 * tests/test-grow-feed-log.sh (Test 33). */
export function neutralizeHeadings(s) {
  return String(s).replace(/^#(?=#{0,5}(?:\s|$))/gm, "&#35;");
}

/** Escape `|`, collapse any run of CR/LF into a single space, neutralize
 * comment delimiters, trim. A table cell that skips this is a bug —
 * free-form operator/note text must never be able to break the `## Log`
 * table shape or forge a provenance comment. */
function sanitizeCell(s) {
  if (s == null) return "";
  return neutralizeComments(String(s).replace(/[\r\n]+/g, " ")).replace(/\|/g, "\\|").trim();
}

function crlfOf(lines) {
  return lines.length && lines[0].endsWith("\r") ? "\r" : "";
}

/** Temp-file path for an atomic write of `target`, in the SAME directory
 * (so the final rename is same-filesystem, hence atomic). The suffix is
 * overridable via GROW_FEED_LOG_TMP_SUFFIX for deterministic failure-mode
 * testing; defaults to pid+timestamp so concurrent invocations don't collide. */
function tmpPathFor(target) {
  const suffix = process.env.GROW_FEED_LOG_TMP_SUFFIX || `${process.pid}.${Date.now()}`;
  if (/[\\/:]/.test(suffix)) {
    die(2, `path-safety: GROW_FEED_LOG_TMP_SUFFIX must not contain path separators or ':' (got: ${suffix})`);
  }
  return `${target}.tmp.${suffix}`;
}

/** Atomic replace guarded by the exact snapshot used to derive `content`.
 * The temp file keeps crash safety: `target` is untouched until the final
 * same-filesystem rename. Immediately before that rename, re-read `target`
 * and refuse with code ESTALE if it no longer byte-matches `expectedContent`.
 * The caller then re-reads and rebuilds its additive insert from the current
 * file, so an Obsidian autosave can never be silently overwritten by a stale
 * snapshot. */
function writeAtomic(target, content, expectedContent) {
  const tmp = tmpPathFor(target);
  try {
    writeFileSync(tmp, content, "utf8");

    const concurrentAppendFile = process.env.GROW_FEED_LOG_BEFORE_RENAME_APPEND_FILE;
    if (concurrentAppendFile) {
      appendFileSync(target, readFileSync(concurrentAppendFile, "utf8"), "utf8");
      delete process.env.GROW_FEED_LOG_BEFORE_RENAME_APPEND_FILE;
    }

    if (readFileSync(target, "utf8") !== expectedContent) {
      const e = new Error("target changed since it was read");
      e.code = "ESTALE";
      throw e;
    }
    renameSync(tmp, target);
  } catch (e) {
    try { unlinkSync(tmp); } catch { }
    throw e;
  }
}

/** Locate the contiguous `| ... |` table immediately under `## Log`. Returns
 * `{tableEnd}` (exclusive index of the first line after the table — blank
 * line or next heading) or null if the heading or a table under it is
 * missing. */
function findLogTable(lines) {
  let headingIdx = -1;
  for (let i = 0; i < lines.length; i++) {
    if (/^##\s+Log\s*$/.test(stripCR(lines[i]))) { headingIdx = i; break; }
  }
  if (headingIdx === -1) return null;
  let i = headingIdx + 1;
  while (i < lines.length && stripCR(lines[i]).trim() === "") i++;
  if (i >= lines.length || !stripCR(lines[i]).trim().startsWith("|")) return null;
  while (i < lines.length && stripCR(lines[i]).trim().startsWith("|")) i++;
  return { tableEnd: i };
}

/** Locate the `## Products` block. Returns `{headingIdx, blockEnd}`
 * (blockEnd = exclusive index of the next H2 heading — e.g. `## Notes` —
 * or EOF) or null if `## Products` is absent. */
function findProductsBlock(lines) {
  let headingIdx = -1;
  for (let i = 0; i < lines.length; i++) {
    if (/^##\s+Products\s*$/.test(stripCR(lines[i]))) { headingIdx = i; break; }
  }
  if (headingIdx === -1) return null;
  let i = headingIdx + 1;
  while (i < lines.length && !/^##\s+\S/.test(stripCR(lines[i]))) i++;
  return { headingIdx, blockEnd: i };
}

function holdsMessage(content, msgId, mode) {
  for (const mark of content.matchAll(/<!--\s+tg:/g)) {
    const at = mark.index + mark[0].length;
    const said = content.startsWith(msgId, at) && /^\s+(feed|product)\s/.exec(content.slice(at + msgId.length));
    if (said && said[1] === mode) return true;
  }
  return false;
}

/** True iff a `### <product>` heading already exists — scoped to the
 * `## Products` block only (a `###` elsewhere in the file, e.g. inside a
 * product's own body prose, must never false-positive this check). */
function productHeadingExists(lines, product) {
  const block = findProductsBlock(lines);
  if (!block) return false;
  for (let i = block.headingIdx + 1; i < block.blockEnd; i++) {
    const said = /^###\s+([\s\S]*)$/.exec(stripCR(lines[i]));
    if (said && said[1].trimEnd() === product) return true;
  }
  return false;
}

/** Normalize + validate a `--product` name for use as BOTH the `### <name>`
 * heading text and the feed row's `[[#<name>]]` wikilink anchor — the same
 * normalized string feeds all three call sites (heading, wikilink,
 * productHeadingExists) so they can never disagree. Rejects rather than
 * silently mangles: a name that would corrupt the `## Log` table cell (`|`),
 * span multiple lines, read as a deeper heading (`#` prefix), forge an HTML
 * comment (`<!--`/`-->` — the same forgery surface the provenance dedup
 * below guards against), or be empty after trimming, is a usage error, not
 * something to auto-fix. Returns `{name}` or `{error}`. */
function normalizeProductName(raw) {
  const name = String(raw ?? "").trim();
  if (name === "") return { error: "must not be empty" };
  if (/[\r\n]/.test(name)) return { error: "must be a single line (no newlines)" };
  if (name.startsWith("#")) return { error: "must not start with '#' (would corrupt the heading level)" };
  if (name.includes("|")) return { error: "must not contain '|' (breaks the ## Log table cell and the wikilink anchor)" };
  if (name.includes("[[") || name.includes("]]")) return { error: "must not contain '[[' or ']]' (breaks the [[#<name>]] wikilink anchor out of its ## Products heading; single brackets are fine)" };
  if (name.includes("<!--") || name.includes("-->")) return { error: "must not contain '<!--' or '-->' (would forge a provenance comment)" };
  return { name };
}

/** Bump the frontmatter `updated:` scalar to TODAY, in place, preserving
 * every other byte. No-op if the file has no frontmatter or no `updated:`
 * key (never invents one — the target file already carries it, but this
 * keeps the tool honest if that ever changes). */
function bumpUpdated(content) {
  const lines = splitLines(content);
  const b = frontmatterBounds(lines);
  if (!b || !hasKey(lines, b.close, "updated")) return content;
  for (let i = 1; i < b.close; i++) {
    if (stripCR(lines[i]).startsWith("updated:")) {
      const crlf = lines[i].endsWith("\r") ? "\r" : "";
      lines[i] = `updated: ${TODAY}${crlf}`;
      break;
    }
  }
  return lines.join("\n");
}

function checkStrayTestHooks() {
  if (process.env.GROW_FEED_LOG_TEST_HOOKS !== "1") {
    const stray = ["GROW_FEED_LOG_TODAY", "GROW_FEED_LOG_TMP_SUFFIX", "GROW_FEED_LOG_SIMULATE_LOST_WRITE", "GROW_FEED_LOG_BEFORE_RENAME_APPEND_FILE"]
      .filter((k) => process.env[k] !== undefined);
    if (stray.length) {
      die(2, `test-only env hooks set without GROW_FEED_LOG_TEST_HOOKS=1: ${stray.join(", ")} — refusing a real write with test instrumentation active.`);
    }
  }
}

function validateArgs(args) {
  args.msgId = requireNonBlank(args.msgId, 1, `--msg-id required.\n${USAGE}`);
  if (!/^[A-Za-z0-9._:-]+$/.test(args.msgId)) {
    die(1, `--msg-id may only contain [A-Za-z0-9._:-] (it is the idempotency key embedded in a whitespace-delimited provenance field; whitespace or markup characters would make that field ambiguous).\n${USAGE}`);
  }
  if (args.mode !== "feed" && args.mode !== "product") die(1, `--mode must be 'feed' or 'product'.\n${USAGE}`);

  const FEED_ONLY = { "--date": args.date, "--vessel": args.vessel, "--water": args.water, "--dose": args.dose, "--ec": args.ec, "--note-file": args.noteFile };
  const PRODUCT_ONLY = { "--body-file": args.bodyFile };
  const wrongMode = Object.entries(args.mode === "feed" ? PRODUCT_ONLY : FEED_ONLY)
    .filter(([, v]) => v !== undefined).map(([f]) => f);
  if (wrongMode.length) die(1, `not applicable to --mode ${args.mode}: ${wrongMode.join(", ")}.\n${USAGE}`);

  if (args.mode === "feed") {
    args.date = requireNonBlank(args.date, 1, `--date required for --mode feed.\n${USAGE}`);
    if (!/^\d{4}-\d{2}-\d{2}$/.test(args.date)) {
      die(1, `--date must be YYYY-MM-DD (got: ${args.date}).\n${USAGE}`);
    }
    args.vessel = requireNonBlank(args.vessel, 1, `--vessel required for --mode feed.\n${USAGE}`);
  } else {
    args.product = requireNonBlank(args.product, 1, `--product required for --mode product.\n${USAGE}`);
    args.bodyFile = requireNonBlank(args.bodyFile, 1, `--body-file required for --mode product.\n${USAGE}`);
  }

  let productName;
  if (args.product !== undefined) {
    const norm = normalizeProductName(args.product);
    if (norm.error) die(1, `--product ${norm.error}.\n${USAGE}`);
    productName = norm.name;
  }

  args.sender = requireNonBlank(args.sender, 2, "refusing to write without --sender (access-gating delegated to telegram:access).");
  return productName;
}

function readNoteText(args) {
  if (args.mode === "feed" && args.noteFile !== undefined) {
    args.noteFile = requireNonBlank(args.noteFile, 1, `--note-file requires a non-blank value.\n${USAGE}`);
    try {
      return readFileSync(args.noteFile, "utf8");
    } catch (e) {
      die(e.code === "ENOENT" ? 1 : 2, `--note-file unreadable: ${args.noteFile} (${e.code || e.message})`);
    }
  }
  return "";
}

function readBodyText(args) {
  if (args.mode === "product") {
    try {
      return readFileSync(args.bodyFile, "utf8");
    } catch (e) {
      die(e.code === "ENOENT" ? 1 : 2, `--body-file unreadable: ${args.bodyFile} (${e.code || e.message})`);
    }
  }
  return "";
}

function resolveTargetFile(vaultArg) {
  const vault = resolveVault(vaultArg);
  const target = resolve(vault, TARGET_REL);

  assertContained(vault, target);
  if (!existsSync(target)) {
    die(2, `target file not found: ${TARGET_REL} (expected at ${target})`);
  }

  let realVault, realTarget;
  try {
    realVault = realpathSync(vault);
    realTarget = realpathSync(target);
  } catch (e) {
    die(2, `path-safety: could not resolve real path: ${e.code || e.message}`);
  }
  assertContained(realVault, realTarget, "symlink escape");

  process.stderr.write(`grow-feed-log: target vault=${vault} file=${target}\n`);
  return realTarget;
}

function buildFeedInsert(lines, args, productName, noteText, prov) {
  const table = findLogTable(lines);
  if (!table) die(2, `no ## Log table found in ${TARGET_REL}`);

  let nutrients = sanitizeCell(args.dose || "");
  if (productName) {
    const link = `[[#${productName}]]`;
    nutrients = nutrients ? `${nutrients} ${link}` : link;
  }

  const noteParts = [];
  const ecSan = sanitizeCell(args.ec || "");
  if (ecSan) noteParts.push(`EC ${ecSan}`);
  if (noteText.trim()) noteParts.push(sanitizeCell(noteText));
  const notePrefix = noteParts.join(" — ");
  const ecNotes = notePrefix ? `${notePrefix} ${prov}` : prov;

  const row = `| ${sanitizeCell(args.date)} | ${sanitizeCell(args.vessel)} | ${sanitizeCell(args.water || "")} | ${nutrients} | ${ecNotes} |`;
  return { insertLines: [row + crlfOf(lines)], anchorIdx: table.tableEnd, kind: "feed row" };
}

function buildProductInsert(lines, productName, bodyText, prov) {
  const block = findProductsBlock(lines);
  if (!block) die(2, `no ## Products section found in ${TARGET_REL}`);

  const prevBlank = block.blockEnd > 0 && stripCR(lines[block.blockEnd - 1]).trim() === "";
  const bodyLines = neutralizeHeadings(neutralizeComments(bodyText).replace(/\r\n/g, "\n")).split("\n");
  while (bodyLines.length && bodyLines[bodyLines.length - 1].trim() === "") bodyLines.pop();

  const section = [];
  if (!prevBlank) section.push("");
  section.push(`### ${productName}`);
  section.push("");
  section.push(prov);
  section.push(...bodyLines);
  section.push("");

  const crlf = crlfOf(lines);
  return { insertLines: section.map((l) => l + crlf), anchorIdx: block.blockEnd, kind: "product section" };
}

function tryWriteAtomic(realTarget, newContent, content, attempt, maxAttempts) {
  try {
    writeAtomic(realTarget, newContent, content);
    return true;
  } catch (e) {
    if (e.code === "ESTALE" && attempt < maxAttempts) return false;
    if (e.code === "ESTALE") {
      die(2, `lost a concurrent-write race: ${TARGET_REL} changed before the atomic replace after ${maxAttempts} attempts — no stale snapshot was written; re-run to retry.`);
    }
    die(2, `failed to write ${TARGET_REL}: ${e.code || e.message}`);
  }
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  if (args.help) { process.stdout.write(USAGE + "\n"); return; }

  checkStrayTestHooks();
  const productName = validateArgs(args);
  const noteText = readNoteText(args);
  const bodyText = readBodyText(args);
  const realTarget = resolveTargetFile(args.vault);

  const prov = `<!-- tg:${args.msgId} ${args.mode} from:${sanitizeCell(args.sender)} at:${sanitizeCell(args.ts || "")} -->`;
  const msgKeyDisplay = `tg:${args.msgId}`;
  const holdsIt = (content) => holdsMessage(content, args.msgId, args.mode);

  const MAX_ATTEMPTS = 2;
  let simulatedLossRemaining = Number(process.env.GROW_FEED_LOG_SIMULATE_LOST_WRITE || 0);

  for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt++) {
    let content;
    try {
      content = readFileSync(realTarget, "utf8");
    } catch (e) {
      die(2, `failed to read ${TARGET_REL}: ${e.code || e.message}`);
    }

    if (holdsIt(content)) {
      process.stdout.write(`⊘ grow-feed-log: skipped (already-logged): ${msgKeyDisplay}\n`);
      return;
    }

    const lines = splitLines(content);

    if (args.mode === "product" && productHeadingExists(lines, productName)) {
      process.stdout.write(`⊘ grow-feed-log: skipped (product-exists): ### ${productName}\n`);
      return;
    }
    if (args.mode === "feed" && productName && !productHeadingExists(lines, productName)) {
      die(2, `product not found in ## Products: ### ${productName} (run --mode product first)`);
    }

    const { insertLines, anchorIdx, kind } = args.mode === "feed"
      ? buildFeedInsert(lines, args, productName, noteText, prov)
      : buildProductInsert(lines, productName, bodyText, prov);

    if (args.dryRun) {
      process.stdout.write(insertLines.map(stripCR).join("\n") + "\n");
      process.stdout.write(`--- (dry-run) would append ${kind} to ${TARGET_REL} ---\n`);
      return;
    }

    const newLines = lines.slice(0, anchorIdx).concat(insertLines, lines.slice(anchorIdx));
    const newContent = bumpUpdated(newLines.join("\n"));

    if (!tryWriteAtomic(realTarget, newContent, content, attempt, MAX_ATTEMPTS)) continue;

    if (simulatedLossRemaining > 0) {
      simulatedLossRemaining--;
      try { writeFileSync(realTarget, content, "utf8"); } catch { }
    }

    let verifyContent;
    try {
      verifyContent = readFileSync(realTarget, "utf8");
    } catch (e) {
      die(2, `failed to verify write to ${TARGET_REL}: ${e.code || e.message}`);
    }
    const landed = holdsIt(verifyContent);

    if (landed) {
      process.stdout.write(`✓ grow-feed-log: appended ${kind} to ${TARGET_REL} (tg:${args.msgId})\n`);
      return;
    }

    if (attempt === MAX_ATTEMPTS) {
      die(2, `lost a concurrent-write race: could not verify the ${kind} landed in ${TARGET_REL} after ${MAX_ATTEMPTS} attempts (another process is likely writing this file concurrently) — re-run to retry.`);
    }
  }
}

const _argv1 = (process.argv[1] || "").replace(/\\/g, "/");
const _isMain = import.meta.main === true || _argv1.endsWith("grow-feed-log.mjs");

if (_isMain) {
  main().catch((e) => {
    process.stderr.write(`grow-feed-log: fatal: ${e && e.message ? e.message : e}\n`);
    process.exit(2);
  });
}
