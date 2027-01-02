// The first view of the Status page: top progress drawing, Needs you, and the open work by phase, or in order with its filters and the named pull requests on hold.
import { btn, fmt, isMergedPr, link, make, openBlockers, pct, plainTitle, prKeyOf, prLink, press, seg, span, stageOf, stepLabel } from "./status.js";
import { unreadList } from "./status-notes.js";
import { alertBlock } from "./status-alerts.js";
import { phaseView } from "./status-phases.js";

export { plainTitle };

const MIN = 60_000, HOUR = 60 * MIN, SHOWN = 25;
const FRONT_STATES = ["BEING BUILT", "WAITS FOR YOU", "IN REVIEW", "PART ON MAIN", "NOT KNOWN", "LET GO", "MERGING", "WAITING", "BLOCKED", "MERGED", "NOBODY", "WAITS", "NEXT"];
const FRONT_STATE = new RegExp(`^(${FRONT_STATES.join("|")})(?::\\s*|\\s+[—–-](?:\\s+|$)|$)`);
const FRONT_PRIO = /^(Highest|High|Medium|Low|Lowest)(?:[,;:]\s*|\.\s+|\s*[·—–]\s*|\s+-\s+|\s+(?=\()|\.?$)/i;
const KEYS = /\s*\((?:[A-Z][A-Z0-9]+-\d+[,;\s]*)+\)|\s*\b[A-Z][A-Z0-9]+-\d{2,}\b/g;
const OLD = { ledger: 2 * HOUR, needs: 24 * HOUR, order: 24 * HOUR, merged: 24 * HOUR };
const NAMES = { ledger: "The list of open work", needs: "Your own list", order: "The order of work", merged: "The list of merged changes" };
const PLACES = ["1", "2", "3", "4", "5", "6", "7"];
const GROUPS = [["running", "running"], ["waiting", "waiting"], ["unstarted", "not started"], ["dropped", "without an owner"]];
const RUN_STATES = new Set(["being built", "in review", "merging", "part on main"]);
const WAIT_STATES = new Set(["waits", "waiting", "blocked", "waits for you"]);
const REST_NOT_FOUND = "part on main, rest not found";
const NOBODY_STATES = new Set(["next", "nobody", "not known"]);
const WAIT_TICKET_STEPS = new Set(["todo/waits", "todo/held", "todo/locked", "todo/sign", "todo/proof", "todo/decide", "agent/blocked", "checks/parked"]);
const GENERIC_HOLD_NOTES = new Set(["On hold", "Waiting for you", "Also queued to merge", "Also in the merge queue"]);
const SECTION_NAMES = { front: "In front", behind: "Behind", work: "Other open work", audit: "From audits", tickets: "Other tickets in version", parked: "Parked or let go", done: "Done" };

export function parseFrontNote(note) {
  const m = FRONT_STATE.exec(note);
  if (!m) return { state: "", priority: "", text: note };
  const after = note.slice(m[0].length), p = FRONT_PRIO.exec(after);
  if (!p) return { state: m[1].toLowerCase(), priority: "", text: after };
  return { state: m[1].toLowerCase(), priority: p[1][0].toUpperCase() + p[1].slice(1).toLowerCase(), text: after.slice(p[0].length) };
}

export const ageWords = (ms) => {
  const m = Math.max(0, Math.floor(ms / MIN)), n = m < 60 ? [m, "minute"] : m < 48 * 60 ? [Math.floor(m / 60), "hour"] : [Math.floor(m / 1440), "day"];
  return m < 1 ? "less than a minute" : `${n[0]} ${n[1]}${n[0] === 1 ? "" : "s"}`;
};

/** "Your own list was last written 3 minutes ago." */
export function writtenLine(work, id, now) {
  const at = Date.parse(work?.lists?.[id] ?? ""), old = !Number.isFinite(at) || now - at > OLD[id], failed = Date.parse(work?.failed?.[id] ?? "");
  const written = Number.isFinite(at) ? `${NAMES[id]} was last written ${ageWords(now - at)} ago${old ? ". It is old, so this may not be true any more" : ""}.` : `${NAMES[id]} cannot be read here.`;
  const text = Number.isFinite(failed) ? `${written} It could not be read since ${ageWords(now - failed)} ago, so what stands here is from before.` : written;
  const p = make("p", old || Number.isFinite(failed) ? "w21-written w21-warn" : "w21-written", text);
  p.dataset.list = id;
  return p;
}

const pieces = (n) => `${fmt(n)} ${n === 1 ? "piece" : "pieces"} of work`;
const isAre = (n) => (n === 1 ? "is" : "are");
const sentences = (parts) => parts.filter(Boolean).join(" ");
const placeName = (place) => (place ? `Place ${place}` : "No place");
export const inPlace = (ui) => (r) => !ui.place || (ui.place === "none" ? !r.place : String(r.place) === ui.place);

/** The rows a filter leaves, and what they add up to. */
export function listCounts(work, ui) {
  const place = inPlace(ui), fits = (r) => place(r) && (!ui.who || (ui.who === "none" ? !r.who : r.who === ui.who));
  const parts = GROUPS.map(([id, name]) => [name, work[id].filter(fits).length]);
  const busy = GROUPS.reduce((n, [id]) => n + work[id].filter((r) => r.busy && fits(r)).length, 0);
  return { total: parts.reduce((n, [, count]) => n + count, 0), parts, busy };
}
export function totalLine(work, ui) {
  const { total, parts, busy } = listCounts(work, ui), of = ui.place ? ` in ${ui.place === "none" ? "no place" : `place ${ui.place}`}` : "", by = ui.who ? ` ${ui.who === "none" ? "without an owner" : `with ${ui.who}`}` : "";
  return [make("b", "", fmt(total)), `rows of open work${of}${by}`, ...parts.map(([name, n]) => make("span", "", `${fmt(n)} ${name}`)), make("span", "", `${fmt(busy)} of them worked on now`),
    ...(work.lost ? [make("span", "w21-warn", `${fmt(work.lost)} left out`)] : [])];
}

const canRead = (m) => m.sources?.git?.state === "ok" && !!m.sources.git.at;
const readToday = (m, now) => canRead(m) && new Date(m.sources.git.at).toDateString() === new Date(now).toDateString();
const hasList = (work, id) => Number.isFinite(Date.parse(work?.lists?.[id] ?? ""));
/** The list was taken out because nobody keeps it, so that it is not there is no fault. */
export const noLedger = (work) => work?.lists?.ledger === "none";
const defaultRepoOf = (m) => (m.prBase ? m.prBase.split("/").slice(-2).join("/") : "");

function askWords(m) {
  const { work, asks = [] } = m, ready = asks.filter((a) => a.now !== false), later = asks.length - ready.length;
  const unread = (work?.failed?.needs && `${NAMES.needs} could not be read again, so something may wait for you that is not here.`)
    || (work?.needsLost && m.owed?.state !== "failed" && `${fmt(work.needsLost)} ${work.needsLost === 1 ? "point" : "points"} of your own list could not be taken in, so ${work.needsLost === 1 ? "it is missing here or still shows its" : "they are missing here or still show their"} old text.`) || unreadList(m) || (m.owed?.state === "absent" && !hasList(work, "needs") ? "There is no list for you on this machine." : "");
  return {
    total: asks.length, ready: ready.length, laterCount: later, unread, later: later ? `${fmt(later)} more can wait` : "",
    first: ready.length ? `${fmt(ready.length)} ${ready.length === 1 ? "thing waits" : "things wait"} for you now. First: ${ready[0].text}.` : unread ? "" : "Nothing waits for you right now.",
  };
}
const leftOut = (n) => `${pieces(n)} of the list could not be taken in and ${isAre(n)} not on this page.`;
const lostWords = (m) => hasList(m.work, "ledger") && (m.sources?.db?.state === "error" || !!m.work?.failed?.ledger) && `${NAMES.ledger} could not be read again just now, so this is how it was before.`;
const behindWords = (m) => sentences([
  m.work?.failed?.order && `${NAMES.order} could not be read again just now, so this is how it was before.`,
  !m.work?.failed?.order && m.order?.unread && `${NAMES.order} could not be read, so it is not on this page.`,
  Object.keys(m.work?.failed ?? {}).some((id) => id.startsWith("audit:")) && "An audit could not be read again just now, so its pieces are as they were before.",
]);

function mergedTodayWords(m, merged, now) {
  if (merged.length) return `${fmt(merged.length)} ${merged.length === 1 ? "change was" : "changes were"} merged today, the last one: ${plainTitle(merged[0].title)}.`;
  if (readToday(m, now)) return "Nothing was merged today yet.";
  return canRead(m) ? "What was merged today is not known: the list was last read before today." : "What was merged today cannot be read here.";
}

function stuckWords(work, noList, lost, behind) {
  const { running, dropped, faster, lost: left } = work;
  const silent = new Set([...running, ...faster].filter((r) => r.why === "silent").map((r) => r.id)).size, nobody = dropped.length;
  const unowned = faster.filter((r) => !r.who).length, adrift = work.audit?.pieces.some((p) => p.state === "nobody");
  if (nobody || silent || noList || lost) {
    return sentences([
      noList || lost,
      behind,
      lost && !nobody && !silent && !left && !unowned && "Nothing was stuck then.",
      nobody && `Nobody works on ${pieces(nobody)} yet. The chief hands them out.`,
      silent && `${pieces(silent)} ${silent === 1 ? "is" : "are"} marked as running, but nothing was heard for over three hours.`,
    ]);
  }
  if (left || unowned || behind) {
    return sentences([
      behind,
      unowned || behind ? "Nothing on the list of open work is stuck." : "Nothing on this page is stuck.",
      unowned && `The order of work names nobody for ${pieces(unowned)}.`,
      left && `It is not known who has the ${pieces(left)} that could not be taken in.`,
    ]);
  }
  return adrift ? "Nothing that runs was silent for over three hours." : "Nothing. Every piece of work has somebody, and nothing that runs was silent for over three hours.";
}

export function nowWords(m, now = Date.now()) {
  const { work } = m, listed = hasList(work, "ledger"), asked = askWords(m), noList = !listed && !noLedger(work) && `${NAMES.ledger} cannot be read here.`;
  const lost = !noList && lostWords(m), behind = behindWords(m);
  const { running, waiting, merged, unstarted, faster, lost: left } = work;
  const first = faster.find((r) => r.state === "running");
  return {
    now: sentences([
      noList || lost,
      (listed || running.length + waiting.length > 0) && `${pieces(running.length)} ${isAre(running.length)} being done, and ${fmt(waiting.length)} ${waiting.length === 1 ? "waits" : "wait"} for something.`,
      unstarted.length && `${pieces(unstarted.length)} ${isAre(unstarted.length)} not started yet.`,
      left && leftOut(left),
      first && `First in line: ${first.text}.`,
      mergedTodayWords(m, merged, now),
    ]),
    you: sentences([asked.first, asked.later && `${asked.later}: steps that come later and questions.`, asked.unread]),
    stuck: stuckWords(work, noList, lost, behind),
  };
}

/** The order last changed at 14:05: “phones first”. */
export function orderChanged({ at, why }, now) {
  const when = new Date(at), day = when.toDateString() === new Date(now).toDateString() ? "" : `on ${when.toLocaleDateString("en-GB", { day: "numeric", month: "long" })} `;
  return `The order last changed ${day}at ${when.toTimeString().slice(0, 5)}: “${why}”.`;
}

const opened = new Set();
export function more(r) {
  const said = r.said?.filter(Boolean) ?? [r.waits && `Waits for: ${r.waits}`, r.wakes && `Ends when: ${r.wakes}`, r.next && `Next: ${r.next}`].filter(Boolean);
  if (!said.length && !r.key) return [];
  const box = make("details"), p = make("p", "", said.join(" · "));
  if (r.key) {
    const a = make("a", "w21-key", r.key);
    a.href = `#/status?t=${encodeURIComponent(r.key)}`;
    p.append(said.length ? " · " : "", a);
  }
  box.open = opened.has(r.id);
  box.ontoggle = () => { opened[box.open ? "add" : "delete"](r.id); };
  box.append(make("summary", "", "More"), p);
  return [box];
}

export function block({ id, title, count, lead, written, rows, all, go }) {
  const box = make("section", "w21-block"), head = make("h2", "", title), ul = make("ul");
  box.dataset.block = id;
  head.append(" ", make("span", "w21-count", count === null ? "–" : fmt(count)));
  const open = all === id, shown = open ? rows : rows.slice(0, SHOWN);
  ul.append(...shown.flatMap((li, i) => (li.dataset.place !== undefined && li.dataset.place !== shown[i - 1]?.dataset.place ? [make("li", "w21-place", placeName(Number(li.dataset.place))), li] : [li])));
  box.append(head, ...(lead ? [make("p", "", lead)] : []), ...written, ul);
  if (rows.length > SHOWN) {
    const b = btn("w21-btn", open ? `Show the first ${SHOWN}` : `Show all ${fmt(rows.length)}`, () => go({ all: open ? "" : id }));
    b.setAttribute("aria-expanded", String(open));
    box.append(b);
  }
  return box;
}

function collectSeenOpenPrs(m) {
  const seen = new Map();
  const add = (p) => {
    if (!p || isMergedPr(p)) return;
    const key = prKeyOf(p.repo, p.number);
    if (!seen.has(key)) seen.set(key, p);
  };
  for (const p of m.openPullRequests ?? []) add(p);
  for (const t of m.tickets ?? []) for (const p of t.prs ?? []) add(p);
  for (const t of m.otherLive ?? []) for (const p of t.prs ?? []) add(p);
  for (const p of m.loosePrs ?? []) add(p);
  return seen;
}

function heldPullRequestEntry(p) {
  const held = Boolean(p.hold) || Boolean(p.awaitingApproval) || p.pullStep === "Waiting for you" || p.pullStep === "On hold" || p.step === "checks/parked";
  if (!held) return null;
  const waitingYou = Boolean(p.awaitingApproval || p.pullStep === "Waiting for you" || p.hold?.who === "you" || p.who === "you");
  const rawNote = typeof p.note === "string" ? p.note.trim() : "";
  const reason = p.hold?.reason
    || (rawNote && !GENERIC_HOLD_NOTES.has(rawNote) ? rawNote : waitingYou ? "Waiting for your approval" : "No hold reason recorded");
  return {
    key: prKeyOf(p.repo, p.number),
    repo: p.repo ?? "",
    number: p.number,
    ticket: p.ticket ?? null,
    reason,
    who: p.hold?.who || p.who || (waitingYou ? "you" : "the chief"),
    since: p.hold?.since || p.since || null,
    waitingYou,
  };
}

/** All open pull requests on hold, each named with its repo, number and hold reason, oldest wait first. */
export function heldPullRequests(m) {
  const out = [];
  for (const p of collectSeenOpenPrs(m).values()) {
    const entry = heldPullRequestEntry(p);
    if (entry) out.push(entry);
  }
  const timeOf = (s) => { const t = Date.parse(s ?? ""); return Number.isFinite(t) ? t : Number.POSITIVE_INFINITY; };
  return out.sort((a, b) => timeOf(a.since) - timeOf(b.since) || a.number - b.number || a.repo.localeCompare(b.repo));
}

const normTitle = (s) => String(s ?? "").trim().toLowerCase().replace(/\s+/g, " ");
const strippedNorm = (s) => normTitle(String(s ?? "").replace(KEYS, ""));
const oncePieces = (pieces) => {
  const seen = new Set(), unit = (p) => (!p.ticket ? p.id : p.state === "letgo" ? `${p.ticket} ${p.note}` : p.ticket);
  return (pieces ?? []).filter((p) => !seen.has(unit(p)) && seen.add(unit(p)));
};
const lastNum = (n) => (n > 0 ? n : Number.MAX_SAFE_INTEGER);
const byDbWork = (a, b) => lastNum(a.place) - lastNum(b.place) || lastNum(a.rank) - lastNum(b.rank) || String(a.since ?? "").localeCompare(String(b.since ?? "")) || a.id.localeCompare(b.id);

function workBucket(r) {
  if (!r.who || r.why === "nobody" || r.stage === "nobody") return { bucket: "nobody", stateLabel: "nobody has it" };
  if (r.state === "running") return { bucket: "runs", stateLabel: r.why === "silent" ? "silent" : (r.stage || "runs") };
  if (r.state === "waiting") return { bucket: "waits", stateLabel: r.waits ? `waits for ${r.waits}` : (r.tags?.[0] || "waits") };
  return { bucket: "waits", stateLabel: r.waits ? `waits for ${r.waits}` : (r.stage || "not started") };
}

function partialMainOrderBucket(row, parsed) {
  const ownWord = parsed.state && parsed.state !== "part on main";
  if (row.state === REST_NOT_FOUND && (!ownWord || parsed.state === "merged")) {
    return row.wait ? { bucket: "waits", stateLabel: `${REST_NOT_FOUND}, waits for ${row.wait}` } : { bucket: "nobody", stateLabel: REST_NOT_FOUND };
  }
  if (row.state === "part on main" && row.wait && !ownWord) return { bucket: "waits", stateLabel: `part on main, waits for ${row.wait}` };
  return null;
}

function parsedOrderBucket(state, silent, waitText) {
  if (!state) return null;
  if (RUN_STATES.has(state)) return { bucket: "runs", stateLabel: silent ? "silent" : state };
  if (WAIT_STATES.has(state)) return { bucket: "waits", stateLabel: state === "waits for you" ? "waits for you" : waitText ? `waits for ${waitText}` : state };
  if (NOBODY_STATES.has(state)) return { bucket: "nobody", stateLabel: state === "next" ? "next" : "nobody has it" };
  return null;
}

function matchedOrderBucket(row, matched, fasterTwin, isTopNow, silent) {
  if (matched.some((w) => w.who && w.state === "running")) {
    return { bucket: "runs", stateLabel: silent ? "silent" : (matched.find((w) => w.stage)?.stage || "runs") };
  }
  if (matched.some((w) => w.who && (w.state === "waiting" || w.state === "open"))) {
    return { bucket: "waits", stateLabel: matched.some((w) => w.state === "open" && w.who) ? "not started" : "waits" };
  }
  if (isTopNow || (fasterTwin?.stage && RUN_STATES.has(fasterTwin.stage)) || ((row.place ?? "front") === "front" && fasterTwin?.who && fasterTwin.state === "running")) {
    return { bucket: "runs", stateLabel: silent ? "silent" : (fasterTwin?.stage || "running") };
  }
  return { bucket: "nobody", stateLabel: row.unread ? "not known" : "nobody has it" };
}

function orderBucket(row, parsed, matched, fasterTwin, isTopNow) {
  if (row.place === "parked" || row.state === "let go" || parsed.state === "let go") {
    return { bucket: "parked", stateLabel: row.state === "let go" || parsed.state === "let go" ? "let go" : "parked" };
  }
  const silent = matched.some((w) => w.why === "silent") || fasterTwin?.why === "silent";
  const matchedWait = matched.find((w) => w.waits)?.waits ?? "";
  const waitText = row.wait || matchedWait;
  const partialMain = partialMainOrderBucket(row, parsed);
  if (partialMain) return partialMain;
  const fromParsed = parsedOrderBucket(parsed.state, silent, waitText);
  if (fromParsed) return fromParsed;
  if (RUN_STATES.has(row.state)) return { bucket: "runs", stateLabel: silent ? "silent" : row.state };
  if (row.state === "waits" || waitText) return { bucket: "waits", stateLabel: waitText ? `waits for ${waitText}` : "waits" };
  if (row.landed) return { bucket: "nobody", stateLabel: "not known" };
  return matchedOrderBucket(row, matched, fasterTwin, isTopNow, silent);
}

function ticketBucket(m, t) {
  const running = (t.sessions ?? []).some((s) => s.kind !== "chief");
  const stg = stageOf(t.step);
  if (WAIT_TICKET_STEPS.has(t.step)) {
    const label = t.note ? t.note.toLowerCase() : stepLabel(m, t.step).toLowerCase();
    return { bucket: "waits", stateLabel: label };
  }
  if (running || (stg !== "todo" && stg !== "done")) {
    return { bucket: "runs", stateLabel: stepLabel(m, t.step).toLowerCase() };
  }
  const blockers = openBlockers(m, t);
  if (blockers.length > 0) return { bucket: "waits", stateLabel: `waits for ${blockers[0]}` };
  return { bucket: "nobody", stateLabel: stepLabel(m, t.step).toLowerCase() };
}

function skipMergedOrderRow(row, parsed) {
  return (row.state === "merged" || parsed.state === "merged") && !(row.state === "merged" && row.wait) && !row.landed && row.state !== REST_NOT_FOUND;
}

function orderReason(row, parsed, stateLabel, userView) {
  if (stateLabel === "not known" && row.why) return `Not known: ${row.why}`;
  if (stateLabel === "let go" && !userView && !(parsed.state === "let go" && parsed.text)) {
    return `Let go: ${row.state === "let go" && row.why ? row.why : "no reason is written down"}`;
  }
  if (stateLabel === "part on main" && row.state === "part on main" && row.why) return `Part on main: ${row.why}`;
  if (stateLabel.startsWith(REST_NOT_FOUND) && row.why) return `Not found: ${row.why}`;
  return "";
}

function orderWho(isParked, matched, bucket, fasterTwin) {
  if (isParked) return "";
  const own = matched.find((w) => w.who)?.who;
  if (own) return own;
  return (bucket === "runs" || (bucket === "waits" && fasterTwin?.state === "waiting")) && fasterTwin?.who ? fasterTwin.who : "";
}

function orderExtraFields(isParked, row, matched, fasterTwin, linkedAudits) {
  return {
    place: matched.find((w) => w.place)?.place ?? 0,
    silent: isParked ? false : (matched.some((w) => w.why === "silent") || fasterTwin?.why === "silent"),
    since: isParked ? null : (matched.map((w) => w.since).filter(Boolean).sort()[0] ?? fasterTwin?.since ?? null),
    pieceKeys: linkedAudits.filter((a) => !a.ticket && a.key).map((a) => a.key),
    waits: isParked ? "" : (row.wait || matched.find((w) => w.waits)?.waits || ""),
    wakes: matched.find((w) => w.wakes)?.wakes || "",
    next: matched.find((w) => w.next)?.next || "",
    worth: linkedAudits[0]?.worth ?? null,
    audit: linkedAudits[0]?.audit ?? "",
  };
}

function buildOrderItem(idx, row, ctx, rankCounter) {
  const parsed = parseFrontNote(row.note ?? "");
  const fasterTwin = ctx.consumeFasterMirror(row);
  if (skipMergedOrderRow(row, parsed) || !ctx.orderInVersion(row)) return null;
  const placeGroup = row.place ?? "front";
  const isParked = placeGroup === "parked" || row.state === "let go" || parsed.state === "let go";
  const matched = isParked ? [] : ctx.matchOrderWork(row);
  const linkedAudits = isParked ? [] : ctx.consumeOrderAudits(row, matched);
  const { bucket, stateLabel } = orderBucket(row, parsed, matched, fasterTwin, ctx.topNowSet.has(normTitle(row.title)));
  const section = bucket === "parked" ? "parked" : placeGroup;
  const reason = orderReason(row, parsed, stateLabel, ctx.userView);
  const orderRank = section === "front" || section === "behind" ? ++rankCounter[section] : 0;
  const keys = [...new Set([...(row.keys ?? []), ...matched.map((w) => w.key).filter(Boolean), ...linkedAudits.map((a) => a.ticket).filter(Boolean)])];
  if (bucket !== "parked") for (const k of keys) ctx.coveredTickets.add(k);
  const prs = isParked ? [] : ctx.collectPrs(keys, matched);
  const who = orderWho(isParked, matched, bucket, fasterTwin);
  const extra = orderExtraFields(isParked, row, matched, fasterTwin, linkedAudits);
  return {
    id: matched[0]?.id ?? `order:${placeGroup}:${idx}`,
    title: row.title,
    section,
    orderRank,
    place: extra.place,
    bucket,
    stateLabel,
    priority: parsed.priority,
    note: [parsed.text, reason].filter(Boolean).join(" · "),
    onMain: row.onMain ?? (row.state === "merged" ? "on main" : ""),
    moved: section === "behind" && ctx.movedSet.has(row.title),
    who,
    busy: isParked ? false : (matched.some((w) => w.busy) || ctx.hasLiveSession(keys)),
    silent: extra.silent,
    since: extra.since,
    keys,
    pieceKeys: extra.pieceKeys,
    prs,
    heldPrs: ctx.heldFor(prs),
    waits: extra.waits,
    wakes: extra.wakes,
    next: extra.next,
    worth: extra.worth,
    audit: extra.audit,
  };
}

function orderItems(rawOrder, ctx) {
  const rankCounter = { front: 0, behind: 0 }, out = [];
  for (const [idx, row] of rawOrder.entries()) {
    const item = buildOrderItem(idx, row, ctx, rankCounter);
    if (item) out.push(item);
  }
  return out;
}

function workAuditMerge(r, linked) {
  const primary = linked.length === 1 ? linked[0] : null;
  const useAuditTitle = primary && /^Row\s+\S+$/i.test(r.text.trim()) && primary.text;
  return {
    title: useAuditTitle ? primary.text : r.text,
    partOnMain: primary?.state === "part",
    note: primary?.note || "",
    waits: r.waits || primary?.waits || "",
    next: r.next || primary?.next || "",
    worth: primary?.worth ?? null,
    audit: primary?.audit ?? "",
  };
}

function remainingWorkItems(rows, ctx, fromFaster = false) {
  const out = [];
  for (const r of rows.sort(byDbWork)) {
    if (ctx.consumedWork.has(r.id) || (fromFaster && ctx.consumedFaster.has(r.id))) continue;
    if (!ctx.workInVersion(r)) continue;
    const linked = ctx.consumeWorkAudits(r);
    const { bucket, stateLabel } = workBucket(r);
    const keys = [...new Set([r.key, ...linked.map((p) => p.ticket)].filter(Boolean))];
    for (const k of keys) ctx.coveredTickets.add(k);
    const prs = ctx.collectPrs(keys, [r]);
    const merged = workAuditMerge(r, linked);
    const pieceKeys = linked.filter((p) => !p.ticket && p.key).map((p) => p.key);
    out.push({
      id: r.id,
      title: merged.title,
      section: "work",
      orderRank: 0,
      place: fromFaster ? 0 : (r.place || 0),
      bucket,
      stateLabel: merged.partOnMain && bucket === "runs" ? "part on main" : stateLabel,
      priority: "",
      note: merged.note,
      onMain: "",
      moved: false,
      who: r.who,
      busy: r.busy || ctx.hasLiveSession(keys),
      silent: r.why === "silent",
      since: r.since,
      keys,
      pieceKeys,
      prs,
      heldPrs: ctx.heldFor(prs),
      waits: merged.waits,
      wakes: r.wakes || "",
      next: merged.next,
      worth: merged.worth,
      audit: merged.audit,
    });
  }
  return out;
}

function remainingAuditItems(auditUnits, ctx) {
  const out = [];
  for (const p of auditUnits) {
    if (p.state === "main" || ctx.consumedAudit.has(p.id)) continue;
    if (!ctx.inVersion(p.version)) continue;
    ctx.consumedAudit.add(p.id);
    const bucket = p.state === "letgo" ? "parked" : p.state === "working" || p.state === "part" ? "runs" : p.state === "waits" ? "waits" : "nobody";
    const stateLabel = p.state === "letgo" ? "let go" : p.state === "part" ? "part on main" : p.state === "working" ? "runs" : p.state === "waits" ? (p.waits ? `waits for ${p.waits}` : "waits") : "nobody has it";
    const keys = p.ticket ? [p.ticket] : [];
    if (p.ticket && bucket !== "parked") ctx.coveredTickets.add(p.ticket);
    const prs = ctx.collectPrs(keys, []);
    out.push({
      id: p.id,
      title: p.text,
      section: bucket === "parked" ? "parked" : "audit",
      orderRank: 0,
      place: 0,
      bucket,
      stateLabel,
      priority: "",
      note: p.state === "letgo" && p.note ? `Let go: ${p.note}` : p.note,
      onMain: "",
      moved: false,
      who: p.state === "nobody" ? "" : p.who,
      busy: false,
      silent: false,
      since: null,
      keys,
      pieceKeys: !p.ticket && p.key ? [p.key] : [],
      prs,
      heldPrs: ctx.heldFor(prs),
      waits: p.waits,
      wakes: "",
      next: p.next,
      worth: p.worth,
      audit: p.audit,
    });
  }
  return out;
}

function remainingVersionTickets(m, ctx) {
  if (!m.version) return [];
  const out = [];
  for (const t of m.tickets ?? []) {
    if (stageOf(t.step) === "done" || ctx.coveredTickets.has(t.key)) continue;
    ctx.coveredTickets.add(t.key);
    const { bucket, stateLabel } = ticketBucket(m, t);
    const prs = ctx.collectPrs([t.key], []);
    out.push({
      id: `ticket:${t.key}`,
      title: t.title,
      section: "tickets",
      orderRank: 0,
      place: 0,
      bucket,
      stateLabel,
      priority: t.priority || "",
      note: "",
      onMain: "",
      moved: false,
      who: "",
      busy: (t.sessions ?? []).some((s) => s.kind !== "chief"),
      silent: false,
      since: t.changed || null,
      keys: [t.key],
      pieceKeys: [],
      prs,
      heldPrs: ctx.heldFor(prs),
      waits: openBlockers(m, t).join(", "),
      wakes: "",
      next: "",
      worth: null,
      audit: "",
    });
  }
  return out;
}

/** Whether the page shows the version that is being built, so that work on no version belongs to it. */
function isActiveVersion(m) {
  const ver = m.version?.name ?? null, runningVer = (m.versions ?? []).find((v) => !v.released && v.name !== "none" && v.total > v.done)?.name ?? null;
  return !ver || (!m.version?.released && (runningVer !== null ? ver === runningVer : (!(m.versions ?? []).length || ver === "none")));
}

function versionMatcher(m) {
  const ver = m.version?.name ?? null, activeVer = isActiveVersion(m);
  const inVersion = (v) => !ver || v === ver || ((activeVer || ver === "none") && (v == null || v === "none"));
  return { ver, activeVer, inVersion };
}

function splitWorkRows(work) {
  const ownById = new Map(), fasterOnly = [];
  if (work) {
    for (const r of [...(work.running ?? []), ...(work.waiting ?? []), ...(work.unstarted ?? []), ...(work.dropped ?? [])]) {
      if (!ownById.has(r.id)) ownById.set(r.id, r);
    }
    const seenFaster = new Set();
    for (const r of work.faster ?? []) {
      if (!ownById.has(r.id) && !seenFaster.has(r.id)) { seenFaster.add(r.id); fasterOnly.push(r); }
    }
  }
  return { ownWork: [...ownById.values()], fasterOnly };
}

const pushMap = (map, k, v) => { if (k) map.set(k, [...(map.get(k) ?? []), v]); };

function buildContext(m) {
  const work = m.work, { ver, activeVer, inVersion } = versionMatcher(m);
  const { ownWork, fasterOnly } = splitWorkRows(work);
  const byTitle = new Map(), byKey = new Map(), fasterByTitle = new Map();
  for (const r of ownWork) {
    pushMap(byTitle, normTitle(r.text), r);
    pushMap(byTitle, strippedNorm(r.text), r);
    if (r.key) pushMap(byKey, r.key, r);
  }
  for (const r of fasterOnly) {
    pushMap(fasterByTitle, normTitle(r.text), r);
    pushMap(fasterByTitle, strippedNorm(r.text), r);
  }
  const ticketByKey = new Map(), shownKeys = new Set();
  for (const t of m.tickets ?? []) { ticketByKey.set(t.key, t); shownKeys.add(t.key); }
  for (const t of m.otherLive ?? []) if (!ticketByKey.has(t.key)) ticketByKey.set(t.key, t);
  const heldByKey = new Map(heldPullRequests(m).map((h) => [h.key, h]));
  const auditUnits = oncePieces(work?.audit?.pieces ?? []);
  const auditByRowId = new Map(), auditByTicket = new Map();
  for (const p of auditUnits) {
    if (p.state === "main") continue;
    if (p.rowId) pushMap(auditByRowId, p.rowId, p);
    if (p.ticket && p.state !== "letgo") pushMap(auditByTicket, p.ticket, p);
  }
  const consumedWork = new Set(), consumedFaster = new Set(), consumedAudit = new Set(), coveredTickets = new Set();
  const defaultRepo = defaultRepoOf(m);
  const orderInVersion = (row) => {
    if (!ver) return true;
    const keys = row.keys ?? [];
    if (!keys.length) return activeVer;
    if (keys.some((k) => shownKeys.has(k))) return true;
    const otherVers = keys.map((k) => m.outside?.[k]?.version ?? ticketByKey.get(k)?.version).filter(Boolean);
    if (otherVers.length) return otherVers.some((v) => inVersion(v));
    return activeVer;
  };
  const takeAudits = (list) => {
    const taken = [];
    for (const p of list) if (!consumedAudit.has(p.id)) { consumedAudit.add(p.id); taken.push(p); }
    return taken;
  };
  const peekWorkAudits = (r) => {
    const seen = new Set(), list = [];
    for (const p of [...(auditByRowId.get(r.id) ?? []), ...(r.key ? (auditByTicket.get(r.key) ?? []) : [])]) {
      if (!consumedAudit.has(p.id) && !seen.has(p.id)) { seen.add(p.id); list.push(p); }
    }
    return list;
  };
  const workInVersion = (r) => {
    const effectiveVer = r.version && r.version !== "none" ? r.version : peekWorkAudits(r).find((p) => p.version && p.version !== "none")?.version ?? r.version;
    return inVersion(effectiveVer);
  };
  const ctx = {
    ownWork, fasterOnly, auditUnits, consumedWork, consumedFaster, consumedAudit, coveredTickets, inVersion, orderInVersion, workInVersion,
    movedSet: new Set(m.top?.moved ?? []), userView: !!m.userView,
    topNowSet: new Set((m.top?.front ?? []).filter((f) => f.now).map((f) => normTitle(f.title))),
    hasLiveSession: (keys) => keys.some((k) => (ticketByKey.get(k)?.sessions ?? []).some((s) => s.kind !== "chief")),
    heldFor: (prs) => prs.map((p) => heldByKey.get(prKeyOf(p.repo, p.number))).filter(Boolean),
    collectPrs: (keys, rows) => {
      const map = new Map();
      const add = (repo, number) => { const k = prKeyOf(repo, number); if (!map.has(k)) map.set(k, { repo, number }); };
      for (const k of keys) for (const p of ticketByKey.get(k)?.prs ?? []) if (!isMergedPr(p)) add(p.repo ?? defaultRepo, p.number);
      for (const r of rows) for (const n of r.prs ?? []) add(defaultRepo, n);
      return [...map.values()];
    },
    consumeFasterMirror: (row) => {
      const cands = [...(fasterByTitle.get(normTitle(row.title)) ?? []), ...(fasterByTitle.get(strippedNorm(row.title)) ?? [])];
      const hit = cands.find((w) => !consumedFaster.has(w.id));
      if (hit) consumedFaster.add(hit.id);
      return hit ?? null;
    },
    matchOrderWork: (row) => {
      const map = new Map();
      const tryAdd = (w) => { if (!consumedWork.has(w.id) && !map.has(w.id) && workInVersion(w)) map.set(w.id, w); };
      for (const w of byTitle.get(normTitle(row.title)) ?? []) tryAdd(w);
      for (const w of byTitle.get(strippedNorm(row.title)) ?? []) tryAdd(w);
      for (const k of row.keys ?? []) for (const w of byKey.get(k) ?? []) tryAdd(w);
      const matched = [...map.values()];
      for (const w of matched) consumedWork.add(w.id);
      return matched;
    },
    consumeOrderAudits: (row, matched) => {
      const list = [];
      for (const w of matched) {
        list.push(...takeAudits(auditByRowId.get(w.id) ?? []));
        if (w.key) list.push(...takeAudits(auditByTicket.get(w.key) ?? []));
      }
      for (const k of row.keys ?? []) list.push(...takeAudits(auditByTicket.get(k) ?? []));
      return list;
    },
    consumeWorkAudits: (r) => {
      const list = [...takeAudits(auditByRowId.get(r.id) ?? [])];
      if (r.key) list.push(...takeAudits(auditByTicket.get(r.key) ?? []));
      return list;
    },
  };
  return ctx;
}

/**
 * Every open (and parked/let-go) piece of work ONCE, in database order:
 * front lines, behind lines, remaining work rows by place/rank, audit-only pieces, and unrepresented version tickets.
 */
export function nowItems(m) {
  const ctx = buildContext(m);
  const rawOrder = m.order?.rows?.length
    ? m.order.rows
    : m.top
      ? [...(m.top.front ?? []).map((r) => ({ title: r.title, note: r.note, keys: [], place: "front" })), ...(m.top.parked ?? []).map((title) => ({ title, keys: [], place: "parked" }))]
      : [];
  return [
    ...orderItems(rawOrder, ctx),
    ...remainingWorkItems(ctx.ownWork, ctx, false),
    ...remainingWorkItems(ctx.fasterOnly, ctx, true),
    ...remainingAuditItems(ctx.auditUnits, ctx),
    ...remainingVersionTickets(m, ctx),
  ];
}

export const doneItems = (m) => (Array.isArray(m.closed) ? m.closed.filter((t) => t.step === "done/merged") : null);

/** For how much open work a row stands: each open ticket of this version counts once, on the first row that names it, and a row without one counts as one piece. */
export function weighWork(m) {
  const mine = new Set((m.tickets ?? []).filter((t) => stageOf(t.step) !== "done").map((t) => t.key)), left = new Set(mine);
  return (item) => (item.keys.some((k) => mine.has(k)) ? { tickets: item.keys.filter((k) => left.delete(k)).length, pieces: 0 } : { tickets: 0, pieces: 1 });
}

/** The counts of the top drawing: done and open are tickets, and the pieces of work without one stand beside them. */
export function nowSummary(m, items = nowItems(m)) {
  const weigh = weighWork(m);
  let tickets = 0, pieces = 0;
  const closedDone = doneItems(m);
  const done = closedDone ? closedDone.length : (m.counts?.done ?? 0);
  let runs = 0, waits = 0, nobody = 0, parked = 0;
  for (const item of items) {
    if (item.bucket === "parked") { parked++; continue; }
    const of = weigh(item), n = of.tickets + of.pieces;
    tickets += of.tickets;
    pieces += of.pieces;
    if (item.bucket === "runs") runs += n;
    else if (item.bucket === "waits") waits += n;
    else if (item.bucket === "nobody") nobody += n;
  }
  const open = runs + waits + nobody;
  const ledgerUnread = Boolean(m.work && !hasList(m.work, "ledger") && !noLedger(m.work));
  return { done, runs, waits, nobody, parked, open, tickets, pieces, total: done + open, ledgerUnread };
}

function matchesSearch(item, q) {
  if (!q) return true;
  const hay = [item.title, item.stateLabel, item.who, item.note, item.waits, item.next, item.audit, ...item.keys, ...(item.pieceKeys ?? []), ...item.prs.map((p) => `#${p.number}`)].join(" ").toLowerCase();
  return hay.includes(q);
}

function matchesPlace(item, np) {
  if (!np) return true;
  if (np === "front" || np === "behind") return item.section === np;
  if (np === "none") return !item.place && item.section !== "front" && item.section !== "behind";
  return String(item.place) === np;
}

/** Filters the unified list by Now place (np), search query (nq), and state bucket (nf). With a weigher the counts are those of the top drawing, without one they are rows. */
export function filterNowItems(items, ui = {}, weigh = () => ({ tickets: 0, pieces: 1 })) {
  const q = String(ui.nq ?? "").trim().toLowerCase();
  const np = String(ui.np ?? ui.place ?? "");
  const nf = String(ui.nf ?? "");
  const base = items.filter((item) => matchesPlace(item, np) && matchesSearch(item, q));
  const counts = { all: 0, runs: 0, waits: 0, nobody: 0, parked: 0 };
  for (const item of base) {
    if (item.bucket === "parked") counts.parked++;
    else {
      const of = weigh(item), n = of.tickets + of.pieces;
      counts.all += n;
      counts[item.bucket] += n;
    }
  }
  const validNf = ["runs", "waits", "nobody", "parked", "done"].includes(nf) ? nf : "";
  const shown = validNf === "done" ? [] : base.filter((item) => (validNf ? item.bucket === validNf : item.bucket !== "parked"));
  return { shown, counts, nf: validNf, np };
}

function topDrawingBar(buckets, summary, unreadableOpen, pickBucket) {
  const bar = make("div", "w21-now-bar");
  bar.setAttribute("role", "group");
  bar.setAttribute("aria-label", "Progress by state");
  if (!unreadableOpen && summary.total > 0) {
    for (const b of buckets) {
      if (!b.n) continue;
      const seg = btn(`w21-now-seg w21-b-${b.id}`, "", () => pickBucket(b.id));
      seg.style.setProperty("flex", `${b.n} 0 0`);
      seg.dataset.seg = b.id;
      seg.setAttribute("aria-label", `${b.label}: ${fmt(b.n)} (${pct(b.n, summary.total)})`);
      seg.title = `${b.label}: ${fmt(b.n)} (${pct(b.n, summary.total)})`;
      if (b.active) seg.setAttribute("aria-pressed", "true");
      bar.append(seg);
    }
  } else {
    bar.append(make("div", "w21-now-bar-empty"));
  }
  return bar;
}

function topDrawingWarnings(m, now) {
  const { work } = m, warns = [];
  const listed = hasList(work, "ledger");
  if (!listed && !noLedger(work)) warns.push(`${NAMES.ledger} cannot be read here.`);
  else if (listed) {
    const lost = lostWords(m);
    if (lost) warns.push(lost);
    else if (now - Date.parse(work.lists.ledger) > OLD.ledger) warns.push(`${writtenLine(work, "ledger", now).textContent} The chief writes it by hand.`);
  }
  const behind = behindWords(m);
  if (behind) warns.push(behind);
  if (work?.lost) warns.push(leftOut(work.lost));
  if (work?.over) warns.push(`${fmt(work.over)} ${work.over === 1 ? "row" : "rows"} of that list ${work.over === 1 ? "names" : "name"} only closed tickets, so ${work.over === 1 ? "it is" : "they are"} not shown.`);
  if (work?.audit?.missing) warns.push(`${fmt(work.audit.missing)} ${work.audit.missing === 1 ? "piece" : "pieces"} of the audit could not be taken in and ${work.audit.missing === 1 ? "is" : "are"} not counted here.`);
  if (m.top?.moved === null) warns.push("What moved back is not recorded while a file owns the order of work.");
  return warns;
}

/** The share of the tickets, as the choice of the version counts it; work without a ticket belongs to no total. */
const doneShare = ({ done, tickets, total }) => (tickets ? `${pct(done, done + tickets)} of the tickets done` : total ? `${pct(done, total)} done` : "No work recorded");
const openWords = ({ open, tickets, pieces }) => (tickets && pieces ? `${fmt(tickets)} open and ${fmt(pieces)} ${pieces === 1 ? "piece" : "pieces"} of work without an open ticket` : `${fmt(open)} open`);
function topDrawing(m, summary, ui, go, now) {
  const box = make("section", "w21-now-viz");
  box.dataset.now = "viz";
  box.setAttribute("aria-label", "Version progress");
  const verTitle = m.version ? (m.version.name === "none" ? "No version" : m.version.name) : "Work progress";
  const unreadableOpen = summary.ledgerUnread && summary.open === 0;
  const pickBucket = (bucket) => {
    const active = ui.nf === bucket && !ui.np && !ui.nq;
    go({ nf: active ? "" : bucket, np: "", nq: "", all: active ? "" : "now-list" });
  };
  const showAllOpen = () => go({ nf: "", np: "", nq: "", all: "now-list" });

  const head = make("div", "w21-now-viz-head");
  const left = make("div", "w21-now-viz-title");
  left.append(make("h2", "", verTitle), make("span", "w21-now-pct", unreadableOpen ? "Open work not read" : doneShare(summary)));
  const right = make("div", "w21-now-viz-tot");
  const doneLink = btn("w21-lnk", `${fmt(summary.done)} done`, () => pickBucket("done"));
  doneLink.dataset.vizLink = "done";
  const openLink = btn("w21-lnk", unreadableOpen ? "– open" : openWords(summary), showAllOpen);
  openLink.dataset.vizLink = "open";
  right.append(doneLink, " · ", openLink);
  if (summary.parked) {
    const parkedLink = btn("w21-lnk", `${fmt(summary.parked)} parked`, () => pickBucket("parked"));
    parkedLink.dataset.vizLink = "parked";
    right.append(" · ", parkedLink);
  }
  head.append(left, right);
  box.append(head);

  const buckets = [
    { id: "done", label: "Done", n: summary.done, unread: false, active: ui.nf === "done" && !ui.np && !ui.nq },
    { id: "runs", label: "Runs", n: summary.runs, unread: unreadableOpen, active: ui.nf === "runs" && !ui.np && !ui.nq },
    { id: "waits", label: "Waits", n: summary.waits, unread: unreadableOpen, active: ui.nf === "waits" && !ui.np && !ui.nq },
    { id: "nobody", label: "Has nobody", n: summary.nobody, unread: unreadableOpen, active: ui.nf === "nobody" && !ui.np && !ui.nq },
  ];

  box.append(topDrawingBar(buckets, summary, unreadableOpen, pickBucket));

  const tiles = make("div", "w21-now-tiles");
  for (const b of buckets) {
    const tile = btn(`w21-now-tile w21-b-${b.id}`, "", () => pickBucket(b.id));
    tile.dataset.bucket = b.id;
    press(tile, b.active);
    const lbl = make("span", "w21-now-tile-lbl");
    lbl.append(make("i", "w21-now-dot"), b.label);
    const val = make("b", "", b.unread ? "–" : fmt(b.n));
    const share = make("small", "", b.unread || unreadableOpen ? "–" : summary.total ? pct(b.n, summary.total) : "0%");
    tile.append(lbl, val, share);
    tiles.append(tile);
  }
  box.append(tiles);

  for (const text of topDrawingWarnings(m, now)) box.append(make("p", "w21-written w21-warn", text));

  return box;
}

function needsYouCard(m, go, now) {
  const { work } = m, asked = askWords(m);
  const you = make("section", "w21-now-card");
  you.dataset.now = "you";
  if (asked.ready) you.dataset.waits = "1";
  const youHead = make("h2", "", "Needs you");
  youHead.append(" ", make("span", "w21-count", asked.unread && !asked.total ? "–" : fmt(asked.total)));
  you.append(youHead);
  if (asked.first) you.append(make("p", "", asked.first));
  if (asked.later) you.append(make("small", "", `${asked.later}.`));
  if (asked.unread) you.append(make("p", "w21-written w21-warn", asked.unread));
  const oldNeeds = hasList(work, "needs") ? writtenLine(work, "needs", now) : null;
  if (oldNeeds?.className.includes("w21-warn")) you.append(oldNeeds);
  if (m.asks?.length) you.append(btn("w21-btn", `Open your list (${fmt(asked.total)})`, () => go({ view: "needs" })));
  return you;
}

function holdsCard(m, held, now) {
  const holds = make("section", "w21-now-card w21-holds-card");
  holds.dataset.now = "holds";
  if (held.length) holds.dataset.waits = "1";
  const ghState = m.sources?.github?.state, dbState = m.sources?.db?.state;
  const ghBad = ghState && ghState !== "ok", dbBad = dbState && dbState !== "ok";
  const holdsHead = make("h2", "", "Pull requests on hold");
  holdsHead.append(" ", make("span", "w21-count", (ghBad || dbBad) && !held.length ? "–" : fmt(held.length)));
  holds.append(holdsHead);
  if (held.length) {
    const ul = make("ul", "w21-hold-list");
    for (const h of held) {
      const li = make("li");
      li.dataset.pr = String(h.number);
      const top = make("div", "w21-hold-top");
      top.append(prLink(m, { repo: h.repo, number: h.number }));
      if (h.ticket) {
        const a = make("a", "w21-key", h.ticket);
        a.href = `#/status?t=${encodeURIComponent(h.ticket)}`;
        top.append(" ", a);
      }
      const meta = [h.who && `for ${h.who}`, Number.isFinite(Date.parse(h.since ?? "")) && span(now - Date.parse(h.since))].filter(Boolean).join(" · ");
      if (meta) top.append(" ", make("small", "", meta));
      li.append(top, make("p", "w21-hold-reason", h.reason));
      ul.append(li);
    }
    holds.append(ul);
    if (ghBad || dbBad) holds.append(make("p", "w21-written w21-warn", "GitHub or the state database is incomplete, so more holds may exist."));
  } else if (ghState === "reading") {
    holds.append(make("p", "w21-dim", "Reading pull requests from GitHub…"));
  } else if (dbBad || ghBad) {
    holds.append(make("p", "w21-written w21-warn", "Hold state is not known because GitHub or the state database could not be read."));
  } else {
    holds.append(make("p", "w21-dim", "No pull requests on hold."));
  }
  return holds;
}

function actionCards(m, held, withHolds, go, now) {
  const row = make("div", "w21-now-cards");
  if (!m.userView) row.append(needsYouCard(m, go, now));
  if (withHolds) row.append(holdsCard(m, held, now));
  return row;
}

function itemRow(item, now, m) {
  const li = make("li");
  li.dataset.work = item.id;
  li.dataset.bucket = item.bucket;
  li.dataset.section = item.section;
  if (item.place) li.dataset.place = String(item.place);

  const main = make("div", "w21-now-main");
  const titleLine = make("div", "w21-now-title");
  if (item.orderRank) titleLine.append(make("span", "w21-now-rank", String(item.orderRank)));
  titleLine.append(make("b", "", item.title));
  main.append(titleLine);

  const metaBits = [];
  if (item.priority) {
    const prio = make("span", "w21-prio", item.priority);
    prio.dataset.prio = item.priority;
    metaBits.push(prio);
  }
  if (item.moved) metaBits.push(make("span", "w21-tag w21-tag-moved", "moved back"));
  if (item.busy) metaBits.push(make("span", "w21-busy", "A session works on it now"));
  if (item.who) metaBits.push(make("span", "", `With ${item.who}`));
  if (item.onMain) metaBits.push(make("span", "", item.onMain));
  if (item.worth) metaBits.push(make("span", "", `worth ${item.worth} of 5`));
  for (const k of item.keys) {
    const a = make("a", "w21-key", k);
    a.href = `#/status?t=${encodeURIComponent(k)}`;
    metaBits.push(a);
  }
  for (const pk of item.pieceKeys ?? []) metaBits.push(make("span", "w21-key", pk));
  const heldSet = new Map(item.heldPrs.map((h) => [h.key, h]));
  for (const pr of item.prs) {
    const h = heldSet.get(prKeyOf(pr.repo, pr.number));
    if (h) {
      const pill = make("span", "w21-hold-pill");
      pill.append(prLink(m, pr), ` on hold: ${h.reason}`);
      metaBits.push(pill);
    } else {
      metaBits.push(prLink(m, pr));
    }
  }
  if (metaBits.length) {
    const meta = make("div", "w21-now-meta");
    meta.append(...metaBits);
    main.append(meta);
  }
  if (item.note) main.append(make("p", "w21-now-note", item.note));
  const detailItems = more({
    id: item.id,
    said: [
      item.waits && !item.stateLabel.includes(item.waits) && `Waits for: ${item.waits}`,
      item.wakes && `Ends when: ${item.wakes}`,
      item.next && `Next: ${item.next}`,
      item.audit && `Audit: ${item.audit}`,
    ],
  });
  if (detailItems.length) main.append(...detailItems);

  const side = make("div", "w21-now-side");
  const badge = make("span", `w21-tag w21-state-${item.silent ? "silent" : item.bucket}`, item.stateLabel);
  badge.dataset.state = item.silent ? "silent" : item.stateLabel;
  side.append(badge);
  if (item.since && Number.isFinite(Date.parse(item.since))) {
    side.append(make("small", "", `last word ${ageWords(now - Date.parse(item.since))} ago`));
  }

  li.append(main, side);
  return li;
}

function doneRow(t, m) {
  const li = make("li");
  li.dataset.work = `done:${t.key}`;
  li.dataset.bucket = "done";
  li.dataset.section = "done";
  const main = make("div", "w21-now-main"), meta = make("div", "w21-now-meta");
  const a = make("a", "w21-key", t.key);
  a.href = `#/status?t=${encodeURIComponent(t.key)}`;
  meta.append(a, ...(t.merged ?? []).map((n) => link(m.prBase && `${m.prBase}/pull/${n}`, `#${n}`)));
  main.append(make("b", "", t.title), meta);
  const side = make("div", "w21-now-side");
  const badge = make("span", "w21-tag w21-state-done", "done");
  badge.dataset.state = "done";
  side.append(badge);
  li.append(main, side);
  return li;
}

function placeOptions(items, current) {
  const hasFront = items.some((x) => x.section === "front");
  const hasBehind = items.some((x) => x.section === "behind");
  const nums = PLACES.filter((p) => items.some((x) => String(x.place) === p) || current === p);
  const hasNone = items.some((x) => !x.place && x.section !== "front" && x.section !== "behind");
  const out = [["", "All"]];
  if (hasFront || current === "front") out.push(["front", "In front"]);
  if (hasBehind || current === "behind") out.push(["behind", "Behind"]);
  for (const p of nums) out.push([p, `Place ${p}`]);
  if ((hasNone && (hasFront || hasBehind || nums.length)) || current === "none") out.push(["none", "Other"]);
  return out;
}

function stateFilterChips(counts, doneCount, nf, go) {
  const stateChips = make("div", "w21-now-chips");
  stateChips.setAttribute("role", "group");
  stateChips.setAttribute("aria-label", "Filter by state");
  const states = [
    ["", "All open", counts.all],
    ["runs", "Runs", counts.runs],
    ["waits", "Waits", counts.waits],
    ["nobody", "Has nobody", counts.nobody],
    ...(counts.parked || nf === "parked" ? [["parked", "Parked / Let go", counts.parked]] : []),
    ...(doneCount || nf === "done" ? [["done", "Done", doneCount]] : []),
  ];
  for (const [id, label, n] of states) {
    const b = press(btn("w21-chip", `${label} · ${fmt(n)}`, () => go({ nf: id, ...(id === "done" ? { np: "" } : {}), all: "now-list" })), nf === id);
    b.dataset.nf = id || "all";
    stateChips.append(b);
  }
  return stateChips;
}

function placeFilterChips(items, nf, np, go) {
  const places = nf === "done" ? [] : placeOptions(items, np);
  if (places.length <= 1) return null;
  const pChips = make("div", "w21-places");
  pChips.setAttribute("role", "group");
  pChips.setAttribute("aria-label", "Filter by place");
  for (const [value, label] of places) {
    const b = press(btn("w21-chip", label, () => go({ np: value, all: "now-list" })), np === value);
    b.dataset.placeChip = value || "all";
    pChips.append(b);
  }
  return pChips;
}

function doneListElement(matchedDone, m) {
  const ul = make("ul");
  if (matchedDone === null) {
    ul.append(make("li", "w21-dim", "Reading done tickets…"));
  } else if (!matchedDone.length) {
    ul.append(make("li", "w21-dim", "No done ticket matches."));
  } else {
    for (const t of matchedDone) ul.append(doneRow(t, m));
  }
  return ul;
}

function openListElement(visible, now, m) {
  const ul = make("ul");
  const multiSection = new Set(visible.map((x) => x.section)).size > 1 || visible.some((x) => x.section === "front" || x.section === "behind");
  let prevSection = "", prevPlace = "";
  for (const item of visible) {
    if (multiSection && item.section !== prevSection) {
      ul.append(make("li", "w21-place", SECTION_NAMES[item.section] ?? item.section));
      prevSection = item.section;
      prevPlace = "";
    } else if (!multiSection && item.section === "work") {
      const pk = String(item.place);
      if (pk !== prevPlace) {
        ul.append(make("li", "w21-place", placeName(item.place)));
        prevPlace = pk;
      }
    }
    ul.append(itemRow(item, now, m));
  }
  if (!visible.length) ul.append(make("li", "w21-dim", "No piece of work matches these filters."));
  return ul;
}

function unifiedListBlock(m, items, summary, ui, go, now) {
  const { shown, counts, nf, np } = filterNowItems(items, ui, weighWork(m));
  const q = String(ui.nq ?? "").trim().toLowerCase();
  const closedDone = doneItems(m);
  const matchedDone = closedDone
    ? closedDone.filter((t) => !q || [t.key, t.title, ...(t.merged ?? []).map((n) => `#${n}`)].join(" ").toLowerCase().includes(q))
    : null;
  const doneCount = matchedDone ? matchedDone.length : summary.done;
  const box = make("section", "w21-block w21-now-list");
  box.dataset.block = "now-list";

  const headTitle = nf === "parked" ? "Parked or let go" : nf === "done" ? "Done" : "Work in order";
  const headCount = nf === "done"
    ? (closedDone === null ? "–" : fmt(doneCount))
    : (summary.ledgerUnread && shown.length === 0 ? "–" : fmt(shown.length) + (shown.length === counts[nf || "all"] ? "" : shown.length === 1 ? " row" : " rows"));
  const head = make("h2", "", headTitle);
  head.append(" ", make("span", "w21-count", headCount));
  box.append(head);

  const filters = make("div", "w21-now-filters");
  filters.append(stateFilterChips(counts, doneCount, nf, go));
  const pChips = placeFilterChips(items, nf, np, go);
  if (pChips) filters.append(pChips);

  const search = make("input", "w21-find w21-now-find");
  search.type = "search";
  search.placeholder = "Find by name, ticket, PR or owner";
  search.value = ui.nq ?? "";
  search.setAttribute("aria-label", "Find a piece of work");
  search.oninput = (e) => { if (!e?.isComposing) go({ nq: search.value }); };
  search.oncompositionend = () => go({ nq: search.value });
  filters.append(search);
  box.append(filters);

  if (nf === "done") {
    box.append(doneListElement(matchedDone, m));
    return box;
  }

  const expanded = ui.all === "now-list" || Boolean(nf || np || ui.nq);
  const visible = expanded ? shown : shown.slice(0, SHOWN);
  box.append(openListElement(visible, now, m));

  if (!expanded && shown.length > SHOWN) {
    const b = btn("w21-btn", `Show all ${fmt(shown.length)}`, () => go({ all: "now-list" }));
    b.setAttribute("aria-expanded", "false");
    box.append(b);
  } else if (ui.all === "now-list" && !nf && !np && !ui.nq && shown.length > SHOWN) {
    const b = btn("w21-btn", `Show the first ${SHOWN}`, () => go({ all: "" }));
    b.setAttribute("aria-expanded", "true");
    box.append(b);
  }

  return box;
}

export function nowView(m, ui, go, now = Date.now()) {
  const { work } = m, el = make("div", "w21-now"), ordered = ui.nb === "order" || Boolean(ui.nf || ui.np || ui.nq) || ui.all === "now-list", inOrder = (patch) => go({ nb: "order", ...patch });
  const items = nowItems(m);
  const summary = nowSummary(m, items);
  const held = heldPullRequests(m);
  const defaultRepo = defaultRepoOf(m);
  const heldByKey = new Map(held.map((h) => [h.key, h]));
  const openByNum = new Map((m.openPullRequests ?? []).map((p) => [p.number, p]));
  const shownPrKeys = new Set(items.flatMap((x) => x.prs.map((p) => prKeyOf(p.repo, p.number))));

  el.append(
    topDrawing(m, summary, ui, inOrder, now),
    actionCards(m, held, ordered, go, now),
    ...(m.alerts ? [alertBlock(m.alerts, ui, go, now, !m.userView)] : []),
    seg("How the open work is shown", [["", "By phase"], ["order", "In order"]], ordered ? "order" : "", (v) => go({ nb: v, nf: "", np: "", nq: "", all: "" })),
    ordered ? unifiedListBlock(m, items, summary, ui, inOrder, now) : phaseView(m, items, held, isActiveVersion(m), ui, go, now),
  );

  if (work) {
    const remainingOff = work.offRows && work.offRows.filter((n) => !shownPrKeys.has(prKeyOf(defaultRepo, n)));
    if (ordered && (remainingOff === null || remainingOff.length > 0)) {
      const off = (remainingOff ?? []).map((n) => {
        const li = make("li"), h = heldByKey.get(prKeyOf(defaultRepo, n)), pr = openByNum.get(n);
        const left = make("div");
        left.append(link(m.prBase && `${m.prBase}/pull/${n}`, `#${n}`));
        if (h) left.append(make("small", "w21-warn", `On hold: ${h.reason}`));
        else if (pr?.pullStep) left.append(make("small", "", pr.pullStep));
        li.append(left, make("span", h ? "w21-warn" : "", h ? "on hold" : "on no row"));
        return li;
      });
      el.append(block({
        id: "offrows",
        title: "Open pull requests on no row",
        count: remainingOff && off.length,
        lead: remainingOff ? "" : "GitHub cannot be read, so this is not known.",
        written: [],
        rows: off,
        all: ui.all,
        go,
      }));
    }

    const mergedRows = work.merged.map((p) => {
      const li = make("li"), text = make("div");
      text.append(make("b", "", plainTitle(p.title)));
      li.append(text, link(m.prBase && `${m.prBase}/pull/${p.number}`, `#${p.number}`));
      return li;
    });
    el.append(block({
      id: "merged",
      title: "Merged today",
      count: work.merged.length || readToday(m, now) ? work.merged.length : null,
      lead: work.merged.length || !canRead(m) ? "" : readToday(m, now) ? "Nothing yet." : "Not known: the list was last read before today.",
      written: [writtenLine({ lists: { merged: m.sources?.git?.at } }, "merged", now)],
      rows: mergedRows,
      all: ui.all,
      go,
    }));
  }

  return el;
}
